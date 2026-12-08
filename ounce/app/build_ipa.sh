#!/bin/sh
# Builds the unsigned Ounce IPA (sideload it; the install tool signs it), from this folder's project: run prepare.sh
# first, it points the project at what the app embeds.
# Usage: ounce/app/build_ipa.sh <output.ipa> [work folder, default a temporary one]
# OUNCE_VERSION and OUNCE_BUILD_NUMBER, when set, replace the version and build number of ounce/app/project.yml.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
W=${2:-$(mktemp -d -t ounce_app)}
mkdir -p "$W"
[ -e "$HERE/LiveContainer" ] && [ -f "$HERE/Generated/Info.plist" ] || { echo "error: run ounce/app/prepare.sh <build folder> first" >&2; exit 1; }
(cd "$HERE" && xcodegen generate -q)
xcodebuild -quiet -project "$HERE/Ounce.xcodeproj" -scheme Ounce -sdk iphoneos -configuration Release \
    -derivedDataPath "$W/dd" CODE_SIGNING_ALLOWED=NO \
    ${OUNCE_VERSION:+MARKETING_VERSION=$OUNCE_VERSION} ${OUNCE_BUILD_NUMBER:+CURRENT_PROJECT_VERSION=$OUNCE_BUILD_NUMBER} build
rm -rf "$W/Payload"; mkdir -p "$W/Payload"
cp -R "$W/dd/Build/Products/Release-iphoneos/Ounce.app" "$W/Payload/"
rm -f "$OUT"; (cd "$W" && zip -qry "$OUT" Payload)
echo "$OUT"
