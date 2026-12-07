#!/bin/sh
# Prepares the Python that runs nxnative's build scripts inside the Ounce app on the iPhone:
#   <out>/Python.xcframework   CPython for iOS, python.org's official build (pinned below, checked by SHA-256)
#   <out>/app_packages/        the packages nxnative's pipeline imports, built for iOS (arm64, device):
#                              lz4 and zbic (C extension modules), capstone 5 (its Python binding and libcapstone, a C
#                              library it loads with ctypes) and fontTools (pure Python)
# The app's build phase (ounce/python/install_in_app.sh) copies both into Ounce.app; Python's own helper turns every
# extension module into a framework there, as iOS requires.
# Usage: ounce/python/build_ios_python.sh <out folder>   Needs Xcode (iOS SDK) and curl.
# Downloads are cached in <out>/downloads and checked against the hashes below.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
[ $# -eq 1 ] || { echo "usage: $0 <out folder>" >&2; exit 64; }
mkdir -p "$1"; OUT=$(cd "$1" && pwd)
DL=$OUT/downloads; W=$OUT/work; PKG=$OUT/app_packages
mkdir -p "$DL" "$W"

PY_VERSION=3.15.2
PY_SHORT=3.15
IOS_MIN=17.4   # the Ounce app's deployment target

# name, URL, SHA-256
PINS="
python-$PY_VERSION-iOS-XCframework.tar.gz https://www.python.org/ftp/python/$PY_VERSION/python-$PY_VERSION-iOS-XCframework.tar.gz 0f9fc7f61ceb8278a69fc7ec6089aad81789a96fa42f31cfe6d2f5f860d20a62
lz4-4.4.5.tar.gz https://files.pythonhosted.org/packages/source/l/lz4/lz4-4.4.5.tar.gz 5f0b9e53c1e82e88c10d7c180069363980136b9d7a8306c4dca4f760d60c39f0
capstone-5.0.9.tar.gz https://files.pythonhosted.org/packages/source/c/capstone/capstone-5.0.9.tar.gz 0429af292ddc604d3c9344696807e281d5e728db029f00e6a4ea9e3bff1aac9e
zbic-1.0.1.post1.tar.gz https://files.pythonhosted.org/packages/source/z/zbic/zbic-1.0.1.post1.tar.gz a798c24aea58f81a0b4bb0226f0f383b7e7f07a9a0150732cb45dc65ac541ff3
fonttools-4.69.1-py3-none-any.whl https://files.pythonhosted.org/packages/py3/f/fonttools/fonttools-4.69.1-py3-none-any.whl 20e9dfac71694d9eeae48bb53c877bdf43b914794d69a769940728a1929cc835
"

fetch() {   # <name> <url> <sha256>
    f=$DL/$1
    if [ ! -f "$f" ] || [ "$(shasum -a 256 "$f" | cut -c1-64)" != "$3" ]; then
        echo "downloading $1"
        curl -fsSL --retry 3 -o "$f.part" "$2"
        got=$(shasum -a 256 "$f.part" | cut -c1-64)
        [ "$got" = "$3" ] || { echo "[RED] $1: SHA-256 $got, expected $3" >&2; rm -f "$f.part"; exit 1; }
        mv "$f.part" "$f"
    fi
}
echo "$PINS" | while read -r name url sha; do if [ -n "$name" ]; then fetch "$name" "$url" "$sha"; fi; done

# ---- Python.xcframework ----
if [ ! -f "$OUT/Python.xcframework/.version-$PY_VERSION" ]; then
    rm -rf "$OUT/Python.xcframework" "$W/python"
    mkdir -p "$W/python"
    tar xzf "$DL/python-$PY_VERSION-iOS-XCframework.tar.gz" -C "$W/python" Python.xcframework
    mv "$W/python/Python.xcframework" "$OUT/Python.xcframework"
    touch "$OUT/Python.xcframework/.version-$PY_VERSION"
fi
XC=$OUT/Python.xcframework
SLICE=$XC/ios-arm64
INC=$SLICE/include/python$PY_SHORT
[ -d "$INC" ] || INC=$SLICE/Python.framework/Headers
SUFFIX=.cpython-$(echo "$PY_SHORT" | tr -d .)-iphoneos.so

SDK=$(xcrun --sdk iphoneos --show-sdk-path)
CC="xcrun --sdk iphoneos clang -target arm64-apple-ios$IOS_MIN -isysroot $SDK"
CFLAGS="-O3 -fno-strict-overflow -DNDEBUG -fPIC -I$INC"
# An extension module links against Python.framework, as python.org's sysconfig (LDSHARED) does
LDEXT="-dynamiclib -F $SLICE -framework Python"

ext() {   # <module file, relative to app_packages, without suffix> <source dir> <cflags> <sources...>
    mod=$1; src=$2; extra=$3; shift 3
    mkdir -p "$PKG/$(dirname "$mod")" "$W/obj/$mod"
    objs=""
    for s in "$@"; do
        o=$W/obj/$mod/$(echo "$s" | tr / _).o
        (cd "$src" && $CC $CFLAGS $extra -c "$s" -o "$o")
        objs="$objs $o"
    done
    $CC $LDEXT $objs -install_name "@rpath/$(basename "$mod")$SUFFIX" -o "$PKG/$mod$SUFFIX"
}

rm -rf "$PKG" "$W/src" "$W/obj"
mkdir -p "$PKG" "$W/src"
for f in lz4-4.4.5 capstone-5.0.9 zbic-1.0.1.post1; do tar xzf "$DL/$f.tar.gz" -C "$W/src"; done

# ---- lz4 (bundled liblz4, as its setup.py builds without a system one) ----
L=$W/src/lz4-4.4.5
(cd "$L" && find lz4 -name '*.py' | while read -r p; do mkdir -p "$PKG/$(dirname "$p")"; cp "$p" "$PKG/$p"; done)
LZF="-Ilz4libs -Wall -Wundef"
ext lz4/_version "$L" "$LZF" lz4/_version.c lz4libs/lz4.c
ext lz4/block/_block "$L" "$LZF" lz4/block/_block.c lz4libs/lz4.c lz4libs/lz4hc.c
ext lz4/frame/_frame "$L" "$LZF" lz4/frame/_frame.c lz4libs/lz4.c lz4libs/lz4hc.c lz4libs/lz4frame.c lz4libs/xxhash.c
ext lz4/stream/_stream "$L" "$LZF" lz4/stream/_stream.c lz4libs/lz4.c lz4libs/lz4hc.c

# ---- zbic ----
Z=$W/src/zbic-1.0.1.post1
ext zbic "$Z" "-Isrc -DZSTD_ZBIC_SUPPORT=1" src/module.c src/zstd.c

# ---- capstone 5: the binding and libcapstone ----
C=$W/src/capstone-5.0.9
# libcapstone with the one architecture nxnative disassembles (CS_ARCH_ARM64), compiled as its own CMake build would
CS="cs.c MCInst.c MCInstrDesc.c MCRegisterInfo.c Mapping.c SStream.c utils.c $(cd "$C/src" && ls arch/AArch64/*.c | tr '\n' ' ')"
mkdir -p "$W/obj/capstone"; objs=""
for s in $CS; do
    o=$W/obj/capstone/$(echo "$s" | tr / _).o
    (cd "$C/src" && $CC -O3 -fPIC -DNDEBUG -DCAPSTONE_USE_SYS_DYN_MEM -DCAPSTONE_HAS_ARM64 -Iinclude -c "$s" -o "$o")
    objs="$objs $o"
done
(cd "$C" && find capstone -name '*.py' | while read -r p; do mkdir -p "$PKG/$(dirname "$p")"; cp "$p" "$PKG/$p"; done)
mkdir -p "$PKG/capstone/lib"
# On iOS (sys.platform 'ios') the binding loads capstone/lib/libcapstone.so; the app's install step makes it a framework
# and leaves a link here under this name (install_in_app.sh)
$CC -dynamiclib $objs -install_name @rpath/libcapstone.so -o "$PKG/capstone/lib/libcapstone.so"

# ---- fontTools (pure Python wheel) ----
(cd "$PKG" && unzip -qo "$DL/fonttools-4.69.1-py3-none-any.whl" -x 'fonttools-*.dist-info/*' 'fonttools-*.data/*')

find "$PKG" -name '*.so' -exec sh -c 'for f; do lipo -archs "$f" | grep -qx arm64 || { echo "[RED] $f is not arm64" >&2; exit 1; }; done' sh {} +
echo "Python $PY_VERSION for iOS: $XC"
echo "packages: $PKG ($(find "$PKG" -name '*.so' | wc -l | tr -d ' ') native libraries)"
