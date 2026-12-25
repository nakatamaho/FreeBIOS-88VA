#!/usr/bin/env bash
# Check that every commit entering main follows the development path.
#
#   check-commits.sh [FROM [TO]]      default: the first checked commit .. HEAD
#
# Looks at each commit in FROM..TO on its own, including commits that arrive through
# a merge. Prints "REFUSED <commit> <rule>: <reason>" and exits 1 if any is refused.
# The history must be complete (no shallow clone). No network and no model is used.
#
# Commits up to a67b519 predate the check and carry no fields; they are exempt.
set -Eeuo pipefail
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

FROM=${1:-a67b519}; TO=${2:-HEAD}
[[ $(g rev-parse --is-shallow-repository) == false ]] || die "the clone is shallow; fetch the full history"
FROM=$(g rev-parse --verify "$FROM^{commit}") || die "no such commit: $FROM"
TO=$(g rev-parse --verify "$TO^{commit}") || die "no such commit: $TO"
g merge-base --is-ancestor "$FROM" "$TO" || die "$FROM is not an ancestor of $TO"

WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
REFUSED=0
refuse() { echo "REFUSED ${C:0:12} $1: $2"; REFUSED=1; }

# one KEY: the value of a field that must appear exactly once.
one() {
  [[ $(grep -c "^$1: *[^ ]" <<<"$MESSAGE") == 1 && $(grep -c "^$1:" <<<"$MESSAGE") == 1 ]] \
    || { refuse fields "'$1:' must appear exactly once"; return 0; }
  VALUE=$(field "$MESSAGE" "$1")
}
matches() { [[ $2 =~ ^($3)$ ]] || refuse fields "$1 has a bad value: '$2'"; }

# may PATTERN: every changed path must match.
may() {
  local path
  for path in "${PATHS[@]}"; do
    [[ $path =~ ^($1)$ ]] || refuse paths "$ROLE may not change $path"
  done
}

# cited COMMIT: the specification exists there, its evidence does too, and the
# Evidence field of this commit names the same records.
cited() {
  local why
  BASE=$1
  if ! why=$( (load_spec "$SPEC") 2>&1 ); then refuse evidence "${why#*: }"; return 0; fi
  load_spec "$SPEC"
  if [[ $EVIDENCE != "$CITED" ]]; then refuse evidence "$SPEC cites '$EVIDENCE', the commit says '$CITED'"; fi
}

