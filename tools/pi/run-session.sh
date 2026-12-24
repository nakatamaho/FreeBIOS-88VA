#!/usr/bin/env bash
# Run one implementer session: one reviewed specification, one fresh agent, one commit.
#
#   run-session.sh SPEC TEST [opus|codex|openai] [BASE]
#
#   opus    anthropic/claude-opus-5-6, medium   (default, API key)
#   codex   openai-codex/gpt-6.3-astra, medium  (ChatGPT plan login)
#   openai  openai/gpt-6.3-astra, medium        (API key)
#
# There is no option for free text. If the agent needs to know something, add it
# to the specification, have it reviewed (review-spec.sh) and start a new session.
#
# Every session, including a failed one, becomes a commit on session/<id> and an
# archive in LOG_ROOT. Merging is a separate human step; do not squash.
set -Eeuo pipefail
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SPEC=${1:-}; TEST=${2:-}
[[ $TEST =~ ^T[A-Z0-9_-]+$ ]] || die "bad test ID: '$TEST'"
prepare "${3:-opus}" "${4:-HEAD}" medium
load_spec "$SPEC"
WHY=$(reviewed) || die "$SPEC cannot be implemented: $WHY"
WANTED=$EVIDENCE

# --- Input ---------------------------------------------------------------------
# The implementer sees approved specifications only. Drafts are held back.
hidden=()
while IFS= read -r file; do
  id=$(basename "$file" .md)
  if ! (load_spec "$id" && reviewed) >/dev/null 2>&1; then hidden+=("$file"); fi
done < <(g ls-tree -r --name-only "$BASE" -- specs)

open_session "$SPEC"
export_paths "${VISIBLE[@]}"
for file in "${hidden[@]}"; do rm -f "$TMP/work/$file"; done
printf '%s\n' "${hidden[@]}" > "$OUT/hidden-specs.txt"
mkdir -p "$TMP/work/docs"/{decisions,failures,questions}
VERIFY_LINE=${VERIFY_CMD//'{{TEST}}'/$TEST}
sed -e "s|{{SPEC}}|$SPEC|g" -e "s|{{TEST}}|$TEST|g" -e "s|{{VERIFY}}|$VERIFY_LINE|g" \
  "$HERE/task.md.in" > "$OUT/task.md"

# The agent can run the same check of constants that decides below.
EXTRA_MOUNTS=(--mount "type=bind,src=$HERE/check-constants.py,dst=/opt/check-constants.py,readonly")
run_agent

# --- Result: build a tree without running hooks or touching the checkout --------
export GIT_INDEX_FILE=$TMP/index
g read-tree "$BASE"
wt() {
  git -C "$TMP/work" --git-dir="$GIT_DIR_ABS" --work-tree="$TMP/work" \
    -c core.hooksPath=/dev/null -c core.excludesFile=/dev/null "$@"
}
touched=()
for path in "${VISIBLE[@]}"; do
  if [[ -e $TMP/work/$path || -L $TMP/work/$path || " ${present[*]} " == *" $path "* ]]; then touched+=("$path"); fi
done
wt add -A -- "${touched[@]}"
wt ls-files --others --ignored --exclude-standard -- "${touched[@]}" > "$OUT/ignored.txt"
# Put the held-back drafts back as they were.
for file in "${hidden[@]}"; do g ls-tree "$BASE" -- "$file"; done | g update-index --index-info
TREE=$(g write-tree)
unset GIT_INDEX_FILE
g diff --binary --no-ext-diff "$BASE" "$TREE" > "$OUT/result.patch"

# Anything written outside VISIBLE and SCRATCH, anything changed inside READONLY, and
# any request the gateway refused is a violation.
files_outside "${VISIBLE[@]}" "${SCRATCH[@]}" > "$OUT/outside.txt"
for file in "${hidden[@]}"; do
  if [[ -e $TMP/work/$file ]]; then echo "$file" >> "$OUT/outside.txt"; fi
done
g diff --name-only "$BASE" "$TREE" -- "${READONLY[@]}" > "$OUT/readonly-changed.txt"
QUESTION=$(g diff --name-only "$BASE" "$TREE" -- "docs/questions/$SPEC.md")

# --- Verification: a clean export of the result, no network, no credentials -----
VERIFY_EXIT=null
OUTCOME=error
if [[ $PI_EXIT -eq 0 ]]; then
  if [[ -s $OUT/outside.txt || -s $OUT/readonly-changed.txt || -n $(refused_requests) ]]; then
    OUTCOME=violation
  elif [[ -n $QUESTION ]]; then
    OUTCOME=blocked
  else
    # Tests come from the base commit because READONLY paths are unchanged.
    final=()
    for path in "${VISIBLE[@]}"; do
      if g cat-file -e "$TREE:$path" 2>/dev/null; then final+=("$path"); fi
    done
    g archive "$TREE" -- "${final[@]}" | tar -x -C "$TMP/verify"
    mapfile -t sources < <(g -c core.quotePath=false diff --name-only --no-renames --diff-filter=d "$BASE" "$TREE" -- src)
    set +e
    # The work folder holds approved specifications only, unlike TREE.
    { [[ ${#sources[@]} -eq 0 ]] || python3 -I "$HERE/check-constants.py" "$TMP/work" "${sources[@]}"; } > "$OUT/constants.txt" 2>&1
    CONSTANTS_EXIT=$?
    timeout --kill-after=10s "$VERIFY_TIMEOUT" \
      docker run --name "$VERIFY" --network none "${LOCKED[@]}" \
        --mount "type=bind,src=$TMP/verify,dst=/work" \
        "$IMAGE_ID" sh -c "$VERIFY_LINE" > "$OUT/verify.txt" 2>&1
    VERIFY_EXIT=$?
    set -e
    if [[ $VERIFY_EXIT -eq 0 && $CONSTANTS_EXIT -eq 0 ]]; then OUTCOME=pass; else OUTCOME=fail; fi
  fi
fi
[[ $OUTCOME != violation ]] || TREE=$(g rev-parse "$BASE^{tree}")

EVIDENCE=$WANTED
close_session implementer "$OUTCOME" "$TREE"
[[ $OUTCOME == pass ]]
