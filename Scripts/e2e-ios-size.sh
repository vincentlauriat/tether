#!/bin/bash
# End-to-end size ownership (E02 story 2.5, AD-8) on the iOS simulator against a smoke tetherd, the Mac being the
# other attached client (the TetherClient e2e helper over the local socket, device `local`). Never touches the owner's
# setup: tetherd runs with --data-dir in a temp dir, --keystore memory, --no-bonjour, --loopback-only, HOME and SHELL
# in the temp dir, on a simulator the run creates, then shuts down and deletes. The session prints `winch ROWS COLS`
# on every SIGWINCH, so each size the PTY takes is read from its scrollback without typing (typing would claim).
#   1. the phone opens the session and types: it owns the size, the PTY has its grid;
#   2. the Mac resizes to 100x30 and types: it owns the size, the phone hears it and pins the Mac's grid
#      (screenshot ios-size-2-not-owner.png); the Mac leaves: size and owner stay while the phone is idle;
#   3. the phone types again (the Mac attached, listening): the phone owns the size, the Mac hears it;
#   4. the Mac types without resizing: it owns the size and the PTY takes the Mac's last size again.
#
# Usage: Scripts/e2e-ios-size.sh --shots DIR [--binary PATH] [--tsp-port N] [--hook-port N]
#   Build TetherMac (for tetherd) and TetheriOS for the simulator first. Screenshots: DIR/ios-size-*.png.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BINARY=""
SHOTS=""
TSP_PORT=17361
HOOK_PORT=17362
RUNTIME_VERSION="${TETHER_IOS_RUNTIME:-27.2}"

while [ $# -gt 0 ]; do
    case "$1" in
        --binary) BINARY="$2"; shift 2 ;;
        --shots) SHOTS="$2"; shift 2 ;;
        --tsp-port) TSP_PORT="$2"; shift 2 ;;
        --hook-port) HOOK_PORT="$2"; shift 2 ;;
        -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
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
UDID="$(xcrun simctl create tether-e2e-size "$DEVTYPE" "$RUNTIME")"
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

# The session: prints its size on every SIGWINCH and runs each line it reads.
TETHER_E2E_NAME="size-shell" TETHER_E2E_CWD="$WORK/project" \
TETHER_E2E_ARGV='["/bin/sh","-c","trap '"'"'echo \"winch $(stty size)\"'"'"' WINCH; echo size-ready; while :; do IFS= read -r line && eval \"$line\"; done"]' \
    host_action create
SESSION="$(cat "$WORK/out")"
JOURNAL="$WORK/data/sessions/$SESSION/scrollback.log"

journal_has() { # journal_has TEXT [COUNT]: the scrollback holds TEXT at least COUNT times (default 1), within 30 s
    for _ in $(seq 1 120); do
        python3 -I -c 'import sys; d=open(sys.argv[1],"rb").read(); sys.exit(0 if d.count(sys.argv[2].encode()) >= int(sys.argv[3]) else 1)' \
            "$JOURNAL" "$1" "${2:-1}" 2>/dev/null && return 0
        sleep 0.25
    done
    echo "e2e: the session never printed '$1'" >&2; tail -c 600 "$JOURNAL" >&2 || true; exit 1
}
winches() { # number of `winch` lines so far
    python3 -I -c 'import sys,re; print(len(re.findall(rb"winch \d+ \d+", open(sys.argv[1],"rb").read())))' "$JOURNAL"
}
last_winch() { # "COLSxROWS" of the last size the PTY took
    python3 -I -c 'import sys,re; r,c=re.findall(rb"winch (\d+) (\d+)", open(sys.argv[1],"rb").read())[-1]; print(f"{int(c)}x{int(r)}")' "$JOURNAL"
}
host_size() { # "COLSxROWS OWNER" as the host lists the session (read without acting)
    host_action info
    python3 -I -c 'import json,sys; s=[x for x in json.load(open(sys.argv[1])) if x["session_id"]==sys.argv[2]][0]; print("%dx%d %s" % (s["cols"], s["rows"], s["size_owner"]))' \
        "$WORK/out" "$SESSION"
}
phone_state() { # owner pinned COLSxROWS (grid) from the app's DEBUG size file
    python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); print(str(s["owner"]).lower(), str(s["pinned"]).lower(), "%dx%d" % tuple(s["grid"]))' \
        "$DATA/tmp/tether-size.json"
}
wait_phone() { # wait_phone "owner pinned": the app's size file says so within 15 s
    for _ in $(seq 1 60); do
        [ -s "$DATA/tmp/tether-size.json" ] && [ "$(phone_state | cut -d' ' -f1-2)" = "$1" ] && return 0
        sleep 0.25
    done
    echo "e2e: the phone never reached '$1' (now: $(phone_state 2>/dev/null || echo none))" >&2; exit 1
}
settle_phone() { # the phone owns the size: its grid, the PTY's last size and the host's record agree (the keyboard
    # sliding in resizes the grid once more, so wait for them to settle) -> PHONE=COLSxROWS
    local stable=0 previous=""
    for _ in $(seq 1 90); do
        PHONE="$(phone_state | cut -d' ' -f3)"
        if [ "$(last_winch)" = "$PHONE" ] && [ "$(host_size)" = "$PHONE $DEVICE" ] && [ "$PHONE" = "$previous" ]; then
            stable=$((stable + 1))
            [ "$stable" -ge 4 ] && return 0
        else
            stable=0
        fi
        previous="$PHONE"
        sleep 0.5
    done
    echo "e2e: the phone's size never settled (grid $PHONE, PTY $(last_winch), host $(host_size))" >&2; exit 1
}
expect() { # expect WHAT ACTUAL WANTED
    [ "$2" = "$3" ] || { echo "e2e: $1: got '$2', expected '$3'" >&2; exit 1; }
    echo "e2e: $1: $2"
}
mac_drive() { # mac_drive [VAR=value ...]: the Mac attaches, acts as told, holds, leaves
    rm -f "$WORK/out"
    if ! env "$@" TETHER_E2E_SOCKET="$SOCKET" TETHER_E2E_ACTION=drive TETHER_E2E_OUT="$WORK/out" \
            TETHER_E2E_SESSION="$SESSION" swift test --package-path "$ROOT/Packages/TetherClient" \
            --filter PairingE2EHelperTests > "$WORK/helper.out" 2>&1; then
        tail -30 "$WORK/helper.out" >&2; echo "e2e: Mac drive failed" >&2; exit 1
    fi
}
journal_has "size-ready"

