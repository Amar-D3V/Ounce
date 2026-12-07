#!/bin/sh
# Builds what the Ounce app embeds besides its own sources, into <build folder> (keep it out of the repository; it holds
# a few hundred MB), and points the app's project at it:
#   <build>/python/                  Python 3 for iOS and nxnative's packages (ounce/python/build_ios_python.sh)
#   <build>/OunceBridge.framework    the tool bridge (ounce/bridge) as a dynamic library: the embedded Python opens it
#                                    with ctypes (OUNCE_BRIDGE_LIB, set by the app)
#   <build>/OunceTools.framework     nxnative's nx_extract and dmsh_xlate (C#) as one library (ounce/dotnet/build_ios.sh),
#                                    which the bridge opens for them (OUNCE_DOTNET_LIB)
#   <build>/OunceSpirvCross.framework  SPIRV-Cross's command-line tool at nxnative's pinned commit (ounce/spirv_cross)
#   <build>/cargo                    the bridge's Rust build folder
# Writes Generated/Paths.xcconfig (OUNCE_PYTHON, OUNCE_BRIDGE_FRAMEWORK) and the links Python.xcframework and
# Frameworks/OunceBridge.framework, all ignored by git. Run it again after changing the bridge.
# Usage: ounce/app/prepare.sh <build folder>
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
[ $# -eq 1 ] || { echo "usage: $0 <build folder>" >&2; exit 64; }
mkdir -p "$1"; B=$(cd "$1" && pwd)
case $B/ in "$(cd "$HERE/../.." && pwd)"/*) echo "error: keep the build folder out of the repository" >&2; exit 1;; esac

"$HERE/../python/build_ios_python.sh" "$B/python"

# The bridge as a framework
command -v cargo > /dev/null || PATH=$(brew --prefix rustup 2>/dev/null)/bin:$PATH
(cd "$HERE/../bridge" && CARGO_TARGET_DIR="$B/cargo" IPHONEOS_DEPLOYMENT_TARGET=17.4 cargo build --release --lib --target aarch64-apple-ios -q)
F=$B/OunceBridge.framework
rm -rf "$F"; mkdir -p "$F"
cp "$B/cargo/aarch64-apple-ios/release/libounce_bridge.dylib" "$F/OunceBridge"
install_name_tool -id @rpath/OunceBridge.framework/OunceBridge "$F/OunceBridge"
sed -e 's/@NAME@/OunceBridge/g' "$HERE/framework-Info.plist.in" > "$F/Info.plist"

# nx_extract and dmsh_xlate (ounce/dotnet), spirv-cross (ounce/spirv_cross)
"$HERE/../dotnet/build_ios.sh" "$B"
"$HERE/../spirv_cross/build.sh" "$B" ios

mkdir -p "$HERE/Generated" "$HERE/Frameworks"
ln -sfn "$B/python/Python.xcframework" "$HERE/Python.xcframework"
ln -sfn "$F" "$HERE/Frameworks/OunceBridge.framework"
ln -sfn "$B/OunceTools.framework" "$HERE/Frameworks/OunceTools.framework"
ln -sfn "$B/OunceSpirvCross.framework" "$HERE/Frameworks/OunceSpirvCross.framework"
printf 'OUNCE_PYTHON = %s\n' "$B/python" > "$HERE/Generated/Paths.xcconfig"
echo "prepared: $B"
