#!/bin/zsh
# WindowServer 성능 기준 측정 (WI-26.003). WI-26.004·005·011의 전후 비교에 같은 절차를 쓴다.
#
# 전제: WindowServer 켬 조건으로 부팅했고, 문 파일 /private/var/tmp/vvmetal-measure가 부팅 전에 있었다(WindowServer는
# 장치를 처음 만들 때 측정 여부를 정한다). VM의 GUI 터미널에서 사용자가 실행한다(창 이동 구간은 사용자가 창을 움직인다).
#
# 사용: tests/metal/perf-ws.sh [all|idle|move|modes]   (기본 all)
#   idle  : 60초 동안 화면을 건드리지 않는다. CPU(scripts/measure-cpu.sh)와 번들 timing을 남긴다
#   move  : 30초 동안 창 하나를 계속 끌어 움직인다
#   modes : build/mode-cycle 10 1500(모드 전환 10회)
# 결과는 화면과 ~/Documents/perf-ws-<시각>.txt에 남는다.
# 종료 코드: 0 = 측정함, 1 = 전제가 맞지 않음.
set -u
readonly ROOT=${0:A:h:h:h}
readonly GATE=/private/var/tmp/vvmetal-measure
readonly IDLE_SECONDS=60
readonly MOVE_SECONDS=30
readonly MODE_SWITCHES=10
readonly MODE_INTERVAL_MS=1500
# 마지막 주기 요약(10초 간격)이 기록되기를 기다리는 시간
readonly LOG_SETTLE_SECONDS=12
readonly PHASE=${1:-all}
readonly OUT=~/Documents/perf-ws-$(date '+%Y%m%d-%H%M%S').txt

[[ -e $GATE ]] || { print "측정 문 파일이 없습니다: sudo touch $GATE 뒤 재부팅하세요" >&2; exit 1; }
"/Library/Application Support/VirtioVGA/metal-ws.sh" status --keys 2>/dev/null | grep -q '^current=on$' \
    || { print "이번 부팅이 WindowServer 켬 조건이 아닙니다" >&2; exit 1; }

now() { date '+%Y-%m-%d %H:%M:%S'; }

report() {
    local label=$1 start=$2
    sleep $LOG_SETTLE_SECONDS
    local end=$(now)
    print "== $label $start ~ $end"
    "$ROOT/scripts/metal-timing.py" --start "$start" --end "$end" --process WindowServer
}

run_phase() {
    local start
    case $1 in
        idle)
            print "== idle: ${IDLE_SECONDS}초 동안 화면을 건드리지 마세요"
            start=$(now)
            "$ROOT/scripts/measure-cpu.sh" perf-ws-idle $IDLE_SECONDS
            report idle "$start" ;;
        move)
            print "== move: 지금부터 ${MOVE_SECONDS}초 동안 창 하나를 계속 끌어 움직여 주세요"
            start=$(now)
            sleep $MOVE_SECONDS
            print "== move: 멈추셔도 됩니다"
            report move "$start" ;;
        modes)
            print "== modes: 모드 전환 ${MODE_SWITCHES}회(화면을 건드리지 마세요)"
            start=$(now)
            "$ROOT/build/mode-cycle" $MODE_SWITCHES $MODE_INTERVAL_MS | tail -2
            report modes "$start" ;;
        *) print "사용: perf-ws.sh [all|idle|move|modes]" >&2; return 1 ;;
    esac
}

{
    print "perf-ws $(now) $(sysctl -n kern.bootargs)"
    if [[ $PHASE == all ]]; then
        run_phase idle && run_phase move && run_phase modes
    else
        run_phase $PHASE
    fi
} 2>&1 | tee "$OUT"
print "결과: $OUT"
