#!/bin/zsh
# 허용 앱 성능 기준 측정 (WI-26.003). WI-26.004·005의 전후 비교에 같은 절차를 쓴다.
#
# 사용: tests/metal/perf-apps.sh [반복 수, 기본 3]
#   도구마다 측정을 끈 실행과 켠 실행(VVMETAL_MEASURE=1)을 번갈아 반복 수만큼 돌려 실행 시간(초)을 남기고,
#   측정을 켠 실행들의 timing 요약(scripts/metal-timing.py)을 도구별로 보여 준다.
# 종료 코드: 0 = 모든 도구가 실패 0으로 끝남, 1 = 아님.
set -u
zmodload zsh/datetime  # EPOCHREALTIME
readonly ROOT=${0:A:h:h:h}
readonly TOOLS_DIR="$ROOT/build/metal-tools"
readonly ROUNDS=${1:-3}
# 측정 대상 도구와 인자. 렌더(mtlrender), QuartzCore 렌더(mtlcarender), compute(mtlcompute)
readonly -a TOOLS=(mtlrender mtlcarender mtlcompute)
# 마지막 timing 줄(exit)이 통합 로그에 기록되기를 기다리는 시간
readonly LOG_SETTLE_SECONDS=2

export VVMETAL_ENABLE=1
failed=0

run_tool() {
    local tool=$1
    if [[ $tool == mtlcompute ]]; then
        "$TOOLS_DIR/$tool" "$ROOT"
    else
        "$TOOLS_DIR/$tool"
    fi
}

for tool in $TOOLS; do
    start=$(date '+%Y-%m-%d %H:%M:%S')
    for round in $(seq 1 $ROUNDS); do
        for measure in 0 1; do
            began=$EPOCHREALTIME

            result=$(VVMETAL_MEASURE=$measure run_tool $tool 2>&1 | tail -1)
            elapsed=$(( EPOCHREALTIME - began ))
            printf '%s round %d measure=%d %.2fs: %s\n' $tool $round $measure $elapsed "$result"
            [[ $result == *"failures=0"* || $result == *"different=0"* ]] || failed=1
        done
    done
    sleep $LOG_SETTLE_SECONDS
    end=$(date '+%Y-%m-%d %H:%M:%S')
    "$ROOT/scripts/metal-timing.py" --start "$start" --end "$end" --process $tool
done
exit $failed
