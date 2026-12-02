#!/bin/bash
# OKR-2 resume report (story 2.3): reads a metrics.jsonl exported from the iPhone (Xcode → Devices → Download
# Container, Documents/metrics.jsonl) or the host's, and prints, per address kind, the number of resumes, the median
# and the p90 duration (nearest rank) against the Passable targets: p90 ≤ 3 s on LAN, ≤ 5 s over Tailscale.
# Nothing is uploaded; the file stays where it is.
#
# Usage: Scripts/resume-report.sh METRICS.jsonl [--min N]
#   --min N   resumes needed per kind for a verdict (default 50, the OKR-2 sample); fewer prints "too few".
# Exit status: 0 when every kind with enough resumes meets its target, 1 otherwise, 2 on bad usage.
set -euo pipefail

FILE=""
MIN=50
while [ $# -gt 0 ]; do
    case "$1" in
        --min) MIN="$2"; shift 2 ;;
        -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
        *) FILE="$1"; shift ;;
    esac
done
[ -n "$FILE" ] && [ -f "$FILE" ] || { echo "resume-report: give a metrics.jsonl file" >&2; exit 2; }

python3 -I - "$FILE" "$MIN" <<'PY'
import json, math, sys
path, minimum = sys.argv[1], int(sys.argv[2])
targets = {"lan": 3000.0, "tailscale": 5000.0, "loopback": 3000.0}
kinds = {}
for number, line in enumerate(open(path, encoding="utf-8"), 1):
    line = line.strip()
    if not line:
        continue
    try:
        record = json.loads(line)
    except json.JSONDecodeError:
        sys.exit(f"resume-report: line {number} is not JSON")
    if record.get("metric") != "resume" or "duration_ms" not in record:
        continue
    kinds.setdefault(record.get("address_kind", "unknown"), []).append(float(record["duration_ms"]))

def rank(values, q):
    ordered = sorted(values)
    return ordered[max(math.ceil(q * len(ordered)) - 1, 0)]

if not kinds:
    print("resume-report: no resume lines")
    sys.exit(1)
failed = False
print(f"{'kind':<10} {'n':>5} {'median ms':>10} {'p90 ms':>10}  target")
for kind in sorted(kinds):
    values = kinds[kind]
    p90, median = rank(values, 0.9), rank(values, 0.5)
    target = targets.get(kind)
    if target is None:
        verdict = "no target"
    elif len(values) < minimum:
        verdict = f"too few (< {minimum})"
    elif p90 <= target:
        verdict = f"PASS (≤ {target / 1000:g} s)"
    else:
        verdict = f"FAIL (> {target / 1000:g} s)"
        failed = True
    print(f"{kind:<10} {len(values):>5} {median:>10.1f} {p90:>10.1f}  {verdict}")
sys.exit(1 if failed else 0)
PY
