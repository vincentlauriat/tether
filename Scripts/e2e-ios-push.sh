#!/bin/bash
# End-to-end iPhone push (E03 story 4) against a smoke tetherd. Never touches the owner's setup and never calls Apple:
# tetherd runs with --data-dir in a temp dir, --keystore memory, --push-record (alerts go to a JSONL file, not to
# APNs), --no-bonjour, --loopback-only, HOME and SHELL in the temp dir, on a simulator the run creates, then shuts
# down and deletes. The APNs key is a throwaway P-256 key generated for the run. A simulator gets no real APNs token,
# so the app's DEBUG path takes one from `tmp/tether-debug-push-token`; a headless simulator cannot tap, so a tap is
# `tmp/tether-debug-push-open` holding the recorded alert's payload (DebugPush in Apps/TetheriOS/PushCoordinator.swift).
#   1. pairing ends on "Paired with Smoke Mac" with the pre-prompt "Get approval requests even when Tether is closed"
#      (ios-push-1-paired.png); the permission stays undetermined: the system prompt needs a tap;
#   2. once connected, `PushRegister` puts the token in the host's devices.json (sandbox, fr.lauriat.tether.ios);
#   3. with the app killed, a real Claude Code PermissionRequest posted from a session is raised and pushed: one
#      recorded alert, time-sensitive, with the request_id and no tool, command, path or session name (INV-2);
#   4. a cold launch on the alert's tap opens that approval's card (ios-push-2-card.png); approving it from the card
#      answers the hook with exactly the allow JSON (ios-push-3-approved.png).
#
# Usage: Scripts/e2e-ios-push.sh --shots DIR [--binary PATH] [--app PATH] [--tsp-port N]
#   Build TetherMac (for tetherd) and TetheriOS for the simulator first. TETHER_IOS_RUNTIME (default 27.2).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BINARY=""
APP=""
SHOTS=""
TSP_PORT=17481
RUNTIME_VERSION="${TETHER_IOS_RUNTIME:-27.2}"

while [ $# -gt 0 ]; do
    case "$1" in
        --binary) BINARY="$2"; shift 2 ;;
        --app) APP="$2"; shift 2 ;;
        --shots) SHOTS="$2"; shift 2 ;;
        --tsp-port) TSP_PORT="$2"; shift 2 ;;
        -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
        *) echo "e2e: unknown argument $1" >&2; exit 2 ;;
    esac
done
[ -n "$SHOTS" ] || { echo "e2e: --shots DIR is required" >&2; exit 2; }
mkdir -p "$SHOTS"

products() { # products SCHEME DESTINATION -> BUILT_PRODUCTS_DIR
    xcodebuild -project "$ROOT/Tether.xcodeproj" -scheme "$1" -destination "$2" -showBuildSettings -json \
        2>/dev/null | python3 -I -c '
import json, sys
for target in json.load(sys.stdin):
    if target["buildSettings"].get("TARGET_NAME") == sys.argv[1]:
        print(target["buildSettings"]["BUILT_PRODUCTS_DIR"]); break
' "$1"
}
[ -n "$BINARY" ] || BINARY="$(products TetherMac 'platform=macOS')/TetherMac.app/Contents/MacOS/tetherd"
[ -n "$APP" ] || APP="$(products TetheriOS 'generic/platform=iOS Simulator')/TetheriOS.app"
[ -x "$BINARY" ] || { echo "e2e: no tetherd at '$BINARY' (build TetherMac first)" >&2; exit 1; }
[ -d "$APP" ] || { echo "e2e: no simulator app at '$APP' (build TetheriOS first)" >&2; exit 1; }
BUNDLE=fr.lauriat.tether.ios
TOKEN="$(python3 -I -c 'import secrets; print(secrets.token_hex(32))')"

WORK="$(mktemp -d /tmp/tpsh.XXXXXX)"   # short: the socket path must fit in sun_path
SOCKET="$WORK/d.sock"
PID=""
UDID=""
DATA=""
cleanup() {
    if [ -n "$UDID" ]; then
        xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
        xcrun simctl shutdown "$UDID" >/dev/null 2>&1 || true
        xcrun simctl delete "$UDID" >/dev/null 2>&1 || true
    fi
    if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then kill -TERM "$PID"; sleep 1; kill -KILL "$PID" 2>/dev/null || true; fi
    rm -rf "$WORK"
}
trap cleanup EXIT

