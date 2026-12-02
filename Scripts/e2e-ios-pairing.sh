#!/bin/bash
# End-to-end pairing of the iOS app in a simulator with a smoke tetherd (E02 story 2.1). Never touches the owner's
# setup: tetherd runs with --data-dir in a temp dir, --keystore memory, --no-bonjour, --loopback-only, and the run uses
# a simulator it creates, then shuts down and deletes. Steps:
#   1. issue a pairing code over the local socket (its addrs must be 127.0.0.1 only: tetherd --loopback-only
#      advertises nothing else), inject it as the scanned text (DEBUG path: tmp/tether-debug-pairing-uri in the app container);
#   2. the device must appear in host.device_list; screenshot "Paired with …";
#   3. relaunch without the code: the app reconnects over mutual TLS; once the host reports the device seen
#      (host.devices last_seen_at, set at Welcome) the screenshot shows "Connected" (no fixed sleep: a cold
#      simulator can take longer than any guess);
#   4. revoke the device on the host, relaunch: the revoked screen (screenshot);
#   5. the one-time code must appear nowhere in the app's data and App Group containers or in the simulator log.
#
# Usage: Scripts/e2e-ios-pairing.sh --shots DIR [--binary PATH] [--tsp-port N] [--hook-port N]
#   Build TetherMac (for tetherd) and TetheriOS for the simulator first.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BINARY=""
SHOTS=""
TSP_PORT=17341
HOOK_PORT=17342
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

host_action() { # host_action ACTION [DEVICE_ID] -> result in $WORK/out
    rm -f "$WORK/out"
    if ! TETHER_E2E_SOCKET="$SOCKET" TETHER_E2E_ACTION="$1" TETHER_E2E_OUT="$WORK/out" TETHER_E2E_DEVICE="${2:-}" \
            swift test --package-path "$ROOT/Packages/TetherClient" --filter PairingE2EHelperTests \
            > "$WORK/helper.out" 2>&1; then
        tail -30 "$WORK/helper.out" >&2; echo "e2e: host action $1 failed" >&2; exit 1
    fi
    [ -s "$WORK/out" ] || { echo "e2e: host action $1 wrote nothing" >&2; exit 1; }
}

# A dedicated simulator on the wanted runtime, with an empty keychain.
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
UDID="$(xcrun simctl create tether-e2e-pairing "$DEVTYPE" "$RUNTIME")"
xcrun simctl boot "$UDID"
xcrun simctl bootstatus "$UDID" >/dev/null
xcrun simctl keychain "$UDID" reset
xcrun simctl install "$UDID" "$APP"
echo "e2e: simulator $UDID booted, app installed"
START="$(date '+%Y-%m-%d %H:%M:%S')"

# 1. Pairing code: a loopback-only tetherd advertises 127.0.0.1 alone (checked, never rewritten).
host_action issue
URI="$(cat "$WORK/out")"
python3 -I - "$WORK/out" <<'PY' || { echo "e2e: the loopback-only host advertised a non-loopback address" >&2; exit 1; }
import sys, urllib.parse
addrs = dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(open(sys.argv[1]).read().strip()).query))["addrs"]
sys.exit(0 if addrs == "127.0.0.1" else 1)
PY
# DEBUG path: a one-shot file the app reads and deletes at launch (the launch environment would be logged).
DATA="$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)"
mkdir -p "$DATA/tmp"
printf '%s' "$URI" > "$DATA/tmp/tether-debug-pairing-uri"
xcrun simctl launch "$UDID" "$BUNDLE" >/dev/null

# 2. The device appears on the host.
DEVICE=""
for _ in $(seq 1 40); do
    host_action devices
    DEVICE="$(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d[0]["device_id"] if len(d)==1 else "")' "$WORK/out")"
    [ -n "$DEVICE" ] && break
    sleep 0.5
done
[ -n "$DEVICE" ] || { echo "e2e: the device never appeared in host.device_list" >&2; exit 1; }
echo "e2e: paired device $DEVICE listed by the host"
sleep 2
xcrun simctl io "$UDID" screenshot "$SHOTS/1-paired.png" >/dev/null

