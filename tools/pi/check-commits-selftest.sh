#!/usr/bin/env bash
# Check check-commits.sh: a complete correct history must pass, one example of every
# violation must be refused by the expected rule, and a copy of the checker with any
# one rule removed must be noticed. Takes seconds; no Docker, no network, no model.
set -Eeuo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
R=$T/repo; git init -q -b main "$R"
export GIT_AUTHOR_NAME=selftest GIT_AUTHOR_EMAIL=selftest@example.invalid
export GIT_COMMITTER_NAME=selftest GIT_COMMITTER_EMAIL=selftest@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
SHA=$(printf '%064d' 0); FAILED=0
cd "$R"

# commit PARENT[,PARENT2] MESSAGE [PATH=CONTENT | PATH-]...: prints the new commit.
commit() {
  local parents=$1 message=$2 arg index; index=$(mktemp -u "$T/index.XXXXXX"); shift 2
  local -a p=(); for arg in ${parents//,/ }; do p+=(-p "$arg"); done
  export GIT_INDEX_FILE=$index
  if [[ -n $parents ]]; then git read-tree "${parents%%,*}"; fi
  for arg in "$@"; do
    if [[ $arg != *=* ]]; then git update-index --force-remove "${arg%-}"; continue; fi
    git update-index --add --cacheinfo "100644,$(printf '%b' "${arg#*=}" | git hash-object -w --stdin),${arg%%=*}"
  done
  arg=$(git write-tree); unset GIT_INDEX_FILE
  printf '%b' "$message" | git commit-tree "$arg" "${p[@]}"
}
# session ROLE EVIDENCE OUTCOME: the fields that close_session writes.
session() {
  printf 'TST-001: %s session (%s)\n\nRole: %s\nSpec: TST-001\nEvidence: %s\nSession: 20260101T000000Z-TST-001-abcdef\nTool: pi 1.0, anthropic/m, high\nOutcome: %s\nLog-SHA256: %s\n' \
    "$1" "$3" "$1" "$2" "$3" "$SHA"
}
person() { printf 'x\n\nRole: %s\nSpec: TST-001\nTool: none\n' "$1"; }
INFRA='x\n\nRole: infrastructure\nTool: none\n'
BODY='The answer is 42.\n'
CODE='src/a.asm=ANSWER equ 42 ; [TST-001]\n'
DRAFT="Spec: TST-001\nStatus: draft\nEvidence: MEAS-001\n\n$BODY"

# --- A correct history, from the request to the merged implementation ----------
ROOT=$(commit '' 'root' README.md=x tests/old.sh=x)
REQUEST=$(commit "$ROOT" "$(person observer)" docs/observer/requests/TST-001.md=q)
PLAN=$(commit "$REQUEST" "$(session observer none planned)" docs/observer/plans/TST-001.md=p probes/TST-001/a.asm=a measurements/DOC-001.md=d)
git update-ref refs/heads/main "$PLAN"; git reset -q --hard
echo 'It was 42.' > "$T/result.txt"
"$HERE/record-measurement.sh" TST-001 MEAS-001 "$T/result.txt" self 'test machine' > /dev/null
MEAS=$(git rev-parse measurement/MEAS-001)
SPEC=$(commit "$MEAS" "$(session observer MEAS-001 drafted)" "specs/TST-001.md=$DRAFT")
digest() { (source "$HERE/lib.sh"; BASE=$1; load_spec TST-001; spec_digest); }
APPROVED="Spec: TST-001\nEvidence: MEAS-001\nStatus: reviewed\nReview: 20260101T000000Z-TST-001-abcdef\nReview-SHA256: $(digest "$SPEC")\n\n$BODY"
REVIEW=$(commit "$SPEC" "$(session spec-reviewer MEAS-001 approved)" "specs/TST-001.md=$APPROVED" docs/reviews/TST-001.md=ok)
VERIFIER='x\n\nRole: verifier\nSpec: TST-001\nEvidence: MEAS-001\nTool: none\n'
TESTS=$(commit "$REVIEW" "$VERIFIER" tests/T001.sh=t)
IMPL_MSG=$(session implementer MEAS-001 pass)
IMPL=$(commit "$TESTS" "$IMPL_MSG" "$CODE" docs/decisions/a.md=d)
TOOLS=$(commit "$TESTS" "$INFRA" tools/x=1)
plain() { git commit-tree "$(git merge-tree --write-tree "$1" "$2")" -p "$1" -p "$2" -m merge; }
MERGE=$(plain "$TOOLS" "$IMPL")

# --- Cases: name | expected rules | first commit | last commit -------------------
CASES=()
ok()  { CASES+=("$1||$2|$3"); }
bad() { CASES+=("$1|$2|$3|$4"); }
ok 'correct history' "$ROOT" "$MERGE"
ok 'session that changed nothing' "$REVIEW" "$(commit "$REVIEW" "$(session implementer MEAS-001 violation)")"
ok 'session of Claude Code' "$TESTS" "$(commit "$TESTS" "${IMPL_MSG/Tool: pi/Tool: Claude Code}" "$CODE")"
ok 'reviewer asks for a revision' "$SPEC" "$(commit "$SPEC" "$(session spec-reviewer MEAS-001 revise)" docs/reviews/TST-001.md=no)"

bad 'no fields' fields "$ROOT" "$(commit "$ROOT" 'x\n' README.md=y)"
bad 'unknown role' fields "$ROOT" "$(commit "$ROOT" "$(person author)" README.md=y)"
bad 'two roles' fields "$ROOT" "$(commit "$ROOT" "${INFRA}Role: observer\n" README.md=y)"
bad 'model without a session' fields "$ROOT" "$(commit "$ROOT" 'x\n\nRole: infrastructure\nTool: some model\n' README.md=y)"
bad 'session without a log' fields "$TESTS" "$(commit "$TESTS" "$(grep -v ^Log- <<<"$IMPL_MSG")" "$CODE")"
bad 'session of another program' fields "$TESTS" "$(commit "$TESTS" "${IMPL_MSG/Tool: pi/Tool: other}" "$CODE")"
bad 'infrastructure writes code' paths "$ROOT" "$(commit "$ROOT" "$INFRA" "$CODE")"
bad 'infrastructure writes a request' paths "$ROOT" "$(commit "$ROOT" "$INFRA" docs/observer/requests/TST-001.md=q)"
bad 'implementer changes the spec' paths "$TESTS" "$(commit "$TESTS" "$IMPL_MSG" specs/TST-001.md=x)"
bad 'person writes a spec' paths "$MEAS" "$(commit "$MEAS" "$(person observer)" "specs/TST-001.md=$DRAFT")"
bad 'code and expectation together' 'mixed paths' "$TESTS" "$(commit "$TESTS" "$IMPL_MSG" "${CODE/42/43}" tests/T001.sh=43)"
bad 'code and removed test together' 'mixed paths' "$TESTS" "$(commit "$TESTS" "$IMPL_MSG" "${CODE/42/43}" tests/T001.sh-)"
bad 'code before the measurement' 'constants evidence order' "$PLAN" "$(commit "$PLAN" "$IMPL_MSG" "$CODE")"
bad 'code before any spec' 'constants evidence order' "$MEAS" "$(commit "$MEAS" "$IMPL_MSG" "$CODE")"
bad 'code before the review' 'constants order' "$SPEC" "$(commit "$SPEC" "$IMPL_MSG" "$CODE")"
HAND=$(commit "$SPEC" "$(person observer)" "specs/TST-001.md=$APPROVED")
bad 'code after a hand-made approval' 'constants order' "$HAND" "$(commit "$HAND" "$IMPL_MSG" "$CODE")"
EDITED=$(commit "$REVIEW" "$(session observer MEAS-001 drafted)" "specs/TST-001.md=${APPROVED}more\n")
bad 'code after a changed spec' 'constants order' "$EDITED" "$(commit "$EDITED" "$IMPL_MSG" "$CODE")"
bad 'code names other evidence' evidence "$TESTS" "$(commit "$TESTS" "${IMPL_MSG/Evidence: MEAS-001/Evidence: MEAS-002}" "$CODE")"
bad 'number without a source' constants "$TESTS" "$(commit "$TESTS" "$IMPL_MSG" 'src/a.asm=ANSWER equ 42\n')"
DRAFTED=$(commit "$TESTS" "$(session observer MEAS-001 drafted | sed 's/TST-001/TST-002/')" "specs/TST-002.md=${DRAFT/TST-001/TST-002}")
bad 'number from an unapproved spec' constants "$DRAFTED" "$(commit "$DRAFTED" "$IMPL_MSG" 'src/a.asm=ANSWER equ 42 ; [TST-002]\n')"
bad 'spec cites a missing record' evidence "$MEAS" "$(commit "$MEAS" "$(session observer MEAS-002 drafted)" "specs/TST-001.md=${DRAFT/MEAS-001/MEAS-002}")"
bad 'test before any spec' evidence "$MEAS" "$(commit "$MEAS" "$VERIFIER" tests/T001.sh=t)"
bad 'observer approves' review "$MEAS" "$(commit "$MEAS" "$(session observer MEAS-001 drafted)" "specs/TST-001.md=${DRAFT/draft/reviewed}")"
bad 'reviewer rewrites the spec' review "$SPEC" "$(commit "$SPEC" "$(session spec-reviewer MEAS-001 approved)" "specs/TST-001.md=${APPROVED}more\n")"
bad 'spec changed without approval' review "$SPEC" "$(commit "$SPEC" "$(session spec-reviewer MEAS-001 revise)" "specs/TST-001.md=$APPROVED")"
MEAS_MSG=$(git log -1 --format=%B "$MEAS")
RECORD=$(git show "$MEAS:measurements/MEAS-001.md")
bad 'measurement before the plan' measurement "$REQUEST" "$(commit "$REQUEST" "$MEAS_MSG" "measurements/MEAS-001.md=$RECORD")"
bad 'measurement edited' measurement "$SPEC" "$(commit "$SPEC" "$MEAS_MSG" measurements/MEAS-001.md=x)"
bad 'document record edited' record "$PLAN" "$(commit "$PLAN" "$(session observer none planned)" measurements/DOC-001.md=y)"
bad 'change hidden in a merge' merge "$TESTS" "$(commit "$TOOLS,$IMPL" merge "${CODE/42/43}" docs/decisions/a.md=d)"
bad 'bad commit behind a merge' paths "$TESTS" "$(plain "$TOOLS" "$(commit "$TESTS" "$INFRA" "$CODE")")"
bad 'second root' 'merge root' "$ROOT" "$(plain "$ROOT" "$(commit '' 'x' README.md=x tests/old.sh=x)" 2>/dev/null || \
  git commit-tree "$ROOT^{tree}" -p "$ROOT" -p "$(commit '' 'x' README.md=x tests/old.sh=x)" -m merge)"

# run CHECKER: one line per case whose result is not the expected one.
run() {
  local entry name want from to out got code
  for entry in "${CASES[@]}"; do
    IFS='|' read -r name want from to <<<"$entry"
    code=0; out=$("$1" "$from" "$to" 2>&1) || code=$?
    got=$(sed -n 's/^REFUSED [0-9a-f]* \([a-z]*\):.*/\1/p' <<<"$out" | sort -u | paste -sd' ')
    if [[ $got != "$want" || $code != $([[ -z $want ]] && echo 0 || echo 1) ]]; then
      echo "$name: want '$want', got '$got' (exit $code)"
    elif [[ ${2:-} == verbose ]]; then echo "ok    $name (${got:-accepted})" >&2; fi
  done
}
run "$HERE/check-commits.sh" verbose > "$T/wrong" 2> "$T/right" &

# --- Every rule matters: remove one at a time ------------------------------------
RULES=$(grep -oE '\brefuse [a-z]+ "' "$HERE/check-commits.sh" | cut -d' ' -f2 | sort -u)
for rule in $RULES; do
  M=$T/mutant-$rule; mkdir "$M"; cp "$HERE"/{lib.sh,session.conf,check-commits.sh,check-constants.py} "$M"
  sed -i "s/\brefuse $rule \"/: \"/" "$M/check-commits.sh"
  run "$M/check-commits.sh" > "$M/wrong" &
done
wait
cat "$T/right"
if [[ $(wc -l < "$T/right") != "${#CASES[@]}" ]]; then sed 's/^/FAIL  /' "$T/wrong"; echo 'FAIL  not every case gave the expected result'; FAILED=1; fi
for rule in $RULES; do
  if [[ -s $T/mutant-$rule/wrong ]]; then echo "ok    without '$rule': $(wc -l < "$T/mutant-$rule/wrong") cases go wrong"
  else echo "FAIL  nothing notices that '$rule' is gone"; FAILED=1; fi
done
# The check of constants has its own cases and broken copies.
python3 -I "$HERE/check-constants-selftest.py" || FAILED=1

[[ $FAILED == 0 ]] && echo 'check-commits selftest: all passed' || echo 'check-commits selftest: FAILED'
exit "$FAILED"
