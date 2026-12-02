#!/bin/bash
# End-to-end Mac cockpit (epic-multi-agent-cockpit story 1) against a smoke tetherd. Never touches the owner's setup:
# tetherd runs with --data-dir in a temp dir, --keystore memory, --no-bonjour, --loopback-only, HOME and SHELL in the
# temp dir; the app runs with -TetherSocketPath (that tetherd) and -TetherManageHost NO (never registers the
# LaunchAgent). Eight sessions post real Claude Code hook events to the hook listener from inside their PTY, with the
# token and session id the host exported into them (TETHER_HOOK_TOKEN, TETHER_SESSION_ID):
#   approval, waiting for input, hook-silent error, exit-3 error, running, idle, shell, done;
# then the app opens the cockpit (-TetherOpenOnLaunch cockpit) and writes its rows (-TetherSnapshotDir) before and
# after the running session asks for approval live.
#   0. with no session the cockpit and the menu list nothing (screenshot mac-cockpit-0-empty.png);
#   1. the cockpit order is Needs approval, Waiting for input, Error, Running, Idle/Shell, Done, and the menu bar
#      panel lists the same order (screenshot mac-cockpit-1-attention.png);
#   2. the running session's permission prompt moves it to the top while the cockpit is open
#      (screenshot mac-cockpit-2-live.png);
#   3. with no host on the socket the cockpit shows "The Tether host isn't running." (mac-cockpit-3-host-down.png).
# Screenshots use `screencapture -l` when the terminal has Screen Recording, else the app's own drawing (whose
# sidebar glass comes out blank).
#
# Usage: Scripts/e2e-mac-cockpit.sh --shots DIR [--app PATH] [--tsp-port N] [--hook-port N]
#   Build TetherMac first. PATH defaults to TetherMac.app in xcodebuild's products. Screenshots: DIR/mac-cockpit-*.png.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP=""
SHOTS=""
TSP_PORT=17381
HOOK_PORT=17382

while [ $# -gt 0 ]; do
    case "$1" in
        --app) APP="$2"; shift 2 ;;
        --shots) SHOTS="$2"; shift 2 ;;
        --tsp-port) TSP_PORT="$2"; shift 2 ;;
        --hook-port) HOOK_PORT="$2"; shift 2 ;;
        -h|--help) sed -n '2,21p' "$0"; exit 0 ;;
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

WORK="$(mktemp -d /tmp/tmck.XXXXXX)"   # short: the socket path must fit in sun_path (103 bytes)
SOCKET="$WORK/d.sock"
SNAP="$WORK/snap"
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

# A short hook-silent threshold so the silent session turns Error within seconds; no idle-sleep assertion.
mkdir -p "$WORK/home" "$WORK/data" "$SNAP"
chmod 700 "$WORK/data"
printf '{"hook_silent_seconds": 3, "prevent_idle_sleep": false}\n' > "$WORK/data/host.json"
for project in billing-svc tether-api infra deploy web-app docs-site scratch notes; do mkdir -p "$WORK/$project"; done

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
echo "e2e: tetherd pid $PID, hook listener 127.0.0.1:$HOOK_PORT"

host_action() { # host_action ACTION -> result in $WORK/out (TETHER_E2E_* extras from the environment)
    rm -f "$WORK/out"
    if ! TETHER_E2E_SOCKET="$SOCKET" TETHER_E2E_ACTION="$1" TETHER_E2E_OUT="$WORK/out" \
            swift test --package-path "$ROOT/Packages/TetherClient" --filter PairingE2EHelperTests \
            > "$WORK/helper.out" 2>&1; then
        tail -30 "$WORK/helper.out" >&2; echo "e2e: host action $1 failed" >&2; exit 1
    fi
    [ -s "$WORK/out" ] || { echo "e2e: host action $1 wrote nothing" >&2; exit 1; }
}

# capture FILE: the cockpit window as the WindowServer draws it. Best effort: needs Screen Recording.
capture() {
    local id
    id="$(swift "$ROOT/Scripts/fixtures/window-id.swift" "$APP_PID" Cockpit 2>/dev/null || true)"
    if [ -n "$id" ]; then screencapture -x -o -l "$id" "$1" 2>/dev/null || true; fi
}

# post BODY: one Claude Code hook post from inside the session, as the installed hook sends it.
POST="post() { /usr/bin/curl -s -o /dev/null -m 2 -X POST -H \"Authorization: Bearer \$TETHER_HOOK_TOKEN\" \
-H \"X-Tether-Session: \$TETHER_SESSION_ID\" -H 'Content-Type: application/json' --data-binary \"\$1\" \
http://127.0.0.1:$HOOK_PORT/v1/claude/event; }"
START='{"hook_event_name":"SessionStart","source":"startup"}'
PROMPT='{"hook_event_name":"UserPromptSubmit"}'
TOOL='{"hook_event_name":"PostToolUse","tool_name":"Bash"}'
STOP='{"hook_event_name":"Stop"}'
ASK='{"hook_event_name":"Notification","notification_type":"permission_prompt"}'
INPUT='{"hook_event_name":"Notification","notification_type":"elicitation_dialog"}'

