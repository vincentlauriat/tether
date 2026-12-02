#!/bin/bash
# End-to-end iPad split view and hardware-keyboard shortcuts (E02 story 2.6) on an iPad simulator against a smoke
# tetherd. Never touches the owner's setup: tetherd runs with --data-dir in a temp dir, --keystore memory,
# --no-bonjour, --loopback-only, HOME and SHELL in the temp dir, on a simulator the run creates, then shuts down and
# deletes. A headless simulator cannot press keys, so the shortcuts run through the DEBUG window command file, which
# calls the same functions the ⌘ key commands call (DebugWindow in Apps/TetheriOS/RootView.swift).
#   1. regular width: the split view, nothing selected; ⌘1 opens session one (screenshot ios-ipad-1-split.png);
#   2. ⌘2, ⌘[, ⌘], ⌘] (wrap) move the selection in sidebar order; ⌘9 with two sessions does nothing;
#   3. ⌘+, ⌘−, ⌘+ ⌘+ ⌘0 change the font and reset it; ⌘. sends ESC to the PTY (the tty echoes it as ^[);
#      ⌘K clears the local view and sends nothing to the host;
#   4. compact width (Slide Over / narrow split) shows the stack with the same terminal still attached (same object,
#      the transcript goes on without a new replay), and back (screenshot ios-ipad-2-compact.png);
#   5. a second window keeps its own selection while the first keeps its own (ios-ipad-3-second-window.png).
#
# Usage: Scripts/e2e-ios-ipad.sh --shots DIR [--binary PATH] [--tsp-port N] [--hook-port N]
#   Build TetherMac (for tetherd) and TetheriOS for the simulator first. Screenshots: DIR/ios-ipad-*.png.
#   TETHER_IOS_RUNTIME (default 27.2) and TETHER_IOS_DEVICE (device-type name prefix, default iPad) pick the simulator.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BINARY=""
SHOTS=""
TSP_PORT=17371
HOOK_PORT=17372
RUNTIME_VERSION="${TETHER_IOS_RUNTIME:-27.2}"
DEVICE_KIND="${TETHER_IOS_DEVICE:-iPad}"

while [ $# -gt 0 ]; do
    case "$1" in
        --binary) BINARY="$2"; shift 2 ;;
        --shots) SHOTS="$2"; shift 2 ;;
        --tsp-port) TSP_PORT="$2"; shift 2 ;;
        --hook-port) HOOK_PORT="$2"; shift 2 ;;
        -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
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

# Sessions run through `$SHELL -l`: a temp HOME and /bin/sh keep the owner's profile, prompt and paths out.
mkdir -p "$WORK/home" "$WORK/project"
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
echo "e2e: tetherd pid $PID on 127.0.0.1:$TSP_PORT"

host_action() { # host_action ACTION -> result in $WORK/out (TETHER_E2E_* extras from the environment)
    rm -f "$WORK/out"
    if ! TETHER_E2E_SOCKET="$SOCKET" TETHER_E2E_ACTION="$1" TETHER_E2E_OUT="$WORK/out" \
            swift test --package-path "$ROOT/Packages/TetherClient" --filter PairingE2EHelperTests \
            > "$WORK/helper.out" 2>&1; then
        tail -30 "$WORK/helper.out" >&2; echo "e2e: host action $1 failed" >&2; exit 1
    fi
    [ -s "$WORK/out" ] || { echo "e2e: host action $1 wrote nothing" >&2; exit 1; }
}