mkdir -p "$WORK/home" "$WORK/data" "$WORK/api"
chmod 700 "$WORK/data"
printf '{"prevent_idle_sleep": false}\n' > "$WORK/data/host.json"
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$WORK/key.p8" 2>/dev/null
env -i HOME="$WORK/home" SHELL=/bin/sh PATH=/usr/bin:/bin:/usr/sbin:/sbin LANG=en_US.UTF-8 TMPDIR="$WORK" \
    "$BINARY" --data-dir "$WORK/data" --socket "$SOCKET" --tsp-port "$TSP_PORT" \
    --claude-settings "$WORK/claude-settings.json" \
    --keystore memory --no-bonjour --loopback-only --host-name "Smoke Mac" --push-record "$WORK/pushes.jsonl" \
    > "$WORK/tetherd.out" 2>&1 &
PID=$!
for _ in $(seq 1 50); do
    [ -S "$SOCKET" ] && break
    kill -0 "$PID" 2>/dev/null || { echo "e2e: tetherd exited early" >&2; cat "$WORK/tetherd.out" >&2; exit 1; }
    sleep 0.2
done
[ -S "$SOCKET" ] || { echo "e2e: no socket after 10 s" >&2; exit 1; }
echo "e2e: tetherd pid $PID on 127.0.0.1:$TSP_PORT (pushes recorded, none sent)"

host_action() { # host_action ACTION -> result in $WORK/out (TETHER_E2E_* extras from the environment)
    rm -f "$WORK/out"
    if ! TETHER_E2E_SOCKET="$SOCKET" TETHER_E2E_ACTION="$1" TETHER_E2E_OUT="$WORK/out" \
            swift test --package-path "$ROOT/Packages/TetherClient" --filter PairingE2EHelperTests \
            > "$WORK/helper.out" 2>&1; then
        tail -30 "$WORK/helper.out" >&2; echo "e2e: host action $1 failed" >&2; exit 1
    fi
    [ -s "$WORK/out" ] || { echo "e2e: host action $1 wrote nothing" >&2; exit 1; }
}

TETHER_E2E_KEY_FILE="$WORK/key.p8" host_action key-import
[ "$(cat "$WORK/out")" = ready ] || { echo "e2e: push not ready after the key import: $(cat "$WORK/out")" >&2; exit 1; }
echo "e2e: throwaway APNs key imported over host.key_import; host.push_status reads ready"

# One session: SessionStart + UserPromptSubmit, then PermissionRequest 1 when $WORK/go1 appears (answer kept).
printf '%s' '{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"make secret-target","description":"Run the secret target"}}' > "$WORK/body1.json"
POST="post() { /usr/bin/curl -s -o /dev/null -m 2 -X POST -H \"Authorization: Bearer \$TETHER_HOOK_TOKEN\" \
-H \"X-Tether-Session: \$TETHER_SESSION_ID\" -H 'Content-Type: application/json' --data-binary \"\$1\" \
--unix-socket \"\$TETHER_HOOK_SOCKET\" http://localhost/v1/claude/event; }"
LOOP="$POST; post '{\"hook_event_name\":\"SessionStart\",\"source\":\"startup\"}'; post '{\"hook_event_name\":\"UserPromptSubmit\"}'; \
while [ ! -f '$WORK/go1' ]; do sleep 0.2; done; \
/usr/bin/curl -s -m 600 -o '$WORK/resp1' -w '%{http_code}' -X POST -H \"Authorization: Bearer \$TETHER_HOOK_TOKEN\" \
-H \"X-Tether-Session: \$TETHER_SESSION_ID\" -H 'Content-Type: application/json' --data-binary @'$WORK/body1.json' \
--unix-socket \"\$TETHER_HOOK_SOCKET\" http://localhost/v1/claude/permission > '$WORK/code1'; sleep 3600"
ARGV="$(python3 -I -c 'import json,sys; print(json.dumps(["/bin/sh","-c",sys.argv[1]]))' "$LOOP")"
TETHER_E2E_NAME="api-private-name" TETHER_E2E_CWD="$WORK/api" TETHER_E2E_ARGV="$ARGV" host_action create
SESSION_ID="$(cat "$WORK/out")"
echo "e2e: session api-private-name $SESSION_ID"

