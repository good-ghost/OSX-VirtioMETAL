#!/usr/bin/env python3
"""배포물에 넣을 제3자 고지 모음(THIRD-PARTY-NOTICES.txt)을 만든다 (라이선스 점검, 2026-12-08).

번들 VirtioMetal.bundle에는 Mesa Venus ICD(libvulkan_virtio.dylib)와 정적으로 링크한 LLVM이 들어 있다. 두 프로젝트의
라이선스(MIT, Apache-2.0 WITH LLVM-exception 등)와 그 안에 섞인 다른 라이선스(BSD, Boost, zlib, Unicode 등)는
바이너리를 배포할 때 저작권 표기와 허가문을 함께 주라고 요구한다. 이 스크립트는 실제 빌드에 쓰인 파일에서 그것을 모은다.

- Mesa: ninja의 의존성 기록으로 ICD를 이루는 오브젝트의 소스·헤더를 찾는다. SPDX 표기가 있으면 Mesa licenses/의 전문과
  저작권 줄을, 없으면 파일 머리말(라이선스 문구)을 같은 내용끼리 묶어 한 번씩 넣는다.
- LLVM: LICENSE.TXT 전문과, 번들에 링크되는 Support 라이브러리 안 제3자 코드(xxhash, regex, strlcpy, ConvertUTF, MD5)의
  원래 고지를 넣는다.
- 이 프로젝트의 LICENSE(MIT)를 맨 앞에 둔다.

사용: third-party-notices.py --project-license LICENSE --mesa-src <src/vvideo> --mesa-build <build/vvideo-release>
          --ninja <ninja> --llvm-src <llvm-air/src/llvm> --out <THIRD-PARTY-NOTICES.txt>
"""
import argparse
import collections
import os
import re
import subprocess
import sys

ICD_TARGET = "src/virtio/vulkan/libvulkan_virtio.dylib"
SOURCE_SUFFIXES = (".c", ".cc", ".cpp", ".h", ".hpp", ".inc", ".S")
SPDX_RE = re.compile(r"SPDX-License-Identifier:\s*([A-Za-z0-9.+()\- ]+?)\s*(?:\*/|$)", re.M)
COPYRIGHT_RE = re.compile(r"^[\s*/#!]*(?:\*\*\s*)?(Copyright\b.*?)\s*(?:\*/)?\s*$", re.M | re.I)
# 머리말로 보는 범위: 파일 앞부분의 첫 주석 덩어리
HEADER_LINES = 80
# LLVM Support 안 제3자 코드(번들에 링크되는 것, nm으로 확인한 범위)와 고지 위치
LLVM_THIRD_PARTY = [
    ("xxhash (lib/Support/xxhash.cpp)", "lib/Support/xxhash.cpp"),
    ("Henry Spencer regex (lib/Support/regcomp.c 등)", "lib/Support/COPYRIGHT.regex"),
    ("OpenBSD strlcpy (lib/Support/regstrlcpy.c)", "lib/Support/regstrlcpy.c"),
    ("Unicode ConvertUTF (lib/Support/ConvertUTF.cpp)", "lib/Support/ConvertUTF.cpp"),
    ("MD5 (lib/Support/MD5.cpp)", "lib/Support/MD5.cpp"),
]
RULE = "=" * 78


def run(args, cwd):
    return subprocess.run(args, cwd=cwd, check=True, capture_output=True, text=True).stdout


def icd_files(mesa_src, mesa_build, ninja):
    """ICD를 만드는 데 쓰인 Mesa 소스 트리 안의 파일(소스·헤더)."""
    inputs = run([ninja, "-t", "inputs", ICD_TARGET], mesa_build).split()
    objects = [i for i in inputs if i.endswith(".o")]
    files = set(i for i in inputs if i.endswith(SOURCE_SUFFIXES))
    deps = run([ninja, "-t", "deps"] + objects, mesa_build)
    for line in deps.splitlines():
        if line.startswith("    "):
            files.add(line.strip())
    src_root = os.path.realpath(mesa_src)
    result = set()
    for f in files:
        path = os.path.realpath(os.path.join(mesa_build, f))
        if path.startswith(src_root + os.sep) and os.path.isfile(path):
            result.add(os.path.relpath(path, src_root))
    if not result:
        sys.exit("third-party-notices: no Mesa files found for %s" % ICD_TARGET)
    return sorted(result)


