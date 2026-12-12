#!/usr/bin/env bash
# libvvair2spv 빌드와 단위 시험 (P12, WI-12.001, NFR-024). 종료 코드 0 = 빌드·시험·spirv-val 검증이 모두 통과.
#
# 사용: converter/build.sh [--no-spirv-val | --bundle-lib]
#   리눅스(gen-dev 컨테이너): g++와 Debian spirv-tools의 spirv-val을 쓴다(PHASE-PLAN-12 §2).
#   macOS: Xcode clang++를 쓴다. spirv-val이 없으므로 --no-spirv-val을 명시해야 한다(조용히 건너뛰지 않음).
#   --bundle-lib: 번들에 링크할 라이브러리만 만든다(sanitizer 없음, 최적화, 시험 안 함, WI-11.007).
#     산출물 <저장소>/build/converter-lib/libvvair2spv.a와 link-libs.txt(함께 링크할 LLVM·시스템 라이브러리, 한 줄에 하나).
# 산출물: <저장소>/build/converter/ (libvvair2spv.a, vvair2spv-tests, spv/*.spv)
# LLVM(Q-20 A, WI-12.003): 리눅스는 llvm-config-19(Debian llvm-19-dev, LLVM_CONFIG로 바꿈),
#   macOS는 converter/llvm/build-llvm.sh의 결과(VV_LLVM_WORK, 기본 저장소 옆 llvm-air/out의 include·lib·LINK.txt).
# 시험은 AddressSanitizer·UndefinedBehaviorSanitizer로 빌드해 실행한다.
set -euo pipefail

readonly CONVERTER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly ROOT="$(dirname "$CONVERTER_DIR")"
# 배포 대상은 scripts/macos-target.sh 한 곳에 둔다(WI-28.005).
. "$ROOT/scripts/macos-target.sh"
readonly OUT_DIR="$ROOT/build/converter"
readonly SPV_DIR="$OUT_DIR/spv"
# Vulkan 1.2 장치에서 쓸 SPIR-V(1.5)로 검증한다(VVMetalVulkan이 Vulkan 1.2를 요구, MA-37).
readonly SPIRV_TARGET_ENV="vulkan1.2"

die() { echo "converter/build.sh: $*" >&2; exit 1; }

run_spirv_val=1
bundle_lib=0
case "${1:-}" in
    "") ;;
    --no-spirv-val) run_spirv_val=0 ;;
    --bundle-lib) bundle_lib=1 run_spirv_val=0 ;;
    *) die "unknown option: $1 (--no-spirv-val | --bundle-lib)" ;;
esac

PLATFORM_FLAGS=()
LLVM_FLAGS=()
LLVM_LIBS=()
# LLVM 헤더는 -isystem으로 넣어 우리 경고 설정(-Werror)이 LLVM 헤더에 걸리지 않게 한다.
readonly LLVM_DEFINES=(-D__STDC_CONSTANT_MACROS -D__STDC_FORMAT_MACROS -D__STDC_LIMIT_MACROS)
case "$(uname -s)" in
    Linux)
        CXX="${CXX:-g++}"
        LLVM_CONFIG="${LLVM_CONFIG:-llvm-config-19}"
        command -v "$LLVM_CONFIG" >/dev/null || die "$LLVM_CONFIG not found (Debian: llvm-19-dev)"
        LLVM_FLAGS=(-isystem "$("$LLVM_CONFIG" --includedir)" "${LLVM_DEFINES[@]}")
        read -r -a LLVM_LIBS <<<"$("$LLVM_CONFIG" --ldflags) $("$LLVM_CONFIG" --link-static --libs bitreader core) $("$LLVM_CONFIG" --link-static --system-libs bitreader core)"
        ;;
    Darwin)
        CXX="${CXX:-$(xcrun --find clang++)}"
        # xcrun --find로 찾은 clang++는 SDK를 모르므로 직접 준다.
        PLATFORM_FLAGS=(-isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min="$VV_MACOS_MIN")
        LLVM_OUT="${VV_LLVM_WORK:-$(dirname "$ROOT")/llvm-air}/out"
        [ -f "$LLVM_OUT/LINK.txt" ] || die "$LLVM_OUT/LINK.txt missing (run converter/llvm/build-llvm.sh, WI-12.001b)"
        LLVM_FLAGS=(-isystem "$LLVM_OUT/include" "${LLVM_DEFINES[@]}")
        for lib in $(sed -n 's/^libraries=//p' "$LLVM_OUT/LINK.txt"); do
            LLVM_LIBS+=("$LLVM_OUT/lib/$lib")
        done
        read -r -a system_libs <<<"$(sed -n 's/^system=//p' "$LLVM_OUT/LINK.txt")"
        LLVM_LIBS+=(${system_libs[@]+"${system_libs[@]}"})
        ;;
    *) die "unsupported platform: $(uname -s)" ;;
