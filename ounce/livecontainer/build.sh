#!/bin/sh
# Builds the LiveContainer parts of the Ounce app into <build folder>/livecontainer:
#   src/    LiveContainer at the commit LIVECONTAINER pins (with its litehook submodule), as fetched
#   work/   a copy with Ounce's home screen (ounce/home) in its SwiftUI framework and the patches in patches/ applied
#   out/    the frameworks the Ounce app embeds: LiveContainerShared (the launcher that runs a game's app inside
#           Ounce's process), LiveContainerSwiftUI (LiveContainer's views and app management, with Ounce's home screen),
#           CydiaSubstrate, TweakLoader.dylib and TestJITLess.dylib
# The app's own target (ounce/app/project.yml) compiles LiveContainer's main.c and takes its resources from work/,
# through the link ounce/app/LiveContainer. Built unsigned: Xcode signs them when it embeds them in the app.
# Usage: ounce/livecontainer/build.sh <build folder>
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
[ $# -eq 1 ] || { echo "usage: $0 <build folder>" >&2; exit 64; }
mkdir -p "$1/livecontainer"; L=$(cd "$1/livecontainer" && pwd)
pin() { sed -n "s/^$1=//p" "$HERE/LIVECONTAINER"; }

# The pinned source
if [ "$(git -C "$L/src" rev-parse HEAD 2>/dev/null)" != "$(pin commit)" ]; then
    rm -rf "$L/src"; git init -q "$L/src"
    git -C "$L/src" fetch -q --depth 1 "$(pin repo)" "$(pin commit)"
    git -C "$L/src" checkout -q FETCH_HEAD
    git -C "$L/src" submodule -q update --init --depth 1 litehook
fi
[ "$(git -C "$L/src/litehook" rev-parse HEAD)" = "$(pin litehook)" ] || { echo "error: litehook is not at the pinned commit" >&2; exit 1; }

# The working copy: Ounce's home screen joins LiveContainer's SwiftUI framework (its folder is a synchronized group:
# every file in it is compiled), then the patches
rm -rf "$L/work"
rsync -a --exclude .git "$L/src/" "$L/work/"
rsync -a "$REPO/ounce/home/" "$L/work/LiveContainerSwiftUI/Ounce/"
for p in "$HERE"/patches/*.patch; do patch -s -p1 -d "$L/work" < "$p"; done

# The frameworks, from LiveContainer's own project (its app is built only for them), for Ounce's iOS version (17.4: Python)
xcodebuild -project "$L/work/LiveContainer.xcodeproj" -scheme LiveContainer -configuration Release \
    -destination generic/platform=iOS -derivedDataPath "$L/dd" CODE_SIGNING_ALLOWED=NO IPHONEOS_DEPLOYMENT_TARGET=17.4 build > "$L/build.log" 2>&1 \
    || { grep -E ' error:' "$L/build.log" | head -20 >&2; echo "error: LiveContainer did not build, log $L/build.log" >&2; exit 1; }
A=$L/dd/Build/Products/Release-iphoneos/LiveContainer.app
rm -rf "$L/out"; mkdir -p "$L/out"
for f in LiveContainerShared.framework LiveContainerSwiftUI.framework CydiaSubstrate.framework TweakLoader.dylib TestJITLess.dylib; do
    cp -R "$A/Frameworks/$f" "$L/out/"
done
echo "LiveContainer $(pin commit | cut -c1-12): $L/out"
