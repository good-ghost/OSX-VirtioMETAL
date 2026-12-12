#!/bin/zsh
# Mesa Venus(게스트 Vulkan 드라이버)를 macOS용으로 빌드한다 (WI-8.002, VENUS-DESIGN §6.1).
# 저장소에는 패치와 백엔드 소스만 둔다(Q-16). Mesa 소스와 도구는 작업 폴더에 미리 있어야 하며 여기서 내려받지 않는다.
#
# 사용법: mesa/build.sh [release|debug]
#   VV_MESA_WORK   작업 폴더 (기본: 저장소 옆의 mesa-venus)
#     dl/mesa-26.2.8.tar.xz   Mesa 소스
#     tools/venv/bin          meson, ninja, Python 3.10 이상(Mako, PyYAML, packaging)
# 결과: <작업 폴더>/out/<설정>/libvulkan_virtio.dylib, virtio_icd.json
set -eu

readonly ROOT=${0:A:h:h}
# 배포 대상은 scripts/macos-target.sh 한 곳에 둔다(WI-28.005).
. "$ROOT/scripts/macos-target.sh"
# meson이 부르는 컴파일러·링커가 읽는다(Mesa의 meson 구성에는 따로 넣지 않음).
export MACOSX_DEPLOYMENT_TARGET=$VV_MACOS_MIN
readonly CONFIG=${1:-release}
readonly WORK=${VV_MESA_WORK:-${ROOT:h}/mesa-venus}
readonly VERSION=26.2.8
readonly SHA256=58878dbad3a4bf7ec29639f5db8e2905631a52169729282a2f2614adf3cecbcf
readonly TARBALL="$WORK/dl/mesa-$VERSION.tar.xz"
readonly SRC="$WORK/src/vvideo"
readonly BUILD="$WORK/build/vvideo-$CONFIG"
readonly OUT="$WORK/out/$CONFIG"
readonly VULKAN_DIR="$SRC/src/virtio/vulkan"

[[ $CONFIG == (release|debug) ]] || { print -u2 "usage: mesa/build.sh [release|debug]"; exit 2; }
[[ -f $TARBALL ]] || { print -u2 "Mesa 소스가 없다: $TARBALL"; exit 1; }
[[ -x $WORK/tools/venv/bin/meson ]] || { print -u2 "빌드 도구가 없다: $WORK/tools/venv/bin/meson"; exit 1; }
export PATH="$WORK/tools/venv/bin:/usr/bin:/bin:/usr/sbin:/sbin"

# 패치가 바뀌었을 때만 소스를 새로 푼다. 백엔드 소스는 같으면 건드리지 않는다(다시 컴파일하지 않게).
stamp=$(cat "$ROOT"/mesa/patches/*.patch | shasum -a 256 | cut -d' ' -f1)
if [[ ! -f $SRC/.vvideo-stamp || $(<$SRC/.vvideo-stamp) != $stamp ]]; then
    print "$SHA256  $TARBALL" | shasum -a 256 -c - >/dev/null
    rm -rf "$SRC"
    mkdir -p "$SRC"
    tar -xJf "$TARBALL" -C "$SRC" --strip-components 1
    for patch in "$ROOT"/mesa/patches/*.patch; do
        patch -d "$SRC" -p1 --batch --forward < "$patch"
    done
    print -r -- "$stamp" > "$SRC/.vvideo-stamp"
fi
install_if_changed() { cmp -s "$1" "$2" || cp "$1" "$2"; }
install_if_changed "$ROOT/mesa/src/vn_renderer_vvideo.c" "$VULKAN_DIR/vn_renderer_vvideo.c"
install_if_changed "$ROOT/kext/include/vv/RenderApi.h" "$VULKAN_DIR/vv_render_api.h"

if [[ ! -f $BUILD/build.ninja ]]; then
    meson setup "$BUILD" "$SRC" -Dvulkan-drivers=virtio -Dgallium-drivers= -Dopengl=false -Dglx=disabled \
        -Degl=disabled -Dgbm=disabled -Dplatforms= -Dllvm=disabled -Dzstd=disabled -Dshader-cache=disabled \
        -Dbuildtype="$CONFIG" --wrap-mode=nodownload
fi
ninja -C "$BUILD"

# dynamic_lookup은 실제로 빠진 심볼도 링크 때 숨긴다. 약하지 않은 미해결 심볼이 있으면 로드할 수 없다.
readonly LIB="$BUILD/src/virtio/vulkan/libvulkan_virtio.dylib"
missing=$(nm -mu "$LIB" | grep "dynamically looked up" | grep -v weak || true)
if [[ -n $missing ]]; then
    print -u2 "미해결 심볼:\n$missing"
    exit 1
fi

mkdir -p "$OUT"
cp "$LIB" "$OUT/"
# 로더는 상대 경로를 JSON이 있는 폴더 기준으로 찾는다.
sed -E 's#("library_path": ")[^"]*/#\1./#' "$BUILD"/src/virtio/vulkan/virtio_devenv_icd.*.json > "$OUT/virtio_icd.json"
python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$OUT/virtio_icd.json"
print "built $OUT/libvulkan_virtio.dylib"
