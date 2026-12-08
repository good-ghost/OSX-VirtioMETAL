#!/bin/bash
# P11 번들 설치·제거 시험용 상태 수집 (WI-11.001, sudo 불필요). 설치 전·후·제거 뒤에 돌려 diff로 비교한다.
# 사용: tests/metal/p11-bundle-state.sh [이름표]
# 전제: tests/metal/build-tools.sh로 build/metal-tools/mtlcount를 빌드함.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
MTLCOUNT="$ROOT/build/metal-tools/mtlcount"

echo "===== ${1:-state}"
/usr/sbin/sysctl -n kern.bootargs
"$ROOT/scripts/metal-bundle.sh" status
ls -d "/Library/Application Support/VirtioMetal" 2>/dev/null || echo "== 보관 폴더 없음"
echo "== Metal 장치(허용 안 함 / 허용)"
env -u VVMETAL_ENABLE "$MTLCOUNT"
VVMETAL_ENABLE=1 "$MTLCOUNT"
echo "== WindowServer, loginwindow"
pgrep -x WindowServer >/dev/null && echo "WindowServer running" || echo "WindowServer NOT running"
pgrep -x loginwindow >/dev/null && echo "loginwindow running" || echo "loginwindow NOT running"
# 파일 이름에 호스트 이름이 들어가므로(shutdown_stall_*) 가린다.
echo "== 최근 1시간 충돌 보고서(이름만)"
find /Library/Logs/DiagnosticReports "$HOME/Library/Logs/DiagnosticReports" -mmin -60 -type f 2>/dev/null \
    | sed -E -e 's#.*/##' -e "s#$(scutil --get LocalHostName)#<host>#g" | sort || true
