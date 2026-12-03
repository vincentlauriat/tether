#!/bin/bash
# End-to-end iPhone, iPad and iPhone Duo cockpit (epic-multi-agent-cockpit story 3) against a smoke tetherd. Never
# touches the owner's setup: tetherd runs with --data-dir in a temp dir, --keystore memory, --no-bonjour,
# --loopback-only, HOME and SHELL in the temp dir, on simulators the run creates, then shuts down and deletes.
#
# Five sessions post real Claude Code hook events from inside their PTY with the token the host exported into them
# (api: PermissionRequests on demand; docs: waiting for input; web: working; notes: idle; scratch: none). A headless
# simulator cannot tap, so the app is driven through its DEBUG window command file (DebugWindow in
# Apps/TetheriOS/RootView.swift), which calls what the buttons call (`ApprovalCardModel.tap`, Review, the context menu).
#   1. iPhone: Sessions in attention order (Needs approval, Waiting for input, Running, Idle, Shell) with Review on the
#      approval row; Review opens the card; Approve → the hook's HTTP answer is exactly the allow JSON, the card reads
#      "Approved on {device} at …", the row leaves Needs approval (host agent_state working), the badge clears;
#      a second request denied from the Inbox tab → exactly the deny JSON; the Inbox then reads "Nothing needs you."
#      above the greyed history (Denied, then Approved). Copy cwd copies the session's cwd (to a file, never the
#      pasteboard). Screenshots ios-cockpit-1…5.
#   2. iPad (regular width): the sidebar's Inbox count; ⌘⇧A opens the oldest approval in the detail; the selected
#      session's terminal shows the approval banner; approved → allow JSON; Open in New Window opens a second window
#      on that session. Screenshots ios-cockpit-6, 7.
#   3. iPhone Duo, inner display (`width regular`, the existing DEBUG override): the split view with the Inbox count;
#      denied → deny JSON. Screenshot ios-cockpit-8.
#
# Usage: Scripts/e2e-ios-cockpit.sh --shots DIR [--binary PATH] [--tsp-port N] [--only iphone|ipad|duo]
#   Build TetherMac (for tetherd) and TetheriOS for the simulator first. Screenshots: DIR/ios-cockpit-*.png.
#   TETHER_IOS_RUNTIME (default 27.2) picks the iPhone and iPad runtime; the iPhone Duo needs 27.1 or later
#   (TETHER_IOS_DUO_RUNTIME, default 27.1).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BINARY=""
SHOTS=""
ONLY=""
TSP_PORT=17401
RUNTIME_VERSION="${TETHER_IOS_RUNTIME:-27.2}"
DUO_RUNTIME="${TETHER_IOS_DUO_RUNTIME:-27.1}"

while [ $# -gt 0 ]; do
    case "$1" in
        --binary) BINARY="$2"; shift 2 ;;
        --shots) SHOTS="$2"; shift 2 ;;
        --tsp-port) TSP_PORT="$2"; shift 2 ;;
        --only) ONLY="$2"; shift 2 ;;
        -h|--help) sed -n '2,27p' "$0"; exit 0 ;;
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
APP="$(products TetheriOS 'generic/platform=iOS Simulator')/TetheriOS.app"
[ -x "$BINARY" ] || { echo "e2e: no tetherd at '$BINARY' (build TetherMac first)" >&2; exit 1; }
[ -d "$APP" ] || { echo "e2e: no simulator app at '$APP' (build TetheriOS first)" >&2; exit 1; }
BUNDLE=fr.lauriat.tether.ios

WORK="$(mktemp -d /tmp/te2e.XXXXXX)"   # short: the socket path must fit in sun_path
SOCKET="$WORK/d.sock"
PID=""
UDID=""
DATA=""
drop_simulator() {
    if [ -n "$UDID" ]; then
        xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
        xcrun simctl shutdown "$UDID" >/dev/null 2>&1 || true
        xcrun simctl delete "$UDID" >/dev/null 2>&1 || true
    fi
    UDID=""
}
cleanup() {
    drop_simulator
    if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then kill -TERM "$PID"; sleep 1; kill -KILL "$PID" 2>/dev/null || true; fi
    rm -rf "$WORK"
}
trap cleanup EXIT

