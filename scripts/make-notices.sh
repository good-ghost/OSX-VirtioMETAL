#!/bin/zsh
# 배포물에 넣을 고지 모음 build/THIRD-PARTY-NOTICES.txt를 만든다 (라이선스 점검, 2026-12-08).
# 번들(build-bundle.sh), 설정 패널(prefpane/build.sh), 패키지(packaging/build-pkg.sh)가 부른다.
# Mesa Venus 빌드(mesa/build.sh release)와 LLVM 소스(converter/llvm/build-llvm.sh)가 있어야 한다. 없으면 실패한다:
# 고지 없이 배포물을 만들지 않기 위해서다.
set -eu
readonly ROOT=${0:A:h:h}
readonly MESA_WORK="${VV_MESA_WORK:-${ROOT:h}/mesa-venus}"
readonly LLVM_WORK="${VV_LLVM_WORK:-${ROOT:h}/llvm-air}"
readonly OUT="$ROOT/build/THIRD-PARTY-NOTICES.txt"

mkdir -p "${OUT:h}"
python3 "$ROOT/scripts/third-party-notices.py" \
    --project-license "$ROOT/LICENSE" \
    --mesa-src "$MESA_WORK/src/vvideo" \
    --mesa-build "$MESA_WORK/build/vvideo-release" \
    --ninja "$MESA_WORK/tools/venv/bin/ninja" \
    --llvm-src "$LLVM_WORK/src/llvm" \
    --out "$OUT"
# 빌드한 사람의 홈 경로가 들어가면 안 된다(배포물 검사와 같은 기준)
if grep -qF "$HOME" "$OUT"; then
    print -u2 "make-notices: $OUT 에 홈 폴더 경로가 있습니다"
    exit 1
fi
