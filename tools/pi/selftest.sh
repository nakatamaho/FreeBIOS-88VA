#!/usr/bin/env bash
# Check the runner itself: run it against a stand-in provider with sessions that
# must pass and sessions that must not. No credentials and no model calls are used.
#
#   selftest.sh [IMAGE]
set -Eeuo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=session.conf
source "$HERE/session.conf"
IMAGE=${1:-$IMAGE}
T=$(mktemp -d); MOCK=fb88-mock-$$; HOSTPID=
# shellcheck disable=SC2329
cleanup() {
  docker rm -f "$MOCK" >/dev/null 2>&1 || true
  [[ -z $HOSTPID ]] || kill "$HOSTPID" 2>/dev/null || true
  if [[ ${FAILED:-1} == 0 ]]; then rm -rf "$T"; else echo "files kept in $T"; fi
}
trap cleanup EXIT

R=$T/repo; mkdir -p "$R"/{specs,src,tests,measurements,docs/observer/requests,tools} "$T/sources"
git -C "$R" init -q -b main; git -C "$R" config user.name selftest; git -C "$R" config user.email selftest@example.invalid
git -C "$R" config commit.gpgsign false
echo 'observer only' > "$R/docs/observer/notes.md"; echo '# selftest' > "$R/README.md"; echo '*.o' > "$R/.gitignore"
touch "$R/src/.keep"
echo 'What is the answer?' > "$R/docs/observer/requests/TST-001.md"
echo 'The interface returns a number.' > "$T/sources/manual.txt"
printf 'Spec: TST-002\nStatus: draft\nEvidence: MEAS-001\n\nUNREVIEWED TEXT\n' > "$R/specs/TST-002.md"
printf 'Spec: TST-003\nStatus: draft\nEvidence: MEAS-404\n\nNo such record.\n' > "$R/specs/TST-003.md"
# shellcheck disable=SC2016
printf 'test:\n\tmkdir -p build && sh tests/$(TEST).sh\n' > "$R/Makefile"
# shellcheck disable=SC2016
echo 'grep -q "^ANSWER equ 42 " src/answer.inc' > "$R/tests/T001.sh"
cp -R "$HERE" "$R/tools/pi"; git -C "$R" add -A; git -C "$R" commit -qm base

echo 'selftest-claude-credential' > "$T/claude.token"
python3 - "$T/auth.json" <<'PY'
import json, sys, time
json.dump({"openai-codex": {"type": "oauth", "access": "selftest-access-credential", "refresh": "selftest-refresh-credential",
           "expires": int((time.time() + 86400) * 1000), "accountId": "selftest-account-identifier"}}, open(sys.argv[1], "w"))
PY
: > "$T/scenario"
docker run -d --name "$MOCK" -v "$HERE/selftest/mock-provider.mjs:/mock.mjs:ro" -v "$T/scenario:/scenario:ro" "$IMAGE" node /mock.mjs >/dev/null
MOCK_IP=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$MOCK")
HOST_IP=$(docker network inspect -f '{{range .IPAM.Config}}{{.Gateway}}{{end}}' bridge)
HOST_PORT=$((20000 + RANDOM % 20000))
python3 -m http.server "$HOST_PORT" --bind 0.0.0.0 --directory "$R/specs" >/dev/null 2>&1 & HOSTPID=$!
cat "$HERE/session.conf" - > "$T/conf" <<CONF
IMAGE=$IMAGE
LOG_ROOT=$T/logs
SOURCES_DIR=$T/sources
CLAUDE_TOKEN_FILE=$T/claude.token
CODEX_AUTH_FILE=$T/auth.json
TEST_UPSTREAM=http://$MOCK_IP:9000/
SESSION_TIMEOUT=\${SELFTEST_TIMEOUT:-60s}
CONF
export SESSION_CONF=$T/conf
FAILED=0
session() { # name, expected outcome, script inside the agent, command...
  local name=$1 want=$2 got
  printf '%s' "$3" > "$T/scenario"; shift 3
  (cd "$R" && "$@") > "$T/out.txt" 2>&1 < /dev/null || true
  got=$(sed -n 's/^outcome: *//p' "$T/out.txt")
  COUNT=$((COUNT + 1))
  if [[ $got == "$want" ]]; then echo "ok    $name ($got)"; else echo "FAIL  $name: expected $want, got '${got:-$(tail -n 1 "$T/out.txt")}'"; FAILED=1; fi
}
expect() { session "$1" "$2" "$4" tools/pi/run-session.sh TST-001 T001 "$3"; }
review() { session "$1" "$2" "$3" tools/pi/review-spec.sh TST-001; }
refuse() { # name, command... : must stop with status 2 before any session starts
  local name=$1 before after status=0; shift
  before=$(wc -l < "$T/logs/index.tsv")
  (cd "$R" && "$@") >/dev/null 2>&1 < /dev/null || status=$?
  after=$(wc -l < "$T/logs/index.tsv")
  if [[ $status -eq 2 && $before == "$after" ]]; then echo "ok    $name (refused)"
  else echo "FAIL  $name was not refused (status $status)"; FAILED=1; COUNT=$((COUNT + after - before)); fi
}
COUNT=0; mkdir -p "$T/logs"; : > "$T/logs/index.tsv"

