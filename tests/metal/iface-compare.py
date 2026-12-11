#!/usr/bin/env python3
# mtlifacedump 결과 두 개를 비교한다 (WI-27.009, REQ-127, METAL-ANALYSIS MA-114).
# 사용: tests/metal/iface-compare.py <기준 빌드.txt> <대상 빌드.txt>
# 출력: 클래스·프로토콜마다 항목 수와 차이, 대상에서만 필수인 프로토콜 메서드(장치 프로토콜이면 _MTLDevice가 구현하는지),
# 기준에서만 필수인 메서드, ivar 위치 변화, _limits 타입 인코딩이 같은지, bitcodeData가 있는 클래스.
# 번들은 _limits를 이름과 런타임 오프셋으로 찾으므로(VVMetalLimits.m) 다른 ivar의 위치 변화는 참고용이다.
import collections
import sys

DEVICE_CLASS = "class _MTLDevice"
DEVICE_PROTOCOLS = ("protocol MTLDevice", "protocol MTLDeviceSPI")
FUNCTION_CLASSES = ("class _MTLFunction", "class _MTLFunctionInternal")


def load(path):
    sections = collections.OrderedDict()
    current = None
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            line = line.rstrip("\n")
            if line.startswith("class ") or line.startswith("protocol "):
                current = line.split(":")[0]
                sections[current] = {"head": line, "items": {}}
            elif line.startswith("  ") and current:
                parts = line.split()
                if len(parts) >= 2:
                    sections[current]["items"][parts[0] + " " + parts[1]] = line.strip()
    return sections


def names(keys, kind):
    return [k.split()[1] for k in keys if k.startswith(kind + " ")]


def methods_of(sections, name):
    return set(names(sections.get(name, {"items": {}})["items"], "method"))


def ivar_line(sections, name):
    return sections.get(DEVICE_CLASS, {"items": {}})["items"].get("ivar " + name)


def main():
    if len(sys.argv) != 3:
        sys.exit("usage: iface-compare.py <base.txt> <target.txt>")
    base, target = load(sys.argv[1]), load(sys.argv[2])
    device_methods = methods_of(target, DEVICE_CLASS)
    for name, b in base.items():
        t = target.get(name)
        if t is None or not t["items"]:
            print(f"{name}: not available in target ({t['head'] if t else 'no section'})")
            continue
        if b["head"] != t["head"]:
            print(f"{name}: head differs\n    base:   {b['head']}\n    target: {t['head']}")
        bk, tk = b["items"], t["items"]
        only_base = sorted(set(bk) - set(tk))
        only_target = sorted(set(tk) - set(bk))
        common = set(bk) & set(tk)
        ivar_moved = sorted(k for k in common if k.startswith("ivar ") and bk[k] != tk[k])
        type_changed = sorted(k for k in common if not k.startswith("ivar ") and bk[k] != tk[k])
        print(f"{name}: base {len(bk)} target {len(tk)} only-base {len(only_base)} only-target {len(only_target)} "
              f"type-changed {len(type_changed)} ivar-changed {len(ivar_moved)}")
        for k in type_changed:
            print(f"    type changed: {k}")
        lost = names(only_base, "required")
        if lost:
            print("    required only in base:", ", ".join(lost))
        new = names(only_target, "required")
        if new:
            if name in DEVICE_PROTOCOLS:
                missing = [m for m in new if m not in device_methods]
                print(f"    required only in target: {len(new)}, not implemented by _MTLDevice: {', '.join(missing) or 'none'}")
            else:
                print("    required only in target (the bundle object must implement):", ", ".join(new))
        for k in ivar_moved:
            print(f"    {k}: base {bk[k].split(' type=')[0].split(' ', 2)[2]} target {tk[k].split(' type=')[0].split(' ', 2)[2]}")
    base_limits, target_limits = ivar_line(base, "_limits"), ivar_line(target, "_limits")
    same = base_limits is not None and target_limits is not None and \
        base_limits.split("type=", 1)[1] == target_limits.split("type=", 1)[1]
    print("_limits base:  ", (base_limits or "none")[:100])
    print("_limits target:", (target_limits or "none")[:100])
    print("_limits same type encoding:", same)
    holders = [c for c in FUNCTION_CLASSES if "bitcodeData" in methods_of(target, c)]
    print("bitcodeData in target:", ", ".join(holders) or "none")


if __name__ == "__main__":
    main()
