#!/bin/bash
# 다른 macOS 빌드의 VM에서 돌릴 회귀 묶음을 만든다 (WI-29.014, REQ-133, NFR-022). 개발 VM(컴파일러가 있는 macOS)에서 실행한다.
# 시험 VM에는 컴파일러가 없어 시험 도구, 기준 커널, 시험 셰이더 소스와 이 빌드의 인터페이스 덤프(비교 기준)를 함께 넣는다.
# 인터페이스 덤프는 Apple 프레임워크의 메타데이터라 저장소에는 넣지 않고 묶을 때마다 새로 만든다.
#
# 사용: tests/metal/regkit.sh [--no-build]   (--no-build: 이미 만든 build/metal-tools·build/metal-kernels를 그대로 씀)
# 산출물: build/regkit.tgz (호스트의 scripts/host/vv-new-build.sh가 씀)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$ROOT/build/regkit"
TOOLS=(mtlcount mtlcompute mtlsample mtlrender mtltexture mtlstate mtlblit mtlbuffer mtlmps mtlcarender mtlsurfaceseq
       mtlqueue mtllibcheck mtlheap mtlevent mtlgrid mtlreach mtlgraph mtlfeature mtlifacedump srclib MetalProbe.app)

case "${1:-}" in
    "") "$ROOT/tests/metal/build-tools.sh"; "$ROOT/tests/metal/kernels/build.sh" ;;
    --no-build) ;;
    *) echo "usage: $0 [--no-build]" >&2; exit 2 ;;
esac

rm -rf "$OUT" "$OUT.tgz"
# 시험 도구가 저장소 배치의 상대 경로로 파일을 찾으므로 같은 배치로 둔다.
mkdir -p "$OUT/build/metal-tools" "$OUT/build/metal-kernels" "$OUT/converter/tests/fixtures" "$OUT/tests/metal/kernels"
for tool in "${TOOLS[@]}"; do
    [ -e "$ROOT/build/metal-tools/$tool" ] || { echo "regkit: build/metal-tools/$tool not found (run without --no-build)" >&2; exit 1; }
    cp -R "$ROOT/build/metal-tools/$tool" "$OUT/build/metal-tools/"
done
cp "$ROOT"/build/metal-kernels/*.metallib "$OUT/build/metal-kernels/"
cp "$ROOT"/converter/tests/fixtures/*.metal "$OUT/converter/tests/fixtures/"
cp "$ROOT"/tests/metal/kernels/*.metal "$OUT/tests/metal/kernels/"
cp "$ROOT/tests/metal/regkit-run.sh" "$OUT/run.sh"
sw_vers -buildVersion > "$OUT/iface-base.build"
"$OUT/build/metal-tools/mtlifacedump" > "$OUT/iface-base.txt"
COPYFILE_DISABLE=1 tar -czf "$OUT.tgz" -C "$ROOT/build" regkit
echo "built $OUT.tgz (interface base $(cat "$OUT/iface-base.build"))"
