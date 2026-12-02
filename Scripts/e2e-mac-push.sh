#!/bin/bash
# End-to-end Mac Settings → Notifications, iPhone push (E03 story 4 AC1) against a smoke tetherd. Never touches the
# owner's setup: tetherd runs with --data-dir in a temp dir, --keystore memory (the key lives in that process only,
# never in a Keychain), --push-record (no alert ever leaves the Mac), --no-bonjour, --loopback-only; the app runs with
# -TetherSocketPath (that tetherd), -TetherManageHost NO and -TetherNotifications off. The key is a throwaway P-256
# key generated for the run; no Apple key and no APNs call are involved.
#
# The app is driven through its DEBUG driver (-TetherScriptDir: `push import TEAM KEY PATH` fills the row's fields and
# presses Import, the path of the buttons) and reports the row (push.txt).
#   1. no key: "Push is not set up." (mac-push-1-unset.png);
#   2. a file that is not a P-256 key: a plain error, still not set up, and the key text is in no output;
#   3. the throwaway key: "Push ready" with its key id (mac-push-2-ready.png);
#   4. the app quits and relaunches: it reads "Push ready" again from the host (`host.push_status`)
#      (mac-push-3-relaunched.png);
#   5. neither the app's nor tetherd's output holds the key.
#
# Usage: Scripts/e2e-mac-push.sh --shots DIR [--app PATH] [--tsp-port N] [--hook-port N]
#   Build TetherMac (Debug) first. PATH defaults to TetherMac.app in xcodebuild's products.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP=""
SHOTS=""
TSP_PORT=17461
HOOK_PORT=17462

while [ $# -gt 0 ]; do
    case "$1" in
        --app) APP="$2"; shift 2 ;;
        --shots) SHOTS="$2"; shift 2 ;;
        --tsp-port) TSP_PORT="$2"; shift 2 ;;
        --hook-port) HOOK_PORT="$2"; shift 2 ;;
        -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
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

WORK="$(mktemp -d /tmp/tmpu.XXXXXX)"   # short: the socket path must fit in sun_path (103 bytes)
SOCKET="$WORK/d.sock"
SCRIPT="$WORK/script"
PID=""
APP_PID=""
stop_app() {
    if [ -n "$APP_PID" ] && kill -0 "$APP_PID" 2>/dev/null; then
        kill -TERM "$APP_PID"; sleep 1; kill -KILL "$APP_PID" 2>/dev/null || true
    fi
    APP_PID=""
}
cleanup() {
    stop_app
    if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then kill -TERM "$PID"; sleep 1; kill -KILL "$PID" 2>/dev/null || true; fi
    rm -rf "$WORK"
}
trap cleanup EXIT
mkdir -p "$WORK/home" "$WORK/data" "$SCRIPT"
chmod 700 "$WORK/data"
printf '{"prevent_idle_sleep": false}\n' > "$WORK/data/host.json"
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$WORK/AuthKey_E2EKEY0001.p8" 2>/dev/null
head -1 "$WORK/AuthKey_E2EKEY0001.p8" | grep -q "BEGIN PRIVATE KEY" || { echo "e2e: openssl made no PKCS#8 key" >&2; exit 1; }
printf 'this is not a key\n' > "$WORK/not-a-key.p8"

env -i HOME="$WORK/home" SHELL=/bin/sh PATH=/usr/bin:/bin:/usr/sbin:/sbin LANG=en_US.UTF-8 TMPDIR="$WORK" \
    "$BINARY" --data-dir "$WORK/data" --socket "$SOCKET" --tsp-port "$TSP_PORT" --hook-port "$HOOK_PORT" \
    --keystore memory --no-bonjour --loopback-only --host-name "Smoke Mac" --push-record "$WORK/pushes.jsonl" \
    > "$WORK/tetherd.out" 2>&1 &
PID=$!
for _ in $(seq 1 50); do
    [ -S "$SOCKET" ] && break
    kill -0 "$PID" 2>/dev/null || { echo "e2e: tetherd exited early" >&2; cat "$WORK/tetherd.out" >&2; exit 1; }
    sleep 0.2
done
[ -S "$SOCKET" ] || { echo "e2e: no socket after 10 s" >&2; exit 1; }
echo "e2e: tetherd pid $PID (memory keystore, pushes recorded to a file)"

