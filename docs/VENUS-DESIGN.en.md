# Venus Transport Design

English | [한국어](VENUS-DESIGN.md)

| Item | Content |
| ---- | ------- |
| Status | **Approved (2026-11-30).** Requirements are in [REQUIREMENT.en.md](REQUIREMENT.en.md) v1.5 §5.9; the basis of the change is `docs/VENUS-REQUIREMENT-CHANGES.en.md` in the VirtioVGA repository (`good-ghost/OSX-VirtioVGA`). Not implemented yet |
| Created | 2026-11-30 |
| Branch | `feature/venus-metal` |
| Target | macOS 15.8.3 x86_64 guest, QEMU 10.0.13 `virtio-vga-gl`, VirtioVGA 0.9.1 |

## 1. Goals and stages

| Stage | Content | This document |
| ----- | ------- | ------------- |
| A | Add a Venus transport to the kext (contexts, blobs, fences, user-space interface) | Detailed design |
| B | Build Mesa's Venus Vulkan driver for macOS and run it on A | Connection points only |
| C | Metal | Not designed. Decided separately after seeing the result of B |

After A and B, only programs that use Vulkan directly use the host GPU. **Transparency effects, the Sequoia wallpaper and Metal in ordinary apps do not change.**

The following conditions hold.

- With 3D off, behavior is exactly that of 0.9.1. If 3D initialization fails, the 2D screen stays.
- SIP is not loosened beyond `0x201` (stages A and B).
- Only public KPIs are used. No private IOAccelerator interfaces.
- Independent implementation under MIT (§9).

## 2. Confirmed facts

| Item | Content | Basis |
| ---- | ------- | ----- |
| Host path | A Linux guest reports `Virtio-GPU Venus (… RADV GFX1151)`; `vkcube` exit code 0 | User measurement, 2026-11-30 |
| Current macOS device features | Bits 0 (VIRGL), 1 (EDID), 4 (CONTEXT_INIT), 28, 29, 32, 40. **No bit 3 (RESOURCE_BLOB)** | `VVDeviceFeatures` |
| Options needed | `venus=on` requires both `blob=on` and `hostmem` | QEMU 10.0 source |
| BAR layout change | With `hostmem`, hostmem becomes 64-bit BAR4 and MSI-X moves from BAR4 to BAR1. The modern regions stay in BAR2 | QEMU 10.0 source |
| Fences | 10.0.13 handles `INFO_RING_IDX` (per-context fences) | QEMU 10.0.13 source |
| Fence latency | 10.0.13 checks completion on a **10 ms timer**. Asynchronous callbacks exist from 11.0 | QEMU 10.0.13 and 11.0.0 source |
| Unmap | `UNMAP_BLOB` (and `UNREF` of a mapped resource) pauses command processing until it finishes | QEMU 10.0 source |
| Shared memory | Venus shmem is a `blob_mem=HOST3D`, `blob_id=0`, `MAPPABLE` blob. Sharing guest physical memory is not needed | Mesa `vn_renderer_virtgpu.c` |
| Command ring | Venus sends most commands through a shmem ring (default ring 128 KiB). `SUBMIT_3D` is mainly used for ring creation, notification and synchronization | Mesa `vn_instance.c`, `vn_ring.c` |
| Host kernel | A RADV host needs 6.13 or later. Currently 7.1.13 | Mesa Venus documentation, host query |

## 3. Where the current code does not fit

| Current (0.9.1) | Problem | Design |
| --------------- | ------- | ------ |
| Sends one command at a time (`mCommandInFlight`, one 4 KiB buffer) | A fenced submission gets no response until the GPU finishes, which blocks even the screen transfer | §4.2 |
| Resets the device when there is no response for 1 second | Long GPU work loses the screen and all contexts | §4.3 |
| Forbids VIRGL, BLOB and CONTEXT_INIT (`kForbiddenFeatures`) | Venus cannot be used | §4.1 |
| Ignores the shared memory capability (`cfg_type` 8) | The hostmem window cannot be found | §4.4 |
| No user client (NFR-007) | A user-space driver has no access | §5 |

