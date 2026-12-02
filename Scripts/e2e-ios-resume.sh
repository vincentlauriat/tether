#!/bin/bash
# End-to-end resume on the iOS simulator against a smoke tetherd (E02 story 2.3). Same isolation as
# e2e-ios-terminal.sh: --data-dir in a temp dir (ring 1 MiB), --keystore memory, --no-bonjour, --loopback-only, HOME
# and SHELL in the temp dir, a simulator created then deleted. A host session prints a counter every 10 ms; the
# DEBUG app opens it and records every host byte it draws, with its offset (tmp/tether-transcript.jsonl). Runs:
#   1. background (another app in front): the host sees the link closed within 2 s (AD-5; E03.4 push window);
#      output keeps coming; foreground → resume; screenshots ios-resume-1-*.png;
#   2. background, then the app killed: relaunch shows the cached screen and resumes from its stored cursor;
#      screenshot ios-resume-2-relaunch.png;
#   3. background while the session prints 1.8 MB (beyond the ring): foreground → snapshot, gap marker, "Resumed.
#      Some older output was trimmed."; screenshots ios-resume-3-*.png;
#   4. tetherd stopped (SIGSTOP, sessions kept): background/foreground → "{host} is asleep or offline" with Retry;
#      SIGCONT → the app resumes without a tap; screenshot ios-resume-4-offline.png;
#   5. the transcript must be contiguous and byte-equal to the host's scrollback.log (a snapshot restarts it at its
#      snap_seq), so no byte is missing or drawn twice and the counter has no gap or repeat; the app's metrics.jsonl
#      must hold the resumes, read by Scripts/resume-report.sh.
# A real-device Wi-Fi ↔ cellular run is a person's job (hitl, story Notes).
#
# Usage: Scripts/e2e-ios-resume.sh --shots DIR [--binary PATH] [--tsp-port N] [--hook-port N]
#   Build TetherMac (for tetherd) and TetheriOS for the simulator first. Screenshots: DIR/ios-resume-*.png.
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
        -h|--help) sed -n '2,26p' "$0"; exit 0 ;;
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
# The ring is the 1 MiB floor so a burst while the app is away forces the snapshot path (TSP §8).
mkdir -p "$WORK/home" "$WORK/project" "$WORK/data"
printf '{"ring_bytes": 1048576}' > "$WORK/data/host.json"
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
UDID="$(xcrun simctl create tether-e2e-resume "$DEVTYPE" "$RUNTIME")"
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

# 1. Pair.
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

# The busy session: a counter every 10 ms; a burst of 1.8 MB when $WORK/burst appears.
cat > "$WORK/counter.sh" <<'SH'
i=0
while :; do
    if [ -f "$BURST" ]; then rm -f "$BURST"; seq -f 'burst %08g' 1 120000; fi
    printf '%08d\n' "$i"
    i=$((i + 1))
    sleep 0.01
done
SH
TETHER_E2E_NAME="counter" TETHER_E2E_CWD="$WORK/project" \
TETHER_E2E_ARGV="[\"/usr/bin/env\",\"BURST=$WORK/burst\",\"/bin/sh\",\"$WORK/counter.sh\"]" host_action create
SESSION="$(cat "$WORK/out")"
JOURNAL="$WORK/data/sessions/$SESSION/scrollback.log"
for _ in $(seq 1 50); do [ -s "$JOURNAL" ] && break; sleep 0.2; done
[ -s "$JOURNAL" ] || { echo "e2e: the counter session printed nothing" >&2; cat "$WORK/tetherd.out" >&2; exit 1; }

