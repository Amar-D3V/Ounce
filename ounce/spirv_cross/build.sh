#!/bin/sh
# Builds OunceSpirvCross.framework: SPIRV-Cross's command-line tool as a library the tool bridge runs in-process (cli.cpp), from the commit nxnative pins (read from
# dm/gfx/tools/spirv_cross_bin/build.sh, with any patch beside it, so they stay in step), with the same revision string, so
# its --version and --revision answer as nxnative's build does.
# Usage: ounce/spirv_cross/build.sh <build folder> [ios|macos]   → <build folder>/OunceSpirvCross.framework (ios, default) or
#        <build folder>/spirv-cross-macos/libOunceSpirvCross.dylib (macos, for checking against nxnative's executable)
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
[ $# -ge 1 ] || { echo "usage: $0 <build folder> [ios|macos]" >&2; exit 64; }
mkdir -p "$1"; B=$(cd "$1" && pwd)
PLATFORM=${2:-ios}
UP=$REPO/dm/gfx/tools/spirv_cross_bin
COMMIT=$(sed -n 's/^COMMIT=\([0-9a-f]*\).*/\1/p' "$UP/build.sh")
[ -n "$COMMIT" ] || { echo "[RED] cannot read COMMIT from $UP/build.sh" >&2; exit 1; }
W=$B/spirv-cross-src
if [ "$(git -C "$W" rev-parse HEAD 2>/dev/null)" != "$COMMIT" ]; then
    rm -rf "$W"; git init --quiet "$W"
    git -C "$W" remote add origin https://github.com/KhronosGroup/SPIRV-Cross.git
    git -C "$W" fetch --quiet --depth 1 origin "$COMMIT"
    git -C "$W" checkout --quiet --detach "$COMMIT"
    got=$(git -C "$W" rev-parse HEAD)
    [ "$got" = "$COMMIT" ] || { echo "[RED] checked out $got, not the pinned $COMMIT" >&2; exit 1; }
fi
git -C "$W" checkout --quiet -- .
# nxnative's own patch, as long as its build applies one
for p in "$UP"/*.patch; do [ -f "$p" ] && git -C "$W" apply "$p"; done
# The revision string as SPIRV-Cross's CMake writes it: git describe, and the commit's time in UTC (nxnative's build sets SOURCE_DATE_EPOCH to it)
rev=$(git -C "$W" describe --always --tags --dirty=+)
ts=$(TZ=UTC date -r "$(git -C "$W" log -1 --format=%ct)" +%Y-%m-%dT%H:%M:%S)
GEN=$B/spirv-cross-gen; mkdir -p "$GEN"
sed -e "s/@spirv-cross-build-version@/$rev/" -e "s/@spirv-cross-timestamp@/$ts/" "$W/cmake/gitversion.in.h" > "$GEN/gitversion.h"

case $PLATFORM in
    ios) SDK=iphoneos; TARGET=arm64-apple-ios17.4; O=$B/spirv-cross-ios ;;
    macos) SDK=macosx; TARGET=arm64-apple-macos13.0; O=$B/spirv-cross-macos ;;
    *) echo "usage: $0 <build folder> [ios|macos]" >&2; exit 64 ;;
esac
mkdir -p "$O"
CXX="xcrun --sdk $SDK clang++ -target $TARGET -std=c++17 -O2 -fPIC -fvisibility=hidden -DNDEBUG -I$W -I$GEN"
objs=""
for s in spirv_cfg spirv_cpp spirv_cross spirv_cross_parsed_ir spirv_cross_util spirv_glsl spirv_hlsl spirv_msl spirv_parser spirv_reflect; do
    $CXX -c "$W/$s.cpp" -o "$O/$s.o" &
    objs="$objs $O/$s.o"
done
$CXX -DHAVE_SPIRV_CROSS_GIT_VERSION -c "$HERE/cli.cpp" -o "$O/cli.o" &
wait
for o in $objs "$O/cli.o"; do [ -f "$o" ] || { echo "[RED] $o did not compile" >&2; exit 1; }; done
if [ "$PLATFORM" = macos ]; then
    $CXX -dynamiclib $objs "$O/cli.o" -install_name @rpath/libOunceSpirvCross.dylib -o "$O/libOunceSpirvCross.dylib"
    echo "$O/libOunceSpirvCross.dylib"
    exit 0
fi
F=$B/OunceSpirvCross.framework
rm -rf "$F"; mkdir -p "$F"
$CXX -dynamiclib $objs "$O/cli.o" -install_name @rpath/OunceSpirvCross.framework/OunceSpirvCross -o "$F/OunceSpirvCross"
sed -e 's/@NAME@/OunceSpirvCross/g' "$REPO/ounce/app/framework-Info.plist.in" > "$F/Info.plist"
cp "$W/LICENSE" "$F/LICENSE"
echo "OunceSpirvCross.framework: SPIRV-Cross $rev ($ts), $(wc -c < "$F/OunceSpirvCross" | tr -d ' ') bytes"
