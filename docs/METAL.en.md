# Metal guide

English | [한국어](METAL.md)

| Item | Details |
| ---- | ------- |
| Status | Testing stage. Runs compute kernels and basic rendering in allowed processes. WindowServer compositing is an experimental feature, off by default (§8). Installed only on test VMs (SIP 0x203) |
| Version | kext and bundle 0.16.2 (§1 to §7 cover 0.10.0 (M7), §8 from 0.11.0. 0.12.0 adds performance improvements (buffer memory reuse, skipping IOSurface uploads) and the measurement switch (§5). 0.13.0 adds atomics and SIMD-group functions, an allow list for apps opened from Finder, and depth textures, gradient sampling and 8/16-bit writes. 0.14.0 adds support for macOS 13, 14 and 26. 0.15.0 allows compositing on 13 and 14, fixes its mapping failures and improves compatibility for allowed apps. 0.16.0 adds BC compression, cube arrays, texture buffers, MSAA, occlusion queries, parallel render encoders and argument buffers, shorter completion latency on 13 and 14, and support for 15.8.4 and 26.7.4. 0.16.1 investigates the compositing crash on 26. 0.16.2 adds counters, indirect command buffers, function tables, ASTC, 3D BC and `Depth24Unorm_Stencil8`, multiple viewports, layered rendering and tessellation) |
| Verified environment | macOS 13.7.8 `22H730`, 14.8.9 `23J631`, 15.8.3 `24H241`, 15.8.4 `24H326` and 26.7.4 `25G429` x86_64 guests (0.16.2; 26.7.3 `25G342` up to 0.16.0), QEMU 10.0.13, virglrenderer 1.1.0, host AMD Radeon (RADV GFX1151) |
| Design and evidence | [METAL-DESIGN.en.md](METAL-DESIGN.en.md), METAL-ANALYSIS.en.md |

This lets programs in the macOS guest use the host GPU through the Metal API. The bundle `VirtioMetal.bundle` creates a Metal device, converts Metal shaders (AIR) to SPIR-V and runs them on [guest Vulkan (Venus)](VULKAN.en.md). The focus is compute, and allowed apps can also use the render pipelines, textures and IOSurfaces added in 0.11.0. WindowServer drawing the screen with this device is an experimental feature that is off by default (§8). When it is off, the desktop is drawn by the 2D framebuffer as in 0.9.3.

## 1. What works

| Metal feature | Support |
| ------------- | ------- |
| Device | One device (`Virtio GPU`) in `MTLCreateSystemDefaultDevice` and `MTLCopyAllDevices`. Visible only in allowed processes (§3). For command-line programs on 13 and 14 see §4 |
| Buffers | `newBufferWithLength:`, `newBufferWithBytes:`. Storage modes Shared, Managed and Private (Private only without initial data). The maximum length is `maxBufferLength` (depends on the host; a little over 4 GB in the verified environment) |
| Command queues and command buffers | Multiple queues, `commit`, `waitUntilCompleted`, completion handlers, status and errors |
| Blit encoder | Buffer copy and fill, copies between buffers and textures, mipmap generation |
| Compute encoder | `setComputePipelineState:`, `setBuffer:offset:atIndex:`, `setBytes:` (4 KiB or less), `setThreadgroupMemoryLength:atIndex:`, `dispatchThreadgroups:`, `dispatchThreads:` (grids that do not divide evenly from 0.15.0), indirect dispatch (0.15.0). From 0.16.2, function tables (`setVisibleFunctionTable:`) |
| Libraries | `newLibraryWithSource:` (Metal compiler) and metallibs (`newLibraryWithData:`, `URL`, `File`, the default library). A metallib's format is checked before it reaches Metal, and an invalid file ends with `nil` and `MTLLibraryErrorDomain` 1 |
| Textures and samplers | 1D, 2D, 3D, 2D array and cube textures; sampling, reads and writes. From 0.16.0, BC1 to 7 compressed textures (if the host GPU supports them), cube arrays and texture buffers. From 0.16.2, ASTC LDR (decoded to RGBA8 on upload), 3D BC and `Depth24Unorm_Stencil8` (created as `Depth32Float_Stencil8`) |
| Rendering | Vertex and fragment pipelines, color and depth attachments, indirect draws and depth bias (0.15.0). From 0.16.0, MSAA (2, 4 and 8 samples) with resolve, depth clamp, line fill, occlusion queries and parallel render encoders. From 0.16.2, multiple viewports and scissors (up to 16), layered rendering (`renderTargetArrayLength`) and tessellation (`drawPatches`, `drawIndexedPatches`) |
| Argument buffers | From 0.16.0, Tier 1: buffers, textures, samplers, constants and arrays of them. Usable in compute, vertex and fragment functions; resources must be declared with `useResource:` (§4) |
| Synchronization and memory | Shared events and fences (0.15.0), heaps (automatic placement only, 0.15.0) |
| Indirect command buffers | From 0.16.2, render and compute indirect command buffers filled on the CPU (draws, indexed draws, patches, dispatches), reset and copy (blit) |
| Counters | From 0.16.2, the timestamp counter set (`MTLCommonCounterSetTimestamp`), encoder `sampleCountersInBuffer:` and pass-boundary samples, `resolveCounters`, `sampleTimestamps:gpuTimestamp:` |
| System frameworks | What was tested of MPS (blur, matrix multiplication and others), MPSGraph (0.15.0), Core Image filters and MetalKit texture loading (MA-134, 137) |
| Compute pipelines | `newComputePipelineStateWithFunction:error:`. A kernel that cannot be converted ends with `nil` and an error that states the reason |

