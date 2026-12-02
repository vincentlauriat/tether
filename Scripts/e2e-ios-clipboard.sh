#!/bin/bash
# End-to-end clipboard and paste on the iOS simulator against a smoke tetherd (E02 story 2.4). Never touches the
# owner's setup: tetherd runs with --data-dir in a temp dir, --keystore memory, --no-bonjour, --loopback-only, HOME and SHELL
# pointing into the temp dir (no personal profile, prompt or path reaches a session), and the run uses a simulator
# it creates, then shuts down and deletes. Steps:
#   1. pair the app (DEBUG one-shot pairing file, as in e2e-ios-pairing.sh);
#   2. OSC 52: the app types a `printf` of an OSC 52 write into a host shell; the app's DEBUG clipboard record
#      must show exactly one write with the text's digest, read back from UIPasteboard; reopening the session
#      replays the same bytes and must not apply them again (a write in replayed history is dropped);
#   3. paste: a host program enables bracketed paste (mode 2004) and copies its raw input to a file; the app puts
#      six lines on its pasteboard and presses the accessory bar's Paste key (DEBUG script): the confirmation must show (screenshot DIR/ios-paste-confirm.png) with nothing sent yet, and once
#      confirmed the program must read `ESC[200~` + the six lines joined by CR + `ESC[201~`, exactly once.
#
# Usage: Scripts/e2e-ios-clipboard.sh --shots DIR [--binary PATH] [--tsp-port N] [--hook-port N]
#   Build TetherMac (for tetherd) and TetheriOS for the simulator first. Screenshot: DIR/ios-paste-confirm.png.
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
UDID="$(xcrun simctl create tether-e2e-clipboard "$DEVTYPE" "$RUNTIME")"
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
run_script() { # run_script JSON: relaunch the app with a DEBUG terminal script
    xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
    printf '%s' "$1" > "$DATA/tmp/tether-debug-terminal.json"
    local since; since="$(now_ms)"
    xcrun simctl launch "$UDID" "$BUNDLE" >/dev/null
    wait_seen "$since"
}

# 2. OSC 52 from a host shell lands on the device clipboard. The proof is the app's own DEBUG record (digest of each
# write and whether UIPasteboard reads it back; never the text): `simctl pbpaste` proved unreliable on a fresh
# simulator (empty or stale values in some runs), so it is reported, not asserted.
touch "$DATA/tmp/tether-clipboard.on"
TETHER_E2E_NAME="clip-shell" TETHER_E2E_CWD="$WORK/project" \
TETHER_E2E_ARGV='["/bin/sh","-c","PS1=\"$ \" exec /bin/sh -i"]' host_action create
CLIP_TEXT="tether-osc52-$RANDOM$RANDOM"
CLIP_B64="$(printf '%s' "$CLIP_TEXT" | base64)"
CLIP_SHA="$(printf '%s' "$CLIP_TEXT" | shasum -a 256 | cut -d' ' -f1)"
OSC_SCRIPT="$(CLIP_B64="$CLIP_B64" python3 -I - <<'EOF'
import json, os
text = "printf '\\033]52;c;" + os.environ["CLIP_B64"] + "\\007'; echo osc52-sent\r"
print(json.dumps({"session": "clip-shell", "type": text}))
EOF
)"
CLIP_LOG="$DATA/tmp/tether-clipboard.jsonl"
clip_writes() { if [ -f "$CLIP_LOG" ]; then wc -l < "$CLIP_LOG" | tr -d ' '; else echo 0; fi; }
run_script "$OSC_SCRIPT"
for _ in $(seq 1 60); do [ "$(clip_writes)" -ge 1 ] && break; sleep 0.5; done
python3 -I - "$CLIP_LOG" "$CLIP_SHA" <<'EOF' || { echo "e2e: OSC 52 did not reach the device clipboard" >&2; exit 1; }
import json, sys
writes = [json.loads(line) for line in open(sys.argv[1])]
print(f"e2e: app clipboard writes: {writes}")
sys.exit(0 if len(writes) == 1 and writes[0]["sha256"] == sys.argv[2] and writes[0]["readback"] else 1)
EOF
echo "e2e: OSC 52 write landed on the device clipboard (UIPasteboard read back the same text)"
echo "e2e: (info) simctl pbpaste: '$(xcrun simctl pbpaste "$UDID" 2>/dev/null || true)'"

