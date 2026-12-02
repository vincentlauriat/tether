#!/bin/bash
# End-to-end Mac approvals (epic-multi-agent-cockpit story 2) against a smoke tetherd. Never touches the owner's setup:
# tetherd runs with --data-dir in a temp dir, --keystore memory, --no-bonjour, --loopback-only, HOME and SHELL in the
# temp dir; the app runs with -TetherSocketPath (that tetherd), -TetherManageHost NO (never registers the LaunchAgent)
# and -TetherNotifications off (never asks for or posts a notification).
#
# A paired "Test iPhone" (ApprovalE2EHelperTests: pairs over TLS with an in-memory identity and stays connected, so
# the host has a remote device and raises Approvals, AD-10) and the Mac app answer real Claude Code PermissionRequests
# that a session posts to the hook listener from inside its PTY, with the token the host exported into it. The Mac
# answers through its DEBUG driver (-TetherScriptDir: `ApprovalCardModel.tap`, the path of the card's buttons and
# ⌘⏎/⌘⌫) and reports what its cards and Inbox show (approvals.txt).
#   1. the Mac approves: the hook's HTTP answer is exactly the allow JSON, the card reads "Approved on Smoke Mac at …"
#      without buttons, the phone's late answer gets approval.not_pending (screenshots mac-approval-1-pending.png,
#      mac-approval-2-approved.png);
#   2. the Mac denies: exactly the deny JSON;
#   3. the phone approves first: the Mac's card reads "Already approved on Test iPhone at …" with no buttons
#      (mac-approval-3-answered-elsewhere.png);
#   4. a relaunched app rebuilds the three answers as greyed history from the host's events (mac-approval-4-history.png).
#
# Usage: Scripts/e2e-mac-approvals.sh --shots DIR [--app PATH] [--tsp-port N] [--hook-port N]
#   Build TetherMac (Debug) first. PATH defaults to TetherMac.app in xcodebuild's products.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP=""
SHOTS=""
TSP_PORT=17391
HOOK_PORT=17392

while [ $# -gt 0 ]; do
    case "$1" in
        --app) APP="$2"; shift 2 ;;
        --shots) SHOTS="$2"; shift 2 ;;
        --tsp-port) TSP_PORT="$2"; shift 2 ;;
        --hook-port) HOOK_PORT="$2"; shift 2 ;;
        -h|--help) sed -n '2,23p' "$0"; exit 0 ;;
        *) echo "e2e: unknown argument $1" >&2; exit 2 ;;
    esac
done
[ -n "$SHOTS" ] || { echo "e2e: --shots DIR is required" >&2; exit 2; }
mkdir -p "$SHOTS"

if [ -z "$APP" ]; then
    APP="$(xcodebuild -project "$ROOT/Tether.xcodeproj" -scheme TetherMac -destination 'platform=macOS' \
        -showBuildSettings -json 2>/dev/null | python3 -I -c '
import json, sys
for target in json.load(sys.stdin):
    settings = target["buildSettings"]
    if settings.get("TARGET_NAME") == "TetherMac":
        print(settings["BUILT_PRODUCTS_DIR"] + "/TetherMac.app")
        break
')"
fi
BINARY="$APP/Contents/MacOS/tetherd"
[ -x "$BINARY" ] && [ -x "$APP/Contents/MacOS/TetherMac" ] || { echo "e2e: no TetherMac.app at '$APP'" >&2; exit 1; }

WORK="$(mktemp -d /tmp/tmap.XXXXXX)"   # short: the socket path must fit in sun_path (103 bytes)
SOCKET="$WORK/d.sock"
SCRIPT="$WORK/script"
PID=""
APP_PID=""
PHONE_PID=""
stop_app() {
    if [ -n "$APP_PID" ] && kill -0 "$APP_PID" 2>/dev/null; then
        kill -TERM "$APP_PID"; sleep 1; kill -KILL "$APP_PID" 2>/dev/null || true
    fi
    APP_PID=""
}
cleanup() {
    touch "$WORK/phone-stop" 2>/dev/null || true
    stop_app
    if [ -n "$PHONE_PID" ] && kill -0 "$PHONE_PID" 2>/dev/null; then
        sleep 2; kill -TERM "$PHONE_PID" 2>/dev/null || true
        pkill -f "TETHER_E2E_PHONE_DIR=$WORK" 2>/dev/null || true
    fi
    if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then kill -TERM "$PID"; sleep 1; kill -KILL "$PID" 2>/dev/null || true; fi
    rm -rf "$WORK"
}
trap cleanup EXIT

