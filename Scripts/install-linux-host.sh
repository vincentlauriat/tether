#!/usr/bin/env bash
# Installs tetherd on a Linux machine as a systemd user service, listening on the machine's Tailscale address only.
#
# Run it on the Linux host, from a checkout of this repository:
#   Scripts/install-linux-host.sh            build, install, (re)start
#   Scripts/install-linux-host.sh --pair     then print a pairing QR in the terminal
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
pair=false
[[ "${1:-}" == "--pair" ]] && pair=true

fail() { echo "install-linux-host: $*" >&2; exit 1; }

[[ "$(uname -s)" == "Linux" ]] || fail "this script installs the Linux host; on a Mac, install Tether.app"
command -v swift >/dev/null || fail "swift not found (install it with swiftly)"
command -v tailscale >/dev/null || fail "tailscale not found"
listen="$(tailscale ip -4 | head -1)"
[[ -n "$listen" ]] || fail "Tailscale has no IPv4 address: run 'tailscale up' first"
[[ "$(loginctl show-user "$USER" -p Linger --value 2>/dev/null)" == "yes" ]] \
    || fail "lingering is off: run 'sudo loginctl enable-linger $USER' so tetherd runs without a session"

echo "Building tetherd (release)…"
swift build -c release --package-path "$repo/Packages/TetherHost" --product tetherd
swift build -c release --package-path "$repo/Packages/TetherHost" --product tether-hooks
built="$(swift build -c release --package-path "$repo/Packages/TetherHost" --show-bin-path)"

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
ExecStart=$bin_dir/tetherd --listen $listen
# At boot Tailscale may not have its address yet: the bind fails and systemd tries again.
Restart=always
RestartSec=5
# The PTY sessions belong to tetherd: stopping the service ends them, as quitting the host does on a Mac.
KillMode=control-group
UMask=0077

[Install]
WantedBy=default.target
EOF
mv -f "$unit.new" "$unit"

systemctl --user daemon-reload
systemctl --user enable tetherd.service >/dev/null
systemctl --user restart tetherd.service

# The service is up when the TSP port answers on the Tailscale address.
for _ in $(seq 1 20); do
    if (exec 3<>"/dev/tcp/$listen/7341") 2>/dev/null; then
        echo "tetherd is running, listening on $listen:7341 (Tailscale only)."
        break
    fi
    sleep 0.5
done
systemctl --user is-active --quiet tetherd.service || {
    journalctl --user -u tetherd.service -n 30 --no-pager >&2
    fail "tetherd did not start"
}

if $pair; then
    # Draws the QR (qrencode) and waits for the iPhone, or for the code to expire.
    exec "$bin_dir/tetherd" pair
fi