read -r RUNTIME DEVTYPE < <(xcrun simctl list -j | python3 -I -c '
import json, sys
data = json.load(sys.stdin)
runtime = "com.apple.CoreSimulator.SimRuntime.iOS-" + sys.argv[1].replace(".", "-")
devices = [d for d in data["devices"].get(runtime, []) if d.get("isAvailable")]
pads = [d for d in devices if d["name"].startswith(sys.argv[2])]
if not pads:
    sys.exit("e2e: no " + sys.argv[2] + " device on iOS " + sys.argv[1])
print(runtime, sorted(pads, key=lambda d: d["name"])[0]["deviceTypeIdentifier"])
' "$RUNTIME_VERSION" "$DEVICE_KIND")
UDID="$(xcrun simctl create tether-e2e-ipad "$DEVTYPE" "$RUNTIME")"
xcrun simctl boot "$UDID"
xcrun simctl bootstatus "$UDID" >/dev/null
xcrun simctl keychain "$UDID" reset
xcrun simctl install "$UDID" "$APP"
echo "e2e: simulator $UDID booted, app installed"
DATA="$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)"
mkdir -p "$DATA/tmp"

# Pair (the loopback-only host advertises 127.0.0.1 alone).
host_action issue
cp "$WORK/out" "$DATA/tmp/tether-debug-pairing-uri"
xcrun simctl launch "$UDID" "$BUNDLE" >/dev/null
DEVICE=""
for _ in $(seq 1 40); do
    host_action devices
    DEVICE="$(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d[0]["device_id"] if len(d)==1 else "")' "$WORK/out")"
    [ -n "$DEVICE" ] && break
    sleep 0.5
done
[ -n "$DEVICE" ] || { echo "e2e: the device never paired" >&2; exit 1; }
echo "e2e: paired device $DEVICE"

# Two sessions that run each line they read.
LOOP='["/bin/sh","-c","echo ready; while :; do IFS= read -r line && eval \"$line\"; done"]'
TETHER_E2E_NAME="ipad-one" TETHER_E2E_CWD="$WORK/project" TETHER_E2E_ARGV="$LOOP" host_action create
ONE="$(cat "$WORK/out")"
TETHER_E2E_NAME="ipad-two" TETHER_E2E_CWD="$WORK/project" TETHER_E2E_ARGV="$LOOP" host_action create
TWO="$(cat "$WORK/out")"
JOURNAL_ONE="$WORK/data/sessions/$ONE/scrollback.log"
JOURNAL_TWO="$WORK/data/sessions/$TWO/scrollback.log"

journal_has() { # journal_has FILE TEXT: the scrollback holds TEXT within 30 s
    for _ in $(seq 1 120); do
        python3 -I -c 'import sys; sys.exit(0 if sys.argv[2].encode() in open(sys.argv[1],"rb").read() else 1)' "$1" "$2" \
            2>/dev/null && return 0
        sleep 0.25
    done
    echo "e2e: the session never printed '$2'" >&2; tail -c 400 "$1" >&2 || true; exit 1
}
state() { # state N KEY: a field of window N's DEBUG state
    python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])).get(sys.argv[2]); print("null" if v is None else (str(v).lower() if isinstance(v,bool) else ("%g" % v if isinstance(v,(int,float)) else v)))' \
        "$DATA/tmp/tether-window-$1.json" "$2" 2>/dev/null || echo "none"
}
wait_state() { # wait_state N KEY VALUE: window N reports KEY=VALUE within 20 s
    for _ in $(seq 1 80); do
        [ "$(state "$1" "$2")" = "$3" ] && return 0
        sleep 0.25
    done
    echo "e2e: window $1 never reported $2=$3 (now $(state "$1" "$2"))" >&2; exit 1
}
win() { # win N LINE...: runs the lines in window N
    printf '%s\n' "${@:2}" > "$DATA/tmp/tether-window-$1-command.tmp"
    mv "$DATA/tmp/tether-window-$1-command.tmp" "$DATA/tmp/tether-window-$1-command"
    for _ in $(seq 1 40); do [ -e "$DATA/tmp/tether-window-$1-command" ] || return 0; sleep 0.25; done
    echo "e2e: window $1 never took '$*'" >&2; exit 1
}
expect() { # expect WHAT ACTUAL WANTED
    [ "$2" = "$3" ] || { echo "e2e: $1: got '$2', expected '$3'" >&2; exit 1; }
    echo "e2e: $1: $2"
}
journal_has "$JOURNAL_ONE" "ready"
journal_has "$JOURNAL_TWO" "ready"

# 1. The split view at regular width; ⌘1 opens the first session in sidebar order.
xcrun simctl terminate "$UDID" "$BUNDLE"
touch "$DATA/tmp/tether-window.on" "$DATA/tmp/tether-size.on" "$DATA/tmp/tether-transcript.on"
xcrun simctl launch "$UDID" "$BUNDLE" >/dev/null
wait_state 1 layout split
expect "nothing selected at launch" "$(state 1 session)" "null"
wait_state 1 sessions 2
# Sidebar order (as the host lists its sessions): S1 is ⌘1, S2 is ⌘2.
read -r S1 S2 < <(python3 -I -c 'import json,sys; print(*json.load(open(sys.argv[1]))["order"])' "$DATA/tmp/tether-window-1.json")
echo "e2e: sidebar order: $S1 $S2"
J1="$WORK/data/sessions/$([ "$S1" = ipad-one ] && echo "$ONE" || echo "$TWO")/scrollback.log"
win 1 "session 1"
wait_state 1 session $S1
wait_state 1 live true
printf 'echo first-typed\r' > "$DATA/tmp/tether-debug-type"
journal_has "$J1" "first-typed"
sleep 1
xcrun simctl io "$UDID" screenshot "$SHOTS/ios-ipad-1-split.png" >/dev/null

