#!/bin/bash
# Telemetry gate (AD-19): no analytics, crash-reporting or phone-home SDK may be resolved, and the
# shipped Swift code may name no outbound destination but the two APNs servers.
#
# Usage: Scripts/check-telemetry.sh [--project project.yml] [--sources DIR] [Package.resolved ...]
#
# Each pin's identity and location, and each package declared in project.yml (name, url, path),
# are matched against a denylist of known telemetry and crash-reporting SDKs. With no resolved file
# given, the gate reads Packages/*/Package.resolved and the Xcode workspace Package.resolved when
# present, and project.yml at the repository root.
#
# Every http(s):// or ws(s):// URL written in a Swift file under DIR/Packages/*/Sources and DIR/Apps
# (DIR defaults to the repository root; tests are not shipped and not scanned) must name an allowed
# host: api.push.apple.com, api.sandbox.push.apple.com (AD-19), or the loopback hook listener.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="$ROOT/project.yml"
SOURCES="$ROOT"
RESOLVED=()

while [ $# -gt 0 ]; do
    case "$1" in
        --project)
            [ $# -ge 2 ] || { echo "check-telemetry: --project needs a file" >&2; exit 2; }
            PROJECT="$2"; shift 2 ;;
        --sources)
            [ $# -ge 2 ] || { echo "check-telemetry: --sources needs a directory" >&2; exit 2; }
            SOURCES="$2"; shift 2 ;;
        -h|--help)
            sed -n '2,14p' "$0"; exit 0 ;;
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

exec python3 -I - "$PROJECT" "$SOURCES" ${RESOLVED[@]+"${RESOLVED[@]}"} <<'PY'
import json
import os
import re
import sys

# (SDK name, pattern matched against the lowercased identity, location, or project.yml entry)
DENYLIST = [
    ("Sentry", r"getsentry/|(^|[/-])sentry([-./]|$)"),
    ("Firebase", r"firebase"),
    ("Crashlytics", r"crashlytics"),
    ("Google Analytics", r"googleanalytics|google-analytics|googleappmeasurement|google-mobile-ads"),
    ("Visual Studio App Center", r"microsoft/appcenter|appcenter-sdk"),
    ("Bugsnag", r"bugsnag"),
    ("Amplitude", r"amplitude"),
    ("Mixpanel", r"mixpanel"),
    ("Segment", r"segmentio/|analytics-swift|analytics-ios"),
    ("Datadog", r"datadog/|dd-sdk-ios"),
    ("New Relic", r"newrelic"),
    ("Instabug", r"instabug"),
    ("PostHog", r"posthog"),
    ("TelemetryDeck", r"telemetrydeck"),
    ("Aptabase", r"aptabase"),
    ("Countly", r"countly"),
    ("AppsFlyer", r"appsflyer"),
    ("Adjust", r"github\.com/adjust/"),
    ("Branch", r"branchmetrics|branch-deep-linking"),
    ("Flurry", r"flurry"),
    ("Rollbar", r"rollbar"),
    ("Embrace", r"embrace-io/"),
    ("Raygun", r"raygun"),
    ("Heap", r"heap/heap-|heapio"),
    ("Smartlook", r"smartlook"),
    ("UXCam", r"uxcam"),
    ("FullStory", r"fullstory"),
    ("LogRocket", r"logrocket"),
    ("Pendo", r"pendo-io/"),
    ("Kochava", r"kochava"),
    ("PLCrashReporter", r"plcrashreporter"),
    ("KSCrash", r"kscrash"),
    ("Matomo", r"matomo"),
    ("Microsoft Clarity", r"microsoft/clarity"),
]
COMPILED = [(name, re.compile(pattern)) for name, pattern in DENYLIST]


def match(text):
    text = text.lower()
    return sorted({name for name, rx in COMPILED if rx.search(text)})


