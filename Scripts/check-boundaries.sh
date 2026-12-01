#!/bin/bash
# Module boundary gate (AD-1, AD-15, AD-20): checks the spine's dependency direction from the
# source tree — Swift imports, package manifests (via `swift package dump-package`) and project.yml.
#
# Usage: Scripts/check-boundaries.sh [--root DIR]
#
# DIR defaults to the repository root. It must contain Packages/, Apps/ and project.yml.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

while [ $# -gt 0 ]; do
    case "$1" in
        --root)
            [ $# -ge 2 ] || { echo "check-boundaries: --root needs a directory" >&2; exit 2; }
            ROOT="$(cd "$2" && pwd)"; shift 2 ;;
        -h|--help)
            sed -n '2,7p' "$0"; exit 0 ;;
        *)
            echo "check-boundaries: unknown argument $1" >&2; exit 2 ;;
    esac
done

PACKAGES=(TetherCore TetherHost TetherClient TetherUI)
DUMPS="$(mktemp -d)"
trap 'rm -rf "$DUMPS"' EXIT

for p in "${PACKAGES[@]}"; do
    if [ ! -f "$ROOT/Packages/$p/Package.swift" ]; then
        echo "check-boundaries: FAILED" >&2
        echo "  - package $p: Packages/$p/Package.swift is missing" >&2
        exit 1
    fi
    if ! swift package dump-package --package-path "$ROOT/Packages/$p" > "$DUMPS/$p.json" 2> "$DUMPS/$p.err"; then
        echo "check-boundaries: FAILED" >&2
        echo "  - package $p: swift package dump-package failed" >&2
        sed 's/^/      /' "$DUMPS/$p.err" >&2
        exit 1
    fi
done

exec python3 -I - "$ROOT" "$DUMPS" "${PACKAGES[@]}" <<'PY'
import json
import os
import re
import sys

root, dumps, packages = sys.argv[1], sys.argv[2], sys.argv[3:]
failures = []

# ---------------------------------------------------------------- Swift imports
IMPORT = re.compile(
    r"^\s*(?:@[A-Za-z_]+(?:\([^)]*\))?\s+)*import\s+"
    r"(?:(?:struct|class|enum|protocol|func|var|let|typealias)\s+)?([A-Za-z_][A-Za-z0-9_]*)"
)
SWIFTTERM_ALLOWED = {
    "Packages/TetherUI/Sources/TetherUI/Terminal/SwiftTermSurface.swift",
    "Packages/TetherHost/Sources/TetherHost/Screen/SwiftTermScreenModel.swift",
}


def swift_files():
    for top in ("Packages", "Apps"):
        base = os.path.join(root, top)
        for dirpath, dirnames, filenames in os.walk(base):
            dirnames[:] = [d for d in dirnames if d not in (".build", ".swiftpm") and not d.endswith(".xcodeproj")]
            for name in filenames:
                if name.endswith(".swift") and name != "Package.swift":
                    path = os.path.join(dirpath, name)
                    yield os.path.relpath(path, root).replace(os.sep, "/"), path


def imports_of(path):
    with open(path, encoding="utf-8", errors="replace") as fh:
        for number, line in enumerate(fh, 1):
            m = IMPORT.match(line)
            if m:
                yield number, m.group(1)


def under(rel, *prefixes):
    return any(rel.startswith(p) for p in prefixes)


for rel, path in swift_files():
    for line, module in imports_of(path):
        where = f"{rel}:{line}"
        if under(rel, "Packages/TetherCore/Sources/TetherCore/") and module not in ("Foundation", "CryptoKit"):
            failures.append(f"{where}: TetherCore may import only Foundation and CryptoKit, found {module}")
        if module == "SwiftTerm" and rel not in SWIFTTERM_ALLOWED:
            failures.append(f"{where}: package SwiftTerm may be imported only by SwiftTermSurface.swift and SwiftTermScreenModel.swift")
        if module == "TetherHost" and not under(rel, "Packages/TetherHost/", "Apps/tetherd/"):
            failures.append(f"{where}: TetherHost may be imported only by TetherHost and tetherd")
        if module in ("X509", "SwiftASN1", "Crypto", "_CryptoExtras") and not under(
                rel, "Packages/TetherCore/Sources/TetherTransport/", "Packages/TetherCore/Tests/TetherTransportTests/"):
            failures.append(f"{where}: package swift-certificates ({module}) may be used only by TetherTransport")
        if module.startswith("NIO") and not under(rel, "Packages/TetherHost/"):
            failures.append(f"{where}: package swift-nio ({module}) may be used only by TetherHost")
        # TetherHost's tests drive the host end to end through the real client (story 1.5); its sources never may.
        client_in_host_tests = module == "TetherClient" and under(rel, "Packages/TetherHost/Tests/")
        if module in ("TetherUI", "TetherClient") and not client_in_host_tests and under(
                rel, "Packages/TetherCore/", "Packages/TetherHost/", "Apps/tetherd/"):
            failures.append(f"{where}: {module} is above this module in the spine")

