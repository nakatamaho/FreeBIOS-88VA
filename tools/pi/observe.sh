#!/usr/bin/env bash
# Run one observer session with Claude Opus 5.6, high.
#
#   observe.sh plan SPEC [BASE]   published sources -> plan, probe programs, DOC records
#   observe.sh spec SPEC [BASE]   plan and records  -> draft specification
#
# Between the two, a person runs the probes and stores the results with
# record-measurement.sh. The observer cannot write a measurement record, and the
# specification session cannot see the sources: whatever it states must be in a record.
#
# The question to answer is docs/observer/requests/SPEC.md, written by a person.
# Neither mode sees the implementation or the tests.
set -Eeuo pipefail
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

MODE=${1:-}; SPEC=${2:-}
[[ $MODE == plan || $MODE == spec ]] || die "mode must be plan or spec"
valid_spec_id "$SPEC"
prepare opus "${3:-HEAD}" high

REQUEST=docs/observer/requests/$SPEC.md
PLAN=docs/observer/plans/$SPEC.md
INCIDENT=docs/observer/incidents/$SPEC.md
g cat-file -e "$BASE:$REQUEST" 2>/dev/null || die "$REQUEST is not committed"
mapfile -t approved < <(approved_specs "$SPEC")
mapfile -t documents < <(g ls-tree -r --name-only "$BASE" -- measurements | grep -E '/DOC-[0-9]+\.md$' || true)
inputs=("$REQUEST" "$PLAN" "probes/$SPEC" "docs/questions/$SPEC.md" "docs/reviews/$SPEC.md" "${approved[@]}" "${documents[@]}")

EXTRA_MOUNTS=()
if [[ $MODE == plan ]]; then
  [[ -d $SOURCES_DIR ]] || die "SOURCES_DIR does not exist: $SOURCES_DIR"
  SOURCES_DIR=$(cd "$SOURCES_DIR" && pwd)
  bad=$(find -L "$SOURCES_DIR" -type f | grep -iE '\.(rom|bin|d88|hdi|hdm|img|asm|lst|dis)$' | head -n 3 || true)
  [[ -z $bad ]] || die "not allowed as a source: $bad"
  EXTRA_MOUNTS=(--mount "type=bind,src=$SOURCES_DIR,dst=/sources,readonly")
else
  g cat-file -e "$BASE:$PLAN" 2>/dev/null || die "there is no plan for $SPEC"
  DIGEST=$(plan_digest "$SPEC")
  records=()
  while IFS= read -r file; do
    text=$(g show "$BASE:$file")
    [[ $(field "$text" Spec) == "$SPEC" ]] || continue
    id=$(basename "$file" .md)
    measured "$id" || die "$id was not recorded with record-measurement.sh, or was edited"
    [[ $(field "$text" Plan-SHA256) == "$DIGEST" ]] || die "$id was measured for a different version of the plan"
    records+=("$file")
  done < <(g ls-tree -r --name-only "$BASE" -- measurements | grep -E '/MEAS-[0-9]+\.md$' || true)
  [[ ${#records[@]} -gt 0 || ${#documents[@]} -gt 0 ]] || die "there are no records for $SPEC"
  inputs+=("${records[@]}" "specs/$SPEC.md")
fi

EVIDENCE=none
open_session "$SPEC"
export_paths "${inputs[@]}"
if [[ $MODE == plan ]]; then
  mkdir -p "$TMP/work"/{docs/observer/plans,docs/observer/incidents,measurements,"probes/$SPEC"}
  (cd "$SOURCES_DIR" && find -L . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$OUT/sources.sha256"
else
  mkdir -p "$TMP/work/specs"
fi
sed -e "s|{{SPEC}}|$SPEC|g" "$HERE/observe-$MODE.md.in" > "$OUT/task.md"

run_agent

# --- Result --------------------------------------------------------------------
changed_files > "$OUT/changed.txt"
if [[ $MODE == plan ]]; then
  # New DOC records may be added; existing records of any kind may not be touched.
  grep -vE "^(${PLAN//./\\.}|${INCIDENT//./\\.}|probes/$SPEC/.+|measurements/DOC-[0-9]{3,}\.md)$" "$OUT/changed.txt" > "$OUT/outside.txt" || true
  for file in "${documents[@]}"; do grep -Fx "$file" "$OUT/changed.txt" >> "$OUT/outside.txt" || true; done
else
  grep -vFx "specs/$SPEC.md" "$OUT/changed.txt" > "$OUT/outside.txt" || true
fi
(cd "$TMP/work" && find . -type l) >> "$OUT/outside.txt"

OUTCOME=error
DRAFT=
if [[ $AGENT_EXIT -eq 0 ]]; then
  if [[ -s $OUT/outside.txt || -n $(refused_requests) ]]; then OUTCOME=violation
  elif [[ $MODE == plan && -f $TMP/work/$INCIDENT ]] && grep -Fx "$INCIDENT" "$OUT/changed.txt" >/dev/null; then OUTCOME=contaminated
  elif [[ $MODE == plan ]]; then
    if grep -Fx "$PLAN" "$OUT/changed.txt" >/dev/null && [[ -s $TMP/work/$PLAN ]]; then OUTCOME=planned; fi
  elif [[ -s $TMP/work/specs/$SPEC.md ]]; then
    DRAFT=$(cat "$TMP/work/specs/$SPEC.md")
    EVIDENCE=$(field "$DRAFT" Evidence)
    if [[ $(field "$DRAFT" Spec) != "$SPEC" || $(field "$DRAFT" Status) != draft ]] \
       || grep -E '^Review(-SHA256)?:' <<<"$DRAFT" >/dev/null; then OUTCOME=violation
    elif [[ $EVIDENCE =~ ^[A-Z]+-[0-9]{3,}(,\ *[A-Z]+-[0-9]{3,})*$ ]]; then
      OUTCOME=drafted
      for id in ${EVIDENCE//,/ }; do [[ -f $TMP/work/measurements/$id.md ]] || OUTCOME=violation; done
    fi
    [[ $OUTCOME != error ]] || EVIDENCE=none
  fi
fi

TREE=$(g rev-parse "$BASE^{tree}")
if [[ $OUTCOME == planned || $OUTCOME == drafted || $OUTCOME == contaminated ]]; then
  export GIT_INDEX_FILE=$TMP/index
  g read-tree "$BASE"
  while IFS= read -r file; do
    # After a contamination report nothing else from the session is kept.
    [[ $OUTCOME != contaminated || $file == "$INCIDENT" ]] || continue
    if [[ -f $TMP/work/$file ]]; then
      g update-index --add --cacheinfo "100644,$(g hash-object -w --no-filters "$TMP/work/$file"),$file"
    else
      g update-index --force-remove "$file"
    fi
  done < "$OUT/changed.txt"
  TREE=$(g write-tree)
  unset GIT_INDEX_FILE
fi
g diff --binary --no-ext-diff "$BASE" "$TREE" > "$OUT/result.patch"

close_session observer "$OUTCOME" "$TREE"
[[ $OUTCOME == planned || $OUTCOME == drafted ]]
