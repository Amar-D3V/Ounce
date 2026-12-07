#!/bin/sh
# Regenerates Frameworks/GameTest.framework, the game-code framework the shader test's step [6] loads: made by the
# bridge's ounce-embed from assembly shaped like nxnative's gen_embed.py output, with real arm64 code in __TEXT
# (mov w0, #42; ret) so the test can run it. Usage: ounce/app/make_test_framework.sh <ounce-tool>
set -eu
T=$1; HERE=$(cd "$(dirname "$0")" && pwd); W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
F=$HERE/Frameworks/GameTest.framework; rm -rf "$F"; mkdir -p "$F"
printf '\100\005\200\122\300\003\137\326' > "$W/code.bin"   # 0x52800540 mov w0, #42; 0xd65f03c0 ret
head -c 5000 /dev/zero | tr '\0' 'W' > "$W/data.bin"
cat > "$W/embed.S" <<S
// shaped like dm/ios/tools/gen_embed.py's output
    .section __TEXT,__dmmainx0
    .p2align 14
    .incbin "$W/code.bin", 0x0, 0x8
    .space 0x3ff8
    .p2align 14
    .section __DMmainW,__img
    .p2align 14
    .incbin "$W/data.bin", 0x0, 0x1388
    .space 0x2c78
    .p2align 14
S
"$T" ounce-embed "$W/embed.S" -o "$F/GameTest" -Wl,-segprot,__DMmainW,rw,rw -target arm64-apple-ios17.4 -install_name @rpath/GameTest.framework/GameTest
"$T" plutil -create xml1 "$F/Info.plist" 2>/dev/null || printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' '<plist version="1.0">' '<dict/>' '</plist>' > "$F/Info.plist"
for kv in CFBundleExecutable=GameTest CFBundleIdentifier=dev.ounce-nx.app.GameTest CFBundlePackageType=FMWK CFBundleVersion=1 CFBundleShortVersionString=1.0 CFBundleName=GameTest MinimumOSVersion=17.4; do
  "$T" plutil -insert "${kv%%=*}" -string "${kv#*=}" "$F/Info.plist"
done
"$T" plutil -insert CFBundleSupportedPlatforms -array "$F/Info.plist"
"$T" plutil -insert CFBundleSupportedPlatforms.0 -string iPhoneOS "$F/Info.plist"
