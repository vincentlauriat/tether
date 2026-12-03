#!/bin/bash
# End-to-end Mac Settings → Agents (E03 story 2): install and remove Tether's Claude Code hooks through the app, on a
# TEMP settings file only. Never touches the owner's setup: tetherd runs with --data-dir in a temp dir,
# --keystore memory, --no-bonjour, --loopback-only, HOME in the temp dir; the app runs with -TetherSocketPath (that
# tetherd), -TetherManageHost NO, -TetherNotifications off and -TetherHookSettingsPath pointing at a copy of
# Scripts/fixtures/claude-settings/settings.json (OMC, superpowers and RTK hooks, a statusLine). The real
# ~/.claude/settings.json is never opened: the script only compares its modification time before and after.
#
# The app is driven through its DEBUG driver (-TetherScriptDir: `hooks install|uninstall` call what the row's buttons
# call and leave the diff on screen, `hooks confirm` is the sheet's confirm button) and reports the row (hooks.txt).
#   1. the row reads "Claude Code: approvals off. Install hook." (mac-hooks-1-off.png);
#   2. Install shows the diff and writes nothing (mac-hooks-2-diff-sheet.png); confirm writes it: a backup equal to the seed,
#      the 8 Tether command hooks on the hook socket, everything else unchanged (mac-hooks-3-on.png);
#   3. a file changed after review is not written (the --if-sha256 path): the row asks for a new review;
#   4. Remove → confirm: the file equals the seed under `jq -S` (parsed JSON equality);
#   5. migration: the seed plus an earlier Tether's 8 loopback-TCP entries reads "approvals need an update"
#      (mac-hooks-5-outdated.png); tetherd (--claude-settings, --legacy-hook-port) holds that port and answers every
#      request 200 with an empty body (no decision); the app, relaunched, raises the update alert
#      (mac-hooks-5-alert-alert.png) and the menu bar panel's row; "Review update…" opens the install diff, which
#      removes them and adds the current ones (mac-hooks-6-migration-sheet.png); confirm leaves exactly a fresh install,
#      and tetherd releases the port;
#   6. settings that are not JSON: the row shows a plain error with Details, the file bytes are untouched
#      (mac-hooks-4-error.png).
#
# Usage: Scripts/e2e-mac-hooks.sh --shots DIR [--app PATH] [--tsp-port N] [--legacy-port N]
#   --legacy-port: the port the seeded earlier entries name (-TetherHookPort, tetherd --legacy-hook-port).
#   Build TetherMac (Debug) first. PATH defaults to TetherMac.app in xcodebuild's products.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP=""
SHOTS=""
TSP_PORT=17451
LEGACY_PORT=17452

while [ $# -gt 0 ]; do
    case "$1" in
        --app) APP="$2"; shift 2 ;;
        --shots) SHOTS="$2"; shift 2 ;;
        --tsp-port) TSP_PORT="$2"; shift 2 ;;
        --legacy-port) LEGACY_PORT="$2"; shift 2 ;;
        -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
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

REAL_SETTINGS="$HOME/.claude/settings.json"
real_mtime() { stat -f %m "$REAL_SETTINGS" 2>/dev/null || echo none; }
REAL_BEFORE="$(real_mtime)"

WORK="$(mktemp -d /tmp/tmhk.XXXXXX)"   # short: the socket path must fit in sun_path (103 bytes)
SOCKET="$WORK/d.sock"
SCRIPT="$WORK/script"
CLAUDE="$WORK/claude"
SETTINGS="$CLAUDE/settings.json"
SEED="$WORK/seed.json"
PID=""
APP_PID=""
cleanup() {
    if [ -n "$APP_PID" ] && kill -0 "$APP_PID" 2>/dev/null; then
        kill -TERM "$APP_PID"; sleep 1; kill -KILL "$APP_PID" 2>/dev/null || true
    fi
    if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then kill -TERM "$PID"; sleep 1; kill -KILL "$PID" 2>/dev/null || true; fi
    rm -rf "$WORK"
}
trap cleanup EXIT
mkdir -p "$WORK/home" "$WORK/data" "$SCRIPT" "$CLAUDE"
chmod 700 "$WORK/data"
printf '{"prevent_idle_sleep": false}\n' > "$WORK/data/host.json"
cp "$ROOT/Scripts/fixtures/claude-settings/settings.json" "$SEED"
cp "$SEED" "$SETTINGS"

