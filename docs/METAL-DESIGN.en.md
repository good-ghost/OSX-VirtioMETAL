# Metal driver design

English | [한국어](METAL-DESIGN.md)

| Item | Content |
| ---- | ------- |
| Status | **Final (conditional, 2026-12-04, WI-9.006)**. Follows the user decisions in §9. The kernel interface is **finalized as K2** (user decision 2026-12-04, from the results of WI-11.002c and WI-11.002d) |
| Requirements | [REQUIREMENT.en.md](REQUIREMENT.en.md) v2.4 §2.7, §5.10, NFR-017 to 024, Q-18 to 21 |
| Basis | METAL-ANALYSIS.en.md MA-01 to 27 and the three decision materials (Q-18 and Q-19, kernel interface) |
| Scope | M7: Metal device, buffers, command queue, blit and compute in allowed processes (REQ-090 to 103). WindowServer compositing (REQ-110 to 114) is out of scope |

Class names, file names and code fragments in this document show design intent. During implementation the observations in METAL-ANALYSIS take precedence; if they differ, this document is updated.

## 1. Overall structure

```
  Metal-using process (VVMETAL_ENABLE=1)                Every other process (WindowServer, GUI apps)
  ┌──────────────────────────────────────────┐          ┌───────────────────────────────┐
  │ Metal.framework                          │          │ Metal.framework               │
  │  └ MTLCopyAllDevices → find IOAccelerator│          │  └ loads the same bundle      │
  │ VirtioMetal.bundle  (/Library/GPUBundles) │          │ VVMetalDevice +allocWithZone: │
  │  ├ VVMetalDevice : _MTLDevice             │          │   → nil (0 devices, MA-18)    │
  │  ├ buffers, queues, command buffers,      │          └───────────────────────────────┘
  │  │ encoders, pipelines                    │
  │  ├ libvvair2spv (AIR→SPIR-V, static LLVM) │
  │  └ Vulkan backend → libvulkan_virtio(Mesa)│
  └──────────────┬───────────────────────────┘
                 │ existing Venus user client (0.9.3, VirtioGpuUserClient)
  ┌──────────────▼───────────────────────────┐
  │ VirtioVGA.kext                            │
  │  ├ VirtioGpuDevice (2D and Venus, 0.9.3)  │
  │  └ VVMetalAccelerator : IOAccelerator     │  ← publishes the service only; refuses all user clients
  └──────────────┬───────────────────────────┘
                 │ virtio-gpu (virtio-vga-gl, venus=on)
            QEMU + virglrenderer (Venus) → host Vulkan (RADV)
```

- The kernel publishes only the `IOAccelerator` service Metal.framework looks for (MA-08, MA-09); GPU work goes through the 0.9.3 Venus path (K2, decision material "kernel interface").
- The bundle implements the Metal API on top of Vulkan. Shaders are converted from AIR to SPIR-V by the converter inside the bundle.
- The bundle loads into almost every GUI process (MA-16), so it does nothing in processes that are not allowed (§4).

## 2. Kernel (P10)

| Item | Design | Basis |
| ---- | ------ | ----- |
| Class | `VVMetalAccelerator : IOAccelerator` (public header `IOKit/graphics/IOAccelerator.h`), linked against `com.apple.iokit.IOGraphicsFamily` only | MA-09 |
| Matching | Info.plist personality: `IOProviderClass IOPCIDevice`, `IOPCIMatch 0x10501af4`, `IOMatchCategory IOAccelerator`, `MetalPluginName VirtioMetal`, `MetalPluginClassName VVMetalDevice` | MA-01, spike personality (`VirtioGpuDevice` is `!registered`, so nothing can match on it) |
| Enabling condition | `probe()` matches only when `vvideo_metal=1` and a `VirtioGpuDevice` with 3D (REQ-080) enabled exists on the same PCI device; otherwise `nullptr` | REQ-090, NFR-018 |
| User clients | K2: `newUserClient` refuses every type with `kIOReturnUnsupported`. WindowServer (types 0 and 4) and `MTLIOAccelDevice` (type 5) behaved normally when refused. Since it only refuses, there is no privilege check. With K2 finalized, type 5 is not implemented (MA-33, §9-1) | MA-14, MA-22, MA-23, WI-10.002 |
| Status properties | REQ-103: publish only what the kernel can count. `VVMetal` on `VirtioGpuDevice` (publish result) and `VVMetalStats` on the service (`refused=<total> t<type>=<n> … other=<n>`, types 0 to 15 separately, saturating). Process names are not recorded | REQ-103, WI-10.002 |
| Bundle status (WI-11.008) | The bundle in an allowed process counts device, buffer and pipeline creations and failures and command buffer submissions, completions and errors, and logs a one-line summary in the `stats` category (at start, every 10 s if values changed, on device release and at process exit). `scripts/metal-stats.sh [period]` shows kernel properties and the last summary per process with totals. Within the same process, `VVMetalCopyStatistics()` | REQ-103 v2.8 |
| Device recovery and give-up | If recovery succeeds and 3D remains, keep the service (same as Venus; running work is reported as device loss by the bundle). Device give-up → `VVMetal = withdrawn:given-up`; 3D lost on renegotiation → `withdrawn:render-lost`; the service is terminated asynchronously. `stop` takes it inside the gate and terminates it synchronously | WI-10.003, REQ-102 |
| GPU work | No new kernel path. The bundle's Vulkan backend uses the existing Venus user client (`VirtioGpuUserClient`) | 0.9.3, VENUS-DESIGN |

## 3. Bundle (P11)

### 3.1 Installation and loading

- Name `VirtioMetal.bundle`; the only possible location is `/Library/GPUBundles` (MA-10). SIP 0x203 is required, so it is installed only on test VMs (Q-18 final). Official staging accepts only Apple and NVIDIA signatures (MA-15).
- With an ad-hoc signature it also loads into hardened-runtime processes (MA-16).
- Entry class `VVMetalDevice` (`NSPrincipalClass`, `MetalPluginClassName`).

### 3.2 Device class `VVMetalDevice : _MTLDevice`

Follows the order Metal requires (MA-13, MA-21, MA-32).

| Step | Metal's call or check | Bundle's handling |
| ---- | --------------------- | ----------------- |
| 1 | `isSubclassOfClass:[_MTLDevice class]` | Subclass `_MTLDevice` (exported class in Metal.tbd) |
| 2 | `+allocWithZone:` | The allowed check of §4; `nil` if not allowed |
| 3 | `-initWithAcceleratorPort:` | Implemented directly. After `[super init]` (→ `-[_MTLDevice init]`), prepare the Vulkan backend. On failure, mark the failure **through a path that does not release the object** (§4, MA-17) |
| 4 | `-_setAcceleratorService:` | Keep the service object |
| 5 | `conformsToProtocol:` `MTLDevice`, `MTLDeviceSPI` | Adopted in the class declaration |
| 6 | `-initLimits` | Overridden to fill `_limits` (65 fields, 264 bytes, MA-31) from the Vulkan device limits. Field names and types are read from the runtime metadata encoding; if the encoding differs from what is expected, no device is created (target build check, NFR-022) |
| 7 | `-featureProfile` (uint64, MA-30) | Returns 0 (device creation confirmed in MA-32). Whether a distinct valid value exists is the MU-12 remainder |
| 8 | The 19 required `MTLDeviceSPI` methods `_MTLDevice` does not implement (MA-30) | Value methods (`dedicatedMemorySize`, `sharedMemorySize`, `*FPConfig`, `supportsSampleCount:` and so on) answer from the Vulkan device properties; creation methods (`newIndirect…`, `newVisibleFunctionTable…` and so on) are out of scope and return `nil` |
| After | `name`, `registryID`, `newBufferWithLength:options:`, `newCommandQueue`, `newLibraryWithData:error:` and so on | REQ-093 to 099; methods of the public `MTLDevice` protocol |

- Capability queries such as `supportsFamily:` answer true only for what is implemented (REQ-093).
- Protocol methods that are not implemented return `nil`/false instead of throwing. Debug builds record which methods were called (to keep observing).

### 3.3 Other objects

| Metal object | Bundle class (proposal) | Vulkan counterpart |
| ------------ | ----------------------- | ------------------ |
| `MTLBuffer` | `VVMetalBuffer` (`NSObject` + the public `MTLBuffer` protocol, MA-38) | `VkBuffer` + `VkDeviceMemory`. Shared and Managed are mapped host-visible and coherent for `contents`; Private is device-local (`contents` is `NULL`). Limit is `maxBufferLength`. Private with initial bytes gives `nil`. `newBufferWithBytesNoCopy:` is emulated by copying (WI-20.003): user memory is copied into a Shared buffer and copied again when a command buffer first uses it (at encode time) and on `didModifyRange:`; `contents` is the user pointer; the deallocator is called on release. Since it is not the same memory, GPU writes are not visible in user memory and CPU writes after encoding are not seen by that command buffer. Pointers that are not page-aligned and Private give `nil` (MA-79, 80) |
| `MTLCommandQueue` | `VVMetalCommandQueue` (`NSObject` + the public protocol, MA-40) | All queues share the device's one `VkQueue`. Submission goes through the device's `VVMetalSubmitter` (a submit lock + one timeline semaphore + one completion thread). Submitted in enqueue order; creation waits when unfinished buffers reach the maximum (default 64) |
| `MTLCommandBuffer` | `VVMetalCommandBuffer` (`NSObject` + the public protocol, MA-40) | `VkCommandBuffer` (from WI-11.006 when encoders attach; until then only a semaphore signal is submitted). Handlers run scheduled → completed on one serial queue per command queue. Device loss is `MTLCommandBufferErrorDeviceRemoved` |
| Blit encoder | `VVMetalBlitEncoder` (`NSObject` + the public protocol, MA-41) | `vkCmdCopyBuffer`, `vkCmdFillBuffer`. Metal's byte fill uses fill only for the 4-byte aligned middle; the leading and trailing 1 to 3 bytes are copied from the device's pattern buffer. Out-of-range commands, buffers of another device and overlapping copies within one buffer are not recorded and are logged |
| (recording) | `VVMetalRecording` | One `VkCommandPool` (TRANSIENT) per command buffer. Memory barriers at the start of recording, between commands and at the end (host read) stand in for Metal's automatic dependency tracking (performance tuning in the NFR-023 stage). Buffers used are held until completion and released with the pool after the completion notice |
| Compute encoder | `VVMetalComputeEncoder` (`NSObject` + public protocol, MA-42) | Collects binding state, updates the descriptor set at dispatch (a pool per encoder, kept until completion) + `vkCmdDispatch`. `setBytes` (4 KiB or less) is copied into the device's upload pool (64 KiB Shared buffers that are reused, T-12) and bound. Usage errors (missing buffer, size over the limit, unsupported command) are logged, and the command buffer is not submitted and ends with `MTLCommandBufferErrorInvalidResource`. A `dispatchThreads:` grid that does not divide evenly runs as up to 8 parts of different sizes (§5.3, WI-29.010) |
| `MTLLibrary`, `MTLFunction` | None — Metal's `_MTLLibrary` and `_MTLFunctionInternal` are used as they are (MA-36, corrected in WI-11.002b) | When creating a pipeline, the function object's `-bitcodeData` (AIR bitcode wrapper) is passed to the converter |
| `MTLComputePipelineState` | `VVMetalComputePipeline` (`NSObject` + public protocol, MA-42) | `VkPipeline` built from the converted SPIR-V (cached per threadgroup size and threadgroup memory lengths, §5.3). One is built at creation with the default size to check that the device accepts it. Failures return `nil` and `MTLLibraryErrorDomain` (converter `UNSUPPORTED` → `Unsupported`, invalid input → `CompileFailure`). Reflection is a subclass of `MTLComputePipelineReflection` built from the argument information the converter reads from AIR (WI-29.010) |