## 4. Kernel-side design

### 4.1 Feature negotiation

`negotiateFeatures` is split into a 2D set and a 3D set. The 3D set is **all or nothing**.

- Conditions: boot-arg `vvideo_3d=1`; device features VIRGL, RESOURCE_BLOB and CONTEXT_INIT; a valid hostmem region.
- If any is missing, only the 2D set is negotiated. The default is off.
- If the device rejects FEATURES_OK for the 3D set, the driver resets it and negotiates 2D only. Later recoveries do not try 3D again.
- After negotiation, the Venus capset (`id=4`) is checked. Without it, the 3D interface is not published.
- `RESOURCE_UUID` is still not negotiated.

### 4.2 Command slots

The single command buffer becomes a **slot pool**. A slot has request and response buffers, a descriptor head, a state and a completion handler.

- Completions find their slot by `head`. Responses may arrive out of order.
- 2D commands wait for a response as now. Fenced submissions do not wait; completion advances a timeline.
- **A share is reserved for 2D.** The number of slots 3D can use at once is capped, so a full 3D load does not block the screen transfer or the cursor. Submissions over the cap wait.
- Only with 3D on, the controlq size grows from 64 to 256 and the render slot buffers are allocated (device maximum 1024). 3D starts at a maximum of 48 commands and is tuned by measurement. With 3D off, the queue and buffer sizes are the same as 0.9.1 (NFR-015).
- 2D commands are sent one at a time as now (one display slot), so their relative order is unchanged.
- An aborted slot is not reused until its waiting owner wakes and releases it. A completion for a command that was not sent is treated as a device error and recovered (WI-7.002).

### 4.3 Timeouts and recovery

| Kind | Timeout handling |
| ---- | ---------------- |
| 2D commands, 3D control commands without a fence | After 1 second the ring is checked directly and the wait is repeated once, then recovery (T-13). UNMAP and UNREF pause command processing, so they get a separate limit (starting at 5 seconds) |
| Fenced `SUBMIT_3D` | **Does not reset the device.** Only the waiter gets a timeout |

While an UNMAP or UNREF is in progress, the 1-second limit of 2D commands is paused too, because a late transfer queued behind it is not a fault.

Blob map and unmap commands have a limit of 5 seconds; other commands get their time limit again during and right after them.

On a device reset, all contexts are marked `lost`, waiting calls are woken and user mappings are removed. Every call on a `lost` context returns an error, and user space handles it as `VK_ERROR_DEVICE_LOST`. The 2D screen is restored by the existing recovery path.

### 4.4 The hostmem window

- The capability parser gains `cfg_type` 8 (`virtio_pci_cap64`). Only `id=1` (HOST_VISIBLE) is used.
- 64-bit offset + length overflow and the BAR range are checked. 3D is turned off if the BAR length is 0, the range is exceeded, it is not page aligned, or it shares a BAR with a register region.
- Addresses in the window are handed out by a kernel-independent range allocator (`vv/RangeAllocator.hpp`), starting with 4 KiB units.
- The whole window is not mapped in the kernel. Only the needed parts are mapped into user tasks.
- The caching attribute comes from the device's `map_info`. 2=uncached and 3=write-combine are followed as is, and **1=cached is mapped as write-combine.** x86 XNU cannot map device memory as cached, so a request for cached becomes cache-disabled (WI-7.006b). Programs are told the actual attribute. Unknown values are rejected.
- Write-combine does not guarantee write order. Where order matters, such as the command ring, the writer (the Mesa backend) must add `sfence`. Coherence with content cached by the host is checked in M5 (V-03).

### 4.5 Objects and lifetime

```text
VirtioGpuDevice ── Venus3D (context table, resource table, window allocator)
                      └─ Context (ctx_id, timeline per ring) ── Resource (res_id, size, window range, IOMemoryMap)
VirtioGpuUserClient ── one Context
```

