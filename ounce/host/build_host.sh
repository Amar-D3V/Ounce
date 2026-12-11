#!/bin/bash
# Builds nxnative's iOS host app for one game profile, with no game in it, for Ounce to finish on the iPhone: the
# game code comes later as Frameworks/Game.framework (the bridge's ounce-embed; ounce/runtime/OunceGameImage.m hands
# it to the loader), the game's resources and Info.plist values are added there too. Unsigned; Ounce signs on the
# device. Follows dm/ios/tools/build_ipa.sh's project preparation (a work folder with Sources and tools linked and
# project.yml copied), with an empty embed.S.
# With `all` for the title ID it builds the universal host, for every game profile in dm/games: universal_profile.py
# writes a game_profile.h whose macros read the running game's profile (found by the app's DMTitleID), used in place of
# one profile's header; the build goes through nxnative's tools with the first profile, whose own header is not used.
# Usage: ounce/host/build_host.sh <title ID | all> <output dir>   (writes <output dir>/DmIOS.app)
set -euo pipefail
GAME=$1; OUT=$(mkdir -p "$2" && cd "$2" && pwd)
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(cd "$HERE/../.." && pwd)
# The engine: nxnative with Ounce's patches (ounce/tools/engine.sh), in OUNCE_ENGINE (default: made beside the output)
OUNCE_ENGINE=${OUNCE_ENGINE:-$("$ROOT/ounce/tools/engine.sh" "$OUT")}; export OUNCE_ENGINE; DM=$OUNCE_ENGINE/dm
PY=${DM_PYTHON:-python3}
W=${OUNCE_HOST_WORK:-$OUT/work-$GAME}; rm -rf "$W"; mkdir -p "$W"
UNIVERSAL=; if [ "$GAME" = all ]; then UNIVERSAL=$W/universal; "$PY" "$HERE/universal_profile.py" "$UNIVERSAL" > /dev/null; GAME=$(head -1 "$UNIVERSAL/titles.txt"); fi
"$PY" "$DM/games/game.py" dir "$GAME" > /dev/null
cd "$W"
for item in Sources tools; do ln -s "$DM/ios/$item" "$item"; done
cp "$DM/ios/project.yml" project.yml; cp "$HERE/ounce.yml" ounce.yml
mkdir ounce_runtime && cp "$ROOT/ounce/runtime/OunceMetalSource.m" "$ROOT/ounce/runtime/OunceGameImage.m" ounce_runtime/
if [ -n "$UNIVERSAL" ]; then cp "$UNIVERSAL/ounce_profiles.c" ounce_runtime/; fi
export GAME LC_ALL=C DM_BUNDLE_ID=dev.ounce-nx.game.$(echo "$GAME" | tr 'A-Z' 'a-z') DM_DISPLAY_NAME=$("$PY" "$DM/games/game.py" "$GAME" name "$GAME") \
  DM_APP_VERSION=1.0 DM_APP_CATEGORY=$("$PY" "$DM/games/game.py" "$GAME" app_category public.app-category.games) DM_TEAM_ID=0000000000 \
  DM_SHOW_FPS=NO DM_LANG=en-US DM_SCHEME_NAME=DmIOS
mkdir -p Gen/dm Gen/Assets.xcassets
"$PY" tools/gen_build.py "$DM/host" Gen > Gen/dm.xcconfig
echo '// Ounce: the game code is not in the host; it comes as Game.framework (ounce/runtime/OunceGameImage.m)' > Gen/embed.S
echo 'OTHER_LDFLAGS = $(inherited) $(DM_FRAMEWORKS)' >> Gen/dm.xcconfig
if [ -n "$UNIVERSAL" ]; then   # the universal profile's header in place of the carrier profile's
  grep -q "\"$DM/host/gen/$GAME\"" Gen/dm.xcconfig || { echo "build_host: no header path of $GAME in dm.xcconfig" >&2; exit 1; }
  sed -i '' "s|\"$DM/host/gen/$GAME\"|\"$UNIVERSAL\"|" Gen/dm.xcconfig
  fi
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
if [ -n "$UNIVERSAL" ]; then cp "$UNIVERSAL/titles.txt" "$OUT/DmIOS.app/ounce-titles.txt"; fi   # the games this host has profiles for
# The stand-ins for the console's shared fonts, the same for every game: cut from open fonts (Noto Sans CJK, Nunito;
# open_fonts.py), as a published host may not carry nxnative's cuts of macOS's Arial; finished apps take them from the host
"$PY" "$HERE/open_fonts.py" "$OUT/DmIOS.app/dm/font" "${OUNCE_FONT_CACHE:-$OUT/font-cache}" > /dev/null
echo "$OUT/DmIOS.app"