- Whether these objects must also subclass Metal's private base classes (`_MTLCommandQueue`, `_MTLCommandBuffer`, `_MTLCommandEncoder`, `_MTLComputePipelineState` and others, listed in Metal.tbd) was decided by runtime metadata and tests on the VM: none is needed (MA-38, 40, 41, 42; **MU-15** resolved).
- Device loss and GPU errors (T-15) are reported with `MTLCommandBufferStatusError` and an error code (REQ-096).

### 3.4 Vulkan backend

- The Mesa Venus driver `libvulkan_virtio.dylib` goes into the bundle's `Contents/Frameworks` and is used directly through `vk_icdGetInstanceProcAddr` (no Vulkan loader, so other ICD settings have no effect). Built with the existing `mesa/build.sh`.
- One instance, device and queue per device object, created in `-initWithAcceleratorPort:` (corrected in WI-11.003: they must exist at initialization to decide whether to create the device). Without a Vulkan device, `nil` after `[super init]` creates no Metal device (REQ-093, MA-35 and 37).
- The ICD is used without the loader after matching the interface version (5 or later) with `vk_icdNegotiateLoaderICDInterfaceVersion`. The physical device is the first GPU with Vulkan 1.2, timeline semaphore and a compute queue, skipping CPU types (host llvmpipe). A graphics+compute queue family is preferred (WI-15.003, §10.4). An ICD once opened is not `dlclose`d (MA-37).
- `shaderInt64` is enabled when the device supports it (i64 indices in converter output, §5.3). Without it, creating a pipeline whose shader uses Int64 fails (WI-11.007).
- Once the bundle knows of a device loss (`VK_ERROR_DEVICE_LOST` from a submit or a completion wait), it calls no more Vulkan functions (creation, destruction, ending a recording), because Mesa Venus aborts the process when a command is written to a ring marked FATAL (MA-43). Objects that could not be destroyed are reclaimed by the kernel when the process ends (REQ-102).
- Only the release ICD goes into the bundle (the debug ICD keeps build paths). The Mesa license (MIT) goes in as `Contents/Resources/MESA-LICENSE.rst` (NFR-021).

## 4. Allowed processes and safeguards (Q-19, R-18, R-22)

1. Decide whether the process is allowed as the **first thing** in `+allocWithZone:`. Conditions: environment variable `VVMETAL_ENABLE=1`, OS build `24H241` (NFR-022), Metal private interfaces (`MTLDeviceSPI`, the `_limits` layout, `-bitcodeData` of `_MTLFunctionInternal`, WI-11.007), and the kernel service is published. If any is not met, return `nil` without calling Metal, IOKit or Vulkan (MA-18). (WI-14.002) WindowServer cannot be given an environment variable, so it is allowed instead when its executable path is WindowServer's and the kernel service has the `VVMetalWindowServer` property (boot-arg `vvideo_metal_ws=1`) (REQ-116, MA-51). The path comparison comes first, so other processes do not call IOKit. When allowed this way, or with `VVMETAL_OBSERVE=1`, observation logging (`VVMetalObserve`) is installed before the device is created.
2. `-initWithAcceleratorPort:` **calls `[super init]` first**; if initialization after that (the Vulkan device and so on) fails, it returns `nil` and creates no device (MA-35, corrected in WI-11.002). Returning `nil` before the superclass initialization kills the process in `-[_MTLDevice dealloc]` (MA-17). The originally designed "failed device" approach is not used.
3. Bundle code never lets exceptions escape. A device is not created in a state that cannot pass Metal's assertion-terminated checks (MA-21).
4. Allow list (WI-27.004, REQ-125, Q-28): without the environment variable and outside WindowServer, the bundle looks at `/Library/Application Support/VirtioVGA/metal-apps.txt`. Without the file it ends with one lstat (most GUI processes). With it, the file and folder must be owned by root and not writable by group or others (otherwise ignored with an error record); executables under `/System` and bundle IDs starting with `com.apple.` are refused; otherwise the bundle ID line is searched in the file opened with `O_NOFOLLOW` (at most 64 KiB). The result is computed once per process. The decision functions are in `bundle/src/VVMetalAllowList.h` (unit tests `tests/MetalAllowListTests.cpp`), and the list is managed with `packaging/metal-apps.sh`.
5. Before rebooting with a test bundle in `/Library/GPUBundles`, first confirm that processes that are not allowed end with `nil` (CLAUDE.md).

## 5. Shader converter `libvvair2spv` (P12)

### 5.1 Structure

```
function object ─► -bitcodeData ─► AIR bitcode wrapper check (own, MIT) ─► bitcode
                                           │
                                           ▼
                                  LLVM BitReader and Core (static, Apache-2.0 with LLVM exception)
                                           │ llvm::Module
                                           ▼
                                  AIR interpretation: !air.kernel argument table, address spaces, built-ins
                                           │
                                           ▼
                                  SPIR-V generator (own) ─► VkShaderModule   (spirv-val validation only in tests, REQ-101 v2.9)
```

- The input is the AIR bitcode wrapper of a function object created by Metal (MA-36, corrected in WI-11.002b: Metal creates the library for both source and metallib, so the bundle needs no metallib container parser — changed in WI-13.002b: a corrupted metallib makes Metal abort the app on an internal assert (MA-45) and also reaches LLVM, so the bundle checks the metallib before handing it to Metal, user decision 2026-12-04 "add metallib pre-validation"; implemented in WI-13.002b: `VVMetalLibraryCheck` checks the header, section bounds, function entry tags, function type (0 to 8), module wrapper and (for the EXECUTE type) the hash, and the device overrides `newLibraryWithData:`, `newLibraryWithURL:`, `newLibraryWithFile:`, `newDefaultLibrary` and `newDefaultLibraryWithBundle:` to return `nil` and `MTLLibraryErrorDomain` 1 on rejection; formats whose magic is not `MTLB` are left to Metal, MA-47). Every header field, length and offset of the wrapper is checked, and it gets random-input tests (NFR-019). The metallib format (MA-25) is used only to make test inputs.
- Conversion is guarded (`VVMetalConversionGuard`, WI-13.002): over 5 s or over 2 GB of process memory growth, the cause is written as a fault log and the process ends, because LLVM on macOS keeps growing memory instead of stopping on some corrupted bitcode (MA-45, user decision 2026-12-04 "stop it quickly with a bundle guard"). It ends the same single calling process as an LLVM crash (NFR-019 v2.9). — Changed in WI-18.001: time is measured as the CPU time the converting thread used (`thread_info`). Measured by wall clock, it also ended normal conversions slowed by CPU contention when WindowServer converted dozens of pipelines at once (MA-72). A stuck LLVM keeps using CPU or growing memory, so it is still caught (MA-73). If the thread information cannot be read, wall-clock time is used.
- AIR is read with the LLVM libraries (Q-20 A, MA-26). The LLVM used on the VM is decision 2 in §9.
- The converter is a C++ library independent of the kernel and Metal, unit-tested on both Linux and macOS (NFR-024). On Linux it can be tested right away with `llvm-19`.

### 5.2 M7 supported scope (starting from MA-27)

| AIR element | SPIR-V |
| ----------- | ------ |
| Integer and floating-point arithmetic (`add`, `sub`, `mul`, `shl`, `lshr`, `fadd`, `fmul`), comparison (`icmp`), conversion (`zext`), `extractelement` | Corresponding instructions |
| `br`, `phi`, `ret` | Structured control flow (`OpSelectionMerge`, `OpLoopMerge`). Flow that cannot be structured is an error (REQ-101). (WI-16.002) `switch`, `unreachable` and rewriting in §5.7 |
| `load`, `store`, `getelementptr` (address spaces 1, 2, 3) | `StorageBuffer` and `Workgroup` pointers with `OpAccessChain` |
| `@air.wg.barrier` | `OpControlBarrier` |
| Built-in arguments (`air.thread_position_in_grid` and others) | `LocalInvocationId`, `WorkgroupSize`, `WorkgroupId`, `NumWorkgroups` and grid values (§5.3 table, WI-29.010) |
| Other `@air.*` intrinsics, textures and samplers, special floating-point functions | Outside the M7 scope → error naming the element (REQ-101) |

### 5.3 Argument layout principles

This is the mapping fixed in WI-12.006 (`converter/src/spirv/Generator.cpp`). When creating a pipeline the bundle (WI-11.007) fills descriptors and specialization constants as in this table.

| Metal | Vulkan (converter output) | What the bundle does |
| ----- | ------------------------- | -------------------- |
| `[[buffer(n)]]` device buffer (address space 1) | Descriptor set 0, binding n, a `StorageBuffer` variable of type `struct { uint words[]; }` (Block, ArrayStride 4) | Binds the buffer from `setBuffer:offset:atIndex:` n at binding n (with offset) |
| `[[buffer(n)]]` constant buffer (address space 2) | Same, with `NonWritable` on the variable | Same |
| `setBytes:length:atIndex:` | (same binding) | A small buffer made by the bundle (pooled for 4 KiB or less) at binding n |
| `[[threadgroup(n)]]` memory (address space 3) | A `Workgroup` variable `uint[length]`; length is the spec constant with SpecId 100+n (32-bit words, default 1) | `setThreadgroupMemoryLength:atIndex:` n ÷ 4 into SpecId 100+n |
| Threadgroup size | A spec constant composite of SpecId 0, 1, 2 (default 1), decorated `BuiltIn WorkgroupSize` (overrides `LocalSize 1 1 1`) | Dispatch threadsPerThreadgroup into SpecId 0, 1, 2; pipelines cached per size |
| Threadgroup size given to the dispatch (WI-29.010) | SpecId 3, 4, 5 (default 0 = same as SpecId 0, 1, 2). The value of `[[dispatch_threads_per_threadgroup]]` | threadsPerThreadgroup, only for edge parts of the grid. The part's actual size is SpecId 0, 1, 2 |
| `[[thread_position_in_grid]]` | `WorkgroupId × size given to the dispatch + LocalInvocationId`. `GlobalInvocationId` is computed from the part's size and is wrong at the edges | Edge parts use a `VK_PIPELINE_CREATE_DISPATCH_BASE_BIT` pipeline and `vkCmdDispatchBase` (first position of the part) |
| `[[threads_per_grid]]`, `[[threadgroups_per_grid]]` | 32 bytes of push constants (uvec3 at offsets 0 and 16). When 0, derived from `NumWorkgroups` | Set only for a dispatch split into parts; 0 for even grids and indirect dispatch |
| `[[thread_position_in_threadgroup]]` | `BuiltIn LocalInvocationId` | — |
| `[[threadgroup_position_in_grid]]` | `BuiltIn WorkgroupId` | — |
| `[[threads_per_threadgroup]]` | The `WorkgroupSize` spec constant above | — |
| `threadgroup_barrier(mem_flags)` = `@air.wg.barrier(flags, 1)` | `OpControlBarrier Workgroup`, memory scope Workgroup (Device if the device-memory bit is set), semantics AcquireRelease + WorkgroupMemory (bit 2) / UniformMemory (bit 1) | — |

- Pointers: AIR pointers in LLVM 19 are opaque, so they are tracked as "which buffer + byte offset (uint32)", and `load`/`store` work in 4-byte words. Only 32-bit scalars, 64-bit scalars (2 words) and vectors of 32-bit elements are read and written. Narrower types (char, half, short) and accesses not aligned to 4 bytes end with a named error (REQ-101).
- `getelementptr` offsets follow the natural alignment rules of the AIR datalayout (`converter/src/ir/Layout.cpp`; float3 is 16 bytes).
- Converter output may use the `Int64` capability (indices are i64). The bundle enables `shaderInt64` when creating the Vulkan device if the device supports it (WI-11.007, §3.4).
- The bundle builds the descriptor set layout and specialization constants from the converter result's `buffer_mask` and `threadgroup_mask` (the declared `[[buffer(n)]]` and `[[threadgroup(n)]]` indices, WI-11.007). If a buffer the kernel declares is not bound or a threadgroup memory length is missing, the dispatch is not recorded (§3.3).

### 5.4 Draft conversion scope for WindowServer shaders (REQ-118, WI-14.006)

