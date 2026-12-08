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
# The translator and SPIRV-Cross must be built from this checkout's nxnative, whose shader build checks them against its
# lock file: an update from nxnative needs a full prepare.sh before the next IPA
B=$(dirname "$(readlink "$HERE/Frameworks/OunceTools.framework")")
REPO=$(cd "$HERE/../.." && pwd)
[ "$(cat "$B/dotnet/xlate_source" 2>/dev/null)" = "$(python3 "$REPO/dm/gfx/tools/dmsh_chain.py" --xlate-source-sha)" ] \
    || { echo "error: OunceTools.framework is not built from this checkout's dmsh_xlate: run ounce/app/prepare.sh $B" >&2; exit 1; }
[ "$(git -C "$B/spirv-cross-src" rev-parse HEAD 2>/dev/null)" = "$(sed -n 's/^COMMIT=\([0-9a-f]*\).*/\1/p' "$REPO/dm/gfx/tools/spirv_cross_bin/build.sh")" ] \
    || { echo "error: OunceSpirvCross.framework is not built from the SPIRV-Cross nxnative pins: run ounce/app/prepare.sh $B" >&2; exit 1; }
(cd "$HERE" && xcodegen generate -q)
xcodebuild -quiet -project "$HERE/Ounce.xcodeproj" -scheme Ounce -sdk iphoneos -configuration Release \
    -derivedDataPath "$W/dd" CODE_SIGNING_ALLOWED=NO \
    ${OUNCE_VERSION:+MARKETING_VERSION=$OUNCE_VERSION} ${OUNCE_BUILD_NUMBER:+CURRENT_PROJECT_VERSION=$OUNCE_BUILD_NUMBER} build
rm -rf "$W/Payload"; mkdir -p "$W/Payload"
cp -R "$W/dd/Build/Products/Release-iphoneos/Ounce.app" "$W/Payload/"
# Debug symbols name the folders the app was built in (the builder's home folder and user name): strip them
find "$W/Payload" -type f \( -perm -u+x -o -name '*.dylib' -o -name '*.so' \) | while read -r f; do
    file -b "$f" | grep -q Mach-O && grep -qaE "$HOME/|/tmp/" "$f" && xcrun strip -S -x "$f" 2> /dev/null || true
done
rm -f "$OUT"; (cd "$W" && zip -qry "$OUT" Payload)
echo "$OUT"