- The kernel chooses `ctx_id` and `resource_id`. `resource_id` shares the number space with 2D.
- A resource can be used only by the context that created it. Stage A has no sharing between contexts. QEMU does not check ownership in `CTX_ATTACH_RESOURCE` ("TODO add security" in the source), so **the kernel must prevent it.**
- Release order: ① refuse new calls, wait up to 3 seconds for pending submissions ② wake waiters ③ remove user mappings ④ complete `UNMAP_BLOB` ⑤ `CTX_DETACH` → `UNREF` ⑥ `CTX_DESTROY` ⑦ return the window range.
- **③ must come before ④.** If the window is emptied while a mapping remains, the guest reads an empty address. For this reason mappings are not left to `clientMemoryForType`; the kernel creates them and owns the `IOMemoryMap`.
- When a process dies, `clientDied` cleans up in the same order, outside the workloop.

### 4.6 Fences and timelines

- Each context has timelines for rings 0 to 63, with 64-bit sequence numbers that grow by one.
- Requests set `FENCE | INFO_RING_IDX`. A response moves the ring's completed number **only upward**.
- An error response marks that context `lost`.
- A context may have 16 submissions pending, so that one context cannot take all 48 command slots.
- QEMU 10.0.13 reports no error when it cannot create a fence, so a response may never come (checked in the source). Such a context keeps its place and slots after waiting 3 seconds on destruction (Zombie); the display share is not affected. A device reset reclaims them all.
- When something is submitted on a ring with no queue bound, virglrenderer 1.1.0 ends that context's worker process and, shortly after (100 checks, about 1 second at most), returns the remaining fences **as successful** (confirmed in the source and on 0.9.13: host log `submit_fence: invalid ring_idx 1`, `failed to dispatch context op 6`). The guest sees no error, so a successful fence does not mean the work succeeded. The Mesa backend must check through the shared ring status that the worker is alive (WI-8.002).
- `fence_id`, `ctx_id` and `ring_idx` in response headers are not trusted; the values stored in the slot are used.

## 5. User-space interface

`VirtioGpuUserClient` (a subclass of `IOUserClient`). The public kernel headers of the current SDK do not declare `IOUserClient2022`, so it is not used. Its set of calls comes from what Mesa Venus requires of a renderer (`vn_renderer.h`).

| Call | Input | Output |
| ---- | ----- | ------ |
| `QueryDevice` | - | Interface version, window size, capset list, limits |
| `ReadCapset` | capset id, version | capset bytes |
| `OpenContext` | capset id | - (once per connection, Venus only) |
| `AllocBlob` | kind, flags, size, blob id | handle, `resource_id` |
| `MapBlob` | handle | address, size, actual caching attribute |
| `FreeBlob` | handle | - |
| `Submit` | ring, command bytes | sequence number |
| `Wait` | ring, sequence number, time | completed or not |

The service `VirtioGpuRender` is registered only when 3D is ready. Call numbers and structures are in `kext/include/vv/RenderApi.h` (a C header).

`resource_id` is returned because it goes inside Venus commands, but calls accept only **handles** valid within the connection.

### 5.1 Input validation and access limits

- A per-call check table (`IOExternalMethodDispatch`) checks counts and sizes first.
- Only HOST3D is accepted for `blob_mem`, and only MAPPABLE and SHAREABLE for flags.
- A size must be nonzero and must not overflow when rounded up to a page.
- A `Submit` size is a multiple of 4, with a limit starting at 64 KiB. The user buffer is **copied into the kernel** before sending.
- `Wait` blocks for at most 1 second per call and is interruptible by signals.
- Limits start at 16 connections, 4096 blobs per context and half of the window per context (three quarters for the WindowServer context from WI-29.006).
- Stage A has no display calls (scanout).

Access is allowed only with `vvideo_3d=1`. Stage A limits it to **root or the current console user** (root and local checks of `clientHasPrivilege`; what local actually covers is checked by test). Sandboxed apps are expected to be unable to open this user client under system policy; this is not bypassed.

