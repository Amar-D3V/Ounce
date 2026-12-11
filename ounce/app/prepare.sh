#!/bin/sh
# Builds what the Ounce app embeds besides its own sources, into <build folder> (keep it out of the repository; it holds
# a few hundred MB), and points the app's project at it:
#   <build>/python/                  Python 3 for iOS and nxnative's packages (ounce/python/build_ios_python.sh)
#   <build>/OunceBridge.framework    the tool bridge (ounce/bridge) as a dynamic library: the embedded Python opens it
#                                    with ctypes (OUNCE_BRIDGE_LIB, set by the app)
#   <build>/OunceTools.framework     nxnative's nx_extract and dmsh_xlate (C#) as one library (ounce/dotnet/build_ios.sh),
#                                    which the bridge opens for them (OUNCE_DOTNET_LIB)
#   <build>/OunceSpirvCross.framework  SPIRV-Cross's command-line tool at nxnative's pinned commit (ounce/spirv_cross)
#   <build>/OunceAccount.framework   the Apple ID sign-in that gets the signing certificate (ounce/account)
#   <build>/cargo, cargo-account     the Rust build folders
#   <build>/livecontainer/           LiveContainer with Ounce's home screen (ounce/livecontainer/build.sh)
#   <build>/host/host.zip            the universal host, nxnative's iOS host for every game (ounce/host/build_host.sh
#                                    all), which the app carries and unpacks once (ounce/home/OunceHosts.swift); built
#                                    again only when the sources it comes from change (ounce/host/host_key.sh)
# Writes Generated/Paths.xcconfig (OUNCE_PYTHON) and Generated/Info.plist (LiveContainer's, as Ounce's), and the
# links Python.xcframework, LiveContainer, Frameworks/* and host.zip, all ignored by git. Run it again after changing the
# bridge or the home screen (ounce/home); OUNCE_ONLY=livecontainer rebuilds only LiveContainer and the home screen.
# Usage: ounce/app/prepare.sh <build folder>
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
[ $# -eq 1 ] || { echo "usage: $0 <build folder>" >&2; exit 64; }
mkdir -p "$1"; B=$(cd "$1" && pwd)
case $B/ in "$(cd "$HERE/../.." && pwd)"/*) echo "error: keep the build folder out of the repository" >&2; exit 1;; esac

ONLY=${OUNCE_ONLY:-}
if [ -z "$ONLY" ]; then
"$HERE/../python/build_ios_python.sh" "$B/python"

# The bridge as a framework
command -v cargo > /dev/null || PATH=$(brew --prefix rustup 2>/dev/null)/bin:$PATH
# The panic messages of Rust crates name their source files: keep the builder's home folder (and user name) out of the app
export RUSTFLAGS="${RUSTFLAGS:-} --remap-path-prefix=$HOME=~"
(cd "$HERE/../bridge" && CARGO_TARGET_DIR="$B/cargo" IPHONEOS_DEPLOYMENT_TARGET=17.4 cargo build --release --lib --target aarch64-apple-ios -q)
F=$B/OunceBridge.framework
rm -rf "$F"; mkdir -p "$F"
cp "$B/cargo/aarch64-apple-ios/release/libounce_bridge.dylib" "$F/OunceBridge"
install_name_tool -id @rpath/OunceBridge.framework/OunceBridge "$F/OunceBridge"
sed -e 's/@NAME@/OunceBridge/g' "$HERE/framework-Info.plist.in" > "$F/Info.plist"

# The Apple ID sign-in that gets the signing certificate (ounce/account), as a framework the home screen opens
(cd "$HERE/../account" && CARGO_TARGET_DIR="$B/cargo-account" IPHONEOS_DEPLOYMENT_TARGET=17.4 cargo build --release --lib --target aarch64-apple-ios -q)
F=$B/OunceAccount.framework
rm -rf "$F"; mkdir -p "$F"
cp "$B/cargo-account/aarch64-apple-ios/release/libounce_account.dylib" "$F/OunceAccount"
install_name_tool -id @rpath/OunceAccount.framework/OunceAccount "$F/OunceAccount"
sed -e 's/@NAME@/OunceAccount/g' "$HERE/framework-Info.plist.in" > "$F/Info.plist"

# nx_extract and dmsh_xlate (ounce/dotnet), spirv-cross (ounce/spirv_cross)
"$HERE/../dotnet/build_ios.sh" "$B"
"$HERE/../spirv_cross/build.sh" "$B" ios

# The universal host, zipped: the app unpacks it on the device (it holds code, which must not lie unsigned in the bundle)
OUNCE_ENGINE=$("$HERE/../tools/engine.sh" "$B"); export OUNCE_ENGINE   # nxnative with ounce/patches (NX2Apple's)
H=$B/host; KEY=$("$HERE/../host/host_key.sh")
if [ ! -f "$H/host.zip" ] || [ "$(cat "$H/.key" 2>/dev/null)" != "$KEY" ]; then
    rm -rf "$H"; mkdir -p "$H"
    "$HERE/../host/build_host.sh" all "$H" > /dev/null
    (cd "$H" && ditto -c -k --keepParent DmIOS.app host.zip)
    rm -rf "$H"/work-*   # its Xcode build
    echo "$KEY" > "$H/.key"
fi
fi

# LiveContainer with Ounce's home screen; the app's Info.plist is LiveContainer's, as Ounce's
"$HERE/../livecontainer/build.sh" "$B"
L=$B/livecontainer
mkdir -p "$HERE/Generated"
P=$HERE/Generated/Info.plist
cp "$L/work/LiveContainer/Info.plist" "$P"
for kv in CFBundleDisplayName=Ounce CFBundleName=Ounce 'CFBundleExecutable=$(EXECUTABLE_NAME)' \
          'CFBundleIdentifier=$(PRODUCT_BUNDLE_IDENTIFIER)' 'CFBundleShortVersionString=$(MARKETING_VERSION)' \
          'CFBundleVersion=$(CURRENT_PROJECT_VERSION)' CFBundleIconName=OunceIcon LSApplicationCategoryType=public.app-category.games; do
    plutil -replace "${kv%%=*}" -string "${kv#*=}" "$P"
done
plutil -replace UIFileSharingEnabled -bool YES "$P"
# Its views are localized in its frameworks (LiveContainer's, with Ounce's home screen): they take the person's language
plutil -replace CFBundleAllowMixedLocalizations -bool YES "$P"
# Ounce's own URL scheme, after LiveContainer's (which says this is the primary LiveContainer): SideStore and AltStore
# hand the signing certificate back through it (ounce/home/OunceCertificates.swift), and the stores it asks
plutil -insert CFBundleURLTypes.1 -json '{"CFBundleURLName":"dev.ounce-nx.app.urlscheme","CFBundleURLSchemes":["ounce-nx"]}' "$P"
plutil -insert LSApplicationQueriesSchemes.0 -string altstore-classic "$P"
plutil -insert LSApplicationQueriesSchemes.0 -string altstore "$P"
for k in UILaunchStoryboardName UILaunchImages UILaunchImageFile CFBundleIconUsesAutomaticDarkModeVariant; do plutil -remove "$k" "$P" 2>/dev/null || true; done
plutil -replace UILaunchScreen -json '{}' "$P"
ln -sfn "$L/work" "$HERE/LiveContainer"
mkdir -p "$HERE/Frameworks"
for f in "$L"/out/*; do ln -sfn "$f" "$HERE/Frameworks/$(basename "$f")"; done
[ -z "$ONLY" ] || { echo "prepared LiveContainer: $L"; exit 0; }

mkdir -p "$HERE/Generated" "$HERE/Frameworks"
ln -sfn "$B/python/Python.xcframework" "$HERE/Python.xcframework"
ln -sfn "$B/OunceBridge.framework" "$HERE/Frameworks/OunceBridge.framework"
ln -sfn "$B/OunceAccount.framework" "$HERE/Frameworks/OunceAccount.framework"
ln -sfn "$B/OunceTools.framework" "$HERE/Frameworks/OunceTools.framework"
ln -sfn "$B/OunceSpirvCross.framework" "$HERE/Frameworks/OunceSpirvCross.framework"
ln -sfn "$B/host/host.zip" "$HERE/host.zip"
printf 'OUNCE_PYTHON = %s\n' "$B/python" > "$HERE/Generated/Paths.xcconfig"
echo "prepared: $B"