# Sessions run through `$SHELL -l`: a temp HOME and /bin/sh keep the owner's profile, prompt and paths out.
mkdir -p "$WORK/home" "$WORK/data"
chmod 700 "$WORK/data"
printf '{"prevent_idle_sleep": false}\n' > "$WORK/data/host.json"
env -i HOME="$WORK/home" SHELL=/bin/sh PATH=/usr/bin:/bin:/usr/sbin:/sbin LANG=en_US.UTF-8 TMPDIR="$WORK" \
    "$BINARY" --data-dir "$WORK/data" --socket "$SOCKET" --tsp-port "$TSP_PORT" \
    --claude-settings "$WORK/claude-settings.json" \
    --keystore memory --no-bonjour --loopback-only --host-name "Smoke Mac" > "$WORK/tetherd.out" 2>&1 &
PID=$!
for _ in $(seq 1 50); do
    [ -S "$SOCKET" ] && break
    kill -0 "$PID" 2>/dev/null || { echo "e2e: tetherd exited early" >&2; cat "$WORK/tetherd.out" >&2; exit 1; }
    sleep 0.2
done
[ -S "$SOCKET" ] || { echo "e2e: no socket after 10 s" >&2; exit 1; }
echo "e2e: tetherd pid $PID on 127.0.0.1:$TSP_PORT, hook socket $WORK/data/hooks.sock"

host_action() { # host_action ACTION -> result in $WORK/out (TETHER_E2E_* extras from the environment)
    rm -f "$WORK/out"
    if ! TETHER_E2E_SOCKET="$SOCKET" TETHER_E2E_ACTION="$1" TETHER_E2E_OUT="$WORK/out" \
            swift test --package-path "$ROOT/Packages/TetherClient" --filter PairingE2EHelperTests \
            > "$WORK/helper.out" 2>&1; then
        tail -30 "$WORK/helper.out" >&2; echo "e2e: host action $1 failed" >&2; exit 1
    fi
    [ -s "$WORK/out" ] || { echo "e2e: host action $1 wrote nothing" >&2; exit 1; }
}

# post BODY: one Claude Code hook post from inside the session, as the installed hook sends it.
POST="post() { /usr/bin/curl -s -o /dev/null -m 2 -X POST -H \"Authorization: Bearer \$TETHER_HOOK_TOKEN\" \
-H \"X-Tether-Session: \$TETHER_SESSION_ID\" -H 'Content-Type: application/json' --data-binary \"\$1\" \
--unix-socket \"\$TETHER_HOOK_SOCKET\" http://localhost/v1/claude/event; }"
START='{"hook_event_name":"SessionStart","source":"startup"}'
PROMPT='{"hook_event_name":"UserPromptSubmit"}'
TOOL='{"hook_event_name":"PostToolUse","tool_name":"Bash"}'
STOP='{"hook_event_name":"Stop"}'
INPUT='{"hook_event_name":"Notification","notification_type":"elicitation_dialog"}'
# PermissionRequest n, posted when $WORK/go<n> appears; the HTTP answer is kept in resp<n> / code<n>.
for n in 1 2 3 4; do
    printf '{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"make test-%s","description":"Run test batch %s"}}' "$n" "$n" > "$WORK/body$n.json"
done
PERMS="for n in 1 2 3 4; do while [ ! -f '$WORK/go'\$n ]; do sleep 0.2; done; \
/usr/bin/curl -s -m 600 -o '$WORK/resp'\$n -w '%{http_code}' -X POST -H \"Authorization: Bearer \$TETHER_HOOK_TOKEN\" \
-H \"X-Tether-Session: \$TETHER_SESSION_ID\" -H 'Content-Type: application/json' --data-binary @'$WORK/body'\$n.json \
--unix-socket \"\$TETHER_HOOK_SOCKET\" http://localhost/v1/claude/permission > '$WORK/code'\$n; done; sleep 3600"