session() { # session NAME SCRIPT: a session in $WORK/NAME running SCRIPT through /bin/sh
    local argv
    argv="$(python3 -I -c 'import json,sys; print(json.dumps(["/bin/sh","-c",sys.argv[1]]))' "$POST; $2")"
    TETHER_E2E_NAME="$1" TETHER_E2E_CWD="$WORK/$1" TETHER_E2E_ARGV="$argv" host_action create
    echo "e2e: session $1 $(cat "$WORK/out")"
}

# 0. Zero sessions: the cockpit shows "No sessions on Smoke Mac" with New Session (screenshot mac-cockpit-0-empty.png).
"$APP/Contents/MacOS/TetherMac" -TetherSocketPath "$SOCKET" -TetherManageHost NO -TetherOpenOnLaunch cockpit \
    -TetherSnapshotDir "$WORK/snap0" -TetherSnapshotAt 3 -ApplePersistenceIgnoreState YES > "$WORK/app0.out" 2>&1 &
APP_PID=$!
for _ in $(seq 1 60); do [ -s "$WORK/snap0/cockpit-order.txt" ] && break; sleep 0.5; done
python3 -I - "$WORK/snap0/cockpit-order.txt" "$WORK/snap0/menu-order.txt" <<'PY' || { echo "e2e: the empty cockpit lists rows" >&2; exit 1; }
import sys
rows = [l for path in sys.argv[1:] for l in open(path).read().splitlines() if l.strip()]
assert not rows, rows
print("e2e: zero sessions: the cockpit and the menu list no rows")
PY
capture "$SNAP/screen-0.png"
if [ -s "$SNAP/screen-0.png" ]; then
    cp "$SNAP/screen-0.png" "$SHOTS/mac-cockpit-0-empty.png"
    echo "e2e: screenshot $SHOTS/mac-cockpit-0-empty.png (screencapture)"
fi
stop_app

session notes      "post '$START'; post '$PROMPT'; post '$STOP'; exit 0"
session scratch    "sleep 3600"
session docs-site  "post '$START'; post '$PROMPT'; post '$STOP'; sleep 3600"
session web-app    "post '$START'; post '$PROMPT'; while [ ! -f '$WORK/ask' ]; do post '$TOOL'; sleep 1; done; post '$ASK'; sleep 3600"
session deploy     "post '$START'; post '$PROMPT'; exit 3"
session infra      "post '$START'; post '$PROMPT'; sleep 3600"
session tether-api "post '$START'; post '$PROMPT'; post '$INPUT'; sleep 3600"
session billing-svc "post '$START'; post '$PROMPT'; post '$ASK'; sleep 3600"

# The host's own view: every session reached the state the cockpit must show.
EXPECTED='{"billing-svc":"waiting_for_approval","tether-api":"waiting_for_input","infra":"working+silent",
"deploy":"exit 3","web-app":"working","docs-site":"idle","scratch":"","notes":"exit 0"}'
host_states_ok() {
    python3 -I - "$WORK/out" "$EXPECTED" <<'PY'
import json, sys
rows = {r["name"]: r for r in json.load(open(sys.argv[1]))}
want = json.loads(sys.argv[2])
def seen(r):
    if r["state"] == "exited":
        return f"exit {r['exit_code']}"
    return r["agent_state"] + ("+silent" if r["hook_silent"] else "")
got = {name: seen(rows[name]) for name in want if name in rows}
print(json.dumps(got, sort_keys=True), file=open(sys.argv[1] + ".states", "w"))
sys.exit(0 if got == want else 1)
PY
}
for _ in $(seq 1 30); do
    host_action info
    host_states_ok && break
    sleep 1
done
host_states_ok || { echo "e2e: host states never matched: $(cat "$WORK/out.states")" >&2; exit 1; }
echo "e2e: host states $(cat "$WORK/out.states")"

# The app: the cockpit opens at launch; rows (and the app's own PNG) at 4 s, then at 14 s after the live prompt.
"$APP/Contents/MacOS/TetherMac" -TetherSocketPath "$SOCKET" -TetherManageHost NO -TetherOpenOnLaunch cockpit \
    -TetherSnapshotDir "$SNAP" -TetherSnapshotAt 4,14 -ApplePersistenceIgnoreState YES > "$WORK/app.out" 2>&1 &