env -i HOME="$WORK/home" SHELL=/bin/sh PATH=/usr/bin:/bin:/usr/sbin:/sbin LANG=en_US.UTF-8 TMPDIR="$WORK" \
    "$BINARY" --data-dir "$WORK/data" --socket "$SOCKET" --tsp-port "$TSP_PORT" \
    --claude-settings "$SETTINGS" --legacy-hook-port "$LEGACY_PORT" --legacy-hook-check 1 \
    --keystore memory --no-bonjour --loopback-only --host-name "Smoke Mac" > "$WORK/tetherd.out" 2>&1 &
PID=$!
for _ in $(seq 1 50); do
    [ -S "$SOCKET" ] && break
    kill -0 "$PID" 2>/dev/null || { echo "e2e: tetherd exited early" >&2; cat "$WORK/tetherd.out" >&2; exit 1; }
    sleep 0.2
done
[ -S "$SOCKET" ] || { echo "e2e: no socket after 10 s" >&2; exit 1; }
echo "e2e: tetherd pid $PID, hook socket $WORK/data/hooks.sock, settings $SETTINGS"

wait_for() { # wait_for SECONDS DESCRIPTION COMMAND...
    local seconds="$1" what="$2"; shift 2
    for _ in $(seq 1 $((seconds * 5))); do "$@" && return 0; sleep 0.2; done
    echo "e2e: timed out waiting for $what" >&2
    [ -f "$SCRIPT/hooks.txt" ] && { echo "--- hooks.txt" >&2; cat "$SCRIPT/hooks.txt" >&2; }
    exit 1
}
row() { grep -q "$1" "$SCRIPT/hooks.txt" 2>/dev/null; }
mac() { printf '%s\n' "$1" > "$SCRIPT/command.tmp"; mv "$SCRIPT/command.tmp" "$SCRIPT/command"; }

# capture NAME: the Settings window and its sheet, drawn by the app (DevSnapshots; no Screen Recording grant needed).
capture() {
    rm -f "$SCRIPT/$1.png" "$SCRIPT/$1-sheet.png"
    mac "snapshot $1"
    for _ in $(seq 1 25); do [ -s "$SCRIPT/$1.png" ] && break; sleep 0.2; done
    sleep 0.3
    local f
    for f in "$SCRIPT/$1.png" "$SCRIPT/$1-sheet.png"; do
        [ -s "$f" ] && { cp "$f" "$SHOTS/"; echo "e2e: screenshot $SHOTS/$(basename "$f")"; }
    done
    [ -s "$SCRIPT/$1.png" ] || echo "e2e: no screenshot $1.png"
}

# legacy_answer: what tetherd's sink on the earlier port answers a permission request ("closed" when nothing listens).
legacy_answer() {
    /usr/bin/curl -s -m 3 -o "$WORK/legacy-body" -w '%{http_code}' -X POST -H 'Content-Type: application/json' \
        --data-binary '{"hook_event_name":"PermissionRequest","tool_name":"Bash"}' \
        "http://127.0.0.1:$LEGACY_PORT/v1/claude/permission" 2>/dev/null || echo closed
}
legacy_held() { [ "$(legacy_answer)" = "200" ] && [ ! -s "$WORK/legacy-body" ]; }
legacy_free() { case "$(legacy_answer)" in *closed) return 0 ;; *) return 1 ;; esac; }

launch_app() {
    rm -f "$SCRIPT/hooks.txt"
    "$APP/Contents/MacOS/TetherMac" -TetherSocketPath "$SOCKET" -TetherManageHost NO -TetherNotifications off \
        -TetherScriptDir "$SCRIPT" -TetherHookSettingsPath "$SETTINGS" -TetherHookPort "$LEGACY_PORT" \
        -ApplePersistenceIgnoreState YES >> "$WORK/app.out" 2>&1 &
    APP_PID=$!
    sleep 2
}
legacy_free || { echo "e2e: port $LEGACY_PORT is held with no earlier entries" >&2; exit 1; }
launch_app
mac "settings agents"
wait_for 30 "the Agents row" row "^headline	Claude Code: approvals off. Install hook."
row "^settings	$SETTINGS" || { echo "e2e: the row reads another settings file" >&2; cat "$SCRIPT/hooks.txt" >&2; exit 1; }
row "^install	true" && row "^remove	false" || { echo "e2e: wrong buttons when off" >&2; exit 1; }
echo "e2e: 1. the row reads \"Claude Code: approvals off. Install hook.\" for $SETTINGS"
sleep 1
capture mac-hooks-1-off