state() { # state N KEY: a field of window N's DEBUG state
    python3 -I -c '
import json, sys
v = json.load(open(sys.argv[1])).get(sys.argv[2])
if v is None: print("null")
elif isinstance(v, bool): print(str(v).lower())
elif isinstance(v, (list, dict)): print(json.dumps(v))
else: print(v)' "$DATA/tmp/tether-window-$1.json" "$2" 2>/dev/null || echo "none"
}
wait_state() { # wait_state N KEY VALUE: window N reports KEY=VALUE within 30 s
    for _ in $(seq 1 120); do
        [ "$(state "$1" "$2")" = "$3" ] && return 0
        sleep 0.25
    done
    echo "e2e: window $1 never reported $2=$3 (now $(state "$1" "$2"))" >&2
    cat "$DATA/tmp/tether-window-$1.json" >&2 2>/dev/null || true; echo >&2; exit 1
}
wait_py() { # wait_py N DESCRIPTION EXPR: EXPR (Python, `s` is window N's state) holds within 30 s
    for _ in $(seq 1 120); do
        python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)' \
            "$DATA/tmp/tether-window-$1.json" "$3" 2>/dev/null && return 0
        sleep 0.25
    done
    echo "e2e: window $1 never showed $2" >&2; cat "$DATA/tmp/tether-window-$1.json" >&2 2>/dev/null || true; echo >&2; exit 1
}
win() { # win N LINE...: runs the lines in window N
    printf '%s\n' "${@:2}" > "$DATA/tmp/tether-window-$1-command.tmp"
    mv "$DATA/tmp/tether-window-$1-command.tmp" "$DATA/tmp/tether-window-$1-command"
    for _ in $(seq 1 40); do [ -e "$DATA/tmp/tether-window-$1-command" ] || return 0; sleep 0.25; done
    echo "e2e: window $1 never took '$*'" >&2; exit 1
}
shot() { # a screenshot can stall while the Mac's display sleeps: give up after 60 s rather than hang the run
    sleep 1.5
    if perl -e 'alarm 60; exec @ARGV' xcrun simctl io "$UDID" screenshot "$SHOTS/$1" >/dev/null 2>&1; then
        echo "e2e: screenshot $SHOTS/$1"
    else
        echo "e2e: no screenshot $1 (simctl io did not answer)"
    fi
}

