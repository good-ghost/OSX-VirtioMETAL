# OSX-VirtioMETAL Requirements Specification (based on VirtioVGA)

English | [한국어](REQUIREMENT.md)

## 1. Document information

| Item      | Content                                                      |
| --------- | ------------------------------------------------------------ |
| Document  | `docs/REQUIREMENT.md`                                        |
| Version   | 3.0                                                          |
| Created   | 2026-11-23                                                   |
| Status    | Final (v4.34). Q-22 to 26 are confirmed with the recommendations; Q-23 and 24 are decided again at M8 from the P14 results. M7 (v0.10.0) completed. Changes are recorded in the change history |
| Target    | virtio-gpu 2D framebuffer driver (kext) for macOS guests on OSX-KVM, guest Vulkan over Venus, Metal driver (v2.0, in development) |

### 1.1 Change history

| Version | Date       | Type | Content   |
| ---- | ---------- | ---- | --------- |
| 0.1  | 2026-11-23 | ADD  | Initial version |
| 0.2  | 2026-11-23 | ENHANCE | Per the user instruction "Use the recommendations", Q-01·02·03·05·06·07·09·10 were finalized with the recommended options. Applied to REQ-036·040·061·073, NFR-008, §4.2, §7, §9.2. Q-04·08 are information requests and stay open |
| 0.3  | 2026-11-23 | ENHANCE | Added §8.1 from host information provided by the user (QEMU 10.0.13, `-device` list); supplemented HST-002·A-2; applied a partial answer to Q-04 |
| 0.4  | 2026-11-23 | ENHANCE | Q-08 answered with the user's capture. Added §2.5 (wallpaper symptom measurements); supplemented §2.4-3·AC-07·R-03; added Q-11 |
| 0.5  | 2026-11-23 | ENHANCE | Applied the Q-11 test results: a photo wallpaper (Sonoma.heic) is shown without a border, the menu bar is still opaque. Added the user report (set a photo but a solid color is shown) and the display UUID observation to §2.5. Supplemented REQ-025·AC-07 |
| 0.6  | 2026-11-23 | ENHANCE | Cause identified (§2.5.2) from the user report (Sequoia photo → shown as solid Cyan) and the Metal device check. Revised G-5·R-03, Q-11 answered, added Q-12 |
| 0.7  | 2026-11-23 | ENHANCE | Added the §8.1 default-value table from the `virtio-vga,help` output provided by the user. Confirmed the cause of 1280×800; supplemented HST-002·A-2·REQ-014·REQ-016·REQ-036 |
| 0.8  | 2026-11-23 | ENHANCE | User information: display backend is GTK; with `-display gtk,gl=on`, `virtio-vga-gl` can be used. Added §8.1.2; supplemented scope·REQ-007·REQ-027·HST-001·HST-004·Q-12; added Q-13 |
| 0.9  | 2026-11-23 | ENHANCE | Per the user instruction "Use recommendations", finalized Q-12 (A+B) and Q-13 (A). Applied to §4.2, §8.1.2, R-03 |
| 1.0  | 2026-11-23 | ENHANCE | Finalized Q-04 with the answer (system sleep not used; switches to the login screen after some time). REQ-053 priority M, REQ-054 W; added AC-09·R-09; added §8.1.3 |
| 1.1  | 2026-11-24 | ENHANCE | **Q-01 changed** (user approval "Yes, try it"): following the confirmation of T-04 (a kext that uses IOGraphicsFamily symbols cannot be loaded by OC injection), switched to testing installation into `/Library/Extensions` (auxiliary kernel collection) with partial SIP relaxation (`csr-active-config` 0x201). REQ-070·071·073 and INSTALL.md will be revised after seeing the test results |
| 1.2  | 2026-11-24 | ENHANCE | Q-01 change finalized after a successful test: SIP 0x201 + `/Library/Extensions` (auxiliary kernel collection) + `kmutil load -z`. Changed the REQ-070·071 install and rollback paths to this method |
| 1.3  | 2026-11-25 | ENHANCE | **NFR-003 changed** (user approval "Change to reboot"): `kmutil unload` while the display is in use leaves the VM stopped in a panic state (WI-5.003). Replaced "unload then reload" with "replace by rebooting" |
| 1.4  | 2026-11-25 | ENHANCE | **REQ-062 changed** (user approval: "change the requirement wording and use the card name 'Virtio GPU'" (요구사항 문구 변경하고, 카드이름 'Virtio GPU' 사용)): `SPDisplaysReporter` contains only the string "No Kext Loaded" as a value of "Kernel Extension Info", and appears to show that line only when the framebuffer is IONDRV, so the driver name cannot be displayed. Changed to "No Kext Loaded" disappearing and the GPU name being shown |
| 1.5  | 2026-11-30 | ENHANCE | **Venus/Vulkan added as an optional feature** (user approval: "approve the recommended options" (권장안 승인), Q-14 to 17 all A): supplemented §4.1·4.2, REQ-007·010·024·027·074, NFR-007, HST-001 and Q-12; added REQ-080 to 088, NFR-014 to 017, HST-007, AC-10 to 13, R-10 to 15, P7·P8 and Q-14 to 17. The default behavior (`vvideo_3d` off) and SIP 0x201 do not change. The design is in VENUS-DESIGN.en.md |
| 2.0  | 2026-12-04 | ADD | **Metal driver added to scope** (user decision 2026-12-04: option D of the VirtioVGA METAL-REVIEW, source policy "independent analysis, keep MIT", own shader converter, first goal is exposing a Metal device and compute). Repository split as `OSX-VirtioMETAL`. Changed Q-12; added §2.7 and §5.10; supplemented §3, §4 and R-03; added REQ-090 to 103 and 110 to 114, NFR-018 to 024, AC-14 to 18, R-16 to 23, P9 to P13, Q-18 to 21. The 0.9.3 behavior with the default (`vvideo_metal` off) does not change |
| 2.1  | 2026-12-04 | ENHANCE | Per the user instruction "confirm Q-18 to 21 with the recommendations", Q-18 to 21 are finalized as A. No requirement sentence changes |
| 2.2  | 2026-12-04 | ENHANCE | §2.7 fact 2 corrected: the kernel header of the base class `IOAccelerator` is in the SDK (WI-9.002, METAL-ANALYSIS MA-02 correction and MA-09). No requirement sentence changes |
| 2.3  | 2026-12-04 | ENHANCE | **Q-18 final decision** (user decision from the WI-9.003 results, "0x203 only on test VMs"): Metal tests use SIP 0x203 only on test VMs (overlay or separate disk). The original VM and the default install keep 0x201. Q-19 method finalized (`VVMETAL_ENABLE=1` in `+allocWithZone:`), R-17 supplemented, §7-3 supplemented |
| 2.4  | 2026-12-04 | ENHANCE | **M6 decision (WI-9.006, user approval "change as proposed")**: changed the sentences of REQ-091 (required properties fixed), REQ-092 (K2 default, finalized after investigating K1' as well — the user chose "investigate K1' as well", so the approved "K2 final" is reconciled this way) and REQ-094 (where the allowed check happens). REQ-098 is decided after the WI-11.002b observation (sentence unchanged). The design is METAL-DESIGN.en.md |
| 2.5  | 2026-12-04 | ENHANCE | **NFR-020 changed** (WI-11.002c, user decision "allow runtime metadata as well"): names and type encodings read through the public Objective-C runtime API (`class_copyMethodList`, `class_copyIvarList`, `protocol_copyMethodDescriptionList` and so on) are added to the allowed evidence. Code and machine code are still not read. The §4.2 out-of-scope sentence is aligned |
| 2.6  | 2026-12-04 | ENHANCE | **REQ-092 finalized** (WI-11.002d, user decision "finalize K2"): K2 was confirmed up to device creation by overriding `-initLimits` (MA-32); K1' would need more of the type 5 response struct worked out (MA-33). Removed the K1' comparison sentence |
| 2.7  | 2026-12-04 | ENHANCE | **REQ-098 finalized** (WI-11.002b, user decision "finalize with the recommendation"): `newLibraryWithSource:` is supported too. Metal compiles source to AIR through `MTLCompilerService` and creates the library and function objects itself (MA-36), so the driver only converts the function object's AIR |
| 2.8  | 2026-12-04 | ENHANCE | **REQ-103 changed** (WI-11.008, user decision "log-based query"): bundle values exist only inside each process, and the bundle does nothing in processes that are not allowed (WindowServer and others), so "bundle loads" became "processes that created a device" and the query method became log summaries |
| 2.9  | 2026-12-04 | ENHANCE | **NFR-019 and REQ-101 changed** (WI-12.007, user decisions "adjust scope and record" and "validate only in tests"): in random-input tests the LLVM bitcode reader killed the process on about 1.5% of broken inputs (our code 0). NFR-019 now requires no crash in our code and records the LLVM crash rate; REQ-101's run-time SPIR-V validation became `spirv-val` validation in tests. Conversion in a separate process remains a follow-up candidate |
| 3.0  | 2026-12-05 | ADD | **M8 scope added** (user decisions 2026-12-05: goal "toward WindowServer" (WindowServer 쪽), approach "decide after investigation" (조사 뒤 결정)). M7 completed as v0.10.0 (PROJECT-PLAN P13, `docs/METAL.en.md`). Extended G-6, §2.7 (facts confirmed in M7), §4, R-03 and R-18, and changed the priority of REQ-110 to 113 from W to "decided after P14". Added REQ-115 to 120, NFR-025 and 026, AC-19 to 22 (candidates), R-24 to 27, P14 and later phase candidates, and Q-22 to 26. Like P9 and M6, M8 is the decision point at the end of an investigation phase (P14); the implementation phases are fixed by that decision |
| 3.1  | 2026-12-05 | ENHANCE | Q-22 to 26 confirmed as A per the user instruction "confirm with the recommendations" (권장안으로 확정). REQ-116 now names the enabling condition (boot-arg `vvideo_metal_ws=1`, name fixed in the P14 design) |
| 3.2  | 2026-12-05 | ENHANCE | WI-14.001 results: the REQ-117 recovery procedure changed from "SSH and Recovery" to "SSH and a host copy of the overlay" (Recovery stopped at the Apple logo; user decision "exclude Recovery" (Recovery 제외)). Corrected the Q-22 rationale "edit boot-args at the OpenCore boot picker". The decision (A, boot-arg) is unchanged |
| 3.3  | 2026-12-05 | ENHANCE | **NFR-020 interpretation made explicit** (WI-14.005, user decision "A. black-box experiments" (블랙박스 실험)): experiments that vary replies and observe reactions are added to the allowed evidence. Allowing disassembly (changing NFR-020) was decided against (source, license and legal risk, R-15 and 21) |
| 3.4  | 2026-12-05 | ENHANCE | **M8 decision** (WI-14.007, user decisions "B. judgment experiment first" (판단 실험 먼저) and "as proposed" (제안대로)): instead of going straight to WindowServer compositing (M9), a judgment experiment (WI-14.008) moves the Venus transport to the accelerator service and observes the conditions under which WindowServer goes to the Metal compositor, then decides again (WI-14.009). Q-23: kernel work allowed (only with a basis); Q-24: decided again after that. REQ-110 to 113 and 118, AC-19 to 22 stay candidates until then |
| 3.5  | 2026-12-05 | ENHANCE | **M8 decided again** (WI-14.009, user decision "A' continue in stages" (A' 단계로 계속)): in the judgment experiment (WI-14.008, METAL-ANALYSIS MA-57) WindowServer turned on the Metal compositor with our device. M9 is split into stages, with the first phase P15 being "up to the first frame" (M9a judgment at its end). REQ-111, 112 and 118 raised to M; REQ-110 and 113 decided after P15. Added Q-27 (AMFI off for real use). Phase candidate P15 |
| 3.6  | 2026-12-06 | ENHANCE | **M9a decision** (WI-15.007, user decision "B. converter work, then decide again" (변환기 보강 후 재판단)): the P15 WindowServer test reached render pipelines and IOSurface render passes, then stopped when a shader QuartzCore generates at run time failed to convert (unstructured control flow) (METAL-ANALYSIS MA-64). Added P16 (converter work and retest, M9b judgment at its end). REQ-110 and 113 decided after M9b. Q-27 stays A (test VMs only) |
| 3.7  | 2026-12-06 | ENHANCE | **M9b decision** (WI-16.004, user decision "B. function-call work, then decide again" (함수 호출 보강 후 재판단)): after the P16 converter work, WindowServer's compositor created 16 pipelines and submitted draws, then stopped at the non-inlined internal function calls and by-reference local variables of the QuartzCore UberShader `Xgc` (METAL-ANALYSIS MA-68). Added phase candidate P17 (function calls and retest, M9c at its end). Q-27 stays A |
| 3.8  | 2026-12-06 | ENHANCE | **M9c decision** (WI-17.004, user decision "B. fix the guard, then decide again" (감시 수정 후 재판단)): after the P17 converter work, WindowServer's compositor created 30 pipelines and completed 16 command buffers without conversion failures, then concurrent conversions pushed `Xgc` past 5 s of wall-clock time and the bundle's conversion guard stopped it (METAL-ANALYSIS MA-72). Added phase candidate P18 (conversion guard and retest, M9d at its end). Q-27 stays A |
| 3.9  | 2026-12-06 | ENHANCE | **M9d decision** (WI-18.003, user decision "B. fix two defects, investigate trails" (두 결함 수정·잔상 조사)): after the conversion guard moved to CPU time, WindowServer composited the desktop with our Metal device and showed it on screen (**first screen**, METAL-ANALYSIS MA-74). Remaining defects: 3D texture creation failures (Dock), line draws refused for their topology class (confirmation modal), stutter and trails when moving windows. Added phase candidate P19 (defect fixes and trail investigation, M9e at its end). Q-27 stays A |
| 4.0  | 2026-12-07 | ENHANCE | **M9e decision** (WI-19.004, user decision "B. fix the two causes, then decide again" (두 원인 수정 후 재판단)): after fixing 3D textures and topology class Unspecified, the WindowServer retest showed the Dock and smoother window moves, but blur and transparency materials (Dock background, menu bar, confirmation modal) and breakage of unfocused windows and during login remain. One trail cause (stale uploads of the same IOSurface) was reproduced in an allowed app, and the only remaining bundle error is the `newBufferWithBytesNoCopy` refusal (METAL-ANALYSIS MA-77). Added phase candidate P20 (prevent stale uploads, investigate and emulate NoCopy, retest, M9f at its end). Q-27 stays A |
| 4.1  | 2026-12-07 | ENHANCE | **M9f decision** (WI-20.005, user decision "B. narrow down with records and reproduction, then fix" (기록·재현으로 좁힌 뒤 수정)): after preventing stale IOSurface uploads, emulating NoCopy and fixing the blockers found during the retest (buffer textures, `globalTraceObjectID`, compute textures and samplers, converter `rint`), WindowServer keeps the desktop after login (METAL-ANALYSIS MA-82). The remaining defects (black boxes behind text in unfocused windows, Dock and menu bar materials, empty modal, boot logo and login breakage) show without error records. Added phase candidate P21 (render state records, allowed-app reproduction, defect fixes, retest, M9g at its end). Q-27 stays A |
| 4.2  | 2026-12-07 | ENHANCE | **M9g decision** (WI-21.005, user decision "B. reproduce and fix the material path, then decide again" (재질 경로 재현·수정 후 재판단)): render state records and CARenderer allowed-app reproduction found and fixed the render barrier defect of shader-side blending, removing the black boxes behind text in unfocused windows and the breakage during login in WindowServer (METAL-ANALYSIS MA-84 to 86). Remaining: empty modal contents, no Dock blur, transparent menu bar, boot logo. Added phase candidate P22 (material path reproduction and fixes, 1D array textures, retest, M9h at its end). Q-27 stays A |
| 4.3  | 2026-12-08 | ENHANCE | **M9h decision** (WI-22.005, user decision "B. investigate the display output path, then decide again" (화면 출력 경로 조사 후 재판단)): the material scenes all matched in the allowed app, so no bundle rendering defect was found, and not compositing the whole screen with our Metal device after login emerged as the candidate cause of the remaining material defects (Dock, menu bar, modal contents) (METAL-ANALYSIS MA-87). With 1D array textures WindowServer has 0 bundle errors (MA-89). Added phase candidate P23 (display output path investigation, stability preview, M9i at its end). Q-27 stays A |
| 4.4  | 2026-12-08 | ENHANCE | **M9i decision** (WI-23.005, user decision "A. finish M9 with the current state" (지금 상태로 M9 마무리)): the cause of screen compositing leaving our device after login narrowed down to CoreDisplay finding no display pipe for our framebuffer (METAL-ANALYSIS MA-90, 93), black-box experiments on types 0 and 4 changed nothing, and there is no way to implement the display output path within NFR-020 (METAL-DESIGN §10.6). Fixing the linear and IOSurface texture alignment answer made the shutdown confirmation modal contents appear (MA-91). AC-20 (transparency effects) is recorded as not achievable within NFR-020. Added phase candidate P24 (stability and defect cleanup, M9 verdict). Q-27 stays A |
| 4.5  | 2026-12-08 | ADD | **M9 verdict** (WI-24.006, user decision): AC-19, 21 and 22 passed with the release bundle and AC-20 is not achievable → M9 partially achieved. The `main` merge and `v0.11.0` (no binary release) come at the end of P25. Q-06 stays personal use (making the GitHub repository public to be considered later). Q-27 is closed with C (real use defaults to M7), and at the user's request a settings pane (REQ-121) and a host recovery script (REQ-122) are added. Phase candidate P25 (wrap-up: settings pane, recovery script, documents, merge); boot logo, remaining shaders and performance improvements are on hold |
| 4.6  | 2026-12-08 | ADD | **P25 planning request** (user): REQ-121 enhanced (the pane also shows a detailed explanation and how to return to M7), REQ-123 added (show "vvresize" in Login Items as "VirtioVGA Dynamic Resize") |
| 4.7  | 2026-12-08 | ENHANCE | **Source made public** (user decision): Q-06 changed to "source only, public on GitHub". The development history stays in the private development repository; the public copy made with `scripts/export-public.py` (without the working instructions, METAL-ANALYSIS, Work Item and Phase documents, with example values for VM identifiers) was published with a new history in the public repository `good-ghost/OSX-VirtioMETAL`. The `v0.11.0` GitHub release has notes only, with no binaries attached (before the R-15 and R-21 judgment). SECURITY.md (GitHub private vulnerability reporting) added |
| 4.8  | 2026-12-08 | ADD | **P26 plan** (user choice: all four): the boot logo, remaining shaders and performance work deferred at the M9 verdict, plus binary release preparation, moved to phase candidate P26. REQ-124 added (distribution bundle; attaching it waits for the R-15 and R-21 judgment). Performance is recorded as before and after values without a target (NFR-026) |
| 4.9  | 2026-12-09 | ENHANCE | **REQ-035 changed** (WI-26.002, user instruction "change the first scanout to a black screen" (검은 화면으로 첫 scanout 하도록 변경)): stop copying the boot screen and open the first scanout with a black screen. For about 0.7 seconds right after the first SET_SCANOUT the host (QEMU `virtio-vga-gl`, GTK GL display) showed the copied boot screen in other colors, so a red rectangle appeared behind the logo (METAL-ANALYSIS MA-99, 100), and guest-side workarounds did not work. Instead the logo and progress bar now disappear and reappear during that time |
| 4.10 | 2026-12-09 | ENHANCE | **Binary release judgment** (WI-26.009, user decision "A. keep source only" (소스만 유지)): after the R-15 (Venera headers read, no expert check yet) and R-21 decision material, binaries are not attached to public repository releases. The REQ-124 distribution bundle is built and tested but not attached |
| 4.11 | 2026-12-10 | ADD | **P27 plan** (user choice: all four): compute usability (atomics and SIMD-group functions, allowing apps opened from Finder), tool and boot polish, resuming the cancelled shader features, and a survey of a new macOS build become Phase candidate P27. REQ-120 priority C → S, added REQ-125 (Finder allowance), REQ-126 (tools on a boot with the driver off) and REQ-127 (new build survey), added Q-28 (allowance method) and Q-29 (build to survey). The NFR-022 build check stays until the user decision in WI-27.010 |
| 4.12 | 2026-12-10 | ENHANCE | **Boot screen flicker moved** (WI-27.006, user decision "make it the default" (기본으로 바꿈)): REQ-035 now postpones the first SET_SCANOUT. Instead of the 0.7-second flicker in the middle of boot there is about 0.5 seconds of black screen right before the login screen (4 host screen recordings) |
| 4.13 | 2026-12-10 | DECIDE | **Q-28 confirmed** (WI-27.004, user choice "root-owned allow list file" (root 소유 허용 목록 파일)): REQ-125 implemented as a root-owned list file (bundle IDs). WindowServer, `/System` executables and Apple bundle IDs are excluded |
| 4.14 | 2026-12-10 | DECIDE | **Q-29 confirmed** (WI-27.009, user decision "verify on the Ventura, Sonoma, Tahoe and Sequoia images in turn" (Ventura, Sonoma, Tahoe, Sequoia의 이미지에서 차례대로 검증)): four builds surveyed, 13, 14, latest 15 and 26 (MA-114). The NFR-022 build check stays until the WI-27.010 user decision |
| 4.15 | 2026-12-10 | DECIDE | **Supported build decision** (WI-27.010, user choices "C, also add 13 and 14" (C 13·14도 추가), "all four builds" (네 빌드 모두), "next phase (P28)" (다음 Phase(P28)로)): Q-05 changes from A (15 only) to C (13 and later). The target is the four builds Ventura, Sonoma, Sequoia and Tahoe; lowering the toolchain deployment target and the kext KPI, the 64-field Ventura `_limits`, the converter's AIR v28 read form and per-build test VMs are planned and implemented in P28. The NFR-022 build check in P27 stays (`24H241`) |
| 4.16 | 2026-12-11 | ADD | **P28 plan** (user choices: "fix the two defects" (결함 2건 수정), "improve the one unsubmitted buffer" (미제출 1건 개선); supported build expansion decided in v4.15): REQ-128 (four builds) and REQ-129 (no unsubmitted command buffers with the switch on) added, REQ-035 and 124 extended (MA-116 defects), P28 target noted in NFR-008 and 022, Q-30 (builds allowing the switch) and Q-31 (when 13/14 are blocked), R-28, phase candidate P28 |
| 4.17 | 2026-12-11 | DECIDE | **When the boot screen hold ends** (WI-28.001, user choice "A, end at the same-mode setting" (A 같은 모드 설정에서 바로 끝냄)): REQ-035 now takes over the screen at WindowServer's first mode setting (even with the same resolution). The same-resolution defect (MA-116) is gone, and the roughly 0.8-second blink during boot (v4.9 behaviour) returns in every condition (MA-117) |
| 4.19 | 2026-12-11 | DECIDE | **Q-30 confirmed** (WI-28.007, user choice "C only builds that pass the test" (C 시험 통과 빌드만)): the switch is allowed only on builds that pass a per-build switch-on test. For now that is `24H241` only; the bundle (`VVMetalBuilds.h`), `metal-ws.sh` and the settings pane use the same list. Other builds are added when they pass the test |
| 4.20 | 2026-12-12 | ADD | **P29 plan** (user choice: "open the switch on 13, 14 and 26", "memory mapping failures and performance", "allowed-app Metal compatibility", "remaining defects and maintenance" (켬 조건을 13·14·26에 열기, 메모리 매핑 실패·성능, 허용 앱 Metal 호환성, 남은 결함·유지보수)): added REQ-130 (more builds allowed for the switch), REQ-131 (mapping failures and screen processing time with the switch on), REQ-132 (allowed-app compatibility), REQ-133 (remaining defects and the procedure for adding builds), Q-32 (a build with a major defect in the switch-on test), Q-33 (how to handle mapping failures), Q-34 (external samples for compatibility tests), R-29 and phase candidate P29 |
| 4.21 | 2026-12-13 | DECIDE | **Q-32 settled** (WI-29.004, user choice "B add a fix WI and continue" (수정 WI를 더해 계속)): a build with a major switch-on defect (now 26, `25G342`) is carried on with an added fix WI. It stays off the allow list while the defect remains (MA-130) |
| 4.22 | 2026-12-13 | DECIDE | **Q-30 allowed builds extended** (WI-29.004, user decision "add 13 and 14" (13·14 추가)): 13.7.8 `22H730` and 14.8.9 `23J631` join the switch allow list, which becomes `22H730 23J631 24H241` (from 0.15.0). 26 `25G342` stays off because WindowServer still crashes; WI-29.004b handles it (MA-130) |
| 4.23 | 2026-12-13 | DECIDE | **Q-33 settled** (WI-29.005, user decision "D + A2"): the kernel window quota of the WindowServer context grows from 128 to 192 MiB (D, an option added after the measurement), and uses with neither upload nor download lease no staging buffer (A2). `hostmem` is unchanged. Implemented in WI-29.006 (MA-131) |
| 4.24 | 2026-12-13 | DECIDE | **Q-34 settled and compatibility scope changed** (WI-29.008, user decisions "strengthen actual behavior" (실제 동작 보강) and "our tools only" (우리 도구만)): no external samples (A). `supportsFamily:` keeps answering NO for lack of a basis (REQ-132), WI-29.009 becomes fixing wrong feature answers and silent failures, and the top converter failures are added as derived WI-29.010b (MA-134) |
| 4.25 | 2026-12-14 | ADD | **P30 plan** (user choice: "more Metal features for apps", "fix the shutdown and restart hang", "reduce GPU job latency", "installation, distribution and maintenance"): added REQ-134 (shutdown and restart hang), REQ-135 (GPU job completion latency), REQ-136 (more features for allowed apps), REQ-137 (installation, distribution, maintenance), Q-35 (response to the hang), Q-36 (host QEMU version), Q-37 (argument buffer approach), Q-38 (new macOS builds), Q-39 (binary distribution reviewed again), R-30, phase candidate P30 |
| 4.26 | 2026-12-15 | DECIDE | **Q-35 decided** (WI-30.002, user decision): the shutdown and restart hang only happens with `VirtualSMC` and QEMU `isa-applesmc` together, so `isa-applesmc` is removed from QEMU and documented (INSTALL §2.1). OpenCore on the test VMs was updated to 1.0.8 (MA-146) |
| 4.27 | 2026-12-15 | DECIDE | **Q-37 decided** (WI-30.005, the recommendation): argument buffers put device addresses and resource indices in the slots (A) (METAL-DESIGN §5.11, MA-147) |
| 4.28 | 2026-12-15 | DECIDE | **Q-38 decided** (WI-30.012, user decision A): 15.8.4 `24H326` and 26.7.4 `25G429` join the supported builds, and `24H326` joins the builds allowed for WindowServer compositing (REQ-128, MA-151) |
| 4.29 | 2026-12-15 | DECIDE | **Q-39 decided** (WI-30.013, user decision A): binaries are still not distributed; only the source is published. The material is in WI-30.013 |
| 4.30 | 2026-12-15 | DECIDE | **Q-36 decided** (user decision C): QEMU 11 and backports packages are not used; the distribution QEMU is the default. WI-30.003 cancelled. The QEMU 11 comparison in REQ-135 is not done |
| 4.31 | 2026-12-15 | ADD | **P31 to P33 planned** (user instruction: next plans are B, C and D, one phase each, in the order C→B→D): REQ-138 (allowing compositing on 26), REQ-139 (more app Metal features), REQ-140 (transparency effects revisited), Q-40 to 42, R-31, phase candidates P31 to P33. New macOS build maintenance and QEMU 11 support are recorded only as future direction (TODO) |
| 4.32 | 2026-12-16 | DECIDE | **Q-40 decided** (user decision C): WindowServer compositing is not allowed on 26. The 26.7.4 compositing crash happens when menu bar elements attach at the start of the login session (MA-158, 159), and bundle answers did not prevent it (MA-161). REQ-138 ends without allowing it |
| 4.33 | 2026-12-16 | DECIDE | **Q-41 decided** (user decision B): P32 adds counters, indirect command buffers, function tables, ASTC, 3D BC and `Depth24Unorm_Stencil8`, multiple viewports, per-layer drawing and tessellation. ASTC and D24S8, which the device lacks, get substitutes (MA-165) |
| 4.34 | 2026-12-17 | DECIDE | **Q-42 decided** (recommendation applied, user delegation 2026-12-16): the P33 search for new evidence (MA-174) found no basis for implementing transparency effects within NFR-020, so they are confirmed as a known limitation. The display pipe and Paravirt paths need binary analysis and are handed over as OSX-VirtioMETAL2 candidates (METAL-DESIGN §10.9). WI-33.003 cancelled |
| 4.18 | 2026-12-11 | DECIDE | **Q-31 confirmed** (WI-28.004, user choice "continue: MSI-X investigation + polling fallback" (계속: MSI-X 조사 + 폴링 대체)): the 13/14 pre-check shows the toolchain, install and kext load work and MSI-X interrupt registration fails (MA-120). 13 and 14 stay targets, MSI-X is investigated, and if not solved the kext falls back to polling when MSI-X fails |

### 1.2 Terms

| Term            | Meaning                                                                                |
| --------------- | -------------------------------------------------------------------------------------- |
| Guest           | macOS running on QEMU/KVM (the side where the driver covered by this document is installed) |
| Host            | Linux + QEMU running OSX-KVM                                                            |
| virtio-vga      | QEMU device. Has both a VGA-compatible legacy framebuffer (BAR0) and virtio-gpu functionality |
| scanout         | One output that virtio-gpu sends to a screen (monitor)                                 |
| resource        | A 2D image buffer managed by virtio-gpu. Used with guest memory (backing) attached      |
| controlq / cursorq | virtio-gpu command queue (queue 0) / cursor queue (queue 1)                         |
| GOP             | UEFI Graphics Output Protocol. Single-resolution framebuffer set up by OVMF at boot     |
| IONDRVFramebuffer | Generic framebuffer driver in Apple `IONDRVSupport.kext`. Uses the GOP screen as-is when no dedicated driver exists |
| OC              | OpenCore boot loader                                                                   |
| KDK             | Apple Kernel Debug Kit. Kernel symbols and debug kernels                               |

## 2. Background and symptom analysis

### 2.1 Observed guest environment (2026-11-23, collected with the same commands as `scripts/collect-env.sh`)

| Item              | Value                                                              |
| ----------------- | ------------------------------------------------------------------ |
| macOS             | 15.8.3 (build 24H241), Sequoia                                     |
| Architecture      | x86_64, CPU display name "Intel Core Processor (Skylake, IBRS, no TSX)" |
| SMBIOS model      | iMac19,1                                                           |
| Memory            | 32 GiB                                                             |
| SIP               | enabled, `csr-active-config` = `00000000`                          |
| boot-args         | `keepsyms=1`                                                       |
| Loaded third-party kexts | Lilu 1.6.8, WhateverGreen 1.6.7 (presumably injected by OpenCore — Q-01) |
| Xcode             | 26.3 (17C529), SDK `MacOSX26.2.sdk`                                |
| Kernel headers    | `IOKit/graphics/IOFramebuffer.h` and `IOKit/pci/IOPCIDevice.h` exist in the SDK `Kernel.framework` |
| KDK               | Not installed (no `/Library/Developer/KDKs`)                       |

### 2.2 Display device

| Item              | Value                                                               |
| ----------------- | ------------------------------------------------------------------- |
| PCI location      | 07:00.0 (under a PCIe root port, link x1)                          |
| Vendor / Device   | `0x1af4` / `0x1050` (virtio device type 16 = GPU, modern-only ID)   |
| Revision          | `0x01`                                                              |
| Class code        | `0x030000` (VGA compatible) → QEMU `virtio-vga`. It would be `0x038000` for `virtio-gpu-pci` |
| Subsystem         | `0x1af4` / `0x1100`                                                 |
| BAR0              | Memory `0x80000000`, 8 MiB — VGA/GOP framebuffer                    |
| BAR2              | Memory `0x81600000`, 16 KiB, prefetchable — presumably the virtio modern capability region |
| BAR4              | Memory `0x81000000`, 4 KiB — presumably the MSI-X table             |
| Expansion ROM     | `0x80800000`, 64 KiB                                                 |

The BAR interpretation comes from reading the ioreg `assigned-addresses` encoding. The actual role of each BAR (location of common/notify/isr/device cfg) is confirmed in Phase 1 by reading the PCI capability list.

### 2.3 Current driver state

- Services attached to the display device
  - `.Display_boot` — `IONDRVFramebuffer` (`com.apple.iokit.IONDRVSupport`), `IONameMatch "display"`, `IOProbeScore 20000`, `IOMatchCategory IOFramebuffer`
  - `AppleVirtIOPCITransport` (`com.apple.driver.AppleVirtIO` 230.100.3) — attaches to every `0x1af4` device. There is no client for the GPU, so it has no child services.
- Mode list: `IOFBConfig.IOFBModes` contains only one entry, ID 100 (1280×800).
- `IOFBMemorySize` = 4,096,000 = 1280 × 800 × 4 bytes.
- `system_profiler`: "VRAM (Total): 3 MB", "Kernel Extension Info: No Kext Loaded".
- `AppleParavirtGPU.kext` matches only `IOPCIMatch 0xEEEE106B` (a device specific to Apple Virtualization.framework), so it cannot be used for this device.

### 2.4 Causes

1. **VRAM shown as 3 MB**: This is not an actual video memory limit. The generic driver reports the GOP framebuffer size (4,096,000 bytes ≈ 3.9 MiB) as `IOFBMemorySize`, and this is rounded down in MB units, appearing as "3 MB".
2. **Fixed resolution**: `IONDRVFramebuffer` knows only the one mode set by the firmware. It has no means of handling mode switching, EDID, or host window size changes.
3. **Wallpaper and other display anomalies**: Measurements and the cause check are in §2.5. The guest has no Metal device (`MTLCopyAllDevices()` = empty list). The Sequoia wallpaper is an extension that draws with Metal, so it cannot be displayed and is replaced with solid Cyan. The opaque menu bar and Dock are presumed to have the same cause. **A 2D driver does not solve this** (R-03, Q-12).

### 2.5 Wallpaper symptom measurements (2026-11-23, Q-08)

Basis: the user capture (1280×800) was measured pixel by pixel, and settings were read with `osascript`, `defaults`, and `~/Library/Application Support/com.apple.wallpaper/Store/Index.plist`.

| Item                 | Measured value                                                                             |
| -------------------- | ------------------------------------------------------------------------------------------ |
| Configured wallpaper picture | `/System/Library/Desktop Pictures/Solid Colors/Cyan.png` (128×128 solid color, same on all desktops) |
| Area where the wallpaper is drawn | x 16–1263, y 40–783 — starting below the menu bar (24 px), inset 16 px on each side |
| Border               | 16 px on each side, color RGB(0,124,143) — a teal darker than the background color          |
| Inner background color | RGB(0,188,217). The difference from the original file's RGB(20,175,208) appears to be a color-management conversion (not confirmed) |
| Menu bar             | y 0–23, opaque solid RGB(218,218,218). The background color does not show through          |
| Dock background      | Opaque solid RGB(200,200,200)                                                               |
| Reduce transparency setting | No `com.apple.universalaccess reduceTransparency` key (the user has not turned it on) |

Interpretation:

- The wallpaper picture itself is drawn in the specified color. The anomalies are the **16 px border on each side** and **no transparency effects**.
- The menu bar and Dock are opaque even though the user has not turned on Reduce transparency. Presumably the system decided there is no GPU acceleration and turned off transparency and blur effects.
- The cause of the border was not confirmed. Candidates: the WindowServer/WallpaperAgent fallback path when there is no acceleration, or a layout problem coming from display information (no EDID or physical size). Check whether the border disappears after the 2D driver provides EDID and mode information.
- User report (2026-11-23): **A photo wallpaper was set in System Settings, but a solid color is displayed.** However, at this point the value recorded in the wallpaper store (`Index.plist`) was already `Solid Colors/Cyan.png`. That is, either the photo the user chose did not stay in the store, or the system replaced it with a solid color and saved that. Which one is the case was not confirmed.
- The display key in the wallpaper store is `FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF`. For a normal monitor it holds a UUID built from the EDID manufacturer, product, and serial number. This appears to mean there is currently no information to identify the display, and it may be related to wallpaper settings not being saved or applied (presumption).

#### Q-11 test (2026-11-23, performed with the user's permission)

The wallpaper was changed to `/System/Library/Desktop Pictures/Sonoma.heic` with `osascript`, captured with `screencapture` 4 seconds later, and then restored to the original store value `Solid Colors/Cyan.png`.

| Item       | Result                                                                                |
| ---------- | ------------------------------------------------------------------------------------- |
| Applied result | `get picture` returned `/System/Library/CoreServices/DefaultDesktop.heic` (the system recorded a different path) |
| Display    | The photo is drawn to the edge of the screen (x 0, y 799). **No 16 px border**         |
| Menu bar   | Opaque RGB(218,218,218) regardless of the wallpaper — still no transparency effects    |

Conclusion:

- When a photo file is specified directly, it is drawn correctly. So the "photo shown as a solid color" symptom is more likely **a problem in the process of saving and applying the chosen wallpaper** than a rendering failure. Candidates: ① no display identification information (UUID `FFFF…`) ② the wallpaper the user chose is a downloadable type (`.madesktop`, Aerial/dynamic wallpaper) that cannot be played without a GPU and is replaced with a solid color. Neither was confirmed.
- The 16 px border appeared only when showing the solid-color picture (Cyan.png). It may be the way solid-color wallpapers are displayed rather than a driver problem.
- The opaque menu bar and Dock appear regardless of the wallpaper type. This matches the presumption of missing GPU acceleration (R-03).

#### 2.5.2 Cause confirmed: the Sequoia wallpaper is drawn with Metal (2026-11-23)

User report: **Choosing the "Sequoia" wallpaper in System Settings shows solid Cyan.**

| Check item | Result |
| --------- | ---- |
| Sequoia wallpaper file | There is no Sequoia image file in `/System/Library/Desktop Pictures/`. The wallpaper is drawn in real time by `/System/Library/ExtensionKit/Extensions/WallpaperSequoiaExtension.appex` |
| Metal use by the extension | The Resources of `WallpaperSequoiaExtension.appex` (and `WallpaperMacintoshExtension.appex`) contain `default.metallib` (Metal shaders) |
| Metal device in the guest | `MTLCreateSystemDefaultDevice()` = `nil`, `MTLCopyAllDevices()` = `[]` — **no Metal device** |
| Store value | Sequoia was chosen, but `Index.plist` had `Solid Colors/Cyan.png` recorded |
| Comparison | A regular image file (`Sonoma.heic`) is displayed correctly without Metal (§2.5 Q-11 test) |

Conclusion:

- **A photo is shown as a solid color because there is no Metal device, so the Sequoia wallpaper extension cannot draw, and the system replaces it with solid Cyan.** The replacement itself was not seen in the logs (no related entries in the last 3 hours of logs). However, all four facts above are consistent with this explanation.
- This project's 2D framebuffer driver does not create a Metal device (§4.2 Out-of-Scope). **Therefore this driver does not solve the Sequoia wallpaper problem.** The menu bar and Dock transparency effects are also likely not to be solved for the same reason.
- Workaround available now: use a static image wallpaper (`.heic`, `.jpg`, `.png` — e.g. `Sonoma.heic`, `iMac *.heic`, a photo you add yourself). Extension-type wallpapers that use Metal (Sequoia, Macintosh, etc.) and dynamic or video wallpapers among the downloadable `.madesktop` ones may not be displayed.
- Metal support requires GPU driver interfaces that Apple has not published. It is work on the scale of a separate project and is not included in this scope (Q-12).

### 2.6 Mitigations possible without a driver (reference)

Separately from driver development, raising the GOP resolution with OpenCore `UEFI > Output > Resolution` or the OVMF resolution setting makes `IOFBMemorySize` grow proportionally. However, the GOP framebuffer must fit in BAR0 (currently 8 MiB), so at 32bpp the upper limit is 1920×1080 (7.9 MiB), and runtime resolution changes are still not possible. This project's driver uses guest RAM as backing, so it is not constrained by the BAR0 size.

### 2.7 Metal device structure (facts confirmed 2026-12-03 to 04, v2.0)

From `docs/METAL-REVIEW.md` in the VirtioVGA repository (2026-12-03) and checks in the guest (macOS 15.8.3 `24H241`) at the start of this project. The only sources are the `Info.plist` files of system kexts and bundles, the public symbol tables shown by `nm`, and the link lists from `otool -L`. No code was disassembled.

1. A GPU kext publishes a service with `IOMatchCategory IOAccelerator` and names the user-space Metal driver bundle and its entry class with the properties `MetalPluginName` and `MetalPluginClassName` (for example `AppleParavirtGPU.kext` → `AppleParavirtGPUMetal`, `AppleParavirtDevice`).
2. The x86 GPU drivers (Intel, AMD, `AppleParavirtGPU`) use `com.apple.iokit.IOAcceleratorFamily2` (485.2, compatible version 2.0.0). `AppleParavirtGPUIOGPUFamily` depends on `AppleARMPlatform` and is not a base for x86. The `IOAcceleratorFamily2` binary exists only inside the kernel collection, and the SDK has no kernel headers for its classes. However, the base class `IOAccelerator` (IOGraphicsFamily) that Metal.framework looks for is public in the SDK's `Kernel.framework` as `IOKit/graphics/IOAccelerator.h` (corrected in v2.2, METAL-ANALYSIS MA-08 and 09). The user-space headers are `IOKit/graphics/IOAccelClientConnect.h`, `IOAccelSurfaceConnect.h` and `IOAccelTypes.h`.
3. Apple GPU kexts link against `com.apple.kpi.private`. Whether a third-party kext can link against it was not checked.
4. `AppleParavirtGPUMetal.bundle` (x86_64 and arm64e) subclasses base classes exported by Metal.framework, such as `MTLIOAccelDevice`, `MTLIOAccelCommandQueue`, `MTLIOAccelCommandBuffer`, `MTLIOAccelBuffer`, `MTLIOAccelTexture`, `MTLIOAccelHeap`, `MTLIOAccelResourcePool`, `_MTLCommandEncoder` and `_MTLComputePipelineState`, and links against the private `IOAccelerator.framework` and `IOSurface.framework`. Its entry class is `NSPrincipalClass`.
5. This project's Venus path (kernel transport, Mesa `libvulkan_virtio.dylib`) works in 0.9.3 (AC-13). The Metal bundle is built on top of this Vulkan.

Not yet confirmed (investigated in P9): the matching condition Metal.framework uses to find devices, the bundle search path (whether locations other than `/System/Library/Extensions` are allowed), how the entry class is initialized, the conditions under which an unsigned bundle loads into hardened-runtime processes, and whether the `MTLDevice` protocol can be implemented directly without the `MTLIOAccel*` base classes.

Facts confirmed in M7 (P9 to P13, v0.10.0) (v3.0, evidence in `docs/METAL-ANALYSIS.en.md`):

6. The bundle is loaded into almost every GUI process that uses Metal (MA-16), and when the entry class returns `nil` from `+allocWithZone:` no device is created in that process (MA-18). M7 used this to keep the device hidden from WindowServer.
7. When the Metal service exists, WindowServer opens user client types 0 and 4 of the kernel service directly at boot, on resolution changes and on wake from display sleep (MA-23, MA-29). Display behavior was fine even though the kernel refused all of them. The call protocol of types 0 and 4 is unknown (MU-14).
8. Apple's x86 Metal bundle subclasses the `MTLIOAccel*` base classes (device, queue, command buffer, buffer, texture, heap) and links to `IOAccelerator.framework` and `IOSurface.framework` (§2.7-4). This project's bundle implemented compute with a `_MTLDevice` subclass and public-protocol objects (K2, MA-32, 38, 40 to 42). Which Metal features and private interfaces WindowServer uses has not been investigated.
9. Waiting for a single GPU job to complete takes about 10 ms (the completion-check period of QEMU 10.0.13, MA-49, VENUS-DESIGN V-05).

## 3. Goals

| ID  | Goal                                                                         |
| --- | ---------------------------------------------------------------------------- |
| G-1 | Multiple resolutions can be selected within macOS and changed at runtime     |
| G-2 | Resolutions matching the host window size and EDID are provided automatically |
| G-3 | VRAM is shown as the size of the framebuffer memory the driver actually manages |
| G-4 | If the driver fails, the existing boot framebuffer is used again and the VM keeps booting |
| G-5 | Identify and document the cause of the wallpaper problem — done (§2.5.2: no Metal device). Record with AC-07 whether the result is the same after the driver is applied |
| G-6 | (v2.0) Provide a Metal device in the guest. Stage 1 (M7) is that an allowed process gets the Metal device and runs buffers and compute kernels — done (v0.10.0). (v3.0) The next goal is WindowServer compositing (Sequoia wallpaper, transparency effects). M8 is the decision point that investigates and designs how WindowServer would use the Metal device and decides whether to continue; implementing compositing (M9) follows that decision |

## 4. Scope

### 4.1 In-Scope

- IOKit kext for macOS 15 (Sequoia) x86_64 guests (C++, `Kernel.framework`)
- QEMU `virtio-vga` device (`1af4:1050`, class `0x030000`). As compatibility targets, `virtio-gpu-pci` (class `0x038000`) and `virtio-vga-gl` (same ID, works only through the 2D path without using 3D features — REQ-007)
- virtio 1.x modern PCI transport layer (own implementation on the guest side)
- virtio-gpu **2D** command set, EDID, hardware cursor
- `IOFramebuffer` subclass: mode list, mode switching, cursor, gamma (accept only), power state
- Optional feature (off by default): Venus transport and guest Vulkan — only with `vvideo_3d=1` (§5.9, v1.5)
- (v2.0) Optional feature (off by default): Metal driver — only with `vvideo_metal=1`. Kernel `IOAccelerator` service, user-space Metal bundle (on Venus Vulkan), AIR (metallib) → SPIR-V converter (§5.10)
- OpenCore injection-based install and rollback procedures and helper scripts
- User-space tool for status checks (IORegistry queries)
- Development environment: build, debugging (KDK, QEMU gdbstub), log collection procedures

### 4.2 Out-of-Scope

- Of 3D acceleration: virgl commands and OpenGL drivers. Venus/Vulkan came into scope in v1.5, Metal and `IOAccelerator` in v2.0. The `virtio-vga-gl` device itself is a 2D compatibility target
- ~~Metal acceleration is outside this scope~~ — **changed in v2.0** (Q-12): Metal proceeds in the stages of §5.10. M7 does not include WindowServer compositing, render pipelines, textures or display integration (REQ-110 to 114, W). **v3.0**: M8 brings the investigation of the WindowServer path (REQ-115) into scope, and the priorities of REQ-110 to 113 are set from the P14 results. Performance targets (REQ-114) stay out of scope
- (v2.0) Reading or using Venera and NullMoth code or headers, and Venera-side converters such as `metal2vulkan` (NFR-017, NFR-020)
- (v2.0) Carrying over code decompiled from Apple binaries. Analysis goes only as far as finding the interface (symbols, properties, call order, observed values, names and type encodings from runtime metadata) (NFR-020)
- Video decode/encode acceleration (unrelated to the `virtio-video` device type)
- Apple Silicon guests, Apple Virtualization.framework
- Modifying host (QEMU) code. On the host side, only changes to launch options are required (§8)
- DriverKit (dext) implementation: DriverKit has no display/framebuffer family
- Binary distribution and Apple kext signing and notarization (Q-06 v4.7: source only, public on GitHub. Binary distribution to be reconsidered after the R-15 and R-21 judgment)

## 5. Functional requirements

Priorities use MoSCoW (M=Must, S=Should, C=Could, W=Won't this time).

### 5.1 Device matching and initialization

| ID      | Requirement                                                                                               | Priority |
| ------- | --------------------------------------------------------------------------------------------------------- | ---- |
| REQ-001 | Match with `IOPCIMatch 0x10501af4` using `IOPCIDevice` as the provider. Distinguish virtio-vga/virtio-gpu-pci by class code and record it | M |
| REQ-002 | Set the probe score so the driver takes precedence over `IONDRVFramebuffer` (score 20000) in `IOMatchCategory IOFramebuffer`, and verify that it actually replaces the boot framebuffer | M |
| REQ-003 | Confirm that there is no conflict with `AppleVirtIOPCITransport`, which attaches to the same device. If there is a conflict, record the workaround (matching adjustment, etc.) in the design document | M |
| REQ-004 | In `probe()`, check the device responses (virtio capability, feature, num_scanouts), and if the conditions are not met, reject the match so that `IONDRVFramebuffer` remains | M |
| REQ-005 | If any step of `start()` fails, release all allocated resources, reset the device, and return failure | M |
| REQ-006 | Declare dependencies such as `com.apple.iokit.IOGraphicsFamily` and `com.apple.iokit.IOPCIFamily` in `OSBundleLibraries` | M |
| REQ-007 | Work as a 2D driver on the `virtio-vga-gl` device as well. Do not negotiate `VIRTIO_GPU_F_VIRGL` by default; with `vvideo_3d=1`, REQ-080 applies (v1.5). Whether the host virgl renderer processes 2D commands from a guest that has not negotiated 3D was not confirmed, so this is tested in Phase 2 (Q-13) | S |

### 5.2 virtio modern PCI transport layer

| ID      | Requirement                                                                                               | Priority |
| ------- | --------------------------------------------------------------------------------------------------------- | ---- |
| REQ-010 | Walk the PCI vendor capabilities (`cfg_type` 1–5) to find the BAR, offset, and length of the common/notify/ISR/device cfg regions. Reject if a range exceeds the BAR size. Also find `cfg_type` 8 (shared memory, 64-bit); 2D initialization succeeds without it (v1.5) | M |
| REQ-011 | Follow the initialization order in the specification: reset → ACKNOWLEDGE → DRIVER → feature negotiation → re-check FEATURES_OK → queue setup → DRIVER_OK | M |
| REQ-012 | Negotiate `VIRTIO_F_VERSION_1` as mandatory. Reject if it is absent                                     | M |
| REQ-013 | Implement split virtqueues. The descriptor table, avail ring, and used ring get DMA addresses through `IOBufferMemoryDescriptor` + `IODMACommand` | M |
| REQ-014 | Handle MSI-X interrupts with `IOFilterInterruptEventSource`/`IOInterruptEventSource`. The current device has 3 vectors (§8.1.1), so assign one each to config, controlq, and cursorq. If MSI-X cannot be used, operate with legacy INTx + ISR | M |
| REQ-015 | Provide a polling mode as a debug option so that operation can be checked without interrupts            | S |
| REQ-016 | `VIRTIO_F_RING_INDIRECT_DESC` and `VIRTIO_F_RING_EVENT_IDX` are offered by the current device (§8.1.1). Whether to use them is decided after performance measurement | C |
| REQ-017 | When the device reports `DEVICE_NEEDS_RESET`, reset the device and set the current mode again            | S |
| REQ-018 | Keep the transport layer in a class separate from virtio-gpu (so it can be reused for other virtio devices) | S |

### 5.3 virtio-gpu 2D commands

| ID      | Requirement                                                                                               | Priority |
| ------- | --------------------------------------------------------------------------------------------------------- | ---- |
| REQ-020 | Read the per-scanout enabled state and preferred resolution with `VIRTIO_GPU_CMD_GET_DISPLAY_INFO`        | M |
| REQ-021 | Implement `RESOURCE_CREATE_2D`, `RESOURCE_ATTACH_BACKING`, `SET_SCANOUT`, `TRANSFER_TO_HOST_2D`, `RESOURCE_FLUSH`, `RESOURCE_DETACH_BACKING`, `RESOURCE_UNREF` | M |
| REQ-022 | For the pixel format, use `VIRTIO_GPU_FORMAT_B8G8R8X8_UNORM` (or the A8 variant), which matches macOS 32bpp (ARGB8888, byte order BGRA). Confirm on screen that colors are not swapped | M |
| REQ-023 | Check the response type of every command. On `RESP_ERR_*`, log it with the command name and arguments and return an error to the caller | M |
| REQ-024 | Serialize command submission and put a timeout on waiting for responses. Define the timeout value as a constant. Several 3D commands may be in flight, and fenced submissions have no time limit that resets the device (v1.5) | M |
| REQ-025 | Negotiate `VIRTIO_GPU_F_EDID`, validate the EDID received with `GET_EDID` (length, checksum), and provide it to `IODisplay`. After applying, check whether the display key in the wallpaper store becomes a unique UUID rather than `FFFFFFFF-…` (§2.5) | S |
| REQ-026 | When `VIRTIO_GPU_EVENT_DISPLAY` is received in the device config `events_read`, re-read the display info and update the mode list | S |
| REQ-027 | Do not negotiate 3D/blob-related features such as `VIRTIO_GPU_F_VIRGL`, `VIRTIO_GPU_F_RESOURCE_BLOB`, `VIRTIO_GPU_F_CONTEXT_INIT`. The only exception is REQ-080 with `vvideo_3d=1` (v1.5) | M |

### 5.4 Framebuffer memory and screen updates

| ID      | Requirement                                                                                               | Priority |
| ------- | --------------------------------------------------------------------------------------------------------- | ---- |
| REQ-030 | Allocate the framebuffer from guest RAM (wired, page aligned) and attach it to the resource as a scatter-gather list. It does not need to be physically contiguous | M |
| REQ-031 | `getApertureRange()` returns the framebuffer memory of the current mode. WindowServer draws directly into this memory | M |
| REQ-032 | IOFramebuffer has no dirty-region notification, so send `TRANSFER_TO_HOST_2D` + `RESOURCE_FLUSH` periodically with a timer. Default period 60 Hz, configurable | M |
| REQ-033 | To reduce transfer volume when the screen does not change, add tile-based change detection (comparison or hash). The default is decided after measuring the effect | S |
| REQ-034 | On a mode switch, create a new resource, switch to it with `SET_SCANOUT`, then release the previous resource. There must be no kernel panic or hang during the switch | M |
| REQ-035 | When the driver takes over the screen, the boot screen (Apple logo, progress bar) is not interrupted. (v4.9) The first scanout opens with a black screen, and because of a host display defect (MA-99, 100) the logo and progress bar disappearing and reappearing for about 0.7 seconds right after it is accepted. (v4.12) During the boot screen the first SET_SCANOUT is postponed and our screen is mirrored into VGA memory so the logo and progress bar continue, and SET_SCANOUT happens with a black screen at the first mode change before the login window (or after 30 seconds). That defect moves to about 0.5 seconds of black screen right before the login screen. With boot-arg `vvideo_boot_hold=0` the v4.9 behaviour applies (v4.16) The hold also ends when WindowServer sets the same resolution as at boot, and when it ends by timeout the drawn screen is not cleared (MA-116 defect 1, P28) (v4.17) Even on 24H241 WindowServer first sets the same resolution as at boot right after it starts, so ending there removes the v4.12 effect and the roughly 0.8-second blink during boot (v4.9) returns. Removing the same-resolution defect was chosen (WI-28.001 user decision A, MA-117) | S |
| REQ-036 | Make the maximum size of the framebuffer memory pool a setting. The default is 128 MiB (Q-03 finalized). It must not exceed the host `max_hostmem` (256 MiB) | M |

### 5.5 Display modes

| ID      | Requirement                                                                                               | Priority |
| ------- | --------------------------------------------------------------------------------------------------------- | ---- |
| REQ-040 | Provide a standard mode list: 1024×768, 1280×800, 1280×1024, 1440×900, 1600×900, 1680×1050, 1920×1080, 1920×1200, 2560×1440, 2560×1600. The maximum resolution is 2560×1600 (Q-02 finalized). Modes that do not fit in the memory pool are excluded | M |
| REQ-041 | Add the preferred resolution from display info and the modes from EDID to the list, and mark the preferred resolution as the default mode | S |
| REQ-042 | When the mode is changed in System Settings > Displays, the screen changes to that resolution (`setDisplayMode`) | M |
| REQ-043 | When the host window size changes (REQ-026), dynamically add a mode of that size and, depending on a setting, switch to it automatically | C |
| REQ-044 | Provide HiDPI (Retina) scaled modes (e.g. 2560×1600 as a 1280×800 UI)                                     | S |
| REQ-045 | Restore the last selected mode on the next boot (compatible with the way macOS saves display preferences) | S |
| REQ-046 | Support multiple scanouts (multiple monitors). Create as many `IOFramebuffer` instances as `num_scanouts` | C |

### 5.6 Cursor, gamma, power

| ID      | Requirement                                                                                               | Priority |
| ------- | --------------------------------------------------------------------------------------------------------- | ---- |
| REQ-050 | Implement `setCursorImage`/`setCursorState` with cursorq `UPDATE_CURSOR`/`MOVE_CURSOR` (64×64 ARGB)        | S |
| REQ-051 | If the hardware cursor cannot be used, operate with a software cursor (the driver reports that the hardware cursor is not supported) | M |
| REQ-052 | `setGammaTable` accepts and stores the values and returns success (virtio-gpu 2D has no gamma command)    | M |
| REQ-053 | Stop and resume the flush timer on display sleep (currently `displaysleep` 10 minutes) and wake. After waking, the lock (login) screen must be displayed correctly (§8.1.3) | M |
| REQ-054 | Re-initialize the device and restore the mode after system sleep/wake — excluded from this scope because Q-04 was finalized (system sleep not used). However, minimal handling that responds to power state change requests without panicking is kept within the scope of REQ-005·NFR-001 | W |

### 5.7 VRAM display and status reporting

| ID      | Requirement                                                                                               | Priority |
| ------- | --------------------------------------------------------------------------------------------------------- | ---- |
| REQ-060 | Report `IOFBMemorySize` as the framebuffer memory pool size                                               | M |
| REQ-061 | Investigate and set the registry properties needed so that "VRAM (Total)" in `system_profiler SPDisplaysDataType` shows the same value as REQ-060. Which property it reads has not been confirmed yet | M |
| REQ-062 | When the driver is applied, the "Kernel Extension Info: No Kext Loaded" line in `system_profiler SPDisplaysDataType` disappears, and the GPU name ("Chipset Model") is shown as `Virtio GPU` | S |
| REQ-063 | Expose the driver state (negotiated features, number of scanouts, current mode, queue statistics, error count) as IORegistry properties | S |
| REQ-064 | Log with the `os_log` family (or `IOLog`), and select the level (error/info/debug) with a boot-arg or an Info.plist setting | M |

### 5.8 Installation, rollback, tools

| ID      | Requirement                                                                                               | Priority |
| ------- | --------------------------------------------------------------------------------------------------------- | ---- |
| REQ-070 | Provide the install procedure as a document: set OpenCore `csr-active-config` (0x201), install into `/Library/Extensions`, rebuild the auxiliary kernel collection with `kmutil load -z`, reboot (Q-01 v1.2). The OpenCore injection procedure is kept for reference | M |
| REQ-071 | Provide the rollback procedure as a document: `-vvideooff`, boot into safe mode (`-x`) then delete the kext and rebuild with `kmutil`, Recovery `kmutil trigger-panic-medic`, restore SIP, restore the host disk snapshot | M |
| REQ-072 | Provide a boot-arg that disables the driver (e.g. `-vvideooff`). If this value is present, reject in `probe()` | M |
| REQ-073 | Document a `kmutil load`-based procedure for fast iteration during development — excluded from this scope because Q-01 was finalized (OpenCore injection only, SIP kept) | W |
| REQ-074 | Provide a status query CLI in `tools/` (reads IORegistry properties only, no user client). The Venus interface is separate, under REQ-085 (v1.5) | C |
| REQ-075 | Collect the environment before and after applying the driver in the same format with `scripts/collect-env.sh` | M |

### 5.9 Venus transport and guest Vulkan (optional, off by default, v1.5)

| ID      | Requirement | Priority |
| ------- | ----------- | -------- |
| REQ-080 | 3D features are negotiated only when `vvideo_3d=1` and VIRGL, RESOURCE_BLOB, CONTEXT_INIT and hostmem are all present. If any is missing, the driver works in 2D | M |
| REQ-081 | Capsets are read, and the 3D interface is published only when there is a Venus capset | M |
| REQ-082 | Context creation and destruction and command submission are implemented. Queue resources are reserved so that 3D does not block the 2D screen transfer | M |
| REQ-083 | Creation, mapping and release of HOST3D blobs are implemented. User mappings are removed before host mappings | M |
| REQ-084 | Fence timelines and waits per context and ring are implemented | M |
| REQ-085 | A user-space interface is provided and its version can be queried | M |
| REQ-086 | Contexts, resources and mappings are all reclaimed on process exit and device reset. The 2D screen is restored | M |
| REQ-087 | Mesa Venus is built on macOS and runs `vulkaninfo` and offscreen rendering | S |
| REQ-088 | Status properties are published (negotiated or not, context and blob counts, window usage, submission, completion and error counts) | S |

### 5.10 Metal driver (optional, off by default, v2.0)

The design is written in `docs/METAL-DESIGN.md` after the P9 investigation. Parts of the sentences below that fix the class structure may change with the P9 results; any change is recorded in the change history.

| ID      | Requirement | Priority |
| ------- | ----------- | -------- |
| REQ-090 | Publish the `IOAccelerator` service for Metal only when `vvideo_metal=1` and 3D (REQ-080) has been negotiated. If either is missing, do not publish it and behave like 0.9.3 | M |
| REQ-091 | Match a service subclassing `IOAccelerator` on the PCI device (`IOPCIDevice`, `0x10501af4`) with `IOMatchCategory IOAccelerator`, and give it the properties `MetalPluginName` (bundle name) and `MetalPluginClassName` (entry class). Metal.framework finds the service through publish notifications for `{IOProviderClass = IOAccelerator}` and reads these two properties (v2.4, METAL-ANALYSIS MA-08 to 10 and 13, METAL-DESIGN §2) | M |
| REQ-092 | Finalized as K2 (v2.6, user decision "finalize K2"): the bundle's entry class is a `_MTLDevice` subclass that overrides `-initLimits` to fill the limits, GPU work goes through the 0.9.3 Venus user client, and the kernel's Metal service refuses all user clients. `MTLIOAccelDevice` + kernel user client type 5 (K1') is not used (METAL-ANALYSIS MA-32 and 33). An `IOAcceleratorFamily2` subclass (K1) is not used. Either way it keeps the input validation, access restriction and resource reclamation of NFR-014 | M |
| REQ-093 | In an allowed process, `MTLCreateSystemDefaultDevice()` and `MTLCopyAllDevices()` return this device. Its name is `Virtio GPU`, and capability queries (`supportsFamily:` and so on) answer true only for what is actually implemented | M |
| REQ-094 | In M7 the Metal device is shown only to allowed processes (Q-19). Whether a process is allowed is decided in the entry class's `+allocWithZone:` from the environment variable `VVMETAL_ENABLE=1` and the OS build (NFR-022); otherwise it returns `nil` without any other call. It does not refuse in `-initWithAcceleratorPort:` (v2.4, MA-17, MA-18). WindowServer and other processes still have no Metal device, as now | M |
| REQ-095 | Create `MTLBuffer` (`StorageModeShared`, `StorageModePrivate`), read and write it from the CPU through `contents`, and release it. Set a size limit and return `nil` above it | M |
| REQ-096 | Implement `MTLCommandQueue` and `MTLCommandBuffer` `commit`, `waitUntilCompleted`, `addCompletedHandler:`, `status` and `error`. GPU errors and device loss are reported with `MTLCommandBufferStatusError` and an error code | M |
| REQ-097 | Implement the blit encoder's `copyFromBuffer:…toBuffer:…` and `fillBuffer:range:value:` | S |
| REQ-098 | Create libraries with `newLibraryWithData:` and `newLibraryWithURL:` (metallib) and with `newLibraryWithSource:`, and get functions with `newFunctionWithName:`. Creating library and function objects and compiling source (`MTLCompilerService`) are left to Metal's own path; when creating a pipeline the driver takes the AIR bitcode from the function object and converts it (v2.7, METAL-ANALYSIS MA-36). If the private selector that provides the AIR is missing, no device is created (NFR-022) | M |
| REQ-099 | Implement `newComputePipelineStateWithFunction:error:` and the compute encoder (`setBuffer:offset:atIndex:`, `setBytes:length:atIndex:`, `setThreadgroupMemoryLength:atIndex:`, `dispatchThreadgroups:`, `dispatchThreads:`) | M |
| REQ-100 | Write the AIR (metallib) → SPIR-V converter in this repository. The M7 scope is a subset of compute shaders (integer and floating-point arithmetic, comparison and select, branches and loops, device and threadgroup memory buffers, thread-position built-ins, threadgroup barrier). The supported scope is managed as a table in the design document | M |
| REQ-101 | When the converter meets an unsupported feature or an invalid metallib, pipeline creation ends with `nil` and an `NSError` that holds the cause. Invalid SPIR-V is not sent to the device. Converter output is validated with `spirv-val` in tests (reference kernels, control-flow shapes, results that succeed under random input). No validator runs at run time (v2.9, user decision "validate only in tests": guest apps can send arbitrary SPIR-V through Venus Vulkan without Metal, so run-time validation would only guard against converter defects, not protect the host). Crashes inside the LLVM bitcode reader follow NFR-019 | M |
| REQ-102 | On process exit, device loss or device reset, reclaim all Metal-side resources (Vulkan objects, blobs, contexts); the 2D screen and other processes' Vulkan keep working | M |
| REQ-103 | Metal status (processes that created a device, devices, pipeline creation successes and failures, submissions, completions, errors) can be queried. Kernel values are published as IORegistry properties and bundle values as log summaries left by allowed processes (os_log, category `stats`), gathered with `scripts/metal-stats.sh` (v2.8, user decision "log-based query") | S |
| REQ-110 | WindowServer composites the screen with this Metal device (Sequoia wallpaper, transparency effects). The enabling condition is REQ-116 | S (decided after P15, v3.5) |
| REQ-111 | Render pipelines (vertex and fragment shaders), render passes, render encoders | M (M9 stage 1, P15, v3.5) |
| REQ-112 | Textures, samplers, IOSurface sharing | M (M9 stage 1, P15, v3.5) |
| REQ-113 | Drawing to the screen with `CAMetalLayer` and drawables | S (decided after P15, v3.5) |
| REQ-114 | Performance targets (M7 only measures and records, NFR-023) | W |
| REQ-115 | (v3.0) Investigate how WindowServer would use the Metal device and record it in METAL-ANALYSIS: the Metal APIs and private interfaces WindowServer and QuartzCore call on the device, the feature queries (`supportsFamily:` and so on) and limits they require, the role and call protocol of kernel user client types 0 and 4 (MU-14), how IOSurface connects to display output, and how WindowServer behaves when using the device fails. The evidence rules of NFR-020 apply | M |
| REQ-116 | (v3.0) The device is shown to WindowServer only when a separate enabling condition (Q-22 final: boot-arg `vvideo_metal_ws=1`, name fixed in the P14 design; the kernel announces it as a service property and the bundle reads it) is set. Without it, device visibility is the same as in M7 (REQ-094) | M |
| REQ-117 | (v3.0) Even if WindowServer fails while compositing with this device, the user can get the screen and login back: turning the enabling condition off and rebooting behaves as M7, and when login is impossible there are procedures to remove the bundle or the enabling condition over SSH and to restore a copy of the overlay kept on the host (v3.2: Recovery does not boot in this test environment and is excluded, user decision 2026-12-05 "exclude Recovery" (Recovery 제외), WI-14.001). Whether it can fall back to 2D on its own at run time is investigated in P14 | M |
| REQ-118 | (v3.0) The converter converts the shaders WindowServer uses: vertex and fragment entry points, `half` and 16-bit integers, math built-in functions, texture reads and sampling and so on. The scope is set in a design-document table from observing WindowServer's shaders in P14 | M (P15 starts with the shaders SkyLight actually uses, v3.5) |
| REQ-119 | (v3.0) Feature queries (`supportsFamily:`, `supportsFeatureSet:`, limits) answer according to what is implemented. If WindowServer requires families beyond the implemented scope, this goes into the P14 decision material | S |
| REQ-120 | (v3.0) Compute usability items (atomics, SIMD-group functions, how apps opened from Finder are allowed, a bundle distribution package): only what WindowServer needs is done in M8 and M9, the rest is postponed (Q-25). (v4.11) Atomics and SIMD-group functions are added to the converter in P27, only those the Venus device supports. The rest are refused with their names as in REQ-101. The Finder allowance is REQ-125 and the distribution bundle is REQ-124 | S |
| REQ-121 | (v4.5) Provide a settings pane in the VM's System Settings to turn the WindowServer switch (`vvideo_metal_ws=1` and AMFI off) on and off. The default is off (M7); turning it on warns about the risks (AMFI off disables code signing checks system-wide, reboot needed) and asks for administrator authorization. Changes take effect after a reboot. (v4.6) The pane shows not only the switch but also a detailed explanation (what it does, what works and what does not, risks, prerequisites and the current state) and how to return to M7 when something goes wrong (turning it off in the pane, the host recovery script REQ-122, the host disk copy) | S |
| REQ-122 | (v4.5) For when login fails with the WindowServer switch on, provide a script that connects to the VM over SSH from the host, turns the switch off (M7 state) and reboots (automating the REQ-117 procedure). The password is not stored in the script but entered at run time | S |
| REQ-123 | (v4.6) The window size auto-switch agent (REQ-043) appears in System Settings > General > Login Items & Extensions as "VirtioVGA Dynamic Resize" instead of "vvresize" | S |
| REQ-124 | (v4.8) Provide a script that builds a distribution bundle for public releases (kext pkg, Metal bundle, install scripts, third-party notices, install guide, sha256 per file). The bundle contains no personal paths, VM identifiers or Apple shader dumps. It is attached to a release only after the user judges R-15 and R-21 (v4.16) On a new VM with SIP on, following the install guide does not end the pkg install in failure (MA-116 defect 2, P28) | S |
| REQ-125 | (v4.11) Show the Metal device to apps opened from Finder without `VVMETAL_ENABLE=1`, only for apps the user chose. The method is decided by Q-28, and the decision is made in `+allocWithZone:` without other calls, as in REQ-094. WindowServer and system processes do not get a device even if they are on the allow list (the switch is REQ-116). The allowance state can be queried, and how to turn it off is documented | S |
| REQ-126 | (v4.11) The install tools (`tests/metal/p10-overlay.sh`, `scripts/metal-bundle.sh`) recognize a test VM (overlay) also on a boot with the driver off (`-vvideooff`), and still refuse on the original VM | C |
| REQ-127 | (v4.11) On a new macOS build (Q-29), compare the private interfaces used by the M7 and WindowServer paths with the NFR-020 methods and provide decision material on widening the supported builds. The build check (NFR-022) changes only after the user decides | S |
| REQ-128 | (v4.16) The driver and the Metal bundle work on macOS 13.7.8 `22H730`, 14.8.9 `23J631`, 15.8.3 `24H241` and 26.7.3 `25G342` (x86_64) (Q-05 v4.15). The products are one set with deployment target 13.0, and per-build differences are decided at run time. A build blocked by a major obstacle is decided by Q-31 | S |
| REQ-129 | (v4.16) During mode switches with WindowServer compositing on, a command buffer is not dropped even when a staging buffer cannot be created (kernel window share, MA-115) | S |
| REQ-130 | (v4.20) Open WindowServer compositing to supported builds that pass the switch-on test (boot logo, login, mode switches, sleep) (Q-30 C). The test can run on builds outside the list only with a debug bundle and a test marker, and the allow list grows only by user decision | S |
| REQ-131 | (v4.20) Measure and reduce staging buffer mapping failures with the switch on (`vkMapMemory -5`, kernel window share), and reduce the Venus round trips and copies per frame without getting worse than v0.14.0. Host (QEMU) changes and `hostmem` changes only by user decision | S |
| REQ-132 | (v4.20) Strengthen the Metal behavior allowed apps expect: grounded `supportsFamily:` answers, pipeline reflection, `dispatchThreads:` that does not divide evenly, and an investigation of the device dropping out under the validation layer (MU-17). Features that do not work are not reported as available | S |
| REQ-133 | (v4.20) Remaining defects and maintenance: investigate the 1:1 mode disappearing from the list after large HiDPI modes (MA-95), the default device condition on 13/14 (MA-125) and S3 wake on the 26 VM (MA-121), fix them or settle them as known limitations, and script the procedure for adding a macOS build (dumps, comparison, regressions) | C |
| REQ-134 | (v4.25) Measure how often shutting down or restarting hangs on 14 and 26 (`AppleSMC`, MA-144), compare VM configurations (`VirtualSMC`, QEMU `isa-applesmc`) and decide the response. Test only on copies; change the settings of user VMs only by user decision | S |
| REQ-135 | (v4.25) Reduce the time to wait for one GPU job (about 10 ms, §2.7-9): compare QEMU 11 or later, which reports completion at once, with the user deciding whether to use it, and shorten kernel polling on 13 and 14 and waits in the bundle. Do not raise idle CPU use | S |
| REQ-136 | (v4.25) Add features that are refused in allowed apps: BC compressed textures, cube arrays, texture buffers, depth clamp, line fill, MSAA, occlusion queries, the parallel render encoder, argument buffers (Tier 1). Report support only for what the device really does | S |
| REQ-137 | (v4.25) Check the uninstall script and the settings pane end to end on supported builds, check and add new macOS builds, and review binary distribution again | C |
| REQ-138 | (v4.31) Measure how often WindowServer crashes on macOS 26 (26.7.3, 26.7.4) with compositing on (MA-142, 151), narrow the difference from the compositing path on 15 by observation, and if a driver-side change removes the crash, add the 26 builds to those allowed for compositing after the switch-on test (Q-40). Apple code is not patched or decompiled | S |
| REQ-139 | (v4.31) Add the remaining features that allowed apps get refused, within the scope chosen by a usage survey (Q-41): counters, indirect command buffers, function tables, ASTC, 3D BC and `Depth24Unorm_Stencil8`, multiple viewports, layered rendering and tessellation. Report support only for what the device supports | S |
| REQ-140 | (v4.31) Decide again whether transparency effects (Dock blur, menu bar transparency, AC-20) can be implemented, based on new evidence within NFR-020 (Q-42); build a prototype if there is a basis, otherwise confirm the known limitation. If binary analysis is needed, it is not done in this repository but set up as a separate project, OSX-VirtioMETAL2 (license change needed, user instruction) | C |

## 6. Non-functional requirements

| ID      | Category | Requirement                                                                                     |
| ------- | -------- | ----------------------------------------------------------------------------------------------- |
| NFR-001 | Stability | 0 kernel panics in 24 hours of continuous use (general desktop work, video playback)          |
| NFR-002 | Stability | 0 panics or screen freezes in 100 repeated mode switches, no memory leak (checked with `zprint`/IORegistry statistics) |
| NFR-003 | Stability | kext replacement is done by rebooting (reboot after `kmutil load -z -p`). Unloading while the driver owns the screen is not supported (v1.3, WI-5.003) |
| NFR-004 | Performance | Measure and record the increase in guest CPU usage with 1920×1080 60 Hz flushing. Target: 10% or less of one core (adjusted after measurement) |
| NFR-005 | Performance | Perceived latency when moving the mouse or dragging windows is no worse than now (IONDRV). Compared by recording |
| NFR-006 | Security | Range-check every value given by the host (response length, `num_scanouts` ≤ 16, EDID length ≤ 1024, resolution upper limit) |
| NFR-007 | Security | Do not create a user client. If one must be created, design entitlement checks and input validation together with it. One is created only with `vvideo_3d=1`, following NFR-014 (v1.5) |
| NFR-008 | Compatibility | Target macOS 15.x, test baseline 15.8.3 (24H241). macOS 14 and earlier are not supported (Q-05 finalized) (v4.16) In P28 the target widens to 13.7.8, 14.8.9, 15.8.3 and 26.7.3 (REQ-128). The test baseline stays 15.8.3 |
| NFR-009 | Compatibility | No conflict while Lilu/WhateverGreen are loaded. Check whether WhateverGreen touches this device |
| NFR-010 | Maintainability | Logic without kernel dependencies (mode calculation, EDID parsing, tile comparison, virtqueue index calculation) is verified with user-space unit tests |
| NFR-011 | Maintainability | No magic numbers. virtio/virtio-gpu constants are collected in headers with the specification section numbers as comments |
| NFR-012 | License | Do not copy GPL code (Linux virtio-gpu, QEMU). Use it only as a reference for understanding behavior and record the sources in the documents |
| NFR-013 | Observability | Keep `keepsyms=1` so the cause can be found on a panic, and log the main state transitions |
| NFR-014 | Security | All input and device responses are validated, with limits on counts, sizes and memory. Only root or the console user can use it. Resources of other contexts cannot be accessed |
| NFR-015 | Compatibility | With `vvideo_3d` off, feature negotiation and 2D behavior are the same as 0.9.1 |
| NFR-016 | Stability | 0 panics, 0 device resets and 0 resource leaks in a 24-hour repeated test (user decision on 2026-12-02: the M5 test runs for 12 hours) |
| NFR-017 | License | Venera and NullMoth code is not used. Materials consulted are recorded in the documents |
| NFR-018 | Compatibility | With `vvideo_metal` off, 2D and guest Vulkan behave the same as 0.9.3 (v2.0) |
| NFR-019 | Security | The Metal bundle and converter validate every metallib, argument and size. The converter's own code (bitcode wrapper validation, translation to the internal representation, structurization, generation) must not crash in random-input tests. The LLVM bitcode reader is not robust to broken input and can kill the calling process; such crashes stay inside the app process that supplied the input (no effect on the kernel, the host or other apps), so their rate is measured and recorded (v2.0, scope adjusted in v2.9: user decision "adjust scope and record") |
| NFR-020 | License | Apple private interfaces are analyzed independently, based only on public symbols, `Info.plist`, SDK headers, calls and values observed at run time, and Objective-C runtime metadata (names and type encodings of classes, protocols, methods and ivars read through the public runtime API, v2.5). Decompiled code is not carried over, and Venera and NullMoth materials are not read. The evidence and methods are recorded in `docs/METAL-ANALYSIS.md`. The user judges the legal scope (v2.0) (v3.3) Experiments in which our code varies its replies and observes how another process (WindowServer and so on) reacts (black-box experiments) also count as "calls and values observed at run time". The chosen reply values and the observed reactions are recorded together, and each reply value states its basis (observation, public header) or that it is an "experiment value". Apple code is still not disassembled or decompiled |
| NFR-021 | License | External libraries used by the converter and bundle are only under licenses that can be distributed with MIT (MIT, BSD, Apache-2.0, Apache-2.0 with LLVM exception). GPL and LGPL are not used (v2.0) |
| NFR-022 | Compatibility | Metal is enabled only on macOS 15.8.3 `24H241` x86_64. On other builds the private interfaces may differ, so the bundle does not create a device and records why (v2.0) (v4.15) Widened to 13, 14, 15 and 26 in P28 by the WI-27.010 decision; until then `24H241` only (v4.16) In P28 the check uses the list of four builds (REQ-128) |
| NFR-023 | Performance | M7 has no performance target; it records the run time of the reference compute kernels compared with the CPU and with direct Vulkan (v2.0) |
| NFR-024 | Maintainability | The metallib parser and converter are code independent of the kernel and Metal, verified by user-space unit tests (ASan, UBSan). Conversion output is validated with `spirv-val` (v2.0) |
| NFR-025 | Stability | (v3.0) Tests that show the device to WindowServer run only on test VMs (SIP 0x203 overlay), and the recovery path of REQ-117 is checked before each test. The original VM and the default installation behave as v0.10.0 (M7) |
| NFR-026 | Performance | (v3.0) M8 sets no performance target and measures instead (GPU round trips and time per composited frame, WindowServer CPU). The target is set at the M8 decision (Q-24). The 10 ms QEMU completion-check period (§2.7-9) is handled within the rule of not changing host code (§4.2) |

## 7. Technical constraints and design policy

1. **Only a kext is possible.** DriverKit has no family corresponding to `IOFramebuffer`. A third-party display driver is built as a kext that inherits `IOFramebuffer` from `IOGraphicsFamily`. `IOGraphicsFamily` (599) is currently loaded in the guest.
2. **Implement the transport layer ourselves (Q-07 finalized).** `AppleVirtIOTransport` is a private API without headers and may change with macOS updates. Use only the public API `IOPCIDevice`.
3. **Loading method** (added in v2.3: Metal bundle tests use SIP 0x203 only on test VMs, Q-18): Because SIP is enabled, an unsigned kext cannot be loaded with `kmutil load`. OpenCore injection can be used with SIP enabled. **Both development and installation use only OpenCore `Kernel > Add` injection (Q-01 finalized).** A reboot is needed for every test. SIP is not changed.
   - **Changed 2026-11-24 (v1.1)**: With T-04 confirmed, a framebuffer kext cannot be loaded by OC injection alone. Installation into `/Library/Extensions` (auxiliary kernel collection) with partial SIP relaxation (`CSR_ALLOW_UNTRUSTED_KEXTS` 0x1 + `CSR_ALLOW_UNAPPROVED_KEXTS` 0x200) is tested (Q-01).
4. **Build tools**: Whether Xcode 26.3 still has a kext project template was not confirmed. Check in Phase 0; if there is none, use a Makefile based on `xcrun clang -mkernel`. The target SDK is the installed `MacOSX26.2.sdk`, and the deployment target (`MACOSX_DEPLOYMENT_TARGET`) is 15.0.
5. **Debugging**: Source-level debugging with the QEMU gdbstub (`-s`) and the KDK for build 24H241. The user downloads the KDK from the Apple Developer site and installs it (sudo required).
6. **Screen update method**: virtio-vga stops VGA (BAR0) output once the virtio-gpu driver performs `SET_SCANOUT`. So a method that keeps using BAR0 cannot lift the resolution constraint (§2.6), and the guest RAM backing + periodic flush method is used.

## 8. Host (QEMU) requirements

This project does not modify the host configuration. The user sets up the following conditions.

### 8.1 Current host configuration (provided by the user 2026-11-23)

| Item          | Value                                                                               |
| ------------- | ----------------------------------------------------------------------------------- |
| QEMU          | 10.0.13                                                                             |
| `-device`     | `qemu-xhci,id=xhci`, `usb-kbd,bus=xhci.0`, `usb-tablet,bus-xhci.0` (see below), `usb-ehci,id=ehci`, `isa-applesmc`, `ich9-intel-hda`, `ich9-ahci`, `virtio-vga` |
| Display device | No `virtio-vga` properties specified → the defaults below are used as-is |
| Display backend | GTK (`-display gtk`). User report: changing to `-display gtk,gl=on` allows `virtio-vga-gl` to be used |

Interpretation:

- Because no properties are specified, the virtio-gpu defaults `xres=1280`, `yres=800` apply. **The guest's fixed 1280×800 resolution (§2.3) is caused by these defaults** (confirmed with the `help` output provided by the user).

#### 8.1.1 `virtio-vga` defaults relevant to the driver design (QEMU 10.0.13, `qemu-system-x86_64 -device virtio-vga,help`)

| Property         | Default         | Design impact                                                                               |
| ---------------- | --------------- | ------------------------------------------------------------------------------------------- |
| `xres` / `yres`  | 1280 / 800      | Preferred resolution reported by the device. Becomes the default mode of REQ-041            |
| `edid`           | on              | `VIRTIO_GPU_F_EDID` is offered. REQ-025 can be tested right away                            |
| `max_outputs`    | 1               | 1 scanout. Multiple monitors (REQ-046) cannot be tested without changing the host configuration |
| `max_hostmem`    | 268435456 (256 MiB) | Appears to be the upper limit of host-side resource memory (needs confirmation). The 128 MiB pool (REQ-036) and a 2560×1600 buffer (16 MiB) fit within it |
| `blob`           | off             | No blob resources. Consistent with REQ-027 (not negotiated)                                 |
| `disable-legacy` | auto            | Because it is in a PCIe slot, the legacy interface appears to be turned off. Only the modern transport is implemented (REQ-010–012) |
| `disable-modern` | off             | The modern interface can be used                                                             |
| `indirect_desc`  | on              | `VIRTIO_F_RING_INDIRECT_DESC` offered (REQ-016)                                             |
| `event_idx`      | on              | `VIRTIO_F_RING_EVENT_IDX` offered (REQ-016)                                                 |
| `packed`         | off             | No packed virtqueue. Only split virtqueues are implemented (REQ-013)                         |
| `vectors`        | 3               | 3 MSI-X vectors — can be assigned as 1 for config changes + 1 for controlq + 1 for cursorq (REQ-014) |
| `page-per-vq`    | off             | In the notify region, the address for each queue is calculated as `queue_notify_off × notify_off_multiplier` |
| `queue_reset`    | on              | `VIRTIO_F_RING_RESET` offered. Not used in this scope                                       |
| `ioeventfd`      | off             | Related to host performance. No effect on guest driver behavior                              |

#### 8.1.2 Assessment of `virtio-vga-gl` (`-display gtk,gl=on`)

- `virtio-vga-gl` is the device with the virgl 3D renderer enabled on the host side. For the guest to use 3D, there must be a **3D driver in the guest that produces virgl commands**. On Linux, Mesa (the virgl Gallium driver) plays that role, but macOS has no such driver. macOS apps use Metal, so a new Metal driver (private `IOGPUFamily` and Metal driver bundle interfaces) would have to be built and translate to virgl/Venus commands. The feasibility and size of this work were not confirmed, and it goes far beyond the scope of this 2D driver.
- Therefore **even after switching to `virtio-vga-gl`, this driver alone does not create a Metal device in the guest, and the Sequoia wallpaper problem (§2.5.2) remains.**
- Host `gl=on` uses the GPU for host display output, so it may help host-side display performance (not measured).
- The primary development and test device is the currently used `virtio-vga`, and `virtio-vga-gl` is kept as a compatibility test target (REQ-007) (Q-13 finalized).
- The current `virtio-vga` is a device without 3D, so it satisfies HST-001.
- The GTK backend notifies QEMU of the new display size when the window size changes. Whether this is delivered to the guest as `VIRTIO_GPU_EVENT_DISPLAY` is checked in Phases 1–3 (REQ-026, REQ-043).
- `usb-tablet,bus-xhci.0` in the provided list appears to be a typo for `bus=xhci.0`. It may be a typo made while copying it, and it is unrelated to this project.
- No host changes are needed right now for driver development. HST-002 (preferred resolution) and HST-005 (gdbstub) are added by the user when needed in the relevant Phase.


#### 8.1.3 Power and lock behavior (user answer on 2026-11-23, plus `pmset -g` and `sysadminctl -screenLock status`)

| Item                 | Value                                                                    |
| -------------------- | ------------------------------------------------------------------------ |
| System sleep         | User answer: not used. However, the `pmset` `sleep` value is 1 (minute) (R-09) |
| Display sleep        | `displaysleep 10` (10 minutes)                                           |
| Screen lock          | `screenLock delay is immediate` — locks immediately when the display turns off |
| User report          | Switches to the login screen after some time                             |

Interpretation: "login screen after some time" appears to be the behavior where the lock is applied immediately after display sleep (10 minutes). Therefore the driver must handle **display sleep/wake and the transition to the lock screen (REQ-053, AC-09)**, not system sleep (REQ-054, excluded).
### 8.2 Host conditions

| ID      | Requirement                                                                                       |
| ------- | ------------------------------------------------------------------------------------------------- |
| HST-001 | The primary test device is `-device virtio-vga`. `virtio-vga-gl` (requires `-display gtk,gl=on`) is used only for the REQ-007 compatibility test. It is also used for Venus tests (HST-007, v1.5) |
| HST-002 | `edid` defaults to on (confirmed). To change the preferred resolution, specify `xres=` and `yres=`. Example: `-device virtio-vga,xres=1920,yres=1080`. Before the driver is complete, you can test whether this setting alone changes the GOP resolution (§2.6, BAR0 8 MiB limit) |
| HST-003 | `max_outputs=N` only when testing multiple monitors                                               |
| HST-004 | Dynamic resolution (REQ-043) can be tested only with a display backend that sends window resize events. The current GTK backend is considered to meet this condition; actual event delivery is checked in Phase 3 |
| HST-005 | gdbstub (`-s` or `-gdb tcp::1234`) must be available for debugging                                |
| HST-006 | Create a guest disk snapshot before installing the driver (qcow2 `snapshot` or a file copy)       |
| HST-007 | Venus tests need `virtio-vga-gl,venus=on,blob=on,hostmem=<size>` and the virgl render server. Tests use a copied or overlay disk |

## 9. Verification and acceptance criteria

### 9.1 Acceptance criteria

| ID     | Criterion                                                                                        | Related requirements |
| ------ | ------------------------------------------------------------------------------------------------ | ----------------- |
| AC-01  | In `ioreg -c IOFramebuffer`, this driver's class is attached to the display device and there is no `IONDRVFramebuffer` | REQ-001, 002 |
| AC-02  | The VRAM in `system_profiler SPDisplaysDataType` is shown as the REQ-060 value                    | REQ-060, 061      |
| AC-03  | The REQ-040 mode list appears in System Settings > Displays, and switching to each mode actually changes the resolution (checked by screenshot size) | REQ-040, 042 |
| AC-04  | On the color check pattern (red, green, blue, white) screen, colors are not swapped               | REQ-022           |
| AC-05  | When the driver is disabled with a boot-arg, the system boots with the existing 1280×800 boot framebuffer | REQ-072, G-4 |
| AC-06  | Even when device initialization is forced to fail (debug option), booting continues and `IONDRVFramebuffer` remains | REQ-004, 005 |
| AC-07  | Compare and record before/after applying the driver: ① static photo wallpaper (Sonoma.heic) still displays correctly ② whether the Sequoia wallpaper is displayed (no fix expected, record only) ③ the 16 px border of solid-color wallpapers ④ menu bar and Dock transparency effects ⑤ the result of `MTLCopyAllDevices()` | G-5 |
| AC-08  | Pass the NFR-001 and NFR-002 tests and record the results                                         | NFR-001, 002      |
| AC-09  | Repeat display sleep → wake → lock screen → login 10 times with no screen corruption, black screen, or panic. The resolution is kept in every round | REQ-053, NFR-001 |
| AC-10 | With 3D off, the applicable items of AC-01 to 09 still pass | NFR-015 |
| AC-11 | After creating and destroying contexts and blobs 1000 times, resources return to their starting values | REQ-082, 083 |
| AC-12 | No panic and the screen is kept in kill, bad input and device reset tests | REQ-086, NFR-014 |
| AC-13 | `vulkaninfo` in the macOS guest reports a RADV Venus device, and compute and rendering results match the reference | REQ-087 |
| AC-14 | With `vvideo_metal` off, AC-10 and AC-13 still pass | NFR-018 |
| AC-15 | In an allowed test process `MTLCopyAllDevices()` returns one `Virtio GPU` device; processes that are not allowed and WindowServer have no Metal device | REQ-090 to 094 |
| AC-16 | The results of the reference compute kernel set (array add, matrix multiply, prefix sum, a kernel using threadgroup memory, and so on, fixed in the design document) match the CPU reference | REQ-095 to 100 |
| AC-17 | With unsupported metallibs, invalid metallibs and random input, pipeline creation ends with an error and neither the process nor the kernel crashes | REQ-101, NFR-019 |
| AC-18 | In test-process kill and device reset tests there is no panic, resources return to their starting values, and the 2D screen and other Vulkan processes keep working | REQ-102 |
| AC-19 | (v3.0 candidate, fixed after P14) With the WindowServer enabling condition on, login, desktop display, 100 mode switches and 3 sleep cycles work with no panic | REQ-110, 116, 117 |
| AC-20 | (v3.0 candidate) The Sequoia wallpaper is shown and the menu bar and Dock have transparency effects (AC-07 ② and ④ recorded again). (v4.4) The Sequoia wallpaper is shown, but the menu bar and Dock transparency effects need the display output path (display pipe), so they are recorded as not achievable within NFR-020 and left out of the M9 verdict (METAL-DESIGN §10.6) | REQ-110 to 113, G-5 |
| AC-21 | (v3.0 candidate) With the WindowServer enabling condition off, the system behaves as v0.10.0 (M7) (AC-14 to 18 pass again) | REQ-116, NFR-025 |
| AC-22 | (v3.0 candidate) A Metal error or device reset while WindowServer uses the device causes no panic, and the screen recovers or can be regained through the REQ-117 path | REQ-102, 117 |

### 9.2 Records

- Keep the `scripts/collect-env.sh` output from before and after applying the driver, by date.
- Keep screen check results as screenshots and behavior recordings. Recordings include subtitles describing the current action.
- This project has no web UI, so it is not a Playwright E2E target. Instead, operations in System Settings > Displays are recorded with `screencapture -v` and subtitles are added (Q-09 finalized). Recording intervals follow the global rules: 1.5 seconds between screen transitions, 0.3–0.5 seconds between value inputs on the same screen.

## 10. Assumptions, constraints, risks

### 10.1 Assumptions

- A-1: The guest boots with OpenCore, and the user can edit `config.plist` and `Kexts/` on the EFI partition.
- A-2: The host QEMU is 10.0.13, and it was confirmed that the `edid` default is on. Support for `VIRTIO_GPU_EVENT_DISPLAY` does not appear in the `help` output and was not confirmed. It is confirmed in Phase 1 from the feature bits and config values read by the guest.
- A-3: Development and testing are done inside this VM, and if a problem occurs, it can be recovered from a disk snapshot on the host.

### 10.2 Risks

| ID   | Risk                                                                                   | Impact | Response                                                             |
| ---- | -------------------------------------------------------------------------------------- | ---- | -------------------------------------------------------------------- |
| R-01 | A kext defect causes a panic during boot → the VM cannot boot                          | High | REQ-072 boot-arg, separate OC boot entry, HST-006 snapshot           |
| R-02 | Conflict because `AppleVirtIOPCITransport` has already initialized and occupies the same device | High | Checked as the first task of Phase 1 (REQ-003)                 |
| R-03 | Extension-type wallpapers such as Sequoia and transparency/blur effects need Metal and are not solved by a 2D driver (absence of Metal confirmed in §2.5.2) | High | Inform the user that it is out of scope. Work around with a static image wallpaper. Metal support is out of scope; separate investigation after 2D is complete (Q-12 finalized). **v2.0**: Metal proceeds as §5.10; WindowServer compositing is a stage after M7 **v3.0**: M8 investigates the WindowServer path (REQ-115) |
| R-04 | High CPU usage or screen tearing due to periodic flushing                              | Medium | REQ-033 change detection, period tuning, NFR-004 measurement       |
| R-05 | macOS updates change `IOGraphicsFamily` behavior or reduce support                     | Medium | Test on a fixed target build, snapshot before updates              |
| R-06 | WindowServer does not move from the boot framebuffer to the new driver (probe order/category problem) | High | Early in Phase 2, first check replacement with a minimal driver (REQ-002) |
| R-07 | A KDK matching build 24H241 cannot be obtained                                         | Low | Use a KDK for a nearby build, or log-based debugging                  |
| R-08 | The `system_profiler` VRAM display depends on private properties other than `IOFBMemorySize` | Low | Investigate under REQ-061; if not possible, adjust the acceptance criterion to be based on `IOFBMemorySize` (approval required) |
| R-09 | The `pmset` system sleep value is set to `sleep 1` (1 minute). The system may not have actually slept so far because of sleep-prevention requests from other processes. The user said sleep is not used, so if it actually sleeps, it falls into the excluded scope of REQ-054 | Medium | Recommend that the user turn off sleep with `sudo pmset -a sleep 0` (run by the user). The driver only responds to sleep requests without panicking |
| R-10 | OVMF or macOS does not boot with the hostmem BAR | High | Copied disk, start with a small window, revert only the host option |
| R-11 | The user client and command forwarding enlarge the kernel and host attack surface | High | Off by default, access limits, input validation, random input tests |
| R-12 | Changing the command layer breaks the stabilized 2D path | High | Separate branch; test the slot conversion alone before 3D |
| R-13 | Low performance from the 10 ms fence check | Medium | The user decides on a QEMU version change after measurement |
| R-14 | A kernel-stage cause of shutdown hangs may remain | Medium | Repeated shutdown test, serial log |
| R-15 | License dispute because Venera headers were read | Medium | Record sources, do not read the source, check before distribution. (v4.10) No binary release before an expert check (WI-26.009). (v4.29) Unchanged after the review (WI-30.013) |
| R-16 | The private interface between Metal.framework and driver bundles cannot be found, or the structure found is too large to reach M7 | High | Keep P9 as an investigation stage; at its end the user decides whether to continue (M6). Also study implementing the `MTLDevice` protocol directly instead of subclassing |
| R-17 | An unsigned bundle does not load because of hardened runtime and library validation, so SIP and AMFI must be relaxed further | High | Measure in WI-9.003. Further-relaxed settings only on the test VM (overlay); user decision before adding them to the default install (Q-18) **Materialized (WI-9.003)**: SIP 0x203 is needed; AMFI is not. The bundle loads into every GUI process regardless of library validation (MA-16) |
| R-18 | As soon as a Metal device exists, WindowServer and Core Animation use it and the desktop breaks | High | Show the device only to allowed processes (REQ-094, Q-19), `vvideo_metal` off by default, test only on an overlay. **v3.0**: from M8 the device is shown to WindowServer on purpose, which leads to R-26 |
| R-19 | Public LLVM cannot read Apple AIR bitcode (bitcode version, Apple-specific extensions) | High | Check first in WI-9.005 with metallibs built by `metal` from Xcode 26.3; if it fails, write an own bitcode reader (Q-20) |
| R-20 | Private interfaces change with every macOS update | Medium | Pin the target build (NFR-022); do not create a device on other builds |
| R-21 | Legal scope of reverse engineering (macOS license, interoperability exceptions) | Medium | Limit analysis to interfaces and record the methods (NFR-020). The user judges |
| R-22 | The Metal bundle loads into every Metal-using process, so a defect spreads across the system | High | Same as R-18. Unless on the target build and in an allowed process, the bundle does nothing and returns at once |
| R-23 | Long compute jobs fail because of the 2-second host GPU limit (T-15) | Medium | Document as a known limitation; keep test kernels short |
| R-24 | (v3.0) WindowServer handles GPU memory, IOSurface and display output directly through kernel user client types 0 and 4, so a private protocol (MU-14) must be implemented in the kernel. K2 (the kernel refuses every user client) may not be enough | High | Investigate in P14 and state the size of the kernel work in the M8 decision material (Q-23) |
| R-25 | (v3.0) WindowServer and QuartzCore require `MTLIOAccel*` base classes or device SPI (textures, heaps, IOSurface textures, shared events and so on) that a bundle built from public-protocol objects (K2) cannot handle | High | Observe the methods WindowServer calls in P14 and record them in the decision material. If it cannot be handled, the user decides at M8 whether to stop |
| R-26 | (v3.0) A bundle defect in WindowServer makes the login screen and desktop unusable | High | Separate enabling condition (REQ-116), test VMs only and the recovery path checked beforehand (NFR-025, REQ-117) |
| R-27 | (v3.0) Every composited frame includes Venus round trips and the 10 ms QEMU completion check, so the screen is slow | Medium | Measure with NFR-026, then set the target and the response at the M8 decision (QEMU version and settings are the user's decision, R-13) |
| R-28 | (v4.16) With four supported builds every build needs a test VM and regressions, and a fix for one build can break another | Medium | Use the development VM (`24H241`) regressions as the baseline and the regression set and install tests on the others. One set of products with run-time decisions, a per-build result table (WI-28.010) |
| R-29 | (v4.20) Testing the switch on a build outside the list blocks login or the screen on the test VM | Medium | Test only with a debug bundle and a test marker; make a host disk copy and check the SSH recovery path first (P29 §3) |
| R-30 | (v4.25) Moving the host to a newer QEMU changes display, Venus or boot behavior and breaks VMs that worked | Medium | Run it side by side without changing system packages, compare, then the user decides (Q-36). Keep working on 10.0.13 |
| R-31 | (v4.31) Compositing experiments on 26 or a transparency prototype block login on a test VM or end the session | Medium | Experiment only with `-snapshot`, the debug bundle and the test marker, the host recovery script, real images unchanged |

## 11. Phase candidates

| Phase | Name                     | Main content                                                              | Related REQ               |
| ----- | ------------------------ | ------------------------------------------------------------------------- | ------------------------- |
| P0    | Development environment  | Finalize the build system, build and load an empty kext, OC injection and rollback procedures, KDK·gdbstub debugging | REQ-006, 070~072, 075     |
| P1    | virtio transport layer   | AppleVirtIO conflict check, capability parsing, initialization, virtqueue, interrupts | REQ-003, 010~018          |
| P2    | 2D single-mode output    | display info, resource·backing·scanout·flush, IOFramebuffer fixed mode, replacement check | REQ-001, 002, 004, 005, 007, 020~024, 027, 030~032, 034, 035 |
| P3    | Modes and VRAM           | Mode list, mode switching, EDID, display events, VRAM reporting           | REQ-025, 026, 036, 040~045, 060~064 |
| P4    | Cursor, power, optimization | Hardware cursor, gamma, sleep, change-detection flush                  | REQ-033, 050~054          |
| P5    | Stabilization and documentation | NFR tests, wallpaper comparison (AC-07), install document cleanup, tools | REQ-074, all NFRs      |
| P6    | Extensions (optional)    | Multiple monitors, automatic switching on dynamic resize                  | REQ-043, 046              |
| P7    | Venus kernel transport (optional) | Command slots, shared memory, contexts, blobs, fences, user client | REQ-080 to 086, 088, NFR-014 to 017 |
| P8    | Guest Vulkan (optional)  | Mesa Venus macOS build, renderer backend, tests                           | REQ-087, NFR-016          |
| P9    | Metal investigation and design (v2.0) | Device discovery, bundle load conditions, kernel interface, AIR format; design and go/no-go decision | REQ-091, 092, 098, NFR-020 to 022 |
| P10   | Kernel Metal support     | Publish the `IOAccelerator` service, kernel interface, regression tests  | REQ-090 to 092, 102, NFR-018 |
| P11   | Metal bundle basics      | Bundle skeleton, device, buffers, command queue, blit, compute encoder    | REQ-093 to 099, 102, 103  |
| P12   | AIR→SPIR-V converter     | metallib parser, AIR reading, compute subset conversion, validation       | REQ-100, 101, NFR-019, 021, 024 |
| P13   | Metal compute integration tests | Reference kernels, random input, kill and reset, documentation   | AC-14 to 18, NFR-023      |
| P14   | WindowServer investigation and design (v3.0) | Observe the Metal features and SPI WindowServer and QuartzCore use, user client type 0 and 4 protocol, IOSurface and display output connection, recovery path, design and go/no-go decision (M8) | REQ-115 to 117, 119, NFR-025 and 026, R-24 to 27 |
| P15   | WindowServer compositing stage 1: first frame (v3.5) | Command buffer SPI, samplers and depth-stencil, textures and IOSurface textures, converter vertex, fragment, texture and math, render pipelines and encoders, first-frame observation and display output path (M9a) | REQ-111, 112, 118, 119 |
| P16   | WindowServer compositing stage 2: converter work and retest (v3.6) | Conversion-failure diagnostic and run-time shader collection, structured control flow and `switch`, small gaps (16-bit arguments, bool conversion, integer math and textures, point size), WindowServer retest (M9b) | REQ-111, 118, NFR-019 and 025 |
| P17   | WindowServer compositing stage 3: converter function calls and retest (v3.7) | Inlining internal function calls, by-reference local variables (`alloca`), WindowServer retest (M9c) | REQ-111, 118 |
| P18   | WindowServer compositing stage 4: conversion guard and retest (v3.8) | Conversion guard on CPU time, WindowServer retest and display output path observation (M9d) | REQ-110, 111, 101, NFR-019 and 025 |
| P19   | WindowServer compositing stage 5: defect fixes and trail investigation (v3.9) | 3D textures, topology class Unspecified, WindowServer retest (Dock, modal), investigating trails and stutter (M9e) | REQ-110, 111, 112, NFR-025 |
| P20   | WindowServer compositing stage 6: stale IOSurface uploads and NoCopy buffers (v4.0) | Preventing stale IOSurface uploads, investigating and emulating `newBufferWithBytesNoCopy`, WindowServer retest (materials, modal, trails, M9f) | REQ-110, 111, 112, NFR-025 |
| P21   | WindowServer compositing stage 7: rendering result defects (v4.1) | Render state records (debug), allowed-app reproduction, fixing the defects found, WindowServer retest (M9g) | REQ-110, 111, 112, NFR-025 |
| P22   | WindowServer compositing stage 8: material path (v4.2) | Allowed-app reproduction and fixes of the material (blur, transparency) path, 1D array textures, WindowServer retest (M9h) | REQ-110, 111, 112, NFR-025 |
| P23   | WindowServer compositing stage 9: display output path investigation (v4.3) | Why screen compositing does not come to our Metal device after login (accelerator types 0 and 4, surface swap), implementation scope and effort, stability preview (M9i) | REQ-110, 113, 116, NFR-025 |
| P24   | WindowServer compositing wrap-up: stability and defect cleanup (v4.4) | Staging mapping failure and blob growth in large HiDPI modes, 1:1 modes disappearing from the mode list, stability tests (AC-19, 21, 22), performance measurements, M9 verdict and material for distribution and real-use decisions (Q-06, Q-27) | REQ-110, 116, 117, NFR-025, AC-19, 21, 22 |
| P25   | Wrap-up: settings pane, recovery script, release (v4.5, v4.6) | Switch script, System Settings pane (state, switch, explanation, how to revert), host SSH recovery script, display name of the window size agent, package and user documents, `main` merge and `v0.11.0` | REQ-116, 117, 121, 122, 123, NFR-025 |
| P26   | Deferred items: boot logo, performance, shaders, binary release (v4.8) | The boot logo defect when booting with the switch on, performance measurement that can be turned on in release and command buffer gap and copy improvements, shader features that are actually used (framebuffer fetch etc.), R-15 and R-21 decision material and a distribution bundle, `v0.12.0` | REQ-110, 111, 118, 124, NFR-019, 025, 026 |
| P27   | Compute usability, tool polish, shader resumption, new macOS build survey (v4.11) | Converting atomics and SIMD-group functions, allowing apps opened from Finder, tools on a boot with the driver off, the first-scanout blink, remaining shader features such as framebuffer fetch, new build comparison and support decision, `v0.13.0` | REQ-035, 111, 118, 120, 125, 126, 127, NFR-019, 022 |
| P28   | Supported build expansion and install and screen defect fixes (v4.16) | One build with deployment target 13.0, kext and bundle support on four builds (13, 14, 15, 26), converter AIR forms (v28, 13 and 14), the boot screen hold end condition, the pkg install on a new VM, unsubmitted command buffers with the switch on, per-build regressions, `v0.14.0` | REQ-035, 124, 128, 129, NFR-008, 022, 025, 026 |
| P29   | Wider switch, mapping failures and performance, allowed-app compatibility, remaining defects (v4.20) | Per-build switch-on tests and allowed builds (13, 14, 26), mapping failure measurement and fixes, screen processing time, `supportsFamily:`, reflection, non-uniform threadgroups, validation layer, the disappearing 1:1 mode, the 13/14 default device, 26 S3, a script for adding builds, `v0.15.0` | REQ-130, 131, 132, 133, NFR-019, 022, 025, 026 |
| P30   | More Metal features for apps, shutdown hang, GPU job latency, installation and maintenance (v4.25) | Restart hang rate and configuration comparison, QEMU 11 comparison, polling on 13 and 14 and bundle waits, BC textures, cube arrays, texture buffers, MSAA, occlusion queries, parallel render encoder, argument buffers, uninstall and settings pane check, new macOS builds, distribution review, `v0.16.0` | REQ-134, 135, 136, 137, NFR-004, 008, 019, 022, 025, 026 |
| P31   | Allowing WindowServer compositing on 26 (v4.31) | Reproduction rate, comparing the compositing paths on 15 and 26, driver-side mitigation, decision (Q-40), 0.16.1 | REQ-138 |
| P32   | More Metal features for apps (v4.31) | Usage survey (Q-41), counters, indirect command buffers, function tables, texture formats, render extensions, 0.16.2 | REQ-139 |
| P33   | Transparency effects revisited (v4.31) | Search for new evidence, decision (Q-42), prototype only if there is a basis, 0.30.0 | REQ-140 |

Future direction (TODO, not a current phase, user instruction 2026-12-15): new macOS build maintenance (checking builds after 26.7.4 and macOS 27, reviewing binary distribution again after the R-15 check) and support for QEMU 11 or later (reopen Q-36 when the distribution package that virt-manager uses reaches 11 or later). See "Future direction" in PROJECT-PLAN.


## 12. Open Questions

Answer format example: `Q-01: A`, `Q-03: recommended` (`Q-03: 권장안`). Per the user instruction on 2026-11-23 ("Use the recommendations"), the multiple-choice questions were finalized with the recommended options. Items whose **Status** column is "Final" have been decided. Q-04·Q-08 are information requests rather than choices, so they remain open.

| ID   | Status | Question                                                                                 | Options                                                                                        | Recommendation |
| ---- | ---- | ---------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------- | ------ |
| Q-01 | Final | How should the kext be loaded during development?                                       | A) OpenCore injection only (SIP kept, reboot every time) B) partial SIP relaxation + `kmutil load` (fast, weaker security) C) A by default, B only when needed | A. A reboot is needed, but SIP is kept and on failure the kext can be disabled immediately in OC. Also need to check whether Lilu/WhateverGreen are injected by OC | **Changed (2026-11-24, v1.1)**: it was confirmed that an IOFramebuffer subclass cannot be loaded by OC injection (T-04), so auxiliary kernel collection installation + partial SIP relaxation (0x201) is tested. Final decision depends on the test results | **Final (v1.2)**: 0.0.21 test succeeded |
| Q-02 | Final | What maximum resolution should be supported?                                            | A) 1920×1200 B) 2560×1600 C) 3840×2160                                                         | B. About 16 MiB per buffer, so the memory burden is small, and HiDPI 1280×800 can be supported |
| Q-03 | Final | What is the default size of the framebuffer memory pool (= reported VRAM)?              | A) current mode size only B) 64 MiB C) 128 MiB D) 256 MiB                                       | C. Two buffers of the maximum mode + headroom. 128 MiB wired out of 32 GiB of memory is a small burden |
| Q-04 | Final | Host launch information: device options in the OSX-KVM launch script, QEMU version, display backend (GTK/SPICE/VNC), whether VM sleep is used | Share the launch script contents | Received: QEMU 10.0.13, `-device` list (§8.1), `virtio-vga` defaults (§8.1.1), GTK backend (§8.1.2), sleep not used and login screen after some time (§8.1.3) |
| Q-05 | Final | Should macOS 14 and earlier also be supported?                                          | A) 15 only B) 14 and 15 C) 13 and later                                                         | A. The current VM is 15 and there is one test environment. Extend when needed **Changed (v4.15, 2026-12-10 user decision in WI-27.010): C. 13 and later, the four builds 13, 14, 15 and 26. Implemented in P28** |
| Q-06 | Final | What is the distribution scope?                                                          | A) personal use B) public on GitHub (build artifacts, unsigned, assumes OC injection) C) public with Apple kext signing | Start with A, consider B after stabilization. C requires an Apple kext signing certificate. (v4.5) Still A after the M9 verdict; making the GitHub repository public to be considered later. (v4.7) 2026-12-08 source made public in the public repository; the GitHub release has notes only (no binaries). (v4.10) 2026-12-09 binary release judgment (WI-26.009): keep source only, no binaries attached to releases |
| Q-07 | Final | Implement the virtio transport layer ourselves, or attach to Apple `AppleVirtIOTransport`? | A) own implementation (public API only) B) use Apple private API                              | A. The private API has no headers and may break with updates |
| Q-08 | Answered | What exactly does "the wallpaper and so on are not displayed correctly" look like? | black background / does not change / no blur·transparency effects / corruption, etc. | Answered with the user capture and report. A photo was set but a solid color is shown, a 16 px border when a solid color is shown, opaque menu bar and Dock (§2.5) |
| Q-09 | Final | Verification recording method                                                            | A) record System Settings operations with `screencapture -v` + subtitles B) screenshots only   | A. Apply the global rule (screenshots, video, subtitles) in a way suited to a driver project |
| Q-10 | Final | License                                                                                  | A) MIT B) BSD-2-Clause C) Apache-2.0 D) undecided (private)                                     | Finalized as A (MIT). The recommendation was "A or B", so A, which comes first in the option order, was chosen. No GPL code is used, so a permissive license can be used |
| Q-11 | Answered | Does the same symptom occur with a photo wallpaper? | A) briefly switch to a photo wallpaper and capture B) use only the solid-color baseline | Tested with A. A static photo (Sonoma.heic) is fine; the wallpaper the user chose was Sequoia (Metal extension type), replaced with Cyan (§2.5.2) |
| Q-12 | Final | Should Metal acceleration be added to the goals for the Sequoia wallpaper and transparency effects? | A) keep it out of this scope (2D driver first) B) investigate feasibility as a separate project after 2D is complete C) consider methods outside the driver, such as host GPU passthrough D) develop a Metal driver on top of `virtio-vga-gl` + virgl | **Final: A + B.** D would require building a new Metal driver because there is no virgl 3D driver for macOS (§8.1.2), and with private interfaces, even its feasibility is uncertain. Added 2026-11-30: following the study in B, Venus transport and guest Vulkan proceed (Q-14). Metal is decided again after M5. **Changed (v2.0, user decision 2026-12-04): D.** Build an own Metal driver on top of Venus (virtio-vga-gl). Source policy: independent analysis, keep MIT; own shader converter; first goal is exposing a Metal device and compute (§5.10) |
| Q-13 | Final | What should be the primary development and test device? | A) `virtio-vga` primary, `virtio-vga-gl` for compatibility testing (REQ-007) B) `virtio-vga-gl` primary C) `virtio-vga` only | **Final: A.** Development can proceed with the current VM configuration as-is, and the 2D driver does not use the 3D features of the gl variant |
| Q-14 | Final | Bring Venus/Vulkan into scope as an optional feature? | A) Approve VENUS-REQUIREMENT-CHANGES §1 to 3 B) Kernel transport (M4) only C) Hold | Final 2026-11-30 (user approval: "approve the recommended options" (권장안 승인)): A, stopping depending on the WI-7.001 result |
| Q-15 | Final | Who may access it from user space? | A) root or the console user B) root only C) all users | Final 2026-11-30 (user approval: "approve the recommended options" (권장안 승인)): A. Ordinary Vulkan programs work and the range is narrow |
| Q-16 | Final | Where do the Mesa patches go? | A) A separate folder in this repository (MIT patches only) B) A separate repository | Final 2026-11-30 (user approval: "approve the recommended options" (권장안 승인)): A |
| Q-18 | Final | What if security settings must be relaxed further to load an unsigned Metal bundle? | A) Decide after the WI-9.003 measurements; keep SIP 0x201 until then and test further relaxation only on an overlay B) Proceed now assuming AMFI is disabled (`amfi_get_out_of_my_way=1`) C) Stop Metal if relaxation is needed | A. First confirm whether it is needed. Disabling AMFI turns off all code-signing checks, so it needs a separate decision before going into the default install **Final (2026-12-04, user instruction "confirm with the recommendations"): A.** SIP 0x201 stays until WI-9.003; if further relaxation is needed, it is asked again with those results **Final (2026-12-04, user decision from the WI-9.003 results, "0x203 only on test VMs")**: the Metal bundle can only live in `/Library/GPUBundles`, and official staging accepts only Apple and NVIDIA signatures (METAL-ANALYSIS MA-11 and 15), so turning off SIP filesystem protection (0x203) is required. Disabling AMFI is not needed (MA-16). Until M7, Metal tests use 0x203 only on test VMs (overlay or separate disk); the original development VM and the default install (pkg) keep 0x201. The distribution policy is decided again after the M7 results |
| Q-19 | Final | In M7, which processes see the Metal device? | A) Allowed processes only (environment variable or similar; the method is decided in P9) B) All processes | A. If every process sees it, WindowServer uses the device at once, and in M7, which has no render features, the screen can break (R-18) **Final (2026-12-04, user instruction "confirm with the recommendations"): A.** The restriction method is decided in WI-9.003 Method (WI-9.003, MA-18): check the environment variable `VVMETAL_ENABLE=1` in the entry class's `+allocWithZone:`. Refusing in `-initWithAcceleratorPort:` crashes in `-[_MTLDevice dealloc]` and makes login impossible (MA-17) |
| Q-20 | Final | What reads AIR bitcode? | A) Read with the LLVM libraries (Apache-2.0 with LLVM exception); SPIR-V generation is own code B) Write the bitcode reader too C) Consider SPIRV-LLVM-Translator (Apache-2.0 with LLVM exception) | A. Implementing the bitcode format is large. Whether public LLVM can read Apple AIR is checked first in WI-9.005; if not, switch to B **Final (2026-12-04, user instruction "confirm with the recommendations"): A.** If WI-9.005 shows it cannot read AIR, switching to B is proposed again |
| Q-21 | Final | Names, version, repository? | A) Keep the VirtioVGA kext and bundle ids (`local.virtiovga.*`); Metal bundle `local.virtiovga.metal`; version from 0.10.0; the user creates the new GitHub repository `OSX-VirtioMETAL` B) Rename the kext as well | A. It is the same driver for the same device, so it cannot be installed alongside VirtioVGA anyway, and renaming would change all install and rollback documents and boot-args **Final (2026-12-04, user instruction "confirm with the recommendations"): A.** The user created the repository `good-ghost/OSX-VirtioMETAL` and the first push is done. The version is raised to 0.10.0 in the first WI that changes the kext |
| Q-17 | Final | Test disk? | A) qcow2 overlay B) Full copy C) Original | Final 2026-11-30 (user approval: "approve the recommended options" (권장안 승인)): A. It preserves the original and uses little space. The original VM must not be started while the overlay is in use, so choose B if the original stays in use |
| Q-22 | Final | (v3.0) What should the enabling condition for showing the device to WindowServer be? | A) An added boot-arg (for example `vvideo_metal_ws=1`), announced by the kernel as a service property and read by the bundle B) A settings file the bundle reads (for example in `/Library/Application Support/VirtioMetal`) C) A launchd environment variable for WindowServer | A. It changes only by rebooting so the state is clear, and when login fails it can be turned off by editing boot-args over SSH (REQ-117). (v3.2 correction: WI-14.001 confirmed that the original "edit boot-args at the OpenCore boot picker" is not possible with this configuration; `config.plist` values are rewritten into NVRAM at every boot) C requires changing system launchd settings **Final (2026-12-05, user instruction "confirm with the recommendations" (권장안으로 확정)): A.** |
| Q-23 | Final | (v3.0) If P14 shows that kernel user client types 0 and 4 must be implemented? | A) Record the findings and size in the decision material and let the user decide at M8 B) No kernel work (keep K2); stop the WindowServer goal if it is needed | A. Deciding now, without knowing what types 0 and 4 do, would have no basis **Final (2026-12-05, user instruction "confirm with the recommendations" (권장안으로 확정)): A.** **M8 decision (2026-12-05, WI-14.007, user decision "as proposed" (제안대로)): kernel work allowed.** Type 0 accelerated surfaces (public header basis) and the Venus transport on the accelerator service are done; type 4 and the display pipe only once there is a basis (MA-54, 55) |
| Q-24 | Final | (v3.0) Performance target for WindowServer compositing? | A) M8 only measures; the target is set at the M8 decision B) Set a target now (for example 60 fps at 1920×1080) | A. A realistic target cannot be set before measuring GPU round trips per frame and the effect of the 10 ms completion check **Final (2026-12-05, user instruction "confirm with the recommendations" (권장안으로 확정)): A.** **M8 decision (2026-12-05): no target; decided again after the judgment experiment (WI-14.008).** Not measurable because no device was created (MA-53) |
| Q-25 | Final | (v3.0) Compute usability items (atomics, SIMD groups, allowing apps opened from Finder, a bundle distribution package)? | A) Only what WindowServer needs in M8 and M9, the rest later B) Include them in M8 | A. It keeps M8 on the goal the user chose (WindowServer), and the overlapping converter work (math functions, `half`) comes with REQ-118 **Final (2026-12-05, user instruction "confirm with the recommendations" (권장안으로 확정)): A.** |
| Q-26 | Final | (v3.0) Target OS build? | A) Keep macOS 15.8.3 `24H241` (NFR-022) B) Move to a newer build | A. M7's private-interface checks are based on this build; moving builds would require rechecking the M7 results **Final (2026-12-05, user instruction "confirm with the recommendations" (권장안으로 확정)): A.** |
| Q-27 | Final | (v3.5) Real use of WindowServer compositing needs AMFI off (`amfi_get_out_of_my_way=1`, code signature checks off system-wide) (METAL-ANALYSIS MA-53). Accept this as a real-use setting? | A) Test VMs only; decide real use after the M9 results B) Accept on real-use VMs too (risks stated in the documents) C) Do not accept (WindowServer compositing for tests only) | A. It is not yet known whether it works at all, so there is no basis to decide the real-use risk. Decide before the release decision (Q-06). (v3.6) Kept A at M9a; revisit after M9b. (v3.7) Kept A at M9b too; revisit after the first screen and performance. (v3.8) Kept A at M9c too. (v3.9) Kept A at M9d (first screen) too; revisit after fixing the defects and measuring performance. (v4.0) Kept A at M9e too; revisit after fixing the material and modal defects and the trails and measuring performance. (v4.1) Kept A at M9f too; revisit after fixing the material, text and modal defects and measuring performance. (v4.2) Kept A at M9g too; revisit after the material defects and stability tests. (v4.3) Kept A at M9h too; revisit after the display output path decision and stability tests. (v4.4) Kept A at M9i too; revisit after the P24 stability tests. (v4.5) **Final C**: real use defaults to M7. Switching on and off through the settings pane (REQ-121), and the host recovery script (REQ-122) when something goes wrong |
| Q-28 | Final | (v4.11) How should apps opened from Finder be allowed the Metal device? | A) A root-owned allow list file (bundle IDs or executable paths) B) `launchctl setenv VVMETAL_ENABLE 1` (every app in the login session) C) Per-app Info.plist or launch arguments | A. Only chosen apps are allowed, the permission check keeps regular users from widening the scope, and deleting the file restores the old behaviour at once. B spreads to every app and enlarges R-22. Confirmed when WI-27.004 starts **Confirmed (2026-12-10, user choice): A.** Management script `metal-apps.sh` |
| Q-29 | Final | (v4.11) Which macOS build should be surveyed? | A) The latest macOS 15.x (Sequoia) build B) macOS 26 (Tahoe, the last Intel release) C) Both | A. The same major version likely changed less, and a test VM is easy to make. C needs two VMs and more effort. Confirmed when WI-27.009 starts (the user prepares the VM) **Confirmed (2026-12-10, user decision "verify on the Ventura, Sonoma, Tahoe and Sequoia images in turn" (Ventura, Sonoma, Tahoe, Sequoia의 이미지에서 차례대로 검증)): A and B plus 13 and 14.** Results in METAL-ANALYSIS MA-114, the support decision in WI-27.010 |
| Q-30 | Final | (v4.16) On which builds should the WindowServer compositing switch be allowed? | A) `24H241` only, as now B) All four supported builds C) Only builds that pass a per-build switch-on test | C. The switch turns off AMFI and affects the whole screen, so open it only on tested builds. Before the test it is the same as A. Confirmed when WI-28.007 starts | **Confirmed (2026-12-11, WI-28.007, user choice): C.** For now only `24H241` is allow **Added (2026-12-13, WI-29.004, user decision): `22H730` and `23J631`** |
| Q-31 | Final | (v4.16) If the 13/14 pre-check (WI-28.004) finds a major obstacle (toolchain does not build, kext does not load, no device)? | A) Leave that build out of this phase and record it B) Add the workaround as a new WI and continue C) Support only the 2D driver on that build | A. It keeps the phase from growing with workarounds of unknown size. If the obstacle is only in Metal, C may fit. Confirmed when an obstacle appears **Confirmed (2026-12-11, user choice "continue: MSI-X investigation + polling fallback" (계속: MSI-X 조사 + 폴링 대체), WI-28.004): 13 and 14 stay targets; the kext MSI-X registration failure is investigated in WI-28.006 with a cap of 1 man-day and replaced by polling if not solved (MA-120)** |
| Q-32 | Final | (v4.20) If the switch-on test (WI-29.002, 003) finds a major defect with no clear effort on some build (no login, extra SPI required on 26, etc.)? | A) Do not open that build; record the result and candidate causes B) Add a fix WI and continue C) Do not open it even as an experiment; make it a candidate for the next phase | A. It does not hold up the other builds and leaves candidate causes for a later decision. **Settled as B on 2026-12-13** (user decision) |
| Q-33 | Final | (v4.20) How should mapping failures with the switch on be reduced? | A) Split large uploads into fixed-size pieces and adjust staging buffer size and cap (bundle only) B) Return unused blobs early (kernel and bundle) C) Increase the host `hostmem` (QEMU setting, a change to the user's VM) | A and B depending on the measurement (WI-29.005). C changes the user's setup, so only by user decision if the window share itself turns out to be the limit. Confirmed at the end of WI-29.005 **Settled (2026-12-13, user decision): D + A2.** D) raise the kernel window quota of the WindowServer context to 192 MiB (added after the measurement), A2) lease no staging buffer for uses without a copy (MA-131) |
| Q-34 | Final | (v4.20) Should the allowed-app compatibility tests use external public samples? | A) Only our test programs B) Also public samples whose license (MIT, BSD, Apache-2.0) and SHA256 are checked and approved by the user (not added to the repository) | B. Our programs alone cannot show every way regular apps pick a device and query features. Confirmed when WI-29.008 starts **Settled (2026-12-13, user decision): A.** Tested with `mtlcompat` and macOS frameworks (MA-134) |
| Q-35 | Decided | (v4.25) If a VM configuration without the shutdown and restart hang is found, what should be done? | A) Document how to change the configuration and apply it to user VMs after confirmation B) Documentation only C) Keep it as a known limitation | A. Every hang needs a forced reset, which is a real inconvenience and risks file damage. C if no configuration is found. Fixed at the end of WI-30.002 **Decided (2026-12-14, user decision): A.** Remove `isa-applesmc` from QEMU and use `VirtualSMC` only. Applied to the five test VMs (MA-146) |
| Q-36 | Decided | (v4.25) Should the host move to QEMU 11 or later? | A) If the comparison is good, recommend it and move the user host too B) Keep 10.0.13 and describe 11 as an option C) Support 10.0.13 only | A if WI-30.003 shows lower latency and no regressions, B if only part of it is better. It is a host change that affects every VM, so the user decides. Fixed at the end of WI-30.003 **Decided (2026-12-15, user decision): C.** QEMU 11 and backports packages are not used; the distribution QEMU that virt-manager uses (now Debian trixie 10.0.13) is the default. WI-30.003 cancelled |
| Q-37 | Decided | (v4.25) How should argument buffers be implemented? | A) Put device addresses and resource indices in the buffer and let the shader read them (Vulkan buffer device address, descriptor indexing) B) Expand the contents into pipeline bindings when encoding C) Leave them out this time | A. Apps that change the contents at run time also work. The guest device must have every needed feature, so it is fixed after checking in WI-30.005 **Decided (2026-12-15, the recommendation, as delegated by the user for the night): A.** All needed device features are present (MA-147) |
| Q-38 | Decided | (v4.25) Which new macOS builds should be added? | A) The latest builds of the supported versions (13, 14, 15, 26) B) 26 only C) None | A. Users who install security updates can keep using it. Each build needs testing, so it is fixed after seeing how many builds exist. Fixed at the start of WI-30.012 **Decided (2026-12-15, user decision): A.** The new builds are 15.8.4 `24H326` and 26.7.4 `25G429` (no new builds for 13 and 14). Both join the supported list, and WindowServer compositing is allowed only on 15.8.4 (the MA-142 crash remains on 26.7.4, MA-151) |
| Q-39 | Decided | (v4.25) Should binaries be distributed (WI-26.009 reviewed again)? | A) Source only, as now B) Attach the distribution to GitHub releases | A. Keep it unless there is new evidence that changes the judgment on R-15 and R-21. The user decides. Fixed in WI-30.013 **Decided (2026-12-15, user decision): A.** No new grounds to change the judgement (R-15 expert check not done). The distribution bundle is still built and tested but not attached (WI-30.013) |
| Q-40 | Decided | (v4.31) How should the result for the compositing crash on 26 be applied? | A) If the switch-on test over a set number of runs has 0 crashes, add the 26 builds to those allowed for compositing B) Allow with a warning if crashes only decrease C) If it cannot be fixed, keep not allowing it | A, or C if it cannot be fixed. An occasional crash ends the login session, so anything above 0 is not allowed. Fixed in WI-31.004 **Decided (2026-12-16, user decision): C.** WindowServer compositing is not allowed on 26. When the login session starts (7–8 s after login) and menu bar elements attach, WindowServer crashes on a Core Animation assertion almost every time and the session ends (MA-158, 159), and no driver-side mitigation was found (MA-161) |
| Q-41 | Decided | (v4.31) How many more app Metal features should be added? | A) Start with the features whose use is confirmed by a usage survey (system frameworks, test apps, public samples) B) All remaining refusals and missing features C) Counters and indirect command buffers only | A. Costly features (indirect command buffers, tessellation) go in only when their use is confirmed. Fixed in WI-32.001 **Decided (2026-12-16, user decision): B.** All remaining refusals and missing features are added. The usage survey (MA-165) found no use by system frameworks. ASTC and `Depth24Unorm_Stencil8`, which the device does not support, are added through bundle-side substitutes (ASTC is decoded on upload, D24S8 is backed by D32S8), and parts that cannot be substituted are reported as unsupported |
| Q-42 | Decided (v4.34, 2026-12-17, recommendation applied (user delegation 2026-12-16)): judged under A, there is no basis within NFR-020, so the known limitation is confirmed; binary analysis goes to D (candidate for OSX-VirtioMETAL2, METAL-DESIGN §10.9) | (v4.31) Should transparency effects be tried again? | A) Prototype if there is new evidence, otherwise confirm the known limitation B) Go as far as black-box response experiments without evidence (within NFR-020 v3.3) C) Do not start D) If binary analysis is needed, hand it to a separate project, OSX-VirtioMETAL2 (license change) | A, or D if it cannot be done without binary analysis. If the lack of evidence behind the M9 verdict is unchanged the conclusion will be the same, so new evidence is searched first. Fixed in WI-33.002 |

