# Shared by the other scripts in this folder. Sourced, not executed.
# shellcheck shell=bash
set -Eeuo pipefail
export LC_ALL=C

die() { echo "${0##*/}: $*" >&2; exit 2; }
g() { git -C "$REPO" "$@"; }

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO=$(git rev-parse --show-toplevel) || die "run this inside the main repository"
# shellcheck source=session.conf
source "${SESSION_CONF:-$HERE/session.conf}"
GIT_DIR_ABS=$(g rev-parse --absolute-git-dir)

# prepare MODEL_CHOICE BASE_REF THINKING: check tools, credentials and the base commit.
prepare() {
THINKING=$3
case $1 in
  opus)  PROVIDER=anthropic;    MODEL=claude-opus-5-6; SECRET=$CLAUDE_TOKEN_FILE ;;
  codex) PROVIDER=openai-codex;  MODEL=gpt-6.3-astra;   SECRET=$CODEX_AUTH_FILE ;;
  *) die "unknown model choice: $1" ;;
esac
for tool in docker git python3 sha256sum tar timeout xz; do
  command -v "$tool" >/dev/null || die "$tool is not installed"
done
[[ -r $SECRET ]] || die "credential file is missing: $SECRET"
if [[ $PROVIDER == openai-codex ]]; then
  python3 - "$SECRET" <<'PY' || die "the ChatGPT login expires within 2 hours or is missing; see README.md"
