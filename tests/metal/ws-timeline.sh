#!/bin/zsh
# 화면 합성 전환 시각 기록 (WI-23.001). 사용법: tests/metal/ws-timeline.sh <출력 폴더> [초, 기본 600]
#
# WindowServer 시험 중 SSH로 띄워 둔다. 1초마다 아래 값을 읽어, 바뀐 때만 시각과 함께 <출력 폴더>/timeline.txt에 남긴다.
#   - 가속기 서비스의 user client 거절 수(VVMetalStats, 커널이 type별로 센다. 커널에는 시각이 없어서 여기서 붙인다)
#   - WindowServer 프로세스 번호(재시작 감지)
#   - 콘솔 사용자(로그인 시각)
#   - 프레임버퍼·가속기 서비스의 IORegistry 속성 전체(바뀌면 snapshot-<n>.txt로 저장)
# 번들 기록(os_log)과는 벽시계 시각으로 맞춰 본다.
set -u
readonly OUT=${1:?usage: ws-timeline.sh <output-dir> [seconds]}
readonly SECONDS_TOTAL=${2:-600}
# IORegistry에서 읽을 클래스(이 저장소의 커널이 게시하는 것)
readonly REGISTRY_CLASSES=(VirtioVideoFramebuffer VVMetalAccelerator)
readonly POLL_SECONDS=1

mkdir -p "$OUT"
readonly LOG="$OUT/timeline.txt"

stamp() { date '+%H:%M:%S'; }

registry_snapshot() {
    local cls
    for cls in $REGISTRY_CLASSES; do
        print "### $cls"
        # 시각처럼 늘 바뀌는 값은 빼서 실제 바뀜만 남긴다
        ioreg -rw0 -l -c "$cls" | grep -vE '"(IOPowerManagement|IOReportLegend|PerformanceStatistics)"'
    done
}

last_stats=""
last_ws=""
last_user=""
last_hash=""
snapshots=0
print "# ws-timeline start $(date '+%Y-%m-%d %H:%M:%S') seconds=$SECONDS_TOTAL" >> "$LOG"
for (( i = 0; i < SECONDS_TOTAL; i += POLL_SECONDS )); do
    stats=$(ioreg -rw0 -c VVMetalAccelerator -k VVMetalStats | sed -n 's/.*"VVMetalStats" = "\(.*\)"/\1/p' | head -1)
    ws=$(pgrep -x WindowServer | tr '\n' ' ')
    user=$(stat -f '%Su' /dev/console)
    [[ $stats != "$last_stats" ]] && print "$(stamp) stats $stats" >> "$LOG" && last_stats=$stats
    [[ $ws != "$last_ws" ]] && print "$(stamp) windowserver pid=$ws" >> "$LOG" && last_ws=$ws
    [[ $user != "$last_user" ]] && print "$(stamp) console $user" >> "$LOG" && last_user=$user
    snapshot=$(registry_snapshot)
    hash=$(print -r -- "$snapshot" | md5 -q)
    if [[ $hash != "$last_hash" ]]; then
        snapshots=$((snapshots + 1))
        print -r -- "$snapshot" > "$OUT/snapshot-$snapshots.txt"
        print "$(stamp) registry changed -> snapshot-$snapshots.txt" >> "$LOG"
        last_hash=$hash
    fi
    sleep $POLL_SECONDS
done
print "# ws-timeline end $(date '+%Y-%m-%d %H:%M:%S')" >> "$LOG"
