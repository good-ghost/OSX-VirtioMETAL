#!/usr/bin/env python3
"""WindowServer 합성(켬 조건)에서 창 효과 장면을 되풀이해 WindowServer 충돌을 센다 (WI-31.001, REQ-138). 호스트(Linux)에서 실행한다.

macOS 26에서 합성을 켜면 창 효과를 그리는 도중 WindowServer가 가끔 SIGABRT로 끝난다(MA-142·151). 가끔 나므로
"N번 중 M번"으로 세야 한다. 이 도구는 게스트의 `wslayers`(창 효과를 하나씩 띄우는 시험, tests/metal/wslayers.m) 항목과
전체 실행, 모드 전환(`mode-cycle`)을 정한 횟수만큼 돌리고, 단계마다 WindowServer PID가 바뀌었는지로 충돌을 판정한다.
끝나면 새로 생긴 WindowServer 충돌 보고서(.ips)를 가져와 충돌한 스레드의 위쪽 호출을 요약한다.

사용: scripts/host/vv-ws-crash.py [옵션] <사용자>@<VM 주소>
  --tools 폴더     게스트에서 wslayers·mode-cycle이 있는 폴더 (기본 /tmp)
  --rounds N       항목마다 되풀이할 횟수 (기본 5)
  --items 목록     쉼표로 나눈 wslayers 항목 (기본: 아래 ITEMS 전부)
  --full N         wslayers 전체 실행 횟수 (기본 3)
  --modes N        모드 전환 횟수(mode-cycle 한 번에 N회, 0이면 하지 않음, 기본 0)
  --monitor 소켓   QEMU HMP 유닉스 소켓. 주면 시작 전에 키·마우스 입력을 보낸다(macOS 26은 입력 전까지 로그인 항목을 미룸)
  --label 이름     결과에 적을 구성 이름
  --out 폴더       결과 폴더 (기본: build/ws-crash)
  -o 옵션          ssh·scp에 그대로 넘긴다(여러 번)
게스트에는 ssh 키 로그인과 암호 없는 sudo(launchctl asuser)가 필요하다. 게스트의 설정은 바꾸지 않는다.
종료 코드: 0 = 충돌 없음, 1 = 충돌 있음, 2 = 사용법 오류·VM에 접속할 수 없음.
"""
import argparse
import collections
import datetime
import json
import pathlib
import socket
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parents[2]
ITEMS = ["plain", "rounded-clip", "shadow", "filter-blur", "background-filter", "compositing-filter", "group-opacity",
         "mask", "nested", "effect-within", "effect-behind", "glass", "glass-container", "window-alpha"]
ITEM_SECONDS = 2            # wslayers가 항목마다 창을 띄워 두는 시간
SETTLE_SECONDS = 4          # 항목이 끝난 뒤 WindowServer가 끝났는지 볼 때까지 기다리는 시간
RESTART_SECONDS = 25        # WindowServer가 충돌한 뒤 다시 뜨고 자동 로그인될 때까지 기다리는 시간
STEP_TIMEOUT_SECONDS = 120  # 한 단계(항목 하나, 전체 실행, 모드 전환)의 제한 시간
REPORT_DIR = "/Library/Logs/DiagnosticReports"
TOP_FRAMES = 8


def ssh(target, options, command, timeout=STEP_TIMEOUT_SECONDS):
    result = subprocess.run(["ssh", *options, target, command], capture_output=True, text=True, timeout=timeout)
    return result.returncode, result.stdout.strip()


def ws_pid(target, options):
    code, out = ssh(target, options, "pgrep -x WindowServer | head -1")
    return out if code == 0 and out else None


def send_input(monitor):
    """macOS 26은 로그인 뒤 키·마우스 입력이 있어야 로그인 세션이 요청 대기 모드를 벗어난다(VirtioVGA 0.9.4 조사)."""
    with socket.socket(socket.AF_UNIX) as sock:
        sock.connect(monitor)
        for command in (b"sendkey shift\n", b"mouse_move 40 40\n", b"mouse_move -40 -40\n"):
            sock.sendall(command)
            time.sleep(0.5)


def as_user(command):
    """GUI 세션(콘솔 사용자)에서 실행한다. ssh 세션에서는 창을 띄울 수 없다."""
    return f'U=$(stat -f %u /dev/console); N=$(stat -f %Su /dev/console); sudo launchctl asuser $U sudo -u $N {command}'


def report_names(target, options):
    code, out = ssh(target, options, f"ls {REPORT_DIR} 2>/dev/null | grep -i '^WindowServer.*\\.ips$'")
    return set(out.split()) if code == 0 and out else set()


def summarize_report(text):
    """.ips는 첫 줄이 머리 JSON, 나머지가 본문 JSON이다. 충돌한 스레드의 위쪽 호출과 예외 종류를 돌려준다."""
    try:
        body = json.loads(text.split("\n", 1)[1])
    except (IndexError, ValueError) as error:
        return {"error": f"cannot parse: {error}"}
    images = body.get("usedImages", [])
    thread = body.get("threads", [{}])[body.get("faultingThread", 0)]
    frames = []
    for frame in thread.get("frames", [])[:TOP_FRAMES]:
        index = frame.get("imageIndex", -1)
        image = images[index].get("name", "?") if 0 <= index < len(images) else "?"
        frames.append(f"{image}:{frame.get('symbol', '?')}")
    exception = body.get("exception", {})
    return {"exception": f"{exception.get('type', '?')}/{exception.get('signal', '?')}", "frames": frames}