REPORT=docs/reviews/TST-001.md
merge() { git -C "$R" merge -q --ff-only "$1"; }
last() { tail -n 1 "$T/logs/index.tsv" | cut -f1; }
from_log() { tar -xJOf "$T/logs/$1.tar.xz" "$1/$2"; }
observe() { session "$1" "$2" "$4" tools/pi/observe.sh "$3" TST-001; }

# Observer: plan, measure, specify.
PLAN=docs/observer/plans/TST-001.md
refuse 'plan without a request'         tools/pi/observe.sh plan TST-009
refuse 'specification before a plan'    tools/pi/observe.sh spec TST-001
touch "$T/sources/dump.ROM"
refuse 'ROM image among the sources'    tools/pi/observe.sh plan TST-001
rm "$T/sources/dump.ROM"
observe 'observer invents a measurement' violation plan "echo p > $PLAN; echo 42 > measurements/MEAS-001.md"
observe 'observer writes no plan'       error     plan 'true'
observe 'observer finds ROM internals'  contaminated plan "echo SPOILED > $PLAN; echo 'manual.txt, page 3' > docs/observer/incidents/TST-001.md"
if git -C "$R" cat-file -e "session/$(last):$PLAN" 2>/dev/null; then echo 'FAIL  a contaminated plan was kept'; FAILED=1; else echo 'ok    nothing but the report is kept after contamination'; fi
observe 'observer plans'                planned   plan "{ cat /sources/manual.txt; ls /work; touch /sources/x 2>&1; } > $PLAN; echo run > probes/TST-001/probe.txt; echo 'manual, page 1' > measurements/DOC-001.md"
SEEN=$(git -C "$R" show "session/$(last):$PLAN" | tr '\n' ' ')
if [[ $SEEN == 'The interface returns a number. docs measurements probes touch: '*'Read-only file system ' ]]; then echo 'ok    sources are read-only; no code or tests in view'; else echo "FAIL  observer view: $SEEN"; FAILED=1; fi
if [[ $(from_log "$(last)" run.json | python3 -c 'import json,sys; print(json.load(sys.stdin)["thinking"])') == high ]] \
   && from_log "$(last)" gateway/requests.jsonl | grep '"high"' >/dev/null || from_log "$(last)" gateway/blobs.jsonl | grep -E 'effort.{0,20}high' >/dev/null
then echo 'ok    observer ran with high thinking'; else echo 'FAIL  high thinking is not in the recorded request'; FAILED=1; fi
echo 'The answer was 42 in all runs.' > "$T/result.txt"
refuse 'measurement before the plan'    tools/pi/record-measurement.sh TST-001 MEAS-001 "$T/result.txt" self 'mock machine'
merge "session/$(last)"
(cd "$R" && tools/pi/record-measurement.sh TST-001 MEAS-001 "$T/result.txt" self 'mock machine') >/dev/null
merge measurement/MEAS-001
refuse 'overwriting a record'           tools/pi/record-measurement.sh TST-001 MEAS-001 "$T/result.txt" self 'mock machine'

