#!/bin/sh
# Builds containers with the bridge (as nxnative's ios_metal.compile calls metal / metallib) and checks the runtime
# against them on the Mac. Usage: ounce/runtime/tests/run_mac.sh <ounce-tool>
set -eu
T=$1; HERE=$(cd "$(dirname "$0")" && pwd); W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
cat > "$W/k.metal" <<'M'
#include <metal_stdlib>
using namespace metal;
kernel void k(device float *o [[buffer(0)]], uint i [[thread_position_in_grid]]) { o[i] = float(i) * 2.0 + ADD; }
M
# nxnative's iOS compile line (ios_metal.METAL with -isysroot), the source on standard input as dmsh_pch._run passes it
"$T" metal -c -O1 -mios-version-min=18.0 -fmetal-math-mode=relaxed -fpreserve-invariance -fwrapv -fbracket-depth=1024 -DADD=1.0 -isysroot /sdk -x metal - -o "$W/k.air" < "$W/k.metal"
"$T" metallib "$W/k.air" -o "$W/k.metallib"
sed 's/ADD/1.0/' "$W/k.metal" > "$W/apple.metal"
xcrun -sdk macosx metal -c "$W/apple.metal" -o "$W/apple.air" && xcrun -sdk macosx metallib "$W/apple.air" -o "$W/apple.metallib"
clang -fobjc-arc -framework Metal -framework Foundation "$HERE/../OunceMetalSource.m" "$HERE/test_metal_source.m" -o "$W/t"
"$W/t" "$W/k.metallib" "$W/apple.metallib"
