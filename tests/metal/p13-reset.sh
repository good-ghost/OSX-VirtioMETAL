#!/bin/bash
# WI-13.002 AC-18: compute 작업 중 장치 reset (overlay, 설치한 번들로 시험). 사용자가 터미널에서 실행한다(reset에 sudo 필요).
#   회차마다: mtlcompute --random(부하)과 vk_check compute 반복을 띄우고, 몇 초 뒤 vvctl reset 1(장치 reset 흉내, WI-7.008)
#   → 판정(AC-18): 패닉이 없고, 커널 자원이 시작 값으로 돌아오고, reset 뒤 새 Metal 프로세스와 vk_check가 정상이며,
#     끝에 모드 전환 2회로 화면이 동작해야 한다.
#   reset 순간 일하던 Metal 프로세스는 신호로 죽을 수 있다: 커널이 reset 때 프로세스의 매핑(Venus ring 공유 메모리)을
#   없애고(VENUS-DESIGN V-12), Mesa가 그 주소에 쓰다가 SIGSEGV로 끝난다(METAL-ANALYSIS MA-46). AC-18의 요구가 아니므로
#   실패로 세지 않고 기록만 한다.
# vvctl reset은 10분에 3회까지다(드라이버 제한). 기본 3회차.
# 사용: tests/metal/p13-reset.sh [회차 수, 기본 3]
# 결과: ~/Documents/p13-reset-<시각>.txt. 종료 코드 0 = 모두 통과.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
readonly ROUNDS="${1:-3}"
readonly OUT="$HOME/Documents/p13-reset-$(date +%Y%m%d-%H%M).txt"
readonly MESA="$HOME/Projects/mesa-venus"
readonly TOOLS="$ROOT/build/metal-tools"
readonly LOAD_SECONDS=3
# reset 뒤 복구(장치 재초기화)와 강제로 끝난 컨텍스트 회수를 기다리는 시간
readonly RECOVERY_SECONDS=10
readonly MODE_SWITCHES=2
readonly MODE_INTERVAL_MS=1500
readonly RANDOM_CASES=100000

stats() { ioreg -l -w0 | grep -o '"VVRenderStats" = "[^"]*"' | head -1 | sed -E 's/.*= "(.*)"/\1/'; }
# 드라이버는 복구를 한 번도 하지 않았으면 VVRecoveries 속성을 내지 않는다. 그때는 0으로 본다(WI-24.005: 첫 회차가
# 빈 값과 비교하다 "no recovery recorded"로 잘못 실패했다).
recoveries() { local n; n=$(ioreg -l -w0 | grep -oE '"VVRecoveries" = [0-9]+' | head -1 | sed -E 's/.*= //'); echo "${n:-0}"; }
field() { sed -E "s/.*(^| )$1=([0-9]+).*/\2/" <<<"$2"; }
clean() { local s="$1"; for f in contexts zombies stuck blobs mapped; do [ "$(field "$f" "$s")" = 0 ] || return 1; done; [[ "$s" == *"window=0/"* ]]; }
vk_check() { VK_DRIVER_FILES="$MESA/out/release/virtio_icd.json" DYLD_LIBRARY_PATH="$MESA/vk/lib" "$MESA/out/vk_check" compute; }

[ -x "$ROOT/build/vvctl" ] || clang -Wall -Wextra -Werror -O2 -framework IOKit -framework CoreFoundation \
    -o "$ROOT/build/vvctl" "$ROOT/scripts/vvctl.c"
sudo -v || exit 2  # 시작할 때 한 번 암호를 받는다

failures=0
fail() { echo "FAIL $*"; failures=$((failures + 1)); }

{
    echo "## 시작 $(date '+%H:%M:%S') rounds=$ROUNDS"
    start="$(stats)"
    echo "start: $start recoveries=$(recoveries)"
    clean "$start" || { echo "시작 상태가 깨끗하지 않습니다"; exit 2; }

    for round in $(seq "$ROUNDS"); do
        metal_log="$(mktemp)"
        VVMETAL_ENABLE=1 "$TOOLS/mtlcompute" "$ROOT" --random "$RANDOM_CASES" "$round" >"$metal_log" 2>&1 &
        metal=$!
        ( while kill -0 "$metal" 2>/dev/null; do vk_check >/dev/null 2>&1; done ) &
        vk_loop=$!
        sleep "$LOAD_SECONDS"
        before=$(recoveries)
        sudo "$ROOT/build/vvctl" reset 1
        echo "round $round: vvctl reset 1 exit=$?"
        # 부하 프로세스는 장치를 잃은 뒤 명령 버퍼 오류만 내며 계속 돈다. 복구를 기다린 뒤 끝낸다(SIGTERM).
        sleep "$RECOVERY_SECONDS"
        if kill -0 "$metal" 2>/dev/null; then
            kill "$metal"
        fi
        wait "$metal"
        metal_status=$?
        wait "$vk_loop"
        echo "round $round: recoveries $before -> $(recoveries), metal exit=$metal_status"
        grep -m1 -E 'DeviceRemoved|Vulkan result -4' "$metal_log" | sed 's/^/  /'
        # 128+SIGTERM(15)은 우리가 끝낸 것. 그 밖의 신호는 V-12(reset이 매핑을 없앰)로 기록만 한다.
        if [ "$metal_status" -gt 128 ] && [ "$metal_status" != 143 ]; then
            echo "round $round: Metal process under load ended by signal $((metal_status - 128)) at the reset (V-12, recorded)"
        fi
        [ "$(recoveries)" -gt "$before" ] || fail "round $round: no recovery recorded"
        rm -f "$metal_log"
        sleep 2
        s="$(stats)"
        echo "round $round after: $s"
        clean "$s" || fail "round $round: resources did not return to the start values"
        vk_check >/dev/null 2>&1 || fail "round $round: vk_check after reset"
        VVMETAL_ENABLE=1 "$TOOLS/mtlcompute" "$ROOT" | grep -E 'checks='
        [ "${PIPESTATUS[0]}" = 0 ] || fail "round $round: new Metal process after reset"
    done

    [ -x "$ROOT/build/mode-cycle" ] || swiftc -O -o "$ROOT/build/mode-cycle" "$ROOT/scripts/mode-cycle.swift"
    "$ROOT/build/mode-cycle" "$MODE_SWITCHES" "$MODE_INTERVAL_MS" | tail -2
    [ "${PIPESTATUS[0]}" = 0 ] || fail "mode switch"
    ls /Library/Logs/DiagnosticReports/*.panic 2>/dev/null | wc -l | xargs echo "panic reports:"
    echo "end: $(stats)"
    echo "## 끝 $(date '+%H:%M:%S') failures=$failures"
    [ "$failures" = 0 ]
} 2>&1 | sed -e "s#$HOME#~#g" -e "s#/Users/[A-Za-z0-9._-]*#~#g" | tee "$OUT"
status=${PIPESTATUS[0]}
echo "saved $OUT"
exit "$status"