A draft based on analyzing the 198 shaders of WindowServer (SkyLight) and QuartzCore (METAL-ANALYSIS MA-56). It is fixed at the M8 decision. These shaders are used when WindowServer composites with Metal; the first step seen in WI-14.005b (receiving the CPU composite in an accelerated surface, MA-55) needs no shaders.

| Group | Elements | Functions using them (SkyLight / QuartzCore) | SPIR-V / Vulkan counterpart | Proposal |
| ----- | -------- | -------------------------------------------- | --------------------------- | -------- |
| Entry points | Vertex and fragment shaders, stage inputs and outputs, position, interpolation | 32 / 143 | `Vertex` and `Fragment` execution models, `Location`, `BuiltIn Position` | Stage 1 |
| Textures | 2D sampling (`sample_texture_2d`), read and write, size queries, samplers | 23 / 75 sampling, 5 and 5 / 19 and 8 read and write | `OpImageSampleImplicitLod`, `OpImageRead`, `OpImageWrite`, combined image sampler | Stage 1 |
| Types | `half` (f16), conversions (`convert`), 16-bit integers | half 5 / 69, conversions 12 / 45 | `Float16` and `Int16` capabilities (device support to be checked) | Stage 1 |
| Math | `dot`, `fmax` and `fmin`, `sqrt` and `rsqrt`, `saturate` and `clamp`, `mix`, `fma`, `floor`, `ceil` and `fract`, `fabs`, `pow`, `exp`, `log` and `atan2`, `sign` | most functions | `GLSL.std.450` extended instructions, `OpDot` | Stage 1 |
| Fragment only | derivatives (`dfdx`, `dfdy`, `fwidth`), `discard_fragment` | derivatives 3 / at least 5, discard 1 / 0 | `OpDPdx`, `OpDPdy`, `OpFwidth`, `OpKill` or `OpDemoteToHelperInvocation` | Stage 1 |
| Function constants | `normalize_function_constant_predicate`, `is_function_constant_defined` | 8 / 7 | specialization constants | Stage 1 |
| Other textures | 1D, 1D array and 3D sampling, null textures | 5 / 6 | the same image instructions with other dimensions | Stage 2 |
| SIMD and quad | `simd_shuffle_and_fill_down`, `simd_sum`, `quad_shuffle_xor`, `get_simdgroup_size` | 0 / at least 7 | subgroup operations (`GroupNonUniform*`) | Stage 2 |
| Imageblock and tiles | `load/store.implicit_imageblock`, tile functions | 0 / 13 | none | Out of scope (use on x86 unconfirmed) |

- Stage 1 is what SkyLight compositing (`UberComposite*`, `SimpleTexture*`, shadow blur) needs; stage 2 is the rest of QuartzCore. The grouping is based on function names and symbol frequencies, so which functions are actually called must be confirmed by observation once Metal compositing works.
- Render pipelines, render passes and texture objects (REQ-111 and 112) are bundle work outside the converter.

### 5.5 Vertex and fragment stage inputs and outputs (WI-15.004)

The converter's `vvair2spv_convert_function` accepts kernel, vertex and fragment functions (`vvair2spv_convert` takes kernels only). The AIR structure is MA-61. The render pipeline (WI-15.006) converts the vertex function first, then converts the fragment function passing that result's `varyings` (varying names of the user outputs, in Location order) through `vvair2spv_options`.

