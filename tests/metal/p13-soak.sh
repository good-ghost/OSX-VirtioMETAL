#!/bin/bash
# WI-13.003 장시간 안정성(NFR-016의 Metal 판): Metal 부하를 정한 시간 동안 반복하며 오류·자원 누수·패닉이 없는지 본다
# (overlay, sudo 불필요, 설치한 번들로 시험).
#   부하 A: 한 프로세스가 무작위 사례를 오래 처리한다(mtlcompute --random). 프로세스 안 누수를 보려고 RSS를 분마다 남긴다.
#           끝나면 다음 씨앗으로 다시 띄운다.
#   부하 B: 새 프로세스를 반복한다(mtlcompute 기본 검사, mtlbench). 프로세스마다 생성·해제가 쌓이는지 본다.
#   분마다: 커널 VVRenderStats, 번들 VVMetalStats, 게스트 여유 메모리, 부하 A의 RSS.
#   끝: 두 부하가 지금 프로세스를 마치기를 기다린 뒤 자원이 시작 값인지, 새 패닉 보고서가 없는지, vk_check, 모드 전환 2회.
# 판정: 부하 프로세스가 모두 0으로 끝나고(FAIL 없음), 끝 자원이 시작 값이고, 새 패닉이 없으면 통과. RSS·여유 메모리 추이는
#       기록해서 사람이 본다(GC·캐시로 흔들리므로 자동 판정하지 않음).
# 사용: tests/metal/p13-soak.sh [분, 기본 60]
# 결과: ~/Documents/p13-soak-<시각>.txt. 종료 코드 0 = 통과.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
readonly MINUTES="${1:-60}"
readonly OUT="$HOME/Documents/p13-soak-$(date +%Y%m%d-%H%M).txt"
readonly MESA="$HOME/Projects/mesa-venus"
readonly TOOLS="$ROOT/build/metal-tools"
readonly SAMPLE_SECONDS=60
# 부하 A 한 프로세스의 무작위 사례 수. 사례 하나가 약 0.25초라 프로세스 하나가 10분 남짓 돈다(WI-13.003 측정).
readonly RANDOM_CASES_PER_PROCESS="${SOAK_RANDOM_CASES:-2000}"  # 시범 실행 때만 줄인다
readonly BENCH_ITERATIONS=5
readonly FINAL_SETTLE_SECONDS=5
readonly MODE_SWITCHES=2
readonly MODE_INTERVAL_MS=1500
readonly WAKE_SECONDS=3

