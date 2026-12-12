#!/bin/zsh
# 시험에 쓰는 Vulkan 로더, vulkaninfo, glslang을 소스에서 빌드한다 (WI-8.003).
# 소스와 cmake는 작업 폴더에 미리 있어야 하며 여기서 내려받지 않는다. 압축 파일의 SHA256을 확인한 뒤 푼다.
#
# 사용법: mesa/build-tools.sh
#   VV_MESA_WORK  작업 폴더 (기본: 저장소 옆의 mesa-venus)
#     dl/<저장소>-vulkan-sdk-1.4.363.0.tar.gz   KhronosGroup의 Vulkan-Headers, Vulkan-Loader, Vulkan-Tools, glslang
#     tools/venv/bin/cmake, ninja
# 결과: <작업 폴더>/vk/{bin,lib,include}
set -eu

readonly ROOT=${0:A:h:h}
# 배포 대상은 scripts/macos-target.sh 한 곳에 둔다(WI-28.005).
. "$ROOT/scripts/macos-target.sh"
readonly WORK=${VV_MESA_WORK:-${ROOT:h}/mesa-venus}
readonly TAG=vulkan-sdk-1.4.363.0
readonly PREFIX="$WORK/vk"
readonly SRC="$WORK/src/khronos"
readonly BUILD="$WORK/build/khronos"
typeset -A SHA256=(
    Vulkan-Headers 4a078be12bef21cfebc09d878b77a63cff9d68f899254a0b00d0e37ef73e7f7e
    Vulkan-Loader 941eff558fc74f248745fb7df367640cf89a8457f216dae498a74ae14b6ba6f7
    Vulkan-Tools 6cbeb83294434e636a0c78760f1a6dfe3e50c1bab0cffa154603ce73e70508f1
    glslang cda24ec765e6d2845d106b7caa593f34127195a88524cf87821ff0088fb6edec
)
export PATH="$WORK/tools/venv/bin:/usr/bin:/bin:/usr/sbin:/sbin"

mkdir -p "$SRC"
for repo in ${(k)SHA256}; do
    archive="$WORK/dl/$repo-$TAG.tar.gz"
    print "${SHA256[$repo]}  $archive" | shasum -a 256 -c - >/dev/null
    [[ -d $SRC/$repo-$TAG ]] || tar -xzf "$archive" -C "$SRC"
done

build() {  # build <저장소> <cmake 옵션...>
    local repo=$1; shift
    cmake -S "$SRC/$repo-$TAG" -B "$BUILD/$repo" -G Ninja -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX="$PREFIX" -DCMAKE_PREFIX_PATH="$PREFIX" -DCMAKE_OSX_DEPLOYMENT_TARGET=$VV_MACOS_MIN "$@" >/dev/null
    cmake --build "$BUILD/$repo" >/dev/null
    cmake --install "$BUILD/$repo" >/dev/null
    print "built $repo"
}
build Vulkan-Headers
build Vulkan-Loader -DBUILD_TESTS=OFF -DUPDATE_DEPS=OFF
build Vulkan-Tools -DBUILD_CUBE=OFF -DBUILD_ICD=OFF -DBUILD_TESTS=OFF -DUPDATE_DEPS=OFF
build glslang -DENABLE_OPT=OFF -DGLSLANG_TESTS=OFF -DENABLE_HLSL=OFF -DBUILD_SHARED_LIBS=OFF
