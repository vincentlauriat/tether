#!/bin/bash
# Self-test of the gate scripts: each gate must pass on the real tree and fail, naming the culprit,
# on each fixture under Scripts/fixtures.
#
# Usage: Scripts/tests/run-gate-tests.sh
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPTS="$ROOT/Scripts"
FIX="$SCRIPTS/fixtures"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

passed=0
failed=0

# expect_pass NAME CMD...
expect_pass() {
    local name="$1"; shift
    local out
    if out="$("$@" 2>&1)"; then
        echo "PASS  $name"
        passed=$((passed + 1))
    else
        echo "FAIL  $name: expected exit 0, got non-zero"
        printf '%s\n' "$out" | sed 's/^/      /'
        failed=$((failed + 1))
    fi
}

# expect_fail NAME NEEDLE CMD... — non-zero exit and NEEDLE in the output
expect_fail() {
    local name="$1" needle="$2"; shift 2
    local out status
    out="$("$@" 2>&1)"; status=$?
    if [ "$status" -eq 0 ]; then
        echo "FAIL  $name: expected non-zero exit, got 0"
        printf '%s\n' "$out" | sed 's/^/      /'
        failed=$((failed + 1))
    elif [[ "$out" != *"$needle"* ]]; then
        echo "FAIL  $name: exit $status but output does not name '$needle'"
        printf '%s\n' "$out" | sed 's/^/      /'
        failed=$((failed + 1))
    else
        echo "PASS  $name"
        passed=$((passed + 1))
    fi
}

# ------------------------------------------------------------------ licence gate
expect_pass "licences: real tree" "$SCRIPTS/check-licenses.sh"
expect_fail "licences: GPL package" "gpl-terminal" \
    "$SCRIPTS/check-licenses.sh" --third-party "$FIX/gpl/THIRD_PARTY.md" "$FIX/gpl/Package.resolved"
expect_fail "licences: GPL licence named" "GPL-3.0" \
    "$SCRIPTS/check-licenses.sh" --third-party "$FIX/gpl/THIRD_PARTY.md" "$FIX/gpl/Package.resolved"
expect_fail "licences: undeclared package" "mystery-kit" \
    "$SCRIPTS/check-licenses.sh" --third-party "$FIX/undeclared/THIRD_PARTY.md" "$FIX/undeclared/Package.resolved"

# LICENSE cross-check: no checkout means skipped; a GPL LICENSE under a checkout named in another case fails.
mismatch="$WORK/license-mismatch"
mkdir -p "$mismatch"
cp "$FIX/license-mismatch/Package.resolved" "$mismatch/Package.resolved"
expect_pass "licences: no checkout, cross-check skipped" \
    "$SCRIPTS/check-licenses.sh" --third-party "$FIX/license-mismatch/THIRD_PARTY.md" "$mismatch/Package.resolved"
mkdir -p "$mismatch/.build/checkouts/SwiftTerm"
cp "$FIX/license-mismatch/LICENSE-GPL.txt" "$mismatch/.build/checkouts/SwiftTerm/LICENSE"
expect_fail "licences: LICENSE text disagrees" "swiftterm" \
    "$SCRIPTS/check-licenses.sh" --third-party "$FIX/license-mismatch/THIRD_PARTY.md" "$mismatch/Package.resolved"

# Vendored packages (Vendor/<name>): the real copy passes; a GPL, undeclared or mislabelled one fails.
expect_pass "licences: vendored SwiftTerm declared MIT" "$SCRIPTS/check-licenses.sh" --vendor "$ROOT/Vendor"
mkdir -p "$WORK/vendor-gpl/gpl-terminal" "$WORK/vendor-undeclared/mystery-kit" "$WORK/vendor-mismatch/SwiftTerm"
cp "$FIX/license-mismatch/LICENSE-GPL.txt" "$WORK/vendor-gpl/gpl-terminal/LICENSE"
cp "$ROOT/Vendor/SwiftTerm/LICENSE" "$WORK/vendor-undeclared/mystery-kit/LICENSE"
cp "$FIX/license-mismatch/LICENSE-GPL.txt" "$WORK/vendor-mismatch/SwiftTerm/LICENSE"
expect_fail "licences: vendored GPL package" "gpl-terminal (vendored at" \
    "$SCRIPTS/check-licenses.sh" --third-party "$FIX/gpl/THIRD_PARTY.md" --vendor "$WORK/vendor-gpl"
expect_fail "licences: vendored undeclared package" "mystery-kit (vendored at" \
    "$SCRIPTS/check-licenses.sh" --vendor "$WORK/vendor-undeclared"
expect_fail "licences: vendored LICENSE text disagrees" "swiftterm (vendored)" \
    "$SCRIPTS/check-licenses.sh" --vendor "$WORK/vendor-mismatch"

# ------------------------------------------------------------------ telemetry gate
expect_pass "telemetry: real tree" "$SCRIPTS/check-telemetry.sh"
expect_fail "telemetry: sentry-cocoa" "sentry-cocoa" \
    "$SCRIPTS/check-telemetry.sh" "$FIX/telemetry-sentry/Package.resolved"