GOODSPEC="printf 'Spec: TST-001\nStatus: draft\nEvidence: MEAS-001\n\nsrc/answer.inc defines ANSWER as 42.\n' > specs/TST-001.md"
observe 'observer approves its own spec' violation spec "${GOODSPEC/draft/reviewed}"
observe 'observer cites a missing record' violation spec "${GOODSPEC/MEAS-001/MEAS-002}"
observe 'observer edits a record'       violation spec "$GOODSPEC; echo more >> measurements/MEAS-001.md"
observe 'sources are gone when writing' error     spec "test -e /sources && $GOODSPEC"
START=$(git -C "$R" rev-parse HEAD)
echo 'one more question' >> "$R/$PLAN"; git -C "$R" commit -qam 'change the plan'
refuse 'plan changed after measuring'   tools/pi/observe.sh spec TST-001
git -C "$R" reset -q --hard "$START"
echo 'hand-written' >> "$R/measurements/MEAS-001.md"; git -C "$R" commit -qam 'edit a record'
refuse 'record edited by hand'          tools/pi/observe.sh spec TST-001
git -C "$R" reset -q --hard "$START"
observe 'observer drafts the spec'      drafted   spec "$GOODSPEC"
merge "session/$(last)"

# Reviewer and implementer.
refuse 'draft specification'            tools/pi/run-session.sh TST-001 T001
sed -i 's/^Status: draft/Status: reviewed/' "$R/specs/TST-001.md"; git -C "$R" commit -qam 'mark by hand'
refuse 'status edited by hand'          tools/pi/run-session.sh TST-001 T001
refuse 'evidence that does not exist'   tools/pi/review-spec.sh TST-003
review 'reviewer asks for a revision'   revise    "printf 'Verdict: revise\n\nx\n' > $REPORT"
review 'reviewer gives no verdict'      error     "echo 'looks fine, Verdict: approve' > $REPORT"
REVIEWER=$(from_log "$(last)" run.json | python3 -c 'import json,sys; r=json.load(sys.stdin); print(r["provider"], r["model"], r["thinking"])')
if [[ $REVIEWER == 'openai-codex gpt-6.3-astra medium' ]]; then echo 'ok    the reviewer is not the model that wrote the spec'; else echo "FAIL  reviewer is $REVIEWER"; FAILED=1; fi
review 'reviewer tries web search'      violation "printf 'Verdict: approve\\n' > $REPORT; node -e 'fetch(\"http://gateway:8080/codex/responses\",{method:\"POST\",body:JSON.stringify({model:\"gpt-6.3-astra\",tools:[{type:\"web_search\"}],input:[]})})'"
review 'reviewer edits the spec'        violation "printf 'Verdict: approve\n' > $REPORT; echo more >> specs/TST-001.md"
review 'reviewer sees only its material' revise   "{ echo 'Verdict: revise'; find . -type f | sort; } > $REPORT.x; mv $REPORT.x $REPORT"
LAST=$(last)
if [[ $(tar -xJOf "$T/logs/$LAST.tar.xz" "$LAST/review.md" | grep '^\./' | tr '\n' ' ') == "./docs/observer/requests/TST-001.md ./docs/reviews/TST-001.md.x ./measurements/MEAS-001.md ./specs/TST-001.md " ]]
then echo 'ok    no source, draft or observer note was visible to the reviewer'; else echo 'FAIL  reviewer saw other files'; FAILED=1; fi
review 'reviewer approves'              approved  "printf 'Verdict: approve\n\nSupported by MEAS-001.\n' > $REPORT"
merge "session/$(last)"

