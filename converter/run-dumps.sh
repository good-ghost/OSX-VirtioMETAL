#!/usr/bin/env bash
# 변환 실패 진단으로 모은 AIR 비트코드(WI-16.001, scripts/metal-failed.sh의 출력 폴더)를 리눅스 변환기로 다시 변환하고,
# 변환된 것은 spirv-val로 검사한 뒤 이유별 개수를 보여 준다. 모은 비트코드는 분석 입력이다(저장소에 넣지 않음, MA-56).
# 먼저 converter/build.sh로 build/converter/libvvair2spv.a를 만든다(ASan 빌드, 변환기 충돌도 여기서 드러남).
#
# 사용: converter/run-dumps.sh <비트코드 폴더> [출력 폴더]   (출력 기본: build/converter/dumps)
# 종료 코드: 0 = 실행됨(변환 실패가 있어도), 1 = spirv-val 실패, 2 = 준비 안 됨.
set -euo pipefail

readonly CONVERTER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly ROOT="$(dirname "$CONVERTER_DIR")"
readonly BUILD_DIR="$ROOT/build/converter"
readonly SPIRV_TARGET_ENV="vulkan1.2"

die() { echo "converter/run-dumps.sh: $*" >&2; exit 2; }

[ "$(uname -s)" = "Linux" ] || die "Linux only (gen-dev container)"
readonly INPUT_DIR="${1:?usage: converter/run-dumps.sh <bitcode dir> [output dir]}"
readonly OUT_DIR="${2:-$BUILD_DIR/dumps}"
[ -d "$INPUT_DIR" ] || die "$INPUT_DIR is not a directory"
[ -f "$BUILD_DIR/libvvair2spv.a" ] || die "run converter/build.sh first"
command -v spirv-val >/dev/null || die "spirv-val not found (Debian: spirv-tools)"
LLVM_CONFIG="${LLVM_CONFIG:-llvm-config-19}"
command -v "$LLVM_CONFIG" >/dev/null || die "$LLVM_CONFIG not found (Debian: llvm-19-dev)"

shopt -s nullglob
inputs=("$INPUT_DIR"/*.bc)
[ "${#inputs[@]}" -gt 0 ] || die "no .bc files in $INPUT_DIR"

mkdir -p "$OUT_DIR"
rm -f "$OUT_DIR"/*.spv
read -r -a llvm_libs <<<"$("$LLVM_CONFIG" --ldflags) $("$LLVM_CONFIG" --link-static --libs bitreader core) $("$LLVM_CONFIG" --link-static --system-libs bitreader core)"
# build.sh의 라이브러리와 같은 sanitizer 설정으로 링크한다.
"${CXX:-g++}" -std=c++17 -Wall -Wextra -Werror -O1 -g -fno-omit-frame-pointer \
    -fsanitize=address,undefined -fno-sanitize-recover=undefined \
    -I "$CONVERTER_DIR/include" "$CONVERTER_DIR/tools/air-convert.cpp" "$BUILD_DIR/libvvair2spv.a" "${llvm_libs[@]}" \
    -o "$BUILD_DIR/air-convert"

"$BUILD_DIR/air-convert" "$OUT_DIR" "${inputs[@]}"

failed=0
validated=0
for spv in "$OUT_DIR"/*.spv; do
    if spirv-val --target-env "$SPIRV_TARGET_ENV" "$spv"; then
        validated=$((validated + 1))
    else
        echo "spirv-val FAILED $(basename "$spv")"
        failed=$((failed + 1))
    fi
done
echo "spirv-val: $validated passed, $failed failed"
[ "$failed" -eq 0 ]
