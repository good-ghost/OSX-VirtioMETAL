#!/bin/bash
# 회귀 묶음(regkit.sh가 만듦)을 시험 VM에서 돌린다 (WI-29.014). 묶음 안의 run.sh이며 보통 호스트의
# scripts/host/vv-new-build.sh가 부른다. 시스템 설정을 바꾸지 않는다(--app만 sudo로 허용 목록에 시험 앱을 잠깐 더했다 뺌).
#
# 사용: run.sh [--assume-build <빌드>] [--app]
#   --assume-build  목록에 없는 새 빌드를 시험할 때. 디버그 번들에 이 빌드로 보이게 한다(VVMETAL_TEST_OS_BUILD). release 번들은 무시
#   --app           허용 목록으로 연 앱 시험(MetalProbe.app)도 한다. 암호 없는 sudo가 필요하다
# 결과: out/ (info.txt, iface.txt, air/*.bc, regress.txt, logs/)
# 종료 코드: 0 = 끝까지 실행됨(시험 실패는 regress.txt에 남고 호스트가 판단), 1 = 장치가 없어 인터페이스 덤프만 함, 2 = 사용법 오류.
set -uo pipefail
cd "$(dirname "$0")" || exit 2

readonly TOOLS=build/metal-tools FIXTURES=converter/tests/fixtures
readonly TEST_TIMEOUT=600          # 초. 시험 하나가 멈춰도 나머지를 진행한다
readonly APP_ID=local.virtiovga.metalprobe
readonly APP_RESULT=/private/var/tmp/vvmetal-appprobe.txt
readonly APPS_SCRIPT="/Library/Application Support/VirtioVGA/metal-apps.sh"
readonly REPORTS=/Library/Logs/DiagnosticReports

app_test=0
while [ $# -gt 0 ]; do
    case $1 in
        --assume-build) export VVMETAL_TEST_OS_BUILD="${2:?--assume-build needs a build number}"; shift 2 ;;
        --app) app_test=1; shift ;;
        *) echo "usage: run.sh [--assume-build <build>] [--app]" >&2; exit 2 ;;
    esac
done

rm -rf out; mkdir -p out/air out/logs
crash_count() { find "$REPORTS" "$HOME$REPORTS" -name "*.ips" 2>/dev/null | wc -l | tr -d ' '; }
limited() { perl -e 'alarm shift; exec @ARGV or die "exec: $!"' "$TEST_TIMEOUT" "$@"; }

# 시험 하나를 돌려 "<이름> | rc=<종료 코드> | <초>s | <결과 줄>"을 적는다.
run() {
    local name=$1 start rc; shift
    start=$(date +%s)
    limited "$@" > "out/logs/$name.txt" 2>&1; rc=$?
    echo "$name | rc=$rc | $(( $(date +%s) - start ))s | $(grep -oE '(devices|checks|failures|scenes|different)=[0-9]+( (failures|different)=[0-9]+)?' "out/logs/$name.txt" | tail -1)" | tee -a out/regress.txt
}

run_regression() {
    run mtlcount $TOOLS/mtlcount
    run mtlcompute $TOOLS/mtlcompute . 3
    run mtlcompute-random $TOOLS/mtlcompute . --random 200
    run mtlsample $TOOLS/mtlsample .
    run mtlrender $TOOLS/mtlrender
    run mtltexture $TOOLS/mtltexture
    run mtlstate $TOOLS/mtlstate
    run mtlblit $TOOLS/mtlblit
    run mtlbuffer $TOOLS/mtlbuffer
    run mtlmps $TOOLS/mtlmps
    run mtlcarender $TOOLS/mtlcarender
    run mtlsurfaceseq $TOOLS/mtlsurfaceseq
    run mtlqueue $TOOLS/mtlqueue basic
    run mtllibcheck $TOOLS/mtllibcheck --self-test build/metal-kernels/reference.metallib
    run mtlheap $TOOLS/mtlheap
    run mtlevent $TOOLS/mtlevent
    run mtlgrid $TOOLS/mtlgrid $FIXTURES/grid.metal
    run mtlreach $TOOLS/mtlreach $FIXTURES/pointer.metal
    run mtlgraph $TOOLS/mtlgraph
    run mtlfeature $TOOLS/mtlfeature .
}

