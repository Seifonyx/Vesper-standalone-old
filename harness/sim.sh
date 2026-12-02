#!/bin/sh
# Creates an iPhone simulator on the newest iOS 26+ runtime, starts it booting and prints its UDID without waiting for
# the boot to finish (harness/test.sh waits with `simctl bootstatus`), so the boot runs while other work does.
set -eu
RUNTIME=$(xcrun simctl list runtimes available -j | python3 -c '
import json, sys
rs = [r for r in json.load(sys.stdin)["runtimes"] if r.get("platform", "iOS") == "iOS" and r["isAvailable"]
      and int(r["version"].split(".")[0]) >= 26]
rs.sort(key=lambda r: [int(x) for x in r["version"].split(".")])
print(rs[-1]["identifier"] if rs else "")')
[ -n "$RUNTIME" ] || { echo "::error::no iOS 26+ simulator runtime" >&2; xcrun simctl list runtimes >&2; exit 1; }
DEVICE=$(xcrun simctl list devicetypes -j | python3 -c '
import json, sys
names = [d["identifier"] for d in json.load(sys.stdin)["devicetypes"] if d["name"].startswith("iPhone") and "Pro" in d["name"] and "Max" not in d["name"]]
print(names[-1] if names else "")')
SIM=$(xcrun simctl create harness "$DEVICE" "$RUNTIME")
echo "simulator $SIM ($DEVICE, $RUNTIME)" >&2
xcrun simctl boot "$SIM" >&2 2>&1 || true
echo "$SIM"
