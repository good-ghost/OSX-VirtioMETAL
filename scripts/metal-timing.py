#!/usr/bin/env python3
# 번들 성능 측정 요약 (WI-26.003).
#
# 측정(VVMETAL_MEASURE=1 또는 문 파일 /private/var/tmp/vvmetal-measure)이 켜진 프로세스는 stats 기록에
# "timing reason=..." 줄을 남긴다. 값은 프로세스 시작부터의 누적이라, 이 스크립트는 구간 안의 첫 줄과 마지막 줄의
# 차이로 그 구간의 값을 낸다. 프로세스가 구간 안에서 시작했으면 첫 줄은 0(reason=start)이다.
#
# 사용:
#   scripts/metal-timing.py --last 5m [--process WindowServer]
#   scripts/metal-timing.py --start "2026-12-09 13:00:00" --end "2026-12-09 13:01:00" [--process mtlcarender]
# 출력: 프로세스(pid)마다 항목별 횟수, 합계·평균(ms), 16.7 ms 넘은 횟수, MiB, gpu·gap·service·deliver·depth·free·imagefree 구간별 횟수.
# depth(제출할 때 앞에 쌓인 수)는 1개를 1 ms로 넣으므로 평균 ms가 평균 개수다.
# 종료 코드: 0 = 줄을 찾음, 1 = 찾지 못함, 2 = 사용법 오류.
import argparse
import json
import re
import subprocess
import sys

SUBSYSTEM = "local.virtiovga.VirtioMetal"
MEASURES = ["upload", "download", "gpu", "gap", "nocopy", "commit", "submit", "service", "deliver", "depth", "free", "imagefree"]
EVENTS = ["staleSurfaceUploads", "skippedSurfaceUploads", "sharedSurfaceImages", "separateSurfaceImages",
          "reusedBufferMemory", "pooledBufferMemory", "unchangedSurfaceUploads"]
BUCKETS = ["<1ms", "<4ms", "<16.7ms", "<50ms", "<100ms", ">=100ms"]
MEASURE_RE = re.compile(r" (\w+)=(\d+)/([\d.]+)/([\d.]+)/(\d+)/([\d.]+)(?:/([\d,]+))?")
EVENT_RE = re.compile(r" (\w+)=(\d+)(?=\s|$)")


def parse(message):
    values = {}
    for m in MEASURE_RE.finditer(message):
        name = m.group(1)
        if name not in MEASURES:
            continue
        hist = [int(x) for x in m.group(7).split(",")] if m.group(7) else None
        values[name] = {
            "n": int(m.group(2)), "total": float(m.group(3)), "max": float(m.group(4)),
            "over": int(m.group(5)), "mib": float(m.group(6)), "hist": hist,
        }
    for m in EVENT_RE.finditer(message):
        if m.group(1) in EVENTS:
            values[m.group(1)] = int(m.group(2))
    return values


def collect(args):
    predicate = 'subsystem == "%s" AND category == "stats" AND eventMessage BEGINSWITH "timing"' % SUBSYSTEM
    if args.process:
        predicate += ' AND process == "%s"' % args.process
    command = ["/usr/bin/log", "show", "--style", "ndjson", "--predicate", predicate]
    if args.last:
        command += ["--last", args.last]
    else:
        command += ["--start", args.start, "--end", args.end]
    output = subprocess.run(command, check=True, capture_output=True, text=True).stdout
    lines = {}
    for raw in output.splitlines():
        raw = raw.strip()
        if not raw.startswith("{"):
            continue
        entry = json.loads(raw)
        if not entry.get("eventMessage", "").startswith("timing"):
            continue  # log show가 끝에 붙이는 요약 객체 등
        key = (entry.get("processImagePath", "").rsplit("/", 1)[-1], entry.get("processID"))
        lines.setdefault(key, []).append((entry.get("timestamp", ""), parse(entry.get("eventMessage", ""))))
    return lines


def difference(first, last):
    result = {}
    for name in MEASURES:
        a, b = first.get(name), last.get(name)
        if b is None:
            continue
        a = a or {"n": 0, "total": 0.0, "over": 0, "mib": 0.0, "hist": None}
        hist = None
        if b["hist"] is not None:
            base = a["hist"] or [0] * len(b["hist"])
            hist = [y - x for x, y in zip(base, b["hist"])]
        result[name] = {
            "n": b["n"] - a["n"], "total": b["total"] - a["total"], "max": b["max"],
            "over": b["over"] - a["over"], "mib": b["mib"] - a["mib"], "hist": hist,
        }
    for name in EVENTS:
        if name in last:
            result[name] = last[name] - first.get(name, 0)
    return result


def main():
    parser = argparse.ArgumentParser(description="번들 성능 측정 요약 (WI-26.003)")
    parser.add_argument("--last", help="최근 구간(예: 5m)")
    parser.add_argument("--start", help="시작 시각(YYYY-MM-DD HH:MM:SS)")
    parser.add_argument("--end", help="끝 시각(YYYY-MM-DD HH:MM:SS)")
    parser.add_argument("--process", help="프로세스 이름")
    args = parser.parse_args()
    if not args.last and not (args.start and args.end):
        parser.print_usage(sys.stderr)
        return 2
    lines = collect(args)
    if not lines:
        print("timing 줄이 없습니다(측정이 켜져 있는지 확인)")
        return 1
    for (name, pid), entries in sorted(lines.items()):
        entries.sort(key=lambda e: e[0])
        first = entries[0][1] if len(entries) > 1 else {}
        delta = difference(first, entries[-1][1])
        print("%s[%s] %s ~ %s (%d줄)" % (name, pid, entries[0][0][:19], entries[-1][0][:19], len(entries)))
        for m in MEASURES:
            v = delta.get(m)
            if v is None:
                continue
            avg = v["total"] / v["n"] if v["n"] else 0.0
            text = "  %-8s n=%d total=%.1fms avg=%.2fms max(누적)=%.1fms over16.7=%d MiB=%.1f" % (
                m, v["n"], v["total"], avg, v["max"], v["over"], v["mib"])
            if v["hist"] is not None:
                text += " " + " ".join("%s:%d" % (b, c) for b, c in zip(BUCKETS, v["hist"]))
            print(text)
        print("  " + " ".join("%s=%d" % (e, delta.get(e, 0)) for e in EVENTS))
    return 0


if __name__ == "__main__":
    sys.exit(main())