mkdir -p "$WORK/home" "$WORK/data" "$WORK/api" "$SCRIPT"
chmod 700 "$WORK/data"
printf '{"prevent_idle_sleep": false}\n' > "$WORK/data/host.json"

env -i HOME="$WORK/home" SHELL=/bin/sh PATH=/usr/bin:/bin:/usr/sbin:/sbin LANG=en_US.UTF-8 TMPDIR="$WORK" \
    "$BINARY" --data-dir "$WORK/data" --socket "$SOCKET" --tsp-port "$TSP_PORT" --hook-port "$HOOK_PORT" \
    --keystore memory --no-bonjour --loopback-only --host-name "Smoke Mac" > "$WORK/tetherd.out" 2>&1 &
PID=$!
for _ in $(seq 1 50); do
    [ -S "$SOCKET" ] && break
    kill -0 "$PID" 2>/dev/null || { echo "e2e: tetherd exited early" >&2; cat "$WORK/tetherd.out" >&2; exit 1; }
    sleep 0.2
done
[ -S "$SOCKET" ] || { echo "e2e: no socket after 10 s" >&2; exit 1; }
echo "e2e: tetherd pid $PID, hook listener 127.0.0.1:$HOOK_PORT"

wait_for() { # wait_for SECONDS DESCRIPTION COMMAND...
    local seconds="$1" what="$2"; shift 2
    for _ in $(seq 1 $((seconds * 5))); do "$@" && return 0; sleep 0.2; done
    echo "e2e: timed out waiting for $what" >&2
    [ -f "$SCRIPT/approvals.txt" ] && { echo "--- approvals.txt" >&2; cat "$SCRIPT/approvals.txt" >&2; }
    [ -f "$WORK/phone.json" ] && { echo "--- phone.json" >&2; cat "$WORK/phone.json" >&2; echo >&2; }
    exit 1
}

# One session that posts PermissionRequest n when $WORK/go<n> appears, keeping each HTTP answer (body, status).
BODY1='{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"npm test -- --run approvals","description":"Run the approval tests"}}'
BODY2='{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"rm -rf build/","description":"Delete the build folder"}}'
BODY3='{"hook_event_name":"PermissionRequest","tool_name":"Write","tool_input":{"file_path":"README.md","content":"# Tether\n"}}'
for n in 1 2 3; do eval "printf '%s' \"\$BODY$n\"" > "$WORK/body$n.json"; done
LOOP="for n in 1 2 3; do while [ ! -f '$WORK/go'\$n ]; do sleep 0.2; done; \
/usr/bin/curl -s -m 600 -o '$WORK/resp'\$n -w '%{http_code}' -X POST -H \"Authorization: Bearer \$TETHER_HOOK_TOKEN\" \
-H \"X-Tether-Session: \$TETHER_SESSION_ID\" -H 'Content-Type: application/json' --data-binary @'$WORK/body'\$n.json \
http://127.0.0.1:$HOOK_PORT/v1/claude/permission > '$WORK/code'\$n; done; sleep 3600"
ARGV="$(python3 -I -c 'import json,sys; print(json.dumps(["/bin/sh","-c",sys.argv[1]]))' "$LOOP")"
rm -f "$WORK/out"
TETHER_E2E_SOCKET="$SOCKET" TETHER_E2E_ACTION=create TETHER_E2E_OUT="$WORK/out" TETHER_E2E_NAME="api" \
    TETHER_E2E_CWD="$WORK/api" TETHER_E2E_ARGV="$ARGV" \
    swift test --package-path "$ROOT/Packages/TetherClient" --filter PairingE2EHelperTests > "$WORK/helper.out" 2>&1 \
    || { tail -30 "$WORK/helper.out" >&2; echo "e2e: could not create the session" >&2; exit 1; }
echo "e2e: session api $(cat "$WORK/out")"

# The phone: pairs, connects over mTLS, stays until phone-stop. Started after every other `swift test` helper:
# SwiftPM holds the package's build lock for the whole run.
TETHER_E2E_SOCKET="$SOCKET" TETHER_E2E_PHONE_DIR="$WORK" \
    swift test --package-path "$ROOT/Packages/TetherClient" --filter ApprovalE2EHelperTests > "$WORK/phone.out" 2>&1 &
