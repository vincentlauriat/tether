#!/bin/bash
# Telemetry gate (AD-19): no analytics, crash-reporting or phone-home SDK may be resolved.
#
# Usage: Scripts/check-telemetry.sh [--project project.yml] [Package.resolved ...]
#
# Each pin's identity and location, and each package declared in project.yml (name, url, path),
# are matched against a denylist of known telemetry and crash-reporting SDKs. With no resolved file
# given, the gate reads Packages/*/Package.resolved and the Xcode workspace Package.resolved when
# present, and project.yml at the repository root.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="$ROOT/project.yml"
RESOLVED=()

while [ $# -gt 0 ]; do
    case "$1" in
        --project)
            [ $# -ge 2 ] || { echo "check-telemetry: --project needs a file" >&2; exit 2; }
            PROJECT="$2"; shift 2 ;;
        -h|--help)
            sed -n '2,10p' "$0"; exit 0 ;;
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

exec python3 -I - "$PROJECT" ${RESOLVED[@]+"${RESOLVED[@]}"} <<'PY'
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


project, resolved_files = sys.argv[1], sys.argv[2:]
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

if failures:
    print("check-telemetry: FAILED", file=sys.stderr)
    for failure in sorted(set(failures)):
        print(f"  - {failure}", file=sys.stderr)
    sys.exit(1)

print(f"check-telemetry: OK ({pins} pins in {len(resolved_files)} resolved file(s), project.yml packages clean)")
PY
