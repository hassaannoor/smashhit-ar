#!/bin/bash
# Builds an unsigned SmashAR.ipa (Sideloadly signs it on install). Requires Xcode.
set -euo pipefail
cd "$(dirname "$0")"
APP=build/Payload/SmashAR.app
rm -rf build && mkdir -p "$APP"
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
xcrun --sdk iphoneos swiftc -O -sdk "$SDK" -target arm64-apple-ios15.0 \
  Sources/*.swift -o "$APP/SmashAR"
plutil -convert binary1 -o "$APP/Info.plist" Info.plist
cp Sounds/*.wav Music/*.flac Icon/AppIcon*.png "$APP/"
printf 'APPL????' > "$APP/PkgInfo"
(cd build && zip -qry SmashAR.ipa Payload)
echo "Built build/SmashAR.ipa"