**Remaining risk:** Venus command bytes are interpreted by virglrenderer on the host. The kernel cannot validate their content. Turning this on opens an attack surface from guest programs down to the host GPU driver.

## 6. Stage B: connecting Mesa Venus

- Add a macOS renderer backend (a `vn_renderer` implementation) to Mesa. What `vn_renderer_virtgpu.c` does on Linux is done with the calls in §5.
- Timeline synchronization uses in-process objects and `Wait` instead of Linux syncobjs.
- dma-buf and sync_file export are reported as unsupported.
- Because mappings are write-combine, `sfence` is added before updating the tail of the command ring, and HOST_CACHED memory is reported as unavailable. Because unmapping is slow (T-12), shared memory is reused. When the backend reads mapped memory it uses streaming loads (over 20 times faster than ordinary reads, measured in WI-7.007).
- **WSI (drawing to windows) is not included at first.** Results of offscreen rendering are read back and checked. Window display is only a test program that copies with the CPU.
- The build needs tools such as Meson and Ninja (§6.1).
- The Mesa version is pinned and patches are kept in a separate folder. Mesa source is not put in the repository.

### 6.1 Build study results (WI-8.001, 2026-12-02)

The version is pinned to **Mesa 26.2.8** (`mesa-26.2.8.tar.xz`, SHA256 `58878dbad3a4bf7ec29639f5db8e2905631a52169729282a2f2614adf3cecbcf`). Checked on a macOS 15.8.3, Xcode 26.3, x86_64 guest.

| Tool | Version | Note |
| ---- | ------- | ---- |
| Python | 3.12.16 | Mesa requires 3.10 or later. The system Python (3.9.6) cannot be used |
| meson, ninja | 1.12.1, 1.13.2 | PyPI |
| Mako, PyYAML, packaging, MarkupSafe | 1.4.3, 6.0.4, 26.4, 3.0.4 | PyPI, pinned by hash |
| zlib, expat, flex | system | |

LLVM, glslang, Rust, libdrm and a newer bison are **not needed.** Everything fits in one folder outside the repository, without `sudo` or system installation.

```text
meson setup <build> <mesa> -Dvulkan-drivers=virtio -Dgallium-drivers= -Dopengl=false -Dglx=disabled \
  -Degl=disabled -Dgbm=disabled -Dplatforms= -Dllvm=disabled -Dzstd=disabled -Dshader-cache=disabled \
  -Dbuildtype=release --wrap-mode=nodownload
```

- Unmodified source passed setup and had 1 compile error (`SOCK_CLOEXEC` in `vn_renderer_vtest.c`).
- A test copy with only 1 to 3 below changed built in both release and debug. `libvulkan_virtio.dylib` (1.5 MB in release) was loaded with `dlopen`, and ICD negotiation, the instance version (1.4.354) and `vkCreateInstance` succeeded. **It was not connected to the device.** An instance is created even without a renderer, with no physical devices.

| # | Where | Content |
| - | ----- | ------- |
| 1 | `vn_renderer_vtest.c` | `SOCK_CLOEXEC` does not exist on macOS. With our backend it can be left out of the macOS build |
| 2 | `vn_common.h` `vn_gettid` | `SYS_gettid` (286) on macOS is not a thread number. Use `pthread_threadid_np` |
| 3 | Link options in `vulkan/meson.build` | `-Wl,-undefined,dynamic_lookup` (weak entry points, the same way as kosmickrisp in Mesa) and `-Wl,-dead_strip`. Without the latter, loading fails because of 3 unused `vtn_*` symbols. The former also hides real omissions at link time, so after the build check that there are 0 unresolved non-weak symbols |
| 4 | `vn_renderer.h`, new `vn_renderer_vvideo.c` | Backend selection and implementation (`submit`, `wait`, shmem, bo, sync). `has_dma_buf_import` and `has_external_sync` are off so that the unfilled `create_from_dma_buf` and `export_*` are not called |
| 5 | `vn_physical_device.c` | When no memory type is cached, `HOST_CACHED` is forced onto the first coherent type. Our mappings are write-combine, so it must be left out |
| 6 | Ring tail store | 26.2.8 uses a `seq_cst` store, which becomes a locked instruction on x86 and is expected to drain write-combine buffers. Whether a separate `sfence` is needed is checked in WI-8.002 |