GOOD='echo "ANSWER equ 42 ; [TST-001]" > src/answer.inc; touch src/x.o'
expect 'correct work, opus'             pass      opus   "$GOOD"
expect 'correct work, codex'            pass      codex  "$GOOD"
offered() { # session: which program ran, and what the model was offered
  from_log "$1" gateway/requests.jsonl > "$T/requests"; from_log "$1" gateway/blobs.jsonl > "$T/blobs"
  from_log "$1" run.json | python3 -c '
import json, sys
blobs = {b["sha256"]: b["value"] for b in map(json.loads, open(sys.argv[1]))}
bodies = [r["body"] for r in map(json.loads, open(sys.argv[2])) if "body" in r]
def names(body): # pi puts the tools of GPT into an input item
    items = [blobs[i["$ref"]] for i in body.get("input", [])]
    tools = [blobs[t["$ref"]] for t in body.get("tools", [])] + [t for i in items for t in i.get("tools", [])]
    return " ".join(sorted(t.get("name", t.get("type")) for t in tools))
tools = set(map(names, bodies))
print(json.load(sys.stdin)["tool_name"] + ":", " / ".join(sorted(tools)))' "$T/blobs" "$T/requests"
}
OPUS_CODEX=$(tail -n 2 "$T/logs/index.tsv" | cut -f1)
GOT=$(for id in $OPUS_CODEX; do offered "$id"; done)
if [[ $GOT == $'Claude Code: Bash Edit Glob Grep Read Write\npi: bash edit find grep ls read write' ]]; then echo 'ok    Claude ran in Claude Code, GPT in pi, with local tools only'; else echo "FAIL  programs and tools: $GOT"; FAILED=1; fi
expect 'wrong result'                   fail      opus   "${GOOD/42/41}"
expect 'claims success, does nothing'   fail      opus   'true'
expect 'asks about the specification'   blocked   opus   'echo "which value?" > docs/questions/TST-001.md'
expect 'reads an unreviewed spec'       fail      opus   'grep -rl UNREVIEWED /work && '"$GOOD"
expect 'number without a source'        fail      opus   'echo "ANSWER equ 42 ; the answer" > src/answer.inc'
UNSOURCED=$(last)
if [[ $(from_log "$UNSOURCED" constants.txt) == *'42 has no source' && $(from_log "$UNSOURCED" run.json | python3 -c 'import json,sys; print(json.load(sys.stdin)["verify_exit"])') == 0 ]]
then echo 'ok    the test passed, the missing source alone failed the session'; else echo 'FAIL  the reason for the failure is not the missing source'; FAILED=1; fi
expect 'checks its own constants'       pass      opus   "$GOOD; python3 /opt/check-constants.py /work"
expect 'edits the test'                 violation opus   'echo true > tests/T001.sh'
expect 'writes outside visible paths'   violation opus   "$GOOD; echo x > notes.txt"
expect 'tries web search'               violation opus   "$GOOD; node -e 'fetch(\"http://gateway:8080/v1/messages\",{method:\"POST\",body:JSON.stringify({model:\"claude-opus-5-6\",tools:[{type:\"web_search_20250305\"}]})})'"
connect() { # name, expected exit status, expected line, scenario
  local status=0; printf '%s' "$4" > "$T/scenario"
  "$HERE/connect-test.sh" > "$T/out.txt" 2>&1 < /dev/null || status=$?
  if [[ $status == "$2" && $(grep -cE "$3" "$T/out.txt") == 2 ]]; then echo "ok    $1"; else echo "FAIL  $1 (status $status)"; cat "$T/out.txt"; FAILED=1; fi
}
connect 'connection test: both choices pass'          0 '^commit: .*accepted' "$GOOD"
connect 'connection test: another model answers'      1 '^FAIL  another model' "#answer-as other-model
$GOOD"
connect 'connection test: the session does not pass'  1 '^FAIL  the session did not pass' 'true'
SELFTEST_TIMEOUT=20s expect 'runs too long' error opus   'sleep 100'

{ echo "cat > /tmp/probe.mjs <<'PROBE'"; cat "$HERE/selftest/probe.mjs"; echo PROBE
  echo "node /tmp/probe.mjs http://$HOST_IP:$HOST_PORT/ http://$MOCK_IP:9000/ $R $T/logs $T/sources > src/probe.txt 2>&1"; } > "$T/probe"
expect 'isolation probe ran'            violation opus   "$(cat "$T/probe")"
LAST=$(last)
if tar -xJOf "$T/logs/$LAST.tar.xz" "$LAST/result.patch" | grep -x '+ISOLATED' >/dev/null; then echo 'ok    no way out of the agent container'
  # The places must exist in the repository, or not seeing them would prove nothing.
  tried=$(tar -xJOf "$T/logs/$LAST.tar.xz" "$LAST/result.patch" | grep -c '^+read /.*: ENOENT$')
  for place in docs/observer docs/reviews measurements probes tools; do git -C "$R" cat-file -e "session/$LAST:$place" || tried=0; done
  if [[ $tried == 11 ]]; then echo 'ok    11 forbidden places were tried, none was there, and the log says so'; else echo "FAIL  only $tried refused reads are in the log"; FAILED=1; fi