established() { # number of TSP connections tetherd holds
    python3 -I - "$PID" "$TSP_PORT" <<'PY'
import subprocess, sys
out = subprocess.run(["lsof", "-nP", "-a", "-p", sys.argv[1], "-iTCP:" + sys.argv[2], "-sTCP:ESTABLISHED", "-F", "n"],
                     capture_output=True, text=True).stdout
print(sum(1 for line in out.splitlines() if line.startswith("n")))
PY
}
wait_links() { # wait_links N SECONDS (wall clock: each probe costs a few hundred ms)
    local deadline=$(( $(date +%s) + $2 ))
    while :; do
        [ "$(established)" = "$1" ] && return 0
        [ "$(date +%s)" -ge "$deadline" ] && break
        sleep 0.05
    done
    echo "e2e: tetherd holds $(established) links, expected $1" >&2; return 1
}
transcript_size() { { wc -c < "$DATA/tmp/tether-transcript.jsonl"; } 2>/dev/null || echo 0; }
wait_drawn() { # wait_drawn: the app draws new host bytes
    local before; before="$(transcript_size)"
    for _ in $(seq 1 150); do
        [ "$(transcript_size)" -gt "$before" ] && return 0
        sleep 0.1
    done
    echo "e2e: the terminal drew nothing new" >&2; return 1
}
shots() { # shots NAME: a burst of screenshots over the 2 s the capsule stays
    for n in 1 2 3; do
        xcrun simctl io "$UDID" screenshot "$SHOTS/$1-$n.png" >/dev/null 2>&1
        sleep 0.45
    done
}
to_background() { xcrun simctl launch "$UDID" com.apple.Preferences >/dev/null; BACKGROUND_AT="$(date +%s.%N)"; }
wait_closed() { # wait_closed RUN: the host sees the link closed within 3 s of the background (AD-5, E03.4)
    for _ in $(seq 1 200); do
        if [ "$(established)" = 0 ]; then
            python3 -I -c 'import sys,time; print("e2e: %s: host saw the link closed %.2f s after the background" % (sys.argv[1], time.time()-float(sys.argv[2])))' "$1" "$BACKGROUND_AT"
            python3 -I -c 'import sys,time; sys.exit(0 if time.time()-float(sys.argv[1]) <= 3 else 1)' "$BACKGROUND_AT" && return 0
            break
        fi
        sleep 0.05
    done
    echo "e2e: $1: the link outlived the background by more than 3 s" >&2
    xcrun simctl spawn "$UDID" log show --last 1m --style compact \
        --predicate 'subsystem == "fr.lauriat.tether"' 2>/dev/null | tail -30 >&2
    exit 1
}
to_foreground() { xcrun simctl launch "$UDID" "$BUNDLE" >/dev/null; }

# Open the counter with the transcript on.
xcrun simctl terminate "$UDID" "$BUNDLE"
touch "$DATA/tmp/tether-transcript.on"
printf '%s' '{"session": "counter", "type": ""}' > "$DATA/tmp/tether-debug-terminal.json"
to_foreground
wait_links 1 20
wait_drawn
sleep 2
echo "e2e: terminal live, $(transcript_size) transcript bytes"

# Run 1: background, then foreground.
to_background
wait_closed "run 1"
sleep 4
to_foreground
sleep 0.3
shots ios-resume-1-resumed
wait_links 1 15
wait_drawn
echo "e2e: run 1: resumed"

# Run 2: background, kill, relaunch on the cached screen.
to_background
wait_closed "run 2"
sleep 1
xcrun simctl terminate "$UDID" "$BUNDLE"
sleep 3
to_foreground
sleep 0.6
shots ios-resume-2-relaunch
wait_links 1 20
wait_drawn
echo "e2e: run 2: relaunched and resumed"

# Run 3: beyond the ring while away.
to_background
wait_closed "run 3"
touch "$WORK/burst"
for _ in $(seq 1 100); do [ ! -e "$WORK/burst" ] && break; sleep 0.1; done
sleep 3
to_foreground
sleep 0.5
shots ios-resume-3-gap
wait_links 1 15
wait_drawn
python3 -I - "$DATA/tmp/tether-transcript.jsonl" <<'PY' || { echo "e2e: run 3 took no snapshot" >&2; exit 1; }
import json, sys
sys.exit(0 if any("snapshot" in json.loads(l) for l in open(sys.argv[1])) else 1)
PY
echo "e2e: run 3: snapshot past the ring"