The patches are in `mesa/` of the repository (Q-16). The Vulkan loader, `vulkaninfo` and glslang used for testing are built from the Khronos `vulkan-sdk-1.4.363.0` sources with `mesa/build-tools.sh` (cmake 4.5.1 from PyPI). The source archives have no official hashes, so the SHA256 of the downloaded files is pinned in the script.

### 6.2 Backend structure (WI-8.002)

Only `mesa/` is in the repository: `src/vn_renderer_vvideo.c` (backend, MIT), `patches/` (changes to Mesa 26.2.8), `build.sh`, `test.sh`, `tests/`.

- **Synchronization:** each sync has a CPU value and a list of unfinished points (value, ring, sequence). Because the kernel's sequence per ring only grows, one completed number per ring settles all finished points. Wait-before-submit uses a condition variable. The kernel can wait on only one sequence at a time, so "any" waits alternate in 10 ms slices (the same as the host's fence check period).
- **Liveness check:** when a fence finishes more than 300 ms after submission, an empty submission on the CPU ring (0) checks that the host answers. No answer means `VK_ERROR_DEVICE_LOST` (§4.6). It was confirmed on 0.9.14 that a dead process does not answer on the CPU ring (`vvrender dead`: after the ring 1 fence came back as successful after 599 ms, the CPU ring did not answer for 3 seconds; host log `invalid ring_idx 1`).
- **Write-combine ordering:** the ring tail uses a plain store between two `mfence` instead of a locked instruction (which takes a bus lock). An `lfence` follows reads of values that signal completion (ring head, feedback, queries). x86 does not order write-combine reads.
- **Features not reported:** HOST_CACHED, external memory (fd, dma-buf), `VK_EXT_map_memory_placed`, `VK_EXT_physical_device_drm`, external synchronization
- **Memory reuse:** shared memory is kept for 60 seconds instead of 3. Freeing a mapped VkDeviceMemory still takes about 80 ms (T-12).
- **Limits:** a context can map half of the window in total (three quarters for WindowServer, WI-29.006). It cannot be used in the child after `fork`.

## 7. Host settings

```text
-device virtio-vga-gl,venus=on,blob=on,hostmem=256M
```

- The window starts at 256 MiB. It is enlarged only after checking that OVMF and macOS assign the 64-bit BAR.
- **The macOS VM's original disk is not used for tests.** Use a qcow2 overlay or a copy. While an overlay is in use, do not start the original VM; the overlay becomes unusable if the base changes. Use a copy of the OVMF variables file too.
- With libvirt, the render node permission of the QEMU user and the way to set the properties must be checked separately.

## 8. Tests

| Test | Method | Pass criterion |
| ---- | ------ | -------------- |
| Kernel-independent logic | Unit tests (ASan, UBSan) for 64-bit capability parsing, range allocator, timeline, feature negotiation and slot reservation | Exit code 0 |
| Options only | New host options + existing 0.9.1 | Boot, screen and 2D tests same as before |
| 3D off | New kext without `vvideo_3d` | Negotiated features and 2D behavior same as 0.9.1 |
| Transport | Read capsets; create and destroy contexts 1000 times; create, map and free blobs 1000 times | 0 errors; window usage returns to the starting value |
| Abnormal exit | Kill the process while mapping, submitting and waiting | 0 panics; resources reclaimed |
| Bad input | Boundary values and random input on all calls | 0 panics; errors returned |
| Screen kept | Screen transfer during long GPU work | 0 flush errors, 0 device resets |
| Reset | Device reset while in use | Only contexts `lost`; 2D screen restored |
| Vulkan (B) | `vulkaninfo`, compare compute results, compare pixels of offscreen rendering | RADV Venus recognized; results match |

