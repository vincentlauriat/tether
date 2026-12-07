#!/usr/bin/env bash
# Installs tetherd on a Linux machine as a systemd user service, listening on the machine's Tailscale address only.
#
# Run it on the Linux host, from a checkout of this repository:
#   Scripts/install-linux-host.sh            build, install, (re)start: the restart ends the running sessions
#   Scripts/install-linux-host.sh --pair     pair one more iPhone: prints the QR, touches nothing else
#
# Needs: Swift 6.4 (swiftly), Tailscale up, systemd with lingering enabled for the user
# (`loginctl enable-linger $USER`, so the service runs without an open session). `qrencode` draws the QR.
#
# Why Tailscale only: a cloud VM has a public address, and binding every interface would put the pairing window
# on the internet. The Tailscale address is stable for the node, so it is written into the unit once.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
bin_dir="$HOME/.local/bin"
unit_dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
unit="$unit_dir/tetherd.service"
fail() { echo "install-linux-host: $*" >&2; exit 1; }

if [[ "${1:-}" == "--pair" ]]; then
    # The running service hands out the code over its local socket: no rebuild, no restart, sessions keep running.
    [[ -x "$bin_dir/tetherd" ]] || fail "tetherd is not installed yet: run this script without --pair first"
    exec "$bin_dir/tetherd" pair
fi

[[ "$(uname -s)" == "Linux" ]] || fail "this script installs the Linux host; on a Mac, install Tether.app"
command -v swift >/dev/null || fail "swift not found (install it with swiftly)"
command -v tailscale >/dev/null || fail "tailscale not found"
listen="$(tailscale ip -4 2>/dev/null | head -1 || true)"
[[ "$listen" =~ ^100\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Tailscale has no IPv4 address ('$listen'): run 'tailscale up' first"
user="$(id -un)"
[[ "$(loginctl show-user "$user" -p Linger 2>/dev/null)" == "Linger=yes" ]] \
    || fail "lingering is off: run 'sudo loginctl enable-linger $user' so tetherd runs without a session"

echo "Building tetherd (release)…"
# Swift runtime linked in: the service keeps working when swiftly updates or removes its toolchain.
build=(swift build -c release --static-swift-stdlib --package-path "$repo/Packages/TetherHost")
"${build[@]}" --product tetherd
"${build[@]}" --product tether-hooks
built="$("${build[@]}" --show-bin-path)"

mkdir -p "$bin_dir" "$unit_dir"
# Replace by rename: a running tetherd keeps its open binary.
for tool in tetherd tether-hooks; do
    install -m 0755 "$built/$tool" "$bin_dir/.$tool.new"
    mv -f "$bin_dir/.$tool.new" "$bin_dir/$tool"
done

cat > "$unit.new" <<EOF
# Written by Scripts/install-linux-host.sh; run it again to update.
[Unit]
Description=Tether host (tetherd)
Documentation=https://github.com/vincentlauriat/tether

[Service]
Type=simple
ExecStart=%h/.local/bin/tetherd --listen $listen
# At boot Tailscale may not have its address yet: the bind fails and systemd tries again every 5 s. If the node's
# Tailscale address ever changes, run this script again to write the new one.
Restart=always
RestartSec=5
# The PTY sessions belong to tetherd: stopping the service ends them, as quitting the host does on a Mac.
KillMode=control-group
# No UMask here: the sessions' shells inherit it. tetherd creates its own private files 0600/0700 explicitly.

[Install]
WantedBy=default.target
EOF
mv -f "$unit.new" "$unit"

systemctl --user daemon-reload
systemctl --user enable tetherd.service >/dev/null
systemctl --user restart tetherd.service

# The service is up when the TSP port answers on the Tailscale address.
answered=false
for _ in $(seq 1 20); do
    if (exec 3<>"/dev/tcp/$listen/7341") 2>/dev/null; then
        answered=true
        break
    fi
    sleep 0.5
done
if ! $answered || ! systemctl --user is-active --quiet tetherd.service; then
    journalctl --user -u tetherd.service -n 30 --no-pager >&2
    fail "tetherd did not start listening on $listen:7341"
fi
echo "tetherd is running, listening on $listen:7341 (Tailscale only)."
echo "Pair an iPhone: $0 --pair"