# ---------------------------------------------------------------- package manifests
EXPECTED_TARGET_DEPS = {
    ("TetherCore", "TetherCore"): set(),
    ("TetherCore", "TetherTransport"): {"TetherCore", "swift-certificates:X509"},
    ("TetherHost", "TetherHost"): {"TetherCore:TetherTransport", "SwiftTerm:SwiftTerm", "swift-nio:NIOCore",
                                  "swift-nio:NIOPosix", "swift-nio:NIOHTTP1"},
    ("TetherClient", "TetherClient"): {"TetherCore:TetherTransport"},
    ("TetherUI", "TetherUI"): {"TetherClient:TetherClient", "TetherCore:TetherCore", "SwiftTerm:SwiftTerm"},
}
ALLOWED_REMOTE = {
    "swift-certificates": {"TetherCore"},
    "swift-nio": {"TetherHost"},
}
VENDORED_SWIFTTERM = os.path.join(root, "Vendor", "SwiftTerm")
VENDORED_SWIFTTERM_OWNERS = {"TetherUI", "TetherHost"}


def dep_name(dep):
    if "byName" in dep:
        return dep["byName"][0]
    if "target" in dep:
        return dep["target"][0]
    if "product" in dep:
        product, package = dep["product"][0], dep["product"][1]
        return f"{package}:{product}" if package else product
    return json.dumps(dep)


def tools_version(text):
    return tuple(int(x) for x in text.split("."))


for pkg in packages:
    with open(os.path.join(dumps, f"{pkg}.json"), encoding="utf-8") as fh:
        manifest = json.load(fh)

    version = manifest.get("toolsVersion", {}).get("_version", "0.0.0")
    if tools_version(version) < (6, 2, 0):
        failures.append(f"package {pkg}: swift-tools-version {version} is below 6.2")

    platforms = {p["platformName"] for p in manifest.get("platforms", [])}
    if pkg == "TetherHost" and platforms != {"macos"}:
        failures.append(f"package {pkg}: must be macOS only, declares {sorted(platforms)}")

    for dep in manifest.get("dependencies", []):
        for kind, entries in dep.items():
            for entry in entries:
                identity = entry.get("identity", "?").lower()
                if kind == "fileSystem":
                    if identity == "tetherhost":
                        failures.append(f"package {pkg}: depends on package TetherHost, which only tetherd may link")
                    if identity == "swiftterm":
                        # SwiftTerm 1.99.4 is vendored without its build-tool plugin (Vendor/SwiftTerm/VENDORED.md).
                        if pkg not in VENDORED_SWIFTTERM_OWNERS:
                            failures.append(f"package {pkg}: package SwiftTerm may be declared only by "
                                            f"{', '.join(sorted(VENDORED_SWIFTTERM_OWNERS))}")
                        if os.path.realpath(entry.get("path", "")) != os.path.realpath(VENDORED_SWIFTTERM):
                            failures.append(f"package {pkg}: package SwiftTerm must be the vendored copy at "
                                            f"Vendor/SwiftTerm, found {entry.get('path')}")
                    continue
                if identity == "swiftterm":
                    failures.append(f"package {pkg}: package SwiftTerm must be the vendored copy at Vendor/SwiftTerm, "
                                    f"not a remote package")
                    continue
                owners = ALLOWED_REMOTE.get(identity)
                if owners is None:
                    failures.append(f"package {pkg}: remote package {identity} is not part of the spine")
                elif pkg not in owners:
                    failures.append(f"package {pkg}: package {identity} may be declared only by {', '.join(sorted(owners))}")

    for target in manifest.get("targets", []):
        name, kind = target["name"], target.get("type")
        settings = {json.dumps(s.get("kind"), sort_keys=True) for s in target.get("settings", []) if s.get("tool") == "swift"}
        for required, label in (({"swiftLanguageMode": {"_0": "6"}}, "Swift 6 language mode"),
                                ({"treatAllWarnings": {"_0": "error"}}, "warnings as errors")):
            if json.dumps(required, sort_keys=True) not in settings:
                failures.append(f"package {pkg}: target {name} lacks {label}")
        if kind != "regular":
            continue
        deps = {dep_name(d) for d in target.get("dependencies", [])}
        expected = EXPECTED_TARGET_DEPS.get((pkg, name))
        if expected is None:
            failures.append(f"package {pkg}: target {name} is not part of the spine")
        elif deps != expected:
            failures.append(f"package {pkg}: target {name} depends on {sorted(deps)}, the spine allows {sorted(expected)}")

