#!/bin/zsh
# vk_check와 vn_smoke를 빌드한다 (WI-8.003). mesa/build-tools.sh로 만든 로더·glslang을 쓴다.
# 사용법: mesa/tests/build-tests.sh   결과: <작업 폴더>/out/{vk_check,vn_smoke}
set -eu
readonly HERE=${0:A:h}
readonly WORK=${VV_MESA_WORK:-${HERE:h:h:h}/mesa-venus}
readonly VK="$WORK/vk"
readonly GEN="$WORK/build/shaders"
mkdir -p "$GEN" "$WORK/out"
for shader in "$HERE"/shaders/*; do
    name=${shader:t}
    "$VK/bin/glslangValidator" -V --quiet --vn ${name//./_} -o "$GEN/$name.h" "$shader"
done
flags=(-Wall -Wextra -Werror -O2 -mmacosx-version-min=15.0 -I "$VK/include" -I "$GEN")
clang "${flags[@]}" -L "$VK/lib" -lvulkan -Wl,-rpath,"$VK/lib" -o "$WORK/out/vk_check" "$HERE/vk_check.c"
clang "${flags[@]}" -o "$WORK/out/vn_smoke" "$HERE/vn_smoke.c"
print "built $WORK/out/vk_check"
