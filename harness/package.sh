#!/bin/sh
# The phone build as an IPA, ready to install with LiveContainer, SideStore or AltStore (they sign it themselves).
# After harness/ci.sh, from the repository's root: writes Alcyone.ipa.
set -eu
app=build/device/Build/Products/Release-iphoneos/Alcyone.app
[ -d "$app" ] || { echo "::error::no $app: the phone build did not run or failed"; exit 1; }
rm -rf build/package Alcyone.ipa
mkdir -p build/package/Payload
cp -R "$app" build/package/Payload/
( cd build/package && zip -qry ../../Alcyone.ipa Payload )
echo "packaged Alcyone.ipa ($(du -h Alcyone.ipa | cut -f1))"