PHONE_PID=$!
wait_for 300 "the phone helper to pair and connect" test -s "$WORK/phone-ready"
echo "e2e: Test iPhone paired and connected"

mac_line() { grep -q "$1" "$SCRIPT/approvals.txt" 2>/dev/null; }

launch_app() { # launch_app LOGNAME
    rm -f "$SCRIPT/approvals.txt"
    "$APP/Contents/MacOS/TetherMac" -TetherSocketPath "$SOCKET" -TetherManageHost NO -TetherOpenOnLaunch cockpit \
        -TetherNotifications off -TetherScriptDir "$SCRIPT" -ApplePersistenceIgnoreState YES > "$WORK/$1" 2>&1 &
    APP_PID=$!
    wait_for 60 "the app to connect" mac_line "^connected	true"
}

# capture FILE: the cockpit window as the WindowServer draws it (needs Screen Recording).
capture() {
    local id
    id="$(swift "$ROOT/Scripts/fixtures/window-id.swift" "$APP_PID" Cockpit 2>/dev/null || true)"
    if [ -n "$id" ]; then screencapture -x -o -l "$id" "$1" 2>/dev/null || true; fi
    if [ -s "$1" ]; then cp "$1" "$SHOTS/$(basename "$1")"; echo "e2e: screenshot $SHOTS/$(basename "$1")"; \
    else echo "e2e: no screenshot $(basename "$1") (Screen Recording not granted?)"; fi
}

mac() { printf '%s\n' "$1" > "$SCRIPT/command.tmp"; mv "$SCRIPT/command.tmp" "$SCRIPT/command"; }
phone() { printf '%s\n' "$1" > "$WORK/phone-command.tmp"; mv "$WORK/phone-command.tmp" "$WORK/phone-command"; }
# The newest request id the phone received (n-th request overall).
request_id() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1]))["requests"]; print(r[int(sys.argv[2])-1]["request_id"] if len(r)>=int(sys.argv[2]) else "")' "$WORK/phone.json" "$1"; }
has_request() { [ -n "$(request_id "$1")" ]; }

check_body() { # check_body N allow|deny: the hook's HTTP answer, parsed
    python3 -I - "$WORK/resp$1" "$WORK/code$1" "$2" <<'PY'
import json, sys
body = json.load(open(sys.argv[1]))
code = open(sys.argv[2]).read().strip()
want = {"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": {"behavior": sys.argv[3]}}}
assert code == "200", f"HTTP {code}"
assert body == want, f"hook answer {body}, expected {want}"
print(f"e2e: hook answer {json.dumps(body, sort_keys=True)} (HTTP {code})")
PY
}

launch_app app1.out

# 1. The Mac approves; the phone's late answer is refused.
touch "$WORK/go1"
wait_for 20 "request 1 on the phone" has_request 1
RID1="$(request_id 1)"
wait_for 20 "request 1 on the Mac" mac_line "^pending	$RID1	Bash		buttons=true"
mac_line "^badge	1" && mac_line "^glyph	attention" || { echo "e2e: badge/glyph wrong while pending" >&2; cat "$SCRIPT/approvals.txt" >&2; exit 1; }
echo "e2e: request 1 pending on the Mac (badge 1, menu bar dot)"
mac "select $RID1"; sleep 1.5
capture "$WORK/mac-approval-1-pending.png"
mac "approve $RID1"
wait_for 20 "the hook's answer 1" test -s "$WORK/code1"
check_body 1 allow
wait_for 20 "the Mac's confirmed result" mac_line "^card	$RID1	Bash	Approved on Smoke Mac at .*	buttons=false"
echo "e2e: the Mac card reads \"$(grep "^card	$RID1" "$SCRIPT/approvals.txt" | cut -f4)\""
phone "approve $RID1"
wait_for 20 "the phone's refusal" python3 -I -c 'import json,sys; sys.exit(0 if sys.argv[2] in json.load(open(sys.argv[1]))["not_pending"] else 1)' "$WORK/phone.json" "$RID1"
python3 -I - "$WORK/phone.json" "$RID1" <<'PY'
import json, sys
r = [x for x in json.load(open(sys.argv[1]))["resolved"] if x["request_id"] == sys.argv[2]]
assert len(r) == 1 and r[0]["outcome"] == "approved" and r[0]["resolved_by"] == "local", r
print(f"e2e: race: one resolution ({r[0]['outcome']} by {r[0]['resolved_by_name']}), the phone's answer got approval.not_pending")
PY
sleep 1
capture "$WORK/mac-approval-2-approved.png"