def project_packages(path):
    """Yield (name, value) for each entry of the top-level `packages:` block of project.yml."""
    try:
        with open(path, encoding="utf-8") as fh:
            lines = fh.read().splitlines()
    except OSError:
        return
    in_block = False
    current = None
    for raw in lines:
        if not raw.strip() or raw.lstrip().startswith("#"):
            continue
        indent = len(raw) - len(raw.lstrip(" "))
        stripped = raw.strip()
        if indent == 0:
            in_block = stripped.startswith("packages:")
            current = None
            continue
        if not in_block:
            continue
        key, _, value = stripped.partition(":")
        value = value.strip().strip("'\"")
        if indent == 2:
            current = key.strip().strip("'\"")
            yield current, current
            if value:
                yield current, value
        elif current is not None and key.strip() in ("url", "github", "path", "from", "exactVersion"):
            yield current, value


# Outbound destinations the shipped code may name (AD-19). The hooks post to `http://localhost/v1/claude/`
# through the host's Unix socket (curl --unix-socket: the name is never resolved); the installer still names
# the earlier loopback listener (127.0.0.1) to replace its entries.
ALLOWED_HOSTS = {
    "api.push.apple.com",
    "api.sandbox.push.apple.com",
    "127.0.0.1",
    "localhost",
    "[::1]",
}
URL_RX = re.compile(r"\b(?:https?|wss?)://(\\\([^)]*\)|\[[^\]]*\]|[^/\s\"'`:<>\\]+)", re.IGNORECASE)


def swift_sources(base):
    for top in ("Packages", "Apps"):
        root = os.path.join(base, top)
        for dirpath, dirnames, filenames in os.walk(root):
            dirnames[:] = [d for d in dirnames if d not in (".build", ".swiftpm") and not d.endswith(".xcodeproj")]
            rel_dir = os.path.relpath(dirpath, base).replace(os.sep, "/")
            parts = rel_dir.split("/")
            if top == "Packages" and (len(parts) < 3 or parts[2] != "Sources"):
                continue
            for name in filenames:
                if name.endswith(".swift") and name != "Package.swift":
                    path = os.path.join(dirpath, name)
                    yield os.path.relpath(path, base).replace(os.sep, "/"), path


project, sources, resolved_files = sys.argv[1], sys.argv[2], sys.argv[3:]
failures = []
pins = 0

for resolved in resolved_files:
    try:
        with open(resolved, encoding="utf-8") as fh:
            data = json.load(fh)
    except (OSError, ValueError) as exc:
        failures.append(f"{resolved}: cannot read Package.resolved ({exc})")
        continue
    for pin in data.get("pins", []):
        pins += 1
        identity = pin.get("identity", "")
        location = pin.get("location", "")
        for sdk in match(identity) + match(location):
            failures.append(f"{identity} ({location}) in {resolved}: {sdk} SDK is forbidden (AD-19)")

declared = 0
for name, value in project_packages(project):
    declared += 1
    for sdk in match(value):
        failures.append(f"package {name} ({value}) in {project}: {sdk} SDK is forbidden (AD-19)")

scanned = 0
for rel, path in swift_sources(sources):
    scanned += 1
    with open(path, encoding="utf-8", errors="replace") as fh:
        for number, line in enumerate(fh, 1):
            for match in URL_RX.finditer(line):
                host = match.group(1)
                if host.lower() not in ALLOWED_HOSTS and host not in ALLOWED_HOSTS:
                    failures.append(f"{rel}:{number}: outbound host {host} is not allowed (AD-19: APNs only)")

if failures:
    print("check-telemetry: FAILED", file=sys.stderr)
    for failure in sorted(set(failures)):
        print(f"  - {failure}", file=sys.stderr)
    sys.exit(1)

print(f"check-telemetry: OK ({pins} pins in {len(resolved_files)} resolved file(s), project.yml packages clean, "
      f"{scanned} Swift source(s) name only allowed hosts)")
PY
