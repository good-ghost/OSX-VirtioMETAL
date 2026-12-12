#!/usr/bin/env bash
# 변환기가 쓰는 LLVM 라이브러리만 macOS VM에서 정적 빌드한다 (WI-12.001b, METAL-DESIGN §9-2, Q-20).
# 공식 macOS x86_64 바이너리가 없어(MA-26) 소스에서 필요한 부분만 빌드한다. 리눅스는 Debian llvm-19-dev(같은 19.1.7)를 쓴다.
#
# 사용: converter/llvm/build-llvm.sh
#   VV_LLVM_WORK  작업 폴더 (기본: 저장소 옆 llvm-air)
#     dl/llvm-19.1.7.src.tar.xz, cmake-19.1.7.src.tar.xz, third-party-19.1.7.src.tar.xz
#        GitHub llvm/llvm-project 릴리스 llvmorg-19.1.7. 이 스크립트는 내려받지 않고 아래 SHA256만 확인한다.
#        (2026-12-04 사용자 승인으로 받음, LLVM 릴리스 키 D574BD5D1D0E98895E3BF90044F2485E45D59042 서명 확인)
#   VV_CMAKE, VV_NINJA  cmake·ninja 경로 (기본: PATH, 없으면 mesa 작업 폴더의 tools/venv/bin, docs/VULKAN.md §3)
# 결과: <작업 폴더>/out/{include,lib,bin/llvm-config,LICENSE.TXT,LINK.txt}
#   LINK.txt: 링크할 라이브러리(의존 순서)와 시스템 라이브러리. converter/build.sh가 읽는다.
# 종료 코드 0 = 성공. 산출물에 개인 경로(사용자 이름·홈 경로·호스트 이름)가 남으면 실패한다.
set -euo pipefail

readonly ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# 배포 대상은 scripts/macos-target.sh 한 곳에 둔다(WI-28.005).
. "$ROOT/scripts/macos-target.sh"
readonly WORK="${VV_LLVM_WORK:-$(dirname "$ROOT")/llvm-air}"
readonly VERSION="19.1.7"
readonly SRC="$WORK/src"
readonly BUILD="$WORK/build"
readonly OUT="$WORK/out"
# 변환기가 직접 쓰는 구성 요소. 의존하는 라이브러리(Support, BinaryFormat 등)는 llvm-config가 알려 준다.
readonly COMPONENTS=(bitreader core)

die() { echo "build-llvm: $*" >&2; exit 1; }

# 이름, SHA256 (llvmorg-19.1.7 릴리스 자산)
readonly TARBALLS=(
    "llvm-$VERSION.src.tar.xz 96f833c6ad99a3e8e1d9aca5f439b8fd2c7efdcf83b664e0af1c0712c5315910 llvm"
    "cmake-$VERSION.src.tar.xz 11c5a28f90053b0c43d0dec3d0ad579347fc277199c005206b963c19aae514e3 cmake"
    "third-party-$VERSION.src.tar.xz b96deca1d3097c7ffd4ff2bb904a50bdd56bec7ed1413ffb0d1d01af87b72c12 third-party"
)

find_tool() {
    local name="$1" override="$2"
    if [ -n "$override" ]; then
        echo "$override"
    elif command -v "$name" >/dev/null; then
        command -v "$name"
    elif [ -x "$(dirname "$ROOT")/mesa-venus/tools/venv/bin/$name" ]; then
        echo "$(dirname "$ROOT")/mesa-venus/tools/venv/bin/$name"
    else
        die "$name not found (VV_CMAKE/VV_NINJA or docs/VULKAN.md §3 tools)"
    fi
}

[ "$(uname -s)" = "Darwin" ] || die "this script is for the macOS VM (Linux uses Debian llvm-19-dev)"
CMAKE="$(find_tool cmake "${VV_CMAKE:-}")"
NINJA="$(find_tool ninja "${VV_NINJA:-}")"

# 1) 내려받은 파일 확인과 풀기. 소스는 llvm/cmake/third-party를 나란히 둔다(LLVM의 CMake가 ../cmake, ../third-party를 찾음).
for entry in "${TARBALLS[@]}"; do
    read -r name sha dir <<<"$entry"
    [ -f "$WORK/dl/$name" ] || die "$WORK/dl/$name missing (download is approved separately, see header)"
    echo "$sha  $WORK/dl/$name" | shasum -a 256 -c - >/dev/null || die "SHA256 mismatch: $name"
done
rm -rf "$SRC"
mkdir -p "$SRC"
for entry in "${TARBALLS[@]}"; do
    read -r name sha dir <<<"$entry"
    mkdir -p "$SRC/$dir"
    tar -xJf "$WORK/dl/$name" -C "$SRC/$dir" --strip-components 1