session() { # session NAME SCRIPT: a session in $WORK/NAME running SCRIPT through /bin/sh
    local argv
    mkdir -p "$WORK/$1"
    argv="$(python3 -I -c 'import json,sys; print(json.dumps(["/bin/sh","-c",sys.argv[1]]))' "$POST; $2")"
    TETHER_E2E_NAME="$1" TETHER_E2E_CWD="$WORK/$1" TETHER_E2E_ARGV="$argv" host_action create
    echo "e2e: session $1 $(cat "$WORK/out")"
}
session scratch "sleep 3600"
session notes   "post '$START'; post '$PROMPT'; post '$STOP'; sleep 3600"
session web     "post '$START'; post '$PROMPT'; while :; do post '$TOOL'; sleep 15; done"
session docs    "post '$START'; post '$PROMPT'; post '$INPUT'; sleep 3600"
session api     "post '$START'; post '$PROMPT'; $PERMS"

host_states_ok() {
    host_action info
    python3 -I - "$WORK/out" <<'PY'
import json, sys
rows = {r["name"]: r["agent_state"] for r in json.load(open(sys.argv[1]))}
want = {"scratch": "", "notes": "idle", "web": "working", "docs": "waiting_for_input", "api": "working"}
sys.exit(0 if rows == want else 1)
PY
}
for _ in $(seq 1 40); do host_states_ok && break; sleep 0.5; done
host_states_ok || { echo "e2e: the sessions never reached their states" >&2; cat "$WORK/out" >&2; exit 1; }
echo "e2e: host states: api working, docs waiting_for_input, web working, notes idle, scratch none"

# --only: the api session posts its requests in order, so the earlier devices' ones are posted now, before any
# device is connected: the host answers them at once with no decision (AD-10), and the run goes on with its own.
skip_to() { # skip_to N: requests 1..N-1 posted and answered (no decision)
    local n
    for n in $(seq 1 $(($1 - 1))); do
        touch "$WORK/go$n"
        for _ in $(seq 1 120); do [ -s "$WORK/code$n" ] && break; sleep 0.25; done
        [ "$(cat "$WORK/code$n" 2>/dev/null)" = 200 ] && [ ! -s "$WORK/resp$n" ] \
            || { echo "e2e: request $n was not answered at once with no decision" >&2; exit 1; }
    done
}
[ "$ONLY" = ipad ] && skip_to 3
[ "$ONLY" = duo ] && skip_to 4