| Metal | Vulkan (conversion result) | What the bundle does |
| ----- | -------------------------- | -------------------- |
| Vertex function, fragment function | `Vertex`, `Fragment` execution models (entry point `main`). Fragment uses `OriginUpperLeft` | — |
| `[[vertex_id]]`, `[[instance_id]]` | `BuiltIn VertexIndex`, `InstanceIndex` (both include the first vertex/instance, same as Metal) | The draw's start vertex and instance go into `firstVertex` and `firstInstance` |
| `[[base_vertex]]`, `[[base_instance]]` | `BuiltIn BaseVertex`, `BaseInstance` (`DrawParameters` capability) | Device feature `shaderDrawParameters` |
| `[[attribute(n)]]` in `[[stage_in]]` | `Input` variable `Location n` (type as declared in the shader), bit n of the result's `vertex_input_mask` | Vertex descriptor → `VkVertexInputAttributeDescription` (location n) |
| Vertex buffer read with `[[vertex_id]]` | Same as the buffers in §5.3 | §5.3 |
| `[[position]]` output | `Output` variable `BuiltIn Position` | Negative viewport height (Metal normalized coordinates have y up = +1) |
| User outputs (struct fields) | `Output` variable `Location k` (k = order of the vertex function's user outputs), result `varyings[k]` = varying name | Pass `varyings` to the fragment conversion |
| Fragment `[[position]]` | `BuiltIn FragCoord` (upper-left origin, pixel centers at .5, depth, 1/w, same as Metal) | — |
| `[[front_facing]]` | `BuiltIn FrontFacing` (bool) | `frontFacingWinding` → `frontFace` with the same value (with a negative-height viewport the winding matches Metal, checked with render-run) |
| Fragment `[[stage_in]]` fields | `Input` variable, `Location` = index of the same name in the vertex `varyings`. `[[flat]]` → `Flat` (integer inputs are always `Flat`), `center_no_perspective` → `NoPerspective`, `centroid_*` → `Centroid`, `sample_*` → `Sample` (`SampleRateShading`) | — |
| Fragment input not written by the vertex function | No variable if the input is unused (`air.arg_unused`). If used, `VVAIR2SPV_UNSUPPORTED` (Metal does not create the pipeline either) | — |
| `[[color(n)]]` (dual-source `index(i)`) | `Output` variable `Location n` (`Index 1` when i is 1), bit n of the result's `render_target_mask` | Color attachment n |
| `[[buffer(n)]]` | Binding n of descriptor set 0 in the vertex stage and set 1 in the fragment stage (format as in §5.3). Read-only device buffers (`air.read`) are also `NonWritable` | Pipeline layout with set 0 (vertex) and set 1 (fragment) |
| Conversions such as `float(uint)`, `@air.convert.*` | `OpConvertUToF`, `OpConvertSToF`, `OpConvertFToU/S`, `OpFConvert`, `OpUConvert/SConvert` | — |

- A struct return is an LLVM packed struct (`<{...}>`) filled with `insertvalue`, and the output metadata order is the field order. At `ret` each field is taken with `OpCompositeExtract` and stored to its Output variable.
- `flat` inputs use the Vulkan default (first vertex). Which vertex Metal uses was not checked (checked with VM rendering in WI-15.006).
- Not yet supported (`VVAIR2SPV_UNSUPPORTED` with the name): depth, `sample_mask`, point size and clip distance outputs, the `sample_id` input, textures, samplers, math functions, `discard` and half (WI-15.005), bool varyings.

### 5.6 Textures, samplers, math and fragment-only features (WI-15.005)

The AIR forms are in MA-62. The result's `bindings` (kind, binding number, Metal index, image dimension and arrayedness, constexpr sampler value) are what the bundle builds the descriptor set layout from.

| Metal | Vulkan (conversion result) | What the bundle does |
| ----- | -------------------------- | -------------------- |
| `float` and `half` `texture1d`, `texture1d_array`, `texture2d`, `texture2d_array`, `texture3d`, `texturecube` | `UniformConstant` variable of `OpTypeImage` (sampled type float32, format Unknown), binding `32 + n` (per-stage set). `sample` and `read` access are sampled images (Sampled 1); `write` and `read_write` are storage images (Sampled 2; write-only gets `NonReadable`) | `VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE` or `STORAGE_IMAGE`; the image view type comes from the result's dimension and arrayedness; layout GENERAL (§10.4) |
| `sampler` argument `[[sampler(n)]]` | `OpTypeSampler` variable, binding `160 + n` | `VK_DESCRIPTOR_TYPE_SAMPLER`, the VkSampler from `setFragmentSamplerState:atIndex:` n |
| `constexpr sampler` inside the shader | `OpTypeSampler` variable, binding `176 + k` (k = order in the module), with the AIR value `[2 x i64]` in the result | Decode with `vvair2spv_decode_constant_sampler` (same numbering as `MTLSamplerDescriptor`), create a VkSampler and bind it |
| `t.sample(s, uv[, offset][, bias/level/min_lod_clamp])` | `OpSampledImage` + `OpImageSampleImplicitLod` (fragment, `Bias`) or `ExplicitLod` (level, and LOD 0 outside fragment), `ConstOffset`, `MinLod` (`MinLod` capability). Half results go through `OpFConvert` | LOD 0 outside fragment is the Metal rule. `shaderResourceMinLod` |
| 1D array sample (array index) | Coordinate `(x, float(index))` | — |
| `t.read(uint2/ushort2[, lod])` | `OpImageFetch` (`Lod`) for sampled images, `OpImageRead` (LOD 0 only) for storage images | `shaderStorageImageReadWithoutFormat` |
| `t.write(value, coord)` | `OpImageWrite` (half values widened to float, LOD 0 only) | `shaderStorageImageWriteWithoutFormat` |
| `get_width`, `get_height`, `get_num_mip_levels` | `OpImageQuerySizeLod`, `OpImageQuerySize`, `OpImageQueryLevels` (`ImageQuery` capability) | — |
| Math (`fabs`, `floor`, `ceil`, `fract`, `trunc`, `round`, `rint` (WI-20.007, `RoundEven`), `sqrt`, `rsqrt`, `exp`, `exp2`, `log`, `log2`, `sin`, `cos`, `tan`, `sign`, `fmin`, `fmax`, `pow`, `powr`, `atan2`, `step`, `clamp`, `mix`, `fma`, `smoothstep`, `saturate`, including `fast_` variants) | `GLSL.std.450` (`saturate` is `FClamp(x, 0, 1)`), `dot` → `OpDot`, `any`/`all` → `OpAny`/`OpAll` | — |
| `dfdx`, `dfdy`, `fwidth` (fragment only) | `OpDPdx`, `OpDPdy`, `OpFwidth` | — |
| `discard_fragment()` (fragment only) | `OpDemoteToHelperInvocation` (`SPV_EXT_demote_to_helper_invocation`) | `shaderDemoteToHelperInvocation` (Vulkan 1.3) |
| bool vector → number (`float3(bool3)`) | `OpSelect(b, 1, 0)` | — |
| 8- and 16-bit reads from buffers (`bool`, `char`, `ushort`, `half`, vectors up to 4) | Read the word holding the element, shift, narrow with `OpUConvert` (`OpBitcast` for half) | `shaderInt8`, `shaderInt16`, `shaderFloat16` |
| Compute `ushort`/`ushort2` built-ins | Narrow the uint value with `OpUConvert` | `shaderInt16` |
| Function constants | Not accepted (an unspecialized module ends with `VVAIR2SPV_UNSUPPORTED` naming them). Bitcode of a function specialized by Metal with `newFunctionWithName:constantValues:` has the constants folded and is inlined into one function (MA-62) | Pass the bitcode of the specialized function object |
| (WI-16.003) Integer textures `int`, `short`, `uint`, `ushort` | Sampled type 32-bit integer (`int` and `short` use a signed `OpTypeInt 32 1`, to match SINT image formats); results and written values are `uint4` or `int4` (signed values through `OpBitcast`, 16-bit narrowed or widened) | A view of the integer format (`RGBA8Uint` etc.), no filtering |
| (WI-16.003) Number → bool (`@air.convert.u.i1.f.f32` etc.) | Floats `OpFUnordNotEqual` (NaN is true), integers `OpINotEqual`, compared with 0 | — |
| (WI-16.003) Integer `min`, `max`, `clamp`, `abs` (`@air.min.s.i32` etc.) | `GLSL.std.450` `SMin`, `UMin`, `SMax`, `UMax`, `SClamp`, `UClamp`, `SAbs` (signedness from the `s` or `u` in the name; unsigned `abs` is the value itself) | — |
| (WI-16.003) `unpack_unorm4x8_to_float` etc., `pack_float_to_snorm4x8` etc. (4x8 and 2x16, unorm and snorm) | `GLSL.std.450` `Unpack*` and `Pack*` (half widened to or narrowed from float) | — |
| (WI-16.003) `ushort` `vertex_id`, `instance_id`, `base_*`, `thread_index_in_threadgroup` (`uint` and `ushort`), `threadgroups_per_grid` | Read the uint built-in (`VertexIndex` etc., `LocalInvocationIndex`, `NumWorkgroups`) and `OpUConvert` for ushort | `shaderInt16` |
| (WI-16.003) Vertex output `[[point_size]]`, fragment input `[[point_coord]]` | `PointSize`, `PointCoord` (both with an upper-left origin) | Point topology |
| (WI-16.003) Pointer `bitcast` within one address space | Pass the base memory and offset through (no instruction) | — |
| (WI-17.003) `sample` on `texture3d` (`@air.sample_texture_3d.*`, QuartzCore 3D LUT) | The same `OpImageSample*` as 2D (float3 coordinates, constant int3 offset) | A 3D image view |
| (WI-17.003) `fmin3`, `fmax3`, `fmedian3` | Chained `GLSL.std.450` `FMin` and `FMax` (median = max(min(a, b), min(max(a, b), c))) | — |
| (WI-17.003) `dfdx`, `dfdy`, `fwidth` of half values | Widen to float, differentiate, narrow (SPIR-V derivatives take 32-bit floats only) | — |
| (WI-17.003) Several arguments taking the same built-in input (`[[position]]` etc.) | Share one input variable (Vulkan allows only one input variable per BuiltIn) | — |

- (WI-27.008) Depth textures `depth2d` and `depth2d_array<float>` are image types with Depth 1; `sample_compare_depth_2d` becomes `OpImageSampleDref*` (the compare function is the sampler's compareOp, set by the bundle from `compareFunction` and the constant sampler's `compare_func`), `sample_depth_2d` is the x of a sample, and `read_depth_2d` is the x of `OpImageFetch`. AIR depth functions have an extra `i32 1` after the sampler. Gradient sampling `sample_texture_2d_grad` (texture, sampler, coordinate, dPdx, dPdy, min_lod_clamp, i1, offset, i32) is `OpImageSampleExplicitLod` + Grad.
- (WI-27.008) 8- and 16-bit writes to buffers: if the whole value is a multiple of 4 bytes and 4-byte aligned (`uchar4`, `half2`, `half4`) it is packed into words and stored directly; otherwise only its own bytes in the containing word change (device and threadgroup memory clear with an atomic and and insert with an atomic or; local variables read, modify and write). Other threads writing other elements of the same word at the same time do not erase each other. LLVM `freeze` is a value copy (WI-27.003).
- Framebuffer fetch (reading `[[color(n)]]` in a fragment function, WI-27.007 cancelled) is not accepted (`VVAIR2SPV_UNSUPPORTED` with the name). Integer textures were added in WI-16.003, function calls and local variables in WI-17.001 and 002 (§5.8). For non-constant sample offsets, the SPIR-V `Offset` operand is allowed only on gather instructions in Vulkan (VUID-RuntimeSpirv-Offset-10213), so only samples with the LOD fixed at 0 are handled, by adding offset ÷ texture size to the coordinate (WI-29.010b). Binding a pixel-coordinate sampler to such a shader ends the command buffer with an error. Other LODs are not accepted because the mip level selection would change (WI-17.003).
- Sampling, reading, writing and size queries of 2D array, cube, 3D and 1D textures (except cube reads and writes) and four-texel `gather` are accepted (WI-29.010b). The array index becomes the last coordinate component. The `[[depth]]` output of a fragment function is `FragDepth`.
- For constexpr samplers only the `less` compare function was observed; values for other compare functions are rejected.

### 5.7 Structured control-flow rewriting (WI-16.002)

SPIR-V (Shader) accepts only structured control flow (§2.11). Among the flow the Metal compiler leaves, a short-circuit `a || b` (`TimgXc_Ialp` in MA-65), `switch`, and a break inside a selection arm cannot be carried over as is, and were errors up to WI-15. Rewrites that keep the meaning (`CfgRewrite`) sit before and after structuring (`Structurizer`).

| Step | What it does | Shapes it fixes |
| ---- | ------------ | --------------- |
| Normalization (always) | Drop duplicate phi entries from the same predecessor; redirect branches to blocks ending in `unreachable` to another branch; merge several `ret` blocks into one (return value as a phi); when a loop has several exit targets, use one exit block with a selector phi plus dispatch blocks (`icmp`, `br`), inner loops first | Early returns, loops mixing break and return, the unreachable default target of a `switch` that covers every case |
| Tail duplication (when structuring reports it) | Duplicate the blocks dominated by the target of an edge into the middle of another construct, and send only that edge to the copy. Up to 4096 instructions at a time | Short circuits, `switch` case fallthrough, a branch into the other arm |
| Break collection (when structuring reports it) | Redirect break edges inside a loop to a collector block before the continue block; the collector leaves or goes to continue by a flag (phi). Cases leaving through a `switch` are split with a forwarding block | A break inside a selection arm (immediate post-dominator outside the loop) |
| SSA repair (after rewrites) | For each value whose definition no longer dominates a use, phis at the iterated dominance frontier (`OpUndef` on paths without a definition) | Values on the paths the rewrites created |

- When structuring fails at a place a rewrite can fix, the rewrite is applied and structuring starts over from the function. Up to 64 rewrites, and the function may grow to 4 times its size plus 1024 instructions. Beyond that it is `VVAIR2SPV_UNSUPPORTED` with the reason.
- `switch` becomes `OpSelectionMerge` + `OpSwitch` (case literals at the selector width, unsigned). Cases that go straight to a loop's header, merge or continue get a forwarding block, so they break or continue from inside the case construct.
- Irreducible flow, a selection whose every branch is `unreachable`, and a pointer value crossing rewritten flow stay errors.
- Functions that need no rewrite produce the same output (the SPIR-V of the existing fixtures is byte-identical to before WI-16.002, MA-66).

### 5.8 Inlining function calls (WI-17.001)

The Metal compiler inlines most functions but leaves `noinline` functions (such as `apply_color_opcode_noinline` in the QuartzCore UberShader) and large functions as calls (MA-68). Emitting them as separate SPIR-V functions would mean tracking pointer arguments (buffers, textures, samplers, local variables) across function boundaries, so before generation every call is inlined into the entry function at the IR stage. No LLVM inlining library (TransformUtils) is added (the bundle size and the VM's LLVM build stay as they are).

| Step | What it does |
| ---- | ------------ |
| Reading | The reader reads into `ir::Module::functions` the functions in the module reachable from the entry function (also through other functions) that have a definition and are not `@air.*` or `@llvm.*` |
| Preparing a callee | First inline the calls inside it, then structure the function on its own (normalization and rewrites of §5.7). It becomes a structured region with one entry and one `ret`, so putting it into the caller does not break structure. Without structuring first, early returns in the callee become branches to the whole rest of the caller |
| Inlining | Split the block at the call, duplicate the prepared function's blocks and instructions with the arguments replaced by the actual values, and turn `ret` into a branch to the following block plus the return value (phi) |
| Errors | Recursive calls (`recursive call to <name>`), more than 2^18 instructions after inlining. Functions outside the module and indirect calls give `call to <name> is not supported` at generation |

- Added to the structuring rewrites (§5.7): when a shared tail is larger than 256 instructions, it is fixed with a join block J instead of duplication. Edges into the shared target s (immediate dominator P, P's immediate post-dominator M), and edges from inside P's construct outside s to M, are gathered into J, and J goes to s or M by a flag (phi). This is the same as turning a short circuit `if (a || b) { large body }` into `t = a || b; if (t) { body }`. The body of the inlined UberShader was over 4000 instructions (MA-69).
- (WI-17.002) Local variables `alloca` (address space 0, constant element count): become `Function` variables holding word arrays (at the start of the entry block), and loads, stores and `getelementptr` are handled with the same base memory + byte offset as buffers and threadgroup memory. By-reference arguments (`thread T &`), arrays with dynamic indexes and structs fall here. More than 16 KB, or a variable element count, is an error. `llvm.lifetime.*` is ignored.
- Structuring re-analyzes the flow only when the flow changed, and checks dominance with pre/post numbers of the dominator tree. Converting the inlined `Xgc` takes about 2.2 s → 0.6 s in a Linux release build (MA-69).

### 5.9 Compute atomics and SIMD-group functions (WI-27.001, REQ-120)

The list to add, decided from device support and usage counts (METAL-ANALYSIS MA-109). The order follows usage counts, and anything the device does not support is refused with its name (REQ-101).

| Group | AIR calls | SPIR-V and Vulkan mapping | Where |
| ----- | --------- | ------------------------- | ----- |
| Integer atomics (32-bit) | `air.atomic.{global,local}.{add,sub,min,max,and,or,xor}.{u,s}.i32`, `xchg`, `cmpxchg.weak`, `load`, `store` | `OpAtomicIAdd`, `ISub`, `SMin`/`UMin`, `SMax`/`UMax`, `And`, `Or`, `Xor`, `Exchange`, `CompareExchange`, `Load`, `Store`. Scope Device for device memory and Workgroup for threadgroup memory, relaxed semantics (0) | WI-27.002 |
| Floating-point atomics | `air.atomic.global.{add,sub}.f32` | The device lacks `VK_EXT_shader_atomic_float`, so an `OpAtomicCompareExchange` loop (bit casts) is used. It is a helper function after the entry function (one per base memory, arguments are the word index and the value bits) so the entry function's block structure does not change. Exchange is `OpAtomicExchange` | WI-27.002 (user decision "add it with a compare-exchange loop" (비교-교환 반복으로 넣음)) |
| 64-bit atomics | (not used in system libraries) | The device supports them (`Int64Atomics`). Added if a use is found | — |
| SIMD built-ins | `thread_index_in_simdgroup`, `simdgroup_index_in_threadgroup`, `threads_per_simdgroup`, `simdgroups_per_threadgroup`, `get_simdgroup_size` | `SubgroupLocalInvocationId`, `SubgroupId`, `SubgroupSize`, `NumSubgroups` | WI-27.003 |
| SIMD reductions and scans | `simd_{sum,product,max,min,and,or,xor}`, `simd_prefix_{inclusive,exclusive}_sum` | `OpGroupNonUniform{FAdd,IAdd,FMul,…}` Reduce, InclusiveScan, ExclusiveScan | WI-27.003 |
| SIMD data movement | `simd_shuffle`, `_down`, `_up`, `_xor`, `simd_broadcast`, `_first`, `simd_shuffle_and_fill_{down,up}` | `OpGroupNonUniformShuffle`, `ShuffleDown`, `ShuffleUp`, `ShuffleXor`, `Broadcast`, `BroadcastFirst`; fill is a combination of shuffle and select | WI-27.003 |
| SIMD votes | `simd_any`, `simd_all`, `simd_ballot`, `simd_is_first` | `OpGroupNonUniformAny`, `All`, `Ballot`, `Elect` | WI-27.003 |
| quad | `quad_shuffle*`, `quad_sum` and others, `thread_index_in_quadgroup` | `OpGroupNonUniformQuad*`, clustered reduce (4), lane id & 3 | WI-27.003 |
| Barrier | `air.simdgroup.barrier` | `OpControlBarrier` with Subgroup scope | WI-27.003 |

- Compare-exchange (`cmpxchg.weak`) returns the old value and writes the old value to the expected pointer (the caller compares the old value with the expected value to decide success, confirmed in test kernel IR). Only relaxed order is accepted, and the scope follows the memory kind (Device for device memory, Workgroup for threadgroup memory). 64-bit atomics are refused with their names.
- `threadgroup` variables declared inside kernels (AIR address space 3 globals) become Workgroup word arrays the size of the held type (added together in WI-27.002, because atomic variables are often declared that way).
- SIMD width (decided in WI-27.003): Metal code often assumes a width of 32. If the device supports `subgroupSizeControl` and 32 is within [min, max] for the compute stage, **all** compute pipelines get `requiredSubgroupSize=32` and `threadExecutionWidth` answers 32 (different widths per pipeline would confuse code that picks threadgroup sizes). `computeFullSubgroups` is not set (in Metal too, the last SIMD group is partial when the threadgroup is not a multiple of the width). On devices without it the device size is reported. `shaderSubgroupExtendedTypes` is enabled for SIMD functions on half and short values.
- Shuffle functions compute a lane index and become a single `OpGroupNonUniformShuffle`. Out-of-range lanes keep their own value as in Metal (the upper delta lanes of `simd_shuffle_down`, the lower delta lanes of `simd_shuffle_up`, within 4 lanes for quads). `simd_shuffle_and_fill_{down,up}`(data, filling, delta, modulo) moves within groups of modulo lanes and fills overflow positions from the same position lane of filling (two shuffles and a select).
- Quad built-in arguments: `thread_index_in_quadgroup` = subgroup lane & 3, `quadgroup_index_in_threadgroup` = threadgroup index >> 2, `quadgroups_per_threadgroup` = threadgroup threads / 4. Quad reductions and votes are clustered reduces with cluster size 4.
- Not accepted: functions used by one library or fewer such as rotations other than `simd_shuffle_rotate_*`, `quad_is_first` and `quad_active_threads_mask`, and SIMD built-in arguments in vertex and fragment stages (refused with their names).
- imageblock and tile functions stay out of scope (§5.4).

### 5.10 Pointer tracking and linked functions (WI-29.010b, REQ-132, MA-137)

SPIR-V Logical addressing has no pointer values. The converter splits a pointer into a **root (buffer or threadgroup argument, global variable, local variable) + a uint byte offset**.

| Use | Handling |
| --- | -------- |
| `getelementptr`, bitcast, `phi`, `select`, `p < end` comparison | With one root, only the offset is computed as a uint. Null is one offset value that never occurs |
| Pointers with several roots (a different buffer per condition) | The memory (a number) travels as a value too, and loads and stores go through helper functions that switch on it. Atomics and 8- and 16-bit stores are not accepted. Local variables chosen this way become Private variables |
| Structs holding pointers (including texture and sampler bundles) | Not created as values; extraction traces back to the inserted value |
| Pointers stored in local variables | The 8-byte slot holds the offset and the number. Root candidates come statically from the instructions that write the slot |
| Constant arrays in a shader (address space 2 globals) | A Private word array with an initializer |
| Pointers read from buffers (argument buffers) | Not accepted through 0.15.0. From 0.16.0 handled as device addresses (`PhysicalStorageBuffer`) (§5.11) |

- An app may leave a buffer argument unset when the shader chooses between it and other memory. The bundle binds a 4 KiB zero-filled buffer instead. Unused arguments (`air.arg_unused`) need no binding. Any other missing buffer is still a command buffer error.
- Linked functions: `<name>.MTL_VISIBLE_FN_REF` calls are resolved from `linkedFunctions` (`functions`, `privateFunctions`) of the compute pipeline descriptor; their bitcode is read along and inlined. A missing one is refused by name. Function tables (calls chosen at run time) are supported from 0.16.2 through a branch on the function number (§10.8, MA-168).
- For a selection inside a loop whose immediate post-dominator is reached only through the next iteration, the merge block is the block where the two branches meet within one iteration (§5.7).

### 5.11 Textures, fragment inputs and outputs, and argument buffers for apps (WI-30.005, REQ-136, MA-147)

| Metal | AIR (observed) | Vulkan (converted) |
| ----- | -------------- | ------------------ |
| `texturecube_array` | `air.sample_texture_cube_array` (array index after the float3 coordinate), `air.get_*_texture_cube_array` | `Cube` + Arrayed, coordinate `(x, y, z, index)`, `SampledCubeArray` (`imageCubeArray`) |
| `texture_buffer` | `air.read_texture_buffer_1d`, `air.write_texture_buffer_1d`, `air.get_width_texture_buffer_1d` (no LOD operand) | Image with `Dim Buffer`, texel buffer descriptor. `dimension` in the result is 5 |
| `texture2d_ms`, `depth2d_ms` (and arrays) | `air.read_texture_2d_ms` (coordinate, sample index), `air.read_depth_2d_ms`, `air.get_num_samples_*` | Image with MS 1, `OpImageFetch … Sample`, `OpImageQuerySamples`. `multisampled` in the result is 1 |
| `[[sample_id]]`, `[[sample_mask]]` input and output | `air.sample_id`, `air.sample_mask_in`, `air.sample_mask` | `SampleId` (`SampleRateShading`), `SampleMask` (first element of a uint array) |

**Argument buffer approach: Q-37 A (device addresses and resource indices). Implemented in WI-30.009 and 010 (0.16.0, MA-148).**

- In AIR an argument buffer argument is `air.indirect_buffer` and its content is an ordinary struct. A buffer, texture or sampler slot is 8 bytes; constants keep their own size and alignment. The shader loads a pointer (address space 1 or 2) from the slot.
- The bundle defines what a slot holds: a 64-bit device address for a buffer (`bufferDeviceAddress`), an index into a descriptor array for a texture or sampler (lower 32 bits).
- Converter: the argument itself stays an ordinary buffer binding. A pointer loaded from it becomes a `PhysicalStorageBuffer` address when used as memory, and an index into the runtime descriptor arrays in set 2 (sampled images, storage images, samplers, texel buffers) when used as a texture or sampler. The dimension, sampled type and access of the image come from the name and operands of the `air.*` function that uses it. Indices can differ per thread, so they are decorated `NonUniform`.
- Rejected with a named error: choosing between buffer pointers loaded from different slots, and argument buffers with indirect command buffers, function tables or acceleration structures.

All needed Vulkan features are supported by the guest device (`tests/metal/vkcaps`): `textureCompressionBC`, `imageCubeArray`, `depthClamp`, `fillModeNonSolid`, `sampleRateShading`, `alphaToOne`, `occlusionQueryPrecise`, sample counts 1, 2, 4 and 8 (integer color 1 only), depth and stencil resolve, `bufferDeviceAddress`, `runtimeDescriptorArray`, partially bound, update after bind, non-uniform indexing.

### 5.12 Multiple viewports, layered rendering and tessellation (WI-32.006, REQ-139, MA-170)

| Metal | AIR (observed) | Vulkan (converter and bundle) |
| ----- | -------------- | ----------------------------- |
| `[[viewport_array_index]]` output and input | `air.viewport_array_index` | `ViewportIndex` (`ShaderViewportIndex`); viewports and scissors use `*_WITH_COUNT` dynamic state, up to 16 |
| `[[render_target_array_index]]` output and input | `air.render_target_array_index` | `Layer` (`ShaderLayer`); attachments are 2D array views over `renderTargetArrayLength` layers from the slice, `layerCount` |
| Post-tessellation vertex function | entry metadata `air.patch` (`triangle` or `quad`, control point count), arguments `air.position_in_patch` and `air.patch_id` | TES (`Triangles` or `Quads`; partition and winding from the pipeline descriptor), `TessCoord` |

The vertex stage of a tessellation pipeline is three shaders. The converter builds the first two for each pipeline (`vvair2spv_tessellation_shaders`, `converter/src/spirv/TessShaders.cpp`).

1. Pass-through vertex shader: passes stage_in control point attribute n (vertex input Location n, from PerPatchControlPoint buffers of the vertex descriptor) unchanged as 32-bit values in a uvec4 at Location n+1, and (vertex index / vertices per patch, instance index) at Location 0. Vertices per patch is the function's control point count when it has stage_in control points, otherwise 1.
2. Pass-through control shader (output vertices = vertices per patch): copies the control point attributes; invocation 0 reads the half factors from the factor buffer (set 0 binding 31), applies the step function, `maxTessellationFactor` and pow2 rounding, and writes `TessLevel`. As Patch outputs it writes (patch index, instance index) (Location 0) and per-patch attributes (Location n+1). Per-patch attributes (PerPatch buffers) are read as 32-bit values from set 0 binding = buffer index at `patch index × stride + offset`. Push constants are the factor buffer offset, instanceStride and the patch index base.
3. The converted TES reads `patch_id`, `instance_id` and per-patch attributes from Patch inputs, and turns calls to the control point function `<type>.MTL_CONTROL_POINT_FN(index, stage_in)` into reads of the control point input arrays.

Draws map as follows.

| Metal | Vulkan |
| ----- | ------ |
| `drawPatches` | `vkCmdDraw(patchCount × vertices per patch, instances, patchStart × vertices per patch, baseInstance)`; patch index = vertex index / vertices per patch |
| `drawIndexedPatches` (control point index buffer) | `vkCmdDrawIndexed` (index type from `tessellationControlPointIndexType`, firstIndex = patchStart × vertices per patch). The vertex index is the control point index, so patch index = `PrimitiveId + patchStart` (push constant) |
| Indirect `drawPatches` | Only with one vertex per patch: `MTLDrawPatchIndirectArguments` has the layout of `VkDrawIndirectCommand` |
| Patch commands in indirect command buffers | Replayed through the methods above |

Refused: patch index buffers, indirect indexed patch draws, indirect draws with stage_in control points, per-patch attribute formats that are not 32-bit, stage_in field types that are not 32-bit (half and so on), factor scaling (`tessellationFactorScaleEnabled`).

## 6. Test plan

| Acceptance criterion | Test | WI |
| -------------------- | ---- | -- |
| AC-14 | `vvideo_metal` off: 2D regression (mode switching, sleep), `vk_check` | WI-10.004, WI-13.003 |
| AC-15 | Extended `mtlprobe`: 1 device in an allowed process, 0 in processes that are not allowed and in WindowServer | WI-11.002, WI-13.001 |
| AC-16 | A test app comparing the results of the four reference kernels (`tests/metal/kernels/`) with CPU values | WI-11.007, WI-13.001 |
| AC-17 | Converter random input and truncated metallibs (ASan, UBSan), errors for unsupported kernels | WI-12.002, WI-12.007, WI-13.002, WI-13.002b |
| AC-18 | Resource counts and 2D and Vulkan behavior after repeated test-app kills and `vvctl reset` | WI-10.003, WI-13.002 |

- All hardware tests run on SIP 0x203 test VMs (overlay). The bundle is not installed on the original VM.
- Converter unit tests also run on the Linux host for fast iteration.

## 7. Sources and licenses

- All code that goes into the MIT repository is written by us. Decompiled code from Apple binaries and Venera and NullMoth materials are not used (NFR-017, NFR-020).
- LLVM (Apache-2.0 with LLVM exception) is linked statically and its license text is included in the bundle (NFR-021). Mesa (MIT) stays as patches, as before.
- Only private interfaces recorded in METAL-ANALYSIS with how they were confirmed are used.

### 7.1 External components and licenses (NFR-021, compiled in WI-12.001)

| Component | Version | License | Where used | In the shipped product |
| --------- | ------- | ------- | ---------- | ---------------------- |
| Mesa Venus (`libvulkan_virtio.dylib`) | 26.2.8 + repository patches | MIT | Bundle `Contents/Frameworks` (WI-11.003) | Yes. `Contents/Resources/MESA-LICENSE.rst` included |
| Vulkan-Headers | vulkan-sdk-1.4.363.0 | Apache-2.0 OR MIT | Headers only, when compiling the bundle and test tools | No (only header definitions used) |
| LLVM (BitReader, Core and their 8 dependency libraries) | 19.1.7 (Debian `llvm-19-dev` on Linux; the VM builds the same version statically with `converter/llvm/build-llvm.sh`, WI-12.001b) | Apache-2.0 WITH LLVM-exception | The converter's AIR reading (from WI-12.003) | Yes (static link, libraries 11.7 MB, linked bundle binary 6.7 MB, WI-11.007). It goes into the bundle as `Contents/Resources/LLVM-LICENSE.TXT`. All linked code is LLVM's own; `third-party` (benchmark, unittest) is not linked |
| SPIRV-Tools (`spirv-val`) | Debian 2025.1~rc1 | Apache-2.0 | Only to validate converter output in Linux tests (`converter/build.sh`) | No. Not used at run time (REQ-101 v2.9, decided in WI-12.007) |
| SPIR-V constants | SPIR-V specification (unified) | Public specification | Only the needed values defined directly in `converter/src/spirv/Spirv.hpp` | Not external code |

- The converter `libvvair2spv` (`converter/`) is written by us in C++17, with a C public API (`converter/include/vvair2spv/vvair2spv.h`). There are no GPL or LGPL components.

## 8. Unknowns and risks

| ID | Content | Impact | Handled in |
| -- | ------- | ------ | ---------- |
| MU-12 | The type and value of `-featureProfile` and how to fill the limits `initLimits` requires — resolved (MA-30 to 32). Remainder: whether a valid value other than 0 exists, and how 0 affects feature queries | Low | WI-11.002 |
| MU-13 | The calling convention of the K1' user client type 5 — partly confirmed (MA-33). Not investigated further since K2 is finalized | None | — |
| MU-15 | Whether buffers, queues, command buffers, encoders and pipelines must subclass Metal's private base classes, and their SPI — resolved: none is needed (MA-38, 40, 41, 42) | None | WI-11.004 to 11.007 |
| MU-17 | The condition under which the Metal validation layer drops our device (MA-39) | Medium. With the validation layer on, app developers see no device | Resolved (WI-29.011, MA-138): in validation mode `-_deviceWrapper` returns an `MTLDebugDevice` (`VVMetalValidation`). Shader validation is not supported and hides the device |
| MU-16 | How Metal treats a device marked as failed in initialization (§4-2) — resolved (MA-35) | None | WI-11.002 |
| R-22 | A bundle defect spreads across the system | High | §4 safeguards, tests on overlays only |
| T-15 | 2-second host GPU limit. Through Metal too, a terminated job ends as successful and the loss shows up as `DeviceRemoved` on the next command buffer. Each run leaves 1 zombie context in the kernel (reclaimed on a device reset, MA-43) | Medium | Keep test kernels short, VULKAN.md guidance. After a loss the bundle calls no Vulkan (§3.4) |
| — | Bundle size grows with static LLVM (tens of MB expected, not measured) | Low | Measured in WI-12.001 |

## 9. Decisions (M6, user decisions 2026-12-04)

1. **Kernel interface: K2 finalized (user decision 2026-12-04 "finalize K2", WI-11.002d)**. K2 has been confirmed up to device creation by overriding `-initLimits` (MA-32) and needs no kernel work. K1' was not chosen because it needs the 600-byte type 5 response struct and the conventions after it worked out (MA-33). Background before the decision: the design was based on K2. Early in P11, the derived WIs WI-11.002c "device SPI investigation (MU-12, K2)" and WI-11.002d "user client type 5 convention investigation (MU-13, K1')" (3 man-days each) run side by side, and their results decide between K2 and K1', updating this document and REQ-092. K1 is excluded because it does not fit the source policy.
2. **LLVM on the VM (user decision "partial static build from source")**: From `llvm-project-<version>.src.tar.xz` (version and SHA256 pinned; the download is approved again in that WI), build only the needed libraries such as Support, Core, BitReader and BitstreamReader statically on the VM (derived WI-12.001b, 2 man-days). There are no official macOS x86_64 binaries (MA-26).
3. **Go/no-go (user decision "conditional go")**: Do P10 (kernel service) and WI-11.002c and WI-11.002d first. Their results decide the approach and whether to continue with the rest of P11.

## 10. WindowServer compositing design (M8 material, WI-14.007)

A design draft after the P14 investigation (METAL-ANALYSIS MA-51 to 56). Whether and how far to implement it follows the M8 decision (WI-14.007 decision material, Korean).

### 10.1 The path WindowServer goes through

```
WindowServer (platform binary, sandbox, _windowserver)
 ├─ accelerator service user client type 0 ── accelerated surfaces (public header IOAccelSurfaceConnect.h)   ← kernel only, no bundle
 │    SetIDMode → SetShapeBackingAndLength and SetShape → Write/ReadLock (IOAccelSurfaceInformation) → Flush
 ├─ accelerator service user client type 4 ── selectors 4, 7 and 8 on every display update (protocol unknown)
 └─ Metal.framework → VirtioMetal.bundle (blocked by AMFI; the test VM uses amfi_get_out_of_my_way=1)
      └─ Venus transport: the sandbox blocks the VirtioGpuRender user client → must move to the accelerator service
           └─ Metal compositor (presumably CompositorMTL): selection conditions unknown. 198 shaders (§5.4), textures, IOSurface, display pipe needed
```

(Observed in WI-23.001 to 003) The Metal compositor turns on but finds no display pipe, and screen-size compositing leaves our device after login. Answering types 0 and 4 changed nothing. Implementation candidates and judgements are in §10.6.

### 10.2 Component design (draft)

| Component | Design | Basis | Open points |
| --------- | ------ | ----- | ----------- |
| Kernel: accelerated surfaces (type 0) | The type 0 user client of `VVMetalAccelerator` takes the surface ID and mode, the backing (user address given by WindowServer, row length, length) and the shape region, and answers locks with `IOAccelSurfaceInformation`. For the display surface that gets no backing, the framebuffer (or shared memory made by the kernel) is mapped into WindowServer's address space and its address returned. On flush the contents go to the display resource | public headers, MA-54 and 55 | how to provide the display surface memory (mapping method, on mode switches), how flush relates to the existing 2D updates. Judged not to implement (§10.6 H1) |
| Kernel: type 4 | Keep refusing as now until there is a basis | MA-55 | role unknown; only black-box experiments (NFR-020 v3.3). Answering with success leaves screen compositing unchanged (MA-93, §10.6) |
| Kernel: Venus transport | Give `VVMetalAccelerator` a Venus user client type (a number not overlapping 0 to 5) doing the same as `VirtioGpuUserClient`, so it passes the sandbox. Access: Q-15 plus `_windowserver` with the enabling condition (WI-14.004) | MA-53, MA-54 | need to confirm the sandbox decides by the providing service (MU-19); the Mesa backend must find this service |
| Bundle | WindowServer allowance (WI-14.002), graphics objects (textures, IOSurface textures, samplers, render pipelines and encoders, drawables) | REQ-111 to 113, MA-52 | whether `MTLIOAccel*` base classes are needed (R-25), feature query answers (REQ-119) |
| Converter | §5.4 stage 1 | MA-56 | which shaders are actually called |
| Enabling and recovery | `vvideo_metal_ws=1`, AMFI off, SSH and host copy recovery | REQ-116 and 117, MA-53 | whether AMFI off is acceptable for real use (user) |

### 10.3 Tests

- Only on test VMs, checking the host copy and SSH recovery first at every stage (NFR-025).
- Stage verdicts: device created (WindowServer log) → APIs WindowServer calls (observation log) → compositor selection (SkyLight log) → display shown (AC-19, 20) → same as M7 when off (AC-21) → recovery from errors and resets (AC-22).

### 10.4 Textures and IOSurface textures (WI-15.003)

| Item | Design | Basis and cost |
| ---- | ------ | -------------- |
| Image | Every texture is a `VkImage` (optimal tiling) in device-local memory. The layout is always `GENERAL`, so it is not tracked. At creation an `UNDEFINED → GENERAL` barrier is submitted without waiting (later submissions come after it in queue order; the barrier's second scope is `ALL_COMMANDS`). Commands are separated by the recording's global memory barriers | Simplicity first. `GENERAL` turns compression off on some devices, so it is revisited in the performance stage (NFR-023) |
| Types and formats | 2D, 2D array, cube, 3D (WI-19.001), 1D and 1D array (WI-22.003: `VK_IMAGE_TYPE_1D` with 1D and 1D array views, height 1, not render targets, views and copies between 1D and other types refused, shaders convert only `sample`). The format table has 46 color formats (8-, 16- and 32-bit normalized, integer and float, sRGB, packed formats) and 4 depth/stencil formats. No compressed, A8, YUV or Depth24 formats. Color formats are created `MUTABLE_FORMAT` so views can use another format with the same texel size | MA-58 (BGRA8, RG8), MA-60 |
| Usage | Transfer is always on. Sampling and attachment are always on when the device supports them (`nil` if requested but unsupported). Storage only for `ShaderWrite` or unspecified usage | `CAMetalLayer` creates textures with usage 0 (unspecified) (MA-60) |
| CPU access | `replaceRegion` and `getBytes` submit a copy through a staging buffer (per-device pool, power-of-two sizes, idle buffers reused up to 80 MB in total) and wait. Ignored for Private (a Metal usage error); combined depth+stencil formats not yet supported | A queue round trip of about 3–7 ms per call. Reads are slow because the memory is write-combine (about 38 ms at 1080p) |
| IOSurface textures | The contents are the IOSurface memory. CPU access reads and writes the IOSurface directly. When a command buffer first uses the texture (at encode time) it uploads IOSurface → staging buffer → image; if the GPU wrote it, finishing records image → staging buffer and, before the completed handlers, copies staging buffer → IOSurface (inside an IOSurface lock) | Venus has no `VK_EXT_external_memory_host` (PHASE-PLAN-15 §2) |
| IOSurface cost | Upload is about 3.5–4 ms at both 1080p and 4K (close to an empty command buffer round trip). Write-back is about 27 ms at 1080p and about 102 ms at 4K | The cost of the CPU reading write-combine memory (VULKAN.md §5). Writing back a GPU-drawn 4K screen every frame caps it at about 10 fps (P15-R1) |
| Known limits | (1) CPU writes to the IOSurface after encoding and before commit are not seen by that command buffer. (2) CPU writes to the IOSurface while the command buffer runs are overwritten by the write-back. (3) Only blits use textures for now; the render encoder (WI-15.006) uses the same link. (4) (Fixed in WI-20.001) Encoding the next command buffer before an earlier one that writes the same IOSurface finished uploaded IOSurface contents without the earlier result and overwrote it (MA-77). The upload is now skipped as in 'Shared IOSurface images' below (MA-78). It remains between textures that cannot share (format or usage mismatch) |
| Buffer textures (WI-20.006) | `MTLBuffer newTextureWithDescriptor:offset:bytesPerRow:` and the private `newLinearTextureWithDescriptor:offset:bytesPerRow:bytesPerImage:` (QuartzCore `copy_image_to_texture` calls it on NoCopy buffers). 2D, mip 1, color formats; offset and bytesPerRow multiples of the texel size. Linked like IOSurface textures: buffer → image (GPU copy) when a command buffer first uses it, image → buffer at the end if the GPU wrote it, CPU access goes to the buffer memory directly. The private `globalTraceObjectID` (object address) is added to the public Metal objects (MPS calls it) | Venus has no way to put a linear image on buffer memory (MA-81). For NoCopy buffers GPU writes are not visible in user memory (§3.3) |
| Linear and IOSurface texture alignment (WI-23.006) | The linear and IOSurface texture alignment the device answers (limits `linearTextureAlignmentBytes`, `deviceLinear…`, `iosurface…AlignmentBytes`, `minimumTextureBufferAlignmentForPixelFormat:`) is 16 bytes (the largest texel of the supported formats). With copy linking the real condition is only that the start and row length are multiples of the texel size, which is checked at creation | Answering 256 makes QuartzCore skip IOSurface layer contents whose row bytes are not a multiple of 256 (WindowServer's window and modal surfaces) instead of making textures (MA-90, 91) |
| Window quota and idle staging buffers (WI-24.001) | When creating a host-visible buffer fails (blocked by the kernel's per-context window quota of 128 MiB), every staging pool in the process releases its idle buffers and the buffer is created once more. The idle cap (80 MiB) stays | Shrinking the pool would recreate buffers for every large screen and add unmap stalls (T-12). Release only on failure (MA-94) |
| Window limit and when to free (WI-29.006) | The kernel quota is 128 MiB for apps and 192 for WindowServer (`vv::render::windowQuota`). The bundle (`VVMetalReclaim`) frees idle memory before mapping to keep its mapped total within the quota minus room for Mesa (32 MiB for apps, 48 for WindowServer), and if mapping still fails repeats until nothing is left to free. It picks the smallest block that fits the needed size. After 3 quiet seconds it frees one block per second down to 32 MiB of staging and 16 MiB of pool. The pool cap is 64 MiB for apps and 112 for WindowServer. IOSurface uses with nothing to upload lease a staging buffer only when a write is recorded. Replaces "retry once" and "release everything" of WI-24.001 | Each free stalls about 0.1 s regardless of size, so frees are fewer and moved in time. When the window is full Mesa cannot record commands and WindowServer ends (MA-131, 132) |
| Reading mapped memory (WI-29.007) | CPU copies for IOSurface uploads and downloads and texture `getBytes` use `VVMetalStreamCopy` (SSE4.1 streaming loads). Results are the same when the source is ordinary memory | Mappings are write-combine, so `memcpy` reads about 250 MiB/s and streaming loads about 5 GiB/s (MA-133) |
| Events and fences (WI-29.009) | Command buffers are cut at `encodeSignalEvent:` and `encodeWaitForEvent:` and the pieces are submitted in order. Signals are raised on a separate serial queue after the piece before them completes and is downloaded; waits happen on the CPU and hold only later submissions of that command queue. Signals are raised on failure too. Fences are objects only; order is kept by the barriers that are always inserted | There is one `VkQueue`, so waiting with a Vulkan semaphore would also block the command queue that should signal (MA-135) |
| Unsupported commands (WI-29.009) | Unsupported commands on render, compute and blit encoders end the command buffer with an error. The parallel render encoder is nil and reports an error. Settings that do not change the result (defaults, queue barriers, Store and DontCare for deferred store actions) are accepted | With only a log line, the app takes a wrong result for success (MA-134, 135) |
| Buffer memory reuse (WI-26.004) | The memory of host-visible (Shared, Managed) buffers is allocated in size classes (4 KiB to 32 MiB, each power-of-two range divided into eight steps, WI-26.013). When a buffer is released only the VkBuffer is destroyed, and the memory stays mapped in a per-process pool (idle memory cap 64 MiB). A new buffer reuses memory of the same class and memory type (the VkBuffer keeps the requested length) and is filled with zeros when it has no initial contents. When blocked by the window quota, this pool is emptied along with the staging pools and the allocation is retried. The pool does not retain the Vulkan backend; the backend releases its entries right before destroying the device | Releasing mapped memory stalls the device for about 100 ms (T-12), and each of 275 releases blocked during WindowServer mode switches (MA-102). Buffers larger than 32 MiB are not pooled (window quota). The first power-of-two classes made buffers in use up to twice as large and filled the window quota at large HiDPI modes (MA-105) |
| Skipping IOSurface uploads (WI-26.005) | Each IOSurface image records the IOSurface seed at which the image and the IOSurface last matched (right after an upload, the seed returned by the lock; right after writing a GPU result back, the seed after the write lock is released). If the seed is unchanged at the next upload, the CPU copy and the GPU copy are skipped. The record is cleared when a writeback is abandoned or its lock fails. Writebacks are not reduced (another process may read them on the CPU) | Most uploads in WindowServer mode switches were of unchanged IOSurfaces (MA-103). Known limit: a write by another party between releasing the writeback lock and reading the seed can be missed (a GPU result and a different CPU write arriving on the same IOSurface at the same time, whose order is undefined anyway) |
| Shared IOSurface images (WI-20.001) | Within a device, textures wrapping the same IOSurface (ID, plane, size) share one VkImage (when the format is the same or a color format with the same texel size, and the image has every usage of the new texture; otherwise a separate image is made). The image counts "command buffers that recorded a write but have not written back yet" (raised when a recording first writes, lowered after the write-back copy or when the recording is discarded). While it is above zero, a new command buffer does not upload from the IOSurface and uses the image as it is (a device's command buffers are submitted to one Vulkan queue in commit order) | Keeps earlier results and also saves uploads (MA-78). CPU writes to the IOSurface while a write-back is pending are not reflected in the image (same kind as limit (2)) | Correctness first (PHASE-PLAN-15 §3) |
| 3D textures (WI-19.001) | `VK_IMAGE_TYPE_3D` (one layer, depth from `depth`, at most 2048 on each side) with `VK_IMAGE_VIEW_TYPE_3D`. Only sampled and storage views are made; render targets (`RenderTarget` usage) are refused. Views stay 3D (format and mip range may change). CPU access copies each layer at a `bytesPerImage` stride; the short forms without `bytesPerImage` take row × height. Blits cover buffer ↔ 3D (`bufferImageHeight` = `bytesPerImage / bytesPerRow`, which must be a multiple of the row length), 3D regions between textures (z position and depth; the overlap test includes z) and mipmap generation (also reducing z). 2D ↔ 3D copies and views are refused | The 3D LUT of WindowServer's transparency effects (MA-74). Views between 2D and 3D need `2D_ARRAY_COMPATIBLE` and Metal shows no need for them, so they are not made (MA-75) |
| Queue | A graphics+compute family is chosen first, compute-only otherwise. Without graphics, mipmap generation (`vkCmdBlitImage`) and rendering are refused | On Venus (RADV) family 0 is graphics+compute |

### 10.5 Render pipelines, render passes and render encoders (WI-15.006)

| Item | Design | Basis |
| ---- | ------ | ----- |
| Vulkan device | The instance requests 1.3 when available. Only features the device supports are enabled: dynamic rendering, demote, `shaderFloat16`, `shaderInt8`, `shaderInt16`, format-less storage image reads and writes, `shaderResourceMinLod`, `independentBlend`, `sampleRateShading`, `shaderDrawParameters`. Without dynamic rendering and a graphics queue no render pipelines or render encoders are created and compute stays as it is | §5.6, PHASE-PLAN-15 WI-15.006 |
| Render pipeline | Convert the vertex function, then convert the fragment function linked with its varyings (§5.5). The SPIR-V capabilities the result uses are checked against the device features. Per-stage descriptor sets (vertex 0, fragment 1, bindings as in §5.6); constexpr samplers in the shader become immutable samplers. Vertex descriptor → vertex input (attribute n = Location n, buffer b = input binding b, per-vertex or per-instance step, rate 1 only). Color attachment formats, blending (factor and operation mapping) and write masks, depth and stencil formats. Sample count 1 only | MTLBlendOperation has the same order as VkBlendOp; MTLColorWriteMask has the reverse bit order |
| Dynamic state | Viewport, scissor, cull mode, winding, topology (the pipeline uses the class of `inputPrimitiveTopology`. When it is not specified (Unspecified) the triangle class is created, and the point and line variants are created when that class is first drawn and kept with the pipeline (WI-19.002, MA-76)), primitive restart, depth test/write/compare, stencil test/ops/masks/reference, blend constants | Vulkan 1.3 core |
| Render encoder | Collects state, fills descriptor sets per draw and queues command blocks, then at `endEncoding` records `vkCmdBeginRendering`, the blocks and `vkCmdEndRendering`. This puts the IOSurface upload copies made while encoding (§10.4) before the pass (Vulkan does not allow copies inside a pass) | — |
| Pass | One level and slice of each attachment as a view, layout GENERAL, load/store/clear as given. No multisample resolve or layered rendering yet | — |
| Render barriers (WI-21.003) | `memoryBarrierWithScope:…`, `memoryBarrierWithResources:…` and `textureBarrier` mark the next draw. When `endEncoding` replays, the Vulkan rendering ends there, a memory barrier (ALL_GRAPHICS) orders attachment and shader writes before fragment shader and attachment reads, and rendering restarts with every attachment set to Load. Earlier segments store even with a DontCare store action; only the last segment uses the original store action. A later draw reading and writing the same attachment as a texture (GENERAL layout) is an undefined feedback loop by the Vulkan rules but gives correct results on RADV | QuartzCore shader-side blending (plus-darker etc.) reads the render target as `[[texture(0)]]` (MA-84, 85) |
| Coordinates | A negative viewport height (y = originY + height, height = −height) keeps Metal normalized coordinates as they are; winding maps to the same `VkFrontFace` value | MA-61 render-run |
| Usage errors | Formats differing from the pipeline, a topology of another class (only for pipelines that specify a class), or a buffer, texture or sampler the shader uses not being set → command buffer error (same as the compute encoder) | — |
| Present | `presentDrawable:` calls `[drawable present]` in a completed handler (after the IOSurface write-back) | §10.4 |
| Textures in compute kernels (WI-20.007) | The compute descriptor layout uses the same bindings as render pipelines (texture 32+n, sampler 160+n, constexpr sampler 176+k as immutable), bound with the compute encoder's `setTexture` and `setSamplerState`. IOSurface and buffer textures record their upload at dispatch. An unbound texture or sampler is a usage error (command buffer error) | MPS image kernels (WindowServer window effects, MA-81). Gaussian blur, box, bilinear and Lanczos checked with `mtlmps` |
| SPI | All 129 public `MTLRenderCommandEncoder` and 18 `MTLRenderPipelineState` methods are implemented. SPI (`MTLRenderCommandEncoderSPI` 36, `MTLRenderPipelineStateSPI` 60) answers with experimental values (none/0), except setting a texture and sampler together and `endEncodingAndRetrieveProgramAddressTable`. Tile, mesh, tessellation, function tables, indirect draws and deferred store actions are logged only | NFR-020 v3.3 |

### 10.6 Display output path implementation candidates (WI-23.003)

This summarizes what the P23 investigation (METAL-ANALYSIS MA-90, 93) confirmed and the implementation candidates. It uses only evidence within NFR-020 (observed calls and logs, public SDK headers, public symbol names).

**Confirmed**

- WindowServer turns on the Metal compositor with our device (`Metal compositor activated.`). But CoreDisplay finds no display pipe for our framebuffer (`Unable to find display pipe for IOFB service`). This error comes at every boot and mode switch.
- At the login window and for about 10 seconds right after login there is screen-size IOSurface compositing on our device, but only a few times. Right after login all those targets are released while `Unsupported sw composite destination.` is logged thousands of times. After that screen-size compositing never comes to our device again. Menu bar pieces and window surfaces keep being drawn on our device.
- Answering types 0 and 4 with success (experiments 1 and 4) did not change the behaviour above. The only next thing WindowServer asked for was a surface lock. The lock answer is `IOAccelSurfaceInformation` and contains a memory address. There were no memory mapping, notification or connection requests.
- The public header `IOKit/graphics/IOFramebuffer.h` has the framebuffer notification group `kIOFBNotifyGroupID_AppleIOAccelDisplayPipe`. By name, the display pipe is an IOAcceleratorFamily component (`IOAccelDisplayPipe`) paired with a framebuffer. Public symbol names gave nothing more. CoreDisplay exports names such as `CGXConstructVirtualFramebufferFromBackingStore` and `CGXDisplayEnableYUVModeOnDisplayPipe`, but their meaning is unknown.

**Implementation candidates**

| Candidate | What it does | Evidence | Unknown values and how to learn them | Effort (days) | Judgement |
| --------- | ------------ | -------- | ------------------------------------- | ------------- | --------- |
| H1. Type 0 accelerated surfaces (§10.2 draft) | Map screen surface memory into WindowServer for the surface lock and move it to the screen resource on flush | Public headers `IOAccelSurfaceConnect.h` and `IOAccelTypes.h`, MA-54, 55, 93 | Format and flag values of the lock information, and the meaning of the memory to give the screen surface (the one with backing 0). Values would have to be set by black-box experiments, and a zero address caused repeated crashes (MA-55). This conflicts with NFR-020's "do not invent values" | 4 to 6 (estimate) | Do not do. This path looks like the CPU compositing side, and there is no evidence that it would clear the Metal compositor's "no display pipe" |
| H2. Type 4 | Meaningful answers to selectors 4, 7 and 8 that come on each screen update | MA-55, 93 (call shapes only) | The meaning of the 16,408-byte and 280-byte inputs and the output values. No header | unknown | Cannot do (NFR-020). Answering only with success changed nothing (MA-93) |
| H3. Display pipe (`IOAccelDisplayPipe`) | Provide the display pipe paired with the framebuffer so the Metal compositor outputs to the screen | Notification group name in the header, CoreDisplay log | Everything: class, properties, calling convention. It looks like part of IOAcceleratorFamily2, which cannot be done from public material (MA-20) | unknown | Cannot do (NFR-020, MA-20). Changing NFR-020 to allow disassembly was declined at v3.3 |
| H4. Keep the current state | Leave screen output on the current path. Our device draws window and menu bar surfaces and the modal | MA-89, 91, 92 | — | 0 | Possible. No Dock blur and the transparent menu bar remain, and AC-20 (transparency effects) does not pass |

**Conclusion (M9i material)**: No way was found to implement the display output path within NFR-020. H1 needs invented values and has no evidence of effect. H2 and H3 have no source material. Fixing the remaining material defects (Dock blur, menu bar background) needs either a change to the evidence rule (NFR-020) or accepting the defects and finishing M9 with H4. The effort for finishing (M9h material §3):

- Stability tests AC-19, 21, 22: 2 to 3 days
- Performance measurements: 1 day
- Boot logo: 1 day
- Staging mapping failure in large HiDPI modes (MA-92): 0.5 to 1 day
- 1:1 modes disappearing from the mode list (MA-92): 0.5 day

### 10.7 App features (WI-30.006 to 008, REQ-136)

| Item | Design | Test (`mtlfeature`) |
| ---- | ------ | ------------------- |
| BC1 to 7 | Block (4×4) formats added to the format table; copies and range checks count in blocks. 2D, 2D array, cube and cube array only; render targets, shader writes and mipmap generation are refused. Views only between readings of the same block (sRGB, SNORM). `supportsBCTextureCompression` is YES only if the device supports it | Decoded value of solid blocks for each format, `getBytes`, blit, sRGB view |
| Cube arrays | `VK_IMAGE_VIEW_TYPE_CUBE_ARRAY`. `arrayLength` is the number of cubes, slices are six times that | A different color for each face and cube, a view, size queries |
| Texture buffers | A `VkBufferView` of the buffer memory, without a `VkImage`. There is no copy, so values written by the GPU are in the buffer. Binding a texture of another kind is a command buffer error | Read and write, integer format, CPU access |
| Depth clamp, line fill | Not dynamic state, so pipeline variants are created at first use (3 topology classes × 2 fill modes × 2 clamp modes) | Triangle with depth out of range, pixels drawn as lines |
| MSAA | Texture, pipeline and pass must have the same sample count (error otherwise). Resolve uses the resolve attachment of dynamic rendering: average for color, first sample for integer color, first sample, minimum or maximum for depth. A deferred store action can be set until `endEncoding`. If render barriers split the pass, only the last part resolves | Coverage computed from the sample positions, reading each sample, sample index and mask, depth resolve |
| Occlusion queries | One `VkQueryPool` per encoder; results are copied to the buffer after the pass (`PRECISE` for Counting). Using the same offset again after another one, or a render barrier while counting, is an error | Pixel and sample counts, hidden draws, Boolean |
| Parallel render encoder | Child encoders only collect commands (access to the recording is locked); when the parent ends, they are replayed in creation order in one pass | Image recorded from 8 threads = image of a single encoder |

Argument buffers (WI-30.009 and 010; the shader side is in §5.11):

- `VVMetalArgumentEncoder` gets the slot layout from the AIR metadata (`vvair2spv_describe_function`) or from `MTLArgumentDescriptor`, and writes directly to the CPU memory of the buffer: `gpuAddress` (`vkGetBufferDeviceAddress`) for buffers, `gpuResourceID` (array index) for textures and samplers.
- `VVMetalResourceHeap` is one descriptor set per device (16384 sampled and storage images and texel buffers, 2048 samplers). A resource gets an index when it is first put into an argument buffer and returns it when released. Index 0 stays empty.
- `useResource:` and `useHeap:` keep the resource until the GPU is done and connect the upload and write-back of textures that wrap an IOSurface or a buffer.
- The selectors that create an encoder from a function are added to the class of the function object (`_MTLFunctionInternal`, MA-148). `argumentBuffersSupport` answers Tier 1.

- Integer color attachments are cleared with integer values (before, the bits of a float were used, which was wrong).
- The Metal validation layer (`MTL_DEBUG_LAYER`) decides most of these features with `supportsFamily:`, and our device does not claim any family (Q-34). So depth clamp, render barriers, depth resolve and Counting stop in the validation layer. With BC the validation layer crashes with a division by zero, so under validation the device answers that BC is not supported.

### 10.8 P32 app feature additions (WI-32.001, REQ-139, Q-41 B)

In the usage survey (MA-165) system frameworks only asked whether the features below are supported. Under Q-41 B (user decision 2026-12-16) all of them are added. Features the device lacks are added through bundle-side substitutes, and parts that cannot be substituted are reported as unsupported. The designs in the table are drafts that show the intent; when implementing, observed values and test results come first.

| Feature | WI | Vulkan features needed (MA-165) | Design | Tests |
| ------- | -- | ------------------------------- | ------ | ----- |
| Counters (timestamps) | 32.002 | `timestampComputeAndGraphics`, queue `timestampValidBits` 64, `VK_EXT_calibrated_timestamps`, `hostQueryReset` | `counterSets` has one timestamp set. A sample buffer is a `VK_QUERY_TYPE_TIMESTAMP` query pool. `sampleCountersInBuffer:` and encoder boundary samples use `vkCmdWriteTimestamp`; `resolveCounterRange:` returns `NSData` converted to ns. `sampleTimestamps:gpuTimestamp:` reads CPU and GPU time together with calibrated timestamps | Values increase monotonically, before/after difference of an encoder > 0, correspondence with CPU time, `mtlcompat counter-sets` |
| Indirect command buffers | 32.003 | `multiDrawIndirect`, `drawIndirectFirstInstance`, `drawIndirectCount` (the GPU-filling extension `device_generated_commands` is absent) | Keep `MTLIndirectCommandBuffer` as a bundle object and record commands in a CPU memory array. `executeCommandsInBuffer:withRange:` unrolls them into Vulkan draws and dispatches. GPU filling is tested within a set range (for example, only draw arguments written by the GPU, mapped to `drawIndirect`); the rest is reported as unsupported | Compute and render results filled on the CPU = direct-call results, `mtlcompat indirect-command-buffer` |
| Function tables and more linked functions | 32.004 | (shader converter) no function pointers, so branch by index | When converting, include the visible function table's functions in the kernel and `switch` on the table's function index. `functionHandle` is the index | Compute results that pick functions through the table = reference |
| ASTC | 32.005 | None (`textureCompressionASTC_LDR`=no) | Substitute: decode blocks on upload and store as RGBA8 (RGBA8 sRGB for sRGB). Shader writes, render targets and readback as ASTC are refused. The decoder is written from the public Khronos specification, or a permissively licensed library is used after approval (NFR-021) | Decode result per block size = reference image, memory size |
| 3D BC | 32.005 | BC1 and BC7 3D images work | Allow `MTLTextureType3D` for BC formats | 3D BC upload, sampling, copy |
| `Depth24Unorm_Stencil8` | 32.005 | None (`D24_UNORM_S8_UINT`=no), `D32_SFLOAT_S8_UINT` works | Substitute: create as D32S8 and convert depth to 24-bit unorm when copying to a buffer (and back). Depth compares in float32, so results are the same or more precise | Depth/stencil tests, copied values |
| Multiple viewports | 32.006 | `multiViewport` (16), `shaderOutputViewportIndex` | `setViewports:count:`, `setScissorRects:count:`, shader `[[viewport_array_index]]` → `ViewportIndex` | Different areas drawn per viewport |
| Per-layer drawing | 32.006 | `shaderOutputLayer`, 1,024 layers | Layered attachments through `renderTargetArrayLength`, `[[render_target_array_index]]` → `Layer` | Different color per layer |
| Tessellation | 32.006 | `tessellationShader` (level 64, patch 32) | Generate a pass-through TCS that reads Metal's tessellation factor buffer, and convert the post-tessellation vertex function to a TES | Triangle count and image per factor |

The order follows PROJECT-PLAN (32.002 → 32.006). Each feature adds tests to `mtlfeature` and checks that the matching `mtlcompat` item turns into ok.

**Results (0.16.2, MA-166 to 171)**: every feature in the table is in, and `mtlcompat` refusals reached 0 (`mtlfeature` 387 with 0 failures). Differences from the draft:

- Indirect command buffers: contents are read when `executeCommandsInBuffer:` is recorded. GPU encoding and execution ranges given in a GPU buffer are refused with a command buffer error because the device lacks the extension. Patch commands were connected together with tessellation (WI-32.006).
- Function tables: compute pipelines only. The converter turns table calls into a `switch` over the linked functions of the same type at the LLVM level (§5.10).
- ASTC: the decoder was written from the Khronos specification (`bundle/src/VVAstcDecode.h`, no external library).
- `Depth24Unorm_Stencil8`: instead of converting depth to 24 bits on copy, buffer copies of the depth plane are refused (the stencil plane works).
- Tessellation: §5.12. The converter builds the pass-through vertex and control shaders for each pipeline.

### 10.9 Transparency decided again (WI-33.002, REQ-140, Q-42)

With the new evidence from the P33 search (METAL-ANALYSIS MA-174), the candidates of §10.6 were reviewed and new ones added. Evidence is limited to what NFR-020 allows (SDK header and stub symbol names, public Info.plists, public runtime metadata, observed logs and requests).

| Candidate | What it does | New evidence | Unknown values | Effort (days) | Verdict |
| --------- | ------------ | ------------ | -------------- | ------------- | ------- |
| H1, H2 | As in §10.6 | None | As in §10.6 | — | Still not done |
| H3. Display pipe | Provide a display pipe paired with the framebuffer | 30 user-space API names (`IOAccelDisplayPipeCreate`, `…TransactionSetPlaneIOSurface` and so on), the capability property name and values | How CoreDisplay finds the framebuffer's display pipe (there is a table looked up by registry ID), the user client type, selectors and structures the API opens, what transactions mean | Unknown | Not possible (NFR-020). There are more names, but the calling convention is not in public material |
| H5. Capability property only | Put `IOAccelDisplayPipeCapabilities` (same values as Intel and Paravirt) on the accelerator service | Public Info.plists | — | 0.5 | Tested (MA-174): CoreDisplay's decision does not change and no new requests arrive. No effect |
| H6. AppleParavirtGPU path | Have QEMU imitate Apple's paravirt GPU (PCI `0xEEEE106B`) so Apple's driver provides the display pipe | Matching and capability values in Info.plists | The whole device protocol. The host uses the distribution's QEMU only | Unknown | Not possible (NFR-020, the host QEMU cannot be changed) |
| H7. Backdrop substitute color | The color WindowServer uses when it cannot collect the backdrop (`CABackdropLayer.substituteColor`, `CARenderOGLSetBackdropSubstituteColor`) | Runtime metadata and symbol names | Where WindowServer sets it; it is a decision inside WindowServer, not the app | — | Not possible. Our device cannot change this value |
| H4. Keep the current state | As in §10.6 | — | — | 0 | Possible |

**Decision (Q-42, 2026-12-17, recommendation applied (user delegation 2026-12-16))**: following recommendation A, the case was decided again with the new evidence, but there is no basis for an implementation within NFR-020, so transparency effects (Dock blur, menu bar transparency, AC-20) are confirmed as a known limitation (H4). Pursuing the display pipe (H3) or the Paravirt path (H6) needs analysis of Apple binaries, so that work is handed over as a candidate for the separate project OSX-VirtioMETAL2 (Q-42 D). No prototype (WI-33.003) is built in this repository.