# ---------------------------------------------------------------- vendored SwiftTerm
# The vendored copy must stay SwiftTerm 1.99.4 and must not bring back a build-tool plugin, which
# Xcode refuses to run on a fresh clone until someone trusts it.
vendored_manifest = os.path.join(VENDORED_SWIFTTERM, "Package.swift")
vendored_build_info = os.path.join(VENDORED_SWIFTTERM, "Sources", "SwiftTerm", "Generated", "SwiftTermBuildInfo.swift")
if not os.path.isfile(vendored_manifest):
    failures.append("Vendor/SwiftTerm/Package.swift is missing")
else:
    with open(vendored_manifest, encoding="utf-8") as fh:
        manifest_text = fh.read()
    if re.search(r"\.plugin\s*\(", manifest_text) or re.search(r"plugins\s*:", manifest_text):
        failures.append("Vendor/SwiftTerm/Package.swift: the vendored SwiftTerm must not declare or use a package plugin")
if not os.path.isfile(vendored_build_info):
    failures.append("Vendor/SwiftTerm: Sources/SwiftTerm/Generated/SwiftTermBuildInfo.swift is missing")
else:
    with open(vendored_build_info, encoding="utf-8") as fh:
        if 'public static let tag: String? = "v1.99.4"' not in fh.read():
            failures.append("Vendor/SwiftTerm: generated build info does not name tag v1.99.4")

# ---------------------------------------------------------------- project.yml


def parse_project(path):
    """Return ({target: {"package": set, "target": set}}, {setting: value}) from project.yml."""
    targets, settings = {}, {}
    section, target, in_deps, in_base = None, None, False, False
    with open(path, encoding="utf-8") as fh:
        for raw in fh:
            if not raw.strip() or raw.lstrip().startswith("#"):
                continue
            indent = len(raw) - len(raw.lstrip(" "))
            text = raw.strip()
            if indent == 0:
                section = text.rstrip(":").split(":")[0]
                target, in_deps, in_base = None, False, False
                continue
            if section == "settings":
                if indent == 2:
                    in_base = text.startswith("base:")
                elif in_base and indent == 4 and ":" in text:
                    key, _, value = text.partition(":")
                    settings[key.strip()] = value.strip().strip("'\"")
            if section != "targets":
                continue
            if indent == 2:
                target = text.rstrip(":")
                targets[target] = {"package": set(), "target": set()}
                in_deps = False
            elif indent == 4:
                in_deps = text.startswith("dependencies:")
            elif in_deps and text.startswith("- "):
                key, _, value = text[2:].partition(":")
                if key.strip() in ("package", "target"):
                    targets[target][key.strip()].add(value.strip().strip("'\""))
    return targets, settings


project = os.path.join(root, "project.yml")
if not os.path.isfile(project):
    failures.append("project.yml is missing")
else:
    targets, settings = parse_project(project)
    for key, value in (("SWIFT_VERSION", "6.0"), ("SWIFT_STRICT_CONCURRENCY", "complete"),
                       ("SWIFT_TREAT_WARNINGS_AS_ERRORS", "YES")):
        if settings.get(key) != value:
            failures.append(f"project.yml: settings.base.{key} must be {value}, found {settings.get(key)}")
    for name in ("TetherMac", "tetherd", "TetheriOS", "TetherMacTests", "TetheriOSTests"):
        if name not in targets:
            failures.append(f"project.yml: target {name} is missing")
    for name in ("TetherMac", "TetheriOS"):
        deps = targets.get(name, {"package": set()})["package"]
        if not {"TetherUI", "TetherClient"} <= deps:
            failures.append(f"project.yml: target {name} must link TetherUI and TetherClient, links {sorted(deps)}")
    if "TetherHost" not in targets.get("tetherd", {"package": set()})["package"]:
        failures.append("project.yml: target tetherd must link package TetherHost")

    def reaches_host(name, seen=()):
        info = targets.get(name)
        if info is None or name in seen:
            return False
        if "TetherHost" in info["package"]:
            return True
        return any(reaches_host(t, seen + (name,)) for t in info["target"])

    for name in targets:
        if name.startswith("TetheriOS") and reaches_host(name):
            failures.append(f"project.yml: target {name} links package TetherHost, which must never reach iOS")
        if name == "TetherMac" and "TetherHost" in targets[name]["package"]:
            failures.append("project.yml: target TetherMac links package TetherHost directly; only tetherd may")

if failures:
    print("check-boundaries: FAILED", file=sys.stderr)
    for failure in sorted(set(failures)):
        print(f"  - {failure}", file=sys.stderr)
    sys.exit(1)

print(f"check-boundaries: OK ({len(packages)} packages, imports, manifests and project.yml follow the spine)")
PY