esac
library_sources=("$CONVERTER_DIR"/src/*.cpp "$CONVERTER_DIR"/src/air/*.cpp "$CONVERTER_DIR"/src/ir/*.cpp
                 "$CONVERTER_DIR"/src/spirv/*.cpp)
# LLVM API를 쓰는 파일은 LLVM과 같게 RTTI 없이 컴파일한다. LLVM 기본 빌드(VM의 build-llvm.sh)는 RTTI가 없어
# RTTI를 켜면 LLVM 클래스의 typeinfo를 찾지 못해 링크가 실패한다(Debian LLVM은 RTTI가 있어 리눅스에서는 드러나지 않음).
readonly LLVM_USING_SOURCES=("$CONVERTER_DIR/src/air/AirReader.cpp")

# 라이브러리 오브젝트를 만들어 libvvair2spv.a로 묶는다. 인자: 출력 폴더, 컴파일 플래그...
build_library() {
    local out="$1"
    shift
    local objects=() src obj extra llvm_source
    mkdir -p "$out/obj"
    for src in "${library_sources[@]}"; do
        obj="$out/obj/$(basename "$src" .cpp).o"
        extra=()
        for llvm_source in "${LLVM_USING_SOURCES[@]}"; do
            [ "$src" = "$llvm_source" ] && extra=(-fno-rtti)
        done
        "$CXX" "$@" ${extra[@]+"${extra[@]}"} -c "$src" -o "$obj"
        objects+=("$obj")
    done
    ar rcs "$out/libvvair2spv.a" "${objects[@]}"
}

if [ "$bundle_lib" -eq 1 ]; then
    readonly LIB_DIR="$ROOT/build/converter-lib"
    rm -rf "$LIB_DIR"
    # 번들 산출물에 개인 경로가 남지 않게 소스 경로를 저장소 기준으로 바꾼다(scripts/build-bundle.sh가 검사).
    build_library "$LIB_DIR" -std=c++17 -Wall -Wextra -Werror -O2 -DNDEBUG -fvisibility=hidden \
        -ffile-prefix-map="$ROOT"=. -I "$CONVERTER_DIR/include" -I "$CONVERTER_DIR/src" \
        ${PLATFORM_FLAGS[@]+"${PLATFORM_FLAGS[@]}"} "${LLVM_FLAGS[@]}"
    printf '%s\n' "${LLVM_LIBS[@]}" > "$LIB_DIR/link-libs.txt"
    echo "converter: bundle library built in $LIB_DIR"
    exit 0
fi

if [ "$run_spirv_val" -eq 1 ]; then
    command -v spirv-val >/dev/null || die "spirv-val not found (Debian: sudo apt install spirv-tools). Use --no-spirv-val only where it is unavailable"
fi

readonly CXX_FLAGS=(-std=c++17 -Wall -Wextra -Werror -O1 -g -fno-omit-frame-pointer
                    -fsanitize=address,undefined -fno-sanitize-recover=undefined
                    -I "$CONVERTER_DIR/include" -I "$CONVERTER_DIR/src"
                    ${PLATFORM_FLAGS[@]+"${PLATFORM_FLAGS[@]}"} "${LLVM_FLAGS[@]}")
test_sources=("$CONVERTER_DIR"/tests/*.cpp)

rm -rf "$OUT_DIR"
mkdir -p "$SPV_DIR"
build_library "$OUT_DIR" "${CXX_FLAGS[@]}"

"$CXX" "${CXX_FLAGS[@]}" -I "$CONVERTER_DIR/tests" "${test_sources[@]}" "$OUT_DIR/libvvair2spv.a" \
    "${LLVM_LIBS[@]}" -o "$OUT_DIR/vvair2spv-tests"
# ASan 오류의 종료 코드를 97로 둔다. 무작위 입력 시험(FuzzTests)이 자식 프로세스의 ASan 오류를 변환 상태 코드(0~5)와 나눈다.
ASAN_OPTIONS="${ASAN_OPTIONS:+$ASAN_OPTIONS:}exitcode=97" "$OUT_DIR/vvair2spv-tests" "$SPV_DIR" "$CONVERTER_DIR/tests/fixtures"

spv_files=("$SPV_DIR"/*.spv)
[ -e "${spv_files[0]}" ] || die "tests wrote no SPIR-V files to validate"
if [ "$run_spirv_val" -eq 1 ]; then
    echo "spirv-val: $(spirv-val --version | head -1)"
    for spv in "${spv_files[@]}"; do
        spirv-val --target-env "$SPIRV_TARGET_ENV" "$spv"
        echo "spirv-val OK $(basename "$spv")"
    done
else
    echo "WARNING: spirv-val skipped by --no-spirv-val (${#spv_files[@]} files not validated)"
fi
echo "converter: build and tests passed"