def read(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()


LICENSE_WORDS = re.compile(r"(?i)copyright|permission|licen|redistribut|public domain|warrant")
# 머리말이 없는 BLAKE3 사본(Mesa src/util/blake3, README 참고)의 원래 라이선스. 상류 BLAKE3는 CC0-1.0, Apache-2.0,
# Apache-2.0 WITH LLVM-exception 가운데 고를 수 있다(https://github.com/BLAKE3-team/BLAKE3).
BLAKE3_NOTE = ("BLAKE3 (https://github.com/BLAKE3-team/BLAKE3) is dual-licensed: CC0 1.0 Universal, or Apache License 2.0, "
               "or Apache License 2.0 with LLVM exceptions. It is used here under CC0 1.0; the Apache-2.0 text is included above.")


def header_block(text):
    """파일 앞부분에서 라이선스 문구가 있는 첫 주석 덩어리(/* */, //, # 줄)를 돌려준다. 없으면 첫 주석 덩어리."""
    lines = text.splitlines()[:HEADER_LINES]
    blocks, start = [], 0
    while start < len(lines):
        block, end = one_block(lines, start)
        if block:
            blocks.append(block)
        start = max(end, start + 1)
    for block in blocks:
        if LICENSE_WORDS.search(block):
            return block
    return blocks[0] if blocks else ""


def one_block(lines, start):
    """start 줄부터 시작하는 주석 덩어리와 그다음 줄 번호. 주석이 아니면 빈 문자열."""
    block, inside, i = [], False, start
    for i in range(start, len(lines)):
        line = lines[i]
        s = line.strip()
        if inside:
            block.append(line)
            if "*/" in s:
                return "\n".join(block), i + 1
            continue
        if s.startswith("/*"):
            block.append(line)
            if "*/" in s[2:]:
                return "\n".join(block), i + 1
            inside = True
        elif s.startswith(("//", "#")) and not re.match(r"#\s*(include|if|define|pragma|endif|else|elif|undef|error)", s):
            block.append(line)
        else:
            return "\n".join(block), i + (1 if not block else 0)
    return "\n".join(block), len(lines)


def license_text_of(block):
    """머리말에서 저작권 줄과 꾸밈을 뺀 라이선스 문구(같은 문구끼리 묶으려고)."""
    out = []
    for line in block.splitlines():
        s = re.sub(r"^[\s/*#!]+", "", line).rstrip(" */")
        if not s or re.match(r"(?i)copyright\b|\(c\)|all rights reserved", s) or "©" in s:
            continue
        out.append(s)
    return "\n".join(out).strip()


def mesa_section(mesa_src, files):
    spdx_files = collections.defaultdict(list)
    other = collections.defaultdict(list)  # 라이선스 문구 → 파일들
    copyrights = set()
    no_header = []
    blake3 = []
    for rel in files:
        if rel.startswith("src/util/blake3/"):
            blake3.append(rel)
            continue
        text = read(os.path.join(mesa_src, rel))
        head = "\n".join(text.splitlines()[:HEADER_LINES])
        for c in COPYRIGHT_RE.findall(head):
            copyrights.add(re.sub(r"\s+", " ", c).strip())
        ids = SPDX_RE.findall(head)
        if ids:
            for i in ids:
                spdx_files[i.strip()].append(rel)
            continue
        lic = license_text_of(header_block(text))
        if re.search(r"(?i)permission|licen|redistribut|public domain|warrant", lic):
            other[lic].append(rel)
        else:
            no_header.append(rel)
    out = [RULE, "Mesa 3D (Venus Vulkan driver, Contents/Frameworks/libvulkan_virtio.dylib)", "https://mesa3d.org", RULE, ""]
    out.append("The ICD is built from the Mesa source files listed below (as recorded by the build system).")
    out.append("Most of Mesa is under the MIT license. Files that state another license are grouped below.\n")
    out.append("--- Copyright notices found in these files ---\n")
    out.extend(sorted(copyrights))
    for spdx in sorted(spdx_files):
        out += ["", "--- SPDX-License-Identifier: %s (%d files) ---" % (spdx, len(spdx_files[spdx]))]
        out += ["  " + f for f in spdx_files[spdx]]
        for part in re.split(r"\s+(?:OR|AND|WITH)\s+|[()]", spdx):
            part = part.strip()
            lic_path = os.path.join(mesa_src, "licenses", part)
            if part and os.path.isfile(lic_path):
                out += ["", read(lic_path).rstrip()]
    for lic, rels in sorted(other.items(), key=lambda kv: (-len(kv[1]), kv[0])):
        out += ["", "--- License text as stated in the source header (%d files) ---" % len(rels)]
        out += ["  " + f for f in rels]
        out += ["", lic]
    if blake3:
        out += ["", "--- BLAKE3 (%d files) ---" % len(blake3)]
        out += ["  " + f for f in blake3]
        out += ["", BLAKE3_NOTE]
    if no_header:
        out += ["", "--- Files without their own license header (Mesa project, MIT per Mesa docs/license.rst; vv_render_api.h comes from this project, MIT) ---"]
        out += ["  " + f for f in no_header]
    return out


def comment_text(path):
    text = read(path)
    if path.endswith(".regex"):
        return text.rstrip()
    block = header_block(text)
    return "\n".join(re.sub(r"^\s*(/\*+|\*/|\*|//)\s?", "", l).rstrip(" */") for l in block.splitlines()).strip()


def llvm_section(llvm_src):
    out = [RULE, "LLVM (statically linked into Contents/MacOS/VirtioMetal: Support, Core, BitReader and related libraries)",
           "https://llvm.org", RULE, "", read(os.path.join(llvm_src, "LICENSE.TXT")).rstrip()]
    for title, rel in LLVM_THIRD_PARTY:
        out += ["", "--- %s ---" % title, "", comment_text(os.path.join(llvm_src, rel))]
    return out


def main():
    p = argparse.ArgumentParser()
    for name in ("project-license", "mesa-src", "mesa-build", "ninja", "llvm-src", "out"):
        p.add_argument("--" + name, required=True)
    a = p.parse_args()
    files = icd_files(a.mesa_src, a.mesa_build, a.ninja)
    out = ["Third-party notices for OSX-VirtioMETAL (VirtioVGA) binaries", "",
           "This file collects the copyright notices and license texts that must accompany the binaries.",
           "Apple, macOS, Metal and other Apple marks are trademarks of Apple Inc. This project is not affiliated with,",
           "endorsed by or sponsored by Apple Inc. Vulkan is a registered trademark of the Khronos Group Inc.", "",
           RULE, "OSX-VirtioMETAL / VirtioVGA (kext, bundle, tools, settings pane)", RULE, "",
           read(a.project_license).rstrip(), ""]
    out += mesa_section(a.mesa_src, files) + [""]
    out += llvm_section(a.llvm_src) + [""]
    with open(a.out, "w", encoding="utf-8") as f:
        f.write("\n".join(out) + "\n")
    print("wrote %s (%d Mesa files)" % (a.out, len(files)))


if __name__ == "__main__":
    main()
