# OSX-VirtioMETAL

English | [한국어](README.md)

A project to **provide a Metal device through QEMU `virtio-vga-gl` (Venus)** to macOS guests running on OSX-KVM (QEMU/KVM). It is based on [VirtioVGA](https://github.com/good-ghost/OSX-VirtioVGA) 0.9.3 (a virtio-gpu 2D framebuffer driver and guest Vulkan).

> **Status: testing (2026-12-16, 0.16.2).** On test VMs (SIP 0x203) running macOS 13, 14, 15 or 26 (per-build differences in [docs/INSTALL.en.md](docs/INSTALL.en.md#supported-macos-builds)), allowed processes run Metal compute kernels and basic rendering. WindowServer compositing the screen with this Metal device is an **experimental feature, off by default**, turned on and off in the VirtioVGA pane of System Settings (no transparency effects, and turning it on disables AMFI). Without `vvideo_metal` the driver behaves as VirtioVGA 0.9.3. See [docs/METAL.en.md](docs/METAL.en.md) for how to turn it on and its limitations.

## Goals and stages

| Stage | Content | Status |
| ----- | ------- | ------ |
| Base | 2D framebuffer, resolutions and VRAM, guest Vulkan (Venus, off by default) | Done in VirtioVGA 0.9.3 |
| P9 → M6 | Investigate Metal device discovery, bundle load conditions, kernel interface and AIR format; design; go/no-go decision | Done (2026-12-04): conditional go |
| P10 to P13 → M7 | Metal device, buffers, command queue and compute kernels in an allowed process (including an AIR→SPIR-V converter) | Done (2026-12-05): AC-14 to 18 pass |
| P14 to P24 → M8, M9 | WindowServer compositing: render pipelines, textures, IOSurfaces, converter extensions, stability tests | Done (2026-12-08): M9 partially achieved (AC-19, 21, 22 pass; AC-20 transparency effects not achievable). Experimental, off by default |
| P25 | Settings pane, host recovery script, window size agent display name, license notices | Done (2026-12-08) |
| P26 | Red rectangle during boot removed (the first screen opens black), performance measurement and improvements (buffer memory reuse, skipping uploads of unchanged IOSurfaces), shader feature survey, distribution bundle | Done (2026-12-10): mode switch GPU average 26.6 → 1.6 ms |
| P27 | Atomics and SIMD-group functions (SIMD width 32), a Metal allow list for apps opened from Finder (`metal-apps.sh`), depth textures, gradient sampling and 8/16-bit writes, tools on a boot with the driver off, the boot flicker moved to just before login, a new macOS build survey | Done (2026-12-11): Support for macOS 13, 14 and 26 is in the next phase (P28) |
| P28 | Support for macOS 13.7.8, 14.8.9 and 26.7.3 (polling interrupts on 13 and 14, AIR v28 and 13/14 shader forms), a supported build list and the builds allowed for the compositing switch (15.8.3 only), a fix to keeping the boot screen, pkg install on a new VM with SIP on, fewer unsubmitted command buffers on mode switches with the switch on | Done (2026-12-12) |
| P29 | 13.7.8 and 14.8.9 added to the builds allowed for WindowServer compositing, memory mapping failures and screen stalls with compositing on fixed, compatibility of allowed apps (uneven grids, reflection, shared events, array and cube textures, MPSGraph, the API validation layer), `display-modes.sh` to show HiDPI and 1:1 resolutions together, a script for checking new macOS builds | Done (2026-12-14): 26.7.3 is not allowed because WindowServer crashes with compositing on |
| P30 | More Metal features for apps (BC compressed textures, cube arrays, texture buffers, depth clamp, line fill, MSAA, occlusion queries, parallel render encoders, argument buffers Tier 1), shorter completion latency on 13 and 14 (about 15 → 9 ms), guidance on the configuration behind the shutdown and restart hang (`VirtualSMC` together with `isa-applesmc`), settings pane layout fix, support for 15.8.4 and 26.7.4 | Done (2026-12-15): 26.7.4 is not allowed either, because WindowServer crashes with compositing on |
| P31 | Investigation of the macOS 26 WindowServer compositing crash (it crashes in Core Animation's transient surface tracking when menu bar items attach at the start of the login session, and driver-side changes did not prevent it), `opencore-setup.sh` no longer lowers SIP 0x203 on test VMs | Done (2026-12-16): Compositing stays not allowed on 26 |
| P32 | More Metal features for apps (timestamp counters, indirect command buffers, compute function tables, ASTC LDR, 3D BC and `Depth24Unorm_Stencil8`, multiple viewports, layered rendering, tessellation) | Done (2026-12-16): first public version `v0.16.2` (no binary release) |
| P33 | Transparency effects (Dock blur, menu bar) revisited: new evidence from SDKs, public symbols and Info.plists, plus an observation experiment | Decided (2026-12-17): even with new evidence there is no way to implement them within NFR-020, so they are confirmed as a known limitation. Paths that need binary analysis are candidates for a separate project |

The structure has three parts. The kernel (kext) publishes an `IOAccelerator` service for Metal, a user-space Metal bundle implements the Metal API on top of Venus Vulkan, and a converter turns Metal shaders (AIR/metallib) into SPIR-V. Metal is enabled only with the boot-arg `vvideo_metal=1` (off by default).

## Principles

- **MIT license.** Apple private interfaces are analyzed independently, based only on public symbols, `Info.plist`, SDK headers and run-time observation, with the evidence recorded in `docs/METAL-ANALYSIS.md`. Decompiled code is not carried over. Venera and NullMoth code and headers are neither read nor used (REQUIREMENT NFR-017, NFR-020).
- External libraries are used only under licenses that can be distributed with MIT (NFR-021).
- Metal tests run only on a disposable qcow2 overlay.

## Target environment

- macOS 13.7.8 `22H730`, 14.8.9 `23J631`, 15.8.3 `24H241`, 15.8.4 `24H326`, 26.7.3 `25G342` and 26.7.4 `25G429` (x86_64, per-build differences in [INSTALL](docs/INSTALL.en.md#supported-macos-builds)), OpenCore, SIP `csr-active-config` 0x201 (0x203 on test VMs where the Metal bundle is installed)
- QEMU 10.0.13, virglrenderer 1.1.0, `-device virtio-vga-gl,venus=on,blob=on,hostmem=256M`, GTK display (`gl=on`)
- Example host VM configuration: [docs/OSX-KVM/](docs/OSX-KVM/). To use 3D and Metal under libvirt (virt-manager), add `seccomp_sandbox = 0` to the host `/etc/libvirt/qemu.conf` and restart the daemon, then put `<seclabel type='none' model='apparmor'/>`, shared memory (`memfd`), SPICE GL with a `virtio` 3D video device, and the `blob`, `venus` and `hostmem` properties in `<qemu:override>` in the XML ([NEW-VM-INSTALL](docs/NEW-VM-INSTALL.en.md) §1.2)

## Build

```bash
scripts/build.sh
```

```bash
scripts/test.sh
```

For the guest Vulkan (Mesa) build, follow [docs/VULKAN.en.md](docs/VULKAN.en.md). The Metal bundle is built with `scripts/build-bundle.sh release` and needs Mesa and LLVM first ([docs/INSTALL.en.md](docs/INSTALL.en.md) §10.1). Xcode (command line tools, macOS SDK) is required.

## Documents

| Document | Content |
| -------- | ------- |
| [docs/METAL.en.md](docs/METAL.en.md) | Metal guide: what works, turning it on, limitations, diagnostics, rollback |
| [docs/REQUIREMENT.en.md](docs/REQUIREMENT.en.md) | Requirements v4.33 (Metal: §2.7, §5.10) |
| [docs/METAL-DESIGN.en.md](docs/METAL-DESIGN.en.md) | Metal driver design (K2 default, M6 decision) |
| [docs/PROJECT-PLAN.en.md](docs/PROJECT-PLAN.en.md) | Project plan and progress (P0 to P8 VirtioVGA record, P9 to P33 Metal) |
| [docs/VENUS-DESIGN.en.md](docs/VENUS-DESIGN.en.md) | Venus transport design |
| [docs/VULKAN.en.md](docs/VULKAN.en.md) | Guest Vulkan usage and limitations |
| [docs/INSTALL.en.md](docs/INSTALL.en.md) | Development install and replacement, settings, rollback |
| [docs/NEW-VM-INSTALL.en.md](docs/NEW-VM-INSTALL.en.md) | Installing the VirtioVGA pkg on a new VM |
| [docs/DEBUGGING.en.md](docs/DEBUGGING.en.md) | Status queries, logs, panic analysis |
| [docs/MACOS-PATCH.en.md](docs/MACOS-PATCH.en.md) | macOS guest configuration record |

Documents directly under `docs/` have an English version (`*.en.md`) in the same folder. `docs/phases/` and `docs/work-items/` are Korean only.

The public repository does not include the Apple private interface analysis record (`docs/METAL-ANALYSIS.md`), the per-stage decision materials (`docs/work-items/`) or the detailed phase plans (`docs/phases/`). Mentions of `MA-` items, decision materials and phase plans in other documents refer to these unpublished records.

## Directories

| Path                | Purpose                                                      |
| ------------------- | ------------------------------------------------------------ |
| `kext/`             | Main driver source. `kext/include/vv/` is kernel-independent logic (unit-tested) |
| `bundle/`           | Source of the Metal bundle `VirtioMetal.bundle` (Metal API on top of Venus Vulkan) |
| `converter/`        | Shader converter `libvvair2spv` (AIR→SPIR-V), LLVM build scripts, unit tests |
| `kext-helper/`      | IONDRV blocker helper kext (OpenCore injection)              |
| `mesa/`             | Guest Vulkan (Mesa Venus) backend, patches, build and test scripts |
| `tools/`            | User-space tools (`vvstat`, `vvrender`, `vvresize`)          |
| `packaging/`        | Install package build, OpenCore setup and removal scripts, WindowServer compositing switch script |
| `prefpane/`         | Settings pane `VirtioVGA.prefPane` (System Settings)          |
| `scripts/`          | Build, tests, measurements, environment collection, panic summary, host recovery script (`scripts/host/`) |
| `tests/`            | Unit tests (`scripts/test.sh`), Metal hardware tests (`tests/metal/`) |
| `docs/`             | Requirements, plans, designs, install and debugging documents |


## Before you use it

- **This is testing-stage software.** The kernel driver and the Metal bundle affect the VM's display and boot. Use a test VM, and make a copy of the VM disk on the host before installing or changing settings ([docs/INSTALL.en.md](docs/INSTALL.en.md) §7).
- **It lowers security settings.** Installing the Metal bundle needs SIP 0x203 (file system protection off), and turning on WindowServer compositing (experimental) turns off AMFI (system-wide code signing checks). By default neither is used ([docs/METAL.en.md](docs/METAL.en.md) §8).
- **The binaries are unsigned.** The kext, bundle, settings pane and agent have no Apple developer signature or notarization.
- **It uses private interfaces.** For interoperability, the Metal driver uses macOS interfaces that are not public. The analysis is limited to public symbols, SDK headers, run-time observation and Objective-C runtime metadata; no disassembled code is used (REQUIREMENT NFR-020, docs/METAL-ANALYSIS.en.md). A Metal device is created only on the macOS builds that were checked ([INSTALL](docs/INSTALL.en.md#supported-macos-builds)), not on other builds.
- It is provided **without warranty** under the MIT license. You use it at your own risk.
- Please report security problems as described in [SECURITY.en.md](SECURITY.en.md), not in public issues.

## Related project

[VirtioVGA](https://github.com/good-ghost/OSX-VirtioVGA) is the virtio-gpu **2D framebuffer driver** this project is based on (no Metal). The 2D improvements made here (boot screen, support for macOS 13, 14 and 26, the settings pane, the window-resize agent name) were brought into VirtioVGA 0.9.4, and VirtioVGA distributes its installer package (binaries) through GitHub releases. Both projects use the same kext name (`VirtioVGA.kext`), so install only one of them in a VM. Use VirtioVGA if you do not need Metal.

## Trademarks

Apple, macOS, Metal and Mac are trademarks of Apple Inc., registered in the U.S. and other countries. Vulkan and SPIR-V are (registered) trademarks of the Khronos Group Inc. This project is not affiliated with, endorsed by or sponsored by Apple Inc. or the Khronos Group. The marks are used only to identify compatibility targets.

## License

MIT — [LICENSE](LICENSE)

The build outputs include Mesa (Venus Vulkan driver) and LLVM, and their copyright notices and full license texts are shipped with the distributed files. The components and where the notices are are listed in [THIRD-PARTY-NOTICES.en.md](THIRD-PARTY-NOTICES.en.md). After installation they are also shown in System Settings > VirtioVGA > **Licenses…**.
