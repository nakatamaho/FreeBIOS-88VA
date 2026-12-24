#!/usr/bin/env bash
# Store the result of a measurement that a person ran. No model is involved.
#
#   record-measurement.sh SPEC MEAS-ID RESULT_FILE self|original DESCRIPTION [BASE]
#
#   RESULT_FILE   text written by the probe's own result area or by the comparison
#                 tool. Never a memory dump, a screen or a trace of the original ROM.
#   self          every ROM is our own      original   the original ROM was running
#   DESCRIPTION   one line: machine, ROM version, OS and settings
#
# The record names the exact plan and probes it belongs to, so a plan that is
# changed afterwards no longer matches. The result is a commit on measurement/<id>.
set -Eeuo pipefail
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SPEC=${1:-}; ID=${2:-}; RESULT=${3:-}; WHERE=${4:-}; DESCRIPTION=${5:-}
valid_spec_id "$SPEC"
[[ $ID =~ ^MEAS-[0-9]{3,}$ ]] || die "bad measurement ID: '$ID'"
[[ -s $RESULT ]] || die "the result file is missing or empty: '$RESULT'"
[[ $WHERE == self || $WHERE == original ]] || die "environment must be self or original"
[[ -n $DESCRIPTION && $DESCRIPTION != *$'\n'* ]] || die "a one-line description is required"
BASE=$(g rev-parse --verify "${6:-HEAD}^{commit}")
g cat-file -e "$BASE:docs/observer/plans/$SPEC.md" 2>/dev/null || die "commit the plan for $SPEC before measuring"
! g cat-file -e "$BASE:measurements/$ID.md" 2>/dev/null || die "$ID already exists; records are never overwritten"
python3 - "$RESULT" <<'PY' || die "the result must be UTF-8 text without control characters, at most 64 KiB"
import sys
data = open(sys.argv[1], "rb").read()
text = data.decode("utf-8")
sys.exit(len(data) > 65536 or any(ord(c) < 32 and c not in "\n\r\t" for c in text))
PY

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
{
  printf 'Record: %s\nSpec: %s\nPlan-SHA256: %s\nEnvironment: %s\nConditions: %s\nRecorded: %s\nResult-SHA256: %s\n\n' \
    "$ID" "$SPEC" "$(plan_digest "$SPEC")" "$WHERE" "$DESCRIPTION" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    "$(sha256sum "$RESULT" | cut -d' ' -f1)"
  sed 's/^/    /' "$RESULT"
} > "$TMP/record.md"
export GIT_INDEX_FILE=$TMP/index
g read-tree "$BASE"
g update-index --add --cacheinfo "100644,$(g hash-object -w --no-filters "$TMP/record.md"),measurements/$ID.md"
TREE=$(g write-tree)
unset GIT_INDEX_FILE
COMMIT=$(g commit-tree "$TREE" -p "$BASE" <<MSG
$SPEC: record $ID

Role: observer
Spec: $SPEC
Measurement: $ID
Environment: $WHERE
Tool: none
MSG
)
g update-ref "refs/heads/measurement/$ID" "$COMMIT" ''
echo "branch:  measurement/$ID"
