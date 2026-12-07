#!/bin/bash
# Builds nxnative's iOS host app for one game profile, with no game in it, for Ounce to finish on the iPhone: the
# game code comes later as Frameworks/Game.framework (the bridge's ounce-embed; ounce/runtime/OunceGameImage.m hands
# it to the loader), the game's resources and Info.plist values are added there too. Unsigned; Ounce signs on the
# device. Follows dm/ios/tools/build_ipa.sh's project preparation (a work folder with Sources and tools linked and
# project.yml copied), with an empty embed.S.
# Usage: ounce/host/build_host.sh <title ID> <output dir>   (writes <output dir>/DmIOS.app)
set -euo pipefail
GAME=$1; OUT=$(mkdir -p "$2" && cd "$2" && pwd)
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(cd "$HERE/../.." && pwd); DM=$ROOT/dm
PY=${DM_PYTHON:-python3}
"$PY" "$DM/games/game.py" dir "$GAME" > /dev/null
W=${OUNCE_HOST_WORK:-$OUT/work-$GAME}; rm -rf "$W"; mkdir -p "$W"; cd "$W"
for item in Sources tools; do ln -s "$DM/ios/$item" "$item"; done
cp "$DM/ios/project.yml" project.yml; cp "$HERE/ounce.yml" ounce.yml
mkdir ounce_runtime && cp "$ROOT/ounce/runtime/OunceMetalSource.m" "$ROOT/ounce/runtime/OunceGameImage.m" ounce_runtime/
export GAME LC_ALL=C DM_BUNDLE_ID=dev.ounce-nx.game.$(echo "$GAME" | tr 'A-Z' 'a-z') DM_DISPLAY_NAME=$("$PY" "$DM/games/game.py" "$GAME" name "$GAME") \
  DM_APP_VERSION=1.0 DM_APP_CATEGORY=$("$PY" "$DM/games/game.py" "$GAME" app_category public.app-category.games) DM_TEAM_ID=0000000000 \
  DM_SHOW_FPS=NO DM_LANG=en-US DM_SCHEME_NAME=DmIOS
mkdir -p Gen/dm Gen/Assets.xcassets
"$PY" tools/gen_build.py "$DM/host" Gen > Gen/dm.xcconfig
echo '// Ounce: the game code is not in the host; it comes as Game.framework (ounce/runtime/OunceGameImage.m)' > Gen/embed.S
echo 'OTHER_LDFLAGS = $(inherited) $(DM_FRAMEWORKS)' >> Gen/dm.xcconfig
printf '{"info":{"author":"xcode","version":1}}\n' > Gen/Assets.xcassets/Contents.json
xcodegen generate -q --spec ounce.yml > /dev/null
plutil -replace DMTitleID -string "$GAME" -- Gen/Info.plist
DD=$W/dd
# OUNCE_TEAM=<team ID>: a development-signed build for testing on a device from the Mac (Xcode makes the profile)
if [ -n "${OUNCE_TEAM:-}" ]; then SIGN=(DEVELOPMENT_TEAM="$OUNCE_TEAM" CODE_SIGN_STYLE=Automatic -allowProvisioningUpdates)
else SIGN=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=); fi
xcodebuild -project DmIOS.xcodeproj -scheme DmIOS -configuration Release -destination 'generic/platform=iOS' -derivedDataPath "$DD" \
  "${SIGN[@]}" DM_COPY_GAME_RESOURCES=NO DM_XCODE_OUTPUT_ROOT="$DD" \
  SYMROOT="$DD/Build/Products" OBJROOT="$DD/Build/Intermediates.noindex" build > "$W/build.log" 2>&1 \
  || { tail -30 "$W/build.log" >&2; exit 1; }
rm -rf "$OUT/DmIOS.app"; cp -R "$DD/Build/Products/Release-iphoneos/DmIOS.app" "$OUT/"
# The stand-ins for the console's shared fonts, the same for every game: cut from macOS's Arial Unicode, which an iPhone
# does not have, so they are made here and finished apps take them from the host (ounce_ipa.py)
"$PY" "$DM/tools/make_shared_fonts.py" "$OUT/DmIOS.app/dm/font" "${STD_FONT:-/System/Library/Fonts/Supplemental/Arial Unicode.ttf}" > /dev/null
echo "$OUT/DmIOS.app"