# 2. Install: the diff first, nothing written, then the reviewed write.
mac "hooks install"
wait_for 20 "the install diff" row "^proposal	install	"
cmp -s "$SEED" "$SETTINGS" || { echo "e2e: the file changed before the owner confirmed" >&2; exit 1; }
[ "$(ls "$CLAUDE")" = "settings.json" ] || { echo "e2e: a file appeared before confirm: $(ls "$CLAUDE")" >&2; exit 1; }
echo "e2e: 2. diff on screen ($(grep '^proposal' "$SCRIPT/hooks.txt" | cut -f4,5)); nothing written yet"
sleep 1
capture mac-hooks-2-diff
mac "hooks confirm"
wait_for 20 "the hooks to read installed" row "^headline	Claude Code: approvals on."
cat > "$WORK/check-installed.py" <<'PY'
import json, os, sys
seed_path, path, folder, backups_expected, label = sys.argv[1:]
backups = sorted(f for f in os.listdir(folder) if f.startswith("settings.json.tether-backup-"))
assert len(backups) == int(backups_expected), backups
data = json.load(open(path))
def tether(h):
    return "$TETHER_HOOK_SOCKET" in h.get("command", "") and "http://localhost/v1/claude/" in h.get("command", "")
found = [(event, h) for event, groups in data["hooks"].items() for g in groups for h in g["hooks"] if tether(h)]
events = sorted(e for e, _ in found)
assert events == sorted(["PermissionRequest", "SessionStart", "UserPromptSubmit", "PostToolUse", "Notification",
                         "Stop", "SubagentStop", "SessionEnd"]), events
assert all(h["type"] == "command" and "onFailure" not in h for _, h in found), "not plain command hooks"
assert "127.0.0.1" not in json.dumps(data["hooks"]), "a loopback TCP hook is left"
perm = [h for e, h in found if e == "PermissionRequest"][0]
assert perm["timeout"] == 600 and "--unix-socket" in perm["command"] and perm["command"].endswith("exit 0"), perm
assert "http://localhost/v1/claude/permission" in perm["command"], perm
for event in list(data["hooks"]):
    data["hooks"][event] = [g for g in data["hooks"][event] if not all(tether(h) for h in g["hooks"])]
    if not data["hooks"][event]: del data["hooks"][event]
assert data == json.load(open(seed_path)), "install changed something other than Tether's entries"
print(f"e2e: {label}: {len(backups)} backup(s), 8 Tether command hooks on the hook socket, the rest equals the seed")
PY
python3 -I "$WORK/check-installed.py" "$SEED" "$SETTINGS" "$CLAUDE" 1 "2. installed"
BACKUP="$(ls "$CLAUDE" | grep '^settings.json.tether-backup-')"
cmp -s "$CLAUDE/$BACKUP" "$SEED" || { echo "e2e: the backup is not the seed" >&2; exit 1; }
row "^backup	$SETTINGS.tether-backup-" || { echo "e2e: the row does not name the backup" >&2; exit 1; }
sleep 1
capture mac-hooks-3-on