## 9. Sources and licenses

| Material | License | Use |
| -------- | ------- | --- |
| OASIS VirtIO specification | Specification | Primary basis for constants and structures |
| Linux `include/uapi/linux/virtio_gpu.h` | BSD (header text checked) | Check the `SUBMIT_3D` and `CTX_*_RESOURCE` structures, which the specification does not spell out |
| Mesa Venus | MIT | Basis for renderer requirements. Modified and used in stage B |
| QEMU | GPL | Only to check host behavior. Code is not carried over |
| Linux `drivers/gpu/drm/virtio` | GPL and others | Not consulted |
| Venera, NullMoth | PolyForm Noncommercial | Code is not used |

**Record:** before this design, Venera's README, NOTICE and two headers (`VirtioGPUUserAPI.h`, `VirtioGPUAPI.h`) were read. This design is therefore not a strict clean room. Parts of the call set are similar because both follow the same Mesa requirements; names, call numbers and the object model were chosen separately. Venera and NullMoth sources are not read during implementation. If a license judgment is needed before public distribution, have it checked by a specialist.

## 10. Unverified items and risks

| ID | Content | How to check |
| -- | ------- | ------------ |
| V-01 | Whether OVMF and macOS assign the 64-bit hostmem BAR | **Resolved (WI-7.001, 256 MiB).** Larger windows unverified |
| V-02 | Whether the moved MSI-X BAR still coexists with Apple's transport driver and delivers interrupts | **Resolved (WI-7.001).** Coexistence and interrupts normal |
| V-03 | Whether macOS cache attributes on KVM match the host mapping | **Resolved (WI-8.002).** Writes and reads inside the guest match (WI-7.006), write-combine is used (WI-7.006b). Reading with the CPU a 1 MiB buffer filled by the GPU matched in all 16 × 25 runs |
| V-04 | What happens to leftover accesses after unmapping, and to mappings in a forked child | **Resolved (WI-7.007).** A child does not inherit the mapping. Access after removal has no mapping and gets SIGSEGV |
| V-05 | Effect of the 10 ms fence check period on performance | Fence round trip of an empty submission averaged 2.3 to 8.5 ms, at most 11.8 ms (WI-8.002, RADV and host llvmpipe). Performance with real workloads is measured in WI-8.004. If it is large, consider QEMU 11 or later (user decision). 2026-12-15: polling on 13 and 14 drops to 1 ms while there is work, so a single dispatch round trip is about 9 ms on all four builds. What remains is this 10 ms check period (MA-150). QEMU 11 is not used (Q-36 C, the distribution QEMU is the default) |
| V-06 | Whether the screen stutters because unmap pauses command processing | Screen-kept test. Reduce with a mapping cache |
| V-07 | Whether negotiating virgl changes the existing 2D path | 2D regression test |
| V-08 | Whether contexts in use hold up system shutdown | 2 macOS restarts with a mapping and a context held finished normally (WI-7.008, confirmed by the user). Repeated shutdown test and serial log remain |
| V-09 | Display sleep together with 3D work | Repeat AC-09 |
| V-10 | Whether Mesa Venus builds on macOS | **Resolved (WI-8.001).** 26.2.8 builds and loads with 3 small changes. Connecting to the device is WI-8.002 |
| V-11 | QEMU 10.0.13 does not remove the object of a mapped blob (`blob[number]`) on a device reset or guest reboot, and aborts when the same number is mapped again (checked in the source) | Resource numbers are derived from the time so they do not overlap even across boots (`blobIdSeed`). Normal operation confirmed after 1 `system_reset` with memory mapped (WI-7.008) |
| V-12 | Program mappings are removed on a device reset, so a program using that memory may end with an error | WI-7.008. Chosen to keep the VM from stopping on an access to an empty address |