wait_for() { # wait_for SECONDS DESCRIPTION COMMAND...
    local seconds="$1" what="$2"; shift 2
    for _ in $(seq 1 $((seconds * 5))); do "$@" && return 0; sleep 0.2; done
    echo "e2e: timed out waiting for $what" >&2
    [ -f "$SCRIPT/push.txt" ] && { echo "--- push.txt" >&2; cat "$SCRIPT/push.txt" >&2; }
    exit 1
}
row() { grep -q "$1" "$SCRIPT/push.txt" 2>/dev/null; }
mac() { printf '%s\n' "$1" > "$SCRIPT/command.tmp"; mv "$SCRIPT/command.tmp" "$SCRIPT/command"; }
capture() { # capture NAME: the Settings window, drawn by the app (DevSnapshots; no Screen Recording grant needed)
    rm -f "$SCRIPT/$1.png"
    mac "snapshot $1"
    for _ in $(seq 1 25); do [ -s "$SCRIPT/$1.png" ] && break; sleep 0.2; done
    sleep 0.3
    if [ -s "$SCRIPT/$1.png" ]; then cp "$SCRIPT/$1.png" "$SHOTS/"; echo "e2e: screenshot $SHOTS/$1.png"; \
    else echo "e2e: no screenshot $1.png"; fi
}
launch_app() { # launch_app LOGNAME
    rm -f "$SCRIPT/push.txt"
    "$APP/Contents/MacOS/TetherMac" -TetherSocketPath "$SOCKET" -TetherManageHost NO -TetherNotifications off \
        -TetherScriptDir "$SCRIPT" -ApplePersistenceIgnoreState YES > "$WORK/$1" 2>&1 &
    APP_PID=$!
    sleep 2
    mac "settings notifications"
}

launch_app app1.out
wait_for 30 "the push row" row "^headline	Push is not set up."
echo "e2e: 1. no key: \"Push is not set up.\""
sleep 1
capture mac-push-1-unset
row "^headline	Push is not set up." || { echo "e2e: the row changed while it was captured" >&2; cat "$SCRIPT/push.txt" >&2; exit 1; }

mac "push import E2ETEAM001 E2EKEY0001 $WORK/not-a-key.p8"
wait_for 20 "the refusal" row "^error	That isn't a valid APNs key for this team and key id. Nothing was stored."
row "^headline	Push is not set up." || { echo "e2e: a refused key changed the state" >&2; cat "$SCRIPT/push.txt" >&2; exit 1; }
echo "e2e: 2. not a key: \"$(grep '^error' "$SCRIPT/push.txt" | cut -f2)\""

mac "push import E2ETEAM001 E2EKEY0001 $WORK/AuthKey_E2EKEY0001.p8"
wait_for 20 "Push ready" row "^headline	Push ready"
row "^detail	Key E2EKEY0001, team E2ETEAM001." || { echo "e2e: wrong ids in the row" >&2; cat "$SCRIPT/push.txt" >&2; exit 1; }
echo "e2e: 3. imported: \"Push ready\" — $(grep '^detail' "$SCRIPT/push.txt" | cut -f2)"
sleep 1
capture mac-push-2-ready
stop_app

launch_app app2.out
wait_for 30 "Push ready after a relaunch" row "^headline	Push ready"
echo "e2e: 4. relaunched app reads \"Push ready\" from the host (host.push_status)"
sleep 1
capture mac-push-3-relaunched
stop_app

BODY="$(sed -n 2p "$WORK/AuthKey_E2EKEY0001.p8" | cut -c1-24)"
for f in "$WORK/tetherd.out" "$WORK/app1.out" "$WORK/app2.out" "$SCRIPT/push.txt"; do
    if grep -qF "$BODY" "$f" || grep -q "PRIVATE KEY" "$f"; then echo "e2e: the key reached $(basename "$f")" >&2; exit 1; fi
done
[ ! -s "$WORK/pushes.jsonl" ] || { echo "e2e: an alert was recorded with no device registered" >&2; exit 1; }
echo "e2e: 5. the key is in no output"

kill -TERM "$PID"
STATUS=0
wait "$PID" || STATUS=$?
PID=""
[ "$STATUS" -eq 0 ] || { echo "e2e: tetherd exited $STATUS on SIGTERM" >&2; exit 1; }
if pgrep -f "$WORK" > /dev/null; then echo "e2e: processes left behind" >&2; pgrep -fl "$WORK" >&2; exit 1; fi
echo "e2e: OK"
