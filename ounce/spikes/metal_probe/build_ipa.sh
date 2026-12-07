#!/bin/sh
# Builds the unsigned Metal probe IPA (sideload it; the install tool signs it).
# Usage: ounce/spikes/metal_probe/build_ipa.sh <output.ipa> [work folder, default a temporary one]
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
W=${2:-$(mktemp -d -t ounce_probe)}
mkdir -p "$W"
cp "$HERE/project.yml" "$W/project.yml"; ln -sfn "$HERE/Sources" "$W/Sources"
(cd "$W" && xcodegen generate -q)
xcodebuild -quiet -project "$W/OunceMetalProbe.xcodeproj" -scheme OunceMetalProbe -sdk iphoneos -configuration Release \
    -derivedDataPath "$W/dd" CODE_SIGNING_ALLOWED=NO build
rm -rf "$W/Payload"; mkdir -p "$W/Payload"
cp -R "$W/dd/Build/Products/Release-iphoneos/OunceMetalProbe.app" "$W/Payload/"
rm -f "$OUT"; (cd "$W" && zip -qry "$OUT" Payload)
echo "$OUT"