# 2. The Mac denies.
touch "$WORK/go2"
wait_for 20 "request 2 on the phone" has_request 2
RID2="$(request_id 2)"
wait_for 20 "request 2 on the Mac" mac_line "^pending	$RID2"
mac "deny $RID2"
wait_for 20 "the hook's answer 2" test -s "$WORK/code2"
check_body 2 deny
wait_for 20 "the Mac's denied card" mac_line "^card	$RID2	Bash	Denied on Smoke Mac at .*	buttons=false"

# 3. The phone answers first: the Mac shows it, with no buttons.
touch "$WORK/go3"
wait_for 20 "request 3 on the phone" has_request 3
RID3="$(request_id 3)"
wait_for 20 "request 3 on the Mac" mac_line "^pending	$RID3	Write"
phone "approve $RID3"
wait_for 20 "the hook's answer 3" test -s "$WORK/code3"
check_body 3 allow
wait_for 20 "the Mac's answered-elsewhere card" mac_line "^card	$RID3	Write	Already approved on Test iPhone at .*	buttons=false"
mac "approve $RID3"; sleep 1
mac_line "^card	$RID3	Write	Already approved on Test iPhone" || { echo "e2e: the Mac re-answered" >&2; exit 1; }
# The badge counts pending approvals only, and the glyph's dot goes out: the host moved the session from
# waiting_for_approval to working when the phone answered (story 4.3), without waiting for Claude Code's next event.
mac_line "^badge	0" || { echo "e2e: the badge did not clear" >&2; cat "$SCRIPT/approvals.txt" >&2; exit 1; }
wait_for 10 "the menu bar dot to go out" mac_line "^glyph	normal"
echo "e2e: answered on the phone: the Mac reads \"$(grep "^card	$RID3" "$SCRIPT/approvals.txt" | cut -f4)\", badge 0"
mac "select $RID3"; sleep 1.5
capture "$WORK/mac-approval-3-answered-elsewhere.png"
stop_app

# 4. A new app run rebuilds the history from the host's events alone (Hello.ev_ack).
launch_app app2.out
# The replayed events land one by one: wait for all three rows before checking them.
for rid in "$RID1" "$RID2" "$RID3"; do wait_for 20 "the replayed history" mac_line "^history	$rid"; done
python3 -I - "$SCRIPT/approvals.txt" "$RID1" "$RID2" "$RID3" <<'PY'
import sys
lines = [l.split("\t") for l in open(sys.argv[1]).read().splitlines()]
history = {l[1]: l[3] for l in lines if l[0] == "history"}
want = {sys.argv[2]: "Approved on Smoke Mac at", sys.argv[3]: "Denied on Smoke Mac at",
        sys.argv[4]: "Approved on Test iPhone at"}
for rid, prefix in want.items():
    assert history.get(rid, "").startswith(prefix), f"{rid}: {history.get(rid)!r}, expected {prefix}"
order = [l[1] for l in lines if l[0] == "history"]
assert order == [sys.argv[4], sys.argv[3], sys.argv[2]], f"history not newest first: {order}"
assert not any(l[0] in ("pending", "card") for l in lines), "a fresh app has no cards for answered requests"
assert ["badge", "0"] in lines
print("e2e: relaunched app: history rebuilt from events, newest first: " + "; ".join(history[r] for r in order))
PY
sleep 1
capture "$WORK/mac-approval-4-history.png"
stop_app

touch "$WORK/phone-stop"
wait "$PHONE_PID" || { tail -20 "$WORK/phone.out" >&2; echo "e2e: the phone helper failed" >&2; exit 1; }
PHONE_PID=""
kill -TERM "$PID"
STATUS=0
wait "$PID" || STATUS=$?
PID=""
[ "$STATUS" -eq 0 ] || { echo "e2e: tetherd exited $STATUS on SIGTERM" >&2; exit 1; }
if pgrep -f "$WORK" > /dev/null; then echo "e2e: processes left behind" >&2; pgrep -fl "$WORK" >&2; exit 1; fi
echo "e2e: OK"
