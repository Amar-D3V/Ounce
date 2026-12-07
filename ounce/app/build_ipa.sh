#!/bin/sh
# Builds the unsigned Ounce IPA (sideload it; the install tool signs it).
# Usage: ounce/app/build_ipa.sh <output.ipa> [work folder, default a temporary one]
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
W=${2:-$(mktemp -d -t ounce_app)}
mkdir -p "$W"
cp "$HERE/project.yml" "$W/project.yml"; ln -sfn "$HERE/Sources" "$W/Sources"
(cd "$W" && xcodegen generate -q)
xcodebuild -quiet -project "$W/Ounce.xcodeproj" -scheme Ounce -sdk iphoneos -configuration Release \
    -derivedDataPath "$W/dd" CODE_SIGNING_ALLOWED=NO build
rm -rf "$W/Payload"; mkdir -p "$W/Payload"
cp -R "$W/dd/Build/Products/Release-iphoneos/Ounce.app" "$W/Payload/"
rm -f "$OUT"; (cd "$W" && zip -qry "$OUT" Payload)
echo "$OUT"
