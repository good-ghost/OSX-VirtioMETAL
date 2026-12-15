#!/usr/bin/env python3
"""macOS VM을 되풀이해 재시작하며 종료·재시작 멈춤의 빈도를 잰다 (WI-30.001, REQ-134). 호스트(Linux)에서 실행한다.

14·26에서 재시작할 때 가끔 AppleSMC가 종료 처리를 되풀이하다 커널 스택이 넘쳐 멈춘다(MA-144). 이 도구는 재시작마다
정상, 부팅 선택 화면(OpenCore) 대기, 커널 멈춤을 구분해 세고, 멈추면 CPU 레지스터와 넘친 스택을 저장한 뒤 VM을 리셋한다.
스택의 주소가 어느 확장의 것인지는 커널 주소 이동(slide)을 빼야 알 수 있다. 이동값은 추정하지 않고 그 순간 메모리에 있는
부트 kernel collection의 Mach-O 헤더 위치로 잰다(주소를 맞춰 보는 방법은 엉뚱한 확장을 가리킬 수 있다).

사용: scripts/host/vv-restart-soak.py --monitor <소켓> [옵션] <사용자>@<VM 주소>
      scripts/host/vv-restart-soak.py --analyze <스택 파일> <확장 목록 파일> <이동값>
  --monitor 소켓   QEMU 사람용 모니터(HMP)의 유닉스 소켓. QEMU를 "-monitor unix:<소켓>,server,nowait"로 켠다
  --count N        재시작 횟수 (기본 30)
  --out 폴더       결과 폴더 (기본: build/restart-soak)
  --label 이름     결과에 적을 구성 이름
  --max-hangs N    이만큼 멈추면 그만한다 (기본: 제한 없음)
  -o 옵션          ssh에 그대로 넘긴다(여러 번)
VM에는 ssh 키 로그인과 암호 없는 sudo(shutdown)가 필요하다. VM의 내용은 바꾸지 않는다.
종료 코드: 0 = 모두 정상, 1 = 멈춤이 있음, 2 = 사용법 오류·VM에 접속할 수 없음.
"""
import argparse
import collections
import pathlib
import re
import socket
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parents[2]
PROMPT = b"(qemu) "
SETTLE_SECONDS = 40          # 로그인 뒤 서비스가 뜰 때까지 기다린 다음 재시작한다
FIRST_CHECK_SECONDS = 45     # 정상 재시작은 대개 이 안에 끝난다. 그 전에는 멈춤을 판정하지 않는다
BOOT_TIMEOUT_SECONDS = 300   # 이 안에 돌아오지 않으면 커널 멈춤의 모양이 아니어도 "응답 없음"으로 센다
HANG_SAMPLES = 4             # 같은 CPU가 잇달아 이만큼 예외 처리 코드에 있으면 멈춤으로 본다
SAMPLE_SECONDS = 2
FIRMWARE_LIMIT = 1 << 32     # 펌웨어·부트로더는 4 GiB 아래에서 돈다. macOS 커널은 주소 공간의 위쪽 끝에 있다
TRAP_PREFIX = 0xFFFFF6       # XNU의 예외 처리 진입 코드(이중 매핑)가 놓이는 주소의 위 24비트
KERNEL_PREFIX = 0xFFFFFF80   # 부트 kernel collection
AUX_PREFIX = 0xFFFFFF7F      # 보조 kernel collection(서드파티 확장)
STACK_WORDS = 3584           # 넘친 스택(28 KiB)
SLIDE_STEP = 0x200000        # 커널 주소 이동(KASLR)의 단위
SLIDE_LIMIT = 0x40000000
COLLECTION_PHYSICAL = 0x200000        # 이동이 0일 때 부트 kernel collection 헤더의 물리 주소
COLLECTION_MAGIC = 0x01000007FEEDFACF  # MH_MAGIC_64, CPU_TYPE_X86_64
MH_FILESET = 0xC