What a shader can use (converter scope, [METAL-DESIGN](METAL-DESIGN.en.md) §5.2 to §5.12):

- Arithmetic, bitwise operations, comparisons and conversions on 32-bit and 64-bit integers, 32-bit floats, 8/16-bit integers and `half`, and their vectors
- Math functions such as `sqrt`, `pow`, `exp`, `sin` and `atan2`
- `if`, `for`, `while` and `switch`, function calls (including `noinline`), constant arrays inside shaders
- Reads and writes of `device`, `constant` and `threadgroup` memory, `threadgroup_barrier`, 32-bit atomics, SIMD-group and quad functions
- The built-in variables for positions and sizes of the grid, threadgroups and SIMD groups

What each version added and what is not accepted is in §4 "Shader scope". Using an unsupported feature makes pipeline creation end with `nil` and an error that states the reason. The reference kernels compared with CPU values are `add_arrays`, `matmul`, `prefix_sum` and `reduce_sum` in `tests/metal/kernels/`.

## 2. Turning it on

The installation details are in [INSTALL.en.md](INSTALL.en.md) §10. Only the order is given here.

1. **Prepare a test VM.** Use a qcow2 overlay based on the original disk. The bundle is loaded into almost every GUI process (METAL-ANALYSIS MA-16), so a defect can spread to the whole system.
2. **Change SIP to 0x203** (OpenCore `csr-active-config` `03020000`). Metal looks for bundles only in `/Library/GPUBundles` and `/System/Library/Extensions`, and SIP's file system protection blocks `/Library/GPUBundles` (MA-10). AMFI stays on.
3. **Add `vvideo_3d=1 vvideo_metal=1` to boot-args** ([INSTALL.en.md](INSTALL.en.md) §5.1). The kernel publishes the Metal service only when both are present.
4. **Install the kext and the bundle of the same version.** Build the bundle with `scripts/build-bundle.sh release` and install it with `sudo scripts/metal-bundle.sh install`. The build needs Mesa Venus ([VULKAN.en.md](VULKAN.en.md) §3) and LLVM (`converter/llvm/build-llvm.sh`) first.
5. **Reboot.**
6. **Check.** `scripts/metal-bundle.sh status` shows `MetalPluginName = VirtioMetal`, and a program run as in §3 below sees one device.

## 3. Using it

The device is visible only to processes started with the environment variable `VVMETAL_ENABLE=1` and, from 0.13.0, apps on the allow list (apps opened from Finder or with `open`). In every other process (WindowServer, apps not on the list and so on) the bundle creates no device, so they behave as in 0.9.3.

```bash
VVMETAL_ENABLE=1 ./my-metal-tool
```

- Apps opened from Finder (allow list, 0.13.0): use `metal-apps.sh`, installed by the pkg, to put an app's bundle ID in the list (`/Library/Application Support/VirtioVGA/metal-apps.txt`, owned by root). The device is visible from the next launch of that app. WindowServer, executables under `/System` and Apple apps (`com.apple.*`) get no device even if listed. If the list file is not owned by root or is writable by other users, the bundle ignores the list.

  ```bash
  sudo "/Library/Application Support/VirtioVGA/metal-apps.sh" add /Applications/MyMetalApp.app
  "/Library/Application Support/VirtioVGA/metal-apps.sh" list
  sudo "/Library/Application Support/VirtioVGA/metal-apps.sh" remove /Applications/MyMetalApp.app
  sudo "/Library/Application Support/VirtioVGA/metal-apps.sh" clear
  ```

  A defect in an allowed app affects only that app. Remove apps from the list, or `clear` it, when not in use.