# 1. The phone opens the session and types: it owns the size.
xcrun simctl terminate "$UDID" "$BUNDLE"
touch "$DATA/tmp/tether-size.on"
printf '%s' '{"session": "size-shell", "type": "echo phone-typed\r"}' > "$DATA/tmp/tether-debug-terminal.json"
xcrun simctl launch "$UDID" "$BUNDLE" >/dev/null
journal_has "phone-typed" 2
journal_has "winch"
wait_phone "true false"
settle_phone
expect "PTY after the phone typed" "$(last_winch)" "$PHONE"
expect "host after the phone typed" "$(host_size)" "$PHONE $DEVICE"
sleep 1
xcrun simctl io "$UDID" screenshot "$SHOTS/ios-size-1-owner.png" >/dev/null

# 2. The Mac resizes and types: it owns the size; the phone pins the Mac's grid. Then the Mac leaves.
mac_drive TETHER_E2E_RESIZE=100x30 TETHER_E2E_TYPE=$'echo mac-typed\r' TETHER_E2E_HOLD_MS=500
journal_has "mac-typed" 2
expect "PTY after the Mac typed" "$(last_winch)" "100x30"
wait_phone "false true"
expect "phone after the Mac typed (owner pinned grid)" "$(phone_state)" "false true 100x30"
BEFORE="$(winches)"
sleep 3
expect "host after the Mac left, phone idle" "$(host_size)" "100x30 local"
expect "SIGWINCH after the Mac left" "$(winches)" "$BEFORE"
expect "phone still pinned" "$(phone_state)" "false true 100x30"
xcrun simctl io "$UDID" screenshot "$SHOTS/ios-size-2-not-owner.png" >/dev/null

# 3. The phone types while the Mac listens: the phone owns the size again, and the Mac hears it.
rm -f "$WORK/ready"
mac_drive TETHER_E2E_HOLD_MS=6000 TETHER_E2E_READY="$WORK/ready" &
DRIVE=$!
for _ in $(seq 1 240); do [ -e "$WORK/ready" ] && break; sleep 0.25; done
[ -e "$WORK/ready" ] || { echo "e2e: the listening Mac never attached" >&2; exit 1; }
printf 'echo phone-again\r' > "$DATA/tmp/tether-debug-type"
journal_has "phone-again" 2
wait_phone "true false"
wait "$DRIVE" || { echo "e2e: the listening Mac failed" >&2; exit 1; }
OWNERS="$(python3 -I -c 'import json,sys; print(" ".join(json.load(open(sys.argv[1]))["owners"]))' "$WORK/out")"
expect "owners the Mac heard" "$OWNERS" "$DEVICE"
settle_phone
expect "PTY after the phone typed again" "$(last_winch)" "$PHONE"
expect "host after the phone typed again" "$(host_size)" "$PHONE $DEVICE"
sleep 1
xcrun simctl io "$UDID" screenshot "$SHOTS/ios-size-3-owner-again.png" >/dev/null

# 4. The Mac types without resizing: its last size comes back with it.
mac_drive TETHER_E2E_TYPE=$'echo mac-again\r' TETHER_E2E_HOLD_MS=500
journal_has "mac-again" 2
expect "PTY after the Mac typed again" "$(last_winch)" "100x30"
expect "host after the Mac typed again" "$(host_size)" "100x30 local"
wait_phone "false true"
xcrun simctl terminate "$UDID" "$BUNDLE"

kill -TERM "$PID"; wait "$PID" || true; PID=""
echo "e2e: screenshots in $SHOTS"
echo "e2e: OK"
