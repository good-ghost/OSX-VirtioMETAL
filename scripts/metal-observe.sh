#!/bin/bash
# 관찰 기록 정리 (WI-14.002, REQ-115). sudo 불필요.
#   번들이 VVMETAL_OBSERVE=1이거나 WindowServer로 허용됐을 때 os_log(category "observe")에 남긴 기록을
#   프로세스별로 모아, 선택자마다 기록된 가장 큰 호출 번째(1·2·4·8…, 실제 호출 수는 그 이상 다음 2의 거듭제곱 미만)와
#   마지막 반환값 요지를 보여 준다. 사건 종류: call(불린 메서드), responds-no(respondsToSelector:에 NO),
#   unrecognized(인식하지 못한 선택자), skip(서명 때문에 관찰하지 못한 메서드), installed(설치 요약),
#   desc(만들기 메서드에 넘어온 서술자·IOSurface 요지, 처음 나올 때 한 번씩, WI-15.001).
# 사용: scripts/metal-observe.sh [기간] [프로세스 이름]   기간은 log show --last 형식(기본 1h)
set -euo pipefail

readonly PERIOD="${1:-1h}"
readonly PROCESS_FILTER="${2:-}"
readonly SUBSYSTEM="local.virtiovga.VirtioMetal"

/usr/bin/log show --last "$PERIOD" --style compact \
    --predicate "subsystem == \"$SUBSYSTEM\" AND category == \"observe\"" 2>/dev/null |
    awk -v want="$PROCESS_FILTER" '
    # 형식: <날짜> <시각> <종류> <프로세스>[<pid>:<스레드>] [subsystem:observe] <본문>
    /\[local\.virtiovga\.VirtioMetal:observe\]/ {
        match($0, /[^ ]+\[[0-9]+:/)
        if (RSTART == 0) next
        proc = substr($0, RSTART, RLENGTH - 1)
        name = proc
        sub(/\[.*/, "", name)
        if (want != "" && name != want) next
        sub(/\[/, " ", proc)
        body = substr($0, index($0, ":observe] ") + 10)
        if (body ~ /^(installed|skip|class) / || body ~ /^[^ ]+ desc /) {
            other[proc] = other[proc] "  " body "\n"
            next
        }
        # 본문: <클래스> <사건> <선택자> n=<번째>[ -> <반환>]
        split(body, f, " ")
        key = f[1] " " f[2] " " f[3]
        n = f[4]
        sub(/^n=/, "", n)
        ret = ""
        if (index(body, " -> ") > 0) ret = substr(body, index(body, " -> "))
        if (!(proc SUBSEP key in maxn) || n + 0 > maxn[proc, key]) maxn[proc, key] = n + 0
        last[proc, key] = ret
        procs[proc] = 1
    }
    END {
        found = 0
        for (p in procs) found = 1
        for (p in other) found = 1
        if (!found) {
            print "(관찰 기록 없음: VVMETAL_OBSERVE=1로 실행한 허용 프로세스나 vvideo_metal_ws=1의 WindowServer가 없음)"
            exit
        }
        for (p in other) if (!(p in procs)) procs[p] = 1
        for (p in procs) {
            print "== " p
            printf "%s", other[p]
            for (k in maxn) {
                split(k, part, SUBSEP)
                if (part[1] != p) continue
                printf "  %-60s n>=%-6d%s\n", part[2], maxn[k], last[k]
            }
        }
    }'