- Check test: build the tools with `tests/metal/build-tools.sh`, then run `VVMETAL_ENABLE=1 build/metal-tools/mtlcompute "$PWD"` (compares the reference kernels with CPU values, ending with `failures=0`).
- Creating the device also requires a supported OS build (`22H730`, `23J631`, `24H241`, `24H326`, `25G342` or `25G429`; through 0.13.0 only `24H241`, `24H326` and `25G429` from 0.16.0), Metal private interfaces in the verified shape, and a published kernel service. If any is missing there are 0 devices (design §4).
- Host GPU work goes through Venus, so waiting for one dispatch takes about 9 to 10 ms (QEMU 10.0.13 checks completion every 10 ms). On 13 and 14 it was about 15 ms through 0.15.0 because of polling, and from 0.16.0 it is the same as on the other builds (MA-150). Putting several dispatches in one command buffer brings this down to 0.04 to 0.4 ms each (reference kernel measurements, MA-49).

## 4. Known limitations

| Item | Details |
| ---- | ------- |
| Allowed processes only | Only processes started with `VVMETAL_ENABLE=1` and apps on the allow list (0.13.0) see the device. WindowServer and ordinary apps run without a Metal device (still no Sequoia wallpaper or transparency effects) |
| Missing features | Mesh shaders, raytracing and compressed textures other than BC and ASTC LDR (ETC2, ASTC HDR, 3D ASTC and so on) are missing. Creation methods return `nil` or an error, and encoder commands end the command buffer with an error. Shared events, fences, indirect draw and dispatch and depth bias work from 0.15.0; MSAA, argument buffers and the other 0.16.0 items in §1 work from 0.16.0; counters, indirect command buffers, function tables, ASTC, tessellation and the other 0.16.2 items in §1 work from 0.16.2 |
| Indirect command buffers | Contents are read when the encoder records `executeCommandsInBuffer:`. Changes made on the CPU after that and before the command buffer is committed are not seen. Encoding from the GPU (`command_buffer` in shaders) and execution ranges given in a GPU buffer end the command buffer with an error (the device has no generated commands extension, MA-167). `gpuResourceID` is 0 |
| Counters | Only the timestamp set exists (no stage statistics). Samples at render stage boundaries equal the start and end of the pass, and tile-boundary sampling (`supportsCounterSampling:` for tiles) is `NO` (MA-166) |
| Function tables | Compute pipelines only. Function tables in render stages (`supportsFunctionPointersFromRender`) are `NO`, and the functions of a table must be in the pipeline's `linkedFunctions` (MA-168) |
| ASTC and D24S8 | ASTC is decoded on upload (`replaceRegion:`, buffer-to-texture blits) and stored as RGBA8, so it takes 4 to 36 times the memory depending on the block size. Readback (`getBytes:`, texture-to-buffer copies), render targets, shader writes and 1D, 3D or multisample ASTC are errors. Decoding was tested against the Khronos specification but not compared with another decoder. Copying the depth plane of `Depth24Unorm_Stencil8` to a buffer ends the command buffer with an error (MA-169) |
| Tessellation | Patch index buffers, indirect indexed patch draws, indirect draws with `stage_in` control points, `stage_in` field and per-patch attribute formats that are not 32-bit, and factor scaling (`tessellationFactorScaleEnabled`) are errors. Whether the winding of the output triangles and the edge factor order of triangle patches match real Metal has not been compared (MA-170, 171) |
| Argument buffers | The encoder is `nil` for nested argument buffers, arrays of structs, and ones with function tables or indirect command buffers. Shaders that choose between buffer pointers from different slots or follow pointers in memory (linked lists) are a pipeline creation error (MA-148) |
| Occlusion queries | Using the same result offset again after another one in an encoder, or a render barrier while counting, is a command buffer error |
| Feature queries | `supportsFamily:` answers `NO` for every family. Programs that choose features by family may not use the device |
| Shader scope | Anything outside the scope in §1 (cube texture reads and writes, function tables in render stages, 64-bit atomics, imageblocks and so on) is a pipeline creation error. From 0.13.0, 32-bit integer atomics and floating-point atomic add and subtract on device and threadgroup memory, `threadgroup` variables declared inside kernels, SIMD-group and quad functions (reductions, scans, shuffles, votes, SIMD barrier) with their built-in arguments, 8- and 16-bit writes to buffers (`uchar`, `half` and so on), compare sampling, sampling and reads of depth textures (`depth2d`), and gradient sampling (`gradient2d`) are accepted. From 0.15.0, sampling, reading and writing 2D array, cube and 3D textures, `gather`, constant arrays in shaders, pointers that refer to different buffers per condition, bit counting, `sincos`, `tanh` and similar functions, the `[[depth]]` output of fragment functions, and linked functions (`linkedFunctions`) of compute pipelines are accepted. The 11 MPSGraph and MPS operations tested, including addition, matrix multiplication, convolution and softmax, work (MA-137). From 0.16.2, function table calls in compute, the `[[viewport_array_index]]` and `[[render_target_array_index]]` outputs of vertex functions (and fragment inputs), and post-tessellation vertex functions (`[[patch]]`, `[[position_in_patch]]`, `[[patch_id]]`, `stage_in` control points) are accepted. Framebuffer fetch (reading `[[color(n)]]`) is not accepted (an Apple GPU family feature that x86 apps do not use) |
| SIMD width | If the device can fix the subgroup size, compute pipelines run with a SIMD width of 32 and `threadExecutionWidth` is 32 (up to 0.12.0 it was the device default of 64). On devices that cannot fix it, the device default applies |
| Floating-point atomics | The device has no floating-point atomic extension, so they are handled with a compare-exchange loop. Many threads adding to the same address is slow (2^20 threads adding to one address take about 1.6 seconds, close to the host GPU 2-second limit). Spreading over addresses is close to integer speed |
| Reflection | From 0.15.0, compute and render pipelines report argument names, indexes, types and struct fields. Buffers used by the vertex descriptor (`[[stage_in]]`) are not listed, and types that cannot be told from the name, such as enums, are `MTLDataTypeNone` (MA-136) |
| Validation layer | API validation (`MTL_DEBUG_LAYER=1`) works from 0.15.0 (MA-138). With it on, the layer aborts apps that use `read_write` textures, linked functions, or `R8Unorm_sRGB` and `RG8Unorm_sRGB` textures. The same applies to argument encoders, depth clamp, depth resolve, counting occlusion queries and render barriers from 0.16.0 (the layer decides by GPU family or by the function's argument list, MA-147, 148). BC textures are reported as unsupported in this mode. Shader validation (`MTL_SHADER_VALIDATION=1`) is not supported and drops the device from the list |
| Long GPU jobs | A job over the host GPU time limit (about 2 seconds, [VULKAN.en.md](VULKAN.en.md) §1.1, T-15) ends as a success with wrong results, and the next command buffer ends with `MTLCommandBufferErrorDeviceRemoved`. Each time one zombie context stays in the kernel and is reclaimed at device reset (MA-43) |
| Corrupted shaders | A corrupted metallib whose hash was recomputed can end the process inside macOS LLVM's bitcode reader (64 of 1000, MA-47). If LLVM hangs and grows its memory, the bundle's conversion guard ends the process after 5 seconds or 2 GB of growth and writes a fault log. Other processes and the system are not affected |
| Device reset | When the device is reset (for example with `scripts/vvctl.sh reset`), a Metal process working at that moment may end (MA-46). New processes work normally |
| Fixed OS builds | No device is created on macOS other than the supported builds (`22H730`, `23J631`, `24H241`, `24H326`, `25G342`, `25G429`). After a macOS update the private interfaces must be checked again (NFR-022) |
| Default device on 13 and 14 | In command-line programs where CoreGraphics is not loaded, `MTLCreateSystemDefaultDevice` returns `nil` (a condition in Apple's documentation). Link CoreGraphics or pick the device from `MTLCopyAllDevices` (regular GUI apps are not affected, MA-125, 140) |
| Memory release cost | As with Vulkan, releasing mapped memory can stall the device for about 100 ms (T-12). The bundle avoids most of it by reusing the memory of Shared and Managed buffers (32 MiB or smaller) instead of releasing it (idle memory cap 64 MiB, WI-26.004), but larger buffers or memory over the cap still stall |
| App memory with the switch on | With WindowServer compositing on, after moving between large resolutions such as 2560×1600 several times, allowed apps may get `nil` for Shared and Managed buffers of about 64 MiB in total for about a minute. Normally an app can use up to 128 MiB (0.15.0, MA-132, 135) |

## 5. Diagnostics

```bash
scripts/metal-stats.sh 1h
```

- Kernel: Metal service state (`VVMetal = published`), user client refusal counts (`VVMetalStats`), Venus render statistics (`VVRenderStats`).
- Bundle: for each process that created a device within the period, its last summary (devices, buffers, pipelines, submissions, completions, errors) and the totals.
- Bundle log: `/usr/bin/log show --last 10m --predicate 'subsystem == "local.virtiovga.VirtioMetal"'` (zsh has a built-in `log` command of the same name, so give the path). It records the reasons for rejected metallibs, kernels that could not be converted, and usage errors.
- State record for comparison: `tests/metal/p11-bundle-state.sh` (compare the output before and after installation and after removal).
- Observation logging (for tests, WI-14.002): run with `VVMETAL_ENABLE=1 VVMETAL_OBSERVE=1` to record the methods called on the device and objects with a summary of their return values, and collect them with `scripts/metal-observe.sh [period] [process]`. Every call pays a logging cost, so it is not normally turned on.
- Conversion-failure diagnostic (debug bundle, WI-16.001): with `VVMETAL_DUMP_FAILED=1`, or when WindowServer is allowed, the AIR bitcode and reason of each function that fails to convert are written to `/private/tmp/vvmetal-failed` (or `VVMETAL_DUMP_DIR`). Collect them with `scripts/metal-failed.sh <output dir> [period]` and convert them again on Linux with `converter/run-dumps.sh <dir>`. The collected bitcode may be Apple shaders, so it is not put in the repository.
- Performance measurement (WI-26.003, also in release): turn it on with `VVMETAL_MEASURE=1` for apps and with the gate file `/private/var/tmp/vvmetal-measure` (created before boot) for WindowServer. A process with it on records IOSurface uploads and readbacks, GPU time, command buffer completion gaps (with counts per range), NoCopy copies and stale upload counts in the stats log, and `scripts/metal-timing.py --last 5m [--process name]` computes the values for a period. The baseline procedures are `tests/metal/perf-apps.sh` (allowed apps) and `tests/metal/perf-ws.sh` (WindowServer switch on: idle, window move, mode switches). Nothing is recorded when it is off.
- For kernel-side queries and panic analysis see [DEBUGGING.en.md](DEBUGGING.en.md).

## 6. Turning it off and rolling back

| Goal | How | Takes effect |
| ---- | --- | ------------ |
| Turn off Metal only | Remove `vvideo_metal=1` from boot-args | After a reboot. The bundle is not loaded even if it is still installed, and the system behaves as in 0.9.3 (AC-14 confirmed, MA-48) |
| Previous bundle | `sudo scripts/metal-bundle.sh rollback` | From newly started processes; reboot to apply to all |
| Remove the bundle | `sudo scripts/metal-bundle.sh remove` | Same. The kept previous version stays |
| Back to the pre-install state | `sudo scripts/metal-bundle.sh purge` | Same. Removes the bundle and the keep folder |
| Login does not work | [INSTALL.en.md](INSTALL.en.md) §10.5 (delete the bundle over SSH or from Recovery) | After a reboot |

To return SIP to 0x201, remove the bundle first and then change the OpenCore setting. With SIP on, `/Library/GPUBundles` cannot be changed.

## 7. Test result summary (M7, 2026-12-05 overlay)

| Acceptance criterion | Result | Evidence |
| -------------------- | ------ | -------- |
| AC-14 `vvideo_metal` off | 0 devices with the bundle installed and removed; 100 mode switches, 3 sleep cycles and `vk_check` match 0.9.3 and WI-10.004 | MA-48 |
| AC-15 device visibility | 1 in an allowed process, 0 in processes that are not allowed and in WindowServer | MA-44 |
| AC-16 reference kernels | 4 kernels × source and metallib × Shared and Private, boundary sizes, concurrent submission and random sizes all match CPU values | MA-44 |
| AC-17 invalid input | 0 crashes in our code, 0 aborts inside Metal and 0 hangs on corrupted metallibs. Crashes inside LLVM are recorded (limitation above) | MA-45, MA-47 |
| AC-18 kills and resets | 0 panics over 50 `kill -9` and 3 device resets; resources back at the start values | MA-46 |
| NFR-023 performance | Recorded without a target. About 10 ms per single dispatch; batched, similar to direct Vulkan | MA-49 |
| Long run | 71 processes succeeded under a one-hour load, 0 panics, resources at the start values | MA-50 |

## 8. WindowServer compositing (experimental, 0.11.0)

From 0.11.0, macOS screen compositing (WindowServer) can draw the screen with this Metal device. **It is off by default**; when off, everything works as in §1 to §7 above (M7). Turning it on in a VM for real use is not recommended (REQUIREMENT Q-27 C).

| Item | Details |
| ---- | ------- |
| What works | Login, desktop, windows and text, moving windows, Dock, menus, dialogs, changing resolution (including HiDPI), waking from display sleep, logging out and in |
| What does not | Transparency effects such as the Dock background blur and the menu bar background (there is no display pipe, so they cannot be implemented this way, METAL-DESIGN §10.6. Decided again on 2026-12-17 with new evidence, with the same result, and confirmed as a known limitation, §10.9). 10-bit video does not appear either, but this looks like a macOS limit that is the same with the switch on or off ([INSTALL](INSTALL.en.md#supported-macos-builds)) |
| Performance | Idle WindowServer CPU is similar, 0.9% on and 0.7% off (MA-96). It is not faster. 0.15.0 removes the mapping failures on resolution changes and shortens the time the screen stalls (on 15, 22.9 s → 2 to 3 s in total for 40 switches, MA-132) |
| Prerequisites | Bundle installed as in §2 (SIP 0x203), boot-args `vvideo_3d=1 vvideo_metal=1` |
| Risks | Turning it on adds `amfi_get_out_of_my_way=1` to boot-args, which **turns off code signing checks (AMFI) system-wide**. If a device reset happens, WindowServer restarts and the login session ends (MA-97). Through 0.14.0 it can be turned on only on OS build `24H241`; `22H730` and `23J631` are added from 0.15.0, and `24H326` from 0.16.0. `25G342` and `25G429` (26) are not allowed because with it on WindowServer crashes at every login and the session ends (MA-130, MA-142, MA-158, MA-161, Q-40 C) |

### 8.1 Turning it on and off

- **Settings pane**: in **VirtioVGA** at the bottom of System Settings, turn the "WindowServer Metal compositing (experimental)" switch on or off. After a confirmation and administrator authorization the boot-args in OpenCore `config.plist` change, and the change takes effect **after a restart**. The pane also shows the current and next-boot state, prerequisites, a detailed explanation and how to revert.
- **Terminal**: a script that does the same.

  ```bash
  "/Library/Application Support/VirtioVGA/metal-ws.sh" status
  sudo "/Library/Application Support/VirtioVGA/metal-ws.sh" on
  sudo "/Library/Application Support/VirtioVGA/metal-ws.sh" off
  ```

  `on` and `off` only add or remove `vvideo_metal_ws=1` and `amfi_get_out_of_my_way=1` in boot-args, and back up `config.plist` before changing it. `on` stops with the reason if prerequisites are not met.

### 8.2 If something goes wrong (returning to M7)

1. **If you can log in**: turn it off in the settings pane and restart.
2. **If you cannot log in or the screen does not appear**: run the recovery script from the repository on the host (Linux). It connects to the VM over SSH, turns the switch off and restarts. Remote Login must be on in the VM (System Settings > General > Sharing > Remote Login); passwords are entered at run time.

   ```bash
   scripts/host/vv-recover-m7.sh <user>@<VM address>
   ```

   `--dry-run` only shows the state and `--no-reboot` does not restart. If it cannot connect, the script describes other methods.
3. **If SSH does not work either**: restore the VM disk copy you made on the host before turning it on. Make that copy before turning it on.

### 8.3 Test result summary (M9, 2026-12-08 overlay, release bundle)

| Acceptance criterion | Result | Evidence |
| -------------------- | ------ | -------- |
| AC-19 switch on | No panic or WindowServer crash over login, 100 mode switches and 3 sleeps, 0 command buffer errors | MA-96 |
| AC-20 transparency effects | Not achievable (no way to implement the display output path within NFR-020). Decided again in P33 with the same result and confirmed as a limitation | METAL-DESIGN §10.6 and §10.9 |
| AC-21 off is M7 | AC-14 to 18 the same as v0.10.0 | MA-98 |
| AC-22 error and reset recovery | Another app's device loss has no effect; on a device reset, no panic, and WindowServer restarts and returns to the login window | MA-97 |