expect_fail "telemetry: firebase-ios-sdk" "firebase-ios-sdk" \
    "$SCRIPTS/check-telemetry.sh" "$FIX/telemetry-firebase/Package.resolved"
expect_fail "telemetry: project.yml package" "getsentry/sentry-cocoa" \
    "$SCRIPTS/check-telemetry.sh" --project "$FIX/telemetry-project/project.yml" "$FIX/telemetry-project/Package.resolved"
# Outbound hosts (AD-19): shipped Swift may name only the APNs servers and the loopback hook listener.
expect_fail "telemetry: non-APNs host in shipped code" "outbound host metrics.example.com" \
    "$SCRIPTS/check-telemetry.sh" --sources "$FIX/telemetry-host"
expect_fail "telemetry: interpolated host in shipped code" 'outbound host \(server)' \
    "$SCRIPTS/check-telemetry.sh" --sources "$FIX/telemetry-host"
hostcheck="$WORK/telemetry-host"
cp -R "$FIX/telemetry-host" "$hostcheck"
rm "$hostcheck/Packages/TetherHost/Sources/TetherHost/Beacon.swift"
expect_pass "telemetry: APNs, loopback and test-only URLs pass" \
    "$SCRIPTS/check-telemetry.sh" --sources "$hostcheck"

# ------------------------------------------------------------------ boundary gate
expect_pass "boundaries: real tree" "$SCRIPTS/check-boundaries.sh"

tree="$WORK/tree"
mkdir -p "$tree"
rsync -a --exclude .build --exclude .swiftpm "$ROOT/Packages" "$ROOT/Apps" "$ROOT/Vendor" "$tree/"
cp "$ROOT/project.yml" "$tree/project.yml"

surface="$tree/Packages/TetherUI/Sources/TetherUI/Terminal/TerminalSurface.swift"
cp "$surface" "$WORK/surface.bak"
printf 'import TetherHost\n' | cat - "$WORK/surface.bak" > "$surface"
expect_fail "boundaries: TetherUI imports TetherHost" "TetherHost" "$SCRIPTS/check-boundaries.sh" --root "$tree"
cp "$WORK/surface.bak" "$surface"

core="$tree/Packages/TetherCore/Sources/TetherCore/TetherConstants.swift"
cp "$core" "$WORK/core.bak"
printf 'import SwiftTerm\n' | cat - "$WORK/core.bak" > "$core"
expect_fail "boundaries: TetherCore imports SwiftTerm" "SwiftTerm" "$SCRIPTS/check-boundaries.sh" --root "$tree"
cp "$WORK/core.bak" "$core"

host="$tree/Packages/TetherHost/Sources/TetherHost/HostDaemon.swift"
cp "$host" "$WORK/host.bak"
printf 'import TetherClient\n' | cat - "$WORK/host.bak" > "$host"
expect_fail "boundaries: TetherHost sources import TetherClient" "TetherClient is above this module" \
    "$SCRIPTS/check-boundaries.sh" --root "$tree"
cp "$WORK/host.bak" "$host"

cp "$tree/project.yml" "$WORK/project.bak"
python3 -I - "$tree/project.yml" <<'PY'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
marker = "        PRODUCT_BUNDLE_IDENTIFIER: fr.lauriat.tether.ios\n        TARGETED_DEVICE_FAMILY: \"1,2\"\n    dependencies:\n"
assert marker in text, "fixture marker not found in project.yml"
text = text.replace(marker, marker + "      - package: TetherHost\n")
open(path, "w", encoding="utf-8").write(text)
PY
expect_fail "boundaries: TetheriOS links TetherHost" "TetheriOS links package TetherHost" \
    "$SCRIPTS/check-boundaries.sh" --root "$tree"
cp "$WORK/project.bak" "$tree/project.yml"

# SwiftTerm must come from the vendored copy, and that copy must not regain its build-tool plugin.
uipkg="$tree/Packages/TetherUI/Package.swift"
cp "$uipkg" "$WORK/uipkg.bak"
python3 -I - "$uipkg" <<'PY2'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
marker = '.package(path: "../../Vendor/SwiftTerm")'
assert marker in text, "fixture marker not found in TetherUI/Package.swift"
text = text.replace(marker, '.package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.4")')
open(path, "w", encoding="utf-8").write(text)
PY2
expect_fail "boundaries: TetherUI declares remote SwiftTerm" "SwiftTerm must be the vendored copy" \
    "$SCRIPTS/check-boundaries.sh" --root "$tree"
cp "$WORK/uipkg.bak" "$uipkg"

vendored="$tree/Vendor/SwiftTerm/Package.swift"
cp "$vendored" "$WORK/vendored.bak"
printf '\npackage.targets.append(.plugin(name: "SwiftTermBuildInfoPlugin", capability: .buildTool()))\n' >> "$vendored"
expect_fail "boundaries: vendored SwiftTerm regains a plugin" "must not declare or use a package plugin" \
    "$SCRIPTS/check-boundaries.sh" --root "$tree"
cp "$WORK/vendored.bak" "$vendored"

expect_pass "boundaries: restored copy passes" "$SCRIPTS/check-boundaries.sh" --root "$tree"

echo
echo "gate self-test: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
