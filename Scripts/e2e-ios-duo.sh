#!/bin/bash
# End-to-end iPhone Duo fold and hinge (E02 story 2.7) on the iPhone Duo simulator (iOS 27.1 runtime) against a smoke
# tetherd. Never touches the owner's setup: tetherd runs with --data-dir in a temp dir, --keystore memory,
# --no-bonjour, --loopback-only, HOME and SHELL in the temp dir, on a simulator the run creates, then shuts down and
# deletes. The simulator cannot fold (no simctl hinge or display-switch operation; powering the outer display off
# leaves the inner one dark), so the display and the hinge are driven by the DEBUG window overrides: `width regular`
# stands for the inner display, `width compact` for the outer one, `hinge partiallyOpen` + `fold horizontal` for the
# tabletop posture (DebugWindow in Apps/TetheriOS/RootView.swift). Real folding is checked by a person (hitl).
# The session prints `winch ROWS COLS` on each SIGWINCH, so every size the PTY takes is counted.
#   1. outer display: the phone opens the session and types (it owns the size) — ios-duo-1-outer.png;
#   2. unfold as a burst (inner, outer, inner 60 ms apart): split view, one SIGWINCH if the grid changed, never one per
#      step — ios-duo-2-inner-split.png;
#   3. half open, laptop-style: tabletop, one SIGWINCH — ios-duo-3-tabletop.png; fully open: back, one SIGWINCH;
#   4. fold to the outer display: one SIGWINCH;
#   at each step the terminal object, the link and the resume log are unchanged, and the transcript goes on at its
#   offsets with no replay (nothing dropped, nothing twice).
#
# Usage: Scripts/e2e-ios-duo.sh --shots DIR [--binary PATH] [--tsp-port N]
#   Build TetherMac (for tetherd) and TetheriOS for the simulator first. Screenshots: DIR/ios-duo-*.png.
#   TETHER_IOS_RUNTIME (default 27.1) and TETHER_IOS_DEVICE (default "iPhone Duo") pick the simulator.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BINARY=""
SHOTS=""
TSP_PORT=17381
RUNTIME_VERSION="${TETHER_IOS_RUNTIME:-27.1}"   # iPhone Duo exists from the iOS 27.1 runtime
DEVICE_KIND="${TETHER_IOS_DEVICE:-iPhone Duo}"

while [ $# -gt 0 ]; do
    case "$1" in
        --binary) BINARY="$2"; shift 2 ;;
        --shots) SHOTS="$2"; shift 2 ;;
        --tsp-port) TSP_PORT="$2"; shift 2 ;;
        -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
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
    "$BINARY" --data-dir "$WORK/data" --socket "$SOCKET" --tsp-port "$TSP_PORT" \
    --claude-settings "$WORK/claude-settings.json" \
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
UDID="$(xcrun simctl create tether-e2e-duo "$DEVTYPE" "$RUNTIME")"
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

TETHER_E2E_NAME="duo-shell" TETHER_E2E_CWD="$WORK/project" \
TETHER_E2E_ARGV='["/bin/sh","-c","trap '"'"'echo \"winch $(stty size)\"'"'"' WINCH; echo duo-ready; while :; do IFS= read -r line && eval \"$line\"; done"]' \
    host_action create
SESSION="$(cat "$WORK/out")"
JOURNAL="$WORK/data/sessions/$SESSION/scrollback.log"