# 2. Session shortcuts.
win 1 "session 2"; wait_state 1 session $S2
win 1 "previous"; wait_state 1 session $S1
win 1 "next"; wait_state 1 session $S2
win 1 "next"; wait_state 1 session $S1
win 1 "session 9"; sleep 1
expect "⌘9 with two sessions" "$(state 1 session)" "$S1"
wait_state 1 live true

# 3. Font, Esc and the local clear.
FONT="$(state 1 font)"
win 1 "font+"; wait_state 1 font "$(python3 -I -c 'import sys; print("%g" % (float(sys.argv[1])+1))' "$FONT")"
win 1 "font-"; wait_state 1 font "$FONT"
win 1 "font+" "font+" "font0"; wait_state 1 font 12
echo "e2e: font ⌘+ ⌘− ⌘0: $FONT → +1 → back → 12"
win 1 "escape"
journal_has "$J1" "^["
printf 'esc-line-end\r' > "$DATA/tmp/tether-debug-type"   # ends the line holding the ESC
journal_has "$J1" "esc-line-end"
sleep 1
BEFORE="$(wc -c < "$J1")"
[ "$(state 1 chars)" -gt 0 ] || { echo "e2e: the view was already empty" >&2; exit 1; }
win 1 "clear"; wait_state 1 chars 0
sleep 1
expect "host bytes after ⌘K" "$(wc -c < "$J1")" "$BEFORE"

# 4. Compact width and back: the same terminal stays attached.
TERMINAL="$(state 1 terminal)"
LINES_BEFORE="$(wc -l < "$DATA/tmp/tether-transcript.jsonl")"
win 1 "width compact"; wait_state 1 layout stack
expect "terminal after the swap to compact" "$(state 1 terminal)" "$TERMINAL"
expect "session after the swap to compact" "$(state 1 session)" "$S1"
printf 'echo compact-typed\r' > "$DATA/tmp/tether-debug-type"
journal_has "$J1" "compact-typed"
sleep 1
xcrun simctl io "$UDID" screenshot "$SHOTS/ios-ipad-2-compact.png" >/dev/null
win 1 "width auto"; wait_state 1 layout split
expect "terminal after the swap back" "$(state 1 terminal)" "$TERMINAL"
printf 'echo split-again\r' > "$DATA/tmp/tether-debug-type"
journal_has "$J1" "split-again"
sleep 1
python3 -I - "$DATA/tmp/tether-transcript.jsonl" "$LINES_BEFORE" <<'PY' || { echo "e2e: the layout swap re-attached the terminal" >&2; exit 1; }
import json, sys
lines = [json.loads(l) for l in open(sys.argv[1])]
before, after = lines[:int(sys.argv[2])], lines[int(sys.argv[2]):]
end = max((l["seq"] + l["len"] for l in before if "seq" in l), default=0)
new = [l for l in after if "seq" in l]
assert new, "no output drawn after the swap"
assert not any("snapshot" in l or "restore" in l for l in after), "a snapshot or restore after the swap"
for l in new:
    assert l["seq"] == end, f"segment at {l['seq']}, expected {end}: replayed again"
    end += l["len"]
print(f"e2e: transcript after the swaps: {len(new)} segments continue at their offsets, no replay")
PY

# 5. A second window keeps its own selection.
win 1 "new-window"
wait_state 2 layout split
win 2 "session 2"; wait_state 2 session $S2
sleep 1
expect "window 1 keeps its session" "$(state 1 session)" "$S1"
expect "window 2 has its own" "$(state 2 session)" "$S2"
sleep 2
xcrun simctl io "$UDID" screenshot "$SHOTS/ios-ipad-3-second-window.png" >/dev/null
wait_state 2 live true
xcrun simctl terminate "$UDID" "$BUNDLE"

kill -TERM "$PID"; wait "$PID" || true; PID=""
echo "e2e: screenshots in $SHOTS"
echo "e2e: OK"
