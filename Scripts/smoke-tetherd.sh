#!/bin/bash
# Headless smoke test of the built tetherd (story 1.6). Runs the binary directly, never through launchd: it does not
# register a LaunchAgent or login item, and it does not touch ~/Library/Application Support/Tether or the Keychain
# (--keystore memory). It checks that tetherd listens on its Unix socket, on 127.0.0.1:<hook port> and on the TSP
# port (every TCP listener on loopback, none on *:port), that a TetherClient creates, attaches to and kills a
# session, and that SIGTERM leaves nothing behind.
#
# Usage: Scripts/smoke-tetherd.sh [--binary PATH] [--tsp-port N] [--hook-port N]
#   PATH defaults to TetherMac.app/Contents/MacOS/tetherd in xcodebuild's products (build TetherMac first).
#   Ports default to 7341 and 7342 and must be free.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BINARY=""
TSP_PORT=7341
HOOK_PORT=7342

while [ $# -gt 0 ]; do
    case "$1" in
        --binary) BINARY="$2"; shift 2 ;;
        --tsp-port) TSP_PORT="$2"; shift 2 ;;
        --hook-port) HOOK_PORT="$2"; shift 2 ;;
        -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
        *) echo "smoke: unknown argument $1" >&2; exit 2 ;;
    esac
done

if [ -z "$BINARY" ]; then
    BINARY="$(xcodebuild -project "$ROOT/Tether.xcodeproj" -scheme TetherMac -destination 'platform=macOS' \
        -showBuildSettings -json 2>/dev/null | python3 -I -c '
import json, sys
for target in json.load(sys.stdin):
    settings = target["buildSettings"]
    if settings.get("TARGET_NAME") == "TetherMac":
        print(settings["BUILT_PRODUCTS_DIR"] + "/TetherMac.app/Contents/MacOS/tetherd")
        break
')"
fi
[ -x "$BINARY" ] || { echo "smoke: no tetherd at '$BINARY' (build TetherMac first)" >&2; exit 1; }

# Read-only snapshot of what the owner's real setup looks like; compared after the run.
snapshot() {
    python3 -I - <<'PY'
import os, subprocess
real = os.path.expanduser("~/Library/Application Support/Tether")
def run(*cmd):
    return subprocess.run(cmd, capture_output=True).returncode
listing = sorted(os.listdir(real)) if os.path.isdir(real) else None
print("data_dir", listing)
print("launchd", run("launchctl", "print", f"gui/{os.getuid()}/fr.lauriat.tether.daemon"))
for service in ("fr.lauriat.tether.identity", "fr.lauriat.tether.hook", "fr.lauriat.tether.apns"):
    print("keychain", service, run("security", "find-generic-password", "-s", service))
PY
}

# listening PID PORT...: every PORT has a TCP listener owned by PID (lsof parsed with Python, not grep).
listening() {
    python3 -I - "$@" <<'PY'
import subprocess, sys
pid, ports = sys.argv[1], sys.argv[2:]
out = subprocess.run(["lsof", "-nP", "-a", "-p", pid, "-iTCP", "-sTCP:LISTEN", "-F", "n"],
                     capture_output=True, text=True).stdout
names = [line[1:] for line in out.splitlines() if line.startswith("n")]
missing = [p for p in ports if not any(n.endswith(":" + p) for n in names)]
print("listeners:", " ".join(names))
sys.exit(1 if missing else 0)
PY
}

# port_free PORT: nobody listens on PORT.
port_free() {
    python3 -I - "$1" <<'PY'
import subprocess, sys
out = subprocess.run(["lsof", "-nP", f"-iTCP:{sys.argv[1]}", "-sTCP:LISTEN", "-F", "p"],
                     capture_output=True, text=True).stdout
sys.exit(1 if out.strip() else 0)
PY
}

for port in "$TSP_PORT" "$HOOK_PORT"; do
    port_free "$port" || { echo "smoke: port $port is in use; stop whatever holds it or pick another" >&2; exit 1; }
done

BEFORE="$(snapshot)"
WORK="$(mktemp -d /tmp/tsmk.XXXXXX)"   # short: the socket path must fit in sun_path (103 bytes)
SOCKET="$WORK/d.sock"
PID=""
cleanup() {
    if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then kill -TERM "$PID"; sleep 1; kill -KILL "$PID" 2>/dev/null || true; fi
    rm -rf "$WORK"
}
trap cleanup EXIT

