#!/bin/bash
# Licence gate (AD-16).
#
# Usage: Scripts/check-licenses.sh [--third-party FILE] [Package.resolved ...]
#
# Every pin of every given Package.resolved must have a row in THIRD_PARTY.md whose licence is on
# the allowlist. When a SwiftPM checkout of the pin exists next to the resolved file
# (<dir>/.build/checkouts/<repo>), its LICENSE text is classified and must agree with the declared
# licence. With no resolved file given, the gate reads Packages/*/Package.resolved and the Xcode
# workspace Package.resolved when present.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
THIRD_PARTY="$ROOT/THIRD_PARTY.md"
RESOLVED=()

while [ $# -gt 0 ]; do
    case "$1" in
        --third-party)
            [ $# -ge 2 ] || { echo "check-licenses: --third-party needs a file" >&2; exit 2; }
            THIRD_PARTY="$2"; shift 2 ;;
        -h|--help)
            sed -n '2,11p' "$0"; exit 0 ;;
        *)
            RESOLVED+=("$1"); shift ;;
    esac
done

if [ ${#RESOLVED[@]} -eq 0 ]; then
    for f in "$ROOT"/Packages/*/Package.resolved \
             "$ROOT"/Tether.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved; do
        [ -f "$f" ] && RESOLVED+=("$f")
    done
fi

if [ ${#RESOLVED[@]} -eq 0 ]; then
    echo "check-licenses: no Package.resolved found" >&2
    exit 2
fi

exec python3 -I - "$THIRD_PARTY" "${RESOLVED[@]}" <<'PY'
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


third_party, resolved_files = sys.argv[1], sys.argv[2:]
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

if failures:
    print("check-licenses: FAILED", file=sys.stderr)
    for failure in sorted(set(failures)):
        print(f"  - {failure}", file=sys.stderr)
    sys.exit(1)

print(f"check-licenses: OK ({checked} pins in {len(resolved_files)} resolved file(s), all declared and allowed)")
PY