class Monitor:
    """QEMU HMP 유닉스 소켓."""

    def __init__(self, path):
        self.path = path

    def command(self, text, timeout=20):
        with socket.socket(socket.AF_UNIX) as link:
            link.settimeout(timeout)
            link.connect(self.path)
            self._read(link)
            link.sendall(text.encode() + b"\n")
            return self._read(link).decode("utf-8", "replace").replace("\r", "")

    @staticmethod
    def _read(link):
        data = b""
        while not data.endswith(PROMPT):
            part = link.recv(1 << 16)
            if not part:
                raise OSError("QEMU monitor closed the connection")
            data += part
        return data

    def registers(self):
        """CPU마다 {레지스터: 값}."""
        cpus = []
        for block in re.split(r"CPU#\d+", self.command("info registers -a"))[1:]:
            cpus.append({k: int(v, 16) for k, v in re.findall(r"\b([A-Z][A-Z0-9]{1,2}) ?=([0-9a-f]{16})", block)})
        return cpus

    def kernel_slide(self, cpus):
        """부트 kernel collection의 헤더를 물리 메모리에서 찾아 이동값을 준다. 찾지 못하면 None.

        재시작해도 메모리가 지워지지 않아 앞 부팅의 헤더가 남아 있을 수 있다. 커널 코드는 헤더 바로 뒤에 있으므로, CPU가
        실행 중인 커널 주소보다 아래에 있는 헤더 가운데 가장 가까운 것이 지금 커널의 것이다.
        """
        running = [r["RIP"] for r in cpus if r.get("RIP", 0) >> 32 == KERNEL_PREFIX]
        if not running:
            return None
        limit, slides = min(running) - (KERNEL_PREFIX << 32) - COLLECTION_PHYSICAL, []
        with socket.socket(socket.AF_UNIX) as link:
            link.settimeout(20)
            link.connect(self.path)
            self._read(link)
            for slide in range(0, SLIDE_LIMIT, SLIDE_STEP):
                link.sendall(f"xp /2gx 0x{COLLECTION_PHYSICAL + slide:x}\n".encode())
                found = parse_words(self._read(link).decode("utf-8", "replace").replace("\r", ""))
                if len(found) == 2 and found[0] == COLLECTION_MAGIC and found[1] >> 32 == MH_FILESET:
                    slides.append(slide)
        return max((slide for slide in slides if slide <= limit), default=None)

    def words(self, cpu, address, count):
        """CPU의 주소 공간에서 8바이트씩 읽은 원문."""
        with socket.socket(socket.AF_UNIX) as link:  # "cpu N"은 연결마다 따로라 한 연결에서 보낸다
            link.settimeout(60)
            link.connect(self.path)
            self._read(link)
            for text in (f"cpu {cpu}", f"x /{count}gx 0x{address:x}"):
                link.sendall(text.encode() + b"\n")
                reply = self._read(link)
            return reply.decode("utf-8", "replace").replace("\r", "")


class Guest:
    def __init__(self, target, options):
        self.base = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=4", "-o", "ServerAliveInterval=5",
                     *sum((["-o", option] for option in options), []), target]

    def run(self, command, timeout=60):
        try:
            done = subprocess.run([*self.base, command], capture_output=True, text=True, timeout=timeout)
        except subprocess.TimeoutExpired:
            return None
        return done.stdout.strip() if done.returncode == 0 else None

    def boot_time(self):
        text = self.run("/usr/sbin/sysctl -n kern.boottime", timeout=15)
        found = re.search(r"sec = (\d+)", text or "")
        return int(found[1]) if found else None


def trapped_cpu(cpus):
    return next((i for i, r in enumerate(cpus) if r.get("RIP", 0) >> 40 == TRAP_PREFIX), None)


def parse_words(text):
    return [int(value, 16) for line in text.splitlines() if re.match(r"[0-9a-f]{8,16}:", line)
            for value in re.findall(r"0x([0-9a-f]{16})", line.split(":", 1)[1])]


def parse_kexts(text):
    kexts = []
    for line in text.splitlines():
        found = re.search(r"(0xffffff[0-9a-f]+)\s+(0x[0-9a-f]+)\s+0x[0-9a-f]+\s+(\S+)", line)
        if found and int(found[2], 16) > 0:
            kexts.append((int(found[1], 16), int(found[2], 16), found[3]))
    return kexts


def analyze(stack_text, kext_text, slide):
    """스택에 있는 복귀 주소를 확장별로 센다."""
    words = parse_words(stack_text)
    boot = [k for k in parse_kexts(kext_text) if k[0] >> 32 == KERNEL_PREFIX]
    owners = collections.Counter()
    for word in words:
        for address, size, name in boot:
            if address <= word - slide < address + size:
                owners[f"{name}+0x{word - slide - address:x}"] += 1
    trap_words = sum(w >> 40 == TRAP_PREFIX for w in words)
    lines = [f"words={len(words)} slide=0x{slide:x} auxiliary-kext addresses={sum(w >> 32 == AUX_PREFIX for w in words)} "
             f"trap-handler addresses={trap_words}"]
    if not owners and trap_words:
        # 넘친 뒤 예외가 되풀이되면 예외 프레임이 스택을 덮어써 원래의 호출 기록이 남지 않는다
        lines.append("  nested exception frames overwrote the stack; the original call chain is gone")
    lines += [f"  {n:5d} {name}" for name, n in owners.most_common(12)]
    return "\n".join(lines)


def log(message):
    print(time.strftime("%H:%M:%S"), message, flush=True)