# 3. Reviewed, then changed underneath: the confirmed write refuses (--if-sha256), the other writer's bytes stay.
mac "hooks uninstall"
wait_for 20 "the uninstall diff" row "^proposal	uninstall	"
python3 -I - "$SETTINGS" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
data["env"]["EDITED_BY_SOMEONE_ELSE"] = "1"
open(sys.argv[1], "w").write(json.dumps(data, indent=2) + "\n")
PY
cp "$SETTINGS" "$WORK/edited.json"
mac "hooks confirm"
wait_for 20 "the changed-after-review error" row "^failure	Claude Code's settings changed after you reviewed them."
cmp -s "$WORK/edited.json" "$SETTINGS" || { echo "e2e: a file changed after review was written" >&2; exit 1; }
echo "e2e: 3. changed after review: nothing written, the row asks for a new review"
# Put the reviewed state back (the other writer's key removed) for the clean uninstall below.
python3 -I - "$SETTINGS" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
del data["env"]["EDITED_BY_SOMEONE_ELSE"]
open(sys.argv[1], "w").write(json.dumps(data, indent=2) + "\n")
PY

# 4. Remove: back to the seed.
mac "hooks uninstall"
wait_for 20 "the uninstall diff" row "^proposal	uninstall	"
mac "hooks confirm"
wait_for 20 "the hooks to read off" row "^headline	Claude Code: approvals off. Install hook."
python3 -I -c 'import json,sys; a,b=(json.load(open(p)) for p in sys.argv[1:]); assert a==b, "uninstall left a difference"' \
    "$SEED" "$SETTINGS"
if command -v jq >/dev/null; then
    diff <(jq -S . "$SEED") <(jq -S . "$SETTINGS") > /dev/null || { echo "e2e: jq -S differs after uninstall" >&2; exit 1; }
fi
echo "e2e: 4. removed: the file equals the seed (jq -S)"

# 5. Migration: an earlier Tether's loopback-TCP entries read as an update; Install replaces them.
python3 -I - "$SEED" "$SETTINGS" "$LEGACY_PORT" <<'PY'
import json, sys
seed, path, port = sys.argv[1], sys.argv[2], sys.argv[3]
data = json.load(open(seed))
def http(route, timeout):
    return {"type": "http", "url": f"http://127.0.0.1:{port}/v1/claude/{route}", "timeout": timeout,
            "headers": {"Authorization": "Bearer $TETHER_HOOK_TOKEN", "X-Tether-Session": "$TETHER_SESSION_ID"},
            "allowedEnvVars": ["TETHER_HOOK_TOKEN", "TETHER_SESSION_ID"]}
start = {"type": "command", "timeout": 5, "command": "[ -n \"$TETHER_SESSION_ID\" ] || exit 0; /usr/bin/curl -s -o /dev/null "
         f"-m 2 -X POST --data-binary @- http://127.0.0.1:{port}/v1/claude/event >/dev/null 2>&1; exit 0"}
for event in ["PermissionRequest", "SessionStart", "UserPromptSubmit", "PostToolUse", "Notification", "Stop",
              "SubagentStop", "SessionEnd"]:
    entry = http("permission", 600) if event == "PermissionRequest" else start if event == "SessionStart" else http("event", 2)
    data.setdefault("hooks", {}).setdefault(event, []).append({"hooks": [entry]})
open(path, "w").write(json.dumps(data, indent=2) + "\n")
PY
cp "$SETTINGS" "$WORK/legacy.json"
mac "hooks refresh"
wait_for 20 "the outdated row" row "^headline	Claude Code: approvals need an update. Install hook."
row "^install	true" && row "^remove	true" || { echo "e2e: wrong buttons when outdated" >&2; exit 1; }
echo "e2e: 5. earlier entries: the row reads \"Claude Code: approvals need an update. Install hook.\""
sleep 1
capture mac-hooks-5-outdated
wait_for 20 "tetherd to hold the earlier port" legacy_held
echo "e2e: 5. tetherd holds 127.0.0.1:$LEGACY_PORT and answers 200 with an empty body (no decision)"

