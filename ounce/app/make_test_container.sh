#!/bin/sh
# Regenerates Resources/container_test.metallib, the Ounce source container the shader test's step [5] loads, with
# the bridge's metal / metallib and nxnative's iOS compile options. Usage: ounce/app/make_test_container.sh <ounce-tool>
set -eu
T=$1; HERE=$(cd "$(dirname "$0")" && pwd); W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
printf '%s\n' '#include <metal_stdlib>' 'using namespace metal;' \
  'kernel void ounce_container_k(device float *o [[buffer(0)]], uint i [[thread_position_in_grid]]) { o[i] = float(i) * MUL + 1.0; }' |
  "$T" metal -c -O1 -mios-version-min=18.0 -fmetal-math-mode=relaxed -fpreserve-invariance -fwrapv -DMUL=2.0 -x metal - -o "$W/k.air"
"$T" metallib "$W/k.air" -o "$HERE/Resources/container_test.metallib"
