#!/bin/sh
# The phone build as an IPA, ready to install with LiveContainer, SideStore or AltStore (they sign it themselves).
# After harness/ci.sh, from the repository's root: writes Vesper.ipa.
set -eu
app=build/device/Build/Products/Release-iphoneos/Vesper.app
[ -d "$app" ] || { echo "::error::no $app: the phone build did not run or failed"; exit 1; }
rm -rf build/package Vesper.ipa
mkdir -p build/package/Payload
cp -R "$app" build/package/Payload/
( cd build/package && zip -qry ../../Vesper.ipa Payload )
echo "packaged Vesper.ipa ($(du -h Vesper.ipa | cut -f1))"