# Relaunch: the update alert at launch, the panel row, then "Review update…" opens the install diff.
kill -TERM "$APP_PID"; sleep 1; kill -KILL "$APP_PID" 2>/dev/null || true
launch_app
wait_for 30 "the launch alert" row "^alert	true"
row "^update	true" || { echo "e2e: the panel row is not shown" >&2; cat "$SCRIPT/hooks.txt" >&2; exit 1; }
echo "e2e: 5. relaunched: the update alert is up and the menu bar panel shows \"Claude Code hooks need an update\""
sleep 1
rm -f "$SCRIPT/mac-hooks-5-alert-alert.png"
mac "snapshot mac-hooks-5-alert"
wait_for 10 "the alert snapshot" test -s "$SCRIPT/mac-hooks-5-alert-alert.png"
cp "$SCRIPT/mac-hooks-5-alert-alert.png" "$SHOTS/"
echo "e2e: screenshot $SHOTS/mac-hooks-5-alert-alert.png"
mac "alert review"
wait_for 20 "the migration diff" row "^proposal	install	"
row "^alert	false" || { echo "e2e: the alert stayed up" >&2; exit 1; }
python3 -I - "$SCRIPT/hooks.txt" <<'PY'
import sys
line = next(l for l in open(sys.argv[1]).read().splitlines() if l.startswith("proposal\t"))
fields = dict(f.split("=", 1) for f in line.split("\t")[3:])
assert int(fields["removed"]) > 0 and int(fields["added"]) > 0, line
print(f"e2e: 5. migration diff on screen: {fields['removed']} lines removed, {fields['added']} added")
PY
cmp -s "$WORK/legacy.json" "$SETTINGS" || { echo "e2e: the file changed before the owner confirmed" >&2; exit 1; }
sleep 1
capture mac-hooks-6-migration
mac "hooks confirm"
wait_for 20 "the hooks to read installed after migration" row "^headline	Claude Code: approvals on."
python3 -I "$WORK/check-installed.py" "$SEED" "$SETTINGS" "$CLAUDE" 3 "5. migrated"
wait_for 20 "tetherd to release the earlier port" legacy_free
row "^update	false" || { echo "e2e: the panel row stayed" >&2; exit 1; }
echo "e2e: 5. migrated: tetherd released 127.0.0.1:$LEGACY_PORT, the panel row is gone"
mac "hooks uninstall"
wait_for 20 "the uninstall diff" row "^proposal	uninstall	"
mac "hooks confirm"
wait_for 20 "the hooks to read off" row "^headline	Claude Code: approvals off. Install hook."
python3 -I -c 'import json,sys; a,b=(json.load(open(p)) for p in sys.argv[1:]); assert a==b, "uninstall left a difference"' \
    "$SEED" "$SETTINGS"
echo "e2e: 5. migrated, then removed: the file equals the seed"

# 6. Not JSON: a plain error with Details, the bytes untouched.
printf '{\n  "hooks": {\n    "Stop": [\n' > "$SETTINGS"
cp "$SETTINGS" "$WORK/broken.json"
BEFORE_LIST="$(ls "$CLAUDE")"
mac "hooks refresh"
wait_for 20 "the error row" row "^failure	Tether couldn't read Claude Code's settings."
row "^headline	Claude Code: settings can't be read." || { echo "e2e: wrong headline for malformed settings" >&2; exit 1; }
mac "hooks install"
wait_for 20 "the install refusal" row "^failure	Tether couldn't install its hooks. Claude Code's settings were not changed."
row "^details	.*" || { echo "e2e: no Details" >&2; exit 1; }
cmp -s "$WORK/broken.json" "$SETTINGS" && [ "$(ls "$CLAUDE")" = "$BEFORE_LIST" ] \
    || { echo "e2e: malformed settings were touched" >&2; exit 1; }
echo "e2e: 6. malformed: \"$(grep '^failure' "$SCRIPT/hooks.txt" | cut -f2)\" / Details: $(grep '^details' "$SCRIPT/hooks.txt" | cut -f2)"
sleep 1
capture mac-hooks-4-error

kill -TERM "$APP_PID"; sleep 1; kill -KILL "$APP_PID" 2>/dev/null || true; APP_PID=""
kill -TERM "$PID"
STATUS=0
wait "$PID" || STATUS=$?
PID=""
[ "$STATUS" -eq 0 ] || { echo "e2e: tetherd exited $STATUS on SIGTERM" >&2; exit 1; }
[ "$(real_mtime)" = "$REAL_BEFORE" ] || { echo "e2e: the real ~/.claude/settings.json changed" >&2; exit 1; }
if pgrep -f "$WORK" > /dev/null; then echo "e2e: processes left behind" >&2; pgrep -fl "$WORK" >&2; exit 1; fi
echo "e2e: OK (the real ~/.claude/settings.json was not modified)"