check_merge() {
  local tree
  [[ ${#PARENTS[@]} == 2 ]] || { refuse merge "more than two parents"; return 0; }
  tree=$(g merge-tree --write-tree "${PARENTS[@]}" 2>/dev/null | head -n 1) || true
  [[ $tree == "$(g rev-parse "$C^{tree}")" ]] || refuse merge "not the plain merge of its parents"
}

check_measurement() {
  local id file text
  id=$(field "$MESSAGE" Measurement); file=measurements/$id.md
  matches Measurement "$id" 'MEAS-[0-9]{3,}'
  matches Environment "$(field "$MESSAGE" Environment)" 'self|original'
  [[ "${CHANGES[*]}" == "A $file" ]] || { refuse measurement "must add $file and nothing else"; return 0; }
  text=$(g show "$C:$file")
  BASE=$P
  if [[ $(field "$text" Record) != "$id" || $(field "$text" Spec) != "$SPEC" ]]; then
    refuse measurement "the record is for something else"
  fi
  g cat-file -e "$P:docs/observer/plans/$SPEC.md" 2>/dev/null \
    || refuse measurement "there is no earlier plan for $SPEC"
  [[ $(field "$text" Plan-SHA256) == "$(plan_digest "$SPEC")" ]] \
    || refuse measurement "it belongs to a different version of the plan"
}

check_observer() {
  local change text
  if [[ $TOOL == none ]]; then
    # A person records measurements and writes requests. Everything else is a session.
    if grep '^Measurement:' <<<"$MESSAGE" >/dev/null; then check_measurement
    else may "docs/observer/requests/$SPEC\.md"; fi
    return 0
  fi
  check_session 'planned|drafted|contaminated|violation|error'
  may "docs/observer/(plans|incidents)/$SPEC\.md|probes/$SPEC/.+|measurements/DOC-[0-9]{3,}\.md|specs/$SPEC\.md"
  for change in "${CHANGES[@]}"; do
    if [[ $change == [!A]\ measurements/* ]]; then refuse record "records are never changed: ${change#* }"; fi
  done
  if [[ " ${PATHS[*]} " == *" specs/$SPEC.md "* ]]; then
    one Evidence; CITED=$VALUE
    cited "$C"
    text=$(g show "$C:specs/$SPEC.md" 2>/dev/null) || true
    [[ $(field "$text" Status) == draft ]] || refuse review "the observer cannot approve a specification"
  fi
}

check_reviewer() {
  local before why
  check_session 'approved|revise|violation|error'
  one Evidence; CITED=$VALUE
  may "docs/reviews/$SPEC\.md|specs/$SPEC\.md"
  cited "$P"
  [[ " ${PATHS[*]} " == *" specs/$SPEC.md "* ]] || return 0
  [[ $OUTCOME == approved ]] || refuse review "only an approval may change the specification"
  BASE=$P; before=$( (load_spec "$SPEC" && spec_digest) 2>/dev/null) || true
  BASE=$C; why=$( (load_spec "$SPEC" && reviewed) 2>&1) || refuse review "$why"
  [[ $before == "$( (load_spec "$SPEC" && spec_digest) 2>/dev/null)" ]] \
    || refuse review "the reviewer changed the content of the specification"
}

check_implementer() {
  local why
  check_session 'pass|fail|blocked|violation|error'
  one Evidence; CITED=$VALUE
  may 'src/.+|docs/(decisions|failures|questions)/.+'
  # The parent, not this commit, must hold the approved specification.
  cited "$P"
  BASE=$P; why=$( (load_spec "$SPEC" && reviewed) 2>&1) || refuse order "$SPEC was not approved before this commit: ${why#*: }"
  check_constants
}

# check_constants: the source files that this commit adds or changes.
check_constants() {
  local change file line; local -a files=() specs=()
  for change in "${CHANGES[@]}"; do
    if [[ $change == [!D]\ src/* ]]; then files+=("${change#* }"); fi
  done
  [[ ${#files[@]} -gt 0 ]] || return 0
  rm -rf "$WORK/tree"; mkdir "$WORK/tree"
  g archive "$C" | tar -x -C "$WORK/tree"
  rm -rf "$WORK/tree/specs"
  BASE=$P; mapfile -t specs < <(approved_specs)
  for file in "${specs[@]}"; do
    mkdir -p "$WORK/tree/${file%/*}"; g show "$P:$file" > "$WORK/tree/$file"
  done
  python3 -I "$HERE/check-constants.py" "$WORK/tree" "${files[@]}" > "$WORK/found" 2>&1 && return 0
  while IFS= read -r line; do refuse constants "$line"; done < "$WORK/found"
}

check_verifier() {
  one Evidence; CITED=$VALUE
  may 'tests/.+'
  cited "$P"
}

# check_session OUTCOMES: fields that close_session writes.
check_session() {
  matches Tool "$TOOL" '(pi|Claude Code) [0-9][^ ]*, [a-z-]+/[^ ]+, [a-z]+'
  matches Session "$SESSION" "[0-9]{8}T[0-9]{6}Z-$SPEC-[0-9a-f]{6}"
  one Outcome; OUTCOME=$VALUE; matches Outcome "$OUTCOME" "$1"
  one Log-SHA256; matches Log-SHA256 "$VALUE" '[0-9a-f]{64}'
}

check_commit() {
  local status path
  MESSAGE=$(g log -1 --format=%B "$C"); VALUE=; OUTCOME=; CITED=; SESSION=
  read -ra PARENTS <<<"$(g log -1 --format=%P "$C")"
  if [[ ${#PARENTS[@]} -gt 1 ]]; then check_merge; return 0; fi
  [[ ${#PARENTS[@]} == 1 ]] || { refuse root "a second root commit"; return 0; }
  P=${PARENTS[0]}
  CHANGES=(); PATHS=()
  while IFS= read -r -d '' status && IFS= read -r -d '' path; do
    CHANGES+=("$status $path"); PATHS+=("$path")
  done < <(g diff-tree -r -z --no-renames --name-status "$P" "$C")

  if [[ " ${PATHS[*]}" == *' src/'* && " ${PATHS[*]}" == *' tests/'* ]]; then
    refuse mixed "src/ and tests/ change in the same commit"
  fi
  one Role; ROLE=$VALUE; VALUE=
  one Tool; TOOL=$VALUE; VALUE=
  if [[ $TOOL != none ]]; then one Session; SESSION=$VALUE; VALUE=; fi
  if [[ $ROLE == infrastructure ]]; then
    may 'tools/.+|\.github/.+|\.claude/.+|CLAUDE\.md|Makefile|README\.md|LICENSE|\.gitignore|PROVENANCE\.md|docs/observer/acceptance\.md'
    return 0
  fi
  one Spec; SPEC=$VALUE; VALUE=
  [[ $SPEC =~ ^[A-Z][A-Z0-9]*-[0-9]{3,}$ ]] || { refuse fields "Spec has a bad value: '$SPEC'"; return 0; }
  case $ROLE in
    observer)      check_observer ;;
    spec-reviewer) check_reviewer ;;
    implementer)   check_implementer ;;
    verifier)      check_verifier ;;
    *)             refuse fields "Role has a bad value: '$ROLE'" ;;
  esac
}

COUNT=0
COMMITS=$(g rev-list --reverse --topo-order "$FROM..$TO")
for C in $COMMITS; do check_commit; COUNT=$((COUNT + 1)); done
if [[ $REFUSED == 0 ]]; then echo "check-commits: $COUNT commits accepted"; else echo "check-commits: refused"; fi
exit "$REFUSED"
