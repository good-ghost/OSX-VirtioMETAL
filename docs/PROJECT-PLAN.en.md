# OSX-VirtioMETAL Project Plan (based on VirtioVGA)

English | [한국어](PROJECT-PLAN.md)

| Item      | Content                                           |
| --------- | ------------------------------------------------- |
| Baseline document | [REQUIREMENT.md](REQUIREMENT.en.md) v3.1 (2026-12-05) |
| Written   | 2026-11-23                                        |

## 1. Overview

Build a 2D framebuffer kext that drives the QEMU `virtio-vga` (`1af4:1050`) device in an OSX-KVM guest (macOS 15.8.3, x86_64). Currently the generic `IONDRVFramebuffer` uses a single 1280×800 mode and reports VRAM as "3 MB". This driver solves resolution selection (up to 2560×1600, including HiDPI) and the VRAM display (128 MiB).

Venus/Vulkan was done in P7 and P8 as an optional feature (REQUIREMENT v1.5 §5.9, [design](VENUS-DESIGN.en.md)).

**From v2.0 (2026-12-04) this repository is OSX-VirtioMETAL.** P0 to P8 are the record up to VirtioVGA 0.9.3. P9 to P13 build a Metal driver on top of Venus; the first goal (M7) is using a Metal device and compute in an allowed process. WindowServer compositing (Sequoia wallpaper, transparency effects) is planned separately after M7 (REQUIREMENT v2.0 §2.7, §5.10, Q-12). (v3.1, 2026-12-05) M7 ended with v0.10.0, and the goal of M8 is WindowServer compositing. P14 investigates and designs how WindowServer would use the device, and the user decides whether to continue (M8). The compositing implementation phases (P15 on) are planned from that decision.

## 2. Schedule

No deadline or overall duration constraint was given. Only man-day estimates for a single developer are listed. Kernel debugging makes up a large share of the work, so the actual effort may be longer.

