#!/bin/bash
# Runs the TetheriOS test action on a simulator picked at run time (AD-20).
#
# Usage: Scripts/test-ios.sh [extra xcodebuild arguments, e.g. -derivedDataPath DIR]
#
# Picks an available iPhone (else any available device) on the iOS 27.2 runtime from
# `xcrun simctl list -j`; never a hard-coded device name. Override the runtime with
# TETHER_IOS_RUNTIME (e.g. TETHER_IOS_RUNTIME=27.1).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUNTIME_VERSION="${TETHER_IOS_RUNTIME:-27.2}"

UDID="$(xcrun simctl list -j devices available | python3 -I -c '
import json
import sys

version = sys.argv[1]
runtime = "com.apple.CoreSimulator.SimRuntime.iOS-" + version.replace(".", "-")
devices = [d for d in json.load(sys.stdin).get("devices", {}).get(runtime, []) if d.get("isAvailable", False)]
if not devices:
    sys.exit(f"test-ios: no available simulator on the iOS {version} runtime ({runtime})")
iphones = [d for d in devices if d.get("name", "").startswith("iPhone")]
pick = sorted(iphones or devices, key=lambda d: (d.get("state") != "Booted", d.get("name", "")))[0]
print(pick["udid"])
print("test-ios: using %s (%s) on iOS %s" % (pick["name"], pick["udid"], version), file=sys.stderr)
' "$RUNTIME_VERSION")"

cd "$ROOT"
exec xcodebuild -scheme TetheriOS -destination "id=$UDID" "$@" test