"$BINARY" --data-dir "$WORK/data" --socket "$SOCKET" --tsp-port "$TSP_PORT" --hook-port "$HOOK_PORT" \
    --keystore memory --no-bonjour --loopback-only > "$WORK/tetherd.out" 2>&1 &
PID=$!

for _ in $(seq 1 50); do
    [ -S "$SOCKET" ] && break
    kill -0 "$PID" 2>/dev/null || { echo "smoke: tetherd exited early" >&2; cat "$WORK/tetherd.out" >&2; exit 1; }
    sleep 0.2
done
[ -S "$SOCKET" ] || { echo "smoke: no socket after 10 s" >&2; exit 1; }
echo "smoke: tetherd pid $PID, socket $SOCKET"

listening "$PID" "$TSP_PORT" "$HOOK_PORT" || { echo "smoke: missing TCP listener" >&2; exit 1; }
python3 -I - "$PID" "$SOCKET" "$HOOK_PORT" <<'PY' || { echo "smoke: listener check failed" >&2; exit 1; }
import subprocess, sys
pid, socket, hook = sys.argv[1:]
unix = subprocess.run(["lsof", "-nP", "-a", "-p", pid, "-U", "-F", "n"], capture_output=True, text=True).stdout
if not any(line[1:] == socket for line in unix.splitlines() if line.startswith("n")):
    sys.exit(f"socket {socket} not held by tetherd")
tcp = subprocess.run(["lsof", "-nP", "-a", "-p", pid, f"-iTCP:{hook}", "-sTCP:LISTEN", "-F", "n"],
                     capture_output=True, text=True).stdout
names = [line[1:] for line in tcp.splitlines() if line.startswith("n")]
if names != [f"127.0.0.1:{hook}"]:
    sys.exit(f"hook listener is {names}, expected loopback only")
# --loopback-only: no TCP listener of tetherd may sit on a wildcard address (*:port, IPv4 or IPv6).
every = subprocess.run(["lsof", "-nP", "-a", "-p", pid, "-iTCP", "-sTCP:LISTEN", "-F", "n"],
                       capture_output=True, text=True).stdout
all_names = [line[1:] for line in every.splitlines() if line.startswith("n")]
wildcard = [n for n in all_names if not (n.startswith("127.0.0.1:") or n.startswith("[::1]:"))]
if wildcard:
    sys.exit(f"non-loopback listeners in --loopback-only mode: {wildcard}")
print(f"unix socket ok; all TCP listeners loopback: {' '.join(all_names)}")
PY

OUT="$WORK/client.out"
if ! TETHER_SMOKE_SOCKET="$SOCKET" swift test --package-path "$ROOT/Packages/TetherClient" \
        --filter DaemonSmokeTests > "$OUT" 2>&1; then
    tail -40 "$OUT" >&2; echo "smoke: client test failed" >&2; exit 1
fi
python3 -I - "$OUT" <<'PY' || { echo "smoke: the client test did not run" >&2; exit 1; }
import sys
text = open(sys.argv[1]).read()
line = next((l for l in text.splitlines() if l.startswith("smoke-client: OK")), None)
if line is None or "skipped" in text:
    sys.exit(1)
print(line)
PY

top -l 2 -s 1 -stats pid,command,idlew -pid "$PID" | tail -1 | sed 's/^/smoke: idle wake-ups sample: /'

kill -TERM "$PID"
STATUS=0
wait "$PID" || STATUS=$?
[ "$STATUS" -eq 0 ] || { echo "smoke: tetherd exited $STATUS on SIGTERM" >&2; cat "$WORK/tetherd.out" >&2; exit 1; }
PID=""
[ ! -e "$SOCKET" ] || { echo "smoke: socket left behind" >&2; exit 1; }
for port in "$TSP_PORT" "$HOOK_PORT"; do
    port_free "$port" || { echo "smoke: port $port still has a listener" >&2; exit 1; }
done
if pgrep -f "$WORK" > /dev/null; then echo "smoke: processes left behind" >&2; pgrep -fl "$WORK" >&2; exit 1; fi

AFTER="$(snapshot)"
if [ "$BEFORE" != "$AFTER" ]; then
    echo "smoke: the owner's real data dir, launchd or Keychain state changed" >&2
    diff <(echo "$BEFORE") <(echo "$AFTER") >&2 || true
    exit 1
fi
echo "$AFTER" | sed 's/^/smoke: unchanged /'
echo "smoke: OK"
