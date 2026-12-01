#!/bin/bash
# Licence gate (AD-16).
#
# Usage: Scripts/check-licenses.sh [--third-party FILE] [--vendor DIR] [Package.resolved ...]
#
# Every pin of every given Package.resolved must have a row in THIRD_PARTY.md whose licence is on
# the allowlist. When a SwiftPM checkout of the pin exists next to the resolved file
# (<dir>/.build/checkouts/<repo>), its LICENSE text is classified and must agree with the declared
# licence. Every package vendored as a subdirectory of DIR (identity: the lowercased directory name)
# must also have an allowed row, and its LICENSE text must agree with it. With neither a resolved
# file nor --vendor given, the gate reads Packages/*/Package.resolved, the Xcode workspace
# Package.resolved when present, and the vendored packages under Vendor/.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
THIRD_PARTY="$ROOT/THIRD_PARTY.md"
RESOLVED=()
VENDOR=()

while [ $# -gt 0 ]; do
    case "$1" in
        --third-party)
            [ $# -ge 2 ] || { echo "check-licenses: --third-party needs a file" >&2; exit 2; }
            THIRD_PARTY="$2"; shift 2 ;;
        --vendor)
            [ $# -ge 2 ] || { echo "check-licenses: --vendor needs a directory" >&2; exit 2; }
            VENDOR+=("$2"); shift 2 ;;
        -h|--help)
            sed -n '2,13p' "$0"; exit 0 ;;
        *)
            RESOLVED+=("$1"); shift ;;
    esac
done

if [ ${#RESOLVED[@]} -eq 0 ] && [ ${#VENDOR[@]} -eq 0 ]; then
    [ -d "$ROOT/Vendor" ] && VENDOR+=("$ROOT/Vendor")
    for f in "$ROOT"/Packages/*/Package.resolved \
             "$ROOT"/Tether.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved; do
        [ -f "$f" ] && RESOLVED+=("$f")
    done
fi

if [ ${#RESOLVED[@]} -eq 0 ] && [ ${#VENDOR[@]} -eq 0 ]; then
    echo "check-licenses: no Package.resolved or vendored package found" >&2
    exit 2
fi

# Vendor directories and resolved files reach Python as one list, split on a "--" separator.
exec python3 -I - "$THIRD_PARTY" ${VENDOR[@]+"${VENDOR[@]}"} -- ${RESOLVED[@]+"${RESOLVED[@]}"} <<'PY'
import json
import os
import sys

ALLOWED = {"MIT", "Apache-2.0", "BSD-2-Clause", "BSD-3-Clause", "ISC", "Zlib"}
LICENSE_NAMES = ("license", "license.txt", "license.md", "licence", "licence.txt", "licence.md",
                 "copying", "copying.txt", "copying.md")


def parse_third_party(path):
    declared = {}
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if not line.startswith("|"):
                continue
            cells = [c.strip().strip("`") for c in line.strip("|").split("|")]
            if len(cells) < 3:
                continue
            identity, licence = cells[0].lower(), cells[2]
            if identity in ("identity", "") or set(identity) <= set("-: "):
                continue
            declared[identity] = licence
    return declared


def classify(text):
    t = " ".join(text.split())
    if "GNU AFFERO GENERAL PUBLIC LICENSE" in t:
        return "AGPL"
    if "GNU LESSER GENERAL PUBLIC LICENSE" in t:
        return "LGPL"
    if "GNU GENERAL PUBLIC LICENSE" in t:
        return "GPL"
    if "Apache License" in t and "Version 2.0" in t:
        return "Apache-2.0"
    if "Permission is hereby granted, free of charge" in t:
        return "MIT"
    if "Redistribution and use in source and binary forms" in t:
        return "BSD-3-Clause" if "Neither the name" in t or "endorse or promote" in t else "BSD-2-Clause"
    if "Permission to use, copy, modify, and/or distribute this software for any purpose" in t:
        return "ISC"
    if "provided 'as-is', without any express or implied warranty" in t:
        return "Zlib"
    return None


def find_checkout(resolved_path, identity):
    checkouts = os.path.join(os.path.dirname(os.path.abspath(resolved_path)), ".build", "checkouts")
    if not os.path.isdir(checkouts):
        return None
    for entry in os.listdir(checkouts):
        if entry.lower() == identity:
            return os.path.join(checkouts, entry)
    return None


def license_text(checkout):
    for entry in sorted(os.listdir(checkout)):
        if entry.lower() in LICENSE_NAMES:
            with open(os.path.join(checkout, entry), encoding="utf-8", errors="replace") as fh:
                return entry, fh.read()
    return None, None


third_party, rest = sys.argv[1], sys.argv[2:]
split = rest.index("--")
vendor_dirs, resolved_files = rest[:split], rest[split + 1:]
try:
    declared = parse_third_party(third_party)
except OSError as exc:
    print(f"check-licenses: cannot read {third_party}: {exc}", file=sys.stderr)
    sys.exit(2)

failures = []
checked = 0
for resolved in resolved_files:
    try:
        with open(resolved, encoding="utf-8") as fh:
            pins = json.load(fh).get("pins", [])
    except (OSError, ValueError) as exc:
        failures.append(f"{resolved}: cannot read Package.resolved ({exc})")
        continue
    for pin in pins:
        identity = pin["identity"].lower()
        version = pin.get("state", {}).get("version") or pin.get("state", {}).get("revision", "?")
        checked += 1
        licence = declared.get(identity)
        if licence is None:
            failures.append(f"{identity} {version} ({resolved}): undeclared package, add a row to {os.path.basename(third_party)}")
            continue
        if licence not in ALLOWED:
            failures.append(f"{identity} {version} ({resolved}): licence {licence} is not allowed")
            continue
        checkout = find_checkout(resolved, identity)
        if checkout is None:
            continue
        name, text = license_text(checkout)
        if text is None:
            failures.append(f"{identity} {version}: no LICENSE file in checkout {checkout}")
            continue
        actual = classify(text)
        if actual != licence:
            failures.append(f"{identity} {version}: {checkout}/{name} reads as {actual or 'unknown'}, but {os.path.basename(third_party)} declares {licence}")

vendored = 0
for vendor_dir in vendor_dirs:
    if not os.path.isdir(vendor_dir):
        failures.append(f"{vendor_dir}: vendor directory does not exist")
        continue
    for entry in sorted(os.listdir(vendor_dir)):
        package_dir = os.path.join(vendor_dir, entry)
        if entry.startswith(".") or not os.path.isdir(package_dir):
            continue
        identity = entry.lower()
        checked += 1
        vendored += 1
        licence = declared.get(identity)
        if licence is None:
            failures.append(f"{identity} (vendored at {package_dir}): undeclared package, add a row to {os.path.basename(third_party)}")
            continue
        if licence not in ALLOWED:
            failures.append(f"{identity} (vendored at {package_dir}): licence {licence} is not allowed")
            continue
        name, text = license_text(package_dir)
        if text is None:
            failures.append(f"{identity} (vendored): no LICENSE file in {package_dir}")
            continue
        actual = classify(text)
        if actual != licence:
            failures.append(f"{identity} (vendored): {package_dir}/{name} reads as {actual or 'unknown'}, but {os.path.basename(third_party)} declares {licence}")

if failures:
    print("check-licenses: FAILED", file=sys.stderr)
    for failure in sorted(set(failures)):
        print(f"  - {failure}", file=sys.stderr)
    sys.exit(1)

print(f"check-licenses: OK ({checked - vendored} pins in {len(resolved_files)} resolved file(s) and {vendored} vendored package(s), all declared and allowed)")
PY