read -r RUNTIME DEVTYPE < <(xcrun simctl list -j | python3 -I -c '
import json, sys
data = json.load(sys.stdin)
runtime = "com.apple.CoreSimulator.SimRuntime.iOS-" + sys.argv[1].replace(".", "-")
devices = [d for d in data["devices"].get(runtime, []) if d.get("isAvailable")]
picks = [d for d in devices if d["name"].startswith("iPhone")]
if not picks:
    sys.exit("e2e: no iPhone on iOS " + sys.argv[1])
print(runtime, sorted(picks, key=lambda d: d["name"])[0]["deviceTypeIdentifier"])
' "$RUNTIME_VERSION")
UDID="$(xcrun simctl create "tether-e2e-push" "$DEVTYPE" "$RUNTIME")"
xcrun simctl boot "$UDID"
xcrun simctl bootstatus "$UDID" >/dev/null
xcrun simctl keychain "$UDID" reset
xcrun simctl install "$UDID" "$APP"
DATA="$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)"
mkdir -p "$DATA/tmp"
touch "$DATA/tmp/tether-window.on"
printf '%s\n' "$TOKEN" > "$DATA/tmp/tether-debug-push-token"
host_action issue
cp "$WORK/out" "$DATA/tmp/tether-debug-pairing-uri"
xcrun simctl launch "$UDID" "$BUNDLE" >/dev/null
paired() { python3 -I -c 'import json,sys; sys.exit(0 if len(json.load(open(sys.argv[1])))==1 else 1)' "$WORK/out"; }
for _ in $(seq 1 40); do
    host_action devices
    paired && break
    sleep 0.5
done
paired || { echo "e2e: the iPhone never paired" >&2; exit 1; }
# Never "allowed" without the tap. (A freshly created simulator's usernotificationsd often never answers the
# settings query, so the state may stay "unknown" there; a booted-for-a-while one reads "notDetermined".)
wait_py 1 "the paired screen" "s.get('push_permission') in ('unknown', 'notDetermined')"
echo "e2e: 1. paired; notification permission $(state 1 push_permission) (the system asks only on a tap)"
shot ios-push-1-paired.png

# 2. Relaunched, the paired host is dialled; its Welcome is followed by PushRegister.
xcrun simctl terminate "$UDID" "$BUNDLE"
rm -f "$DATA/tmp/tether-window-"*.json
xcrun simctl launch "$UDID" "$BUNDLE" >/dev/null
wait_py 1 "the host live with its session" "s['headers'] == [] and len(s['rows']) == 1"
registered() {
    python3 -I -c '
import json, sys
devices = json.load(open(sys.argv[1]))["devices"]
push = [d.get("push") for d in devices if d.get("push")]
sys.exit(0 if push and push[0]["token"] == sys.argv[2] and push[0]["environment"] == "sandbox"
         and push[0]["bundle_id"] == "fr.lauriat.tether.ios" else 1)' "$WORK/data/devices.json" "$TOKEN" 2>/dev/null
}
for _ in $(seq 1 40); do registered && break; sleep 0.5; done
registered || { echo "e2e: no push registration in devices.json" >&2; cat "$WORK/data/devices.json" >&2; exit 1; }
echo "e2e: 2. devices.json holds the token (sandbox, fr.lauriat.tether.ios) from PushRegister"

# 3. App killed: the request is raised and pushed (recorded), content-free.
xcrun simctl terminate "$UDID" "$BUNDLE"
sleep 2
touch "$WORK/go1"
for _ in $(seq 1 60); do [ -s "$WORK/pushes.jsonl" ] && break; sleep 0.5; done
[ -s "$WORK/pushes.jsonl" ] || { echo "e2e: no alert recorded" >&2; tail -20 "$WORK/tetherd.out" >&2; exit 1; }
[ ! -s "$WORK/code1" ] || { echo "e2e: the hook was answered at once (no decision) instead of raised" >&2; exit 1; }
REQUEST_ID="$(python3 -I -c '
import json, sys
lines = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
approvals = [l for l in lines if l["payload"]["tether"]["kind"] == "approval"]
assert len(approvals) == 1, lines
a = approvals[0]
assert a["token"] == sys.argv[2] and a["environment"] == "sandbox" and a["bundle_id"] == "fr.lauriat.tether.ios", a
p = a["payload"]
assert p["aps"]["interruption-level"] == "time-sensitive", p
assert p["aps"]["alert"] == {"body": "A session needs your approval"}, p
assert set(p["tether"]) == {"kind", "session_id", "request_id"} and p["tether"]["session_id"] == sys.argv[3], p
text = json.dumps(lines)
for secret in ("secret", "Bash", "api-private-name", sys.argv[4], "category", "mutable-content"):
    assert secret not in text, f"{secret!r} in a recorded alert"
open(sys.argv[1] + ".tap", "w").write(json.dumps(p))
print(p["tether"]["request_id"])' "$WORK/pushes.jsonl" "$TOKEN" "$SESSION_ID" "$WORK")"
echo "e2e: 3. app killed: one time-sensitive alert recorded for request $REQUEST_ID, no tool, command, path or name"

# 4. Cold launch from the tap: the approval's card, then Approve answers the hook.
rm -f "$DATA/tmp/tether-window-"*.json
cp "$WORK/pushes.jsonl.tap" "$DATA/tmp/tether-debug-push-open"
xcrun simctl launch "$UDID" "$BUNDLE" >/dev/null
wait_state 1 inbox_card "$REQUEST_ID"
wait_py 1 "the card pending with its buttons" "any(c['request_id'] == '$REQUEST_ID' and c['open'] and c['buttons'] for c in s['cards'])"
echo "e2e: 4. the tap opened the card of $REQUEST_ID"
shot ios-push-2-card.png
win 1 "approve $REQUEST_ID"
for _ in $(seq 1 80); do [ -s "$WORK/code1" ] && break; sleep 0.25; done
python3 -I -c '
import json, sys
body = json.load(open(sys.argv[1]))
code = open(sys.argv[2]).read().strip()
want = {"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": {"behavior": "allow"}}}
assert code == "200" and body == want, (code, body)
print("e2e: 4. approved from the card: hook answer " + json.dumps(body, sort_keys=True) + " (HTTP " + code + ")")' \
    "$WORK/resp1" "$WORK/code1"
wait_py 1 "the card's result" "any(c['request_id'] == '$REQUEST_ID' and not c['open'] for c in s['cards'])"
shot ios-push-3-approved.png

kill -TERM "$PID"
STATUS=0
wait "$PID" || STATUS=$?
PID=""
[ "$STATUS" -eq 0 ] || { echo "e2e: tetherd exited $STATUS on SIGTERM" >&2; exit 1; }
echo "e2e: OK"