# The same OSC 52, replayed when the session is reopened, is not applied again.
run_script '{"session": "clip-shell"}'
sleep 4
[ ! -e "$DATA/tmp/tether-debug-terminal.json" ] || { echo "e2e: the app never read its terminal script" >&2; exit 1; }
[ "$(clip_writes)" = 1 ] || { echo "e2e: a replayed OSC 52 was applied ($(clip_writes) writes)" >&2; exit 1; }
echo "e2e: replayed OSC 52 ignored"

# 3. A six-line paste into a program that enabled bracketed paste: confirmed first, then wrapped.
SINK="$WORK/paste.bin"
: > "$SINK"
SINK_ARGV="$(SINK="$SINK" python3 -I - <<'EOF'
import json, os
command = "printf '\\033[?2004h'; stty raw -echo; printf 'sink-ready'; exec cat > '" + os.environ["SINK"] + "'"
print(json.dumps(["/bin/sh", "-c", command]))
EOF
)"
TETHER_E2E_NAME="paste-sink" TETHER_E2E_CWD="$WORK/project" TETHER_E2E_ARGV="$SINK_ARGV" host_action create
SINK_LOG="$WORK/data/sessions/$(cat "$WORK/out")/scrollback.log"
for _ in $(seq 1 40); do
    grep -q "sink-ready" "$SINK_LOG" 2>/dev/null && break
    sleep 0.25
done
grep -q "sink-ready" "$SINK_LOG" || { echo "e2e: the paste sink never started" >&2; exit 1; }
rm -f "$DATA/tmp/tether-paste-pending.json"
# The app puts the six lines on its pasteboard itself (DEBUG `paste_text`), then presses the accessory bar's Paste key:
# `simctl pbcopy` proved unreliable on a fresh simulator (the app sometimes read an older value), and text from
# another app brings iOS's paste prompt, which a script cannot answer (checked by hand on a device).
run_script '{"session": "paste-sink", "paste": true, "paste_text": "echo one\necho two\necho three\necho four\necho five\necho six", "paste_after_ms": 1500, "confirm_after_ms": 15000}'
for _ in $(seq 1 60); do
    [ -s "$DATA/tmp/tether-paste-pending.json" ] && break
    sleep 0.25
done
PASTE_AT="$(now_ms)"
if [ ! -s "$DATA/tmp/tether-paste-pending.json" ]; then
    xcrun simctl io "$UDID" screenshot "$SHOTS/ios-paste-failed.png" >/dev/null 2>&1 || true
    echo "e2e: the paste confirmation never showed (screen in $SHOTS/ios-paste-failed.png)" >&2; exit 1
fi
python3 -I -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))["lines"] == 6 else 1)' \
    "$DATA/tmp/tether-paste-pending.json" || { echo "e2e: the confirmation does not count 6 lines" >&2; exit 1; }
sleep 1.5
xcrun simctl io "$UDID" screenshot "$SHOTS/ios-paste-confirm.png" >/dev/null
if [ -s "$SINK" ]; then
    python3 -I -c 'import sys; print("e2e: the PTY already read", repr(open(sys.argv[1], "rb").read()))' "$SINK" >&2
    echo "e2e: bytes reached the PTY before the paste was confirmed ($(( $(now_ms) - PASTE_AT )) ms after the paste)" >&2
    exit 1
fi
echo "e2e: confirmation shown (6 lines), nothing sent yet"
for _ in $(seq 1 60); do
    python3 -I -c 'import sys; sys.exit(0 if open(sys.argv[1], "rb").read().endswith(b"\x1b[201~") else 1)' "$SINK" && break
    sleep 0.25
done
sleep 1
python3 -I - "$SINK" <<'EOF' || { echo "e2e: the PTY did not read the bracketed paste exactly once" >&2; exit 1; }
import sys
data = open(sys.argv[1], "rb").read()
lines = [b"echo " + w for w in (b"one", b"two", b"three", b"four", b"five", b"six")]
expected = b"\x1b[200~" + b"\r".join(lines) + b"\x1b[201~"
print(f"e2e: PTY read {len(data)} bytes: {data!r}")
sys.exit(0 if data == expected else 1)
EOF
xcrun simctl terminate "$UDID" "$BUNDLE"

kill -TERM "$PID"; wait "$PID" || true; PID=""
echo "e2e: screenshot in $SHOTS"
echo "e2e: OK"