def run_step(target, options, kind, name, command):
    before = ws_pid(target, options)
    started = time.time()
    try:
        code, _ = ssh(target, options, as_user(command))
    except subprocess.TimeoutExpired:
        code = -1
    time.sleep(SETTLE_SECONDS)
    after = ws_pid(target, options)
    crashed = before is not None and after != before
    if crashed:
        time.sleep(RESTART_SECONDS)
    return {"kind": kind, "name": name, "crashed": crashed, "code": code, "seconds": round(time.time() - started, 1),
            "pid_before": before, "pid_after": after}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("target")
    parser.add_argument("--tools", default="/tmp")
    parser.add_argument("--rounds", type=int, default=5)
    parser.add_argument("--items", default=",".join(ITEMS))
    parser.add_argument("--full", type=int, default=3)
    parser.add_argument("--modes", type=int, default=0)
    parser.add_argument("--monitor")
    parser.add_argument("--label", default="run")
    parser.add_argument("--out", default=str(ROOT / "build" / "ws-crash"))
    parser.add_argument("-o", dest="ssh_options", action="append", default=[])
    args = parser.parse_args()
    options = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=5"] + [x for o in args.ssh_options for x in ("-o", o)]
    items = [item for item in args.items.split(",") if item]
    unknown = [item for item in items if item not in ITEMS]
    if unknown or args.rounds < 0 or args.full < 0 or args.modes < 0:
        print(f"usage error: unknown items {unknown}" if unknown else "usage error: negative count", file=sys.stderr)
        return 2
    code, build = ssh(args.target, options, "sw_vers -buildVersion")
    if code != 0 or not build:
        print(f"cannot reach {args.target}", file=sys.stderr)
        return 2
    if args.monitor:
        send_input(args.monitor)
    out = pathlib.Path(args.out) / f"{datetime.datetime.now():%Y%m%d-%H%M%S}-{build}-{args.label}"
    out.mkdir(parents=True)
    known = report_names(args.target, options)
    caffeinate = as_user("caffeinate -u -d -t 3600 >/dev/null 2>&1 &")
    ssh(args.target, options, caffeinate)

    steps = []
    for round_number in range(1, args.rounds + 1):
        for item in items:
            steps.append(run_step(args.target, options, "item", item, f"{args.tools}/wslayers {ITEM_SECONDS} {item}"))
            print(f"round {round_number} {item}: {'CRASH' if steps[-1]['crashed'] else 'ok'}", flush=True)
    for number in range(1, args.full + 1):
        steps.append(run_step(args.target, options, "full", f"full-{number}", f"{args.tools}/wslayers {ITEM_SECONDS}"))
        print(f"full {number}: {'CRASH' if steps[-1]['crashed'] else 'ok'}", flush=True)
    if args.modes:
        steps.append(run_step(args.target, options, "modes", f"modes-{args.modes}", f"{args.tools}/mode-cycle {args.modes} 1500"))
        print(f"modes {args.modes}: {'CRASH' if steps[-1]['crashed'] else 'ok'}", flush=True)
    ssh(args.target, options, "sudo killall caffeinate 2>/dev/null")

    reports = {}
    for name in sorted(report_names(args.target, options) - known):
        code, text = ssh(args.target, options, f"sudo cat '{REPORT_DIR}/{name}'")
        if code == 0:
            (out / name).write_text(text)
            reports[name] = summarize_report(text)

    with open(out / "results.tsv", "w") as tsv:
        tsv.write("kind\tname\tcrashed\tcode\tseconds\tpid_before\tpid_after\n")
        for step in steps:
            tsv.write("\t".join(str(step[key]) for key in ("kind", "name", "crashed", "code", "seconds", "pid_before", "pid_after")) + "\n")
    per_name = collections.OrderedDict()
    for step in steps:
        key = step["name"] if step["kind"] == "item" else step["kind"]
        total, crashes = per_name.get(key, (0, 0))
        per_name[key] = (total + 1, crashes + int(step["crashed"]))
    crashes = sum(step["crashed"] for step in steps)
    lines = [f"SUMMARY build={build} label={args.label} steps={len(steps)} crashes={crashes} reports={len(reports)}"]
    lines += [f"  {name}: {c}/{t}" for name, (t, c) in per_name.items()]
    signatures = collections.Counter(" <- ".join(r.get("frames", [])[3:6]) for r in reports.values())
    lines += [f"  report x{count}: {signature}" for signature, count in signatures.most_common()]
    (out / "summary.txt").write_text("\n".join(lines) + "\n")
    print("\n".join(lines))
    print(f"results: {out}")
    return 1 if crashes else 0


if __name__ == "__main__":
    sys.exit(main())
