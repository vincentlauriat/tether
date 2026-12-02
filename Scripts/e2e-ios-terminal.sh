#!/bin/bash
# End-to-end live terminal on the iOS simulator against a smoke tetherd (E02 story 2.2). Never touches the owner's
# setup: tetherd runs with --data-dir in a temp dir, --keystore memory, --no-bonjour, --loopback-only, HOME and SHELL
# pointing into the temp dir (no personal profile, prompt or path reaches a session), and the run uses a simulator
# it creates, then shuts down and deletes. Steps:
#   1. pair the app (DEBUG one-shot pairing file, as in e2e-ios-pairing.sh);
#   2. create two sessions on the host, as the Mac menu would: a running /bin/sh that printed a marker, and one
#      that exited with status 3; screenshot the Sessions tab (both listed, Running and Exited);
#   3. relaunch with the DEBUG terminal script: the app opens the running session like a row tap and, once live,
#      types `echo $((6*7)); stty size` through the surface; the host's scrollback must hold the marker, a line `42`
#      and the input exactly once, and the PTY must have the phone's grid (above the keyboard), not 80x24;
#      screenshot the terminal.
#
# Usage: Scripts/e2e-ios-terminal.sh --shots DIR [--binary PATH] [--tsp-port N] [--hook-port N]
#   Build TetherMac (for tetherd) and TetheriOS for the simulator first. Screenshots: DIR/ios-terminal-*.png.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BINARY=""
SHOTS=""
TSP_PORT=17351
HOOK_PORT=17352
RUNTIME_VERSION="${TETHER_IOS_RUNTIME:-27.2}"

while [ $# -gt 0 ]; do
    case "$1" in
        --binary) BINARY="$2"; shift 2 ;;
        --shots) SHOTS="$2"; shift 2 ;;
        --tsp-port) TSP_PORT="$2"; shift 2 ;;
        --hook-port) HOOK_PORT="$2"; shift 2 ;;
        -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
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
iphones = [d for d in devices if d["name"].startswith("iPhone")] or devices
if not iphones:
    sys.exit("e2e: no iOS " + sys.argv[1] + " device type")
print(runtime, iphones[0]["deviceTypeIdentifier"])
' "$RUNTIME_VERSION")
UDID="$(xcrun simctl create tether-e2e-terminal "$DEVTYPE" "$RUNTIME")"
xcrun simctl boot "$UDID"
xcrun simctl bootstatus "$UDID" >/dev/null
xcrun simctl keychain "$UDID" reset
xcrun simctl install "$UDID" "$APP"
echo "e2e: simulator $UDID booted, app installed"
DATA="$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)"
mkdir -p "$DATA/tmp"

# 1. Pair (the loopback-only host advertises 127.0.0.1 alone).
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

# 2. Two sessions made on the host; the Sessions tab lists them.
TETHER_E2E_NAME="build-shell" TETHER_E2E_CWD="$WORK/project" \
TETHER_E2E_ARGV='["/bin/sh","-c","printf \"tether-e2e-marker\\n\"; PS1=\"$ \" exec /bin/sh -i"]' host_action create
SESSION="$(cat "$WORK/out")"
TETHER_E2E_NAME="tests" TETHER_E2E_CWD="$WORK/project" \
TETHER_E2E_ARGV='["/bin/sh","-c","echo all tests passed; exit 3"]' host_action create
JOURNAL="$WORK/data/sessions/$SESSION/scrollback.log"
for _ in $(seq 1 40); do
    grep -q "tether-e2e-marker" "$JOURNAL" 2>/dev/null && break
    sleep 0.25
done
grep -q "tether-e2e-marker" "$JOURNAL" || { echo "e2e: the host session never printed its marker" >&2; exit 1; }

wait_seen() { # wait_seen SINCE_MS: the relaunched app completed Hello/Welcome
    for _ in $(seq 1 60); do
        host_action devices
        python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if d and d[0]["last_seen_at"] >= int(sys.argv[2]) else 1)' \
            "$WORK/out" "$1" && return 0
        sleep 0.5
    done
    echo "e2e: the app never reconnected" >&2; exit 1
}
now_ms() { python3 -I -c 'import time; print(int(time.time() * 1000))'; }

xcrun simctl terminate "$UDID" "$BUNDLE"
SINCE="$(now_ms)"
xcrun simctl launch "$UDID" "$BUNDLE" >/dev/null
wait_seen "$SINCE"
sleep 1.5
xcrun simctl io "$UDID" screenshot "$SHOTS/ios-terminal-1-sessions.png" >/dev/null
echo "e2e: Sessions tab captured"

# 3. Open the running session and type through the surface (DEBUG terminal script).
xcrun simctl terminate "$UDID" "$BUNDLE"
printf '%s' '{"session": "build-shell", "type": "echo $((6*7)); stty size\r"}' > "$DATA/tmp/tether-debug-terminal.json"
SINCE="$(now_ms)"
xcrun simctl launch "$UDID" "$BUNDLE" >/dev/null
wait_seen "$SINCE"
for _ in $(seq 1 60); do
    python3 -I - "$JOURNAL" <<'PY' && break
import sys
lines = open(sys.argv[1], "rb").read().replace(b"\r", b"").split(b"\n")
sys.exit(0 if b"42" in [l.strip() for l in lines] else 1)
PY
    sleep 0.5
done
sleep 1.5
xcrun simctl io "$UDID" screenshot "$SHOTS/ios-terminal-2-live.png" >/dev/null
python3 -I - "$JOURNAL" <<'PY' || { echo "e2e: the typed command did not run exactly once on the host" >&2; exit 1; }
import sys
data = open(sys.argv[1], "rb").read().replace(b"\r", b"")
lines = [l.strip() for l in data.split(b"\n")]
answers, echoes = lines.count(b"42"), data.count(b"echo $((6*7))")
sizes = [l for l in lines if len(l.split()) == 2 and all(p.isdigit() for p in l.split())]
rows, cols = map(int, sizes[-1].split()) if sizes else (0, 0)
print(f"e2e: host scrollback: marker {data.count(b'tether-e2e-marker')}, command echoed {echoes}, output 42 x{answers}, "
      f"PTY {cols}x{rows}")
# AD-8: the phone's grid reached the PTY (not the 80-column default), and it is the area above the keyboard and
# accessory bar: a full-screen iPhone grid at 12 pt is about 55 rows, the one above the keyboard about half that.
sys.exit(0 if answers == 1 and echoes == 1 and b"tether-e2e-marker" in data and 0 < cols < 80
         and 0 < rows < 40 else 1)
PY
[ ! -e "$DATA/tmp/tether-debug-terminal.json" ] || { echo "e2e: the app never read its terminal script" >&2; exit 1; }
xcrun simctl terminate "$UDID" "$BUNDLE"

kill -TERM "$PID"; wait "$PID" || true; PID=""
echo "e2e: screenshots in $SHOTS"
echo "e2e: OK"
