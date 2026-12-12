#!/bin/bash
# 기준 compute 커널을 AIR와 metallib로 빌드한다 (WI-9.005, AC-16).
# 산출물: build/metal-kernels/<이름>.air, <이름>.metallib, reference.metallib(4개를 묶은 것)
# Xcode 26부터 Metal Toolchain 구성 요소가 따로 필요하다(xcodebuild -downloadComponent MetalToolchain).
set -euo pipefail

SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SRC_DIR/../../.." && pwd)"
OUT_DIR="$ROOT/build/metal-kernels"
# 배포 대상은 scripts/macos-target.sh 한 곳에 둔다(WI-28.005).
. "$ROOT/scripts/macos-target.sh"
DEPLOYMENT_TARGET="$VV_MACOS_MIN"
KERNELS=(add_arrays matmul prefix_sum reduce_sum)

mkdir -p "$OUT_DIR"
xcrun -sdk macosx metal --version | head -1
airs=()
for name in "${KERNELS[@]}"; do
    xcrun -sdk macosx metal -c -Werror -mmacosx-version-min="$DEPLOYMENT_TARGET" \
        "$SRC_DIR/$name.metal" -o "$OUT_DIR/$name.air"
    xcrun -sdk macosx metallib "$OUT_DIR/$name.air" -o "$OUT_DIR/$name.metallib"
    airs+=("$OUT_DIR/$name.air")
done
xcrun -sdk macosx metallib "${airs[@]}" -o "$OUT_DIR/reference.metallib"
ls -l "$OUT_DIR"