## 13. References

| Source                                                       | Purpose                                  |
| ------------------------------------------------------------ | ---------------------------------------- |
| OASIS *Virtual I/O Device (VIRTIO) Version 1.2/1.3* — §4.1 PCI transport, §2.7 split virtqueue, §5.7 GPU Device | Reference specification for the transport layer and GPU commands |
| Apple `Kernel.framework` headers: `IOFramebuffer.h`, `IOGraphicsTypes.h`, `IOPCIDevice.h` (installed SDK) | IOKit API reference |
| Apple IOGraphics open source (apple-oss-distributions/IOGraphics) | Reference for `IONDRVFramebuffer` behavior and mode handling |
| QEMU `hw/display/virtio-gpu*.c`, `virtio-vga.c` (GPL — for understanding behavior only, do not copy) | Checking host-side behavior and BAR layout |
| OpenCore Configuration.pdf — `Kernel > Add`, `UEFI > Output`  | Install and rollback procedures          |
| VirtioVGA repository (`good-ghost/OSX-VirtioVGA`) `docs/METAL-REVIEW.en.md`, `docs/DEVELOP_PROCESS.en.md` (2026-12-03) | Review of Metal options; progress record up to 0.9.3 (v2.0) |
| Apple *Metal Shading Language Specification*, public Metal API documentation, `Metal.framework` headers in the SDK | Reference for Metal API behavior (v2.0) |
| Khronos *SPIR-V Specification* 1.6, *Vulkan* 1.3 specification, SPIRV-Tools (`spirv-val`) | Reference and validation for conversion output (v2.0) |
| LLVM Bitcode File Format documentation | Reading AIR bitcode (v2.0) |
