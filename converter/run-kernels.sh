#!/usr/bin/env bash
# 변환한 기준 커널을 리눅스 호스트의 Vulkan GPU에서 실행해 CPU 기준값과 비교한다 (P12, WI-12.005·12.006).
# 먼저 converter/build.sh로 build/converter/spv/kernel_*.spv를 만든다.
#
# 사용: VULKAN_INCLUDE=<Vulkan-Headers의 include 폴더> converter/run-kernels.sh
#   Debian에 libvulkan-dev가 없으면 프로젝트가 받아 둔 Vulkan-Headers(vulkan-sdk-1.4.363.0, docs/VULKAN.md §3)를 쓴다.
#   런타임은 시스템의 libvulkan.so.1과 GPU 드라이버(예: Mesa RADV)를 쓴다. CPU 렌더러(llvmpipe)는 쓰지 않는다.
# 종료 코드: 0 = 모든 비교 통과, 1 = 불일치, 2 = 준비 안 됨(헤더·GPU·spv 없음).
set -euo pipefail

readonly CONVERTER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly ROOT="$(dirname "$CONVERTER_DIR")"
readonly OUT_DIR="$ROOT/build/converter"

die() { echo "converter/run-kernels.sh: $*" >&2; exit 2; }

[ "$(uname -s)" = "Linux" ] || die "Linux only (the macOS VM runs kernels through the bundle, WI-11.007)"
[ -n "${VULKAN_INCLUDE:-}" ] && [ -f "$VULKAN_INCLUDE/vulkan/vulkan.h" ] || die "set VULKAN_INCLUDE to a Vulkan-Headers include folder"
library=""
for candidate in /usr/lib/x86_64-linux-gnu/libvulkan.so.1 /usr/lib64/libvulkan.so.1 /usr/lib/libvulkan.so.1; do
    [ -f "$candidate" ] && library="$candidate" && break
done
[ -n "$library" ] || die "libvulkan.so.1 not found"
ls "$OUT_DIR"/spv/kernel_*.spv >/dev/null 2>&1 || die "run converter/build.sh first"

# Vulkan 구조체를 {sType}로 부분 초기화해 나머지를 0으로 두는 관용구를 쓰므로 그 경고만 끈다.
"${CXX:-g++}" -std=c++17 -Wall -Wextra -Wno-missing-field-initializers -Werror -O1 -g -isystem "$VULKAN_INCLUDE" \
    "$CONVERTER_DIR/tools/kernel-run.cpp" "$library" -o "$OUT_DIR/kernel-run"
"$OUT_DIR/kernel-run" "$OUT_DIR/spv"
