#!/bin/bash
# Metal 상태 조회 (WI-11.008, REQ-103). sudo 불필요.
#   커널: Metal 서비스 공개 결과(VVMetal), user client 거절 수(VVMetalStats), Venus 렌더 통계(VVRenderStats),
#         지금 Vulkan(Venus) user client를 연 프로세스 수
#   번들: 허용 프로세스의 번들이 os_log(category "stats")에 남긴 요약 가운데 프로세스별 마지막 줄과 그 합
# 사용: scripts/metal-stats.sh [기간]   기간은 log show --last 형식(기본 1h)
# 번들 요약은 값이 바뀌었을 때 10초마다, 그리고 장치 해제·프로세스 종료 때 남는다(bundle/src/VVMetalStats.m).
set -euo pipefail

readonly PERIOD="${1:-1h}"
readonly SUBSYSTEM="local.virtiovga.VirtioMetal"

echo "== 커널"
ioreg -rw0 -c VirtioGpuDevice -l | grep -oE '"VV(Metal|RenderStats)" = "[^"]*"' || echo "VirtioGpuDevice 없음"
ioreg -rw0 -c VVMetalAccelerator -l | grep -oE '"VVMetalStats" = "[^"]*"' || echo "Metal 서비스 없음(vvideo_3d=1 vvideo_metal=1 필요)"
echo "Vulkan user client: $(ioreg -rw0 -c VirtioGpuUserClient | grep -c '<class VirtioGpuUserClient')"

echo "== 번들 (최근 $PERIOD, 프로세스별 마지막 요약)"
/usr/bin/log show --last "$PERIOD" --style compact \
    --predicate "subsystem == \"$SUBSYSTEM\" AND category == \"stats\"" 2>/dev/null |
    awk '
    # 형식: <날짜> <시각> <종류> <프로세스>[<pid>:<스레드>] [subsystem:stats] stats reason=... key=value ...
    / stats reason=/ {
        match($0, /[^ ]+\[[0-9]+:/)
        if (RSTART == 0) next
        proc = substr($0, RSTART, RLENGTH - 1)
        sub(/\[/, " ", proc)
        line[proc] = $1 " " substr($2, 1, 8) " " substr($0, index($0, " stats reason=") + 7)
    }
    END {
        n = 0
        for (p in line) {
            n++
            print p "  " line[p]
            split(line[p], fields, " ")
            for (i in fields) {
                if (split(fields[i], kv, "=") == 2 && kv[1] != "reason" && kv[1] !~ /^live/) {
                    sum[kv[1]] += kv[2]
                }
            }
            if (line[p] ~ / devices=[1-9]/) withDevice++
        }
        if (n == 0) {
            print "(요약 없음: 기간 안에 장치를 만든 허용 프로세스가 없음)"
            exit
        }
        printf "합계: 장치를 만든 프로세스=%d", withDevice + 0
        split("devices deviceFailures buffers bufferFailures pipelines pipelineFailures submitted completed errors", order, " ")
        for (i = 1; i <= 9; i++) printf " %s=%d", order[i], sum[order[i]] + 0
        printf "\n"
    }'