# ---------------------------------------------------------------- helpers per simulator
PAIRED=0
boot_and_pair() { # boot_and_pair NAME RUNTIME DEVICE_PREFIX
    read -r RUNTIME DEVTYPE < <(xcrun simctl list -j | python3 -I -c '
import json, sys
data = json.load(sys.stdin)
runtime = "com.apple.CoreSimulator.SimRuntime.iOS-" + sys.argv[1].replace(".", "-")
devices = [d for d in data["devices"].get(runtime, []) if d.get("isAvailable")]
picks = [d for d in devices if d["name"].startswith(sys.argv[2])]
if not picks:
    sys.exit("e2e: no " + sys.argv[2] + " device on iOS " + sys.argv[1])
print(runtime, sorted(picks, key=lambda d: d["name"])[0]["deviceTypeIdentifier"])
' "$2" "$3")
    UDID="$(xcrun simctl create "tether-e2e-$1" "$DEVTYPE" "$RUNTIME")"
    xcrun simctl boot "$UDID"
    xcrun simctl bootstatus "$UDID" >/dev/null
    xcrun simctl keychain "$UDID" reset
    xcrun simctl install "$UDID" "$APP"
    DATA="$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)"
    mkdir -p "$DATA/tmp"
    touch "$DATA/tmp/tether-window.on" "$DATA/tmp/tether-copy.on"
    host_action issue
    cp "$WORK/out" "$DATA/tmp/tether-debug-pairing-uri"
    xcrun simctl launch "$UDID" "$BUNDLE" >/dev/null
    PAIRED=$((PAIRED + 1))
    DEVICE_NAME=""
    for _ in $(seq 1 40); do
        host_action devices
        DEVICE_NAME="$(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d[-1]["name"] if len(d)==int(sys.argv[2]) else "")' "$WORK/out" "$PAIRED")"
        [ -n "$DEVICE_NAME" ] && break
        sleep 0.5
    done
    [ -n "$DEVICE_NAME" ] || { echo "e2e: the $1 never paired" >&2; exit 1; }
    echo "e2e: $1 simulator $UDID paired as \"$DEVICE_NAME\""
    # Relaunch: the window state file starts with the paired app; then wait for the host to be live (no header
    # chrome, five rows), so a permission request finds a connected device and is raised (AD-10).
    xcrun simctl terminate "$UDID" "$BUNDLE"
    rm -f "$DATA/tmp/tether-window-"*.json
    xcrun simctl launch "$UDID" "$BUNDLE" >/dev/null
    wait_py 1 "the host live with its five sessions" "s['headers'] == [] and len(s['rows']) == 5"
}

state() { # state N KEY: a field of window N's DEBUG state, JSON-encoded for lists and objects
    python3 -I -c '
import json, sys
v = json.load(open(sys.argv[1])).get(sys.argv[2])
if v is None: print("null")
elif isinstance(v, bool): print(str(v).lower())
elif isinstance(v, (list, dict)): print(json.dumps(v))
elif isinstance(v, (int, float)): print("%g" % v)
else: print(v)' "$DATA/tmp/tether-window-$1.json" "$2" 2>/dev/null || echo "none"
}
wait_state() { # wait_state N KEY VALUE: window N reports KEY=VALUE within 30 s
    for _ in $(seq 1 120); do
        [ "$(state "$1" "$2")" = "$3" ] && return 0
        sleep 0.25
    done
    echo "e2e: window $1 never reported $2=$3 (now $(state "$1" "$2"))" >&2; exit 1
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
    echo "e2e: window $1 never took '$*'" >&2; cat "$DATA/tmp/tether-window-$1.json" >&2
    local app; app="$(pgrep -f "$UDID.*TetheriOS.app/TetheriOS" | head -1)"
    [ -n "$app" ] && [ -n "${TETHER_E2E_SAMPLE:-}" ] && sample "$app" 2 -file "$TETHER_E2E_SAMPLE" >/dev/null 2>&1
    exit 1
}
shot() { # a screenshot can stall while the Mac's display sleeps: give up after 60 s rather than hang the run
    sleep 1.5
    if perl -e 'alarm 60; exec @ARGV' xcrun simctl io "$UDID" screenshot "$SHOTS/$1" >/dev/null 2>&1; then
        echo "e2e: screenshot $SHOTS/$1"
    else
        echo "e2e: no screenshot $1 (simctl io did not answer)"
    fi
}

wait_file() { # wait_file FILE: exists and is not empty within 30 s
    for _ in $(seq 1 120); do [ -s "$1" ] && return 0; sleep 0.25; done
    echo "e2e: $1 never appeared" >&2; exit 1
}
check_body() { # check_body N allow|deny: the hook's HTTP answer, parsed
    wait_file "$WORK/code$1"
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
# The request id window 1 has pending (the only one).
pending_id() { python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1]))["pending"]; print(p[0] if len(p)==1 else "")' "$DATA/tmp/tether-window-1.json"; }
wait_pending() { # wait_pending -> RID: exactly one pending approval within 30 s
    RID=""
    for _ in $(seq 1 120); do RID="$(pending_id 2>/dev/null || true)"; [ -n "$RID" ] && return 0; sleep 0.25; done
    echo "e2e: no pending approval on the device" >&2; exit 1
}
card_status() { python3 -I -c 'import json,sys; print(next(c["status"] for c in json.load(open(sys.argv[1]))["cards"] if c["request_id"]==sys.argv[2]))' "$DATA/tmp/tether-window-1.json" "$1"; }

ORDER='["api|Needs approval|review", "docs|Waiting for input|-", "web|Running|-", "notes|Idle|-", "scratch|Shell|-"]'
AFTER='s["rows"][0].startswith("docs|Waiting for input") and any(r.startswith("api|Running|-") for r in s["rows"]) and s["badge"] == 0'