import json, sys, time
login = json.load(open(sys.argv[1]))["openai-codex"]
sys.exit(0 if login["accountId"] and login["expires"] / 1000 > time.time() + 7200 else 1)
PY
fi
LOG_ROOT=$(mkdir -p "$LOG_ROOT" && cd "$LOG_ROOT" && pwd)
[[ $LOG_ROOT/ != "$REPO"/* ]] || die "LOG_ROOT must be outside the main repository"
BASE=$(g rev-parse --verify "$2^{commit}") || die "no such commit: $2"
docker version >/dev/null 2>&1 || die "cannot use Docker from this shell; is it running, and is 'docker' among the groups that 'id' shows?"
IMAGE_ID=$(docker image inspect --format '{{.Id}}' "$IMAGE") || die "build the image first"
}

# --- Specifications ------------------------------------------------------------

valid_spec_id() { [[ $1 =~ ^[A-Z][A-Z0-9]*-[0-9]{3,}$ ]] || die "bad specification ID: '$1'"; }

# plan_digest SPEC: covers the measurement plan and its probe programs at BASE.
plan_digest() {
  g ls-tree -r "$BASE" -- "docs/observer/plans/$1.md" "probes/$1" | sha256sum | cut -d' ' -f1
}

# measured MEAS-ID: was the record written by record-measurement.sh and left alone
# since? A measurement record that a model or an editor wrote is not evidence.
measured() {
  local message
  message=$(g log -1 --format=%B "$BASE" -- "measurements/$1.md")
  grep -x "Measurement: $1" <<<"$message" >/dev/null && grep -x 'Tool: none' <<<"$message" >/dev/null
}

field() { sed -n "s/^$2: *//p" <<<"$1" | head -n 1; }

# load_spec SPEC: read it at BASE and check that every evidence record exists.
load_spec() {
  valid_spec_id "$1"
  SPEC_TEXT=$(g show "$BASE:specs/$1.md" 2>/dev/null) || die "specs/$1.md is not committed at $BASE"
  [[ $(field "$SPEC_TEXT" Spec) == "$1" ]] || die "$1 has no matching 'Spec:' line"
  EVIDENCE=$(field "$SPEC_TEXT" Evidence)
  [[ $EVIDENCE =~ ^[A-Z]+-[0-9]{3,}(,\ *[A-Z]+-[0-9]{3,})*$ ]] || die "$1 has no usable 'Evidence:' line"
  local id
  EVIDENCE_FILES=()
  for id in ${EVIDENCE//,/ }; do
    g cat-file -e "$BASE:measurements/$id.md" 2>/dev/null || die "$1 cites $id, but measurements/$id.md is not committed"
    [[ $id != MEAS-* ]] || measured "$id" || die "$id was not recorded with record-measurement.sh, or was edited"
    EVIDENCE_FILES+=("measurements/$id.md")
  done
}

# spec_digest: covers the specification and its evidence, not the review fields.
spec_digest() {
  local file
  {
    grep -vE '^(Status|Review|Review-SHA256):' <<<"$SPEC_TEXT"
    for file in "${EVIDENCE_FILES[@]}"; do g rev-parse "$BASE:$file"; done
  } | sha256sum | cut -d' ' -f1
}

# reviewed: is the loaded specification approved by a review session in the
# history of BASE, and unchanged since? Prints the reason if not.
reviewed() {
  local review message
  [[ $(field "$SPEC_TEXT" Status) == reviewed ]] || { echo "Status is not 'reviewed'"; return 1; }
  review=$(field "$SPEC_TEXT" Review)
  [[ $review =~ ^[A-Za-z0-9-]+$ ]] || { echo "no review session is named"; return 1; }
  [[ $(field "$SPEC_TEXT" Review-SHA256) == "$(spec_digest)" ]] || { echo "changed after the review"; return 1; }
  message=$(g log -1 --format=%B --fixed-strings --grep="Session: $review" "$BASE")
  grep -x 'Role: spec-reviewer' <<<"$message" >/dev/null \
    && grep -x "Spec: $(field "$SPEC_TEXT" Spec)" <<<"$message" >/dev/null \
    && grep -x "Session: $review" <<<"$message" >/dev/null \
    && grep -x 'Outcome: approved' <<<"$message" >/dev/null \
    || { echo "review session $review is not in the history"; return 1; }
}

# approved_specs [EXCEPT]: paths of the specifications with a valid approval.
approved_specs() {
  local file id
  while IFS= read -r file; do
    id=$(basename "$file" .md)
    if [[ $id != "${1:-}" ]] && (load_spec "$id" && reviewed) >/dev/null 2>&1; then echo "$file"; fi
  done < <(g ls-tree -r --name-only "$BASE" -- specs)
}

# --- Session -------------------------------------------------------------------

# open_session NAME: allocate the ID, the log directory and the cleanup handler.
open_session() {
ID=$(date -u +%Y%m%dT%H%M%SZ)-$1-$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')
OUT=$LOG_ROOT/$ID
TMP=$(mktemp -d)
mkdir -p "$OUT"/{pi,gateway} "$TMP"/{work,agent,verify}
NET=fb88-$ID; GW=fb88-gw-$ID; AGENT=fb88-agent-$ID; VERIFY=fb88-verify-$ID
cleanup() {
  # An interrupted session is still a session: keep its log and list it.
  if [[ -d $OUT ]]; then printf '%s\tinterrupted\t%s\t-\n' "$ID" "$MODEL" >> "$LOG_ROOT/index.tsv"; fi
  docker rm -f "$AGENT" "$VERIFY" "$GW" >/dev/null 2>&1 || true
  docker network rm "$NET" >/dev/null 2>&1 || true
  rm -rf "$TMP"
}
trap cleanup EXIT

}

# export_paths PATH...: copy existing paths of BASE into the work folder, without .git.
export_paths() {
present=()
local path
for path in "$@"; do
  if g cat-file -e "$BASE:$path" 2>/dev/null; then present+=("$path"); fi
done
g archive "$BASE" -- "${present[@]}" | tar -x -C "$TMP/work"
}

# The only tools of Claude Code that a session gets. All of them work in the container.
CLAUDE_TOOLS=Read,Write,Edit,Bash,Grep,Glob

# run_agent: run one agent, without memory, on $OUT/task.md in the isolated work folder.
run_agent() {
cp "$HERE"/agent/* "$TMP/agent/"
(cd "$TMP/work" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$OUT/input.sha256"
(cd "$HERE" && find . -type f -not -path './.git/*' -print0 | sort -z | xargs -0 sha256sum) > "$OUT/runner.sha256"

# "internal" removes the route out; "isolated" also removes the host's own address
# from the bridge, so services on this machine are not reachable either.
docker network create --internal \
  -o com.docker.network.bridge.gateway_mode_ipv4=isolated "$NET" >/dev/null

LOCKED=(--user "$(id -u):$(id -g)" --cap-drop ALL --security-opt no-new-privileges
        --read-only --tmpfs /tmp:exec --env HOME=/tmp --pids-limit 512 --memory 4g)

docker create --name "$GW" "${LOCKED[@]}" \
  --env GW_PROVIDER="$PROVIDER" --env GW_MODEL="$MODEL" --env GW_LOG=/gwlog \
  --env GW_SECRET_FILE=/secret --env GW_MAX_REQUESTS="$MAX_REQUESTS" \
  --env GW_TEST_UPSTREAM="${TEST_UPSTREAM:-}" \
  --mount "type=bind,src=$SECRET,dst=/secret,readonly" \
  --mount "type=bind,src=$OUT/gateway,dst=/gwlog" \
  "$IMAGE_ID" node /opt/gateway.mjs >/dev/null
docker network connect --alias gateway "$NET" "$GW"
docker start "$GW" >/dev/null
for _ in $(seq 50); do
  GW_STATE=$(docker logs "$GW" 2>&1)
  [[ $GW_STATE != *'gateway ready'* ]] || break
  sleep 0.2
done
[[ $GW_STATE == *'gateway ready'* ]] || die "gateway did not start: $GW_STATE"

# Claude runs in Claude Code, the other model in pi. Both get the address of the gateway
# and a placeholder; the gateway puts the real token in its place.
if [[ $PROVIDER == anthropic ]]; then
  TOOL_NAME='Claude Code'; VERSION_CMD=(claude --version)
  AGENT_INPUT=$OUT/task.md
  AGENT_ENV=(--env ANTHROPIC_BASE_URL=http://gateway:8080 --env CLAUDE_CODE_OAUTH_TOKEN=sk-ant-oat01-placeholder
             --env CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 --env CLAUDE_CODE_DISABLE_AUTO_MEMORY=1
             --env CLAUDE_CODE_DISABLE_BACKGROUND_TASKS=1 --env DISABLE_AUTO_COMPACT=1
             --env ENABLE_TOOL_SEARCH=false)
  # No settings, CLAUDE.md, skills, hooks, plugins or MCP servers. The container is the
  # sandbox, so no permission is asked for. The transcript goes to stdout.txt.
  AGENT_CMD=(claude -p --safe-mode --setting-sources '' --strict-mcp-config --disable-slash-commands
             --no-session-persistence --dangerously-skip-permissions --tools "$CLAUDE_TOOLS"
             --model "$MODEL" --effort "$THINKING" --output-format stream-json --verbose)
else
  TOOL_NAME=pi; VERSION_CMD=(pi --version)
  AGENT_INPUT=/dev/null
  AGENT_ENV=(--env PI_OFFLINE=1)
  AGENT_CMD=(pi -p --offline --agent-dir /agent --session-dir /log
             -nc -ne -ns -np -na --no-themes --no-mcp --tools read,bash,edit,write,grep,find,ls
             --provider "$PROVIDER" --model "$MODEL" --thinking "$THINKING" @/task.md)
fi
VERSION=$(docker run --rm --network none "${LOCKED[@]}" "$IMAGE_ID" "${VERSION_CMD[@]}" 2>/dev/null | tail -n 1)
VERSION=${VERSION%% *}

STARTED=$(date -u +%Y-%m-%dT%H:%M:%SZ)
set +e
timeout --kill-after=30s "$SESSION_TIMEOUT" \
  docker run -i --name "$AGENT" --network "$NET" --dns 127.0.0.1 "${LOCKED[@]}" "${AGENT_ENV[@]}" \
    --mount "type=bind,src=$TMP/work,dst=/work" \
    --mount "type=bind,src=$TMP/agent,dst=/agent" \
    --mount "type=bind,src=$OUT/pi,dst=/log" \
    --mount "type=bind,src=$OUT/task.md,dst=/task.md,readonly" \
    ${EXTRA_MOUNTS[@]+"${EXTRA_MOUNTS[@]}"} \
    "$IMAGE_ID" "${AGENT_CMD[@]}" \
    > "$OUT/stdout.txt" 2> "$OUT/stderr.txt" < "$AGENT_INPUT"
AGENT_EXIT=$?
set -e
docker rm -f "$AGENT" >/dev/null 2>&1 || true
docker stop --time 10 "$GW" >/dev/null 2>&1 || true
ENDED=$(date -u +%Y-%m-%dT%H:%M:%SZ)

}

# changed_files: work files that were added, changed or removed, one path per line.
changed_files() {
  (cd "$TMP/work" && find . \( -type f -o -type l \) -print0 | sort -z | xargs -0 -r sha256sum 2>/dev/null) > "$TMP/after" || true
  (cd "$TMP/work" && find . -type l) | sed 's|^\./||'
  sort "$OUT/input.sha256" > "$TMP/a"; sort "$TMP/after" > "$TMP/b"
  comm -3 "$TMP/a" "$TMP/b" | sed -E 's|^\t?[0-9a-f]+  \./||' | sort -u
}

# refused_requests: gateway refusals other than the request limit.
refused_requests() {
  grep '"refused"' "$OUT/gateway/requests.jsonl" 2>/dev/null | grep -v '"request limit reached"' || true
}

# files_outside PATH...: files in the work folder that are not under any PATH.
files_outside() {
python3 - "$TMP/work" "$@" <<'PY'
import os, sys
root, visible = sys.argv[1], sys.argv[2:]
for folder, dirs, files in os.walk(root):
    for name in files + [d for d in dirs if os.path.islink(os.path.join(folder, d))]:
        path = os.path.relpath(os.path.join(folder, name), root)
        if not any(path == v or path.startswith(v + "/") for v in visible):
            print(path)
PY
}

# close_session ROLE OUTCOME TREE: write run.json, archive the log, commit.
close_session() {
ROLE=$1; OUTCOME=$2; TREE=$3
TEST=${TEST:-}; VERIFY_LINE=${VERIFY_LINE:-}; VERIFY_EXIT=${VERIFY_EXIT:-null}
export TEST_UPSTREAM=${TEST_UPSTREAM:-}
export ROLE ID SPEC TEST EVIDENCE PROVIDER MODEL THINKING BASE TREE IMAGE_ID TOOL_NAME VERSION STARTED ENDED \
       AGENT_EXIT VERIFY_EXIT OUTCOME VERIFY_LINE
python3 - "$OUT" "$SECRET" <<'PY' || die "record failed; the unpacked log stays in $OUT"
import hashlib, json, os, pathlib, sys
out = pathlib.Path(sys.argv[1])
secret = pathlib.Path(sys.argv[2]).read_text().strip()
secrets = [secret]
if secret.startswith("{"):
    secrets = [v for v in json.loads(secret)["openai-codex"].values() if isinstance(v, str) and len(v) > 20]
for p in out.rglob("*"):
    if p.is_file() and any(s.encode() in p.read_bytes() for s in secrets):
        sys.exit(f"credential found in {p}; do not publish it")
env = os.environ
sha = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
requests = out / "gateway/requests.jsonl"
rows = [json.loads(x) for x in requests.read_text().splitlines()] if requests.exists() else []
run = {k.lower(): env[k] for k in (
    "ROLE", "ID", "SPEC", "TEST", "EVIDENCE", "PROVIDER", "MODEL", "THINKING", "BASE", "TREE",
    "IMAGE_ID", "TOOL_NAME", "VERSION", "STARTED", "ENDED", "OUTCOME")}
if env["TEST_UPSTREAM"]:
    run["test_upstream"] = env["TEST_UPSTREAM"]
run["verify_command"] = env["VERIFY_LINE"]
run["agent_exit"] = int(env["AGENT_EXIT"])
run["verify_exit"] = json.loads(env["VERIFY_EXIT"])
run["model_requests"] = sum("body" in r for r in rows)
run["refused_requests"] = [r["refused"] for r in rows if "refused" in r]
run["files"] = {str(p.relative_to(out)): sha(p) for p in sorted(out.rglob("*")) if p.is_file()}
(out / "run.json").write_text(json.dumps(run, indent=2) + "\n")
PY

tar -C "$LOG_ROOT" --sort=name -c "$ID" | xz -9 > "$OUT.tar.xz"
LOG_SHA=$(sha256sum "$OUT.tar.xz" | cut -d' ' -f1)
rm -rf "$OUT"
printf '%s\t%s\t%s\t%s\n' "$ID" "$OUTCOME" "$MODEL" "$LOG_SHA" >> "$LOG_ROOT/index.tsv"

local commit
commit=$(g commit-tree "$TREE" -p "$BASE" <<MSG
$SPEC: $ROLE session ($OUTCOME)

Role: $ROLE
Spec: $SPEC
Evidence: $EVIDENCE
Session: $ID
Tool: $TOOL_NAME $VERSION, $PROVIDER/$MODEL, $THINKING
${TEST:+Test: $TEST
}Outcome: $OUTCOME
Log-SHA256: $LOG_SHA
MSG
)
g update-ref "refs/heads/session/$ID" "$commit" ''

echo "outcome: $OUTCOME"
echo "branch:  session/$ID"
echo "log:     $OUT.tar.xz"
}
