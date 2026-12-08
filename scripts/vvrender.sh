#!/bin/zsh
# vvrender(Venus 사용자 공간 인터페이스 시험 도구, WI-7.007)를 build/에 만들고 실행한다. 사용법: tools/vvrender.c 머리말
set -eu
readonly ROOT=${0:A:h:h}
readonly SRC="$ROOT/tools/vvrender.c"
readonly BIN="$ROOT/build/vvrender"
if [[ ! -x "$BIN" || "$SRC" -nt "$BIN" || "$ROOT/kext/include/vv/RenderApi.h" -nt "$BIN" ]]; then
    mkdir -p "${BIN:h}"
    clang -Wall -Wextra -Werror -O2 -msse4.1 -I "$ROOT/kext/include" -framework IOKit -framework CoreFoundation -o "$BIN" "$SRC"
fi
exec "$BIN" "$@"
