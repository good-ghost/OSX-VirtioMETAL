#!/bin/bash
# P10 실기 시험용 상태 수집 (sudo 불필요). 드라이버 객체 수, Metal·3D 상태, 복구 기록을 한 번에 출력한다.
# 사용: tests/metal/p10-state.sh [이름표]
set -uo pipefail

readonly CLASSES=(VirtioGpuDevice VirtioVideoFramebuffer VirtioGpuRender VirtioGpuUserClient VVMetalAccelerator)

echo "===== ${1:-state} $(date '+%H:%M:%S') up $(uptime | sed -E 's/.*up ([^,]*),.*/\1/')"
/usr/sbin/sysctl -n kern.bootargs
for class in "${CLASSES[@]}"; do
    printf '%-24s %s\n' "$class" "$(ioreg -rw0 -c "$class" | grep -c "<class $class,")"
done
ioreg -rw0 -c VirtioGpuDevice -l | grep -E '"(VVMetal|VVRender|VVRecoveries|VVLastRecoveryReason|VVInitResult)"' | sed -E 's/^[ |]*//'
ioreg -rw0 -c VVMetalAccelerator -l | grep -E '"VVMetalStats"' | sed -E 's/^[ |]*//'
ioreg -rw0 -c VirtioGpuDevice -l | grep -E '"VVEventCounters"' | sed -E 's/^[ |]*//' | cut -c1-200