# 3. Relaunch: mutual TLS with the stored identity and pin. Wait for the host to see the device's Welcome.
xcrun simctl terminate "$UDID" "$BUNDLE"
RELAUNCH_MS="$(python3 -I -c 'import time; print(int(time.time() * 1000))')"
xcrun simctl launch "$UDID" "$BUNDLE" >/dev/null
SEEN=""
for _ in $(seq 1 60); do
    host_action devices
    SEEN="$(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print("yes" if d and d[0]["last_seen_at"] >= int(sys.argv[2]) else "")' "$WORK/out" "$RELAUNCH_MS")"
    [ -n "$SEEN" ] && break
    sleep 0.5
done
[ -n "$SEEN" ] || { echo "e2e: the relaunched app never completed Hello/Welcome" >&2; exit 1; }
echo "e2e: the relaunched app reconnected (host saw its Welcome)"
sleep 1   # the row turns "Connected" as soon as Welcome lands; leave one frame for SwiftUI
xcrun simctl io "$UDID" screenshot "$SHOTS/2-connected.png" >/dev/null
GROUP="$(xcrun simctl get_app_container "$UDID" "$BUNDLE" group.fr.lauriat.tether)"
python3 -I -c 'import json,sys; names=[h["name"] for h in json.load(open(sys.argv[1]))["hosts"]]; sys.exit(0 if names==["Smoke Mac"] else "e2e: host stored as %r, not by its QR name" % names)' "$GROUP/Tether/hosts.json"
host_action devices
python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if [x["device_id"] for x in d]==[sys.argv[2]] else "e2e: device list changed")' "$WORK/out" "$DEVICE"

# 4. Revoked on the Mac, relaunch.
host_action revoke "$DEVICE"
xcrun simctl terminate "$UDID" "$BUNDLE"
xcrun simctl launch "$UDID" "$BUNDLE" >/dev/null
sleep 4
xcrun simctl io "$UDID" screenshot "$SHOTS/3-revoked.png" >/dev/null
xcrun simctl terminate "$UDID" "$BUNDLE"

# 5. The one-time code is nowhere on the device (containers) nor in the simulator log.
DATA="$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)"
GROUP="$(xcrun simctl get_app_container "$UDID" "$BUNDLE" group.fr.lauriat.tether 2>/dev/null || true)"
# `log show` can stall on a fresh simulator: bounded, retried once; an empty log fails the run (it proves nothing).
python3 -I - "$UDID" "$START" "$WORK/sim.log" <<'PY2' || { echo "e2e: could not read the simulator log" >&2; exit 1; }
import subprocess, sys
udid, start, out = sys.argv[1:]
for attempt in range(2):
    try:
        result = subprocess.run(["xcrun", "simctl", "spawn", udid, "log", "show", "--style", "syslog", "--start", start],
                                capture_output=True, timeout=240)
    except subprocess.TimeoutExpired:
        continue
    if result.stdout.strip():
        open(out, "wb").write(result.stdout)
        sys.exit(0)
sys.exit(1)
PY2
python3 -I - "$URI" "$WORK/sim.log" "$DATA" "$GROUP" <<'PY'
import base64, os, sys, urllib.parse
uri, log, roots = sys.argv[1], sys.argv[2], [r for r in sys.argv[3:] if r]
otp_b64u = dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(uri).query))["otp"]
otp_raw = base64.urlsafe_b64decode(otp_b64u + "=" * (-len(otp_b64u) % 4))
needles = [otp_b64u.encode(), otp_raw, uri.encode(), urllib.parse.quote(otp_b64u).encode()]
hits, scanned = [], 0
for root in roots:
    for dirpath, _, files in os.walk(root):
        for name in files:
            path = os.path.join(dirpath, name)
            try:
                data = open(path, "rb").read()
            except OSError:
                continue
            scanned += 1
            hits += [path for n in needles if n in data]
log_bytes = open(log, "rb").read()
for line in log_bytes.splitlines():
    if any(n in line for n in needles):
        redacted = line
        for n in needles:
            redacted = redacted.replace(n, b"<code>")
        hits.append("simulator log: " + redacted[:160].decode("utf-8", "replace"))
print(f"e2e: scanned {scanned} files in {len(roots)} containers and {len(log_bytes)} log bytes for the code")
cache = [os.path.join(d, f) for r in roots for d, _, fs in os.walk(r) for f in fs if f == "hosts.json"]
print("e2e: host cache at", [c.split("/Containers/")[-1] for c in cache])
sys.exit(f"e2e: the one-time code leaked into {sorted(set(hits))}" if hits else 0)
PY

kill -TERM "$PID"; wait "$PID" || true; PID=""
echo "e2e: screenshots in $SHOTS"
echo "e2e: OK"
