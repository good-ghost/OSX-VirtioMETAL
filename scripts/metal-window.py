#!/usr/bin/env python3
"""호스트 창 몫의 종류별 사용량 요약 (WI-29.005, REQ-131, METAL-ANALYSIS MA-131).

성능 측정을 켠 번들(VVMETAL_MEASURE=1 또는 /private/var/tmp/vvmetal-measure)이 남긴 "window reason=…" 줄을 읽는다.
  /usr/bin/log show --last boot --style compact \\
    --predicate 'subsystem == "local.virtiovga.VirtioMetal" AND category == "window"' > log.txt
  python3 -I scripts/metal-window.py log.txt
단위는 MiB. "쓰는 중"은 번들 합에서 쉬는 임시 버퍼와 버퍼 메모리 풀을 뺀 값이다.
"""
import re
import sys

LINE = re.compile(r"window reason=(\S+) wanted=([\d.]+) total=([\d.]+)(.*?) kernel:")
KIND = re.compile(r"(\w+)=\d+/([\d.]+)/")
IDLE = ("stagingIdle", "poolIdle")


def read(path):
    rows = []
    with open(path, errors="replace") as log:
        for line in log:
            found = LINE.search(line)
            if found:
                kinds = {name: float(size) for name, size in KIND.findall(found[4])}
                total = float(found[3])
                rows.append((found[1], float(found[2]), total, total - sum(kinds.get(k, 0) for k in IDLE), kinds))
    return rows


def main():
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    rows = read(sys.argv[1])
    if not rows:
        print("window 줄이 없습니다(성능 측정이 꺼져 있었는지 확인)", file=sys.stderr)
        return 1
    failed = [row for row in rows if row[0] == "map-failed"]
    print(f"매핑 실패 {len(failed)}번, 다시 해도 실패 {sum(row[0] == 'retry-failed' for row in rows)}번")
    for _, wanted, total, live, kinds in failed:
        idle = " ".join(f"{name}={kinds.get(name, 0):.1f}" for name in IDLE)
        print(f"  원함 {wanted:5.1f}  합 {total:6.1f}  쓰는 중 {live:6.1f}  {idle}")
    print(f"최고: 합 {max(row[2] for row in rows):.1f}, 쓰는 중 {max(row[3] for row in rows):.1f}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