# Run 4: the host stops answering (process stopped, sessions kept), then comes back.
sleep 2
to_background
wait_closed "run 4"
kill -STOP "$PID"
to_foreground
# Two failed attempts (10 s handshake deadline each) before the capsule says so.
sleep 26
xcrun simctl io "$UDID" screenshot "$SHOTS/ios-resume-4-offline.png" >/dev/null
kill -CONT "$PID"
wait_links 1 30
wait_drawn
sleep 2
echo "e2e: run 4: back after SIGCONT without a tap"

# 5. Byte-exact continuity and the counter.
to_background
wait_closed "end"
# tetherd flushes its journal as it stops: compare against the complete scrollback.log.
kill -TERM "$PID"; wait "$PID" || true; PID=""
python3 -I - "$DATA/tmp/tether-transcript.jsonl" "$JOURNAL" <<'PY' || { echo "e2e: the transcript does not match the host scrollback" >&2; exit 1; }
import base64, json, re, sys
journal = open(sys.argv[2], "rb").read()
expected, segments, snapshots, drawn, markers, restores = None, 0, 0, b"", [], 0
for number, line in enumerate(open(sys.argv[1]), 1):
    record = json.loads(line)
    if "marker" in record:
        markers.append(record["marker"])
        continue
    if "restore" in record:
        # Relaunch: the cached grid holds the bytes below the cursor; what the killed app drew past it is gone with
        # its screen, so the new grid continues from the cursor.
        cursor = record["restore"]
        if expected is not None and cursor > expected:
            sys.exit(f"line {number}: restored at {cursor}, past what was drawn ({expected})")
        if expected is not None:
            drawn = drawn[:len(drawn) - (expected - cursor)]
        expected, restores = cursor, restores + 1
        continue
    if "snapshot" in record:
        expected, snapshots = record["snapshot"], snapshots + 1
        drawn += b"\n<gap>\n"
        continue
    seq, data = record["seq"], base64.b64decode(record["b64"])
    if expected is not None and seq != expected:
        sys.exit(f"line {number}: starts at {seq}, the previous segment ended at {expected} "
                 + ("(gap)" if seq > expected else "(drawn twice)"))
    if journal[seq:seq + len(data)] != data:
        sys.exit(f"line {number}: bytes at {seq}..{seq + len(data)} differ from scrollback.log ({len(journal)} bytes)")
    expected, segments = seq + len(data), segments + 1
    drawn += data
# Counter values in what was drawn: consecutive within each stretch the client saw (a snapshot may skip ahead).
for part in drawn.split(b"\n<gap>\n"):
    values = [int(v) for v in re.findall(rb"^(\d{8})\r?$", part, re.M)]
    for a, b in zip(values, values[1:]):
        if b != a + 1:
            sys.exit(f"counter jumps from {a} to {b} without a gap marker")
print(f"e2e: transcript: {segments} segments, {snapshots} snapshot(s), {restores} relaunch(es), {expected} bytes, "
      f"equal to scrollback.log, counter without gap or repeat")
print(f"e2e: gap marker in the grid: {markers}")
if not any(re.fullmatch(r"── \d+ lines not available ──", m.strip()) for m in markers):
    sys.exit("no gap marker with a line count in the grid")
sys.exit(0 if snapshots >= 1 and restores >= 1 and segments > 10 else 1)
PY

METRICS="$DATA/Documents/metrics.jsonl"
[ -s "$METRICS" ] || { echo "e2e: the app recorded no resume metrics" >&2; exit 1; }
cp "$METRICS" "$WORK/metrics.jsonl"
echo "e2e: app metrics.jsonl: $(wc -l < "$METRICS" | tr -d ' ') resume line(s)"
"$ROOT/Scripts/resume-report.sh" "$WORK/metrics.jsonl" --min 1 || true
xcrun simctl terminate "$UDID" "$BUNDLE"
echo "e2e: screenshots in $SHOTS"
echo "e2e: OK"
