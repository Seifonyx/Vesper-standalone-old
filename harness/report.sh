#!/bin/sh
# Reads xcodebuild's test log and prints, per test class, one line the keeper's check run shows:
#     [harness] LaunchTests checks: 3 of 3 right -- PASS
# with each failed assertion under it, then "harnesses passed: ..." or "::error::harnesses failed: ...".
# Screenshots the UI tests attached are exported from the result bundle, and kept on the harness-shots branch in the
# commit's own folder (shots/<commit>/<name>.jpg) to be looked at by someone who cannot see the simulator.
#
#     sh harness/report.sh build/test.log build/results/tests.xcresult
set -u
LOG=$1
BUNDLE=${2:-}
[ -f "$LOG" ] || { echo "::error::no test log at $LOG"; exit 1; }

grep -E "^Test Case '-\[[A-Za-z0-9_]+\.[A-Za-z0-9_]+ [A-Za-z0-9_]+\]' (passed|failed)" "$LOG" |
    sed -E "s/^Test Case '-\[[A-Za-z0-9_]+\.([A-Za-z0-9_]+) ([A-Za-z0-9_]+)\]' (passed|failed).*/\1 \2 \3/" > "$LOG.cases"

if [ ! -s "$LOG.cases" ]; then
    echo "::error::no test ran (the test build may have failed)"
    grep -E "error:|\*\* TEST|BUILD FAILED" "$LOG" | head -30
    exit 1
fi

failed=""
passed=""
for suite in $(cut -d' ' -f1 "$LOG.cases" | sort -u); do
    n=$(awk -v s="$suite" '$1 == s' "$LOG.cases" | wc -l | tr -d ' ')
    p=$(awk -v s="$suite" '$1 == s && $3 == "passed"' "$LOG.cases" | wc -l | tr -d ' ')
    if [ "$p" = "$n" ]; then verdict=PASS; passed="$passed $suite"; else verdict=FAIL; failed="$failed $suite"; fi
    echo "[harness] $suite checks: $p of $n right -- $verdict"
    awk -v s="$suite" '$1 == s && $3 == "failed" {print "[harness]   failed: " $2}' "$LOG.cases"
done
# The assertions that failed, with their messages.
grep -E "error: -\[[A-Za-z0-9_]+\.[A-Za-z0-9_]+ [A-Za-z0-9_]+\] :" "$LOG" | sed -E 's/^.*error: -\[[^]]*\] : /[harness]   /' | head -40

if [ -n "$BUNDLE" ] && [ -d "$BUNDLE" ]; then
    out=$(dirname "$BUNDLE")/shots
    rm -rf "$out"; mkdir -p "$out"
    if xcrun xcresulttool export attachments --path "$BUNDLE" --output-path "$out" >/dev/null 2>&1 && [ -f "$out/manifest.json" ]; then
        commit=$(git rev-parse HEAD 2>/dev/null || echo unknown)
        python3 - "$out" <<'PY' > "$out/list.txt"
import json, os, re, sys
out = sys.argv[1]
for test in json.load(open(os.path.join(out, "manifest.json"))):
    for a in test.get("attachments", []):
        name = a.get("suggestedHumanReadableName") or a["exportedFileName"]
        name = re.sub(r"_\d+_[0-9A-F-]{36}", "", os.path.splitext(name)[0])
        name = re.sub(r"[^A-Za-z0-9-]+", "-", name).strip("-") or "shot"
        print(a["exportedFileName"], name)
PY
        while read -r file name; do
            [ -f "$out/$file" ] || continue
            if [ -n "${GH_TOKEN:-}" ] && [ -n "${GITHUB_REPOSITORY:-}" ] &&
                sips -s format jpeg -s formatOptions 82 -Z 1400 "$out/$file" --out "$out/$name.jpg" >/dev/null 2>&1 &&
                base64 -i "$out/$name.jpg" | tr -d '\n' > "$out/$name.b64" &&
                gh api -X PUT "repos/$GITHUB_REPOSITORY/contents/shots/$commit/$name.jpg" -f branch=harness-shots \
                    -f message="screenshot: $name at $commit" -F "content=@$out/$name.b64" >/dev/null 2>&1; then
                echo "[harness] screenshot kept: harness-shots shots/$commit/$name.jpg"
            else
                echo "[harness] screenshot $name not kept"
            fi
        done < "$out/list.txt"
    fi
fi

if [ -n "$failed" ]; then
    echo "::error::harnesses failed:$failed"
    exit 1
fi
echo "harnesses passed:$passed"
