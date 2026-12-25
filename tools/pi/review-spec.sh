#!/usr/bin/env bash
# Review one specification in a fresh session of GPT-6.3 Astra, medium (ChatGPT plan
# login). The specification was written by Claude Opus 5.6, so another model reviews it.
#
#   review-spec.sh SPEC [BASE]
#
# The reviewer sees the request, the specification, the evidence records it cites, the other
# approved specifications and any question from the implementer. It does not see
# the implementation. It can approve or ask for a revision; it cannot edit.
#
# On approval this script, not the model, sets "Status: reviewed" and binds the
# approval to the content. A later change to the specification or its evidence
# makes run-session.sh refuse it until it is reviewed again.
set -Eeuo pipefail
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SPEC=${1:-}
prepare codex "${2:-HEAD}" medium

mapfile -t approved < <(approved_specs "$SPEC")
load_spec "$SPEC"

REPORT=docs/reviews/$SPEC.md
open_session "$SPEC"
export_paths "docs/observer/requests/$SPEC.md" "specs/$SPEC.md" "${EVIDENCE_FILES[@]}" "${approved[@]}" "docs/questions/$SPEC.md"
mkdir -p "$TMP/work/docs/reviews"
sed -e "s|{{SPEC}}|$SPEC|g" -e "s|{{EVIDENCE}}|${EVIDENCE_FILES[*]}|g" "$HERE/review.md.in" > "$OUT/task.md"

run_agent

files_outside "$REPORT" > "$OUT/outside-files.txt"
(cd "$TMP/work" && sha256sum --quiet -c "$OUT/input.sha256") > "$OUT/inputs-changed.txt" 2>&1 || true
# The input files themselves are expected to be there.
sed 's|^[0-9a-f]*  \./||' "$OUT/input.sha256" | sort > "$TMP/inputs"
sort "$OUT/outside-files.txt" | comm -23 - "$TMP/inputs" > "$OUT/outside.txt"
rm "$OUT/outside-files.txt"

VERDICT=
if [[ -f $TMP/work/$REPORT && ! -L $TMP/work/$REPORT ]]; then
  cp "$TMP/work/$REPORT" "$OUT/review.md"
  VERDICT=$(head -n 1 "$OUT/review.md")
fi
OUTCOME=error
if [[ $AGENT_EXIT -eq 0 ]]; then
  if [[ -s $OUT/outside.txt || -s $OUT/inputs-changed.txt || -n $(refused_requests) ]]; then OUTCOME=violation
  elif [[ $VERDICT == 'Verdict: approve' ]]; then OUTCOME=approved
  elif [[ $VERDICT == 'Verdict: revise' ]]; then OUTCOME=revise
  fi
fi

TREE=$(g rev-parse "$BASE^{tree}")
if [[ $OUTCOME == approved || $OUTCOME == revise ]]; then
  export GIT_INDEX_FILE=$TMP/index
  g read-tree "$BASE"
  put() { g update-index --add --cacheinfo "100644,$(g hash-object -w --no-filters "$1"),$2"; }
  put "$OUT/review.md" "$REPORT"
  if [[ $OUTCOME == approved ]]; then
    DIGEST=$(spec_digest)
    {
      sed -n '1,/^$/p' <<<"$SPEC_TEXT" | grep -vE '^(Status|Review|Review-SHA256):' | sed '/^$/d'
      printf 'Status: reviewed\nReview: %s\nReview-SHA256: %s\n\n' "$ID" "$DIGEST"
      sed '1,/^$/d' <<<"$SPEC_TEXT"
    } > "$TMP/spec.md"
    put "$TMP/spec.md" "specs/$SPEC.md"
  fi
  TREE=$(g write-tree)
  unset GIT_INDEX_FILE
fi

close_session spec-reviewer "$OUTCOME" "$TREE"
[[ $OUTCOME == approved ]]
