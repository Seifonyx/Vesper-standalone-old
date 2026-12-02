#!/bin/sh
# Everything a Mac does for a push, in one go: the project is generated (XcodeGen, project.yml), the phone build (an
# unsigned Vesper.app, packaged into Vesper.ipa by harness/package.sh) runs in the background while a simulator boots
# and the tests run on it: the unit tests (Tests/, the engine and the models) and the UI tests (UITests/, the real
# screens, driven like a person would, with screenshots).
#
#     sh harness/ci.sh yes   # build and test
#     sh harness/ci.sh no    # build only (a commit already tested, or a [quick] release)
#
# Prints one "[harness] <suite> checks: n of m right -- PASS|FAIL" line per test class (harness/report.sh), the lines the
# keeper puts in its check run. Exits non-zero if the build or any test failed.
set -u
TESTS=${1:-yes}
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
cd "$ROOT" || exit 1
status=0
V=$(tr -d '\r\n ' < version.txt)
B=$(git rev-list --count HEAD 2>/dev/null || echo 1)
mkdir -p build/results
rm -rf build/results/*

xcodegen generate --quiet || { echo "::error::xcodegen failed"; exit 1; }

( xcodebuild -project Vesper.xcodeproj -scheme Vesper -configuration Release -sdk iphoneos \
    -derivedDataPath build/device CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
    MARKETING_VERSION="$V" CURRENT_PROJECT_VERSION="$B" build ) > build/build.log 2>&1 &
build=$!
echo "phone build started in the background (pid $build)"

if [ "$TESTS" = yes ]; then
    SIM=$(sh "$HERE/sim.sh") || exit 1
    xcrun simctl bootstatus "$SIM" -b >/dev/null 2>&1
    xcodebuild test -project Vesper.xcodeproj -scheme Vesper -destination "id=$SIM" \
        -derivedDataPath build/sim -resultBundlePath build/results/tests.xcresult \
        MARKETING_VERSION="$V" CURRENT_PROJECT_VERSION="$B" > build/test.log 2>&1
    tested=$?
    sh "$HERE/report.sh" build/test.log build/results/tests.xcresult > build/report.txt 2>&1 || status=1
    cat build/report.txt
    [ $tested -eq 0 ] || status=1
fi

wait $build
built=$?
if [ $built -ne 0 ]; then
    echo "::group::phone build log"
    tail -150 build/build.log
    echo "::endgroup::"
    grep -E "error:" build/build.log | head -20
    echo "::error::the phone build failed"
    status=1
else
    echo "phone build: ok"
fi
# The keeper keeps only the end of this log, so what failed goes last, where it can't be cut off.
if [ -f build/report.txt ] && grep -q "FAIL" build/report.txt; then
    echo "--- what failed"
    grep -E "FAIL|\[harness\]   |harnesses failed" build/report.txt | head -80
    grep -E "error: |Test Case .* failed|Fatal error|crashed" build/test.log | head -40
fi
exit $status
