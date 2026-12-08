#!/bin/bash
# WI-10.004 커널 회귀 수집 (overlay, sudo 불필요). 결과: ~/Documents/p10-regress-<이름>.txt
#   1) 부팅 직후 WindowServer CPU(현재값, 누적 시간) 1분 관찰 — WI-10.002에서 본 설치 직후 첫 부팅 부하 확인
#   2) 드라이버 객체 수 → 모드 전환 100회(scripts/mode-cycle.swift) → 객체 수
#   3) Vulkan 확인(vk_check). long job 실패는 호스트 GPU 2초 제한(T-15, 알려진 한계)
# 디스플레이 잠자기 시험은 사람이 키보드 앞에서 scripts/display-sleep-cycles.sh로 따로 한다.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
NAME="${1:-$(date +%Y%m%d-%H%M)}"
OUT="$HOME/Documents/p10-regress-$NAME.txt"
readonly MODE_SWITCHES=100
readonly MODE_INTERVAL_MS=1500
readonly CPU_SAMPLES=6
readonly CPU_SAMPLE_INTERVAL_S=10
readonly CLASSES=(VirtioGpuDevice VirtioVideoFramebuffer VirtioQueue VVDmaBuffer VirtioPciTransport VirtioGpuRender VVMetalAccelerator IOBufferMemoryDescriptor)
readonly MESA="$HOME/Projects/mesa-venus"

section() { printf '\n## %s %s\n' "$1" "$(date '+%H:%M:%S')"; }

{
    section "환경"
    "$ROOT/tests/metal/p10-state.sh" "$NAME"
    who | awk '{print $2}' | tr '\n' ' '; echo

    section "WindowServer CPU (현재 %, 누적 시간)"
    for _ in $(seq "$CPU_SAMPLES"); do
        printf 'up %s  ' "$(uptime | sed -E 's/.*up ([^,]*),.*/\1/')"
        ps -axo pcpu=,time=,comm= | grep -E 'WindowServer$' | sed 's#/.*/##'
        sleep "$CPU_SAMPLE_INTERVAL_S"
    done

    section "객체 수 (전)"
    ioclasscount "${CLASSES[@]}"
    [ -x "$ROOT/build/mode-cycle" ] || swiftc -O -o "$ROOT/build/mode-cycle" "$ROOT/scripts/mode-cycle.swift"
    section "모드 전환 ${MODE_SWITCHES}회"
    # 시험이 디스플레이 잠자기(displaysleep) 시간을 넘으면 그 뒤 전환이 error 1000으로 실패한다(WI-14.002에서 22회).
    # caffeinate -u로 먼저 화면을 깨우고, 전환하는 동안은 caffeinate -d로 디스플레이 잠자기를 막는다.
    caffeinate -u -t 2
    caffeinate -d "$ROOT/build/mode-cycle" "$MODE_SWITCHES" "$MODE_INTERVAL_MS" | tail -5
    echo "mode-cycle exit=${PIPESTATUS[0]}"
    sleep 5
    section "객체 수 (후)"
    ioclasscount "${CLASSES[@]}"

    section "vk_check"
    VK_DRIVER_FILES="$MESA/out/release/virtio_icd.json" DYLD_LIBRARY_PATH="$MESA/vk/lib" \
        "$MESA/out/vk_check" 2>&1 | grep -E 'FAIL|vk_check all|wrong [1-9]'
    echo "vk_check exit=${PIPESTATUS[0]}"

    section "끝 상태"
    "$ROOT/tests/metal/p10-state.sh" "$NAME-end"
    ls /Library/Logs/DiagnosticReports/*.panic 2>/dev/null | wc -l | xargs echo "panic reports:"
} 2>&1 | sed -e "s#$HOME#~#g" -e "s#/Users/[A-Za-z0-9._-]*#~#g" > "$OUT"

echo "saved $OUT"
