#!/usr/bin/env bash
# 변환한 정점·조각 셰이더를 리눅스 호스트의 Vulkan GPU에서 그려 기준 픽셀과 비교한다 (WI-15.004).
# 먼저 converter/build.sh로 build/converter/spv/render_*.spv를 만든다.
#
# 사용: VULKAN_INCLUDE=<Vulkan-Headers의 include 폴더> converter/run-render.sh
#   헤더와 런타임 조건은 run-kernels.sh와 같다(Vulkan 1.3 GPU 필요: dynamic rendering).
# 종료 코드: 0 = 모든 비교 통과, 1 = 불일치, 2 = 준비 안 됨(헤더·GPU·spv 없음).
set -euo pipefail

readonly CONVERTER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly ROOT="$(dirname "$CONVERTER_DIR")"
readonly OUT_DIR="$ROOT/build/converter"

die() { echo "converter/run-render.sh: $*" >&2; exit 2; }

[ "$(uname -s)" = "Linux" ] || die "Linux only (the macOS VM renders through the bundle, WI-15.006)"
[ -n "${VULKAN_INCLUDE:-}" ] && [ -f "$VULKAN_INCLUDE/vulkan/vulkan.h" ] || die "set VULKAN_INCLUDE to a Vulkan-Headers include folder"
library=""
for candidate in /usr/lib/x86_64-linux-gnu/libvulkan.so.1 /usr/lib64/libvulkan.so.1 /usr/lib/libvulkan.so.1; do
    [ -f "$candidate" ] && library="$candidate" && break
done
[ -n "$library" ] || die "libvulkan.so.1 not found"
ls "$OUT_DIR"/spv/render_*.spv >/dev/null 2>&1 || die "run converter/build.sh first"

# Vulkan 구조체를 {sType}로 부분 초기화해 나머지를 0으로 두는 관용구를 쓰므로 그 경고만 끈다.
"${CXX:-g++}" -std=c++17 -Wall -Wextra -Wno-missing-field-initializers -Werror -O1 -g -isystem "$VULKAN_INCLUDE" \
    "$CONVERTER_DIR/tools/render-run.cpp" "$library" -o "$OUT_DIR/render-run"
"$OUT_DIR/render-run" "$OUT_DIR/spv"
