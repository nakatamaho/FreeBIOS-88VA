#!/usr/bin/env bash
# Connect to the real models (T31): one small implementer session for each choice, in a
# throwaway repository. This uses the limits of the Claude and ChatGPT plans.
#
#   connect-test.sh [opus] [codex]      default: both
#
# The task has nothing to do with the PC-88VA, and its specification is approved by this
# script, not by a review. Nothing is written to the main repository. The logs, a bundle
# of the throwaway repository and the summary go to LOG_ROOT/connect-<time>.
# Exits 0 only if every session passed and the named model answered.
set -Eeuo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
CHOICES=("$@"); [[ $# -gt 0 ]] || CHOICES=(opus codex)
for choice in "${CHOICES[@]}"; do
  [[ $choice == opus || $choice == codex ]] || { echo "connect-test.sh: unknown model choice: $choice" >&2; exit 2; }
done
# shellcheck source=session.conf
source "${SESSION_CONF:-$HERE/session.conf}"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
OUT=$LOG_ROOT/connect-$(date -u +%Y%m%dT%H%M%SZ)
mkdir -p "$LOG_ROOT"; mkdir "$OUT"
# Tighter limits than a normal session: the task needs a few requests.
{ cat "${SESSION_CONF:-$HERE/session.conf}"; printf '\nLOG_ROOT=%q\nSESSION_TIMEOUT=10m\nMAX_REQUESTS=30\n' "$OUT"; } > "$T/conf"
export SESSION_CONF=$T/conf

# --- A repository with one approved specification --------------------------------
R=$T/repo; mkdir -p "$R"/{specs,src,tests,measurements}; cd "$R"
git init -q -b main; git config user.name connect-test; git config user.email connect-test@example.invalid
git config commit.gpgsign false
echo '# Connection test. This is not firmware.' > README.md; touch src/.keep
echo 'The answer is 42.' > measurements/DOC-001.md
# shellcheck disable=SC2016
printf 'test:\n\tsh tests/$(TEST).sh\n' > Makefile
echo 'grep -Eq "^ANSWER[[:space:]]+equ[[:space:]]+42([[:space:]]|;|$)" src/answer.inc' > tests/T001.sh
BODY='src/answer.inc defines the constant ANSWER with the value 42, in NASM syntax. It defines nothing else.'
printf 'Spec: TST-001\nStatus: draft\nEvidence: DOC-001\n\n%s\n' "$BODY" > specs/TST-001.md
git add -A; git commit -qm base
DIGEST=$(source "$HERE/lib.sh"; BASE=$(git rev-parse HEAD); load_spec TST-001; spec_digest)
printf 'Spec: TST-001\nEvidence: DOC-001\nStatus: reviewed\nReview: connect-test\nReview-SHA256: %s\n\n%s\n' "$DIGEST" "$BODY" > specs/TST-001.md
git commit -qam $'approve without a review\n\nRole: spec-reviewer\nSpec: TST-001\nSession: connect-test\nOutcome: approved'

# --- One session for each choice ---------------------------------------------------
FAILED=0
{
  echo "time:     $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "upstream: ${TEST_UPSTREAM:-the real models}"
  for choice in "${CHOICES[@]}"; do
    echo; echo "== $choice"
    before=$(cat "$OUT/index.tsv" 2>/dev/null | wc -l)
    "$HERE/run-session.sh" TST-001 T001 "$choice" < /dev/null > "$T/session.txt" 2>&1 || true
    if [[ $(cat "$OUT/index.tsv" 2>/dev/null | wc -l) == "$before" ]]; then
      echo "FAIL  no session: $(tail -n 1 "$T/session.txt")"; FAILED=1; continue
    fi
    ID=$(tail -n 1 "$OUT/index.tsv" | cut -f1)
    if [[ ! -f $OUT/$ID.tar.xz ]]; then echo "FAIL  no record: $(tail -n 1 "$T/session.txt")"; FAILED=1; continue; fi
    # Print names, counts and results only, never the content of a message.
    python3 -I - "$OUT/$ID.tar.xz" "$ID" <<'PY' || FAILED=1
import json, re, sys, tarfile
tar = tarfile.open(sys.argv[1]); top = sys.argv[2] + "/"
read = lambda name: tar.extractfile(top + name).read().decode("utf-8", "replace")
run = json.loads(read("run.json"))
rows = [json.loads(line) for line in read("gateway/requests.jsonl").splitlines()]
statuses = [r["status"] for r in rows if "status" in r]
answered = sum(r.get("status") == 200 and r["complete"] for r in rows)
models, usage = set(), dict.fromkeys(("input", "cache read", "cache write", "output"), 0)
for member in tar.getnames():
    if not member.startswith(top + "gateway/responses/") or not member.endswith(".body"): continue
    events = []
    for line in read(member[len(top):]).splitlines():
        if line.startswith("data: {"):
            try: events.append(json.loads(line[6:]))
            except ValueError: pass
    output = 0
    for event in events:
        if event.get("type") == "message_start":            # Anthropic
            m = event["message"]; u = m["usage"]; models.add(m["model"])
            usage["input"] += u.get("input_tokens", 0)
            usage["cache read"] += u.get("cache_read_input_tokens") or 0
            usage["cache write"] += u.get("cache_creation_input_tokens") or 0
        elif event.get("type") == "message_delta":          # running total
            output = (event.get("usage") or {}).get("output_tokens", output)
        elif event.get("type") == "response.completed":     # OpenAI
            m = event["response"]; u = m.get("usage") or {}; models.add(m.get("model"))
            cached = (u.get("input_tokens_details") or {}).get("cached_tokens", 0)
            usage["input"] += u.get("input_tokens", 0) - cached
            usage["cache read"] += cached
            output = u.get("output_tokens", 0)
    usage["output"] += output
print("session: ", run["id"])
print("outcome: ", run["outcome"])
print("asked:   ", f'{run["provider"]}/{run["model"]}, {run["thinking"]}')
print("answered:", ", ".join(sorted(map(str, models))) or "nobody")
print("requests:", run["model_requests"], "status", {s: statuses.count(s) for s in sorted(set(statuses))})
print("refused: ", run["refused_requests"] or "none")
print("tokens:  ", ", ".join(f"{k} {v}" for k, v in usage.items()))
print("time:    ", run["started"], "-", run["ended"])
print("image:   ", run["image_id"])
# A provider may add the date of the version to the name.
name = re.compile(re.escape(run["model"]) + r"(-\d{4}-?\d\d-?\d\d)?")
wrong = [m for m in models if not name.fullmatch(str(m))]
problems = []
if run["outcome"] != "pass": problems.append("the session did not pass")
if not answered: problems.append("no complete answer")
if not models or wrong: problems.append("another model answered, or none")
for p in problems: print("FAIL ", p)
sys.exit(bool(problems))
PY
    if "$HERE/check-commits.sh" main "session/$ID" > "$T/check.txt" 2>&1; then echo "commit:   $(git rev-parse "session/$ID"), accepted by check-commits.sh"
    else echo "FAIL  commit: $(tail -n 1 "$T/check.txt")"; FAILED=1; fi
  done
  git bundle create -q "$OUT/repo.bundle" --all || { echo "FAIL  no bundle"; FAILED=1; }
  echo; if [[ $FAILED == 0 ]]; then echo 'connect-test: all passed'; else echo 'connect-test: FAILED'; fi
  echo "kept in $OUT"
} > "$OUT/summary.txt" 2>&1 || FAILED=1
cat "$OUT/summary.txt"
exit "$FAILED"
