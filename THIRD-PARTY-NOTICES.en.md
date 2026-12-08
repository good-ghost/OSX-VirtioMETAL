# Third-party components and notices

English | [한국어](THIRD-PARTY-NOTICES.md)

The source of this project (OSX-VirtioMETAL, VirtioVGA) is under the [MIT license](LICENSE). This document lists the third-party components included in the build outputs and where their notices are in the distributed files. The full notices are collected at build time by `scripts/make-notices.sh` from the files actually used, into `THIRD-PARTY-NOTICES.txt`.

## Third-party code in the distributed files

| Component | Location | License | Notices |
| --------- | -------- | ------- | ------- |
| Mesa 3D, Venus Vulkan driver (`libvulkan_virtio.dylib`) | `VirtioMetal.bundle/Contents/Frameworks` | Mostly MIT. Some files are Apache-2.0 (Khronos headers), BSL-1.0 (C11 threads), BSD-2-Clause (xxhash), BSD (softfloat), zlib, SGI Free Software License B, public domain, BLAKE3 (CC0-1.0 elected) | Mesa section of `THIRD-PARTY-NOTICES.txt`: copyright notices and full license texts of the 470 files used (Mesa `licenses/` texts for SPDX-tagged files, header text otherwise) |
| LLVM (Support, Core, BitReader and related, statically linked) | `VirtioMetal.bundle/Contents/MacOS/VirtioMetal` | Apache-2.0 WITH LLVM-exception. Third-party code inside: xxhash (BSD-2-Clause), Henry Spencer regex (BSD), OpenBSD strlcpy (ISC), ConvertUTF (Unicode), MD5 (public domain) | LLVM section of `THIRD-PARTY-NOTICES.txt`, `LLVM-LICENSE.TXT` |

Where the notices are:

- `VirtioMetal.bundle/Contents/Resources/THIRD-PARTY-NOTICES.txt` (plus `MESA-LICENSE.rst`, `LLVM-LICENSE.TXT`)
- Install package: `/Library/Application Support/VirtioVGA/LICENSE`, `THIRD-PARTY-NOTICES.txt`
- Settings pane: System Settings > VirtioVGA > **Licenses…** button (`THIRD-PARTY-NOTICES.txt` inside the pane bundle)

The kext, helper kext, settings pane, window size agent, `vvstat` and scripts consist only of this project's code (linked only against macOS system frameworks).

## Not included in the distributed files

| Component | Where it is used | Note |
| --------- | ---------------- | ---- |
| Vulkan headers (Khronos, Apache-2.0 and MIT) | Included when building the bundle | Declarations only |
| Apple SDK, Xcode, Metal compiler | Build | Not redistributed. Test fixtures (`converter/tests/fixtures`) are this repository's `.metal` sources compiled by the Apple Metal compiler |
| QEMU, virglrenderer, OpenCore, OSX-KVM | Host and boot environment | Under their own licenses. Not in this repository |
| Apple shaders (WindowServer, QuartzCore) | Analysis (METAL-ANALYSIS) | Not in the repository (NFR-020; bitcode collected at run time is kept outside the repository) |
| Mesa source | One patch in `mesa/patches/` | A patch that modifies Mesa Venus files (MIT). No new files |

## Trademarks

Apple, macOS, Metal and Mac are trademarks of Apple Inc., registered in the U.S. and other countries. Vulkan and SPIR-V are (registered) trademarks of the Khronos Group Inc. This project is not affiliated with, endorsed by or sponsored by Apple Inc. or the Khronos Group. The marks are used only to identify compatibility targets.