# ---------------------------------------------------------------- 1. iPhone
if [ -z "$ONLY" ] || [ "$ONLY" = iphone ]; then
boot_and_pair iphone "$RUNTIME_VERSION" "iPhone 1"
wait_state 1 layout stack
touch "$WORK/go1"
wait_state 1 rows "$ORDER"
wait_state 1 badge 1
wait_pending
echo "e2e: iPhone rows in attention order, Review on api, Inbox badge 1 ($RID)"
shot ios-cockpit-1-iphone-sessions.png
win 1 "review api"
wait_state 1 sheet "$RID"
[ "$(card_status "$RID")" = "" ] || { echo "e2e: the card is not pending: $(card_status "$RID")" >&2; exit 1; }
[ ! -s "$WORK/code1" ] || { echo "e2e: the hook was answered before the owner did" >&2; exit 1; }
shot ios-cockpit-2-iphone-review.png
win 1 "approve $RID"
check_body 1 allow
wait_py 1 "the card confirmed by the host" "any(c['request_id']=='$RID' and c['status'].startswith('Approved on $DEVICE_NAME at') and not c['buttons'] for c in s['cards'])"
wait_py 1 "api back to Running, badge 0" "$AFTER"
echo "e2e: approved on the iPhone: \"$(card_status "$RID")\"; api left Needs approval (host agent_state working)"
shot ios-cockpit-3-iphone-approved.png
win 1 "close-sheet"

touch "$WORK/go2"
wait_state 1 badge 1
wait_pending
win 1 "tab inbox"
wait_state 1 inbox_open true
shot ios-cockpit-4-iphone-inbox.png
win 1 "deny $RID"
check_body 2 deny
wait_py 1 "the denied card and an empty Inbox" "s['badge'] == 0 and s['pending'] == [] and len(s['history']) == 2 and s['history'][0].startswith('Denied on $DEVICE_NAME at') and s['history'][1].startswith('Approved on $DEVICE_NAME at')"
echo "e2e: Inbox: nothing pending, history newest first: $(state 1 history)"
shot ios-cockpit-5-iphone-inbox-history.png

win 1 "copy-cwd api"
wait_file "$DATA/tmp/tether-copied.txt"
[ "$(cat "$DATA/tmp/tether-copied.txt")" = "$WORK/api" ] || { echo "e2e: Copy cwd copied '$(cat "$DATA/tmp/tether-copied.txt")'" >&2; exit 1; }
echo "e2e: Copy cwd: $WORK/api"
drop_simulator
fi

# ---------------------------------------------------------------- 2. iPad
if [ -z "$ONLY" ] || [ "$ONLY" = ipad ]; then
boot_and_pair ipad "$RUNTIME_VERSION" "iPad"
wait_state 1 layout split
touch "$WORK/go3"
wait_state 1 badge 1
wait_pending
win 1 "oldest-approval"
wait_state 1 inbox_card "$RID"
wait_state 1 inbox_open true
echo "e2e: iPad: ⌘⇧A opens the oldest approval in the detail"
shot ios-cockpit-6-ipad-approval.png
win 1 "session 1"
wait_state 1 session api
wait_state 1 banner "$RID"
wait_state 1 live true
echo "e2e: iPad: api's terminal is live and shows the approval banner"
shot ios-cockpit-7-ipad-banner.png
win 1 "approve $RID"
check_body 3 allow
wait_state 1 banner null
win 1 "open-new-window docs"
wait_state 2 session docs
echo "e2e: Open in New Window: window 2 opened on docs, window 1 kept $(state 1 session)"
drop_simulator
fi

# ---------------------------------------------------------------- 3. iPhone Duo, inner display
if [ -z "$ONLY" ] || [ "$ONLY" = duo ]; then
boot_and_pair duo "$DUO_RUNTIME" "iPhone Duo"
win 1 "width regular"
wait_state 1 layout split
touch "$WORK/go4"
wait_state 1 badge 1
wait_pending
win 1 "inbox"
wait_state 1 inbox_open true
shot ios-cockpit-8-duo-inner.png
win 1 "deny $RID"
check_body 4 deny
wait_state 1 badge 0
echo "e2e: iPhone Duo inner display: split view with the Inbox, denied → deny JSON"
drop_simulator
fi

kill -TERM "$PID"; wait "$PID" || true; PID=""
echo "e2e: screenshots in $SHOTS"
echo "e2e: OK"