journal_has() { # journal_has TEXT: the scrollback holds TEXT within 30 s
    for _ in $(seq 1 120); do
        python3 -I -c 'import sys; sys.exit(0 if sys.argv[2].encode() in open(sys.argv[1],"rb").read() else 1)' "$JOURNAL" "$1" \
            2>/dev/null && return 0
        sleep 0.25
    done
    echo "e2e: the session never printed '$1'" >&2; tail -c 400 "$JOURNAL" >&2 || true; exit 1
}
winches() { python3 -I -c 'import sys,re; print(len(re.findall(rb"winch \d+ \d+", open(sys.argv[1],"rb").read())))' "$JOURNAL"; }
last_winch() { python3 -I -c 'import sys,re; r,c=re.findall(rb"winch (\d+) (\d+)", open(sys.argv[1],"rb").read())[-1]; print(f"{int(c)}x{int(r)}")' "$JOURNAL"; }
grid() { python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); print("%dx%d" % tuple(s["grid"]))' "$DATA/tmp/tether-size.json"; }
state() { # state KEY: a field of the window's DEBUG state
    python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])).get(sys.argv[2]); print("null" if v is None else (str(v).lower() if isinstance(v,bool) else ("%g" % v if isinstance(v,(int,float)) else v)))' \
        "$DATA/tmp/tether-window-1.json" "$1" 2>/dev/null || echo "none"
}
wait_state() { # wait_state KEY VALUE within 20 s
    for _ in $(seq 1 80); do [ "$(state "$1")" = "$2" ] && return 0; sleep 0.25; done
    echo "e2e: the window never reported $1=$2 (now $(state "$1"))" >&2; exit 1
}
win() { # win LINE...: runs the lines in the window, in order
    printf '%s\n' "$@" > "$DATA/tmp/tether-window-1-command.tmp"
    mv "$DATA/tmp/tether-window-1-command.tmp" "$DATA/tmp/tether-window-1-command"
    for _ in $(seq 1 40); do [ -e "$DATA/tmp/tether-window-1-command" ] || return 0; sleep 0.25; done
    echo "e2e: the window never took '$*'" >&2; exit 1
}
expect() { [ "$2" = "$3" ] || { echo "e2e: $1: got '$2', expected '$3'" >&2; echo "e2e: PTY sizes so far: $(grep -ao 'winch [0-9]* [0-9]*' "$JOURNAL" | tr '\n' ',')" >&2; exit 1; }; echo "e2e: $1: $2"; }
resumes() { { wc -l < "$DATA/Documents/metrics.jsonl"; } 2>/dev/null | tr -d ' ' || echo 0; }
settled() { # the PTY's last size is the phone's grid and nothing changed for 2 s -> prints COLSxROWS
    local previous="" stable=0
    for _ in $(seq 1 80); do
        local now; now="$(winches) $(last_winch) $(grid)"
        if [ "$now" = "$previous" ] && [ "$(last_winch)" = "$(grid)" ]; then
            stable=$((stable + 1)); [ "$stable" -ge 4 ] && { grid; return 0; }
        else
            stable=0
        fi
        previous="$now"; sleep 0.5
    done
    echo "e2e: the size never settled (PTY $(last_winch), grid $(grid))" >&2; exit 1
}
shot() { # shot FILE: the outer display's screen (the device has two; simctl's default can pick the dark inner one)
    local display
    display="$(xcrun simctl io "$UDID" enumerate | python3 -I -c '
import sys
port = None
for line in sys.stdin:
    line = line.strip()
    if line.startswith("UUID:"):
        port = line.split()[-1]
    elif line == "Default width: 1398" and port:
        print(port); break
')"
    xcrun simctl io "$UDID" screenshot ${display:+--display="$display"} "$SHOTS/$1" >/dev/null
}
TRANSCRIPT_MARK=0
transition() { # transition NAME LAYOUT SHOT LINE...: one display/hinge change (screenshot SHOT, or -); checks one
    # SIGWINCH and the same terminal
    local name="$1" layout="$2" shot="$3"; shift 3
    local before resumed_before grid_before
    before="$(winches)"; resumed_before="$(resumes)"; grid_before="$(grid)"
    TRANSCRIPT_MARK="$(wc -l < "$DATA/tmp/tether-transcript.jsonl")"
    win "$@"
    wait_state layout "$layout"
    local size; size="$(settled)"
    [ "$shot" = "-" ] || shot "$shot"
    # One SIGWINCH when the grid changed, none when it did not (the simulator's forced split can keep the width):
    # never one per step of the burst.
    local wanted=1; [ "$size" = "$grid_before" ] && wanted=0
    expect "$name: new PTY sizes ($grid_before -> $size)" "$(( $(winches) - before ))" "$wanted"
    expect "$name: PTY size is the phone grid" "$(last_winch)" "$size"
    expect "$name: same terminal" "$(state terminal)" "$TERMINAL"
    expect "$name: link live" "$(state live)" "true"
    [ "$(resumes)" = "$resumed_before" ] || { echo "e2e: $name: a resume was logged (re-dial):" >&2; cat "$DATA/Documents/metrics.jsonl" >&2; exit 1; }
    echo "e2e: $name: no resume logged (no re-dial)"
    printf 'echo after-%s\r' "$name" > "$DATA/tmp/tether-debug-type"
    journal_has "after-$name"
    sleep 1
    python3 -I - "$DATA/tmp/tether-transcript.jsonl" "$TRANSCRIPT_MARK" "$name" <<'PY' || { echo "e2e: $name re-attached or lost output" >&2; exit 1; }
import json, sys
lines = [json.loads(l) for l in open(sys.argv[1])]
before, after = lines[:int(sys.argv[2])], lines[int(sys.argv[2]):]
end = max((l["seq"] + l["len"] for l in before if "seq" in l), default=0)
new = [l for l in after if "seq" in l]
assert new, "no output drawn after the transition"
assert not any("snapshot" in l or "restore" in l for l in after), "a snapshot or restore"
for l in new:
    assert l["seq"] == end, f"segment at {l['seq']}, expected {end}"
    end += l["len"]
print(f"e2e: {sys.argv[3]}: transcript continues at its offsets ({len(new)} segments), no replay")
PY
}
journal_has "duo-ready"

# 1. Outer display: open the session and type (the phone owns the size).
xcrun simctl terminate "$UDID" "$BUNDLE"
touch "$DATA/tmp/tether-window.on" "$DATA/tmp/tether-size.on" "$DATA/tmp/tether-transcript.on"
printf '%s' '{"session": "duo-shell", "type": "echo duo-typed\r"}' > "$DATA/tmp/tether-debug-terminal.json"
xcrun simctl launch "$UDID" "$BUNDLE" >/dev/null
journal_has "duo-typed"
wait_state live true
win "width compact" "hinge closed 0" "fold auto"
wait_state layout stack
OUTER="$(settled)"
TERMINAL="$(state terminal)"
echo "e2e: outer display: stack, grid $OUTER"
shot ios-duo-1-outer.png

# 2. Unfold, as the system's burst of size changes, to the inner display.
transition unfold split ios-duo-2-inner-split.png "hinge fullyOpen 3.14159" "width regular" "wait 60" "width compact" "wait 60" "width regular"

# 3. Half open, held laptop-style: tabletop; then fully open again.
transition tabletop tabletop ios-duo-3-tabletop.png "hinge partiallyOpen 1.5708" "fold horizontal"
transition flat split - "hinge fullyOpen 3.14159" "fold auto"

# 4. Fold back to the outer display.
transition fold stack - "hinge closed 0" "width compact"
expect "outer grid after the round trip" "$(grid)" "$OUTER"
xcrun simctl terminate "$UDID" "$BUNDLE"

kill -TERM "$PID"; wait "$PID" || true; PID=""
echo "e2e: screenshots in $SHOTS"
echo "e2e: OK"