def wait_boot(monitor, guest, before):
    """새 부팅이 될 때까지 기다린다. (결과, 부팅 선택 화면을 넘긴 횟수)를 준다."""
    start, picker = time.monotonic(), 0
    while time.monotonic() - start < BOOT_TIMEOUT_SECONDS:
        now = guest.boot_time()
        if now is not None and now != before:
            return "ok", picker
        if time.monotonic() - start > FIRST_CHECK_SECONDS:
            cpus = monitor.registers()
            if all(r.get("RIP", 0) < FIRMWARE_LIMIT for r in cpus):
                monitor.command("sendkey ret")  # OpenCore가 고르기를 기다린다. 멈춤이 아니다
                picker += 1
                time.sleep(5)
                continue
            seen = [trapped_cpu(cpus)]
            while seen[-1] is not None and seen[-1] == seen[0] and len(seen) < HANG_SAMPLES:
                time.sleep(SAMPLE_SECONDS)
                seen.append(trapped_cpu(monitor.registers()))
            if len(seen) == HANG_SAMPLES and seen[-1] is not None and len(set(seen)) == 1:
                return "kernel-hang", picker
        time.sleep(1)
    return "no-response", picker


def capture(monitor, folder, number, kexts):
    cpus = monitor.registers()
    (folder / f"{number:03d}-registers.txt").write_text(monitor.command("info registers -a"))
    (folder / f"{number:03d}-kexts.txt").write_text(kexts)
    cpu = trapped_cpu(cpus)
    if cpu is None:
        return "no CPU is in the trap handler"
    stack = monitor.words(cpu, cpus[cpu]["RBP"], STACK_WORDS)
    (folder / f"{number:03d}-stack.txt").write_text(stack)
    slide = monitor.kernel_slide(cpus)
    if slide is None:
        return "kernel slide not found; the stack was saved without analysis"
    (folder / f"{number:03d}-slide.txt").write_text(f"0x{slide:x}\n")
    report = f"stack pointer base (RBP - slide)=0x{cpus[cpu]['RBP'] - slide:x}\n{analyze(stack, kexts, slide)}"
    (folder / f"{number:03d}-analysis.txt").write_text(report + "\n")
    return report


def soak(options):
    monitor, guest = Monitor(options.monitor), Guest(options.target, options.o)
    build = guest.run("/usr/bin/sw_vers -buildVersion")
    if build is None or "running" not in monitor.command("info status"):
        print("vv-restart-soak: cannot reach the VM over ssh, or it is not running", file=sys.stderr)
        return 2
    folder = pathlib.Path(options.out) / f"{time.strftime('%Y%m%d-%H%M%S')}-{build}{'-' + options.label if options.label else ''}"
    folder.mkdir(parents=True)
    results, pickers = collections.Counter(), 0
    for number in range(1, options.count + 1):
        time.sleep(SETTLE_SECONDS)
        kexts = guest.run("/usr/bin/kmutil showloaded --list-only 2>/dev/null") or ""
        before, start = guest.boot_time(), time.monotonic()
        if before is None:
            log("the VM stopped answering before the restart")
            return 2
        guest.run("sync; (sleep 1; sudo -n /sbin/shutdown -r now) >/dev/null 2>&1 &")
        result, picker = wait_boot(monitor, guest, before)
        results[result] += 1
        pickers += picker > 0
        line = f"{number}\t{result}\t{time.monotonic() - start:.0f}s\tpicker={picker}"
        with (folder / "results.tsv").open("a") as file:
            file.write(line + "\n")
        log(line)
        if result != "ok":
            print(capture(monitor, folder, number, kexts), flush=True)
            if options.max_hangs and sum(results.values()) - results["ok"] >= options.max_hangs:
                break
            monitor.command("system_reset")
            time.sleep(5)
            if wait_boot(monitor, guest, before)[0] != "ok":
                log("the VM did not come back after a reset")
                return 2
    total = sum(results.values())
    summary = (f"SUMMARY build={build} label={options.label or '-'} restarts={total} ok={results['ok']} "
               f"kernel-hang={results['kernel-hang']} no-response={results['no-response']} picker={pickers}")
    (folder / "summary.txt").write_text(summary + "\n")
    print(summary)
    print(f"results: {folder}")
    return 0 if results["ok"] == total else 1


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--analyze", nargs=3, metavar=("STACK", "KEXTS", "SLIDE"))
    parser.add_argument("--monitor")
    parser.add_argument("--count", type=int, default=30)
    parser.add_argument("--out", default=ROOT / "build" / "restart-soak")
    parser.add_argument("--label", default="")
    parser.add_argument("--max-hangs", type=int, default=0)
    parser.add_argument("-o", action="append", default=[])
    parser.add_argument("target", nargs="?")
    options = parser.parse_args()
    if options.analyze:
        stack, kexts, slide = options.analyze
        print(analyze(pathlib.Path(stack).read_text(errors="replace"), pathlib.Path(kexts).read_text(errors="replace"),
                      int(slide, 0)))
        return 0
    if not options.monitor or not options.target or options.count < 1 or not re.fullmatch(r"[\w.-]*", options.label):
        parser.error("--monitor, --count >= 1 and <user>@<address> are required; --label takes letters, digits, . _ -")
    try:
        return soak(options)
    except OSError as error:
        print(f"vv-restart-soak: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