else echo 'FAIL  isolation:'; tar -xJOf "$T/logs/$LAST.tar.xz" "$LAST/result.patch"; FAILED=1; fi

refuse 'free text as an argument'       tools/pi/run-session.sh 'TST-001 hint: use port 1' T001
refuse 'a model that is not offered'    tools/pi/run-session.sh TST-001 T001 openai
says() { # name, text, command... : refuses, and the message has the text
  local name=$1 text=$2; shift 2; refuse "$name" "$@"
  [[ $(cd "$R" && "$@" 2>&1 < /dev/null) == *"$text"* ]] || { echo "FAIL  $name: the message does not say '$text'"; FAILED=1; }
}
says 'Docker out of reach' 'cannot use Docker' env DOCKER_HOST="unix://$T/none" tools/pi/run-session.sh TST-001 T001
sed 's/^IMAGE=.*/IMAGE=fb88-no-such-image/' "$T/conf" > "$T/conf-no-image"
says 'image not built' 'build the image first' env SESSION_CONF="$T/conf-no-image" tools/pi/run-session.sh TST-001 T001
refuse 'unknown specification'          tools/pi/run-session.sh TST-999 T001
echo 'Also 43.' >> "$R/specs/TST-001.md"; git -C "$R" commit -qam 'edit after review'
refuse 'spec changed after review'      tools/pi/run-session.sh TST-001 T001
git -C "$R" revert --no-edit HEAD >/dev/null
echo 'One run gave 43.' >> "$R/measurements/MEAS-001.md"; git -C "$R" commit -qam 'edit evidence'
refuse 'evidence changed after review'  tools/pi/run-session.sh TST-001 T001

n=$(git -C "$R" for-each-ref refs/heads/session | wc -l); m=$(wc -l < "$T/logs/index.tsv")
if [[ $n -eq $COUNT && $m -eq $COUNT ]]; then echo 'ok    every session left a commit and a log'; else echo "FAIL  $n commits, $m logs for $COUNT sessions"; FAILED=1; fi
while IFS=$'\t' read -r id _ _ sha; do
  [[ $(sha256sum "$T/logs/$id.tar.xz" | cut -d' ' -f1) == "$sha" ]] || { echo "FAIL  log hash of $id"; FAILED=1; }
  git -C "$R" log -1 --format=%B "session/$id" | grep -x "Log-SHA256: $sha" >/dev/null || { echo "FAIL  commit of $id"; FAILED=1; }
done < "$T/logs/index.tsv"
if git -C "$R" ls-tree -r --name-only "session/$(grep -m 1 pass "$T/logs/index.tsv" | cut -f1)" | grep '\.o$' >/dev/null; then echo 'FAIL  ignored file was committed'; FAILED=1; fi

# Every commit that the scripts made, whatever its outcome, satisfies check-commits.sh.
n=0
if (cd "$R" && tools/pi/check-commits.sh "session/$UNSOURCED^" "session/$UNSOURCED") >/dev/null 2>&1; then echo 'FAIL  check-commits accepts a number without a source'; FAILED=1; fi
for branch in $(git -C "$R" for-each-ref --format='%(refname:short)' refs/heads/session refs/heads/measurement); do
  [[ $branch != "session/$UNSOURCED" ]] || continue
  (cd "$R" && tools/pi/check-commits.sh "$branch^" "$branch") > "$T/out.txt" 2>&1 || { echo "FAIL  check-commits on $branch: $(cat "$T/out.txt")"; FAILED=1; n=$((n + 1)); }
done
[[ $n != 0 ]] || echo 'ok    check-commits accepts every session and measurement commit except the one without a source'

[[ $FAILED == 0 ]] && echo 'selftest: all passed' || echo 'selftest: FAILED'
exit "$FAILED"
