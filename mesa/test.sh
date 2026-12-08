#!/bin/zsh
# 백엔드 단위 시험 (WI-8.002). mesa/build.sh debug로 만든 Mesa 객체와 링크해, 커널 호출을 흉내 낸 채로 돌린다.
# 사용법: mesa/test.sh [address|thread]   (sanitizer, 기본 address)
set -eu
readonly ROOT=${0:A:h:h}
readonly SANITIZER=${1:-address}
readonly WORK=${VV_MESA_WORK:-${ROOT:h}/mesa-venus}
readonly BUILD="$WORK/build/vvideo-debug"
readonly BIN="$WORK/build/vvideo_test-$SANITIZER"
case $SANITIZER in
    address) readonly FLAGS=(-fsanitize=address,undefined) ;;
    thread) readonly FLAGS=(-fsanitize=thread) ;;
    *) print -u2 "usage: mesa/test.sh [address|thread]"; exit 2 ;;
esac
"$ROOT/mesa/build.sh" debug > "$WORK/build/vvideo-debug.log"

# Mesa가 백엔드를 컴파일할 때 쓴 포함 경로와 매크로를 그대로 쓴다.
compile=("${(@f)$(python3 - "$BUILD/compile_commands.json" <<'PY'
import json, shlex, sys
for entry in json.load(open(sys.argv[1])):
    if entry['file'].endswith('vn_renderer_vvideo.c'):
        for arg in shlex.split(entry['command']):
            if arg.startswith(('-I', '-D', '-std')):
                print(arg)
        break
PY
)}")
cd "$BUILD"
objects=(src/virtio/vulkan/libvulkan_virtio.dylib.p/*.o)
objects=(${objects:#*vn_renderer_vvideo*})
archives=(${(f)"$(find src -name '*.a')"})
clang "${compile[@]}" "${FLAGS[@]}" -g -O1 -Wall -Wno-unused-function -Wno-macro-redefined -I "$ROOT/mesa/src" \
    -I "$WORK/src/vvideo/src/virtio/vulkan" -c "$ROOT/mesa/tests/vvideo_test.c" -o "$BIN.o"
clang++ "${FLAGS[@]}" "$BIN.o" "${objects[@]}" "${archives[@]}" -framework IOKit -framework CoreFoundation -lexpat -lz \
    -Wl,-undefined,dynamic_lookup -Wl,-dead_strip -Wl,-w -o "$BIN"
"$BIN"