| Phase | Name                 | WIs   | Man-day | Cumulative | Milestone                                  |
| ----- | -------------------- | ----- | ------- | ----- | ------------------------------------------ |
| P0    | Development environment | 8  | 8.0     | 8.0   |                                            |
| P1    | virtio transport layer | 7   | 10.0    | 18.0  |                                            |
| P2    | 2D single-mode output | 10   | 12.5    | 30.5  | **M1**: the driver outputs the screen through virtio-gpu |
| P3    | Modes and VRAM       | 9     | 11.5    | 42.0  | **M2**: resolution selection + VRAM display (core goal) |
| P4    | Cursor, power, optimization | 5 | 7.0  | 49.0  |                                            |
| P5    | Stabilization and documentation | 10 | 9.5 | 58.5 | **M3**: stable version (passes AC-01~09) |
| P6    | Extensions (optional, Could) | 2 | 4.5 | 63.0  |                                            |
| P7    | Venus kernel transport (optional) | 10 | 19.0 | 82.0 | **M4**: kernel transport complete (AC-10 to 12) |
| P8    | Guest Vulkan (optional) | 4  | 13.0    | 95.0  | **M5**: guest Vulkan (AC-13)               |
| P9    | Metal investigation and design | 6 | 13.0 | 108.0 | **M6**: Metal design approved, go/no-go — conditional go (2026-12-04) |
| P10   | Kernel Metal support | 4 | 9.5 | 117.5 | Done (2026-12-04) |
| P11   | Metal bundle basics | 11 | 23.0 | 140.5 | Done (2026-12-04) |
| P12   | AIR→SPIR-V converter | 8 | 19.5 | 160.0 | Done (2026-12-04) |
| P13   | Metal compute integration tests | 5 | 9.5 | 169.5 | **M7**: Metal device + compute (AC-14 to 18) — done (2026-12-05, `v0.10.0`) |
| P14   | WindowServer investigation and design | 10 | 30.5 | 200.0 | **M8**: WindowServer compositing design and go/no-go decision — done (2026-12-05, "A' continue in stages") |
| P15   | WindowServer compositing stage 1: first frame | 7 | 29.0 | 229.0 | **M9a**: decide the next stage after seeing the first frame and the display output path — done (2026-12-06, decision B: converter work, then retest) |
| P16   | WindowServer compositing stage 2: converter work and retest | 4 | 10.5 | 239.5 | **M9b**: decide the next stage from the retest result — done (2026-12-06, decision B: function-call work, then retest) |
| P17   | WindowServer compositing stage 3: converter function calls and retest | 4 | 8.0 | 247.5 | **M9c**: decide the next stage from the retest result — done (2026-12-06, decision B: fix the conversion guard, then retest) |
| P18   | WindowServer compositing stage 4: conversion guard and retest | 3 | 2.5 | 250.0 | **M9d**: decide the next stage from the retest and display observation — done (2026-12-06, first screen; decision B: fix two defects, investigate trails) |
| P19   | WindowServer compositing stage 5: defect fixes and trail investigation | 4 | 4.5 | 254.5 | **M9e**: decide the next stage from the retest after the fixes and the trail investigation — done (2026-12-07, Dock shown, stale uploads reproduced, decision B: fix stale uploads and NoCopy, then decide again) |
| P20   | WindowServer compositing stage 6: stale IOSurface uploads and NoCopy buffers | 7 | 8.5 | 263.0 | **M9f**: decide the next stage from the retest after fixing the two causes — done (2026-12-07, desktop stays, decision B: narrow down with render state records and reproduction, then fix) |
| P21   | WindowServer compositing stage 7: rendering result defects | 5 | 6.5 | 269.5 | **M9g**: decide the next stage from the retest after fixing with records and reproduction — done (2026-12-07, black boxes behind text and login breakage fixed, decision B: reproduce and fix the material path) |
| P22   | WindowServer compositing stage 8: material path | 5 | 6 | 275.5 | **M9h**: decide the next stage from the retest after fixing the material path — done (2026-12-08, 0 bundle errors, material defects point to the display output path, decision B: investigate the display output path) |
| P23   | WindowServer compositing stage 9: display output path investigation | 6 | 4 | 279.5 | **M9i**: set the implementation scope and effort from the display output path investigation and decide the next stage together with the stability preview — done (2026-12-08, no way to implement the display output path within NFR-020, modal contents fixed by the alignment answer, decision A: finish M9 with the current state) |
| P24   | WindowServer compositing wrap-up: stability and defect cleanup | 6 | 5 | 284.5 | **M9**: judge the current WindowServer compositing with AC-19, 21, 22 and decide distribution, real use (Q-06, Q-27) and the next stage — done (2026-12-08, AC-19, 21, 22 passed, M9 partially achieved, decisions: v0.11.0, M7 default, settings pane and recovery script) |
| P25   | Wrap-up: settings pane, recovery script, release | 7 | 6.5 | 291.0 | **v0.11.0**: add the settings pane, recovery script and agent display name, then `main` merge and `v0.11.0` — done (2026-12-08, `v0.11.0`, with license notices, source made public, GitHub release) |
| P26   | Deferred items: boot logo, performance, shaders, binary release | 13 | 17.0 | 308.0 | **v0.12.0**: boot logo fix, performance measurement and improvements, shader features in use, distribution bundle (attaching is the user's decision), then `main` merge and `v0.12.0`. WI-26.007 and 008 cancelled (4 man-days, user decision 2026-12-09) — done (2026-12-10, `v0.12.0`, mode switch GPU average 26.6 → 1.6 ms, no binary release, source published, GitHub release) |
| P27   | Compute usability, tool polish, shader resumption, new macOS build survey | 12 | 17.0 | 325.0 | **v0.13.0**: atomics and SIMD-group functions, allowing apps opened from Finder, tools on a boot with the driver off, remaining shader features, a new macOS build survey (widening support is the user's decision), then `main` merge and `v0.13.0` WI-27.007 cancelled (2 man-days, user decision 2026-12-10) — done (2026-12-11, `v0.13.0`, no binary release. Support for 13, 14, 15 and 26 in P28) |
| P28   | Supported build expansion and install and screen defect fixes | 13 | 18.5 | 343.5 | **v0.14.0**: support for four builds (13, 14, 15, 26; Q-31 if blocked), fixes for the boot screen hold and the pkg install on a new VM, fewer unsubmitted command buffers with the switch on, per-build regressions, then `main` merge and `v0.14.0` — done (2026-12-12, `v0.14.0`, no binary release) |
| P29   | Wider switch, mapping failures and performance, allowed-app compatibility, remaining defects | 19 | 27.5 | 371.0 | **v0.15.0**: per-build switch-on tests to open compositing on 13, 14 and 26 (Q-32), mapping failures and screen processing time with the switch on (Q-33), allowed-app compatibility (`supportsFamily:`, reflection, non-uniform threadgroups, Q-34), the disappearing 1:1 mode, the 13/14 default device, S3 on 26 and a script for adding builds, then `main` merge and `v0.15.0` — done (2026-12-14, `v0.15.0`, no binary release) |
| P30   | More Metal features for apps, shutdown hang, GPU job latency, installation and maintenance | 16 | 24.5 | 395.5 | **v0.16.0**: restart hang rate and VM configuration comparison (Q-35), QEMU 11 comparison (Q-36) and lower completion latency, BC textures, cube arrays, MSAA, occlusion queries and argument buffers (Q-37), uninstall and settings pane check, new macOS builds (Q-38), distribution decision (Q-39), then `main` merge and `v0.16.0` — done (2026-12-15, `v0.16.0`, no binary release. The QEMU 11 comparison WI-30.003 is deferred) |
| P31   | Allowing WindowServer compositing on 26 | 7 | 9.5 | 405.0 | **v0.16.1**: investigation of the 26 compositing crash (the condition is menu bar elements at the start of the login session, no driver-side mitigation), Q-40 C (26 not allowed), `opencore-setup.sh` keeps SIP 0x203 — done (2026-12-16, `v0.16.1`, no binary release) |
| P32   | More Metal features for apps | 9 | 15.0 | 420.0 | **v0.16.2**: more Metal features for allowed apps (timestamp counters, indirect command buffers, compute function tables, ASTC LDR, 3D BC and D24S8, multiple viewports, layered rendering, tessellation) — done (2026-12-17, `v0.16.2`, no binary release) |
| P33   | Transparency effects (Dock blur, menu bar) revisited | 5 | 9.0 | 429.0 | transparency effects revisited (new evidence survey, observation experiment), Q-42 decided (known limitation, binary analysis is a candidate for OSX-VirtioMETAL2) — done (2026-12-17, no 0.30.0 release because the only code change is observation test bits) |
| Total |                      | 261   | 429.0   |       |                                            |

## 3. Working rules

- When a WI is finished: build and unit tests pass → mark `[X]` in the checklist and status table → commit. Detailed rules are in CLAUDE.md (Korean).
- Every step that installs the kext in the VM and boots it requires user confirmation each time. Before installing, check the rollback path (WI-0.003).
- WI IDs are not changed or reused. Inserted work uses a derived ID such as `WI-2.004b`.
- (v2.0) Facts about Apple private interfaces are first written in `docs/METAL-ANALYSIS.md` with how they were confirmed, and only then used in code and design (NFR-020).
- (v2.0) Metal tests (installing kexts and bundles, changing security settings) happen only on an overlay. Nothing is installed on the original VM.

## 4. Work Items by Phase

### P0. Development environment

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-0.001  | Decide build system and build an empty kext         | 1.5     |
| [X]    | WI-0.002  | Confirm minimal kext loading via OpenCore injection | 1       |
| [X]    | WI-0.003  | Rollback procedure and disabling boot-arg           | 1       |
| [X]    | WI-0.004  | KDK/QEMU gdbstub debugging and panic log collection procedure | 1.5 |
| [X]    | WI-0.005  | Logging macros and log levels                       | 0.5     |
| [X]    | WI-0.006  | User-space unit test harness                        | 1       |
| [X]    | WI-0.007  | Comparison mode for the environment collection script | 0.5   |
| [X]    | WI-0.008  | virtio / virtio-gpu constant and struct headers     | 1       |

- WI-0.001
  - [X] Recorded the result of checking whether Xcode 26.3 has a kext template
  - [X] A single run of `scripts/build.sh` produces `build/VirtioVGA.kext` (exit code 0)
  - [X] `OSBundleLibraries` in `Info.plist` has the IOGraphicsFamily and IOPCIFamily dependencies
  - [X] The `kmutil libraries -p build/VirtioVGA.kext` check finishes without errors
  - [X] The build command section of CLAUDE.md is filled in
- WI-0.002
  - [X] Documented the config.plist entry that injects, via OC `Kernel > Add`, a minimal kext that only logs without matching
  - [X] After reboot, this kext appears in `kmutil showloaded`
  - [X] One start log line is left in the boot log — confirmed through the IORegistry `VVLog` instead of the unified log (WI-0.005 decision)
  - [X] SIP state is the same as before the change (`csrutil status`)
- WI-0.003
  - [X] `docs/INSTALL.md` has the procedure to disable the OC entry (`Enabled=false`) and to restore a host snapshot
  - [X] With boot-arg `-vvideooff`, `probe()` returns `nullptr`
  - [X] Booted with the boot-arg and confirmed that `IONDRVFramebuffer` stays
- WI-0.004
  - [X] Recorded the result of installing the KDK for 24H241 (or the closest build) (exactly 24H241, UUID matches)
  - [X] Wrote in `docs/DEBUGGING.md` the procedure to attach lldb to the QEMU gdbstub and set breakpoints on kext symbols — connection, kext symbols, and memory reads confirmed; breakpoint hits to be confirmed in P1, when an execution path exists. Kernel symbols are not possible because lldb 19 crashes
  - [X] Wrote down the panic report location and collection commands (`scripts/panic-summary.py`, dSYM UUID archiving)
- WI-0.005
  - [X] Log macros exist for three levels: error/info/debug
  - [X] The level can be changed by a boot-arg or an Info.plist value, and the change was confirmed in the log
- WI-0.006
  - [X] In `tests/`, `scripts/test.sh` builds and runs kernel-independent code in user space
  - [X] One example test passes, and when made to fail on purpose the exit code is non-zero
- WI-0.007
  - [X] `collect-env.sh` also collects this driver's IORegistry properties
  - [X] There is a way (script or procedure) to compare two collection results
- WI-0.008
  - [X] The virtio common, PCI capability, split virtqueue, and virtio-gpu command/response structs are in headers
  - [X] Each constant has a comment with the specification section number
  - [X] Struct sizes are verified with `static_assert` and the unit tests pass

### P1. virtio transport layer

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-1.001  | Investigate coexistence with AppleVirtIOPCITransport | 1.5    |
| [X]    | WI-1.002  | PCI capability parsing and BAR mapping              | 1.5     |
| [X]    | WI-1.003  | Device initialization and feature negotiation       | 1       |
| [X]    | WI-1.004  | split virtqueue                                     | 2       |
| [X]    | WI-1.005  | MSI-X/INTx interrupts and polling mode              | 2       |
| [X]    | WI-1.006  | Device reset handling and transport class separation | 1      |
| [X]    | WI-1.007  | Transport layer integration check (GET_DISPLAY_INFO round trip) | 1 |

- WI-1.001
  - [X] Recorded the result of investigating whether the Apple transport driver touches the device status register (initialization/reset) (status=ACK only, queues/MSI-X/features not set)
  - [X] Chose one coexistence method (leave as is / adjust matching / claim first) with rationale — A (coexist). Pushing it out by score failed because of load timing (measured). Alternative C (split the kext) recorded
  - [X] Confirmed that the decision fits REQ-003 — booted with all three services attached at the same time, screen normal. Whether the state holds after our initialization is checked in WI-1.003
- WI-1.002
  - [X] Finds all vendor capabilities (`cfg_type` 1~5) and logs BAR, offset, and length (`VVVirtioCaps`, `VVLog`)
  - [X] Unit tests that reject a capability whose range exceeds the BAR size pass (`VirtioPciLayoutTests`, `PciCapWalkTests`)
  - [X] Recorded the values found on the real device in the measurement table (matches the WI-1.001 measurements and the 0.0.9 transport layer results)
- WI-1.003
  - [X] Proceeds in the order reset → ACKNOWLEDGE → DRIVER → feature → FEATURES_OK re-check → DRIVER_OK — confirmed on the real machine up to FEATURES_OK (status 0x0B). DRIVER_OK is written after queue setup (WI-1.004), per §3.1.1
  - [X] Fails if `VIRTIO_F_VERSION_1` is absent — confirmed by unit test (the real device offers VERSION_1, so this cannot be tested on the real machine)
  - [X] Does not negotiate 3D/blob features (`VIRGL`, `RESOURCE_BLOB`, `CONTEXT_INIT`) — deny list with static_assert, unit tests
  - [X] Leaves the features offered by the device and the negotiated features in the log and IORegistry (`VVDeviceFeatures`, `VVDriverFeatures`)
- WI-1.004
  - [X] Allocates the descriptor table and the avail/used rings in DMA-capable memory and sets their addresses on the device (`VVDmaBuffer` physically contiguous single segment, `setupQueue`, both queues enabled=1)
  - [X] Ring logic unit tests including index wrap-around pass (`SplitRingTests`, 70000 round trips)
  - [X] Sets the queue size to at most the value reported by the device (`chooseQueueSize`, device max 1024 → controlq 64, cursorq 16)
- WI-1.005
  - [X] Assigns 3 MSI-X vectors (config, controlq, cursorq) and receives interrupts — macOS gives this device only 1 MSI-X source, so implemented with vector 0 shared. The completion of the first WI-1.007 command was received by MSI-X interrupt (interrupts=1, completions=1)
  - [X] With the debug option that disables MSI-X, works with INTx + ISR — **cannot be tested on this device**: there is no legacy interrupt source (only IOPCIMessagedInterruptController). The code exists, and with `vvideo_irq=1` it falls back to Poll
  - [X] With the polling-mode debug option, works without interrupts — GET_DISPLAY_INFO round trip succeeded with `vvideo_irq=2` (interrupts=0, completions=1)
- WI-1.006
  - [X] On detecting `DEVICE_NEEDS_RESET`, takes the reset and re-initialization path (forced test in polling mode) — the same recovery path was confirmed on the real machine with the external reset simulation (Lost) of boot-arg `vvideo_test_reset=1`. The NEEDS_RESET bit check is covered by unit tests (there is no way to trigger this bit in QEMU)
  - [X] The transport layer is in classes separate from the GPU code (`VirtioPciTransport`, `VirtioQueue`, `VVDmaBuffer` / GPU is `VirtioGpuDevice`)
- WI-1.007
  - [X] A `GET_DISPLAY_INFO` request and response complete one round trip and 1280×800 for scanout 0 is logged (both MSI-X and Poll)
  - [X] Booting with the kext loaded, the screen is still normal through `IONDRVFramebuffer` (no matching yet) — QEMU keeps VGA output even after receiving commands

### P2. 2D single-mode output

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-2.001  | GPU command layer (serialization, timeout, response check) | 1.5 |
| [X]    | WI-2.002  | Display info query                                  | 0.5     |
| [X]    | WI-2.003  | Framebuffer memory pool and backing                 | 1.5     |
| [X]    | WI-2.004  | 2D resource lifecycle and pixel format              | 1.5     |
| [X]    | WI-2.005  | IOFramebuffer subclass (fixed mode)                 | 2.5     |
| [X]    | WI-2.006  | Boot framebuffer replacement (matching, probe score) | 1.5    |
| [X]    | WI-2.007  | Periodic flush timer                                | 1       |
| [X]    | WI-2.008  | Failure paths and resource release                  | 1       |
| [X]    | WI-2.009  | Boot screen handover                                | 1       |
| [X]    | WI-2.010  | virtio-vga-gl compatibility test                    | 0.5     |

- WI-2.001
  - [X] Command submission is serialized one at a time (IOCommandGate + 1 command in flight; calls from the work loop thread are rejected)
  - [X] The response wait timeout is defined as a constant, and on timeout an error is returned (`kCommandTimeoutMs`=1000, recovery after kIOReturnTimeout. The real device always responds, so a timeout could not be triggered on the real machine)
  - [X] On `RESP_ERR_*`, logs the command name and arguments (real machine: `RESOURCE_UNREF arg=0xfffffff0 -> ERR_INVALID_RESOURCE_ID`)
- WI-2.002
  - [X] Reads per-scanout enabled state and preferred size and checks the `num_scanouts` upper bound (16) (if the preferred size is 0, disabled, or above 2560×1600, falls back to 1280×800, `VVPreferredMode`)
- WI-2.003
  - [X] Allocates the mode size from a memory pool capped at 128 MiB (`VVFramebuffer` 1280×800 4,096,000 bytes)
  - [X] Determined by measurement, and recorded, the memory form usable for `getApertureRange()` (whether physically contiguous) (T-01) — physically contiguous allocation; 16 MiB also succeeds right after boot; no IOMMU translation
  - [X] Builds and sends the `ATTACH_BACKING` entry list — list builder (`vv/MemEntries.hpp`); sent successfully in the WI-2.004 test pattern (1 entry, 4,096,000 bytes)
- WI-2.004
  - [X] create → attach → set_scanout → transfer → flush → detach → unref runs without errors (real machine: 10 commands succeeded, 0 timeouts)
  - [X] The color pattern (red, green, blue, white) appears correctly (AC-04, screenshot) — the user confirmed red, green, blue, white from the left in the QEMU window. A host capture was not obtained
- WI-2.005
  - [X] Implements the required `IOFramebuffer` methods and reports a single 1280×800 mode
  - [X] `setGammaTable` returns success; reports that the hardware cursor is not supported
  - [X] WindowServer draws the desktop with this framebuffer (2026-11-24, kext 0.0.23 + NdrvBlocker 0.0.1)
- WI-2.006
  - [X] In `ioreg`, this driver is attached and `IONDRVFramebuffer` is absent (AC-01)
  - [X] Recorded the chosen probe score and rationale (score 30000. However, the actual replacement is done not by the score but by AAPL,iokit-ignore-ndrv from the helper kext)
- WI-2.007
  - [X] transfer + flush runs at a default 60 Hz; the interval can be changed by configuration (0.0.24: boot-arg `vvideo_flush_ms`, `VVFlushIntervalMs=16`, flush-errors 0)
  - [X] Window movement and typing are reflected on screen (~~recording~~) — judged by the user's visual check and captures. **Recording canceled (user decision 2026-11-25)**. Guest `screencapture -V` gives a capture error
- WI-2.008
  - [X] Even when failure is injected at each initialization step via a debug option, boot continues and `IONDRVFramebuffer` remains (AC-06) — 0.0.25: `vvideo_fail=1` (transport layer), `2` (device initialization), `3` (framebuffer) all return to IONDRV, no re-blocking, no panic
  - [X] With boot-arg `-vvideooff`, boots to the existing screen (AC-05) — 0.0.25: helper kext `skipped:-vvideooff`, 0 services of the main kext, IONDRV
- WI-2.009
  - [X] Confirmed by recording that when the driver takes over the screen, the Apple logo and progress bar do not break, or break at most once — 2026-11-24 user visual check "no black interruption" ("검게 끊기지 않음") (virtio-vga-gl boot, no recording). Boot screen copy is `copied` on virtio-vga, `skipped` on gl because of a size mismatch
- WI-2.010
  - [X] Tested whether 2D output works with `-device virtio-vga-gl` + `-display gtk,gl=on` and recorded the result (2026-11-24, kext 0.0.25: VIRGL offered but not negotiated, 1600×1000 output, 0 flush errors)

### P3. Modes and VRAM

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-3.001  | Mode table calculation                              | 1       |
| [X]    | WI-3.002  | Mode switching (setDisplayMode)                     | 2       |
| [X]    | WI-3.003  | EDID negotiation, validation, and provision         | 2       |
| [X]    | WI-3.004  | Merge preferred resolution and EDID modes           | 1       |
| [X]    | WI-3.005  | Display change event handling                       | 1       |
| [X]    | WI-3.006  | HiDPI modes                                         | 1.5     |
| [X]    | WI-3.007  | Restore selected mode                               | 1       |
| [X]    | WI-3.008  | VRAM reporting                                      | 1.5     |
| [X]    | WI-3.009  | Publish driver state in IORegistry                  | 0.5     |

- WI-3.001
  - [X] Unit tests pass that keep only the REQ-040 standard modes at or below 2560×1600 that fit in the pool (vv/ModeTable.hpp, 4 tests)
- WI-3.002
  - [X] Switching to each mode in System Settings > Displays actually changes the resolution (AC-03) — 0.0.26: 1280×800→1920×1080→2560×1600, confirmed by the user, system_profiler Resolution matches
  - [X] Releases the previous resource during the switch; no panic or hang (resource 1→2→3, 0 flush errors, no panic)
- WI-3.003
  - [X] EDID length and checksum validation unit tests pass (vv/Edid.hpp, 2 tests)
  - [X] Checked and recorded whether the display key in the wallpaper store changes to a value other than `FFFFFFFF-…` — 0.0.29: new key `2043E827-27F6-C3E9-C3EF-99363AC7F093` added, display name "QEMU Monitor", VendorID 18708 (0x4914), ProductID 4660 (0x1234)
- WI-3.004
  - [X] The preferred resolution is shown as the default mode; no duplicate modes (Default flag; if equal to a standard mode, the standard ID is used; unit tests)
- WI-3.005
  - [X] Checked whether `VIRTIO_GPU_EVENT_DISPLAY` arrives when the GTK window is resized, and if it does, updates the mode list — in the gl configuration, 2 events (`VVDisplayEvents=2`), display info and EDID re-queried, mode list rebuilt once. No events with plain virtio-vga + GTK (WI-1.005). Immediate reflection in IOGraphics and automatic switching are WI-6.001
- WI-3.006
  - [X] At 2560×1600, the 1280×800 HiDPI mode appears in System Settings and can be selected — macOS provides it itself from the mode list. system_profiler "UI Looks like 1280 x 800"
- WI-3.007
  - [X] After changing the mode and rebooting, it starts in the same mode — 2560×1600 HiDPI restored as is after reboots with 0.0.27 and 0.0.28
- WI-3.008
  - [X] `IOFBMemorySize` is 128 MiB (0.0.28: 134217728)
  - [X] The VRAM display in `system_profiler` is 128 MB and this driver appears in "Kernel Extension Info" (AC-02) — VRAM 128 MB confirmed. REQ-062 was changed in v1.4 to "'No Kext Loaded' disappears and the GPU name is shown" ("'No Kext Loaded'가 사라지고 GPU 이름이 표시된다") and is met in 0.0.51: no "No Kext Loaded", title and "Chipset Model: Virtio GPU" (PCI `model` property, 2026-11-25)
  - [X] Recorded the result of investigating the property used for the VRAM display — IOGraphics sets IOFBMemorySize from the getVRAMRange length and system_profiler uses that value. Overwriting the number is ignored
- WI-3.009
  - [X] Negotiated features, number of scanouts, current mode, queue statistics, and error counts are visible in IORegistry — VVDeviceFeatures/VVDriverFeatures, VVDisplayInfo, VVCurrentMode, VVControlQueue/VVEventCounters, VVScanout

### P4. Cursor, power, optimization

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-4.001  | Hardware cursor (cursorq)                           | 2       |
| [X]    | WI-4.002  | Display sleep/wake and lock screen                  | 1.5     |
| [X]    | WI-4.003  | Minimal handling of power state requests            | 0.5     |
| [X]    | WI-4.004  | Change-detection flush                              | 2       |
| [X]    | WI-4.005  | Measure optional virtqueue features                 | 1       |

- WI-4.001
  - [X] Cursor shape and position are updated through cursorq; confirmed by recording situations where the shape changes (text input, resizing) — 0.0.40: arrow, I-beam, window edge, and link hand shapes, size (50%) and click position confirmed by the user. `VVCursor images=9 moves=330 drops=0`. No recording (guest recording not possible, same constraint as WI-2.007)
  - [X] With the option that disables the hardware cursor, works with the software cursor — boot-args `keepsyms=1 -vvideoswcursor`: `get(crsr)=0`, `VVCursor images=0 moves=0`, 0 cursorq entries, the guest cursor is drawn on screen and changes shape (confirmed by the user), no panic
- WI-4.002
  - [X] No corruption, black screen, or panic over 10 repetitions of display sleep → wake → lock screen → login (AC-09) — 0.0.36, `scripts/display-sleep-cycles.sh`: 10/10 ok, no panic, screenshot after login 2560×1600. No recording (guest `screencapture -V` not possible, same constraint as WI-2.007)
  - [X] The flush timer stops during sleep (log, statistics) — `VVDisplayPower sleeps=11 wakes=11`, `VVScanout blanks=11 flush-errors=0`, "Display output is not active." in the host window during sleep
- WI-4.003
  - [X] Responds to system sleep requests without panic (restore functionality is out of scope, REQ-054 W) — `pmset sleepnow` twice (0.0.36, 0.0.37), no panic up to sleep in both. **Wake not tested**: a VM in S3 does not wake on key input and there is no QEMU monitor (`system_wakeup`). Once it went to FullWake by itself, but the screen and driver state could not be checked because of a restart
- WI-4.004
  - [X] Confirmed by statistics that the transfer volume drops when the screen is static — 0.0.41, static screen for 30 seconds: 25,188 MiB → 0 MiB (`VVDirtyStats`)
  - [X] Measured and recorded CPU usage with change detection on and off — guest `kernel_task` 6.1% → 24.9%, host QEMU 4.2~4.9% with no difference → default off
- WI-4.005
  - [X] Measured with `INDIRECT_DESC` and `EVENT_IDX` on and off and chose defaults — **decided by analysis without an on/off comparison measurement (user approval 2026-11-25)**: both default off. Rationale: commands are sent one at a time and their completion is awaited, so there are no completions to batch notifications for (EVENT_IDX), and at most 2 slots of the 64-slot queue are used (INDIRECT_DESC). Measured 101.5 commands/s, 102 interrupts/s, 0 timeouts

### P5. Stabilization and documentation

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-5.001  | 24-hour continuous use test                         | 1.5     |
| [X]    | WI-5.002  | 100 mode switches and leak test                     | 1       |
| [X]    | WI-5.003  | Check unload/reload feasibility                     | 1       |
| [X]    | WI-5.004  | Performance measurement                             | 1       |
| [X]    | WI-5.005  | Security boundary review                            | 1       |
| [X]    | WI-5.006  | Compatibility check (Lilu/WhateverGreen, macOS 15.x) | 0.5    |
| [X]    | WI-5.007  | Before/after comparison record of wallpaper and transparency effects | 1 |
| [X]    | WI-5.008  | Status query CLI                                    | 1       |
| [X]    | WI-5.009  | Installation/operation documents and license        | 0.5     |
| [X]    | WI-5.010  | Final acceptance criteria check                     | 1       |

- WI-5.001
  - [X] 0 panics over 24 hours of general work and video playback (NFR-001), result recorded — **tested for a reduced 12 hours and accepted together with its limits (user decision 2026-11-25)**: 0.0.42, 0 new panics during 12:19 of uptime, flush-errors, timeouts, device-errors, and recoveries all 0, no change in object counts, 3 display sleep/wake cycles normal. Limits: the screen was on and in use for about 43 minutes and the rest was in display sleep; wired memory +about 299 MiB (cause not identified)
- WI-5.002
  - [X] 0 panics or hangs over 100 mode switches, no increase in memory usage (NFR-002) — 0.0.41, `scripts/mode-switch-test.sh`: 17 modes (including HiDPI), all 100 ok, original mode restored, 0 panics, 0 flush-errors, 0 timeouts. Driver object counts the same before and after (VVDmaBuffer 6, VirtioQueue 2), wired memory 487,130 → 486,970 pages
- WI-5.003
  - [X] Checked whether `kmutil unload` of the OC-injected kext works with SIP on — the target changed to the auxiliary KC (SIP 0x201). `kmutil unload` while the screen is in use: **the VM froze in a panic state** (forced power-off, no report). NdrvBlocker is in the Boot KC, so it cannot be unloaded in the first place
  - [X] If it works, all resources are released on unload and reload succeeds; if not, that fact and an alternative were left as an NFR-003 change proposal — NFR-003 changed to "replace by rebooting" (REQUIREMENT v1.3, user approval)
- WI-5.004
  - [X] Measured the CPU usage increase at 1920×1080 (goal: at most 10% of one core, NFR-004) — `kernel_task` 4.6% (1920×1080), 3.8% (1280×800) vs IONDRV 1280×800 1.2~3.4% → increase of 0.4~3.4 percentage points, within the goal. IONDRV is fixed at 1280×800, so a 1920×1080-to-1920×1080 comparison is not possible
  - [X] Compared mouse and window drag latency against IONDRV by recording (NFR-005) — user visual comparison instead of recording: "same or better" ("같거나 더 낫다"). Guest recording not possible (same constraint as WI-2.007)
- WI-5.005
  - [X] Reviewed, as a list, the locations of range checks for every value given by the host (NFR-006) — all 16 locations have checks, none missing
  - [X] Confirmed that there is no user client (NFR-007) — no subclass, `newUserClient`, or `IOUserClientClass`. The only configuration entry point is `setProperties`, which accepts root only
- WI-5.006
  - [X] Confirmed no conflicts with Lilu and WhateverGreen loaded, and that WhateverGreen does not touch this device — all of P2~P4 (mode switching, sleep, cursor) carried out with Lilu 1.6.8 and WEG 1.6.7 loaded. Lilu's device classification excludes vendor 0x1af4 (checked in source); no traces of GFX0 rename, slot, or model. No macOS 15.x update (what is offered is 26.7.3, out of scope Q-05)
- WI-5.007
  - [X] Captured, measured, and recorded the five AC-07 items before and after — 0.0.42: ① photos normal ② Sequoia still not drawn (white fallback) ③ **solid 16 px border gone, same as the original color** ④ menu bar and Dock opaque ⑤ Metal 0. ②④⑤ are out of scope (Q-12)
- WI-5.008
  - [X] The CLI in `tools/` reads and prints the IORegistry state (no user client) — `tools/vvstat.c` (built and run with `scripts/vvstat.sh`): kext version (KextManager), framebuffer attachment, 12 key states, `--log N`, `--all`. Read-only, no root needed. Exit code 0 = driver-ok. The `VVEventCounters` truncation found while running it was fixed in 0.0.42
- WI-5.009
  - [X] `docs/INSTALL.md` and `docs/DEBUGGING.md` are up to date — INSTALL: auxiliary KC installation as the main procedure, one-time OpenCore setup, 12 boot-args, Info.plist defaults, disabling, recovery, and known constraints organized. DEBUGGING: `vvstat` interpretation table, list of panics during development. README updated
  - [X] Added an MIT `LICENSE` file with the copyright holder name chosen by the user — `Copyright (c) 2026 good-ghost`
- WI-5.010
  - [X] Re-checked all of AC-01~AC-09 and left a results table — re-checked AC-01, 02, 03, 04, 05, 06, 08 (NFR-002), and 09 on 0.0.42; AC-07 and AC-08 (NFR-001) use the 0.0.42 records. All pass (AC-08 accepted together with the NFR-001 limits) (`docs/ACCEPTANCE.md`)
  - [-] ~~Left a demo recording~~ — **canceled (user decision 2026-11-25)**. Guest recording not possible

### P6. Extensions (optional)

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-6.001  | Automatic resolution switching to fit the window size | 1.5   |
| [ ]    | WI-6.002  | Multiple scanouts (multiple monitors) — **on hold** | 3       |

- WI-6.001
  - [X] When the GTK window size changes, it switches automatically to a mode of that size, depending on the setting — 0.0.48 + agent `vvresize` (LaunchAgent): window size event → dynamic mode ID 100 → connection change notification → WindowServer switches to ID 100 (one flicker). User visual check (resolution matches, screen normal). No recording (guest recording not possible)
  - [X] There is a setting to turn off automatic switching — Info.plist `VVAutoResize` (default 1); in a boot with boot-arg `vvideo_autoresize=0`, confirmed that resizing the window keeps the list, 0 connection changes, and the resolution unchanged
- WI-6.002
  - [ ] With `max_outputs=2`, two monitors appear in System Settings and each produces output
  - On hold (2026-11-25, user decision): in the trial implementation (0.0.49), a second output enabled at boot was drawn, but WindowServer did not open an output enabled at runtime, and with two outputs there were keyboard failure, a hang on restart, and the screen turning off when the tab was detached. Reverted to 0.0.48; the trial code was not kept (deleted in the 2026-11-25 cleanup)

### P7. Venus kernel transport (optional)

The design is [VENUS-DESIGN.en.md](VENUS-DESIGN.en.md). Development was done on the `feature/venus-metal` branch (kext 0.9.4 to 0.9.14) and merged into `main` as 0.9.3 on 2026-12-03 (user decision). The merged 0.9.3 was checked on an overlay the same day: with 3D off, negotiated 4294967298, AC-02 and 03, 100/100 mode switches, sleep 3/3, timeouts and recoveries 0. With 3D on and `vvideo_test_reset=2`, 1 recovery after a command timeout (`command-timeout`), then `vulkaninfo`, compute, rendering, `vn_smoke`, `vvrender basic`, `fuzz` and `kill` with 0 failures and 0 resources left. No new panics. If WI-7.001 does not boot, the later WIs are not done.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-7.001  | Turn on only the host options and check 0.9.1 boot and 2D (V-01, V-02) | 0.5 |
| [X]    | WI-7.002  | Command slot conversion (no 3D) and 2D regression tests | 3 |
| [X]    | WI-7.003  | Shared memory capability, window allocator | 1.5 |
| [X]    | WI-7.004  | Feature negotiation, capset query | 1 |
| [X]    | WI-7.004b | Recreate the scanout resource after a device reset (T-07) | 0.5 |
| [X]    | WI-7.005  | Contexts, submission, fence timelines | 3 |
| [X]    | WI-7.006  | Blob creation, mapping, release and lifetime management | 3 |
| [X]    | WI-7.006b | Blob access speed and unmap delay (T-11, T-12) | 1 |
| [X]    | WI-7.007  | User client, access limits, input validation | 2.5 |
| [X]    | WI-7.008  | Test tools; kill, random input and reset tests | 3 |

- WI-7.001
  - [X] 0.9.1 boots with the new host options (`venus=on,blob=on,hostmem=256M`) and the screen is shown — confirmed on an overlay disk, 2026-11-30. `driver-ok`, 1600×900, RESOURCE_BLOB added to the device features (1104611901467), negotiated value unchanged (4294967298)
  - [X] Recorded the address and length of the hostmem BAR and the location of the MSI-X BAR (V-01, V-02) — hostmem `0x90000000`, 256 MiB (below 4 GiB). The 4 KiB BAR (MSI-X) moved from the end of the list to right after BAR0. Larger windows not tested
  - [X] Interrupts, screen transfer, resolution switching and reboot are the same as before — interrupts (MSI-X, 12320) and screen transfer (5766) confirmed with 0 errors, timeouts and recoveries. Resolution switching and reboot inside the overlay confirmed by the user (normal)
  - [X] If it fails, confirmed that reverting only the host options boots the existing configuration — the original booted normally after the test (no RESOURCE_BLOB, 0 errors)
- WI-7.002
  - [X] Unit tests for the command slot pool, out-of-order responses and the 2D reservation pass — 14 in `CommandSlotsTests`, 100 in total pass (ASan, UBSan). kext 0.9.2
  - [X] Without 3D commands, 2D tests (100 mode switches, sleep, cursor) are the same as before — 2026-11-30 overlay (Venus options on), 0.9.2: all 82146 commands completed; 0 timeouts, errors, recoveries, device errors and flush errors; 0 panics; sleep 3/3; 2 window size switches; driver object counts unchanged. Mode switching 94/100; all 6 failures are 640×480, and 0.9.1 (original) fails the same single mode of 18 in the same way (existing problem, T-06). Device reset recovery not tested (WI-7.008). Screen and cursor confirmed visually by the user (normal)
- WI-7.003
  - [X] Unit tests for `cfg_type` 8 parsing and range checks pass — 8 tests (64-bit values, short capability, overflow, outside the BAR, alignment, same BAR as registers). kext 0.9.3 records the window it finds in `VVHostVisible`. The value on the real device is checked in the WI-7.004 installation test
  - [X] Unit tests for the window allocator (fragmentation, exhaustion, overflow) pass — 9 tests (including 20000 random steps with overlap checks), 117 in total pass. The allocator is connected to the kext in WI-7.006
- WI-7.004
  - [X] Negotiation unit tests for `vvideo_3d` off, on and missing features pass — 9 added (126 in total). The path that renegotiates 2D when the device rejects the 3D set cannot be triggered on the real device and was checked in code only. kext 0.9.4
  - [X] Read the Venus capset on the real device; the negotiated value with it off is the same as 0.9.1 — 2026-11-30 overlay, 0.9.4. Off: negotiated 4294967298, `render off`, 0 errors. On: negotiated 4294967323, capsets `1:v1/308 2:v2/1384 4:v0/160`, Venus `ready bytes=160 wire=1`, mode switching 100/100 (only restoring the original mode failed, T-08), 0 timeouts, errors and recoveries. Simulated reset: 1 recovery, 3D renegotiated, 1 driver error (T-07), many eglMakeCurrent errors on the host (T-09). hostmem window `bar=4 off=0x0 len=0x10000000 phys=0x90000000` (WI-7.003)
- WI-7.004b
  - [X] The lost resource is detected from the recovery count, and no commands are sent to the old number (checked in code, kext 0.9.5)
  - [X] In the simulated reset, the screen comes back without waiting for a window size event and the driver reports 0 errors — 2026-12-01, 0.9.6: the screen was normal before the window was resized with 3D both on and off (user visual check). 0 errors with 3D on. With 3D off, 1 error from a command aborted by the reset while in progress (the abort handling works as intended)
- WI-7.005
  - [X] No errors in 1000 context creations and destructions — 2026-12-01 overlay, 0.9.6: render-test 10 + 250 loops passed (1040 contexts, 4160 submissions), 4160 completed; 0 zombies, errors, timeouts and recoveries. Completion of 16 empty submissions took 6.1 ms on average and 12.5 ms at most (consistent with the 10 ms check interval). Queue 64 with 3D off, 256 with it on
  - [X] Fence timeline unit tests pass — 12 pass (138 in total), kext 0.9.6
  - [-] ~~There is no device reset during long work~~ — moved to WI-8.003 (user decision 2026-12-01, "move it and start" (옮기고 시작)). Long work needs the Vulkan driver
- WI-7.006
  - [X] After 1000 blob creations, mappings and releases, window usage returns to the starting value — 10 unit tests added (148 in total), kext 0.9.7. 2026-12-01 overlay: blob-test with 1, 10 and 1000 loops passed (2 blobs and 3 mappings per loop, 5 min 55 s for 1000), `blobs=0 mapped=0 stuck=0 window=0`, 0 timeouts, errors and recoveries. 1000 loops after restarting macOS with QEMU kept running also passed, with no QEMU abort (V-11)
  - [X] Writes and reads of mapped memory match (V-03) — 0 mismatches; the same content after mapping again at another place in the window. Speed is 29 ms per MiB written and 42 ms read, which looks like uncached access (T-11)
- WI-7.006b
  - [X] Measured the speed of each mapping method and determined whether the cause of T-11 is the guest or the host (`vvctl cache-test <step>`, kext 0.9.9) — **it is the guest (XNU).** x86 XNU always sets cache-disable in the page table for physical addresses that are not managed (`pmap_get_cache_attributes`, xnu-11417.140.69). Per 4-byte write: guest RAM 0.2 ns; cached, default, cache-inhibited and physical-address descriptor 97 to 100 ns; write-combine 0.35 ns. Reads are all about 14 ns (assumed to hit content left in the host cache; the DRAM read in blob-test is 161 ns), and the VRAM BAR 157 to 169 ns. The steps that read the page table directly were not run; this was judged from the source. In 0.9.8, doing all measurements at once rebooted the VM (2026-12-01; the panic record stayed only in the overlay, so the cause is undetermined), so each step now does one thing only
  - [X] Fixed the blob access speed, or recorded why it cannot be fixed and the effect — cached is mapped as write-combine (0.9.10). Measured on 0.9.11, 2026-12-01 (program, 1 MiB): memcpy write 76 µs, 4-byte writes 1.8 ms (including page faults of the first access), 4-byte reads 44 ms, memcpy read 4.1 ms, streaming load (`movntdqa`) read 190 µs. Writes are solved from the previous 29 ms. Reads are fast only in code that uses streaming loads
  - [X] Decided how to reduce the effect of the unmap delay (T-12) — the kext does not unmap by itself; the Mesa backend reuses shared memory and unmaps only when a blob is released (implemented in WI-8.002)
  - [X] Removed the test code (`VirtioGpuDeviceCacheTest.cpp`) (0.9.10). The cause of the 0.9.8 reboot was not found; it did not recur in steps 1 to 8 of 0.9.9
- WI-7.007
  - [X] Only root and the console user can open it — root and local checks of `clientHasPrivilege` (users with a logged-in console session, checked in the XNU source). 2026-12-01, 0.9.11: the console user can open it and `nobody` is refused with `0xe00002c1`. Opening as root was not checked separately
  - [X] Boundary value tests of all calls return errors with no panic — 2026-12-01, 0.9.11 `scripts/vvrender.sh`: basic 50 loops (725 checks), bounds 91, limits 22 (16 contexts, 1024 blobs, window share) and fork 7, all with 0 failures. A forked child does not inherit the mapping (SIGSEGV, V-04). After `kill -9` 3 times while mapping and submitting, everything was reclaimed (`contexts=0 zombies=0 blobs=0 window=0`). 0 timeouts, errors and recoveries; no QEMU errors
- WI-7.008
  - [X] Passed AC-10, AC-11 and AC-12 — test tools: `scripts/vvrender.sh fuzz|kill|survive|garbage`, `scripts/vvctl.sh reset <1|2>` (kext 0.9.13). On 2026-12-01, fuzz on 0.9.12 found T-13, which was fixed. 0.9.13 overlay: 21000 fuzz calls (seeds 1 and 2, 4 threads), 60 `kill -9` and garbage, all with 0 failures. In 2 resets while in use (driver recovery, simulated external reset) only the context was lost and a new connection worked; mappings were removed before the reset and the screen recovered (one flicker on the external reset, 1 transfer aborted). After `system_reset` with memory mapped, basic 20 and blob-test 20 passed with no QEMU abort (V-11). All resources returned to 0. **AC-11 passed, AC-12 passed** (broken host window decoration is T-14). **AC-10 passed** (0.9.13 overlay, 3D off): negotiated 4294967298 (same as 0.9.1), no 3D service, AC-01 (`VirtioVideoFramebuffer`), AC-02 (VRAM 128 MB), AC-03 (captures match in 10 modes; the failed restore of the original mode is T-08), AC-04 (colour order, cursor and window resize confirmed by the user), AC-05 (`-vvideooff`, 1280×800), AC-06 (`vvideo_fail=2`, IONDRV kept), NFR-002 (100/100 mode switches, same object counts before and after), AC-09 (sleep 3/3), timeouts, errors, recoveries and flush-errors 0, no new panics. AC-07 (wallpaper) and NFR-001 of AC-08 (repeated boots) were not tested again
  - [X] A process waiting on an unfinished fence ends at once with `kill -9` (T-13) — the first test on 2026-12-01 cannot be used as evidence: when it was killed (after 2 seconds) the host had already released the fence (`submitted=2 completed=2`, about 1 second). `vvrender timeout` now kills only after confirming the process is waiting, and was run again the same day on a 0.9.13 overlay: timeout at 500 ms, `kill -9` ended in 389 ms, `failures=0`, after cleanup `contexts=0 zombies=0 blobs=0`, all 18 submissions completed

### P8. Guest Vulkan (optional)

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-8.001  | Study the Mesa Venus macOS build | 2 |
| [X]    | WI-8.002  | Renderer backend and synchronization | 5 |
| [X]    | WI-8.003  | `vulkaninfo`, compute and offscreen rendering tests | 3 |
| [X]    | WI-8.004  | Performance and 24-hour tests, documents | 3 |

- WI-8.001
  - [X] Pinned the Mesa version and recorded whether it builds and which tools are needed (V-10) — 2026-12-02 Mesa 26.2.8; a test copy with 3 places changed built and loaded in release and debug, and `vkCreateInstance` succeeded (not connected to the device). VENUS-DESIGN §6.1
- WI-8.002
  - [X] Creates a Vulkan instance and device with the macOS renderer backend — 2026-12-02: backend and Mesa patch written; unit tests with a simulated kernel passed 5641 checks (ASan and UBSan, and TSan, 4 times each). `vn_smoke` on a 0.9.14 overlay: 2 physical devices (`Virtio-GPU Venus (AMD Radeon Graphics (RADV GFX1151))` and host llvmpipe); for each device a 1 MiB buffer filled by the GPU was read back by the CPU (16 times), 50 fences and timeline semaphores (GPU and CPU signal, timeout), repeated 25 times with 0 failures. HOST_CACHED and external memory confirmed not reported. After 5 `kill -9` while running, resources were 0, timeouts and recoveries 0, no new panics. Destroying an instance takes about 300 ms (freeing shared memory, T-12)
- WI-8.003
  - [X] Passed AC-13 — 2026-12-02 on a 0.9.14 overlay through the Vulkan loader (`vulkan-sdk-1.4.363.0`): `vulkaninfo` reports `Virtio-GPU Venus (AMD Radeon Graphics (RADV GFX1151))` (Vulkan 1.3) and host llvmpipe. Compute of 1 million values × 8 matches the CPU calculation, and the pixels of a 256×256 triangle rendering match. timeouts and recoveries 0, no resources left
  - [X] The check of long GPU work was moved to WI-8.004 (user approval, 2026-12-02). What was found: no guest device reset, but work longer than 2 seconds was terminated on the host and reported to the guest as successful (T-15). Display transfers stopped for 1 to 2 seconds during long work
- WI-8.004
  - [X] There is no device reset during long GPU work, and the guest can tell that work ended by the host failed (moved from WI-8.003, T-15). Guidance on the host `amdgpu.lockup_timeout` is added to the documents — user decision on 2026-12-03: kept as a known limitation. There was no guest device reset (including the 12-hour test), and a terminated job shows up as `VK_ERROR_DEVICE_LOST` on the next submission (T-15). Symptoms and host settings are in [VULKAN.en.md](VULKAN.en.md) §1.1
  - [X] Recorded performance (including fence latency) — 2026-12-02 on a 0.9.14 overlay (`vk_check perf`): empty submission 4.1 µs, fence round trip average 3.22 ms, median 0.09 ms, p99 11.85 ms, max 12.03 ms (200 times), 4 MiB host-visible buffer create and map 1.1 ms, CPU write 4.40 ms, free 95.5 ms (T-12), compute of 1 million values 9.0 ms, instance create 7 ms and destroy 301 ms
  - [X] Passed NFR-016 — 12 hours from 2026-12-02 18:00 to 12-03 06:00: 1393 cycles, 0 failures, 0 unreclaimed resources, all 1,625,160 submissions completed, timeouts, recoveries, device-errors and flush-errors 0, no panics. Driver object counts (VirtioGpuDevice, Render, UserClient, Queue, VVDmaBuffer) were the same from start to end. System-wide wired memory grew once by about 105 MB around midnight and stayed flat afterwards (cause not found, no repeated growth). Conditions: by user decision on 2026-12-02 this test runs for 12 hours (starting around 6 p.m.). `build/t804.sh`: compute, rendering, `vn_smoke` and `vvrender basic` in cycles of a little over a minute, `kill -9` while running every 10 cycles, a check that resources return to 0 every cycle, and kernel object counts, wired memory and panics recorded every 10 minutes. Because of the host limit (T-15) no work longer than 2 seconds is included

### P9. Metal investigation and design

An investigation phase. Apple private interfaces are found only by the methods of NFR-020, with the evidence recorded in `docs/METAL-ANALYSIS.md`. Installing kexts and bundles and changing security settings happen only on an overlay (Q-17), each time after user confirmation. At the end the user decides whether to continue (M6). Details: phases/PHASE-PLAN-09.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-9.001 | Analysis record and source policy | 0.5 |
| [X]    | WI-9.002 | Observe the Metal device discovery path | 3 |
| [X]    | WI-9.003 | Bundle load conditions and how to restrict allowed processes | 2 |
| [X]    | WI-9.004 | Decide the kernel interface | 3 |
| [X]    | WI-9.005 | AIR and metallib format; check reading with LLVM | 2.5 |
| [X]    | WI-9.006 | Metal design document and go/no-go decision (M6) | 2 |

- WI-9.001
  - [X] `docs/METAL-ANALYSIS.md` (Korean and English) lists allowed materials, forbidden materials, tools used and the record format — 2026-12-04 `docs/METAL-ANALYSIS.md` and `.en.md` §2 (allowed and forbidden), §3 (tools and SIP limits), §4 (MA and MU format)
  - [X] The facts of REQUIREMENT §2.7 are carried over with their evidence (command and gist of the output) — carried over as MA-01 to 05 with commands and output gists. New facts found while checking: MA-06 (SIP debugging and DTrace restrictions), MA-07 (Intel and AMD Metal bundle executables not on disk), MA-03 refined (the AMD kext does not use `kpi.private`); unconfirmed MU-01 to 09
  - [X] The pre-commit personal-data check (user name, `/Users/`, `/home/`) also covers the analysis record — the §8 command (it reads the user and host names itself). Confirmed to print nothing for this change
- WI-9.002
  - [X] The IORegistry matching conditions and properties queried during the test program's `MTLCopyAllDevices()` call are recorded — resolved (2026-12-04): MA-08 (matching), MA-10 and 13 (properties read: `MetalPluginName`, `MetalPluginClassName`)
  - [X] The bundle search path and how the entry class is invoked (selector, arguments) are recorded — `gpu_bundle_find_trusted` searches only `/Library/GPUBundles` and `/System/Library/Extensions` (MA-10). The entry class is checked for being a `_MTLDevice` subclass and then initialized with `-initWithAcceleratorPort:` (MA-13)
  - [X] With a test kext that only publishes properties and a test bundle that only logs, it is confirmed on an overlay whether Metal.framework calls our bundle — overlay experiments E0 to E3 (2026-12-04): under SIP 0x201 the bundle cannot be placed and is not called (MA-11); under SIP 0x203 (overlay only, user decision) loading and initialization were confirmed (MA-12 and 13). WindowServer did not load the bundle under 0x201; under 0x203 it was not observed because no reboot was done
  - [X] Results and evidence are recorded in `METAL-ANALYSIS.md` — added MA-10 to 14 and MU-10 and 11. Nothing installed on the original VM
- WI-9.003
  - [X] Whether an ad-hoc-signed bundle loads into ordinary and hardened-runtime processes under SIP 0x201 is recorded — 2026-12-04: under SIP 0x201 the bundle cannot be placed in `/Library/GPUBundles` (MA-11), so loading cannot be tested at all. Under SIP 0x203 (overlay), (a)(b)(c) and the system binary all load it (MA-16)
  - [X] If it does not load, the minimum setting needed is checked on an overlay and material for the Q-18 decision is recorded — the minimum setting needed is SIP 0x203 (filesystem protection off); disabling AMFI is not needed. The official path accepts only Apple and NVIDIA signatures (MA-15). Decision material and recommendations are in METAL-ANALYSIS "Decision material: Q-18 and Q-19"
  - [X] Candidate methods for showing the device only to allowed processes (Q-19) are tested, and WindowServer is confirmed not to see the device — checking an environment variable in `+allocWithZone:` is safe (MA-18); nil from `-initWithAcceleratorPort:` makes login impossible (MA-17). After reboot WindowServer and login are normal and every process sees 0 devices (except allowed ones). Whether WindowServer loads the bundle is unknown
- WI-9.004
  - [X] The user client types and calls the kernel needs when using the `MTLIOAccel*` base classes are recorded as far as can be observed — 2026-12-04: `MTLIOAccelDevice` opens user client type 5 and fails safely when refused (MA-22). The calls are unknown because it was refused (MU-13)
  - [X] Whether Metal.framework accepts a test bundle that implements the `MTLDevice` protocol directly as a device is confirmed — not accepted. A `_MTLDevice` subclass + `MTLDevice` and `MTLDeviceSPI` conformance + `_setAcceleratorService:`, `featureProfile` and limits are needed; unmet conditions abort the process (MA-21)
  - [X] Whether a third-party kext can link against `IOAcceleratorFamily2` and `com.apple.kpi.private` is checked by building and with `kmutil libraries` — `IOAccelerator` links without `kpi.private` (MA-09). `IOAcceleratorFamily2` has no on-disk symbols, so a link build test was not possible (MA-20)
  - [X] A comparison table and recommendation for the two approaches (reuse the Venus user client, subclass `IOAcceleratorFamily2`) are recorded — METAL-ANALYSIS "Decision material: kernel interface" has the K1, K1', K2 comparison table; K2 recommended (risk MU-12). WindowServer uses types 0 and 4 (MA-23)
- WI-9.005
  - [X] A metallib of the reference compute kernels is built with `xcrun metal` from Xcode 26.3 and its container structure is recorded — 2026-12-04: the four kernels in `tests/metal/kernels/`, built to `.air` and `.metallib` by `build.sh` (needs Metal Toolchain 17C7003j, MA-24). Container structure in MA-25
  - [X] Whether public LLVM (version recorded) reads AIR bitcode is checked. Tools are downloaded only after user approval, with pinned hashes (Q-20) — Debian LLVM 19.1.7 (host gen-dev, installed by the user) reads both the `.air` files and the metallib modules (MA-26). There are no official macOS x86_64 binaries
  - [X] The format `newLibraryWithSource:` hands to the driver and its compile path are observed (REQ-098) — **moved (2026-12-04, user approval "move to P11")**: it needs a device object (MU-12), so it moved to WI-11.002b
  - [X] The list of AIR intrinsics and metadata the M7 subset needs is recorded — MA-27 (intrinsic `@air.wg.barrier`, built-ins as arguments + metadata, address spaces 1, 2, 3, 17 instruction kinds)
- WI-9.006
  - [X] `docs/METAL-DESIGN.md` (Korean and English) covers the structure (kernel, bundle, converter), interfaces, allowed-process method, supported-scope table and test plan — 2026-12-04 `docs/METAL-DESIGN.md` and `.en.md`
  - [X] Sentences to change in REQ-090 to 103 are collected as change proposals — proposals to change REQ-091, 092 and 094, approved by the user (REQUIREMENT v2.4)
  - [X] The decisions on Q-18 to 21 are reflected in REQUIREMENT — Q-18 final (v2.3), Q-19 method (REQ-094), Q-20 A valid (MA-26), Q-21 A
  - [X] The user has decided whether to continue with P10 and later — **M6: conditional go** (user decision 2026-12-04). After P10, WI-11.002c and WI-11.002d, the approach is fixed and continuing P11 is decided again

### P10. Kernel Metal support

Follows [METAL-DESIGN.en.md](METAL-DESIGN.en.md) §2. Detailed tasks are written in `phases/PHASE-PLAN-10.md` when the phase starts.

**M6 decision (2026-12-04, user): conditional go.** P10 and WI-11.002c and WI-11.002d come first; their results fix the kernel interface (K2 or K1') and decide again whether to continue with the rest of P11. The scope of WI-10.002 depends on that decision (with K2, only refusing user clients).

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-10.001 | `vvideo_metal` conditions and publishing the `IOAccelerator` service | 2 |
| [X]    | WI-10.002 | Kernel interface for the Metal bundle | 4 |
| [X]    | WI-10.003 | Resource reclamation and device reset | 2 |
| [X]    | WI-10.004 | Kernel regression tests | 1.5 |

- WI-10.001
  - [X] Unit tests for combinations of the boot-arg and 3D negotiation pass — 2026-12-04: 155 tests pass including the 4 in `tests/MetalPolicyTests.cpp`; release and debug builds exit 0; no `kpi.private`. Version 0.10.0
  - [X] With it off, IORegistry and the negotiated values match 0.9.3 (overlay) — overlay `vvideo_3d=1`: `VVMetal = not-requested`, no `IOAccelerator` service
  - [X] With it on, the service and the REQ-091 properties are visible (overlay) — overlay `vvideo_3d=1 vvideo_metal=1`: `VVMetalAccelerator` has `MetalPluginName VirtioMetal` and `MetalPluginClassName VVMetalDevice`, and Metal looks up the bundle path (MA-28). `vvideo_metal=1` only: `render-unavailable`
- WI-10.002
  - [X] The call list from the design document is implemented and input-validation unit tests pass — 2026-12-04: with K2 the call list is "refuse everything". Refusal counting `vv::metal::countRefusal` (types 0 to 15, other, saturating); 158 tests pass including 3 new ones; builds exit 0
  - [X] Access restriction matches Q-15 (root or console user) — it only refuses, so no privilege check is needed. If switching to K1', the Q-15 check applies to type 5 (METAL-DESIGN §2)
  - [X] No panic in random-input tests — `uc-fuzz` 10000 times all refused (0 opened), no panic. After boot WindowServer refusals `t0=13 t4=2`; login, Dock and Finder normal
- WI-10.003
  - [X] Kernel resource counts return to their starting values after process exit — 2026-12-04: with K2 processes create no Metal kernel resources. After 10000 `uc-fuzz` opens and 3 resets, `VirtioGpuUserClient` is 0 and per-class object counts are unchanged
  - [X] No panic under simulated reset (`vvctl reset`) and the 2D screen comes back — no panic with `vvctl reset 1, 2, 3`, screen recovered (confirmed by the user), `VVMetal` kept. The withdrawal paths (give-up, 3D lost) are checked by unit tests only, because the test reset refuses at the recovery limit
- WI-10.004
  - [X] 2D regression (mode switching, sleep) and Vulkan tests (`vk_check`) pass with `vvideo_metal` both off and on — 2026-12-04 overlay, first boot after install: off and on both 0 failures in 100 mode switches (restore T-08), sleep 3/3, `vk_check` fails only the long job (T-15), same object counts, no new panic. WindowServer CPU similar off and on (MA-29)

### P11. Metal bundle basics

Builds the user-space Metal bundle on top of Venus Vulkan. Detailed tasks are written in `phases/PHASE-PLAN-11.md` when the phase starts. WI-11.007 needs the P12 converter.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-11.001 | Bundle build system and install/rollback procedure | 2 |
| [X]    | WI-11.002 | Device object, allowed-process restriction, build check | 2.5 |
| [X]    | WI-11.002b | Observe the `newLibraryWithSource:` compile path (MU-09, moved from WI-9.005) | 0.5 |
| [X]    | WI-11.002c | Device SPI investigation (MU-12, K2) — M6 condition | 3 |
| [X]    | WI-11.002d | User client type 5 convention investigation (MU-13, K1') — M6 condition | 3 |
| [X]    | WI-11.003 | Vulkan backend connection | 2 |
| [X]    | WI-11.004 | `MTLBuffer` | 3 |
| [X]    | WI-11.005 | Command queue, command buffer, completion notification | 3 |
| [X]    | WI-11.006 | Blit encoder | 1 |
| [X]    | WI-11.007 | Compute pipeline and encoder | 2.5 |
| [X]    | WI-11.008 | Metal status query | 0.5 |

- WI-11.001
  - [X] Build success is judged by the script's exit code, and no personal paths remain in the output — 2026-12-04 `scripts/build-bundle.sh` debug and release exit code 0. The script checks that the name and entry class match the kernel properties, the ad-hoc signature, and that there is no personal information (user name, home path, host name), failing otherwise. An object built without the prefix map gives 2 hits, the output 0
  - [X] Install and removal procedures are documented, and removal is confirmed on an overlay to restore the original state — 2026-12-04 INSTALL §10, `scripts/metal-bundle.sh install|remove|rollback|purge|status`. Overlay (`vvideo_3d=1 vvideo_metal=1`): after install, new processes load the bundle with 0 devices; reboot and login normal with the bundle installed; after reinstall → rollback → remove → purge and a reboot, `tests/metal/p11-bundle-state.sh` matches the state before install (only the folder modification time differs)
- WI-11.002
  - [X] In an allowed process, the device name and capability queries answer as REQ-093 says — 2026-12-04 overlay: `MTLCopyAllDevices` and `MTLCreateSystemDefaultDevice` both give one `Virtio GPU`, `registryID` equals the kernel service, no GPU family (only part of compute implemented), 0 unimplemented required methods (MTLDevice 118, MTLDeviceSPI 392), reboot and login normal with the bundle installed (MA-34). Limits and memory properties become Vulkan values in WI-11.003
  - [X] In processes that are not allowed and on non-target macOS builds, no device is created and the reason is recorded (REQ-094, NFR-022) — 2026-12-04 `+allocWithZone:` decides in order: environment variable → OS build → `MTLDeviceSPI` → `_limits` layout → kernel service. Not allowed: 0 devices, debug log `VVMETAL_ENABLE is not 1`. Other build (`24A335` via a debug hook): 0 devices, error log. Failure after the superclass initialization returns `nil` safely (MA-35, MU-16 resolved)
- WI-11.002b
  - [X] The format `newLibraryWithSource:` hands to the driver and its compile path are observed and recorded in METAL-ANALYSIS — 2026-12-04 Metal compiles to AIR through `MTLCompilerService` (`MTLBuildLibraryFromSourceToArchive`) and creates `_MTLLibrary` and `_MTLFunctionInternal`; the function bitcode is the same AIR wrapper as on the metallib path. No backend request to the driver (MA-36)
  - [X] Whether REQ-098 supports `newLibraryWithSource:` is decided and reflected in REQUIREMENT — 2026-12-04 user decision "finalize with the recommendation": supported. Libraries and compilation go through Metal's path; the driver only converts the function's AIR (REQUIREMENT v2.7, METAL-DESIGN §3.3, §4, §5.1). WI-12.002 scope changed to AIR bitcode wrapper validation
- WI-11.002c
  - [X] The type and value of `-featureProfile` and the limits required by `initLimits` are found by observation and recorded in METAL-ANALYSIS (no guessed values) — 2026-12-04 type uint64 (MA-30); the 65-field limits struct confirmed through runtime metadata and filled by overriding `-initLimits` (MA-31). No guessed Apple values; 0 and test values based on public documentation are used
  - [X] Whether `MTLCopyAllDevices()` returns one device in an allowed process is recorded; if not, the blocking step and reason are recorded — 2026-12-04 one device (MA-32)
- WI-11.002d
  - [X] The test kext accepts the type 5 user client and records its calls (selectors, input sizes), and the convention `MTLIOAccelDevice` requires is recorded in METAL-ANALYSIS — 2026-12-04 selector 9 (16 bytes "Metal") and 2 (600-byte output); output content unconfirmed (MA-33)
  - [X] Compared with WI-11.002c, one of K2 and K1' is recommended, and the user's final choice is reflected in METAL-DESIGN and REQ-092 — 2026-12-04 K2 recommended, user decision "finalize K2" (METAL-DESIGN §9-1, REQUIREMENT v2.6)
- WI-11.003
  - [X] The bundle creates and releases a Vulkan instance, device and queue through the Venus ICD — 2026-12-04 without the loader, the ICD in the bundle creates a device and compute queue on the RADV GPU (llvmpipe excluded); 20 create/release rounds with 0 failures and the same kernel object and error counters before and after. Limits and memory properties answer with Vulkan values (MA-37)
  - [X] Without a Vulkan device, no Metal device is created — 2026-12-04 when the ICD cannot be found (debug hook): `device not created: no Vulkan backend`, 0 devices, the process ends normally (MA-35 and 37)
- WI-11.004
  - [X] Creating Shared and Private buffers, CPU reads and writes, and release work; above the limit the result is `nil` — 2026-12-04 `tests/metal/mtlbuffer.m` passed 29 checks: Shared, Managed, Private, 64 MiB Shared, 1 GiB Private; length 0, `maxBufferLength`+1, Private with initial bytes and NoCopy give `nil`. An `NSObject` base is enough (MA-38, MU-15 resolved for buffers). The device disappearing under the validation layer is split out as MU-17 (MA-39)
  - [X] After 1000 create/release cycles, resources return to their starting values — 2026-12-04 1000 alternating Shared and Private cycles (50.6 s, T-12); after 2 s the kernel `VVRenderStats` (contexts=1 blobs=2 mapped=2 window=1183744) and 0 live buffers matched right after device creation. After the process ends, contexts=0 blobs=0 (MA-38)
- WI-11.005
  - [X] `commit`, `waitUntilCompleted`, `addCompletedHandler:` and `status` behave as REQ-096 says — 2026-12-04 `tests/metal/mtlqueue.m basic` passed 16 checks: handlers scheduled → completed, enqueue order, 1000 empty buffers in order (117 to 180 µs each), waiting at the maximum count, 0 buffers left. An `NSObject` base is enough (MA-40)
  - [X] Device loss is reported as an error status (including a T-15 simulation) — 2026-12-04 simulated loss via a debug hook: later buffers and new commits get `MTLCommandBufferErrorDeviceRemoved`. A real device reset (`vvctl reset 1`) also ended normally with the same error; after the reset contexts and blobs were 0 and a new process worked (MA-40). T-15 itself, caused by a long GPU job, is tested in WI-11.007 once the compute encoder exists
- WI-11.006
  - [X] Buffer copy and fill results match the CPU reference — 2026-12-04 `tests/metal/mtlblit.m` passed 31 checks: unaligned and dependent copies, Private round trip, 9 fills, order between command buffers, out-of-range ignored, 200 and 5000 random ops matching a CPU mirror. 0 recordings and command buffers left (MA-41)
- WI-11.007
  - [X] A function from a metallib yields a pipeline, and dispatch results match the reference — 2026-12-04 overlay: pipelines for the 4 reference kernels built through both the source (`newLibraryWithSource:`) and `reference.metallib` (`newLibraryWithURL:`) paths; 9 sizes of add_arrays, matmul, prefix_sum and reduce_sum and a blit→compute→compute chain in one command buffer match the CPU values (`tests/metal/mtlcompute.m`, 56 checks for one run and 835 for 20 runs passed). `NSObject`-based pipeline and encoder are enough (MU-15 resolved). Bundle and kernel resources return to their start values after the tests, and the earlier tests pass (METAL-ANALYSIS MA-42)
  - [X] Unsupported functions end with `nil` and an `NSError` (REQ-101) — 2026-12-04 all 6 kernels in `converter/tests/fixtures/unsupported.metal` end with `nil`, `MTLLibraryErrorDomain` `MTLLibraryErrorUnsupported` and a reason naming the feature. 4 usage errors end the command buffer with `MTLCommandBufferErrorInvalidResource` and the queue keeps working (MA-42)
  - [X] Device loss caused by a long compute job (T-15) is reported as a command buffer error (moved from WI-11.005) — 2026-12-04 overlay `mtlcompute --long-job 20`: as on the Vulkan path, the job the host terminated after about 2 seconds ends as successful (with wrong values), and the next command buffer reports the loss with `MTLCommandBufferErrorDeviceRemoved`. Found and fixed that Mesa Venus aborted on a ring command after the loss: the bundle no longer calls Vulkan after a loss (exit code 134 → 0). Each run leaves 1 zombie context in the kernel (reclaimed on a device reset, MA-43)
- WI-11.008
  - [X] The REQ-103 values can be queried with a tool — 2026-12-04 `scripts/metal-stats.sh`: kernel properties and the per-process exit summary match the expectations of `tests/metal/mtlstats.m` (buffers=5 bufferFailures=1 submitted=10 completed=10 errors=0); summaries at start, every 10 s and at exit confirmed in a 25 s run. REQ-103 v2.8 (log-based, user decision)

### P12. AIR→SPIR-V converter

Built as a library independent of the kernel and Metal and verified with user-space unit tests (NFR-024). The bitcode reading approach follows the Q-20 decision. Detailed tasks are in PHASE-PLAN-12 (started 2026-12-04). The test `spirv-val` is Debian `spirv-tools` in the Linux `gen-dev` container (user decision 2026-12-04). It can proceed alongside P11.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-12.001 | Converter skeleton and test harness | 1.5 |
| [X]    | WI-12.001b | Static build of only the needed LLVM libraries from source (VM, M6 decision) | 2 |
| [X]    | WI-12.002 | AIR bitcode wrapper validation (changed from metallib container parser by the WI-11.002b decision; re-estimated 2.5 → 1 at the start of P12, user decision 2026-12-04) | 1 |
| [X]    | WI-12.003 | Reading AIR bitcode | 3 |
| [X]    | WI-12.004 | SPIR-V generation basics | 3 |
| [X]    | WI-12.005 | Structured control flow | 4 |
| [X]    | WI-12.006 | Memory, buffer arguments, built-ins, barriers | 3 |
| [X]    | WI-12.007 | Unsupported-feature detection, error reporting, random-input tests | 2 |

- WI-12.001
  - [X] Build and unit-test scripts are judged by exit code, and `spirv-val` validation is part of the tests — 2026-12-04 `converter/build.sh`: 9 ASan and UBSan unit tests; on Linux exit code 0 including `spirv-val --target-env vulkan1.2` (SPIRV-Tools 2025.1); on macOS validation is skipped only with an explicit `--no-spirv-val`. A corrupted module is rejected by spirv-val with exit code 1
  - [X] External libraries used and their licenses are recorded (NFR-021) — 2026-12-04 METAL-DESIGN §7.1 (Mesa, Vulkan-Headers, LLVM, SPIRV-Tools, SPIR-V constants)
- WI-12.001b
  - [X] The version and SHA256 of the LLVM source to download are pinned, and it is downloaded after user approval — 2026-12-04 user approval "approve download". The llvm, cmake and third-party sources (3 files instead of the monorepo) of the GitHub llvm/llvm-project release `llvmorg-19.1.7`, gpg signatures verified with LLVM release key `D574BD5D1D0E98895E3BF90044F2485E45D59042` (Tobias Hieta). SHA256 pinned in `converter/llvm/build-llvm.sh`: `llvm-19.1.7.src.tar.xz` `96f833c6ad99a3e8e1d9aca5f439b8fd2c7efdcf83b664e0af1c0712c5315910`, `cmake-19.1.7.src.tar.xz` `11c5a28f90053b0c43d0dec3d0ad579347fc277199c005206b963c19aae514e3`, `third-party-19.1.7.src.tar.xz` `b96deca1d3097c7ffd4ff2bb904a50bdd56bec7ed1413ffb0d1d01af87b72c12`
  - [X] A script that statically builds only the needed libraries such as Support, Core and BitReader on the VM ends with exit code 0, and the size and license are recorded — 2026-12-04 `converter/llvm/build-llvm.sh` (work folder `llvm-air` next to the repository) exit code 0, 148 s (4 cores). With backends, tools, tests, zlib and so on off, only the 8 libraries `bitreader core` needs (BitReader, Core, Remarks, BinaryFormat, TargetParser, BitstreamReader, Support, Demangle) are built; libraries 11.7 MB, headers 28 MB, system library `-lm`, personal path check passed. A link check program (`converter/llvm/link-check.cpp`) read all 4 reference kernels' `.air` (Debian LLVM on Linux too). Licenses in METAL-DESIGN §7.1
- WI-12.002
  - [X] Validates the header, lengths and offsets of the `-bitcodeData` (AIR bitcode wrapper) of the reference kernel function objects and extracts the bitcode section — 2026-12-04 `converter/src/air/BitcodeWrapper.cpp`: checks LLVM's public Bitcode Wrapper format (magic, version 0, offset, size) and the bitcode magic 'BC' 0xC0DE and extracts the section (bitcode without a wrapper is also accepted). All 8 fixtures (the `-bitcodeData` of 4 kernels × source and metallib paths, `converter/tests/fixtures/`) are accepted. The C API returns a bad wrapper as `VVAIR2SPV_INVALID_INPUT` with the reason
  - [X] Truncated files, overflowing lengths and random-input tests pass under ASan and UBSan — 2026-12-04 passed on Linux and macOS (15 tests): 10 kinds of malformed wrappers rejected with reasons; of all 32,744 prefix lengths, only the 72 after the bitcode ends are accepted; 60,000 random inputs (40,000 byte mutations + 20,000 random buffers) with no crash (Linux 0.12 s, macOS 0.19 s)
- WI-12.003
  - [X] Reads the reference kernels' functions, arguments, basic blocks and instructions into an internal representation — 2026-12-04 `converter/src/air/AirReader.cpp` (LLVM BitReader) reads all 8 fixtures into the internal representation (`converter/src/ir/Ir.hpp`: types, constants, instructions, blocks, and `!air.kernel` argument roles, locations, address spaces, access). 0 unsupported instructions and all references in range; confirmed add_arrays' 5 arguments, 3 blocks and instruction order, matmul's `uint2` position, struct GEP and phi, and prefix_sum/reduce_sum's threadgroup argument, 3 built-ins and `air.wg.barrier`. 21 tests passed on Linux (Debian LLVM) and macOS (static LLVM)
  - [X] Unreadable bitcode ends with an error that states the cause — 2026-12-04 broken bitcode ends with `VVAIR2SPV_INVALID_INPUT` and the LLVM reason (for example `cannot read bitcode: Malformed block`); an unknown kernel name ends with `VVAIR2SPV_INVALID_ARGUMENT` and the list of kernels. Random bitcode tests are in WI-12.007
- WI-12.004
  - [X] Conversion output for modules, types, constants, functions and arithmetic passes `spirv-val` — 2026-12-04 `converter/src/spirv/Generator.cpp`: generates types (bool, i8 to i64, f16 to f64, vectors of 2 to 4, arrays, structs), constants (integer, float, bool, undef/poison, zero, composite), the entry function, integer/float arithmetic, 10 icmp and 16 fcmp predicates, select, 10 conversions and vector element access. 6 test modules (integer, float, conversions with width capabilities, bool, vectors, harness) pass Linux `spirv-val --target-env vulkan1.2`, and the same modules generated on macOS are byte-identical. 28 tests (Linux and macOS). Branches and phi end with an error naming WI-12.005, and kernel arguments, memory and calls with WI-12.006
- WI-12.005
  - [X] Conversion output for reference kernels with branches and loops passes `spirv-val`, and execution results match the reference — 2026-12-04 structurization (`converter/src/spirv/Structurizer.cpp`) and generation of phi, branches and merge instructions. 8 control-flow shape tests, plus after WI-12.006: The 8 reference kernels (4 kernels × source and metallib paths) convert end to end through the C API, pass Linux `spirv-val`, and are byte-identical to macOS output. Run with `converter/run-kernels.sh` on the Linux host's RADV GFX1151 (the same GPU and driver the VM's Venus forwards to), all 16 comparisons with CPU reference values match (add_arrays 1000 and 4096, matmul 17×23×31 and 64×64×64, prefix_sum 1000/64 and 256/256, reduce_sum 1000/64 and 4096/128, on each path). Control: replacing add_arrays with an empty kernel fails with mismatches. Execution through the bundle is checked again in WI-11.007 and P13
- WI-12.006
  - [X] The mapping between Metal argument indices and the Vulkan descriptor layout is recorded in the design document — 2026-12-04 METAL-DESIGN §5.3 (buffers at set 0 binding n, threadgroup memory SpecId 100+n, threadgroup size SpecId 0, 1, 2, 4 built-ins, barrier, what the bundle does)
  - [X] Reference kernels that use threadgroup memory and barriers match the reference — 2026-12-04 including prefix_sum and reduce_sum: The 8 reference kernels (4 kernels × source and metallib paths) convert end to end through the C API, pass Linux `spirv-val`, and are byte-identical to macOS output. Run with `converter/run-kernels.sh` on the Linux host's RADV GFX1151 (the same GPU and driver the VM's Venus forwards to), all 16 comparisons with CPU reference values match (add_arrays 1000 and 4096, matmul 17×23×31 and 64×64×64, prefix_sum 1000/64 and 256/256, reduce_sum 1000/64 and 4096/128, on each path). Control: replacing add_arrays with an empty kernel fails with mismatches. Execution through the bundle is checked again in WI-11.007 and P13
- WI-12.007
  - [X] On instructions or intrinsics outside the supported scope, an error with the name is returned — 2026-12-04 tested with bitcode of the 6 kernels in `converter/tests/fixtures/unsupported.metal` compiled on our device: texture argument (`air.texture`), atomics (`air.atomic.global.add.u.i32`), math (`air.fast_sin.f32`), half (`f16`), uchar (`i8`) and SIMD (`air.simd_sum.f32`) all end with `VVAIR2SPV_UNSUPPORTED` and a reason naming the feature
  - [X] No crash in random-input tests (duration and count recorded) (NFR-019) — 2026-12-04 bitcode of 14 fixtures randomly mutated or truncated and converted end to end in a forked child per input (`converter/tests/FuzzTests.cpp`). Linux default (300 per fixture): 4,200 inputs in 117.7 s, 61 crashes during LLVM parsing (1.45%). Linux large run (1,500 per fixture): 21,000 inputs in 684.8 s, 372 crashes during LLVM parsing (1.77%), 14 distinct successful outputs. macOS (ASan): 4,200 inputs in 2,185.6 s, 61 crashes during LLVM parsing (1.45%), 27 outputs byte-identical to Linux. No crash in our code; all successful outputs pass spirv-val. The test found 8 invalid SPIR-V outputs (7 from IR breaking LLVM rules, 1 from unstructured flow), now blocked by the LLVM verifier (`verifyModule`) and a structurizer exit check. Crashes during LLVM parsing are only recorded as a rate per NFR-019 v2.9 (user decision)

### P13. Metal compute integration tests

Confirms the M7 acceptance criteria (AC-14 to 18) on an overlay. Detailed tasks are in PHASE-PLAN-13 (started 2026-12-04).

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-13.001 | Reference compute kernel set and result comparison tool | 2 |
| [X]    | WI-13.002 | Random input, kill and reset tests | 2 |
| [X]    | WI-13.002b | metallib pre-validation (derived, user decision 2026-12-04) | 2.5 |
| [X]    | WI-13.003 | Regression and performance record | 1.5 |
| [X]    | WI-13.004 | Documentation and release decision | 1.5 |

- WI-13.001
  - [X] Every kernel in the AC-16 reference set matches the CPU reference — 2026-12-04 overlay `tests/metal/mtlcompute.m`: the 4 reference kernels × source and metallib × Shared and Private, boundary sizes (1 element, threadgroup 1024, 4 million elements), 16 dependent dispatches in one encoder, concurrent submission from 4 queues and 500 random-size cases all match the CPU values (0 failures in 731 checks over 5 runs and 521 random checks). Bundle and kernel resources return to their start values after the tests. AC-15 still holds (1 device only in allowed processes, 0 in WindowServer) (METAL-ANALYSIS MA-44)
- WI-13.002
  - [X] AC-17 and AC-18 pass — 2026-12-05 overlay: AC-18 passed (no panic in 50 kills and 3 device resets, resources back to the start values, another Vulkan process and the screen fine; the SIGSEGV of the Metal process working at the reset is recorded as V-12, MA-46). AC-17 passed: with corrupted metallibs 0 crashes in our code, 0 aborts inside Metal (after WI-13.002b), 0 hangs. Crashes inside LLVM bitcode parsing are recorded per NFR-019 v2.9 (77 in WI-13.002, 64 in 1000 rehashed inputs; cases that grow memory end in about 1 s through the conversion guard). The macOS converter random-input recheck of 4,200 inputs had 0 crashes in our code (MA-45, MA-47)
- WI-13.002b
  - [X] The metallib format (header, function list, hash) is confirmed by comparing our files with Apple tool output and recorded in METAL-ANALYSIS (NFR-020) — 2026-12-05 overlay: the hash is the SHA-256 of the function module, function types 0 to 8, tag encoding confirmed (MA-47)
  - [X] The bundle checks a metallib before handing it to Metal, and an invalid metallib ends with `nil` and an `NSError` (REQ-101) — 2026-12-05 overlay: `VVMetalLibraryCheck`, `MTLLibraryErrorDomain` 1 on the five paths (data, URL, file, default libraries), 0 rejections among 279 valid metallibs (MA-47)
  - [X] In the corrupted-metallib test there are 0 aborts inside Metal, and valid metallibs and reference kernel results are unchanged (AC-17) — 2026-12-05 overlay: all 1000 corrupted inputs `nil`, 0 aborts inside Metal in 1000 rehashed inputs (64 inside LLVM recorded), 0 `mtlcompute` failures (MA-47)
- WI-13.003
  - [X] AC-14 passes — 2026-12-05 overlay: with `vvideo_metal` off (bundle installed and removed) 0 Metal devices, 0 failures in 100 mode switches (except the T-08 restore), 3 sleep cycles (user), only the `vk_check` long job fails (T-15), no change in object counts or panics. WindowServer CPU right after boot is similar to WI-10.004; the high load on the first boot after removing the bundle did not recur after a full restart (MA-48)
  - [X] The NFR-023 run-time comparison is recorded — 2026-12-05 overlay `mtlbench` and `vkbench`: a single dispatch takes about 10 ms on both Metal and direct Vulkan (V-05), the per-dispatch cost in a batch of 256 is similar on both paths, Metal creation 1 to 3 ms (including conversion), results match the CPU (MA-49). One-hour Metal load: 71 processes succeeded, resources at the start values, no new panic (MA-50)
- WI-13.004
  - [X] `docs/METAL.md` (Korean and English) and INSTALL describe how to enable it, limitations and rollback — 2026-12-05: `docs/METAL.md` and `METAL.en.md` (what works, turning it on, using it, limitations, diagnostics, rollback, test summary), INSTALL §10 reduced to procedures with a link to METAL.md, README status, documents and folders updated. The commands in the documents (`metal-stats.sh`, bundle log, `mtlcompute`) and an out-of-scope example (`sqrt`) were checked on the overlay. Release decision material: WI-13.004-release-decision (Korean)
  - [X] The user has decided on release and version — 2026-12-05 user decision "option A": merge into `main` and tag `v0.10.0`, no binary release (personal use, Q-06 A). Release build check (2026-12-05 overlay): release bundle installed, 0 failures in 255 `mtlcompute` checks, all 1000 corrupted metallibs `nil`, 0 aborts inside Metal and 0 hangs among 1000 with recomputed hashes and 66 pipeline-stage endings (64 in debug; the added inputs 237 and 629 were also memory errors inside LLVM per Linux ASan, 0 in our code), 10-minute load with 14 processes succeeded, resources at the start values, no new panic (the final restore failure is T-08), 0 devices when not allowed and 1 when allowed, 0 crash reports outside the test tools. kext release build, 161 unit tests and 45 converter tests with 0 failures

### P14. WindowServer investigation and design

The investigation stage of M8 (REQUIREMENT v3.1 §5.10, REQ-115 to 117 and 119, NFR-025 and 026). Observe what WindowServer needs in order to use the Metal device, record it in METAL-ANALYSIS, summarize the design and size of compositing (M9), and then the user decides whether to continue. Tests run only on a new test VM (overlay, SIP 0x203), starting with low-risk observation (allowed processes, kernel logging). The recovery path (WI-14.001) is checked before the test that shows the device to WindowServer (WI-14.004). Details in phases/PHASE-PLAN-14.md (Korean).

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-14.001 | Rebuild the test environment and check recovery paths | 1.5 |
| [X]    | WI-14.002 | WindowServer enabling condition and observation logging | 2 |
| [X]    | WI-14.003 | Observe the QuartzCore and CAMetalLayer path in an allowed process | 2.5 |
| [X]    | WI-14.004 | Observe the Metal APIs WindowServer calls on the device | 3 |
| [X]    | WI-14.005 | Role and calls of user client types 0 and 4 | 3 |
| [X]    | WI-14.005b | Black-box experiments on types 0 and 4 (derived, user decision 2026-12-05) | 3 |
| [X]    | WI-14.006 | WindowServer shaders and conversion scope | 2 |
| [X]    | WI-14.007 | Design and go/no-go decision (M8) | 2.5 |
| [X]    | WI-14.008 | M8 judgment experiment: Venus transport on the accelerator service, observe WindowServer's Metal compositor conditions | 10 |
| [X]    | WI-14.009 | M8 decision again | 1 |

- WI-14.001
  - [X] A new overlay was made from the original disk, and the M7 state (0 `mtlcompute` failures) was rebuilt with kext 0.10.0, the release bundle, SIP 0x203 and `vvideo_3d=1 vvideo_metal=1` — 2026-12-05 overlay: 0 devices when not allowed and 1 when allowed, 0 failures in 255 `mtlcompute` checks. Added `tests/metal/p10-overlay.sh sip 0x203` for the SIP change
  - [X] The recovery paths were actually tried (REQ-117, NFR-025) — 2026-12-05: boot-args cannot be changed at the OpenCore boot picker (`config.plist` values are rewritten into NVRAM at every boot, no OpenShell entry), so the paths were changed (user decision "test with the changes" (바꿔서 시험)). (b) removing the bundle over SSH and rebooting succeeded, (d) restoring a host copy of the overlay succeeded, Recovery stopped at the Apple logo and was excluded (user decision "exclude Recovery" (Recovery 제외))
  - [X] The procedures were aligned with INSTALL §10.5 and the test-VM preparation steps were recorded in PHASE-PLAN-14 — INSTALL §10.5 and §7.1 (Korean and English), REQUIREMENT v3.2 (REQ-117, Q-22 rationale corrected), PHASE-PLAN-14 §3
- WI-14.002
  - [X] Only with `vvideo_metal_ws=1` does the kernel announce a service property and the bundle allow WindowServer. Without it, behavior is the same as M7 (unit tests and overlay check) (REQ-116, Q-22) — 2026-12-05: kernel `allowWindowServer` (unit test `metal_windowServer_needsPublishAndRequest`, 162 total with 0 failures), property `VVMetalWindowServer`. Overlay (no enabling condition): no property, a process pretending to be WindowServer also has 0 devices, 0 bundle log lines from WindowServer (MA-51). Whether WindowServer is actually allowed with the condition on is checked as the first step of WI-14.004, since it means showing the device to WindowServer
  - [X] The bundle records per process the selectors called on the device and objects (including unimplemented ones), feature queries and the kinds of objects created (test logging, only with the enabling condition) — `VVMetalObserve` (return value summaries, `respondsToSelector:` NO answers, unrecognized selectors), `scripts/metal-observe.sh`. It turns on with `VVMETAL_OBSERVE=1` or when WindowServer is allowed (split so that WI-14.003 can observe without WindowServer). 821 methods observed, only 6 bitfield ones excluded, `mtlcompute` and `mtlbench` results unchanged with observation on (MA-51)
  - [X] Without the enabling condition, AC-14 and 15 still pass — AC-15: 0 when not allowed, 1 when allowed, 0 in WindowServer. `p10-regress.sh` with the new kext: 0 failures in 100 mode switches, only the `vk_check` long job fails (T-15), no panic. On the first run 22 switches failed because the display went to sleep → the script now prevents display sleep with `caffeinate -d`. The Metal-off state of AC-14 was not rerun (no changed code path when off, checked by unit tests)
- WI-14.003
  - [X] In test apps run with `VVMETAL_ENABLE=1` (CALayer compositing, `CAMetalLayer` drawables), the APIs QuartzCore calls on the device and the features it requires were recorded — 2026-12-05 `MtlCALayer.app` layer, metal and iosurface modes: layer compositing and blur do not use the device (only identity queries), `CAMetalLayer` asks for `newTextureWithDescriptor:iosurface:plane:` for each drawable, 0 `respondsToSelector:` NO answers and 0 unrecognized selectors (MA-52)
  - [X] There is a list of the objects that do not exist yet (textures, IOSurface, drawables, shared events and so on) that are needed — IOSurface textures (REQ-112), render encoders with clear/store render passes (REQ-111), drawable presentation (REQ-113). Heaps, shared events and samplers were not requested. The effect of `acceleratorPort` being 0 is left as MU-18
  - [X] Results were recorded in METAL-ANALYSIS (MA-51 onward) — MA-52, MU-18. Kernel resources at the start values after the test, no new crash or panic
- WI-14.004
  - [X] After checking the WI-14.001 recovery paths, the enabling condition was turned on and the VM rebooted, and the APIs WindowServer called when trying to use the device, the features it required, the failure point and the WindowServer and login behavior were recorded — 2026-12-05: three barriers (AMFI library validation, the Venus user client access limit, the WindowServer sandbox denying `VirtioGpuUserClient`). Even with test settings past the first two (AMFI off, uid 88 allowed), the sandbox blocked it, no device was created and there were no Metal API calls (MA-53, MU-19)
  - [X] Whether WindowServer falls back to another path (2D) when using the device fails, or login becomes impossible, was recorded (REQ-117) — at every step it fell back to CPU compositing with `Software compositor activated`. Login, display and mode switches normal. Restored over SSH after the test and the M7 state (AC-15) checked
  - [X] The number of command buffers per composited frame (or an estimate) and the resulting effect of the 10 ms completion check were recorded (NFR-026) — not measurable: no device was created (MA-53). By user decision (2026-12-05 "mark complete" (완료 처리)) this measurement moves to after the WindowServer path opens (M9)
- WI-14.005
  - [X] A test kernel opens type 0 and 4 user clients, records each call (selector, input and output sizes) and returns failure, and the order of WindowServer's calls was recorded in METAL-ANALYSIS (MU-14) — 2026-12-05 `spike/ws-uc` `VVAccelProbeUserClient`: type 0 opened 13 times (selector 7, 2 scalars), type 4 twice (selector 0, 1 scalar in and 1 out), not reopened after the first call failed. No sandbox denial (MA-54)
  - [X] The public headers (`IOAccelClientConnect.h`, `IOAccelSurfaceConnect.h`, `IOAccelTypes.h`) were compared with the observations, the role of each call was written down as far as known, and the unknowns were left as MU items — type 0 = `kIOAccelSurfaceClientType`, selector 7 = `kIOAccelSurfaceSetIDMode` by header order (the meaning of the values does not match the header bits and is unconfirmed), type 4 is not in the header. MU-19 partly resolved (MA-54)
  - [X] Observations of how IOSurface connects to display output (the framebuffer) were recorded — not observable: WindowServer stops at the first call (MA-54). By user decision (2026-12-05 "A. black-box experiments" (블랙박스 실험)) this continues in the derived WI-14.005b by varying replies
- WI-14.005b
  - [X] Starting with replying success to type 0 selector 7 and type 4 selector 0, each stage's reply values (basis or "experiment value") and WindowServer's next calls and behavior were recorded in METAL-ANALYSIS (NFR-020 v3.3) — 2026-12-05, 4 boot experiments (boot-arg 7, 15, 143, 79): type 0 went selector 7 → 17 and 9 → 3 (lock, 88 bytes = `IOAccelSurfaceInformation`), type 4 went selector 0 → repeated 4, 7, 8. Reply values and their basis in MA-55
  - [X] Within the set budget (3 man-days or 12 boot experiments), the experiments reached calls connected to IOSurface, surface memory and display output, or the reason they cannot go further was recorded — reached surface memory: given surface information in the lock reply, WindowServer wrote its composite to that address (a surface without a backing had address 0 and crashed). Why it cannot go further: the real memory of the display surface and the meaning of the type 4 input must be chosen (stop condition). 4 of 12 used
  - [X] Every experiment was followed by recovery (SSH or host copy) and a recheck of the M7 state — experiment 3 made login impossible through repeated WindowServer crashes → boot-args restored over SSH. M7 state (AC-15, 0 failures in 255 `mtlcompute` checks) checked after each experiment
- WI-14.006
  - [X] The function bitcode WindowServer and QuartzCore passed when creating pipelines was collected and fed to the converter, producing a list and frequency of unsupported AIR elements — 2026-12-05: since WindowServer creates no pipelines at run time (MA-53 to 55), the on-disk SkyLight and QuartzCore metallibs (198 functions) were used as input. 0 converted, 0 crashes; the 175 vertex and fragment functions end at the entry kind, the 23 kernels at texture and imageblock arguments. Built-in family frequencies and half use (74 functions) in MA-56
  - [X] A draft of the REQ-118 conversion scope table (vertex and fragment entry points, `half`, math functions, textures) was recorded in METAL-DESIGN — METAL-DESIGN §5.4 (stage 1: vertex and fragment, 2D textures and samplers, half and conversions, math, derivatives and discard, function constants / stage 2: other textures, SIMD and quad / out of scope: imageblock and tiles)
- WI-14.007
  - [X] METAL-DESIGN contains the WindowServer compositing design (bundle structure: extending K2 vs `MTLIOAccel*`, whether kernel types 0 and 4 are needed, textures and IOSurface, recovery) and a size estimate — 2026-12-05 METAL-DESIGN §10 (path, component design draft, tests) and section 3 of the decision material (about 60 to 110 man-days)
  - [X] There are sentences to fix or change AC-19 to 22, priority proposals for REQ-110 to 113 and 118, and decision material for Q-23 (kernel work) and Q-24 (performance target) — section 5 of the decision material (Q-23, Q-24, REQ-110 to 113 and 118, AC-19 to 22, AMFI off)
  - [X] There is a draft of the phases and WIs from P15 on, with man-days — section 3 of the decision material (items A to F, man-days and uncertainty). Moved into phases and WIs after the WI-14.009 decision
  - [X] The user has decided whether to continue (M8) — 2026-12-05 user decision "B. judgment experiment first" (Q-23 kernel work allowed, Q-24 later). The M8 decision point moves to WI-14.009
- WI-14.008
  - [X] The Venus transport was provided through a user client of the accelerator service, and it was checked whether WindowServer (AMFI off, `vvideo_metal_ws=1`) creates a Metal device without sandbox denial (MU-19) — 2026-12-05: kernel type 0x56 (`VirtioGpuUserClient` on the accelerator service, only with the enabling condition), Mesa `VN_VVIDEO_SERVICE=accelerator`, set by the bundle when it is WindowServer. Device created in WindowServer without sandbox denial (MU-19 resolved)
  - [X] The APIs and feature queries WindowServer calls after getting the device, and the compositor selection result (SkyLight log), were recorded in METAL-ANALYSIS — with `isHeadless` = NO "Metal compositor activated", with a real `acceleratorPort` it enters compositor creation; after filling the 25 command queue SPI methods it retries at samplers and depth-stencil states (nil) (MA-57)
  - [X] Within the set budget (10 man-days or 12 boot experiments), the conditions for going to the Metal compositor were found, or the reason it cannot go further was recorded. Every experiment was followed by recovery and a check of the M7 state — 4 boot experiments: the compositor conditions were found. Experiment 3 crashed repeatedly and was recovered over SSH. M7 state after the experiments (AC-15, `mtlcompute`, `vk_check`, `p10-regress.sh`)
- WI-14.009
  - [X] The decision material was updated with the WI-14.008 results and the user decided between continuing to M9, reducing scope and stopping (M8) — 2026-12-05 decision material §7, user decision "A' continue in stages" (A' 단계로 계속). P15 added, REQUIREMENT v3.5 (REQ-111, 112 and 118 to M, Q-27 added)

### P15. WindowServer compositing stage 1: first frame

The first stage of M9 (REQUIREMENT v3.5, M8 decided again "A' continue in stages"). Build the objects and shaders WindowServer's Metal compositor (METAL-ANALYSIS MA-57) needs to draw its first frame with our device, then observe the display output path at the end and decide the next stage (**M9a**). Tests run only on test VMs (SIP 0x203, `vvideo_metal_ws=1`, `amfi_get_out_of_my_way=1`), checking the host copy and SSH recovery first every time (NFR-025). The default state (no enabling condition) must stay the same as M7. Details in phases/PHASE-PLAN-15.md (Korean).

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-15.001 | Command buffer SPI and the list of methods the compositor needs | 2 |
| [X]    | WI-15.002 | Sampler and depth-stencil state objects | 2 |
| [X]    | WI-15.003 | Textures (plain and IOSurface textures) and texture blits | 5 |
| [X]    | WI-15.004 | Converter: vertex and fragment entry points and stage inputs/outputs | 5 |
| [X]    | WI-15.005 | Converter: texture sampling and samplers, half, math functions, function constants, derivatives and discard | 6 |
| [X]    | WI-15.006 | Render pipelines, render passes and render encoders | 6 |
| [X]    | WI-15.007 | First-frame observation, display output path investigation and next decision (M9a) | 3 |

- WI-15.001
  - [X] The methods the compositor calls in `MTLCommandBufferSPI` and `MTLDeviceSPI` were organized from runtime metadata and observation logs, and the required ones were filled in — 2026-12-06: the 19 required `MTLCommandBufferSPI` methods filled in, nothing missing in `MTLDeviceSPI`. What WindowServer's compositor asked for: five samplers, one depth-stencil state, one heap (MA-58). Later objects are followed with the same observation after WI-15.002
  - [X] The observation log records a summary of the descriptors (format, size, usage) of the objects WindowServer creates — `desc` records in `VVMetalObserve` (texture, sampler, depth-stencil, render pipeline, heap, render pass, IOSurface), shown by `scripts/metal-observe.sh`
- WI-15.002
  - [X] `newSamplerStateWithDescriptor:` and `newDepthStencilStateWithDescriptor:` create and return Vulkan objects, checked with an allowed-app test (REQ-112) — 2026-12-06: `mtlstate` 286 checks, 0 failures; release checked with host render server memory. WindowServer's compositor next asks for IOSurface textures and WindowServer aborts when one is nil (MA-59). The next WindowServer test comes after WI-15.003
- WI-15.003
  - [X] 2D textures (formats the compositor asks for), IOSurface textures (`newTextureWithDescriptor:iosurface:plane:`), and texture upload, readback and blits are correct in allowed-app tests (REQ-112) — 2026-12-06: `mtltexture` 146 checks, 0 failures, including the IOSurface round trip. GPU → IOSurface write-back about 27 ms at 1080p and 102 ms at 4K (MA-60)
  - [X] The `CAMetalLayer` test app gets drawable textures (MA-52) — all 150 frames had a drawable texture (MA-60)
- WI-15.004
  - [X] The converter produces SPIR-V for vertex and fragment entry points, stage inputs and outputs (position, interpolation) and vertex buffer arguments, checked with `spirv-val` and execution on Linux RADV (REQ-118) — 2026-12-06: 7 test shaders, 0 mismatches in 8 comparisons with `converter/run-render.sh`, including `[[stage_in]]` attributes; kernel output byte-identical to before the change (MA-61, METAL-DESIGN §5.5)
- WI-15.005
  - [X] Texture sampling, reads and writes, samplers, half, `GLSL.std.450` math functions, function constants, derivatives and discard are converted, and the SkyLight shaders the compositor actually uses convert (REQ-118, METAL-DESIGN §5.4) — 2026-12-06: 43 of 46 specialized SkyLight modules convert and pass `spirv-val` (the other 3 use framebuffer fetch); 0 mismatches in 13 RADV render comparisons. Function constants are now taken from Metal's specialization (MA-62, METAL-DESIGN §5.6)
- WI-15.006
  - [X] With render pipelines, render passes and render encoders (draws, vertex and fragment arguments, texture and sampler binding), the output images of allowed-app tests match the reference (REQ-111) — 2026-12-06: 0 mismatches in 9 `mtlrender` images, render pass output shown in the `MtlCALayer` window (user confirmed), existing tests unchanged (MA-63, METAL-DESIGN §10.5)
- WI-15.007
  - [ ] The first frame WindowServer submitted to our device through the Metal compositor, and the path it then uses for display output (IOSurface, types 0 and 4, display pipe), were recorded in METAL-ANALYSIS — 2026-12-06: recorded up to the stage before the first frame (MA-64: pipelines and IOSurface render passes, stopped by a QuartzCore shader conversion failure). The first frame and output path move to M9b (user decision)
  - [X] There is a plan and man-day estimate for the next stage (P16 on) and decision material for Q-27, and the user has decided (M9a) — 2026-12-06: `work-items/WI-15.007-m9a-decision.md`, decision B (about 8 days of converter work, then a WindowServer retest, M9b), Q-27 stays A

### P16. WindowServer compositing stage 2: converter work and retest

The stage from M9a decision B (2026-12-06, REQUIREMENT v3.6). The P15 WindowServer test stopped when a shader QuartzCore generates at run time failed to convert (unstructured control flow) (METAL-ANALYSIS MA-64). Collect the real shaders with a conversion-failure diagnostic, extend structured control flow and `switch` and fill the small gaps, then test WindowServer again and decide the next stage (**M9b**). Framebuffer fetch, imageblock and performance are out of scope. Test conditions and recovery are the same as P15 (NFR-025). Details in phases/PHASE-PLAN-16.md (Korean).

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-16.001 | Conversion-failure diagnostic and run-time shader collection | 1.5 |
| [X]    | WI-16.002 | Converter: wider structured control flow and `switch` | 4 |
| [X]    | WI-16.003 | Converter: small gaps (16-bit arguments, bool conversion, integer math and textures, point size) | 3 |
| [X]    | WI-16.004 | WindowServer retest and next decision (M9b) | 2 |

- WI-16.001
  - [X] The bitcode of functions WindowServer failed to convert was collected, the same failures were reproduced on Linux, and a count by failure reason was recorded in METAL-ANALYSIS. The default state is the same as M7 — 2026-12-06: one function, `TimgXc_Ialp` (short-circuit `||`, "branch into another construct"). The compositor ends at the first failure, so they are collected one at a time (MA-65). Allowed-app `mtlfaildump` 0 failures, log-chunk restore byte-identical, M7 regressions passed after the test
- WI-16.002
  - [X] Test shaders for branches into another construct, early returns, mid-loop exits, multi-exit loops and `switch` pass conversion, `spirv-val` and RADV comparison, and the collected shaders that failed because of control flow now convert. Existing tests unchanged, 0 crashes in our code in random-input tests (REQ-118, NFR-019) — 2026-12-06: structured rewriting and `OpSwitch` (METAL-DESIGN §5.7). The 8 test kernels and `TimgXc_Ialp` convert (4/9 before → 9/9), RADV 24 and bundle `mtlcompute` 273 checks with 0 failures, existing fixture output byte-identical, 0 crashes (MA-66)
- WI-16.003
  - [X] Test shaders for each item pass conversion, `spirv-val` and RADV comparison, and the QuartzCore default library conversion rate was measured again (REQ-118) — 2026-12-06: integer textures, integer math, bool conversion, pack/unpack, 16-bit built-ins, `threadgroups_per_grid`, `point_size`, `point_coord`, pointer `bitcast`. RADV kernels 29 and render 24, bundle `mtlcompute` 289 and `mtlrender` 40 with 0 failures. QuartzCore 100 → 131/168; remaining: imageblock 13, framebuffer fetch 8, user function calls 13, SIMD 1 (MA-67)
- WI-16.004
  - [X] The WindowServer retest result and the next blocker were recorded in METAL-ANALYSIS, and the user decided the next stage (M9b). The default state after the test is the same as M7 — 2026-12-06: after creating 16 pipelines and submitting 2 command buffers, stopped at `Xgc` (function calls, `alloca`) (MA-68). `work-items/WI-16.004-m9b-decision.md`, decision B (P17: inline function calls and local variables, about 6 days, then retest, M9c), Q-27 stays A

### P17. WindowServer compositing stage 3: converter function calls and retest

The stage from M9b decision B (2026-12-06, REQUIREMENT v3.7). In the P16 retest the compositor created 16 pipelines and submitted draws, then stopped at the non-inlined internal function calls and by-reference local variables (`alloca`) of the QuartzCore UberShader `Xgc` (METAL-ANALYSIS MA-68). Add inlining in the converter's IR stage (no extra LLVM libraries) and `Function`-storage local variables, then test WindowServer again and decide the next stage (**M9c**). Test conditions and recovery are the same as P15 and P16 (NFR-025). Details in phases/PHASE-PLAN-17.md (Korean).

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-17.001 | Converter: inlining internal function calls | 3 |
| [X]    | WI-17.002 | Converter: local variables (`alloca`) | 2 |
| [X]    | WI-17.003 | Tests and re-measuring the analysis inputs | 1 |
| [X]    | WI-17.004 | WindowServer retest and next decision (M9c) | 2 |

- WI-17.001
  - [X] Test shaders using `noinline` functions (value, pointer and texture arguments, several returns, calls inside functions) pass conversion, `spirv-val` and RADV comparison. Recursive and indirect calls are errors with the name; output of existing fixtures without calls is byte-identical (REQ-118) — 2026-12-06: IR inlining (METAL-DESIGN §5.8). RADV kernels 31 and render 25, bundle `mtlcompute` 296 with 0 failures, 80 existing outputs identical. QuartzCore 131 → 141/168; `Xgc` stops at `alloca` (VM conversion about 0.8 s, MA-69)
- WI-17.002
  - [X] Test shaders using by-reference arguments, local arrays (dynamic indexes) and local structs pass conversion, `spirv-val` and RADV comparison. Output of existing fixtures without `alloca` is byte-identical (REQ-118) — 2026-12-06: `Function` variables. RADV kernels 34, bundle `mtlcompute` 306 with 0 failures, 83 existing outputs identical. `Xgc` next stops at 3D texture sampling (MA-70)
- WI-17.003
  - [X] Test shader results match the CPU reference on RADV and in the bundle, and `Xgc` converts and passes `spirv-val`. The 13 QuartzCore failures from user function calls are gone, or the reason they remain is recorded. 0 crashes in our code in random-input tests (REQ-118, NFR-019) — 2026-12-06: 3D texture sampling, `fmax3` family, half derivatives, shared built-in inputs. `Xgc` passes (about 0.75 s on the VM), QuartzCore 144/168, RADV render 28 and kernels 34, bundle `mtlcompute` 306 with 0 failures (MA-71)
- WI-17.004
  - [X] The WindowServer retest result and the next blocker were recorded in METAL-ANALYSIS, and the user decided the next stage (M9c). The default state after the test is the same as M7 — 2026-12-06: after 30 pipelines and 16 completed command buffers, concurrent conversions pushed `Xgc` past 5 s of wall-clock time and the conversion guard stopped WindowServer (MA-72). `work-items/WI-17.004-m9c-decision.md`, decision B (P18: guard on CPU time, retest and display observation, M9d), Q-27 stays A

### P18. WindowServer compositing stage 4: conversion guard and retest

The stage from M9c decision B (2026-12-06, REQUIREMENT v3.8). In the P17 retest the compositor created 30 pipelines and completed 16 command buffers without conversion failures, but concurrent conversions during login pushed `Xgc` past 5 s of wall-clock time and the bundle's conversion guard ended WindowServer (METAL-ANALYSIS MA-72). Switch the guard to the converting thread's CPU time, test WindowServer again, observe the display output path, and decide the next stage (**M9d**). Details in phases/PHASE-PLAN-18.md (Korean).

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-18.001 | Conversion guard on the converting thread's CPU time | 0.5 |
| [X]    | WI-18.002 | WindowServer retest and display observation | 1.5 |
| [X]    | WI-18.003 | Next decision (M9d) | 0.5 |

- WI-18.001
  - [X] Converting large shaders concurrently on more threads than vCPUs no longer ends the process, and stuck inputs (MA-45) still end through the guard. Existing regressions unchanged (REQ-101, NFR-019) — 2026-12-06: CPU-time basis, test hook (spin ends with SIGABRT at 5.1 s CPU, sleep survives), memory path unchanged, `mtlguard` creates all 24, 0 regression failures (MA-73)
- WI-18.002
  - [X] The WindowServer retest result (whether the first frame finishes, display observation, output path or the next blocker) was recorded in METAL-ANALYSIS. The default state after the test is the same as M7 (REQ-110, 111, NFR-025) — 2026-12-06: the desktop is composited with our Metal device and shown (5802 command buffers completed). 3D textures, line topology, Dock, modal and trails remain (MA-74)
- WI-18.003
  - [X] There is M9d decision material and the user decided the next stage — 2026-12-06: `work-items/WI-18.003-m9d-decision.md`, decision B (P19: fix 3D textures and topology class, retest and investigate trails, M9e), Q-27 stays A

### P19. WindowServer compositing stage 5: defect fixes and trail investigation

The stage from M9d decision B (2026-12-06, REQUIREMENT v3.9). In the P18 retest WindowServer composited the desktop with our Metal device and showed it (METAL-ANALYSIS MA-74, first screen), but the Dock was not shown, the shutdown confirmation modal showed only its outline, and moving windows stuttered and left trails. Fix the two defects in the bundle logs (3D textures, line draws on pipelines with topology class Unspecified), test WindowServer again to check the Dock and modal, investigate the cause of the trails and stutter, and decide the next stage (**M9e**). Details in phases/PHASE-PLAN-19.md (Korean).

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-19.001 | Bundle: 3D textures | 1.5 |
| [X]    | WI-19.002 | Bundle: pipelines with topology class Unspecified | 1 |
| [X]    | WI-19.003 | WindowServer retest and trail/stutter investigation | 1.5 |
| [X]    | WI-19.004 | Next decision (M9e) | 0.5 |

- WI-19.001
  - [X] 3D texture round trip, blit and sampling tests match the CPU reference, and existing texture tests are unchanged (REQ-112) — 2026-12-06: 3D images and views, CPU round trips (bytesPerImage), 3D blits between buffers and textures, 3D mipmaps and sampling match the CPU reference. `mtltexture` 168, `mtlrender` 46, 0 regression failures (MA-75)
- WI-19.002
  - [X] Triangle, line and point draws with a pipeline that does not specify a topology class match the CPU reference, and existing render and misuse tests are unchanged (REQ-111) — 2026-12-06: Unspecified pipelines create a per-class variant at the first draw. Triangles, lines, line strips and points from one pipeline match the CPU reference, and a line draw with a class-specified pipeline is still a command buffer error. `mtlrender` 51, 0 regression failures (MA-76)
- WI-19.003
  - [X] The retest result (Dock, modal and trail observations) and the candidate causes and measurements of the trails and stutter were recorded in METAL-ANALYSIS. The default state after the test is the same as M7 (REQ-110, NFR-025) — 2026-12-07: Dock shown (opaque background), transparent menu bar, modal border only, smoother window moves, unfocused windows break. Measurements: about 60 command buffers per second with 0 errors, 63 GPU frames over one frame, 61 stale IOSurface uploads (reproduced 20/20 in an allowed app), 601 NoCopy refusals. Same as M7 after the test (MA-77)
- WI-19.004
  - [X] There is M9e decision material and the user decided the next stage — 2026-12-07: `work-items/WI-19.004-m9e-decision.md`, decision B (P20: prevent stale IOSurface uploads, investigate and emulate NoCopy buffers, retest, M9f), Q-27 stays A

### P20. WindowServer compositing stage 6: stale IOSurface uploads and NoCopy buffers

The stage from M9e decision B (2026-12-07, REQUIREMENT v4.0). In the P19 retest the Dock was shown and window moves became smoother, but blur and transparency materials (Dock background, menu bar, shutdown confirmation modal) and breakage of unfocused windows and during login remained (METAL-ANALYSIS MA-77). This stage fixes the two candidate causes, stale IOSurface uploads (reproduced in an allowed app) and the `newBufferWithBytesNoCopy` refusal (the only remaining bundle error), retests WindowServer and decides the next stage (**M9f**). Details in phases/PHASE-PLAN-20.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-20.001 | Bundle: shared IOSurface images and preventing stale uploads | 1.5 |
| [X]    | WI-20.002 | NoCopy buffer investigation (debug records, one WindowServer recording) | 0.5 |
| [X]    | WI-20.003 | Bundle: NoCopy buffer emulation | 2 |
| [X]    | WI-20.004 | WindowServer retest | 1 |
| [X]    | WI-20.005 | Next decision (M9f) | 0.5 |
| [X]    | WI-20.006 | Bundle: buffer textures and trace IDs (added during the retest) | 1 |
| [X]    | WI-20.007 | Bundle: compute textures and samplers, converter `rint` (added during the retest) | 2 |

- WI-20.001
  - [X] The nowait mode of `mtlsurfaceseq` keeps the earlier result in every round, a test with two textures wrapping the same IOSurface matches the CPU reference, and existing texture and render tests are unchanged (REQ-112) — 2026-12-07: textures on the same IOSurface share an image and skip the upload while a write is not written back. `mtlsurfaceseq` wait, nowait and twotex 0 wrong in 50 rounds each, 0 stale uploads, 0 regression failures (MA-78)
- WI-20.002
  - [X] The sizes, options and callers of NoCopy buffers and the emulation approach are recorded in METAL-ANALYSIS. The default state after the test is the same as M7 (REQ-110, NFR-025) — 2026-12-07: NoCopy is almost all 4–64 KiB Managed buffers from QuartzCore `copy_image_to_texture` (281 times, page-aligned, no deallocator) plus 3 SkyLight window-effect 356 KiB buffers. Emulation copies user memory → a Shared buffer (at creation and first use), no write-back. Screen defects remain with 0 stale uploads. Same as M7 after the test (MA-79)
- WI-20.003
  - [X] NoCopy buffer tests match the CPU reference, the deallocator is called once, and existing buffer, compute and render tests are unchanged (REQ-111) — 2026-12-07: NoCopy emulated with Shared buffer copies (at creation, first use, `didModifyRange:`), contents is the user pointer, deallocator on release. Blit and compute reads, CPU writes between command buffers and a single deallocator call confirmed. `mtlbuffer` 40, 0 regression failures (MA-80)
- WI-20.004
  - [X] The retest result (material, modal and trail observations), the measurements and the candidate causes of the remaining defects are recorded in METAL-ANALYSIS. The default state after the test is the same as M7 (REQ-110, NFR-025) — 2026-12-07: the desktop stays. Remaining: black boxes behind text in unfocused windows, no Dock blur, transparent menu bar, empty modal contents, boot logo and login breakage. Bundle errors: one 1D array texture; 0 stale uploads. Three new blockers on the way (buffer textures, globalTraceObjectID, compute textures) fixed in WI-20.006 and 007. Same as M7 after the test (MA-81, 82)
- WI-20.005
  - [X] There is M9f decision material and the user decided the next stage — 2026-12-07: `work-items/WI-20.005-m9f-decision.md`, decision B (P21: render state records, allowed-app reproduction, defect fixes, retest, M9g), Q-27 stays A
- WI-20.006
  - [X] CPU and GPU reads and writes of buffer textures (public and private creation) match the buffer, and existing texture tests are unchanged (REQ-112) — 2026-12-07: public and private buffer textures with the copy link, `globalTraceObjectID` added. `mtltexture` 183, 0 regression failures (MA-81)
- WI-20.007
  - [X] Compute kernels reading and writing textures and samplers match the CPU reference, MPS image kernels work in an allowed app, and existing compute tests are unchanged (REQ-111, 118) — 2026-12-07: compute texture and sampler bindings, converter `rint`. `mtlmps` 17 (including four MPS kernels), `mtlcompute` 305, 0 regression failures (MA-81)

### P21. WindowServer compositing stage 7: rendering result defects

The stage from M9f decision B (2026-12-07, REQUIREMENT v4.1). In the P20 retest WindowServer kept the desktop after login (METAL-ANALYSIS MA-82), but black boxes behind text in unfocused windows, Dock and menu bar materials, an empty shutdown modal, and the boot logo and login breakage remained without bundle errors. This stage records the render state in use, reproduces the suspect combinations in allowed apps to narrow down the causes, fixes the defects found, retests WindowServer and decides the next stage (**M9g**). Details in phases/PHASE-PLAN-21.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-21.001 | Render state records (debug, one WindowServer recording) | 1 |
| [X]    | WI-21.002 | Allowed-app reproduction | 2 |
| [X]    | WI-21.003 | Defect fixes (cap 3) | 2 |
| [X]    | WI-21.004 | WindowServer retest | 1 |
| [X]    | WI-21.005 | Next decision (M9g) | 0.5 |

- WI-21.001
  - [X] The render state used in the defect windows and elsewhere, and a list of suspect combinations, are recorded in METAL-ANALYSIS. The default state after the test is the same as M7 (REQ-110, NFR-025) — 2026-12-07: debug render state records (`VVMetalTrace`) with segment marks. Suspects S1 shader-side blending (focus segment), S2 DontCare loads on IOSurface targets, S3 additive blending (Dock, modal), S4 blur path, S5 RGBA8 targets in the login path. Same as M7 after the test (MA-83)
- WI-21.002
  - [X] The reproduction result for each suspect combination (same, or different and at which stage) is recorded in METAL-ANALYSIS, and differing combinations remain as failing allowed-app tests (REQ-111, 112) — 2026-12-07: of 9 `mtlcarender` (CARenderer) scenes only `plusD` on gray differs (0.6, expected 0.4). Cause: shader-side blending reads the render target as `[[texture(0)]]` and the bundle's `memoryBarrierWithScope:` and `textureBarrier` are empty (S1 confirmed). S2 to S5 not reproduced. The failing test is the blend scene of `mtlcarender` (MA-84)
- WI-21.003
  - [X] The failing tests from WI-21.002 pass and existing regressions (bundle tests, converter fixtures) are unchanged. Causes passed on are recorded with the reason (REQ-111, 112, 118) — 2026-12-07: render barriers (memoryBarrier, textureBarrier) implemented by splitting the Vulkan rendering. `mtlrender` 58 (3 barrier tests), all 9 `mtlcarender` scenes match, 0 regression failures, Linux converter build and RADV kernels 34 and render 28 pass (MA-85). No causes passed on
- WI-21.004
  - [X] The retest result (observation, screenshots), the measurements and the candidate causes of the remaining defects are recorded in METAL-ANALYSIS. The default state after the test is the same as M7 (REQ-110, NFR-025) — 2026-12-07: black boxes behind text in unfocused windows and login breakage fixed; the modal works with Enter. No Dock blur, transparent menu bar, empty modal contents and the boot logo remain (material path candidates). No crash or conversion failure; bundle errors: 3 1D array textures. Same as M7 after the test (MA-86)
- WI-21.005
  - [X] There is M9g decision material and the user decided the next stage — 2026-12-07: `work-items/WI-21.005-m9g-decision.md`, decision B (P22: material path reproduction and fixes, 1D array textures, retest, M9h), Q-27 stays A

### P22. WindowServer compositing stage 8: material path

The stage from M9g decision B (2026-12-07, REQUIREMENT v4.2). P21 fixed render barriers and removed the black boxes behind text in unfocused windows and the breakage during login (METAL-ANALYSIS MA-86), but empty shutdown modal contents, no Dock blur and a transparent menu bar remained without bundle errors. With the same method as P21 (records → allowed-app reproduction → fix) this stage fixes the material (blur, transparency) path, accepts 1D array textures, retests WindowServer and decides the next stage (**M9h**). Details in phases/PHASE-PLAN-22.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-22.001 | Material path reproduction (allowed app, WindowServer records if needed) | 2 |
| [ ]    | WI-22.002 | Material defect fixes (cap 3) | 2 |
| [X]    | WI-22.003 | Bundle: 1D and 1D array textures | 0.5 |
| [X]    | WI-22.004 | WindowServer retest | 1 |
| [X]    | WI-22.005 | Next decision (M9h) | 0.5 |

- WI-22.001
  - [X] The reproduction result for each material scene (same, or different and at which stage) is recorded in METAL-ANALYSIS, and differing scenes remain as failing allowed-app tests (REQ-111, 112) — 2026-12-07: with 6 material scenes (backdrop layer, IOSurface targets, translucent additive, modal composite) all 15 `mtlcarender` scenes match (no failing tests). WindowServer records: after login the whole screen is not composited with our device, and the menu bar material's blur temporary gets no backdrop. Candidate cause is the display output path (not confirmed). Same as M7 after the test (MA-87)
- WI-22.002
  - [ ] The failing tests from WI-22.001 pass and existing regressions (10 bundle tests, converter tests) are unchanged. Causes passed on are recorded with the reason (REQ-111, 112, 118) — 2026-12-08: not carried out. WI-22.001 had no failing scene, so no bundle defect to fix was found (the candidate cause is the display output path, MA-87). Passed to P23 at M9h
- WI-22.003
  - [X] 1D and 1D array texture tests match the CPU reference, and existing texture tests are unchanged (REQ-112) — 2026-12-07: 1D and 1D arrays as `VK_IMAGE_TYPE_1D` (instead of height-1 2D, because the converter uses Dim1D). CPU round trips, blits, views and compute 1D sampling confirmed; 1D array `arrayLength` defect fixed. `mtltexture` 194, `mtlmps` 19, 0 regression failures (MA-88)
- WI-22.004
  - [X] The retest result (observation), the measurements and the candidate causes of the remaining defects are recorded in METAL-ANALYSIS. The default state after the test is the same as M7 (REQ-110, NFR-025) — 2026-12-08: 0 bundle errors (1D array textures accepted), no trails or white area when closing the shutdown modal. Dock, menu bar, modal contents and the boot logo unchanged (display output path candidate, MA-87). Same as M7 after the test (MA-89)
- WI-22.005
  - [X] There is M9h decision material and the user decided the next stage — 2026-12-08: `work-items/WI-22.005-m9h-decision.md`, decision B (P23: display output path investigation and a stability preview, M9i), Q-27 stays A

### P23. WindowServer compositing stage 9: display output path investigation

The stage from M9h decision B (2026-12-08, REQUIREMENT v4.3). In P22 all material scenes matched in the allowed app and bundle errors dropped to 0 (METAL-ANALYSIS MA-87, 89), but no Dock blur, a transparent menu bar and empty shutdown modal contents remained. WindowServer composited the screen-size IOSurface with our Metal device only during about the first 12 seconds of the login segment (MA-87). This stage implements nothing. It investigates the display output path (including accelerator user client types 0 and 4) under a cap (about 3 days, 2 to 3 WindowServer tests), sets the implementation scope and effort from the results, and decides the next stage together with a stability preview (**M9i**). WI-23.006 was added by user decision on 2026-12-08 for a bundle-side candidate found in WI-23.001 (IOSurface texture alignment, MA-90). Details in phases/PHASE-PLAN-23.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-23.001 | Record the screen compositing switch (around login, 1 WindowServer test) | 1 |
| [X]    | WI-23.002 | Type 0 and 4 black-box experiments (test kernel bits, cap 2) | 1.5 |
| [X]    | WI-23.003 | Display output path implementation scope and effort | 0.5 |
| [X]    | WI-23.004 | Stability preview (repeated login, 10 mode switches, 1 sleep) | 0.5 |
| [X]    | WI-23.005 | Next decision (M9i) | 0.5 |
| [X]    | WI-23.006 | Bundle: IOSurface and linear texture alignment answers, retest | 0.5 |

- WI-23.001
  - [X] The screen compositing switch around login is recorded in time order in METAL-ANALYSIS, with candidate triggers split into confirmed and unconfirmed. After the test the default state matches M7 (REQ-110, 115, NFR-025) — 2026-12-08: at boot `Metal compositor activated.` and `Unable to find display pipe for IOFB service`; right after login (11:13:22) all screen-size composite targets released with `Unsupported sw composite destination.` 4,159 times, and no screen-size compositing after that (mode switch included). New candidate: QuartzCore does not make Metal textures from IOSurfaces whose row bytes are not a multiple of 256 (the bundle answers alignment 256, 3,042 times). Refusal counts unchanged at login. 0 bundle errors, M7 after the test (MA-90)
- WI-23.002
  - [X] For each experiment the responses, observed calls, change in screen compositing and the stopping point with its reason are recorded in METAL-ANALYSIS. The kernel without the bits and the default state after the test match M7 (REQ-115, 116, NFR-020, 025) — 2026-12-08: experiments 1 (bits 7) and 4 (bits 79). In both, screen-size compositing still leaves after login and `Unable to find display pipe` remains. In experiment 4 the only next thing WindowServer asked for was a surface lock (88 bytes with an address), so it stopped at the §3 stopping condition. 0 memory mapping, notification or connection requests. The kernel without the bits and the state after the test match M7 (MA-93)
- WI-23.003
  - [X] Scope, evidence, effort and NFR-020 fit of each implementation candidate are in METAL-DESIGN §10, with reasons for candidates that cannot be implemented (REQ-110, NFR-020) — 2026-12-08: METAL-DESIGN §10.6. H1 (type 0 accelerated surfaces) needs invented values and has no evidence of effect, so not done; H2 (type 4) and H3 (display pipe `IOAccelDisplayPipe`, notification group name in a public header) cannot be done for lack of source material (NFR-020, MA-20); only H4 (keep the current state) is possible. Observations added to §10.1 and 10.2
- WI-23.004
  - [X] Results of repeated login, 10 mode switches and 1 sleep (panic, crash and error counts, resources, observations) are recorded in METAL-ANALYSIS. After the test the default state matches M7 (AC-19 candidate, NFR-025) — 2026-12-08: same boot as WI-23.006. No panic or WindowServer crash in 10 mode switches, 3 logout/login cycles and 1 sleep. In large HiDPI modes `vkMapMemory -5` left 1 command buffer unsubmitted. Blobs 9 → 353, window 15 → 106 MB. 1600×900 1:1 disappeared from the mode list so restoring failed (after reboot the current mode is 1600×900 1:1; the user resized the host QEMU window by hand). M7 after the test (MA-92)
- WI-23.005
  - [X] There is M9i decision material and the user decided the next stage — 2026-12-08: `work-items/WI-23.005-m9i-decision.md`, decision A (finish M9 with the current state, P24: stability and defect cleanup, AC-20 recorded as not achievable within NFR-020), Q-27 stays A
- WI-23.006
  - [X] The changed alignment answers and their basis are recorded, tests with misaligned IOSurface and buffer textures match the CPU reference and existing regressions are unchanged. The alignment message count and observations of the WindowServer retest are recorded, and after the test the default state matches M7 (REQ-110, 112, NFR-025) — 2026-12-08: alignment answer 256 → 16 (5 limits). Reproduced and fixed the dropped row-192 IOSurface layer in the allowed app (`mtlcarender` 17 scenes, `mtltexture` 209). WindowServer: alignment messages 3,042 → 0, **the shutdown confirmation modal shows its contents for the first time**. Gray Dock and transparent menu bar remain (display output path candidate). M7 after the test (MA-91)

### P24. WindowServer compositing wrap-up: stability and defect cleanup

The stage from M9i decision A (2026-12-08, REQUIREMENT v4.4). By P23, with the WindowServer switch on, login, desktop, windows, Dock, menus and the shutdown confirmation modal work and bundle errors are 0 (METAL-ANALYSIS MA-91). The Dock blur and the transparent menu bar need the display output path, which cannot be fixed within NFR-020, so AC-20 is recorded as not achievable (METAL-DESIGN §10.6). This stage adds no new features. It fixes the defects found in the stability preview (MA-92), tests AC-19, 21 and 22 with the release bundle, and judges M9 (**M9**). Details in phases/PHASE-PLAN-24.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-24.001 | Bundle: staging mapping failure and blob growth in HiDPI modes (cap 1.5) | 1 |
| [X]    | WI-24.002 | 1:1 modes disappearing from the mode list, and restoring | 0.5 |
| [X]    | WI-24.003 | Stability test AC-19 and performance measurements (release bundle) | 1.5 |
| [X]    | WI-24.004 | Error and reset recovery AC-22 | 1 |
| [X]    | WI-24.005 | Switch off AC-21 (AC-14 to 18 again) | 0.5 |
| [X]    | WI-24.006 | M9 verdict (Q-06, Q-27) | 0.5 |

- WI-24.001
  - [X] The causes of the mapping failure and blob growth are recorded in METAL-ANALYSIS; if fixed, a large-surface repeat test passes and existing regressions are unchanged. Unfixed causes are passed to the M9 verdict material with reasons (REQ-110, 112, NFR-025) — 2026-12-08: the cause was idle staging buffers taking the kernel's per-context window quota (128 MiB). Fixed to release idle staging buffers and retry once when mapping fails. `mtlbuffer` window quota test 10 → 14 (threshold 13), 0 regression failures. Blob growth is buffers WindowServer holds (drops at logout), not a bundle leak. WindowServer check in WI-24.003 (MA-94)
- WI-24.002
  - [X] The conditions and cause of 1:1 modes disappearing are recorded; if fixed, `mode-cycle` restores the starting mode even after HiDPI modes. Existing regressions and kernel unit tests are unchanged (REQ-110, AC-19) — 2026-12-08: unrelated to the WindowServer switch (reproduced in M7). macOS shows modes larger than the EDID native timing (QEMU window size) only as HiDPI. The driver mode table is unchanged, so not fixed; `mode-cycle` checks the actual mode after restoring and reports MISMATCH with exit 1 (mismatch output not seen, since it did not reproduce). Resizing the window brings 1:1 back. No bundle or kernel change (MA-95)
- WI-24.003
  - [X] The AC-19 result (pass, or failure with candidate causes) and performance measurements (switch on vs off) are recorded in METAL-ANALYSIS. After the test the default state matches M7 (AC-19, REQ-110, 116, NFR-025, 026) — 2026-12-08: **AC-19 passed** with the release bundle (login, 100 mode switches, 3 sleeps, no panic or WindowServer crash). All 13 mapping failures were recreated, 0 command buffer errors. Idle WindowServer CPU on 0.9%, off 0.7%. Restoring failed as in MA-95 and was fixed by window size. M7 after the test (MA-96)
- WI-24.004
  - [X] For a Metal error and a device reset each, panic, WindowServer behaviour and screen recovery or recovery through REQ-117 are recorded. After the test the default state matches M7 (AC-22, REQ-102, 117) — 2026-12-08: **AC-22 passed** with the release bundle. Another app's device loss (long compute) does not affect WindowServer. On one device reset there was no panic; WindowServer died with SIGBUS in a Mesa ring write, restarted by itself and returned to the login window (the session ends; SSH recovery not needed). M7 after the test (MA-97)
- WI-24.005
  - [X] AC-14 to 18 results are recorded as the same as v0.10.0 (or with differences and causes) (AC-21, REQ-116, NFR-025) — 2026-12-08: **AC-21 passed** with the release bundle (AC-14 to 18 the same as v0.10.0). The two reported failures were display sleep (mode switches not applied) and a recovery count read defect in `p13-reset.sh` (fixed). WindowServer CPU right after boot is higher than v0.10.0 (cause not confirmed). Host `eglMakeCurrent failed` after reset is known T-09 (MA-98)
- WI-24.006
  - [X] There is M9 verdict material and the user decided the M9 verdict, Q-06, Q-27 and the next stage — 2026-12-08: `work-items/WI-24.006-m9-verdict.md`, M9 partially achieved (A, main merge and v0.11.0 at the end of P25), Q-06 personal use kept (public later under review), Q-27 C (M7 default) plus a settings pane and a host recovery script (REQ-121, 122), next stage A (wrap-up, P25)

### P25. Wrap-up: settings pane, recovery script, release

The wrap-up stage from the M9 verdict (2026-12-08, REQUIREMENT v4.5, v4.6). Real use defaults to M7 (Q-27 C). At the user's request this stage adds a System Settings pane to turn the WindowServer switch on and off (with a detailed explanation and how to return to M7), a host SSH recovery script and a display name for the window size agent ("VirtioVGA Dynamic Resize"), and finishes with the `main` merge and `v0.11.0` (**v0.11.0**). Details in phases/PHASE-PLAN-25.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-25.001 | Switch script (`metal-ws.sh status, on, off`) | 1 |
| [X]    | WI-25.002 | System Settings pane (state, switch, explanation, how to revert) | 2 |
| [X]    | WI-25.003 | Host recovery script (to M7 over SSH) | 0.5 |
| [X]    | WI-25.004 | Window size agent display name "VirtioVGA Dynamic Resize" | 0.5 |
| [X]    | WI-25.005 | Package and documents | 1 |
| [X]    | WI-25.006 | Integration check (switching with the pane and script) | 1 |
| [X]    | WI-25.007 | Release: 0.11.0, `main` merge, `v0.11.0` | 0.5 |

- WI-25.001
  - [X] `status`, `on` and `off` change the boot-args in `config.plist` as expected, keep other arguments and leave a backup. If prerequisites are not met, `on` stops with the reason (REQ-116, 121) — 2026-12-08: `packaging/metal-ws.sh`. Checked in the VM: `status` (no root, including `--keys`), a nonexistent EFI device → stops (exit 1), `off --dry-run` (nothing to change), `on --dry-run` (adds only the two arguments and keeps the others), `on` → backup, `plutil -lint` passes, next boot on, `off` → only the two arguments removed and the final `config.plist` is byte-identical to the start. The next-boot state reaches the pane through a state file (`metal-ws.state`, readable without root). The path where `on` stops on unmet prerequisites was not exercised, since the prerequisites were not changed on this VM. Backups leave `._` files on the EFI (FAT) partition (same as the existing `opencore-setup.sh`)
- WI-25.002
  - [X] The pane appears in System Settings, shows state, prerequisites, explanation and how to revert in Korean and English, and the switch changes the setting after administrator authorization. Light and dark captures and results of pressing every button and switch exist (REQ-121) — 2026-12-08: `prefpane/` (AppKit `NSPreferencePane`, UI built in code without a nib, Korean and English `Localizable.strings`), `prefpane/build.sh`, `scripts/prefpane.sh install|uninstall`. The unsigned pane appears at the bottom of macOS 15 System Settings (`legacyLoader` process). User test: switch on → confirm → cancelling authorization returns it to off, on → authorize → next boot On, restart notice, Restart button enabled, cancelling the restart confirmation does not restart, off → Off, Refresh, all normal. At the end `config.plist` and the state file match the start. The screen was checked in Korean and English × light and dark with a tool that loads the pane and draws it to PNG (`tests/prefpane/render.m`), saved in `docs/screenshots/prefpane/` (excluded from the repository by `.gitignore`, VM only) (hid the empty notice line, fixed the wrap width and the empty row in the state table). In real System Settings the user checked Korean (after changing the system language) and English, and scrolling to the end of the explanation. Not a browser UI, so this was used instead of Playwright
- WI-25.003
  - [X] On the host, `--dry-run` shows the VM state and `off` changes nothing when the switch is off. No password is stored (REQ-117, 122) — 2026-12-08: `scripts/host/vv-recover-m7.sh` (Linux host, bash). Checked on the host: syntax (`bash -n`), no argument or a wrong option → usage, exit 2, an unreachable address → connection failure notice with other recovery methods, exit 1, `--dry-run` → shows only the VM state, exit 0. User test: `off` with `--no-reboot` → after entering the VM sudo password it ended with "M7 from the next boot", and since the switch was already off `config.plist` did not change (no new backup). The path with a reboot is left to WI-25.006, and the path where the VM has no switch script is not confirmed
- WI-25.004
  - [X] Login Items shows "VirtioVGA Dynamic Resize" (capture) and window size auto-switching still works (REQ-043, 123) — 2026-12-08: Wrapped the agent in an app bundle `VirtioVGA Dynamic Resize.app` (`packaging/build-vvresize-app.sh`, background app). The planned `AssociatedBundleIdentifiers` link alone still showed "vvresize" (unidentified developer) (the link is used only when both are signed with the same Team ID; unsigned per Q-06 A). So the executable inside the bundle is itself named "VirtioVGA Dynamic Resize", and Login Items shows that name (user confirmed). The link setting is kept for future signing. LaunchAgent, `build-pkg.sh`, postinstall (removes the old `vvresize`) and the development `vvresize-agent.sh` updated. Window size auto-switching confirmed (switches to 1853×1009 and 1834×1011 succeeded, 1600×900 after restoring the window)
- WI-25.005
  - [X] Installing the package adds the switch script, pane and agent and uninstalling removes them all; the commands in the documents work in the VM (REQ-121, 122, 123) — 2026-12-08: `build-pkg.sh` adds `metal-ws.sh`, the settings pane (`/Library/PreferencePanes`) and the agent app bundle. `uninstall.sh` first turns the switch off (`metal-ws.sh off`) and also removes the pane. Package build (including kernel build and unit tests) exit 0, home path check passed. Install check: after `installer` and a reboot the pane, switch script, agent (running) and kext are in place, 0 M7 regression failures. Uninstall check (after host copy `pre-wi25005`): pane, support folder, LaunchAgent, kext and package receipt removed, agent stopped, OpenCore helper kext disabled; the Metal bundle remains (managed separately by `metal-bundle.sh`, as documented). Restored from the copy afterwards, 0 regression failures. Documents: METAL (§8 WindowServer compositing, status and version), INSTALL (component table, §10.5), README (status, stages, documents, folders), Korean and English. Package version is still 0.10.0 (0.11.0 in WI-25.007)
- WI-25.006
  - [X] Switching on and off with the pane and returning to M7 with the host script work with real reboots, and the final state matches M7 (REQ-117, 121, 122, NFR-025) — 2026-12-08: after host copy `pre-wi25006`. (1) Switched on in the pane → restarted with the pane's Restart button → both arguments in boot-args, this and next boot on, WindowServer created the device and `Metal compositor activated.`, 0 command buffer errors, screen normal (user). (2) `vv-recover-m7.sh` from the host (with reboot) → after the VM came back both arguments were gone, this and next boot off, 0 WindowServer device creations, compute normal. (3) Switched on in the pane and off again without a restart → restart → stays off, 0 M7 regression failures. The final state matches M7
- WI-25.007
  - [X] Regressions pass with the 0.11.0 build and `main` and `v0.11.0` are on the remote — Final (2026-12-08): with the license notice work committed, rebuilt unit tests, bundle and package, installed the package and bundle and rebooted: kext 0.11.0, notices in the bundle, package and pane, 0 failures in all regressions. Fast-forwarded `main` again and created the annotated tag `v0.11.0` anew on this final commit (no binary release). Why it was reopened: the `v0.11.0` tag was deleted (local and remote) on the user's instruction to add the license notice work (third-party notices, the pane's Licenses button, README trademarks and cautions). The tag is created again after the final update. Earlier record: — 2026-12-08: kext and helper kext `Info.plist` 0.11.0 (bundle, settings pane, agent and package follow). 164 kernel unit tests and the Linux converter (build, kernels 34, render 28) pass. Installed `VirtioVGA-0.11.0.pkg` and the bundle and rebooted: kext 0.11.0 loaded, 0 failures in all regressions (`mtlfaildump` is debug-only). Fast-forwarded `main` to `feature/metal` and pushed the annotated tag `v0.11.0` (no binary release, confirmed by the user)
- After the release (outside WIs, user request, REQUIREMENT v4.7)
  - 2026-12-08: Created the public repository `good-ghost/OSX-VirtioMETAL` with a new history and the `v0.11.0` tag. The public copy is made with `scripts/export-public.py`; the pre-export check replaced the real MAC and ROM values in MACOS-PATCH with example values. Wiki and Projects turned off, topics added, private vulnerability reporting turned on (user)
  - 2026-12-08: Added SECURITY.md (ko/en) and pushed it to the public repository's `main` (1 commit after the tag). Published the GitHub release `OSX-VirtioMETAL 0.11.0` with notes only (no binaries, Latest)

### P26. Deferred items: boot logo, performance, shaders, binary release

This phase handles the boot logo, remaining shaders and performance work deferred at the M9 verdict, plus the binary release preparation left after the source was made public (REQUIREMENT v4.7), in one phase (user choice on 2026-12-08, REQUIREMENT v4.8). The four tracks do not wait on each other, and the phase ends with an integrated retest and `v0.12.0` (**v0.12.0**). Whether binaries are attached to the release is decided by the user in WI-26.009. Details in phases/PHASE-PLAN-26.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-26.001 | Reproduce the boot logo defect and find its cause | 1 |
| [X]    | WI-26.002 | Fix the boot logo and retest | 1 |
| [X]    | WI-26.003 | Performance baseline (measurement that can be turned on in release, v0.11.0 baseline) | 1 |
| [X]    | WI-26.004 | Performance: command buffer gaps | 2 |
| [X]    | WI-26.005 | Performance: upload and readback copies | 2 |
| [X]    | WI-26.006 | Shader feature survey (actual use counts, Vulkan mapping, device support) | 0.5 |
| [-]    | WI-26.007 | ~~Converter: framebuffer fetch and attachment reads~~ (cancelled) | 2 |
| [-]    | WI-26.008 | ~~Converter: other features in use~~ (cancelled) | 2 |
| [X]    | WI-26.009 | Binary release decision material (R-15, R-21, user decision) | 1 |
| [X]    | WI-26.010 | Distribution bundle and install guide | 1.5 |
| [X]    | WI-26.011 | Integrated retest | 1.5 |
| [X]    | WI-26.012 | Release: 0.12.0, `main` merge, `v0.12.0`, public repository | 0.5 |
| [X]    | WI-26.013 | Buffer memory pool size classes (added in WI-26.011) | 1 |

- WI-26.001
  - [X] When and where the red rectangle appears and what the bundle processed at that time are recorded, and the cause (or cause candidates and their evidence) is in METAL-ANALYSIS (REQ-110, NFR-025) — 2026-12-09: the cause is not the Metal bundle but this repository's kernel driver taking over the screen during boot (METAL-ANALYSIS MA-99). Host screen recordings measured the logo image rectangle at (243, 0, 0) and a cyan progress bar for 0.7 to 0.9 seconds at about 10 to 15% of the bar. It appears with the switch on, with the switch on and the bundle refusing WindowServer, with AMFI off only and in M7, and not with the driver off (`-vvideooff`). The bundle was idle at that time. The investigation confirmed the logo image path (new `mtlcarender gray` scenes) and the color conversion shader of the boot window (run on the host RADV) are correct. Cause candidate: in the gap between the driver's first control command and its first SET_SCANOUT, QEMU shows a screen that reads the pixel X byte as red (not confirmed). The debug bundle keeps gate-file switches for investigation (boot screen dump, shader bitcode and draw input records, refusing WindowServer). End state M7, 0 regression failures with the release bundle
- WI-26.002
  - [X] Host screen recordings of M7 and switch-on boots show no red frame, and kernel unit tests and M7 regressions have 0 failures. If it cannot be fixed, the evidence and the user decision are recorded (after WI-26.001 the place to fix moved to the kernel driver's screen takeover) (REQ-110, NFR-025) — 2026-12-09: the boot screen copy is dropped and the first scanout opens with a black screen (user instruction, REQ-035 v4.9, METAL-ANALYSIS MA-100). In the QEMU 10.0 source the display switches from VGA to virtio-gpu at the first SET_SCANOUT, and the red frame was the host showing the copied boot screen differently for about 0.7 seconds right after it. Filling the X byte (our screen, VGA memory) and the B8G8R8A8 format had no effect and were reverted. M7 boot recording: 0 red frames, the logo and progress bar disappear for 0.7 seconds and reappear. Timestamps since boot (`t=<ms>`) added to the driver log. The flicker is recorded in INSTALL §8 and the red rectangle sentence is removed from METAL §8 and the settings pane help (pane rendered in Korean/English, light/dark). End state M7: 164 kernel unit tests, 0 failures in all regressions (a transient Vulkan init failure on the first run right after login is recorded in MA-100)
- WI-26.003
  - [X] Measurement can be turned on and off in the release bundle (no records when off), and the procedure and v0.11.0 baseline are in METAL-ANALYSIS (NFR-026) — 2026-12-09: measurement can be turned on in release (`VVMETAL_MEASURE=1` or the gate file `/private/var/tmp/vvmetal-measure`, 0 `timing` lines when off), counts per range added for GPU time and completion gaps. Summary `scripts/metal-timing.py`, procedures `tests/metal/perf-apps.sh` and `tests/metal/perf-ws.sh`. Cost: the same run time off and on (`mtlrender` 6.42/6.42 s etc.). Baseline (METAL-ANALYSIS MA-101): allowed apps average 4 to 6 ms of GPU time with 0 over a frame, WindowServer idle 2.2 ms GPU and 1.7% CPU, window move 24.8 ms average with 26% over, mode switches 26.6 ms with 27% over (clustered at 50 to 100 ms), 0 stale uploads. Measurement documented in METAL §5. End state M7, 0 failures in all regressions
- WI-26.004
  - [X] The changes and before and after values (gap distribution, rate of GPU work over one frame, WindowServer CPU) are recorded, nothing got worse and regressions have 0 failures (NFR-026) — 2026-12-09: the delay was split and the cause found: GPU time in WindowServer mode switches clustered at 50 to 100 ms because 275 buffer releases (mapped memory release, T-12) each blocked for 105 ms on average (METAL-ANALYSIS MA-102). Host-visible buffer memory is now allocated in power-of-two classes, kept in a pool (cap 64 MiB) on release and reused (zero-filled, emptied on window quota failure, released before backend teardown). 10 mode switches: GPU average 30.1 → 1.5 ms, over a frame 31% → 0.7%, buffer releases 275 → 9. Allowed app `mtlcompute` 64.4 → 7.3 s, other GPU averages unchanged. Idle WindowServer CPU 1.7 → 1.4%. The window move phase had too few submissions to compare (recorded). Measurements added (commit, submit, service, deliver, depth, free, imagefree); `mtlbuffer` compares after emptying the pool and tests zero fill. METAL §4 and METAL-DESIGN updated. End state M7, 0 failures in all regressions
- WI-26.005
  - [X] Before and after copy counts and bytes are recorded, all allowed-app scenes match the reference, WindowServer has 0 stale uploads and regressions have 0 failures (NFR-026) — 2026-12-09: uploads are skipped when the IOSurface seed is unchanged since the image last matched (METAL-ANALYSIS MA-103, METAL-DESIGN). A test with CPU edits in between (cpuedit) added to `mtlsurfaceseq`; both the old and new bundle pass. WindowServer, 10 mode switches: uploads 315 (249 MiB) → 117 (69 MiB, 84 skipped), 0 stale uploads, GPU average unchanged at 1.5 ms, no display problems (user). Writebacks are not reduced since another process may read them. End state M7, 0 failures in all regressions
- WI-26.006
  - [X] Use counts per feature, the Vulkan mapping and device support, and the list to implement are in METAL-ANALYSIS (REQ-111, 118) — 2026-12-09: unsupported feature use counts (METAL-ANALYSIS MA-104): 161 QuartzCore and 37 SkyLight functions extracted with the new tool `mtlfuncdump` and converted (130 and 25 converted); framebuffer fetch 11, imageblocks 13, SIMD-group index 1, non-constant offsets 2. 0 conversion failures in WindowServer at run time (five switch-on boots), and the device answers no for every GPU family, so QuartzCore does not choose these paths. Vulkan mapping: framebuffer fetch → `VK_KHR_dynamic_rendering_local_read` (host and Venus support it), SIMD-group index → `SubgroupId`, no equivalent for imageblocks. List to implement: nothing used at run time → WI-26.007 and 008 await the user's decision
- WI-26.007
  - [-] ~~Test shaders pass conversion and `spirv-val`, allowed-app results match the reference, and the Linux converter tests and regressions have 0 failures (or the reason for cancelling if unused) (REQ-111, 118, NFR-019)~~ — **Cancelled (user decision 2026-12-09)**: framebuffer fetch is not used at run time (METAL-ANALYSIS MA-104)
- WI-26.008
  - [-] ~~Tests pass for every added feature, the before and after QuartzCore default library conversion counts are recorded, and the Linux converter tests and regressions have 0 failures (REQ-111, 118, NFR-019)~~ — **Cancelled (user decision 2026-12-09)**: none of the features to add is used at run time (MA-104)
- WI-26.009
  - [X] The decision material (`work-items/WI-26.009-binary-release-decision.md`) exists and the user decision is recorded with the date (REQ-124, Q-06, R-15, R-21) — 2026-12-09: decision material `work-items/WI-26.009-binary-release-decision.md` (R-15 Venera header reading record, no expert check yet; R-21 analysis principles; binary contents checked: only our code plus Mesa and LLVM, no Apple code or shaders, notices included; how similar projects distribute; options A, B, C). User decision "A. keep source only": no binaries attached to releases (REQUIREMENT v4.10). The distribution bundle (WI-26.010) is built and tested but not attached
- WI-26.010
  - [X] The bundle script produces the bundle and sha256 (exit code 0), the checks find nothing, and the bundle and guide alone install and uninstall on a test VM copy (REQ-124) — 2026-12-09: `packaging/make-dist.sh` (bundle, per-file SHA256SUMS, zip and sha256), install guides `packaging/dist/README-INSTALL.md` and `.en.md`, distribution mode of `metal-bundle.sh` (the bundle next to it, checks for 24H241, the driver and SIP; remove and purge need only sudo). Checks passed (bundle signature; no `.metallib` `.air` `.bc` `.dSYM`; no user name, home or host name in the bundle or expanded package); planting the home path made it fail with exit code 1. On a test VM copy (`pre-wi26010`), after removing the development install, the driver and Metal bundle were installed from the bundle and guide alone with 0 failures in all regressions, removing them as the guide says deleted everything, and the copy was restored. INSTALL §10 and §11, CLAUDE.md. Not attached to public releases (WI-26.009)
- WI-26.011
  - [X] 0 failures in all regressions, no panic, WindowServer crash or red boot logo frame with the switch on (black first scanout, WI-26.002), performance no worse than the v0.11.0 baseline, and the end state the same as M7 (AC-19, 21, 22, NFR-025, 026) — 2026-12-10: after installing the release build (164 unit tests, converter 34 kernels and 28 render), with the switch on: 0 red boot logo frames (recording), login, `perf-ws.sh all`, 20 mode switches, 3 sleeps, no panic or WindowServer crash, GPU average 1.5 to 1.6 ms with 0.3 to 0.8% over a frame (v0.11.0: 26.6 ms, 27%), 0 stale uploads. The first measurement found a buffer pool regression (at large HiDPI modes mapping failures could not be recovered and 5 command buffers were not submitted); after fixing it in WI-26.013 a new measurement recovered all of them. End state M7, 0 failures in all regressions (METAL-ANALYSIS MA-105, 106)
- WI-26.012
  - [X] Regressions pass with the 0.12.0 build, `main` and `v0.12.0` are in the development and public repositories, and the public release follows the WI-26.009 decision (REQ-124) — 2026-12-10: kext and helper kext `Info.plist` 0.12.0 (bundle, settings pane, package and distribution bundle follow). 164 kernel unit tests and the Linux converter (build, 34 kernels, 28 render) pass. Installed `VirtioVGA-0.12.0.pkg` and the bundle and restarted: kext 0.12.0 loaded, 0 failures in all regressions. Distribution bundle 0.12.0 passes its checks (not attached). After user confirmation ("proceed with everything" (전부 진행)): `main` fast-forward merge and annotated tag `v0.12.0`; public repository with the public copy, tag `v0.12.0` and a GitHub release (notes only, no binaries, WI-26.009). The OpenCore helper kext source did not change, so the older copy (0.9.0) in the EFI was kept
  - Publication record (2026-12-10): public copy commit `38cae18` on the public repository `main` (44 files, privacy check and 0 broken links, no binaries) and annotated tag `v0.12.0`. GitHub release `OSX-VirtioMETAL 0.12.0` published with notes only (Korean and English, no binaries, Latest). The `v0.11.0` tag and release are unchanged
- WI-26.013
  - [X] At large HiDPI modes every mapping failure recovers with 0 unsubmitted command buffers, GPU time stays at the WI-26.004 level, and regressions have 0 failures (NFR-026, REQ-102) — 2026-12-10: buffer memory pool classes changed from powers of two to eight steps per octave (growth under 12.5%), minimum 4 KiB. In the same measurement all 6 mapping failures recovered with 0 unsubmitted, GPU average unchanged (1.5 ms), 0 failures in allowed-app regressions (METAL-ANALYSIS MA-105, METAL-DESIGN)

### P27. Compute usability, tool polish, shader resumption, new macOS build survey

This phase handles the four lines left after P26 (compute usability, tool and boot polish, resuming the cancelled shader features, and a new macOS build survey) in one phase (user choice 2026-12-10, REQUIREMENT v4.11). The four lines do not wait for each other, and the phase ends with an integrated retest and `v0.13.0` (**v0.13.0**). The user decides the Finder allowance method (Q-28) and the build to survey (Q-29) when those WIs start, and whether to widen the supported builds in WI-27.010. Details are in phases/PHASE-PLAN-27.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-27.001 | Compute feature survey (device support, AIR calls, list to add) | 0.5 |
| [X]    | WI-27.002 | Converter: atomics | 2 |
| [X]    | WI-27.003 | Converter: SIMD-group functions and built-ins | 2 |
| [X]    | WI-27.004 | Allowing apps opened from Finder (Q-28) | 2 |
| [X]    | WI-27.005 | Tools: overlay detection on a boot with the driver off | 0.5 |
| [X]    | WI-27.006 | First-scanout blink observation and improvement attempt | 1 |
| [-]    | WI-27.007 | ~~Converter: framebuffer fetch and attachment reads (WI-26.007 resumed)~~ (cancelled) | 2 |
| [X]    | WI-27.008 | Converter: remaining shader features (WI-26.008 resumed) | 2 |
| [X]    | WI-27.009 | New macOS build survey (Q-29, the user prepares the VM) | 2 |
| [X]    | WI-27.010 | Supported build decision material (user decision) | 1 |
| [X]    | WI-27.011 | Integrated retest | 1.5 |
| [X]    | WI-27.012 | Release: 0.13.0, `main` merge, `v0.13.0`, public repository | 0.5 |

- WI-27.001
  - [X] Device support, AIR call names and SPIR-V mappings, and the list to add are in METAL-ANALYSIS (REQ-120) — 2026-12-10: device (new tool `vkcaps`): all subgroup operations supported (default 64, can be fixed to 32 with `subgroupSizeControl`), 32- and 64-bit integer atomics supported, no floating-point atomic extension. AIR call names of test kernels and their SPIR-V mappings; 46 of 118 system metallibs use atomic, SIMD or quad calls (most used: integer atomic add 20, `simd_shuffle_down` 18). The current converter refuses them with names. The list to add is METAL-DESIGN §5.9 (METAL-ANALYSIS MA-109)
- WI-27.002
  - [X] Test kernels pass conversion and `spirv-val`, results match CPU values, and the Linux converter tests and regressions have 0 failures (REQ-120, NFR-019) — 2026-12-10: all 32-bit integer atomics (device and threadgroup), floating-point add and subtract (compare-exchange loop, user decision "add it with a compare-exchange loop" (비교-교환 반복으로 넣음)) and exchange, and `threadgroup` variables inside kernels were added. Six test kernels (`atomic.metal`) match the CPU reference on Linux RADV (40 checks) and the VM bundle (`mtlcompute` 323, 4 times). 67 converter unit tests, 116 spirv-val, 28 render, random 221, 0 failures in allowed-app regressions. Floating-point atomic add is slow under contention on one address (2^20 threads 1.57 seconds, recorded as a known limitation in the METAL document) (METAL-ANALYSIS MA-110)
- WI-27.003
  - [X] Test kernels pass conversion and `spirv-val`, results match CPU values, `threadExecutionWidth` matches the device, and regressions have 0 failures (REQ-120, NFR-019) — 2026-12-10: 7 SIMD built-in arguments, reductions, scans, shuffles (out-of-range lanes keep their value), fills, broadcasts, votes, ballot, quad functions, the SIMD barrier and LLVM `freeze` were added. The bundle fixes the subgroup size of all compute pipelines at 32 with `threadExecutionWidth` 32 (previously 64) and enables `shaderSubgroupExtendedTypes`. Nine test kernels (`simd.metal`) match the CPU reference on Linux RADV (49 checks) and the VM bundle (`mtlcompute` 351, 4 times). 68 converter unit tests, 127 spirv-val, 28 render, random 221, 0 failures in allowed-app regressions and `vk_check` (METAL-ANALYSIS MA-111)
- WI-27.004
  - [X] An app on the list opened from Finder sees the device, apps not on the list and WindowServer do not, login and restart work, and regressions have 0 failures (REQ-125, REQ-094) — 2026-12-10: as decided in Q-28 ("root-owned allow list file"), the bundle checks `/Library/Application Support/VirtioVGA/metal-apps.txt` (root-owned, bundle IDs). WindowServer, `/System` and `com.apple.*` excluded; management script `metal-apps.sh` (in the pkg). Test app with `open`: listed → device and compute correct, not listed → 0 devices. Rebooted with the list present: login and WindowServer normal, 0 crashes. 168 unit tests, 0 regression failures. The allowance state is shown by `metal-apps.sh list` and bundle records (METAL-ANALYSIS MA-112)
- WI-27.005
  - [X] Both tools work on an overlay booted with `-vvideooff`, the original VM check is unchanged, and unit tests and regressions have 0 failures (REQ-126) — 2026-12-10: with the driver attached the tools decide by `VVDeviceFeatures` as before, otherwise by the virtio-gpu PCI BAR4 size (test VM hostmem 256 MiB, original MSI-X 4 KiB, threshold 64 MiB). The original side's BAR4 was checked by a host QEMU comparison, and a simulated original is refused in function tests. On a `-vvideooff` boot the user ran `metal-bundle.sh install` and `p10-overlay.sh args` and neither stopped. INSTALL ko/en updated. 164 unit tests, end state M7 with 0 regression failures (METAL-ANALYSIS MA-107)
- WI-27.006
  - [X] Tried methods and recordings are in METAL-ANALYSIS; a better method is added if found, otherwise it stays a known limitation; 0 red frames and 0 regression failures (REQ-035) — 2026-12-10: the first SET_SCANOUT is postponed until the first mode change (or 30 seconds) and our screen is mirrored into VGA memory every 50 ms meanwhile (the fourth byte gets the blue byte, because the host VGA display reads that byte as blue). 4 recordings: no 0.7-second flicker in the middle of boot, continuous logo and progress bar, about 0.5 seconds of black screen right before the login screen, 0 red frames. User decision "make it the default" (기본으로 바꿈) (`vvideo_boot_hold=0` restores the old behaviour), REQ-035 v4.12, INSTALL ko/en. 164 unit tests, end state M7 with 0 regression failures (METAL-ANALYSIS MA-108)
- WI-27.007
  - [-] ~~Test shaders pass conversion and `spirv-val`, allowed-app results match the reference, and the Linux converter tests and regressions have 0 failures (REQ-111, 118, NFR-019)~~ — **Cancelled (user decision "cancel again and go to WI-27.008" (다시 취소하고 WI-27.008로), 2026-12-10)**: the Venus device (104 extensions) lacks `VK_KHR_dynamic_rendering_local_read` and `VK_EXT_rasterization_order_attachment_access` (host RADV supports them), the only remaining way is copying the render target to a texture per draw (without ordering overlapping primitives in one draw), and x86 macOS apps use framebuffer fetch only on Apple GPU families, so they do not use it on our device (all families no; MA-104 runtime use 0)
- WI-27.008
  - [X] Each added feature passes its tests, before and after conversion counts of the QuartzCore default library are recorded, and the Linux converter tests and regressions have 0 failures (REQ-111, 118, NFR-019) — 2026-12-10: depth texture (`depth2d`) compare sampling, sampling and reads, gradient sampling, and 8- and 16-bit buffer writes (word packing or atomic and and or) were added. Tests: 5 narrow write kernels match CPU values on Linux RADV (54 checks) and the VM (`mtlcompute` 366), depth and gradient on VM `mtlsample` 15. 70 converter unit tests, 139 spirv-val, 28 render, 0 regression failures. QuartzCore conversions 130 → 131, SkyLight unchanged at 25 (remaining failures: framebuffer fetch, imageblock, unspecialized function constants, non-constant offsets) (METAL-ANALYSIS MA-113)
- WI-27.009
  - [X] A per-build comparison table and test results are in METAL-ANALYSIS, and the original and existing test VMs were not touched (REQ-127, NFR-020, 022) — 2026-12-10: following the user decision (Q-29), surveyed the Ventura 13.7.8 `22H730`, Sonoma 14.8.9 `23J631`, Tahoe 26.7.3 `25G342` and Sequoia 15.8.3 `24H241` images in turn. `mtlifacedump` and `iface-compare.py`: `_limits` is the same on Sonoma and Tahoe, Ventura has 64 fields (refused by the bundle). `bitcodeData` is on `_MTLFunction` everywhere. Added required methods are implemented by `_MTLDevice` or already by the bundle (SDK 26.2). The products use deployment target 15.0 and kext KPI 24, so they cannot run on 13 or 14 (no run tests). On a Tahoe test VM (installed by the user) the kext and bundle work as they are and, with the build check overridden, create the device; compute, texture, state, blit, buffer and queue tests have 0 failures. The only failure cause is the Tahoe compiler's new read form (`air.get_read_sampler`, AIR v28): 3 read shaders, QuartzCore and MPS fail to convert. The development VM only built, the Ventura, Sonoma and Sequoia images only ran the tool (METAL-ANALYSIS MA-114)
- WI-27.010
  - [X] The decision material (`work-items/WI-27.010-macos-build-decision.md`) and the user decision are recorded with dates, and NFR-022 and the code match the decision (REQ-127, NFR-022) — 2026-12-10: decision material `work-items/WI-27.010-macos-build-decision.md` (options A keep, B add Tahoe, C add 13 and 14, D move to Tahoe, each with its size; recommended B1). User decision **C, the four builds 13, 14, 15 and 26, in the next phase (P28)**. It is large (8 man-day or more), so P27 does not change the check: NFR-022 v4.15 keeps `24H241` until P28 and the code is unchanged (REQUIREMENT v4.15, Q-05 changed)
- WI-27.011
  - [X] 0 failures in all regressions, no panic, WindowServer crash or red boot logo frame in the switch-on test, performance not worse than v0.12.0, and the end state is the same as M7 (AC-19, 21, 22, NFR-025, 026) — 2026-12-11: after installing the release build (`e140d12`), converter (70 unit, 54 kernels, 28 render), 168 unit and M7 regressions with 0 failures. Switch on: 0 red boot logo frames (recording), login, `perf-ws.sh all` (idle CPU 1.5%, mode switch GPU average 1.50 ms with 0.26% over one frame, 0 stale uploads), 20 mode switches, 3 sleeps, an allowed app opened from Finder works, no panic or WindowServer crash. One of 17 mapping failures was not recovered and one command buffer was not submitted (one frame) — user decision "record as a known limit" (알려진 한계로 기록) (the same window share limit as MA-92, a P28 candidate). End state M7, 0 regression failures (METAL-ANALYSIS MA-115)
- WI-27.012
  - [X] Regressions pass with the 0.13.0 build, `main` and `v0.13.0` are in the development and public repositories, and the public release has notes only (REQ-124) — 2026-12-11: kext and helper kext `Info.plist` 0.13.0 (the bundle, settings pane, package and distribution bundle follow). 168 kernel unit tests and the Linux converter (70 unit, 54 kernels, 28 render) pass. `VirtioVGA-0.13.0.pkg` and the bundle installed and rebooted, kext 0.13.0 loaded, 0 failures in all regressions. Distribution bundle 0.13.0 checks pass (not attached). After user confirmation ("proceed with all" (전부 진행)), `main` fast-forward merge and annotated tag `v0.13.0` pushed to the development repository, public copy, tag and notes-only release on the public repository
  - Publication record (2026-12-11): public copy commit `caa2d0a` on the public repository `main` (78 files, privacy check and 0 broken links, no binaries) and annotated tag `v0.13.0`. GitHub release `OSX-VirtioMETAL 0.13.0` published with notes only (Korean and English, no binaries, Latest). The `v0.11.0` and `v0.12.0` tags and releases are unchanged

### P28. Supported build expansion and install and screen defect fixes

This phase handles the P27 supported build decision (WI-27.010: the four builds 13, 14, 15 and 26, Q-05 v4.15) and the defects found after v0.13.0 (MA-115, 116) in one phase (user choice 2026-12-11: fix the two defects, improve the unsubmitted buffer, REQUIREMENT v4.16). The three defects come first; the 13/14 pre-check (Q-31) decides whether to continue, followed by one build with deployment target 13.0, per-build handling in the kext and bundle, converter AIR forms and per-build regressions, ending with `v0.14.0` (**v0.14.0**). The user decides the builds allowing the switch with Q-30. Details are in phases/PHASE-PLAN-28.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-28.001 | Defect: boot screen hold end condition | 1 |
| [X]    | WI-28.002 | Defect: pkg install on a new VM with SIP on | 0.5 |
| [X]    | WI-28.003 | Unsubmitted command buffers in switch-on mode switches | 1.5 |
| [X]    | WI-28.004 | 13/14 pre-check (Q-31) | 1.5 |
| [X]    | WI-28.005 | One build with deployment target 13.0 | 2 |
| [X]    | WI-28.006 | kext: loading and 2D on four builds (13/14 MSI-X investigation, polling fallback, Q-31) | 2.5 |
| [X]    | WI-28.007 | Bundle: build list check and per-build differences (Q-30) | 2 |
| [X]    | WI-28.008 | Converter: AIR v28 read form | 1 |
| [X]    | WI-28.009 | Converter: AIR from the 13/14 compilers | 1.5 |
| [X]    | WI-28.010 | Per-build regressions | 2 |
| [X]    | WI-28.011 | Docs: supported build table and install order | 1 |
| [X]    | WI-28.012 | Integrated retest | 1.5 |
| [X]    | WI-28.013 | Release: 0.14.0, `main` merge, `v0.14.0`, public repository | 0.5 |

- WI-28.001
  - [X] Under the same-resolution condition `VVBootScreen` ends by the mode setting, not by timeout, recordings show no color shift, black areas or red frames, behaviour under a different resolution is the same as v0.13.0, and unit tests and regressions have 0 failures (REQ-035) — 2026-12-11: `changeMode` ends the hold even for the same mode (`endBootHoldForModeSet`) and ending by timeout does not clear the screen (`vv/BootHold.hpp`, 174 unit tests). Boot at 1280×800 gives `held 16ms end=mode-set`, recordings show 0 color shift, black areas and red frames. At 1600×900 WindowServer first sets the same mode, so the roughly 0.8-second blink during boot (v0.12.0 behaviour) returns — by user decision "A, end at the same-mode setting" (A 같은 모드 설정에서 바로 끝냄) this behaviour replaces "a different resolution behaves as v0.13.0" (REQUIREMENT v4.17). M7 regressions 0 failures. Checking on Tahoe is in WI-28.010 (METAL-ANALYSIS MA-117)
- WI-28.002
  - [X] On a new VM with SIP on, following the guide finishes the install in one go, the install on a VM with SIP relaxed is unchanged, and regressions have 0 failures (REQ-124) — 2026-12-11: when SIP blocks registration, the postinstall leaves a "registration pending" marker and ends successfully. While registration is pending and SIP is on, `opencore-setup.sh` only lowers SIP and leaves the helper kext off (1 of 2); run again after a restart, it registers after confirmation and turns the helper kext on. README-INSTALL and INSTALL ko/en order updated. On a clean Sequoia (SIP on) the install finished without failure messages or a stuck screen, answering N changes nothing, and reinstalling on a VM with SIP relaxed is unchanged, and development VM M7 regressions after installing the final pkg have 0 failures (METAL-ANALYSIS MA-118)
- WI-28.003
  - [X] The reproduction test and 40 switch-on mode switches have 0 unsubmitted command buffers, performance is not worse than v0.13.0, and regressions have 0 failures (REQ-129, NFR-026) — 2026-12-11: the cause was the recording objects and staging buffers staying in the encoding thread's autorelease pool, so they did not come back after the GPU finished. `NS_RETURNS_RETAINED`, encoders release the recording in `endEncoding`, autorelease pools inside IOSurface upload and CPU copy, and up to 0.5 s waiting for returns. New reproduction test (`mtlbuffer` in-flight staging) fails 3 of 3 before and passes 3 of 3 after. 40 switch-on mode switches with 0 unsubmitted buffers, GPU average 1.55 ms with 0.04% over (v0.13.0 1.50 ms, 0.26%). Allowed-app A/B shows speed-ups such as `mtlrender` 6.7 → 2.5 s. M7 regressions 0 failures (METAL-ANALYSIS MA-119)
- WI-28.004
  - [X] The 13/14 build and load results per component and the remaining work are in METAL-ANALYSIS, and whether to continue (the Q-31 user decision if it was needed) is recorded with a date (REQ-128) — 2026-12-11: the deployment target 13.0 trial build passes after 4 bundle code changes (availability marks for 15.0 and 14.0 APIs). On Ventura and Sonoma the pkg install (new VM path) and the kext (KPI 22.0) load work. On both 13 and 14 MSI-X interrupt registration fails (Ventura INTx gets 0 interrupts). Sonoma with polling: 2D normal, device created, 10 of 12 regressions pass (the 2 failures are the 14 constant sampler form). Ventura is refused by the 64-field `_limits`. User decision Q-31 "continue: MSI-X investigation + polling fallback" (계속: MSI-X 조사 + 폴링 대체) (METAL-ANALYSIS MA-120)
- WI-28.005
  - [X] Every product has minimum OS 13.0 and builds without warnings, and development VM regressions have 0 failures (REQ-128, NFR-008) — 2026-12-11: the deployment target lives in one place, `scripts/macos-target.sh` (`VV_MACOS_MIN=13.0`, `VV_KERNEL_MIN=22.0.0`), read by 12 build scripts. The 3 `Info.plist` templates use `@MIN_MACOS@`; the kext and helper kext KPI 22.0 and the `opencore-setup.sh` minimum kernel 22.0.0 are checked against the shared values at build time. The bundle marks 9 15.0 APIs and one 14.0 constant with availability (MA-120). LLVM, the Vulkan loader, Mesa, kext, bundle, tools, pkg and distribution bundle rebuilt from scratch on the development VM: minimum OS 13.0 for every product (bundle, ICD, loader, tools, kext, settings pane, agent and `vvstat` in the pkg, LLVM), pkg install condition 13.0, no new warnings compared with the 15.0 build. 174 unit tests, the Linux converter (70 unit, 54 kernels, 28 render) and M7 regressions after installing the 13.0 build have 0 failures
- WI-28.006
  - [X] The kext loads on four builds and the 2D tests (10 mode switches, cursor, 1 sleep, automatic resize) pass, and unit tests and regressions have 0 failures (REQ-128, NFR-008) — 2026-12-11: on 13 and 14 MSI-X cannot be configured through public API (`configureInterrupts` → Unsupported), so the kext falls back to polling when MSI-X fails (`VVIrqFallback`); 15 and 26 stay on MSI-X. Polling costs about as much CPU as MSI-X (`kernel_task` 3.3%). 10 mode switches, one sleep, cursor and auto resize pass on all four builds (0 device errors; the 3 mode failures are outside the driver). The agent now stops the auto-resize loop caused by WindowServer reverting the mode on 14 (the detection path itself did not recur and was not seen). The S3 wake failure on the 26 VM is a known limitation by user decision. 174 unit tests, 0 M7 regression failures on the development VM (MA-121)
- WI-28.007
  - [X] Allowed processes get the device on four builds, builds outside the list are refused, the switch allowance matches the Q-30 decision, and regressions have 0 failures (REQ-128, NFR-022) — 2026-12-11: the bundle check uses a build list (`VVMetalBuilds.h`, 13, 14, 15, 26) and accepts 13's 64-field `_limits`. On all four builds allowed processes get the device without debug bypass (`device allowed` on 13, 14, 26) and test values `24H999` and `24G90` are refused. The WindowServer executable path is the same on all four builds. By Q-30 decision C the switch is allowed only on `24H241` (bundle, `metal-ws.sh`, settings pane; `on` refused on 13, 14, 26). The settings pane gained a build row and no longer cuts off the notice or the top (rendered on 13 and 15). 177 unit tests, 0 M7 regression failures on the development VM (MA-122)
- WI-28.008
  - [X] The v28 test files pass conversion and `spirv-val` and Linux RADV results match CPU values, the sampling, render, MPS and Core Animation tests on Tahoe have 0 failures, and the Linux converter tests and regressions have 0 failures (REQ-128, NFR-019) — 2026-12-12: the converter accepts `air.get_read_sampler` and the longer `air.read_texture_2d` (6 operands) and `air.read_depth_2d` (7) when the sampler is that call's result and the offset is 0. The 5 test files made on Tahoe convert to the same SPIR-V as v27 (`V28Tests.cpp`, spirv-val passes; RADV results are the same because the SPIR-V is). Linux converter 72, spirv-val 144, kernels 54, render 28 with 0 failures. On Tahoe `mtlsample` 15, `mtlrender` 58, `mtlmps` 19 and `mtlcarender` 19 scenes with 0 failures. Development VM 177 unit tests, 0 M7 regression failures. The macOS ASan converter random test was stopped after more than 52 minutes (passes on Linux) (MA-123)
- WI-28.009
  - [X] The 13/14 AIR forms and differences are in METAL-ANALYSIS, test shaders convert and run on both builds, and the Linux converter tests and regressions have 0 failures (REQ-128, NFR-019) — 2026-12-12: the 13/14 compilers differ in two ways. A `constexpr sampler` is one `i64` instead of `[2 x i64]` (same low 63 bits as 15, only the top bit set), and 13 turns `switch (a & 15)` into `trunc → i4` and `switch i4` (also `i3`). The converter accepts both, so the 73 test functions extracted from each of 13 and 14 all convert and pass spirv-val. 6 test files (`a13.*`, `a14.*`). Linux converter 74, spirv-val 150, kernels 56, render 28 with 0 failures. Regressions on the 13 and 14 test VMs (`mtlcompute` 604, random 221, sample, render, texture, state, blit, buffer, MPS, CA and others) with 0 failures. Development VM 177 unit tests, 0 M7 regression failures (MA-124)
- WI-28.010
  - [X] Every build chosen for support has 0 regression failures, a per-build result table is in METAL-ANALYSIS, and the end state of each VM is the same as M7 (REQ-128, NFR-025) — 2026-12-12: the `423a655` distribution bundle installed on all four VMs. On 13, 14, 15 and 26 the regression kit (compute 604, random 221, sample 15, render 58, texture 209, state 286, blit 31, buffer 49, MPS 19, CA 19 scenes, surface, queue 16, library, allowed app) has 0 failures and no crashes during the tests. On 13 and 14 `MTLCreateSystemDefaultDevice` is nil in processes not linking AppKit, so the allowed-app tool now links AppKit (no bundle change). Switch-on test (15 only, Q-30): login, 10 mode switches and one sleep work, no new WindowServer crashes. The end state is M7 on each VM (test VMs: switch off, no allow list) (MA-125)
- WI-28.011
  - [X] The supported builds and limitations in the docs match the WI-28.010 results, and the public copy has 0 broken links (REQ-124, REQ-128) — 2026-12-12: INSTALL (ko/en) has the supported build table (13.7.8 `22H730`, 14.8.9 `23J631`, 15.8.3 `24H241`, 26.7.3 `25G342`: 2D, interrupts, Metal in allowed apps, WindowServer compositing) and per-build notes; README, SECURITY, NEW-VM-INSTALL, METAL and README-INSTALL (ko/en) say the same and point to it. Known limitations gained the default device for command-line programs on 13/14 (MA-125) and the auto-resize revert on 14 (MA-121); system sleep on the 26 VM was added in WI-28.006. The test VM preparation (moving OpenCore into the VM disk EFI, install order, per-build regressions) is in DEBUGGING §4 (ko/en) with `scripts/efi-migrate.sh`. Public export: 451 files, 0 broken links
- WI-28.012
  - [X] 0 failures in all regressions, no panic, WindowServer crash, boot logo defect or unsubmitted command buffer with the switch on, performance not worse than v0.13.0, and the end state is the same as M7 (AC-19, 21, 22, REQ-129, NFR-025, 026) — 2026-12-12: distribution bundle of HEAD `5452044`. Linux converter 74, spirv-val 150, kernels 56, render 28, 177 unit tests with 0 failures. Development VM M7 regressions (before and after the switch) with 0 failures. Switch on: 0 red/cyan boot logo frames (the 0.8 s blink is WI-28.001 decision A), WindowServer CPU 1.1% (v0.13.0 1.5%), 10 mode switches averaging 1.43 ms with 0 over a frame (v0.13.0 1.50 ms, 2), 20 mode switches and 3 sleeps with 0 failures, 0 panics and WindowServer crashes, all 3 `vkMapMemory -5` recovered with 0 unsubmitted command buffers. M7 after switching off. Ventura, Sonoma and Tahoe: checksum, install, regressions and allowed app with 0 failures (MA-126)
- WI-28.013
  - [X] Regressions pass with the 0.14.0 build, `main` and `v0.14.0` are in the development and public repositories, and the public release has notes only (REQ-124) — 2026-12-12: kext and helper kext `Info.plist` 0.14.0 (the bundle, settings pane, package and distribution bundle follow). README, SECURITY and METAL (ko/en) version and the P28 phase. 177 kernel unit tests and the Linux converter (74 unit, spirv-val 150, 56 kernels, 28 render) pass. After installing `VirtioVGA-0.14.0.pkg` and bundle 0.14.0 on the development VM (the bundle matches the build), full regressions (including the allowed app and `vk_check`) have 0 failures. `main` merge and the `v0.14.0` tag, public repository export, tag and notes-only GitHub release (user: "전부 진행")
  - Publication record (2026-12-12): public copy commit `3251db6` on the public repository `main` (85 files, privacy check and 0 broken links, no binaries) and the annotated tag `v0.14.0`. GitHub release `OSX-VirtioMETAL 0.14.0` published with notes only (Korean/English, supported build table, no binaries, Latest). Tags and releases `v0.11.0` to `v0.13.0` unchanged

### P29. Wider switch, mapping failures and performance, allowed-app compatibility, remaining defects

This phase handles what remains after v0.14.0 in four branches (user choice 2026-12-12: "open the switch on 13, 14 and 26", "memory mapping failures and performance", "allowed-app Metal compatibility", "remaining defects and maintenance", REQUIREMENT v4.20). Per-build switch-on tests try WindowServer compositing on 13, 14 and 26, and only builds that pass are opened by user decision (Q-30 C, Q-32). Mapping failures with the switch on are measured and reduced (Q-33) and screen processing time is cut, and the feature queries, reflection and non-uniform threadgroups allowed apps expect are added (Q-34). The disappearing 1:1 mode, the 13/14 default device and S3 on 26 are settled and the procedure for adding builds is scripted, finishing with `v0.15.0` (**v0.15.0**). Details are in phases/PHASE-PLAN-29.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-29.001 | Switch-on test means (outside the list only with a debug bundle and test marker) | 0.5 |
| [X]    | WI-29.002 | Switch-on test and investigation on 26 | 2 |
| [X]    | WI-29.003 | Switch-on test and investigation on 13 and 14 | 2 |
| [X]    | WI-29.004 | Switch-on defect fixes and allowed build decision (Q-32) | 2 |
| [X]    | WI-29.004b | Find and fix the WindowServer crash on 26 with the switch on (derived, Q-32 B) | 2 |
| [X]    | WI-29.005 | Mapping failure measurement (Q-33) | 1 |
| [X]    | WI-29.006 | Mapping failure fix | 2 |
| [X]    | WI-29.007 | Screen processing time with the switch on | 1.5 |
| [X]    | WI-29.008 | Allowed-app compatibility investigation (Q-34) | 1 |
| [X]    | WI-29.009 | Fix wrong feature answers and silent failures (indirect draw and dispatch, events, BC and MSAA answers) | 1.5 |
| [X]    | WI-29.010 | Reflection and non-uniform threadgroups | 2 |
| [X]    | WI-29.010b | Top converter failures (pointers, array and cube textures, integer min/max, MPSGraph) (derived) | 2 |
| [X]    | WI-29.011 | Validation layer investigation (cap 1) | 1 |
| [X]    | WI-29.012 | The disappearing 1:1 mode (MA-95) | 1 |
| [X]    | WI-29.013 | The 13/14 default device and S3 on 26 | 1 |
| [X]    | WI-29.014 | Script for adding a new build | 1.5 |
| [X]    | WI-29.015 | Documentation | 1 |
| [X]    | WI-29.016 | Integrated retest | 2 |
| [X]    | WI-29.017 | Release: 0.15.0, `main` merge, `v0.15.0`, public repository | 0.5 |

- WI-29.001
  - [X] The WindowServer on a build outside the list gets the device only with a debug bundle and a test marker, the release bundle or no marker refuses it, and unit tests and regressions have 0 failures (REQ-130, R-29) — 2026-12-12: the bundle allows the WindowServer on builds outside the list only with a debug bundle and a root-owned test marker (`/private/var/tmp/vvmetal-ws-test`) (`VVMetalWindowServerBuildAllowed`, 178 unit tests). `VVBuildConfiguration` in `Info.plist`, `metal-ws.sh on --test` (debug bundle only, creates the marker), `off` (removes it) and `status`. On Tahoe the release bundle refuses `--test` and refuses WindowServer even with the marker; the debug bundle allows it with the marker. Development VM M7 regressions 0 failures. The first blocker of the switch on 26 (`setResponsibleProcess:`) goes to WI-29.002 (MA-127)
- WI-29.002
  - [X] The switch-on results on 26, the blocking points and candidate causes are in METAL-ANALYSIS, and the VM is back in M7 after the test (REQ-130, NFR-025) — 2026-12-12: implementing `setResponsibleProcess:` (`-(void)…:(int)`, confirmed with the new tool `mtlselfind`) on buffers gets to login. The next blocker is missing Metal heap support: QuartzCore gets nil from `newHeapWithDescriptor:` (4096, private, automatic) at startup, cannot find a transient surface and WindowServer ends 5 times in the `push_surface` assert (frozen screen, forced logout). The debug swallow mode found 0 other missing methods. The relation of 2 `timed out fence` to heaps is unchecked. The recording has no boot logo part (again in WI-29.004). Reboot hangs go to WI-29.013. M7 after the test (MA-128)
- WI-29.003
  - [X] The switch-on results on 13 and 14, the blocking points and candidate causes are in METAL-ANALYSIS, and the VMs are back in M7 after the test (REQ-130, NFR-025) — 2026-12-12: on both 13 and 14 WindowServer composites with our device, 0 crashes and missing methods, carrying on with a nil heap. 13: 0 red/cyan in the boot logo, login, wallpaper and apps fine, 10 mode switches 0 failures, sleep works (allow-list candidate). 14: the same items work but the wallpaper is black after login (WallpaperAgent `No display descriptor`, absent in M7), 2 of 10 mode switches failed (check timing, leftover window size mode). Reboot hangs go to WI-29.013. Both VMs confirmed back in M7 (MA-129)
- WI-29.004
  - [X] The allow list matches the user decision, every listed build passes the switch-on test (boot logo, login, 10 mode switches, one sleep), and development VM regressions and switch-on tests have 0 failures (REQ-130, NFR-022, 025) — 2026-12-13: added heaps (`VVMetalHeap`) and `newTiledTextureWithDescriptor:…` on buffers (nil), which fixed the login crash on 13. `22H730` and `23J631` added to the list by user decision. With the release bundle and no test marker, 13, 14 and 15 all had 0 new crashes, 0 red/cyan in the boot screen, one sleep fine and 0 failures in 10 mode switches (13 failed once in the first batch, then 40 in a row succeeded). 0 M7 regression failures on the development VM, 178 unit tests. The empty wallpaper on 14 is a 10-bit video and is the same without the bundle. Apps and video on screen on 15 with the switch on could not be checked because of the screen lock. 26 still crashes and moves to WI-29.004b (MA-130)
- WI-29.004b
  - [X] With the switch on, 26 has 0 WindowServer crashes after login, or METAL-ANALYSIS has the blocking cause and why it cannot be fixed on our side, and the user has decided whether to allow `25G342` (REQ-130, NFR-020) — 2026-12-14: reproduced that changing a window's opacity on 26 with the switch on crashes every time (fine on 26 with it off, and on 13 and 14 with it on). It is inside macOS's software compositing code; different device answers and 11 CoreAnimation options did not prevent it. By user decision `25G342` stays off the allow list. `_deviceWrapper` now returns nil outside validation mode. Regressions 20/20 on four builds, 181 unit tests with 0 failures. The opacity test was not run on 15 because its screen was locked (MA-142)
- WI-29.005
  - [X] The conditions of mapping failures and the window use at that time are in METAL-ANALYSIS, with fix candidates and effort (REQ-131) — 2026-12-13: added window use measurement to the bundle (`VVMetalWindowUse`) and `scripts/metal-window.py`, then measured 40 mode switches with the switch on. 13 map failures on 15 and 1 on 14, all recovered (0 unsubmitted). Cause (a) the idle caps total 144 MiB, more than the usable quota of about 119 MiB; (b) memory in use reaches 107 MiB in large HiDPI modes. Fix candidates A1, A2, A3 and D listed with effort (Q-33: user decision D + A2). 0 M7 regression failures on the development VM (MA-131)
- WI-29.006
  - [X] With the switch on, 40 mode switches (including HiDPI) give 0 mapping failures or no more than the decided target, 0 unsubmitted command buffers, performance no worse than v0.14.0, and 0 regression failures (REQ-131, NFR-026) — 2026-12-13: Q-33 D + A2. The kernel allows WindowServer 192 MiB of the window, no staging buffer is leased without a copy, and idle memory is freed only to the needed size before mapping or one block at a time when quiet. With the switch on, 80 mode switches each on 13, 14 and 15 gave 0 map failures (14 before on 15), 0 unsubmitted and 0 new crashes. On 15 screen stalls over 40 switches went from 22.9 to about 2.9 seconds, GPU average 1.62 to 1.79 ms (over one frame 0.2 to 0.3%); on 14 7.75 to 8.22 ms (3.4 to 3.7%). Fixed two defects found on the way: WindowServer ending when a full window stopped Mesa from recording, and a race that missed a returned staging buffer. Limit: on 15, after moving through large HiDPI modes, a 64 MiB buffer in an allowed app can fail (normally the same as M7). 0 M7 regression failures (three VMs), 180 unit tests (MA-132)
- WI-29.007
  - [X] Measurements and before/after numbers of the improvements are in METAL-ANALYSIS, the average GPU time of mode switches and window moves is no worse than v0.14.0, and regressions have 0 failures (REQ-131, NFR-026) — 2026-12-13: the breakdown showed the largest cost was copying GPU results back (reading write-combine memory at 278 MiB/s). With streaming loads (`VVMetalStreamCopy`) the download average went from 5.20 to 0.84 ms on 15, 0.39 to 0.09 on 14 and 1.28 to 0.14 on 13. GPU average 1.81 to 1.74 ms for mode switches (15) and 10.94 to 9.92 ms for window moves (14). Window moves are composited by the CPU, with about 20 GPU submissions in 80 seconds. `kIOMapPrefault` had no effect and was reverted. New tools `mtlreadback` and `winmove`. 0 M7 regression failures (three VMs), 181 unit tests. The comparison with v0.14.0 uses the values of WI-29.005 and 006 (1.62 to 1.80 ms for mode switches) (MA-133)
- WI-29.008
  - [X] The programs tested and the failure list with causes are in METAL-ANALYSIS, and the scope of WI-29.009 to 011 is set (REQ-132) — 2026-12-13: the new tool `mtlcompat` ran 30 common features, one per process (same results on 15 and 14): 14 work, 13 refused, 2 wrong without an error (indirect draw, event signal), 1 abort (MPSGraph). Claiming BC compression and 32-bit MSAA is not true. System shaders: 1,674 converted and 578 failed (1,290 that need constants excluded), counted by reason. By user decision families stay NO, the scope of WI-29.009 changes, WI-29.010b is added and no external samples are used (Q-34 A) (MA-134)
- WI-29.009
  - [X] Indirect draw, indirect dispatch and shared event signal and wait give correct results in `mtlcompat`, the public properties the device answers match its behavior, and allowed-app and switch-on regressions have 0 failures (REQ-132, NFR-019) — 2026-12-13: added shared event signal and wait, fences, indirect draw and dispatch and depth bias; 6 answers about BC compression and 32-bit MSAA now say NO; commands that were ignored now end the command buffer with an error. `mtlcompat` went from 14 to 18 working and from 2 to 0 silently wrong (the same on the three builds). New test `mtlevent` with 23 checks, 0 failures (40 runs on 15). Switch on: 0 map failures and new crashes on 13, 14 and 15; 0 M7 regression failures (three VMs), 181 unit tests. Found and documented that right after moving between large resolutions with the switch on, an allowed app may fail to create even about 64 MiB of buffers in total (MA-135)
- WI-29.010
  - [X] The reflection test and the uneven grid test match the CPU values, and the Linux converter tests and regressions have 0 failures (REQ-132, NFR-019) — 2026-12-13: uneven grids run as parts of different sizes (10 grids, every thread matches the CPU values), and compute and render pipelines report argument names, types and struct fields read from AIR. New test `mtlgrid` with 48 checks, 0 failures (13, 14, 15); `mtlcompat` working features went from 18 to 21. Linux: 78 unit, 153 spirv-val, 69 execution and 28 render checks, 0 failures. Switch on: 0 map failures and new crashes; 0 M7 regression failures (three VMs), 181 unit tests (MA-136)
- WI-29.010b
  - [X] The chosen items among the MA-134 failure reasons match CPU values in test kernels, system shader conversion counts and `spirv-val` results before and after are in METAL-ANALYSIS, MPSGraph in `mtlcompat` does not abort, and regressions have 0 failures (REQ-132, NFR-019, 020) — 2026-12-13: added pointer tracking, array, cube and 3D textures with gather, bit and math functions, constant arrays in shaders and linked functions; system shader conversion failures went from 571 to 36 and all 2,216 converted functions pass `spirv-val` (including `traceEdges_lines`). `mtlcompat` working features went from 21 to 22 with 0 aborts. New tests: `mtlreach` (77 checks) and 11 MPSGraph and MPS operations (`mtlgraph`), 0 failures on 13, 14 and 15. Linux: 81 unit, 163 spirv-val, 91 execution and 28 render checks, 0 failures. Switch on: 0 map failures and new crashes; 0 M7 regression failures (three VMs), 181 unit tests (MA-137)
- WI-29.011
  - [X] The cause or the narrowed range is in METAL-ANALYSIS, and if fixed the reference kernels have 0 failures under the validation layer (REQ-132) — 2026-12-13: in validation mode Metal asks the driver for a wrapped device through `-_deviceWrapper`, and ours returned nil. It now returns an `MTLDebugDevice`, and the properties the layer asks for are filled in. With `MTL_DEBUG_LAYER=1`, the 361 reference kernel checks of `mtlcompute` and the 11 MPSGraph and MPS operations have 0 failures (13, 14, 15). Shader validation is documented as unsupported. Switch on: 0 map failures and new crashes; 0 M7 regression failures (three VMs), 181 unit tests (MA-138)
- WI-29.012
  - [X] The cause and the decision (fixed or known limitation) are in METAL-ANALYSIS; if fixed, `mode-cycle 20` through HiDPI modes returns to the start mode, and unit tests and regressions have 0 failures (REQ-133) — 2026-12-13: the cause is the macOS HiDPI setting (`DisplayResolutionEnabled`): when on, modes wider than the first detailed timing in the EDID are offered only as HiDPI (MA-95 corrected). Without changing the driver, `display-modes.sh on|off|status`, which places a display override file, was added to the pkg, and `mode-cycle 20` through HiDPI modes returns to the start mode (15, 14; `error 1000` before). Automatic window resizing and the start resolution of a new installation are unchanged. 181 unit tests (MA-139)
- WI-29.013
  - [X] The comparison results and decisions (fixed or known limitation) for both are in METAL-ANALYSIS, and the documented limitations match (REQ-133) — 2026-12-13: (default device) when CoreGraphics is not loaded, Metal returns nil without asking the device. This is a condition in Apple's documentation and the bundle cannot change it. (S3) The network does not come back after waking, both with standard VGA without our device (26, 15) and with the driver (26, 15, 14), so the driver is not responsible. Both are settled as known limitations and the INSTALL notes now match the results. Driver and bundle unchanged (MA-140)
- WI-29.014
  - [X] The script runs dumps, comparison and regressions in one go on one of the four builds with the same results as WI-28.009 and 010, and the documentation describes the order (REQ-133, NFR-022) — 2026-12-13: added `tests/metal/regkit.sh`, `regkit-run.sh`, `regress-baseline.txt` and `scripts/host/vv-new-build.sh`. On 13, 14, 15 and 26: reconversion 83/83, regressions 20/20, allowed app passes, exit code 0, with the same check counts as WI-28.009 and 010. With an older bundle on 26 it reports the differences and exits with 1. The procedure is in DEBUGGING §4.1 (MA-141)
- WI-29.015
  - [X] The documentation matches the results of WI-29.004, 006 and 009 to 013, and the public export has 0 broken links (REQ-130 to 133) — 2026-12-13: README, INSTALL, METAL and README-INSTALL (Korean, English) now match the results of WI-29.004 to 014: supported builds (26 without compositing, and why), known limitations, what works (METAL §1) and compositing (METAL §8). The version is removed from the supported builds heading so its anchor stays the same. "Sleep" in the settings pane text is corrected to "display sleep" (MA-140)
- WI-29.016
  - [X] All regressions have 0 failures; on every allowed build the switch shows no panics, WindowServer crashes, boot logo defects or unsubmitted command buffers; performance is no worse than v0.14.0; and the end state is M7 on each VM (AC-19, 21, 22, REQ-130, 131, NFR-025, 026) — 2026-12-14: installed the distribution of commit `00450af` on four VMs; regressions 20/20; with the switch on, 13, 14 and 15 had 0 red or cyan boot logo pixels, 0 failures in 20 mode switches, three good display sleeps, 0 new panics or crashes and 0 unsubmitted. App and 8-bit video screens on 15 were checked too. Against the v0.14.0 bundle the average GPU time during mode switches went from 4.3-5.2 to 1.9-2.2 ms; idle and app performance are the same (bundle only). All four VMs are back at M7 (MA-143)
- WI-29.017
  - [X] Regressions pass with the 0.15.0 build, `main` and `v0.15.0` are in the development and public repositories, and the public release has notes only (REQ-124) — 2026-12-14: kext and helper kext `Info.plist` 0.15.0 (the bundle, settings pane, package and distribution follow). README, SECURITY and METAL (ko/en) versions and the P29 stage. 181 unit tests, converter (81 unit, 163 spirv-val, 91 kernel, 28 render), and regressions 20/20 after installing 0.15.0 on four VMs, 0 failures. The shutdown hang on 26 was confirmed to be on the `AppleSMC` side and listed as a known limitation (MA-144). `main` merge and `v0.15.0` tag, public copy, tag and notes-only GitHub release in the public repository (user: "do all of it")
  - Publication record (2026-12-14): public copy commit `a40a56f` on the public repository `main` (154 files, privacy check and 0 broken links, no binaries) and the annotated tag `v0.15.0`. GitHub release `OSX-VirtioMETAL 0.15.0` published with notes only (Korean/English, no binaries, Latest, all links in the notes open). Tags and releases `v0.11.0` to `v0.14.0` unchanged

### P30. More Metal features for apps, shutdown hang, GPU job latency, installation and maintenance

This phase handles what remains after v0.15.0 in four branches (user choice 2026-12-14: "more Metal features for apps", "fix the shutdown and restart hang", "reduce GPU job latency", "installation, distribution and maintenance", REQUIREMENT v4.25). It compares the occasional shutdown and restart hang (`AppleSMC`) across VM configurations and decides the response (Q-35), compares whether GPU completion is faster on QEMU 11 (Q-36), and reduces waits on the guest side. Allowed apps get BC compressed textures, cube arrays, MSAA, occlusion queries and argument buffers (Q-37). After checking uninstall, the settings pane and new macOS builds (Q-38) and reviewing binary distribution again (Q-39), it ends with `v0.16.0` (**v0.16.0**). Details are in phases/PHASE-PLAN-30.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-30.001 | Shutdown hang: reproduction tool and baseline rate | 1 |
| [X]    | WI-30.002 | Hang by configuration and response (Q-35) | 1.5 |
| [-]    | WI-30.003 | ~~Trial run on QEMU 11 and completion latency (Q-36)~~ (cancelled) | 1.5 |
| [X]    | WI-30.004 | Reduce completion latency | 2 |
| [X]    | WI-30.005 | App features: baseline tests and design (Q-37) | 1 |
| [X]    | WI-30.006 | Compressed textures, cube arrays, texture buffers, depth clamp, line fill | 2.5 |
| [X]    | WI-30.007 | MSAA rendering and resolve | 2 |
| [X]    | WI-30.008 | Occlusion queries and the parallel render encoder | 1.5 |
| [X]    | WI-30.009 | Converter: argument buffers | 2.5 |
| [X]    | WI-30.010 | Bundle: argument encoder and resource usage | 2.5 |
| [X]    | WI-30.011 | Uninstall and settings pane check | 1 |
| [X]    | WI-30.012 | Adding a new macOS build (Q-38) | 1.5 |
| [X]    | WI-30.013 | Binary distribution reviewed again (Q-39) | 0.5 |
| [X]    | WI-30.014 | Documentation update | 1 |
| [X]    | WI-30.015 | Integrated retest | 2 |
| [X]    | WI-30.016 | Release: 0.16.0, `main` merge, `v0.16.0`, public repository | 0.5 |

- WI-30.001
  - [X] One script reports the number of restarts, hangs and a stack summary; METAL-ANALYSIS has the baseline rates on 26 and 14 and the rate without our driver (REQ-134, NFR-008) — 2026-12-14
- WI-30.002
  - [X] Each configuration has its restart and hang counts, the response (guidance for changing the configuration, or keeping the known limitation) is decided in Q-35, and INSTALL reflects it (REQ-134) — 2026-12-15
- WI-30.003
  - [-] ~~METAL-ANALYSIS has completion latency, unmap time and regression results for both versions, and Q-36 decides whether to move the host to the newer QEMU (REQ-135, R-30)~~ — 2026-12-15 cancelled (user decision Q-36 C: QEMU 11 and backports packages are not used; the distribution QEMU that virt-manager uses is the default)
- WI-30.004
  - [X] Round-trip times of a single dispatch before and after are recorded on four builds, they are lower than v0.15.0 on 13 and 14, idle kernel_task CPU does not rise by more than 0.5 points over v0.15.0, and regressions have 0 failures (REQ-135, NFR-004, NFR-026) — 2026-12-15
- WI-30.005
  - [X] METAL-DESIGN has the scope, tests and needed Vulkan features of each item, and Q-37 decides the argument buffer approach (REQ-136, NFR-020) — 2026-12-15
- WI-30.006
  - [X] New tests for each format and type match the reference values, `mtlcompat` reports BC, cube arrays and texture buffers as working, and converter tests and regressions on four builds have 0 failures (REQ-136, NFR-019) — 2026-12-15
- WI-30.007
  - [X] 4x rendering and resolve match the reference image, `mtlcompat` reports MSAA as working, and regressions have 0 failures (REQ-136, NFR-019) — 2026-12-15
- WI-30.008
  - [X] Visibility results match the expected values, an image recorded from several threads matches one drawn by a single encoder, and regressions have 0 failures (REQ-136) — 2026-12-15
- WI-30.009
  - [X] Test shaders convert and pass `spirv-val`, results on RADV match the reference, out-of-scope input ends with an error, and converter tests have 0 failures (REQ-136, NFR-019, NFR-020) — 2026-12-15
- WI-30.010
  - [X] Compute and render results using argument buffers that hold buffers, textures and samplers match the reference, `mtlcompat` reports argument buffers as working, and regressions on four builds have 0 failures (REQ-136) — 2026-12-15
- WI-30.011
  - [X] On four builds the files left after uninstalling match the documentation and the VM boots normally, and captures of the settings pane show no defects (REQ-137, NFR-010) — 2026-12-15
- WI-30.012
  - [X] METAL-ANALYSIS has the check results of the chosen builds and those that pass are in the supported list. If there is no new build or none is chosen, that is recorded (REQ-137, NFR-022) — 2026-12-15. Added 15.8.4 `24H326` and 26.7.4 `25G429`; compositing allowed only on `24H326`
- WI-30.013
  - [X] The updated decision document exists and the user decision (Q-39) is recorded with its date (REQ-124, REQ-137, R-15, R-21) — 2026-12-15. A (source only), WI-30.013
- WI-30.014
  - [X] Supported features and limitations in the docs match the test results, and the public copy has 0 broken links (REQ-128) — 2026-12-15
- WI-30.015
  - [X] All regressions have 0 failures; on every allowed build the switch shows no panics, WindowServer crashes, boot logo defects or unsubmitted command buffers; performance is no worse than v0.15.0; and the end state is M7 on each VM (AC-19, AC-21, AC-22, NFR-025, NFR-026) — 2026-12-15. MA-152
- WI-30.016
  - [X] Regressions pass with the 0.16.0 build, `main` and `v0.16.0` are in the development and public repositories, and the public release follows the Q-39 decision (REQ-124) — 2026-12-15: kext and helper kext `Info.plist` 0.16.0 (bundle, settings pane, package and distribution follow). README and SECURITY (ko/en) version and the P30 row. 184 unit tests, converter kernels 91 and render 28, regressions on six builds after installing 0.16.0 with 0 failures. `main` merge and `v0.16.0` tag, public repository copy, tag and a notes-only GitHub release (user: "전부 진행")
  - Publication record (2026-12-15): public copy commit `26d39d4` on the public repository `main` (108 files changed, privacy check and 0 broken links, no binaries) and the annotated tag `v0.16.0`. GitHub release `OSX-VirtioMETAL 0.16.0` published with notes only (Korean/English, no binaries, Latest)

### P31. Allowing WindowServer compositing on 26

On macOS 26 (26.7.3, 26.7.4), turning WindowServer compositing on makes WindowServer crash inside macOS's software compositing code (MA-142, 151). This phase measures how often it reproduces, narrows the difference between the compositing paths on 15 and 26 by observation, and tries ways to avoid it from the driver side. The result decides whether 26 joins the builds allowed for compositing (Q-40). Apple code is not patched or decompiled (NFR-020). Details are in phases/PHASE-PLAN-31.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-31.001 | Reproduction tool and baseline rate | 1.5 |
| [X]    | WI-31.001b | Keep opencore-setup.sh from lowering SIP 0x203 on test VMs | 0.5 |
| [X]    | WI-31.002 | Comparing the compositing paths on 15 and 26 | 2 |
| [X]    | WI-31.003 | Driver-side mitigation experiments | 2.5 |
| [X]    | WI-31.004 | Decision on allowing 26 and applying it (Q-40) | 1 |
| [X]    | WI-31.005 | Integrated retest and documentation | 1.5 |
| [X]    | WI-31.006 | Release 0.16.1 | 0.5 |

- WI-31.001
  - [X] A tool runs `wslayers` items, the full run, login and mode switches a set number of times and counts crashes as "M of N", and METAL-ANALYSIS has the baseline rates for 26.7.4 (on), 26.7.4 (off) and 15.8.4 (on) with a summary of where the crash reports point (REQ-138, NFR-020, NFR-022, NFR-025) — 2026-12-16. MA-153: 26.7.4 on 1 of 74 and 1 of 286 (both the first window after login; reading corrected in MA-155), 26.7.4 off and 15.8.4 on 0 of 74 each
- WI-31.001b
  - [X] `opencore-setup.sh` keeps `csr-active-config` when the config has 0x203 and sets 0x201 when it has 0x201, another value or none. The four cases were checked on a `-snapshot` 15.8.4 boot (REQ-138, NFR-022) — 2026-12-16. MA-154: 0x203→0x203, 0x201, 0x000 and missing→0x201
- WI-31.002
  - [X] METAL-ANALYSIS has the observed differences in the compositing path that 15 and 26 use for the same scenes (Metal vs software compositing, intermediate surfaces, bundle call records, WindowServer logs) and candidate crash conditions, split into confirmed and not confirmed (NFR-020) (REQ-138, NFR-020, NFR-022, NFR-025) — 2026-12-16. MA-160: both 15 and 26 use the Metal compositor, only 15 rejects with `Unsupported sw composite destination` (2 thousand to 209 thousand lines per boot), 26 has no rejection and hits the transient surface assertion. The trigger is menu bar elements at login (MA-158, 159). A side-by-side comparison of the bundle call records was not done
  - Progress 2026-12-16: MA-155 (the trigger is the boot-time loginwindow lock screen timeout and transition windows; fixing the purgeable-state answers had no effect). MA-156: it crashes 0.6 s after the delayed login items (menu bar items) even without the lock screen (3 of 3), and 15.8.4 had 0 of 3 under the same lock condition (`autoLoginUserScreenLocked`). Relaunching the menu bar processes later crashed 0 of 10. MA-157: with load on all 4 CPUs after the boot window, 59 minutes idle plus relaunches and windows crashed 0 of 21 (load hypothesis removed). MA-158: with login delayed to 5 minutes after boot, the login window crashed 0 of 3 in 300 s and the session crashed 3 of 3, 7–8 s after login. The condition is the login session start, not time since boot. MA-159: with the 7 menu bar agents off it crashed 0 of 4, and with only some off it mostly crashed (the amount of menu bar elements, not one process). A video wallpaper is not required. 15.8.4 uses the default wallpaper, so the 15 vs 26 comparison still differs in the wallpaper condition. Remaining: a comparison with 15.8.4 set to a video wallpaper
- WI-31.003
  - [X] For each candidate from WI-31.002, the crash rate of a debug-bundle experiment that changes responses or surface handling is recorded next to the baseline; a change that removes the crash is in the release bundle with 0 regression failures, or, if none does, that fact and the tested range are recorded (REQ-138, NFR-020, NFR-022, NFR-025) — 2026-12-16. MA-161: the bundle calls before the crash are a menu bar surface draw → `commit` → `waitUntilScheduled`. E1 (immediate Scheduled) crashed 2 of 2, and the purgeable and aliasing fix (MA-155) had no effect either. No driver-side mitigation (user decision), no change to the release bundle. Extra MA-162: with the guest CPU changed to Cascade Lake (AVX-512) it still crashed 3 of 3
- WI-31.004
  - [X] Q-40 is decided with its date; if allowed, the 26 builds that passed the switch-on test (boot logo, login, 20 mode switches, 3 sleeps, repeated full `wslayers`) are in the four list places, and if not, the limitation text in INSTALL and METAL matches the result (REQ-138, NFR-020, NFR-022, NFR-025) — 2026-12-16. Q-40 C (user decision, REQUIREMENT v4.32): 26 is not allowed. The constraint text in INSTALL and METAL (ko/en) now reflects MA-158 and 161. The four allowed-build lists are unchanged
- WI-31.005
  - [X] Full regressions on all supported builds have 0 failures, every build allowed for compositing shows no panic, WindowServer crash or unsubmitted command buffer with it on, and README, METAL and INSTALL (ko/en) match the results (REQ-138, NFR-020, NFR-022, NFR-025) — 2026-12-16. MA-163: 0 regression failures on five builds (13, 14, 15.8.3, 15.8.4, 26.7.4); no panic, WindowServer crash, boot logo defect or unsubmitted command on the four compositing builds; 0 broken links in the public export. 26.7.3 was not retested because its image was merged up to 26.7.4. The README row for P31 is added in WI-31.006
- WI-31.006
  - [X] Regressions pass with the 0.16.1 build, `main` and `v0.16.1` exist in the development and public repositories, and the public release follows the Q-39 decision (REQ-138, NFR-020, NFR-022, NFR-025) — 2026-12-16. MA-164
  - Progress 2026-12-16: version 0.16.1 (kext and helper kext Info.plist), README (ko/en) P31 row and status line. MA-164: unit 184 and converter 91/28 with 0 failures, 0 regression failures on five builds, four builds fine with compositing on. The installer preboot error on 26.7.4 (2 of 3) was added to the INSTALL known limitations. Remaining: merge to `main`, tag `v0.16.1`, public repository, notes-only release (after user confirmation)
  - Publication record (2026-12-16): public copy commit `71b7a1d` on the public repository `main` (18 files changed, privacy check and 0 broken links, no binaries) and the annotated tag `v0.16.1`. GitHub release `OSX-VirtioMETAL 0.16.1` published with notes only (Korean/English, no binaries, Latest). Dev repository `main` fast-forwarded to `bdde17f`, tag `v0.16.1`

### P32. More Metal features for apps

Adds features that allowed apps still get refused. Among the remaining `mtlcompat` refusals (indirect command buffers, counters, `Depth24Unorm_Stencil8`) and the "missing features" in METAL.md (function tables, ASTC, 3D BC, multiple viewports, layered rendering, tessellation and others), usage is surveyed first to set the scope (Q-41). Only what the device (Venus, host GPU) supports is reported as supported. Details are in phases/PHASE-PLAN-32.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-32.001 | Usage survey and scope (Q-41) | 1 |
| [X]    | WI-32.002 | Counters (timestamp samples) | 1.5 |
| [X]    | WI-32.003 | Indirect command buffers | 3 |
| [X]    | WI-32.004 | Function tables and wider linked functions | 2 |
| [X]    | WI-32.005 | Texture formats (ASTC, 3D BC, Depth24Unorm_Stencil8) | 2 |
| [X]    | WI-32.006 | Render extensions (multiple viewports, layered rendering, tessellation) | 2.5 |
| [X]    | WI-32.007 | Documentation update | 1 |
| [X]    | WI-32.008 | Integrated retest | 1.5 |
| [X]    | WI-32.009 | Release 0.16.2 | 0.5 |

- WI-32.001
  - [X] METAL-ANALYSIS lists the features used by system frameworks, test apps and public samples together with the guest device's Vulkan feature values, METAL-DESIGN has for each feature whether to add it, its test and the Vulkan features it needs, and Q-41 is decided (NFR-020) (REQ-139, NFR-019, NFR-020, NFR-026) — 2026-12-16. MA-165 (device feature values, system frameworks only ask about support), METAL-DESIGN §10.8, Q-41 B (user decision, add everything, ASTC and D24S8 through substitutes)
- WI-32.002
  - [X] Counter set queries and timestamp sample buffers work, values increase monotonically and map to CPU time, counters turn to supported in `mtlcompat`, and regressions have 0 failures (REQ-139, NFR-019, NFR-020, NFR-026) — 2026-12-16. MA-166: `mtlfeature` 293 (16 for counters) with 0 failures, `mtlcompat` counter-sets ok (refusals 3 → 2), 15.8.3 and 15.8.4 regressions match the baseline and compositing is fine
- WI-32.003
  - [X] Compute and render indirect command buffers encoded on the CPU produce reference results, GPU-encoded use is tested within a defined range, it turns to supported in `mtlcompat`, and converter tests and regressions have 0 failures (REQ-139, NFR-019, NFR-020, NFR-026) — 2026-12-16. MA-167: render and compute ICBs filled on the CPU = direct calls; GPU-provided execution ranges and shader encoding are refused with a command buffer error (no device_generated_commands on the device); `mtlfeature` 307 with 0 failures, 1 `mtlcompat` refusal, converter and 15.8.3/15.8.4 regressions with 0 failures
- WI-32.004
  - [X] A compute shader that calls functions through a visible function table matches the reference, and converter tests and regressions have 0 failures. If Q-41 leaves it out, it is marked cancelled (REQ-139, NFR-019, NFR-020, NFR-026) — 2026-12-16. MA-168: the converter turns table calls into a branch on the function number and the bundle provides handles, tables and binding; `mtlfeature` 314 with 0 failures, converter and 15.8.3/15.8.4 regressions with 0 failures. Tables in render stages and in argument buffers are out of scope
- WI-32.005
  - [X] For every format the device supports, create, upload, sample and copy tests match the reference; unsupported formats are still reported as unsupported, with the basis (Vulkan format feature values) in METAL-ANALYSIS (REQ-139, NFR-019, NFR-020, NFR-026) — 2026-12-16. MA-169: 3D BC (device support), D24S8 (backed by D32S8, only depth-plane copies refused), ASTC LDR (decoded per spec into RGBA8; HDR, 3D and readback refused). Unit 191 and `mtlfeature` 356 with 0 failures, 0 `mtlcompat` refusals, 15.8.3 and 15.8.4 regressions match the baseline
- WI-32.006
  - [X] For each item Q-41 chose, render results match the reference images and converter tests and regressions have 0 failures. Items not chosen are marked cancelled (REQ-139, NFR-019, NFR-020, NFR-026) — 2026-12-16. MA-170 and 171: up to 16 viewports, layered rendering, tessellation (control points from buffers and stage_in, per-patch attributes, indexed patches, indirect draws, patch commands in indirect command buffers). `mtlfeature` 387 with 0 failures, converter 91 and 28 with 0 failures, 15.8.3 and 15.8.4 regressions match the baseline and compositing is fine. Winding not compared with real Metal; patch index buffers and indirect indexed patch draws are refused
- WI-32.007
  - [X] Supported features and limitations in METAL, METAL-DESIGN and README (ko/en) match the test results, and the public copy has 0 broken links (REQ-139, NFR-019, NFR-020, NFR-026) — 2026-12-16. METAL §1 (rows for indirect command buffers and counters; function tables, ASTC, 3D BC, D24S8, viewports, layers, tessellation) and §4 (P32 items removed from missing features, 5 per-feature limitation rows), METAL-DESIGN §5.12 and §10.8 results, README P32 row and document table. `export-public.py` 555 files, 0 broken links
- WI-32.008
  - [X] Full regressions and new feature tests on all supported builds have 0 failures, switch-on on builds allowed for compositing shows no panic, crash or unsubmitted command buffer, and performance is no worse than v0.16.1 (REQ-139, NFR-019, NFR-020, NFR-026) — 2026-12-16. MA-172: five builds (13, 14, 15.8.3, 15.8.4, 26.7.4) match the regression baseline with `mtlfeature` 387 and 0 failures; switch-on on four builds with 0 panics, WindowServer crashes, boot-logo defects and unsubmitted buffers; 15.8.3 performance (idle CPU, mode switch GPU, tool times) equal to the v0.16.1 bundle. The verified environment in METAL is now 0.16.2
- WI-32.009
  - [X] Regressions pass with the 0.16.2 build, `main` and `v0.16.2` exist in the development and public repositories, and the public release follows the Q-39 decision (REQ-139, NFR-019, NFR-020, NFR-026) — 2026-12-17. Version 0.16.2, retest on five builds with 0 failures (MA-173), public steps after user confirmation (2026-12-17)
  - Public record (2026-12-17): development `main` fast-forwarded to `f85da69`, annotated tag `v0.16.2`. Public `main` got the export commit `b20a6d5` (74 files changed, 555 files, privacy check and broken links 0, the only new binaries are 4 converter test `.bc` files) and annotated tag `v0.16.2`. GitHub release `OSX-VirtioMETAL 0.16.2` published with notes only (ko/en, no binaries, Latest)

### P33. Transparency effects (Dock blur, menu bar) revisited

The M9 verdict (METAL-DESIGN §10.6) left transparency effects as a known limitation because there was no basis within NFR-020 for implementing the display output path (display pipe). This phase looks for new evidence in the compositing path observations from P31 and in the macOS 26 SDK and public material, and decides again (Q-42). A prototype is built only if there is a basis; otherwise the limitation is confirmed and the phase ends. If binary analysis (disassembly, decompilation) turns out to be needed, it is not done in this repository; it needs a license change, so it is set up as a separate project, OSX-VirtioMETAL2 (user instruction 2026-12-15). Details are in phases/PHASE-PLAN-33.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-33.001 | Searching for new evidence | 2 |
| [X]    | WI-33.002 | Feasibility decision (Q-42) | 1 |
| [-]    | WI-33.003 | ~~Prototype (only if there is a basis)~~ (cancelled) | 4 |
| [X]    | WI-33.004 | Retest and documentation | 1.5 |
| [-]    | WI-33.005 | ~~Release 0.30.0~~ (cancelled) | 0.5 |

- WI-33.001
  - [X] METAL-ANALYSIS has new facts, with how they were checked, about the display pipe and backdrop (blur) compositing from the macOS 13 to 26 SDK headers, public symbols, runtime metadata and logs, and what differs from the M9 findings (NFR-020) (REQ-140, NFR-020, NFR-025) — 2026-12-17. MA-174: SDKs 15.4 and 26.2 (no 13 or 14 SDK available, so 15 onward) have identical graphics headers; the private stub names 30 user-space `IOAccelDisplayPipe*` functions; Intel and Paravirt Info.plists carry `IOAccelDisplayPipeCapabilities`; blur-related symbols and `CABackdropLayer` properties. With the capability property added, CoreDisplay on 15.8.3 with the switch on still reports no display pipe. Recommendation applied (user delegation 2026-12-16)
- WI-33.002
  - [X] METAL-DESIGN §10 has the basis, unknown values, effort and NFR-020 fit of each candidate, and Q-42 is decided with its date (REQ-140, NFR-020, NFR-025) — 2026-12-17. METAL-DESIGN §10.9 (H1 to H7), Q-42 decided (REQUIREMENT v4.34): confirmed as a known limitation, binary analysis as an OSX-VirtioMETAL2 candidate. Recommendation applied (user delegation 2026-12-16)
- WI-33.003
  - [-] ~~Whether Dock blur or menu bar transparency appears with the debug bundle, compared with reference images, is recorded and switch-on regressions have 0 failures. If Q-42 confirms the limitation, it is marked cancelled (REQ-140, NFR-020, NFR-025)~~ — **Cancelled (Q-42 confirmed the limitation, 2026-12-17)**
- WI-33.004
  - [X] The result (working or confirmed limitation) matches METAL, README and INSTALL (ko/en), and full regressions on all supported builds have 0 failures (REQ-140, NFR-020, NFR-025) — 2026-12-17. MA-175: regressions on five builds match the baseline, switch-on fine on four builds. The confirmed limitation is reflected in METAL and README (ko/en) (INSTALL describes the off state and stays as is). Recommendation applied (user delegation 2026-12-16)
- WI-33.005
  - [-] ~~Regressions pass with the 0.30.0 build, `main` and `v0.30.0` exist in the development and public repositories, and the public release follows the Q-39 decision. If P33 changes no code, only the documents are updated and the release may be skipped according to Q-42 (REQ-140, NFR-020, NFR-025)~~ — cancelled 2026-12-17 (user decision). P33's only code change is observation test bits enabled by a boot-arg, so nothing changes for users. The result (transparency effects are a known limitation) is already in the 0.16.2 public documents and release notes

### Version rule (user instruction 2026-12-15)

P31 and P32 are released as 0.16.x patch numbers (P31 → 0.16.1, P32 → 0.16.2, later fixes 0.16.3 and so on). P33 (transparency effects) starts at 0.30.0 and continues with 0.30.1 and so on.

### Future direction (TODO, not in the current plan)

User instruction (2026-12-15): the items below are not current phases but the direction ahead. They become phases when started.

- [ ] **New macOS build maintenance**: when builds after 26.7.4 and macOS 27 come out, check them with the Q-38 procedure (update a copy, `vv-new-build.sh`, switch-on test) and add them to the supported and compositing lists. Binary distribution is reviewed again after the R-15 expert check (Q-39).
- [ ] **QEMU 11 or later**: only the distribution QEMU (10.0.13) is used now (Q-36 C). When the distribution package that virt-manager uses reaches 11 or later, reopen Q-36 and compare completion latency, unmap time and regressions. Backports packages are not used.

## 5. Requirements traceability

Requirements marked `W` (excluded from this scope) have no WI.

| Requirement | Priority | WI                           |
| -------- | ---- | ------------------------------- |
| REQ-001  | M    | WI-2.005, WI-2.006              |
| REQ-002  | M    | WI-2.006                        |
| REQ-003  | M    | WI-1.001                        |
| REQ-004  | M    | WI-2.008                        |
| REQ-005  | M    | WI-2.008                        |
| REQ-006  | M    | WI-0.001                        |
| REQ-007  | S    | WI-2.010                        |
| REQ-010  | M    | WI-1.002                        |
| REQ-011  | M    | WI-1.003                        |
| REQ-012  | M    | WI-1.003                        |
| REQ-013  | M    | WI-1.004                        |
| REQ-014  | M    | WI-1.005                        |
| REQ-015  | S    | WI-1.005                        |
| REQ-016  | C    | WI-4.005                        |
| REQ-017  | S    | WI-1.006                        |
| REQ-018  | S    | WI-1.006                        |
| REQ-020  | M    | WI-1.007, WI-2.002              |
| REQ-021  | M    | WI-2.004                        |
| REQ-022  | M    | WI-2.004                        |
| REQ-023  | M    | WI-2.001                        |
| REQ-024  | M    | WI-2.001                        |
| REQ-025  | S    | WI-3.003                        |
| REQ-026  | S    | WI-3.005                        |
| REQ-027  | M    | WI-1.003                        |
| REQ-030  | M    | WI-2.003                        |
| REQ-031  | M    | WI-2.005                        |
| REQ-032  | M    | WI-2.007                        |
| REQ-033  | S    | WI-4.004                        |
| REQ-034  | M    | WI-3.002                        |
| REQ-035  | S    | WI-2.009, WI-26.002, WI-27.006, WI-28.001 |
| REQ-036  | M    | WI-2.003, WI-3.001              |
| REQ-040  | M    | WI-3.001                        |
| REQ-041  | S    | WI-3.004                        |
| REQ-042  | M    | WI-3.002                        |
| REQ-043  | C    | WI-6.001                        |
| REQ-044  | S    | WI-3.006                        |
| REQ-045  | S    | WI-3.007                        |
| REQ-046  | C    | WI-6.002                        |
| REQ-050  | S    | WI-4.001                        |
| REQ-051  | M    | WI-2.005, WI-4.001              |
| REQ-052  | M    | WI-2.005                        |
| REQ-053  | M    | WI-4.002                        |
| REQ-054  | W    | (excluded) minimal handling only in WI-4.003 |
| REQ-060  | M    | WI-3.008                        |
| REQ-061  | M    | WI-3.008                        |
| REQ-062  | S    | WI-3.008                        |
| REQ-063  | S    | WI-1.003, WI-3.009              |
| REQ-064  | M    | WI-0.005                        |
| REQ-070  | M    | WI-0.002, WI-5.009              |
| REQ-071  | M    | WI-0.003                        |
| REQ-072  | M    | WI-0.003, WI-2.008              |
| REQ-073  | W    | (excluded)                      |
| REQ-074  | C    | WI-5.008                        |
| REQ-075  | M    | WI-0.007                        |
| REQ-080  | M    | WI-7.004                        |
| REQ-081  | M    | WI-7.004                        |
| REQ-082  | M    | WI-7.002, WI-7.005              |
| REQ-083  | M    | WI-7.003, WI-7.006              |
| REQ-084  | M    | WI-7.005                        |
| REQ-085  | M    | WI-7.007                        |
| REQ-086  | M    | WI-7.006, WI-7.008              |
| REQ-087  | S    | WI-8.001, WI-8.002, WI-8.003    |
| REQ-088  | S    | WI-7.008                        |
| REQ-090  | M    | WI-10.001 |
| REQ-091  | M    | WI-9.002, WI-10.001 |
| REQ-092  | M    | WI-9.004, WI-10.002, WI-11.002c, WI-11.002d |
| REQ-093  | M    | WI-11.002 |
| REQ-094  | M    | WI-9.003, WI-11.002 |
| REQ-095  | M    | WI-11.004 |
| REQ-096  | M    | WI-11.005 |
| REQ-097  | S    | WI-11.006 |
| REQ-098  | M    | WI-9.005, WI-11.002b, WI-11.007, WI-12.002 |
| REQ-099  | M    | WI-11.007 |
| REQ-100  | M    | WI-12.001b, WI-12.003, WI-12.004, WI-12.005, WI-12.006 |
| REQ-101  | M    | WI-12.007, WI-11.007, WI-13.002b, WI-18.001 |
| REQ-102  | M    | WI-10.003, WI-13.002 |
| REQ-103  | S    | WI-11.008 |
| REQ-110  | S    | WI-14.004, WI-14.007, WI-14.008, WI-14.009, WI-15.007, WI-16.004, WI-17.004, WI-18.002, WI-19.003, WI-20.002, WI-20.004, WI-21.001, WI-21.004, WI-22.001, WI-22.004, WI-23.001, WI-23.003, WI-24.001, WI-24.002, WI-24.003, WI-26.001, WI-26.002, WI-26.011 (first screen MA-74, defect fixes in P19 to P22, display output path investigation in P23, stability and verdict in P24) |
| REQ-111  | M    | WI-14.003, WI-14.007, WI-15.006, WI-16.004, WI-17.004, WI-18.002, WI-19.002, WI-20.003, WI-20.007, WI-21.002, WI-21.003, WI-22.001, WI-22.002, WI-26.006, WI-26.007, WI-26.008, WI-27.007, WI-27.008 |
| REQ-112  | M    | WI-14.003, WI-14.005, WI-14.007, WI-15.002, WI-15.003, WI-19.001, WI-20.001, WI-20.006, WI-21.002, WI-21.003, WI-22.001, WI-22.002, WI-22.003, WI-23.006 |
| REQ-113  | S    | WI-14.003, WI-14.007, WI-15.003 (drawable textures), display after the M9b decision |
| REQ-114  | W    | (excluded; stage after M7) |
| REQ-115  | M    | WI-14.003, WI-14.004, WI-14.005, WI-14.005b, WI-14.006, WI-14.008, WI-23.001, WI-23.002 |
| REQ-116  | M    | WI-14.002, WI-23.002, WI-24.003, WI-24.005 |
| REQ-117  | M    | WI-14.001, WI-14.004, WI-24.004 |
| REQ-118  | M    | WI-14.006 (scope table), WI-15.004, WI-15.005, WI-16.001, WI-16.002, WI-16.003, WI-17.001, WI-17.002, WI-17.003, WI-26.006, WI-26.007, WI-26.008, WI-27.007, WI-27.008 |
| REQ-119  | S    | WI-14.003, WI-14.004, WI-14.007 |
| REQ-120  | S    | WI-14.007 (only what WindowServer needs, in the decision material), WI-27.001, WI-27.002, WI-27.003 |
| REQ-121  | S    | WI-25.001, WI-25.002, WI-25.005, WI-25.006 |
| REQ-122  | S    | WI-25.003, WI-25.005, WI-25.006 |
| REQ-123  | S    | WI-25.004, WI-25.005 |
| REQ-124  | S    | WI-26.009, WI-26.010, WI-26.012, WI-27.012, WI-28.002, WI-28.011, WI-28.013, WI-30.013, WI-30.016 |
| REQ-125  | S    | WI-27.004 |
| REQ-126  | C    | WI-27.005 |
| REQ-127  | S    | WI-27.009, WI-27.010 |
| REQ-128  | S    | WI-28.004, WI-28.005, WI-28.006, WI-28.007, WI-28.008, WI-28.009, WI-28.010, WI-28.011, WI-30.014 |
| REQ-129  | S    | WI-28.003, WI-28.012 |
| REQ-130  | S    | WI-29.001, WI-29.002, WI-29.003, WI-29.004, WI-29.004b, WI-29.015, WI-29.016 |
| REQ-131  | S    | WI-29.005, WI-29.006, WI-29.007, WI-29.016 |
| REQ-132  | S    | WI-29.008, WI-29.009, WI-29.010, WI-29.010b, WI-29.011, WI-29.015 |
| REQ-133  | C    | WI-29.012, WI-29.013, WI-29.014, WI-29.015 |
| REQ-134  | S    | WI-30.001, WI-30.002, WI-30.015 |
| REQ-135  | S    | WI-30.003, WI-30.004, WI-30.015 |
| REQ-136  | S    | WI-30.005, WI-30.006, WI-30.007, WI-30.008, WI-30.009, WI-30.010, WI-30.015 |
| REQ-137  | C    | WI-30.011, WI-30.012, WI-30.013 |
| REQ-138  | S    | WI-31.001, WI-31.001b, WI-31.002, WI-31.003, WI-31.004, WI-31.005, WI-31.006 |
| REQ-139  | S    | WI-32.001, WI-32.002, WI-32.003, WI-32.004, WI-32.005, WI-32.006, WI-32.007, WI-32.008, WI-32.009 |
| REQ-140  | C    | WI-33.001, WI-33.002, WI-33.003, WI-33.004, WI-33.005 |
| NFR-001  |      | WI-4.003, WI-5.001              |
| NFR-002  |      | WI-5.002                        |
| NFR-003  |      | WI-5.003                        |
| NFR-004  |      | WI-4.004, WI-5.004, WI-30.004 |
| NFR-005  |      | WI-5.004                        |
| NFR-006  |      | WI-1.002, WI-2.002, WI-3.003, WI-5.005 |
| NFR-007  |      | WI-5.005                        |
| NFR-008  |      | WI-5.006, WI-28.005, WI-28.006, WI-30.001 |
| NFR-009  |      | WI-5.006                        |
| NFR-010  |      | WI-0.006, WI-30.011 |
| NFR-011  |      | WI-0.008                        |
| NFR-012  |      | WI-0.008, WI-5.009              |
| NFR-013  |      | WI-0.004                        |
| NFR-014  |      | WI-7.007                        |
| NFR-015  |      | WI-7.004, WI-7.008              |
| NFR-016  |      | WI-8.004                        |
| NFR-017  |      | WI-7.008, WI-8.004              |
| NFR-018  |      | WI-10.004, WI-13.003 |
| NFR-019  |      | WI-10.002, WI-12.007, WI-13.002, WI-16.002, WI-17.003, WI-18.001, WI-26.007, WI-26.008, WI-27.002, WI-27.003, WI-27.007, WI-27.008, WI-29.010, WI-30.006, WI-30.007, WI-30.009 |
| NFR-020  |      | WI-9.001, WI-14.005b, WI-23.002, WI-23.003, WI-29.004b, WI-30.005, WI-30.009 |
| NFR-021  |      | WI-9.005, WI-12.001, WI-12.001b |
| NFR-022  |      | WI-11.002, WI-27.009, WI-27.010, WI-28.007, WI-29.004, WI-29.014, WI-30.012 |
| NFR-023  |      | WI-13.003 |
| NFR-024  |      | WI-12.001 |
| NFR-025  |      | WI-14.001, WI-14.004, WI-16.001, WI-16.004, WI-17.004, WI-18.002, WI-19.003, WI-20.002, WI-20.004, WI-21.001, WI-21.004, WI-22.004, WI-23.001, WI-23.002, WI-23.004, WI-23.006, WI-24.001, WI-24.003, WI-24.004, WI-24.005, WI-26.001, WI-26.002, WI-26.011, WI-27.011, WI-28.010, WI-28.012, WI-29.002, WI-29.003, WI-29.004, WI-29.016, WI-30.015 |
| NFR-026  |      | WI-14.004, WI-14.007, WI-14.008, WI-26.003, WI-26.004, WI-26.005, WI-26.011, WI-26.013, WI-28.003, WI-28.012, WI-29.006, WI-29.007, WI-29.016, WI-30.004, WI-30.015 |

## 6. Technical points found during planning

The requirements were not changed. After measuring in the relevant WI, a requirement change is proposed if needed.

| ID   | Content                                                                                                                                    | Checked in WI |
| ---- | ------------------------------------------------------------------------------------------------------------------------------------------ | -------- |
| T-01 | **Resolved (2026-11-24, WI-2.003)**: the framebuffer is allocated physically contiguous. 2560×1600 (16 MiB) contiguous allocation also succeeds right after boot; device address = CPU physical address (no IOMMU). It does not conflict with REQ-030 (need not be contiguous), so the requirement is not changed. Remaining risk: a large contiguous allocation may fail due to fragmentation during runtime mode switches → checked in WI-3.002. Original content: | `IOFramebuffer::getApertureRange()` returns an `IODeviceMemory` (physical address range). The framebuffer may need to be physically contiguous, which could conflict with REQ-030 ("need not be physically contiguous" / "물리 연속일 필요 없음") | WI-2.003 |
| T-02 | It had not been confirmed whether NFR-003 (reload after unload) holds together with the Q-01 decision to use only OC injection — **resolved (2026-11-25)**: confirmed that unloading is not possible while the screen is in use; NFR-003 changed to replace-by-reboot | WI-5.003 |
| T-03 | REQ-043 is listed under both P3 and P6 in REQUIREMENT §11. It was placed in P6 (WI-6.001) to match priority C                               | —        |
| T-04 | An OC-injected kext goes into the boot kernel collection while IOGraphicsFamily is in the system collection, so this driver loads after the system collection loads (WI-0.002 measurement). Need to check whether this affects boot framebuffer replacement and boot screen handover **Confirmed 2026-11-24 (kext 0.0.21): a kext that uses IOGraphicsFamily symbols is not loaded by OC injection. The IOFramebuffer subclass needs another load path, such as the auxiliary collection** | WI-2.006, WI-2.009 |
| T-05 | AppleVirtIOPCITransport claims the GPU device first. Our kext loads late (T-04), so it cannot push it out by score in the same category (WI-1.001 measurement). Proceed with the coexistence approach, and switch to splitting the kext if an external reset is observed after our initialization | WI-1.003, WI-1.006 |
| T-06 | When booting with a 640×480 window, that size is registered as a dynamic mode. After the window grows, the driver removes it from the list (0.9.1 log: `mode list rebuilt (10 modes)`) but WindowServer keeps it. Switching to it is ignored without an error (measured on 0.9.1 and 0.9.2, 2026-11-30). Other modes are not affected. Whether to fix it is not decided | — |
| T-07 | After device reset recovery the scanout resource number is kept. The cursor learns of the loss from the recovery count, but the scanout only from transfer errors. QEMU 10.0.13 `virtio-vga-gl` gives no error for TRANSFER and FLUSH on a missing resource (checked in the source), so it is not recreated by itself. In the 2026-11-30 test, the reset changed the window size, the mode was set again and a new resource was connected; UNREF of the old number left 1 error. The problem also exists in 0.9.1. Fixed in 0.9.5. On 2026-12-01 with 0.9.6 (3D on), a new resource was connected right after `scanout resource 4 lost by device reset` without a window size event, with 0 driver errors. In a reset with 3D off, 1 transfer in progress was aborted by the reset (`kIOReturnAborted`), leaving 1 error, and then a new resource was connected. In both cases the screen came back before the window was resized (user visual check) — **resolved** | WI-7.004b |
| T-08 | With 0.9.4 (3D on) booted with a 1280×800 window, macOS did not show 1x modes of 1440×900 and above, so there were 10 modes instead of 18, and restoring the original mode (1600×900 1x) failed with `error 1000`. 0.9.1 booted at 640×480 has the 1x modes. On 2026-12-01 with 0.9.6, booting at 1280×800 with 3D off gave the same 10 modes and the same restore failure, so it is **confirmed to be unrelated to 3D**. The cause was not investigated | — |
| T-09 | In the boot that simulated a device reset with 3D on, host QEMU (GTK) printed many `Gdk-WARNING: eglMakeCurrent failed` lines (the beginning was not kept, so the start time and count are unknown). On 2026-12-01 with 0.9.6 there were 77734 lines with 3D on and 46069 with it off, so they occur **regardless of 3D**. The first error came after boot and login (user report), assumed to match the simulated reset (30 seconds after start); a 0.9.7 boot without a reset (2026-12-01, including a macOS restart) had 0 lines, so they occur **only with a simulated device reset**. The screen was also normal in the 0.9.6 reset test. In the 2026-11-30 test the screen and cursor came back normally (user visual check) | WI-7.008 |
| T-10 | The user reports (2026-12-01) that in boots with a simulated reset (3D on and off), resizing the window makes it return to its original size. Not checked whether automatic resolution switching (WI-6.001) stops working after a reset, or whether a boot without a reset behaves the same | WI-7.008 |
| T-11 | Access to a mapped blob is slow: about 112 ns per 4-byte write and 161 ns per read (measured on 0.9.7). The device reported cached (1) and the driver mapped it with `kIOMapCopybackCache`, and the cause is that XNU does not cache device memory (WI-7.006b). Writes are fixed with write-combine (1 MiB from 29 ms to 76 µs). Reads take 4 to 44 ms per MiB with ordinary code and 190 µs with streaming loads, so programs that read mapped memory directly (readback) are slow | WI-7.006b, WI-8.002 |
| T-12 | One host unmap (`UNMAP_BLOB`) takes about 77 ms, during which QEMU does not process display commands either (measured on 0.9.7, V-06). Frequent unmapping can make the screen stutter. In the QEMU 10.0.13 source, completion of the unmap waits for an RCU callback, and with fewer than 30 callbacks it sleeps 10 ms up to 5 times, so 50 ms or more is the baseline (consistent with the measurement). Host code is not modified (§4.2), so only reducing the number of unmaps is possible. There was no visible screen stutter during the 0.9.11 tests (user visual check) | WI-7.006b |
| T-13 | `IOCommandGate::commandSleep` returns `THREAD_TIMED_OUT` and similar values, but they were compared with `kIOReturnTimeout` and `kIOReturnAborted`, so an expired deadline was not noticed and the thread spun using CPU. **In all earlier versions including 0.9.1, command timeouts and recovery (REQ-024) did not work, and `timeouts=0` in earlier tests is not evidence.** Found on 2026-12-01 when `vvrender fuzz` hung (a process waiting for a fence that never completes could not be ended even with `kill -9`). Fixed in 0.9.13: after a deadline the ring is checked directly and the wait is repeated once before recovery, and recoveries are counted anew after 10 minutes without a problem. In the 0.9.13 tests fuzz finished in 12 seconds and `timeouts` and `recoveries` were 0 in normal operation (meaningful values from here on), and the fence wait timeout was confirmed at exactly 500 ms with `vvrender timeout`. Device recovery after a command timeout was confirmed in 0.9.2 ported to `main` (`vvideo_test_reset=2`, timeouts=1, recoveries=1). The slot code of this branch was confirmed on a 0.9.14 overlay on 2026-12-01 with `vvctl reset 3` (controlq is not notified until recovery): with 3D on and off, timeouts=1 and recoveries=1 (`command-timeout`), the screen resource was created again and transfers continued at 62 per second. The program using 3D had its mapping revoked first and received Aborted (`survive` 0 failures); after recovery basic 20 passed and all resources were 0. It remains in the published 0.9.1 | WI-7.008 |
| T-14 | In set 3 on 0.9.13 (`system_reset` and restart with memory mapped), the title bar and menu bar of the host QEMU window were not drawn properly (user report, 2026-12-01). The same log has 111725 lines of `eglMakeCurrent failed`. The guest screen was normal. It looks like a drawing problem of the QEMU GTK window and is assumed to have the same cause as T-09. A restart without a device reset (0.9.7) had 0 EGL errors. In the 2 normal restarts with `hold` running, macOS also restarted normally and only the window decoration was broken (user report). In the 0.9.2 test (no 3D) it also broke after two reset tests and a restart with the same QEMU running (255105 EGL error lines). It is assumed to be unrelated to 3D and to remain until QEMU is started again. In the 0.9.2 pkg installation test, with QEMU freshly started and no reset test (100 mode switches, 1 display sleep), the window decoration was normal (confirmed by the user). Host code is not modified (§4.2) | — |
| T-15 | 2026-12-02 WI-8.003: a compute job aimed at 8 seconds finished **successfully** after 2.12 seconds, but 15 of the 17 checked values were wrong. The host kernel log has a `ring gfx_0.0.0 timeout` and a ring reset for the Venus worker (`virgl-1-gpu_ren`, `vkr-ring-1`). The host amdgpu ends work that exceeds its time limit (the default on this host, assumed to be about 2 seconds), and virglrenderer 1.1.0 reports that fence as successful too (checked in the source), so the guest cannot see the failure. In a retest (same day, `vk_check` with fixed timing) a 1.12-second job had correct results, and a job aimed at 4 seconds ended after 2.06 seconds with all 17 values wrong. The host log gained exactly 1 `ring gfx_0.0.0 timeout` at that time (`dmesg -T` prints times about 1 hour 46 minutes later than the real time). **The host GPU job limit was confirmed to be about 2 seconds.** Display transfers stopped for about as long as the long work (about 2 seconds for the 1.12-second job, and 62 transfers in about 3 to 4 seconds for the 2-second job), assumed to be because virgl uses the same GPU for display transfers. The user reported that the mouse and screen were normal. Experiment on 2026-12-03 (`vk_check lost`): the terminated job itself is still reported as successful, but on **the next submission of that context** the host RADV rejects it with `context is guilty of a hard recovery`, virglrenderer ends the context, and the backend's liveness check catches this and returns `VK_ERROR_DEVICE_LOST`. Other programs (new contexts) worked normally right away. **Kept as a known limitation (user decision, 2026-12-03).** Guidance on the host `amdgpu.lockup_timeout` is in [VULKAN.en.md](VULKAN.en.md) §1.1 | WI-8.004 |