done

# 2) 구성. 대상 아키텍처 백엔드·도구·시험·외부 의존(zlib, zstd, libxml2, terminfo)을 모두 끈다.
#    -ffile-prefix-map: 산출물(__FILE__ 문자열, 디버그 정보)에 작업 폴더 경로가 남지 않게 한다.
readonly PREFIX_MAP="-ffile-prefix-map=$WORK=llvm-air"
rm -rf "$BUILD"
"$CMAKE" -S "$SRC/llvm" -B "$BUILD" -G Ninja -DCMAKE_MAKE_PROGRAM="$NINJA" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES=x86_64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$VV_MACOS_MIN" \
    -DCMAKE_C_FLAGS="$PREFIX_MAP" -DCMAKE_CXX_FLAGS="$PREFIX_MAP" \
    -DLLVM_TARGETS_TO_BUILD="" \
    -DLLVM_ENABLE_PROJECTS="" \
    -DLLVM_ENABLE_ASSERTIONS=OFF \
    -DLLVM_ENABLE_ZLIB=OFF -DLLVM_ENABLE_ZSTD=OFF -DLLVM_ENABLE_LIBXML2=OFF \
    -DLLVM_ENABLE_TERMINFO=OFF -DLLVM_ENABLE_LIBEDIT=OFF -DLLVM_ENABLE_LIBPFM=OFF \
    -DLLVM_ENABLE_BINDINGS=OFF -DLLVM_ENABLE_OCAMLDOC=OFF \
    -DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_EXAMPLES=OFF -DLLVM_INCLUDE_BENCHMARKS=OFF -DLLVM_INCLUDE_DOCS=OFF \
    -DLLVM_BUILD_TOOLS=OFF

# 3) 필요한 라이브러리와 llvm-config만 빌드한다. 구성 요소 타깃을 빌드하면 의존 라이브러리도 함께 빌드된다.
#    llvm-config --libnames는 라이브러리 파일이 있어야 목록을 주므로 빌드 뒤에 부른다.
COMPONENT_TARGETS=(LLVMBitReader LLVMCore)
"$NINJA" -C "$BUILD" llvm-config "${COMPONENT_TARGETS[@]}"
libnames="$("$BUILD/bin/llvm-config" --libnames "${COMPONENTS[@]}")" || die "llvm-config --libnames failed"
read -r -a LIBRARIES <<<"$libnames"
[ "${#LIBRARIES[@]}" -gt 0 ] || die "llvm-config returned no libraries"

# 4) 결과 정리: 헤더(소스 + 생성 헤더), 정적 라이브러리, llvm-config, 라이선스.
rm -rf "$OUT"
mkdir -p "$OUT/include" "$OUT/lib" "$OUT/bin"
cp -R "$SRC/llvm/include/llvm" "$SRC/llvm/include/llvm-c" "$OUT/include/"
cp -R "$BUILD/include/llvm" "$OUT/include/"
for lib in "${LIBRARIES[@]}"; do
    cp "$BUILD/lib/$lib" "$OUT/lib/"
done
cp "$BUILD/bin/llvm-config" "$OUT/bin/"
# 라이선스: 링크하는 라이브러리는 모두 LLVM 자체 코드다(Apache-2.0 WITH LLVM-exception). third-party(benchmark, unittest)는
# 구성 단계에서만 쓰이고 링크되지 않으므로 그 라이선스는 넣지 않는다(METAL-DESIGN §7.1).
cp "$SRC/llvm/LICENSE.TXT" "$OUT/LICENSE.TXT"
# 링크 정보. 구성 요소를 지정해야 llvm-config가 빌드하지 않은 라이브러리를 찾지 않는다.
system_libs="$("$BUILD/bin/llvm-config" --system-libs "${COMPONENTS[@]}")" || die "llvm-config --system-libs failed"
{
    echo "libraries=${LIBRARIES[*]}"
    echo "system=$system_libs"
} > "$OUT/LINK.txt"

# 5) 산출물 검사: 개인 경로·이름이 없어야 한다.
personal_pattern="$(id -un)|/Users/[A-Za-z]|/home/[A-Za-z]|$(scutil --get LocalHostName 2>/dev/null || hostname -s)"
if grep -rlaE "$personal_pattern" "$OUT/lib" >/dev/null; then
    grep -rlaE "$personal_pattern" "$OUT/lib" >&2
    die "personal paths or names remain in the static libraries"
fi

echo "libraries: ${LIBRARIES[*]}"
du -sh "$OUT/lib" "$OUT/include" | sed "s#$WORK#<llvm-air>#"
echo "built LLVM $VERSION static libraries (${COMPONENTS[*]}) in $OUT"