# 이 저장소의 시험 셰이더만 이 빌드의 런타임 컴파일러로 컴파일해 AIR를 꺼낸다(Apple 셰이더는 꺼내지 않음, NFR-020).
# unsupported.metal은 변환기가 거절해야 하는 시험이고, linked_*.metal은 visible 함수를 이어야 변환되므로(mtlreach가 시험) 뺀다.
dump_air() {
    local file name folder bc
    for file in $FIXTURES/*.metal tests/metal/kernels/*.metal; do
        name=$(basename "$file" .metal)
        case $name in unsupported|linked_*) continue ;; esac
        folder=out/air/$name.d; mkdir -p "$folder"
        SRCLIB_DUMP_DIR=$folder limited $TOOLS/srclib "$file" > "out/logs/srclib-$name.txt" 2>&1 || echo "srclib $name failed"
        for bc in "$folder"/*.bc; do
            # srclib은 <함수>.source.bc로 쓴다. converter/tools/air-convert.cpp가 첫 마침표 앞을 함수 이름으로 읽으므로 순서를 지킨다.
            [ -e "$bc" ] && mv "$bc" "out/air/$(basename "$bc" .source.bc).$name.bc"
        done
        rmdir "$folder"
    done
    echo "air | rc=0 | 0s | functions=$(find out/air -name '*.bc' | wc -l | tr -d ' ')" | tee -a out/regress.txt
}

# 허용 목록으로 연 앱은 환경 변수 없이 장치를 봐야 한다. 이 시험이 더한 항목만 다시 뺀다.
run_app() {
    local added=0
    if ! "$APPS_SCRIPT" list 2>/dev/null | grep -q "$APP_ID"; then
        sudo -n "$APPS_SCRIPT" add "$APP_ID" > out/logs/app.txt 2>&1 || { echo "app | rc=1 | 0s | allow list not changed" | tee -a out/regress.txt; return; }
        added=1
    fi
    rm -f "$APP_RESULT"
    limited env -u VVMETAL_ENABLE open -W "$TOOLS/MetalProbe.app" >> out/logs/app.txt 2>&1
    local rc=$?
    # 앱이 아주 빨리 끝나면 open -W가 기다리기를 시작하지 못하고 1로 끝난다(26.7.4에서 6번 중 2번, WI-30.012).
    # 결과 파일은 위에서 지웠으므로, 파일이 새로 생겼으면 앱은 끝까지 돈 것이다.
    if [ $rc != 0 ] && [ -s "$APP_RESULT" ] && grep -q 'initial call to kevent() failed' out/logs/app.txt; then
        echo "open -W가 앱 종료를 놓침(결과 파일은 새로 생김): rc=$rc → 0" >> out/logs/app.txt
        rc=0
    fi
    echo "app | rc=$rc | 0s | $(cat "$APP_RESULT" 2>/dev/null)" | tee -a out/regress.txt
    [ $added = 1 ] && sudo -n "$APPS_SCRIPT" remove "$APP_ID" >> out/logs/app.txt 2>&1
}

{
    echo "build=$(sw_vers -buildVersion)"
    echo "version=$(sw_vers -productVersion)"
    echo "assume_build=${VVMETAL_TEST_OS_BUILD:-}"
    echo "bundle=$(shasum /Library/GPUBundles/VirtioMetal.bundle/Contents/MacOS/VirtioMetal 2>/dev/null | cut -c1-12)"
    echo "windowserver_metal=$("/Library/Application Support/VirtioVGA/metal-ws.sh" status --keys 2>/dev/null | grep '^current' | cut -d= -f2)"
} | tee out/info.txt

# 인터페이스 덤프는 드라이버 없이도 되므로 먼저 한다.
$TOOLS/mtlifacedump > out/iface.txt; echo "iface: $(wc -l < out/iface.txt | tr -d ' ') lines"

export VVMETAL_ENABLE=1
if ! $TOOLS/mtlcount 2>/dev/null | grep -q 'devices=1'; then
    echo "no Metal device: interface dump only (new build: install the debug bundle and use --assume-build)" | tee -a out/info.txt
    exit 1
fi
dump_air
crashes=$(crash_count)
caffeinate -u -d & awake=$!     # 디스플레이가 잠들면 표면·장면 시험이 멈출 수 있다
trap 'kill $awake 2>/dev/null' EXIT
run_regression
[ $app_test = 1 ] && run_app
sleep 5                          # 충돌 보고서는 조금 늦게 쓰인다
echo "new_crash_reports=$(( $(crash_count) - crashes ))" | tee -a out/info.txt
exit 0