stats() { ioreg -l -w0 | grep -o '"VVRenderStats" = "[^"]*"' | head -1 | sed -E 's/.*= "(.*)"/\1/'; }
metal_stats() { ioreg -l -w0 | grep -o '"VVMetalStats" = "[^"]*"' | head -1 | sed -E 's/.*= "(.*)"/\1/'; }
field() { sed -E "s/.*(^| )$1=([0-9]+).*/\2/" <<<"$2"; }
clean() { local s="$1"; for f in contexts zombies stuck blobs mapped; do [ "$(field "$f" "$s")" = 0 ] || return 1; done; [[ "$s" == *"window=0/"* ]]; }
free_mb() { vm_stat | awk '/Pages free/ {gsub("\\.", "", $3); printf "%d", $3 * 4096 / 1048576}'; }
panic_count() { ls /Library/Logs/DiagnosticReports/*.panic 2>/dev/null | wc -l | tr -d ' '; }
vk_check() { VK_DRIVER_FILES="$MESA/out/release/virtio_icd.json" DYLD_LIBRARY_PATH="$MESA/vk/lib" "$MESA/out/vk_check" compute; }

# 부하 루프는 결과를 파일에 한 줄씩 남긴다("ok <설명>" 또는 "FAIL <설명>"). 부하 A는 지금 프로세스 번호도 남긴다.
load_a() {
    local deadline="$1" log="$2" pidfile="$3" seed=1
    while [ "$(date +%s)" -lt "$deadline" ]; do
        VVMETAL_ENABLE=1 "$TOOLS/mtlcompute" "$ROOT" --random "$RANDOM_CASES_PER_PROCESS" "$seed" >"$log.out" 2>&1 &
        echo $! >"$pidfile"
        wait $!
        local status=$?
        local summary; summary="$(grep -m1 '^random:' "$log.out")"
        if [ "$status" = 0 ]; then echo "ok A seed=$seed $summary" >>"$log"; else echo "FAIL A seed=$seed exit=$status $summary" >>"$log"; fi
        seed=$((seed + 1))
    done
    rm -f "$pidfile"
}

# record <이름> <요약 줄 패턴> <로그> <명령...>: 명령을 돌려 종료 코드와 요약 한 줄을 로그에 남긴다.
record() {
    local name="$1" pattern="$2" log="$3"
    shift 3
    local output status
    output="$(env "$@" 2>&1)"
    status=$?
    local summary; summary="$(grep -E "$pattern" <<<"$output" | tail -1)"
    if [ "$status" = 0 ]; then echo "ok $name $summary" >>"$log"; else echo "FAIL $name exit=$status $summary" >>"$log"; fi
}

load_b() {
    local deadline="$1" log="$2" round=1
    while [ "$(date +%s)" -lt "$deadline" ]; do
        record "B$round mtlcompute" "checks=" "$log" VVMETAL_ENABLE=1 "$TOOLS/mtlcompute" "$ROOT"
        record "B$round mtlbench" "failures=" "$log" VVMETAL_ENABLE=1 "$TOOLS/mtlbench" "$ROOT" "$BENCH_ITERATIONS"
        round=$((round + 1))
    done
}

failures=0
fail() { echo "FAIL $*"; failures=$((failures + 1)); }

{
    echo "## 시작 $(date '+%H:%M:%S') minutes=$MINUTES"
    start="$(stats)"
    echo "start: $start"
    echo "metal: $(metal_stats)"
    clean "$start" || { echo "시작 상태가 깨끗하지 않습니다(장치 reset 또는 재부팅 뒤 다시 실행)"; exit 2; }
    panics_before="$(panic_count)"
    work="$(mktemp -d)"
    deadline=$(( $(date +%s) + MINUTES * 60 ))
    load_a "$deadline" "$work/a.log" "$work/a.pid" &
    a_loop=$!
    load_b "$deadline" "$work/b.log" &
    b_loop=$!

    minute=0
    while kill -0 "$a_loop" 2>/dev/null || kill -0 "$b_loop" 2>/dev/null; do
        sleep "$SAMPLE_SECONDS"
        minute=$((minute + 1))
        a_rss="-"
        if [ -f "$work/a.pid" ]; then a_rss="$(ps -o rss= -p "$(cat "$work/a.pid")" 2>/dev/null | tr -d ' ')KB"; fi
        printf 't=%dm free=%sMB A.rss=%s ok=%s fail=%s | %s | %s\n' "$minute" "$(free_mb)" "$a_rss" \
            "$(cat "$work"/*.log 2>/dev/null | grep -c '^ok')" "$(cat "$work"/*.log 2>/dev/null | grep -c '^FAIL')" \
            "$(stats)" "$(metal_stats)"
    done
    wait "$a_loop" "$b_loop"

    echo "## 부하 결과"
    cat "$work/a.log" "$work/b.log" | grep -c '^ok' | xargs echo "processes ok:"
    grep -h '^ok A' "$work/a.log" | sed 's/^/  /'
    while IFS= read -r line; do fail "$line"; done < <(cat "$work/a.log" "$work/b.log" | grep '^FAIL')

    sleep "$FINAL_SETTLE_SECONDS"
    end="$(stats)"
    echo "end: $end"
    echo "metal: $(metal_stats)"
    clean "$end" || fail "resources did not return to the start values"
    vk_check >/dev/null 2>&1 || fail "vk_check after the soak"
    [ -x "$ROOT/build/mode-cycle" ] || swiftc -O -o "$ROOT/build/mode-cycle" "$ROOT/scripts/mode-cycle.swift"
    # 시험이 길어 디스플레이가 잠들면(displaysleep) 모드 전환이 적용되지 않는다. 사용자 활동을 알려 화면을 깨운 뒤 전환한다.
    caffeinate -u -t "$WAKE_SECONDS"
    sleep "$WAKE_SECONDS"
    "$ROOT/build/mode-cycle" "$MODE_SWITCHES" "$MODE_INTERVAL_MS" | tail -2
    [ "${PIPESTATUS[0]}" = 0 ] || fail "mode switch"
    panics_after="$(panic_count)"
    echo "panic reports: $panics_before -> $panics_after"
    [ "$panics_after" = "$panics_before" ] || fail "new panic report"
    rm -rf "$work"
    echo "## 끝 $(date '+%H:%M:%S') failures=$failures"
    [ "$failures" = 0 ]
} 2>&1 | sed -e "s#$HOME#~#g" -e "s#/Users/[A-Za-z0-9._-]*#~#g" | tee "$OUT"
status=${PIPESTATUS[0]}
echo "saved $OUT"
exit "$status"