APP_PID=$!
for _ in $(seq 1 60); do [ -s "$SNAP/cockpit-order.txt" ] && break; sleep 0.5; done
[ -s "$SNAP/cockpit-order.txt" ] || { echo "e2e: the app wrote no cockpit rows" >&2; cat "$WORK/app.out" >&2; exit 1; }
capture "$SNAP/screen-1.png"
touch "$WORK/ask"
for _ in $(seq 1 60); do [ -s "$SNAP/cockpit-order-2.txt" ] && break; sleep 0.5; done
[ -s "$SNAP/cockpit-order-2.txt" ] || { echo "e2e: no second cockpit snapshot" >&2; exit 1; }
capture "$SNAP/screen-2.png"

python3 -I - "$SNAP/cockpit-order.txt" "$SNAP/cockpit-order-2.txt" "$SNAP/menu-order.txt" "$SNAP/menu-order-2.txt" <<'PY'
import sys
RANK = {"Needs approval": 0, "Waiting for input": 1, "Error": 2, "Running": 3, "Idle": 4, "Shell": 4,
        "Starting": 4, "Done": 5}
def rows(path):
    return [line.split("\t") for line in open(path).read().splitlines() if line]
def check(path, first, expect):
    r = rows(path)
    print(f"e2e: cockpit {path.rsplit('/', 1)[1]}: " + ", ".join(f"{n} ({s})" for _, n, s in r))
    ranks = [RANK[s] for _, _, s in r]
    assert ranks == sorted(ranks), f"not in attention order: {r}"
    assert [n for _, n, _ in r][:len(first)] == first, f"top rows {r[:len(first)]}, expected {first}"
    got = {n: s for _, n, s in r}
    for name, status in expect.items():
        assert got.get(name) == status, f"{name} shows {got.get(name)}, expected {status}"
    assert len(r) == 8, f"{len(r)} rows, expected 8"
base = {"billing-svc": "Needs approval", "tether-api": "Waiting for input", "infra": "Error", "deploy": "Error",
        "docs-site": "Idle", "scratch": "Shell", "notes": "Done"}
check(sys.argv[1], ["billing-svc", "tether-api"], {**base, "web-app": "Running"})
# Live: web-app asked for approval while the cockpit was open; it moves into the first group.
check(sys.argv[2], [], {**base, "web-app": "Needs approval"})
r = rows(sys.argv[2])
assert {r[0][1], r[1][1]} == {"web-app", "billing-svc"}, f"live change not at the top: {r[:2]}"
# The menu bar panel lists the same sessions in the same order (at most 8).
for cockpit, menu in ((sys.argv[1], sys.argv[3]), (sys.argv[2], sys.argv[4])):
    names = [n for _, n, _ in rows(cockpit)][:8]
    listed = [l for l in open(menu).read().splitlines() if l]
    assert listed == names, f"menu {listed} != cockpit {names}"
print("e2e: the menu bar panel lists the cockpit's order")
PY

for pair in "1:mac-cockpit-1-attention.png" "2:mac-cockpit-2-live.png"; do
    n="${pair%%:*}"; dst="${pair##*:}"
    own="$SNAP/cockpit.png"; [ "$n" = 1 ] || own="$SNAP/cockpit-$n.png"
    if [ -s "$SNAP/screen-$n.png" ]; then
        cp "$SNAP/screen-$n.png" "$SHOTS/$dst"
        echo "e2e: screenshot $SHOTS/$dst (screencapture)"
    elif [ -s "$own" ]; then
        cp "$own" "$SHOTS/$dst"
        echo "e2e: screenshot $SHOTS/$dst (app drawing; no Screen Recording grant, sidebar blank)"
    else
        echo "e2e: no screenshot $n" >&2; exit 1
    fi
done
stop_app

# 3. Host not running: the same app on a socket nobody serves shows the stopped-host state with Start host.
"$APP/Contents/MacOS/TetherMac" -TetherSocketPath "$WORK/none.sock" -TetherManageHost NO -TetherOpenOnLaunch cockpit \
    -ApplePersistenceIgnoreState YES > "$WORK/app2.out" 2>&1 &
APP_PID=$!
sleep 5
capture "$SNAP/screen-3.png"
if [ -s "$SNAP/screen-3.png" ]; then
    cp "$SNAP/screen-3.png" "$SHOTS/mac-cockpit-3-host-down.png"
    echo "e2e: screenshot $SHOTS/mac-cockpit-3-host-down.png (screencapture)"
fi
stop_app

kill -TERM "$PID"
STATUS=0
wait "$PID" || STATUS=$?
PID=""
[ "$STATUS" -eq 0 ] || { echo "e2e: tetherd exited $STATUS on SIGTERM" >&2; exit 1; }
[ ! -e "$SOCKET" ] || { echo "e2e: socket left behind" >&2; exit 1; }
if pgrep -f "$WORK" > /dev/null; then echo "e2e: processes left behind" >&2; pgrep -fl "$WORK" >&2; exit 1; fi
echo "e2e: OK"
