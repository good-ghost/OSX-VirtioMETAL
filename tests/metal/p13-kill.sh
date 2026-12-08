#!/bin/bash
# WI-13.002 AC-18: compute 작업 중 강제 종료 반복 (overlay, sudo 불필요, 설치한 번들로 시험).
#   1) 시작 상태: 커널 VVRenderStats가 contexts=0 zombies=0 stuck=0 blobs=0 mapped=0 window=0이어야 시작한다
#   2) 다른 Vulkan 프로세스: 시험 내내 vk_check compute를 반복해 실패 수를 센다
#   3) 회차마다 mtlcompute --random(무작위 크기 부하)을 띄우고 1~4초 뒤 kill -9, 2초 기다린 뒤 zombies·stuck을 본다
#   4) 끝 상태: vk_check를 멈추고 자원이 시작 값인지, 모드 전환 2회(화면), 새 Metal 프로세스(mtlcompute 1회)가 정상인지 본다
# 사용: tests/metal/p13-kill.sh [회차 수, 기본 50]
# 결과: ~/Documents/p13-kill-<시각>.txt. 종료 코드 0 = 모두 통과.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
readonly ROUNDS="${1:-50}"
readonly OUT="$HOME/Documents/p13-kill-$(date +%Y%m%d-%H%M).txt"
readonly MESA="$HOME/Projects/mesa-venus"
readonly TOOLS="$ROOT/build/metal-tools"
# 강제 종료 뒤 커널이 컨텍스트를 회수할 시간(호스트 응답 대기 3초 미만이면 zombie가 아님, VENUS-DESIGN)
readonly SETTLE_SECONDS=2
readonly FINAL_SETTLE_SECONDS=5
readonly MAX_RUN_SECONDS=4
readonly MODE_SWITCHES=2
readonly MODE_INTERVAL_MS=1500
readonly RANDOM_CASES=100000

stats() { ioreg -l -w0 | grep -o '"VVRenderStats" = "[^"]*"' | head -1 | sed -E 's/.*= "(.*)"/\1/'; }
field() { sed -E "s/.*(^| )$1=([0-9]+).*/\2/" <<<"$2"; }
clean() { local s="$1"; for f in contexts zombies stuck blobs mapped; do [ "$(field "$f" "$s")" = 0 ] || return 1; done; [[ "$s" == *"window=0/"* ]]; }

failures=0
fail() { echo "FAIL $*"; failures=$((failures + 1)); }

{
    echo "## 시작 $(date '+%H:%M:%S') rounds=$ROUNDS"
    start="$(stats)"
    echo "start: $start"
    if ! clean "$start"; then
        echo "시작 상태가 깨끗하지 않습니다(장치 reset 또는 재부팅 뒤 다시 실행)"
        exit 2
    fi

    vk_log="$(mktemp)"
    flag="$(mktemp)"
    (
        while [ -f "$flag" ]; do
            VK_DRIVER_FILES="$MESA/out/release/virtio_icd.json" DYLD_LIBRARY_PATH="$MESA/vk/lib" \
                "$MESA/out/vk_check" compute >/dev/null 2>&1
            echo "$?" >>"$vk_log"
        done
    ) &
    vk_loop=$!

    for round in $(seq "$ROUNDS"); do
        VVMETAL_ENABLE=1 "$TOOLS/mtlcompute" "$ROOT" --random "$RANDOM_CASES" "$round" >/dev/null 2>&1 &
        pid=$!
        run_ms=$((1000 + RANDOM % ((MAX_RUN_SECONDS - 1) * 1000)))
        sleep "$(printf '%d.%03d' $((run_ms / 1000)) $((run_ms % 1000)))"
        if ! kill -0 "$pid" 2>/dev/null; then
            fail "round $round: mtlcompute ended before kill"
        fi
        kill -9 "$pid" 2>/dev/null
        wait "$pid" 2>/dev/null
        sleep "$SETTLE_SECONDS"
        s="$(stats)"
        echo "round $round after ${run_ms}ms: $s"
        [ "$(field zombies "$s")" = 0 ] || fail "round $round: zombies"
        [ "$(field stuck "$s")" = 0 ] || fail "round $round: stuck"
    done

    rm -f "$flag"
    wait "$vk_loop"
    vk_runs=$(wc -l <"$vk_log" | tr -d ' ')
    vk_failed=$(grep -cv '^0$' "$vk_log")
    rm -f "$vk_log"
    echo "vk_check compute during the test: runs=$vk_runs failed=$vk_failed"
    [ "$vk_runs" -gt 0 ] && [ "$vk_failed" = 0 ] || fail "vk_check compute"

    sleep "$FINAL_SETTLE_SECONDS"
    end="$(stats)"
    echo "end: $end"
    clean "$end" || fail "resources did not return to the start values"

    [ -x "$ROOT/build/mode-cycle" ] || swiftc -O -o "$ROOT/build/mode-cycle" "$ROOT/scripts/mode-cycle.swift"
    "$ROOT/build/mode-cycle" "$MODE_SWITCHES" "$MODE_INTERVAL_MS" | tail -2
    [ "${PIPESTATUS[0]}" = 0 ] || fail "mode switch"
    pgrep -x WindowServer >/dev/null || fail "WindowServer not running"

    VVMETAL_ENABLE=1 "$TOOLS/mtlcompute" "$ROOT" | grep -E 'checks='
    [ "${PIPESTATUS[0]}" = 0 ] || fail "new Metal process"
    ls /Library/Logs/DiagnosticReports/*.panic 2>/dev/null | wc -l | xargs echo "panic reports:"
    echo "## 끝 $(date '+%H:%M:%S') failures=$failures"
    [ "$failures" = 0 ]
} 2>&1 | sed -e "s#$HOME#~#g" -e "s#/Users/[A-Za-z0-9._-]*#~#g" | tee "$OUT"
status=${PIPESTATUS[0]}
echo "saved $OUT"
exit "$status"
