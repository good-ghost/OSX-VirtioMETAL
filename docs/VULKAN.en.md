# Guest Vulkan (Venus) guide

English | [한국어](VULKAN.md)

| Item | Content |
| ---- | ------- |
| Status | Experimental (optional feature). kext 0.9.3 or later. Tested as 0.9.4 to 0.9.14 on the development branch (`feature/venus-metal`) and merged into `main` as 0.9.3 |
| Tested environment | macOS 15.8.3 guest, QEMU 10.0.13, virglrenderer 1.1.0, host AMD Radeon (RADV GFX1151), Mesa 26.2.8 |
| Design | [VENUS-DESIGN.en.md](VENUS-DESIGN.en.md) |

This lets programs in the macOS guest use the host GPU through Vulkan. The Mesa Venus driver in the guest sends Vulkan commands over virtio-gpu, and virglrenderer on the host runs them with the host Vulkan driver (RADV and others). **Metal, OpenGL and drawing to windows (WSI) are not supported.** Results are read back through memory.

## 1. Host settings

Turn on Venus and the shared memory window in the QEMU device options. The host needs the virglrenderer render server (`virgl_render_server`).

```text
-device virtio-vga-gl,venus=on,blob=on,hostmem=256M
```

- `hostmem` is the memory window the guest maps. One program (context) can map up to half of it in total.
- At first, testing with a qcow2 overlay instead of the original disk is recommended (design §7).

### 1.1 GPU job time limit (known limitation T-15)

The host amdgpu ends GPU work that runs longer than a set time (about 2 seconds on the tested host). virglrenderer then reports that work **as successful, so the guest cannot tell that the results are wrong.** Only the next submission of the same program returns `VK_ERROR_DEVICE_LOST`. Other programs are not affected.

If you need GPU work longer than 2 seconds at a time, raise the limit on the host. Values are in ms, in the order GFX, Compute, SDMA, Video.

```text
# /etc/modprobe.d/amdgpu.conf (apply: rebuild the initramfs and reboot) or the kernel command line amdgpu.lockup_timeout=...
options amdgpu lockup_timeout=10000,60000,10000,10000
```

With a higher limit, the host screen also freezes that much longer when the host GPU really hangs. This is a host setting, so decide and change it yourself. The current value is shown by `cat /sys/module/amdgpu/parameters/lockup_timeout` (empty means the kernel default).

## 2. Guest settings

1. Install kext 0.9.3 or later ([INSTALL.en.md](INSTALL.en.md) §3).
2. Add `vvideo_3d=1` to the OpenCore boot-args and reboot ([INSTALL.en.md](INSTALL.en.md) §5.1).
3. Check: the `render` line of `scripts/vvstat.sh` must be `enabled capset=ready`. If it is `off`, check the boot-args and the host options.

Only root or the user logged in at the screen can use it.

## 3. Building Mesa Venus

The repository holds only the patches and the backend source (`mesa/`). Put the files below in advance in the **`mesa-venus` folder next to the repository** (set `VV_MESA_WORK` to change it). The scripts do not download anything; they check the SHA256 of the files.

| Location | Content |
| -------- | ------- |
| `dl/mesa-26.2.8.tar.xz` | archive.mesa3d.org. SHA256 `58878dbad3a4bf7ec29639f5db8e2905631a52169729282a2f2614adf3cecbcf` |
| `tools/venv/` | A virtual environment of Python 3.10 or later with meson 1.12.1, ninja 1.13.2, Mako, PyYAML, packaging (the system Python 3.9 cannot be used) |
| `dl/*-vulkan-sdk-1.4.363.0.tar.gz` | For testing. Vulkan-Headers, Vulkan-Loader, Vulkan-Tools and glslang from GitHub KhronosGroup. The hashes are in `mesa/build-tools.sh` |
| cmake 4.5.1 in `tools/venv/` | Needed only to build the test tools |

```bash
mesa/build.sh release
```
```bash
mesa/build-tools.sh
```
```bash
mesa/tests/build-tests.sh
```

The results are `mesa-venus/out/release/` (`libvulkan_virtio.dylib`, `virtio_icd.json`) and `mesa-venus/vk/` (loader, `vulkaninfo`). No `sudo` or system installation is used. The backend unit tests are `mesa/test.sh`.

## 4. Use

Tell the Vulkan loader where the driver is.

```bash
export VK_DRIVER_FILES=~/Projects/mesa-venus/out/release/virtio_icd.json
```
```bash
DYLD_LIBRARY_PATH=~/Projects/mesa-venus/vk/lib ~/Projects/mesa-venus/vk/bin/vulkaninfo --summary
```

It works if `Virtio-GPU Venus (host GPU name)` is listed. If the host has llvmpipe (a CPU renderer), it is also listed as a device. The check program is `mesa-venus/out/vk_check` (compute, rendering).

## 5. Known limitations

| Item | Content |
| ---- | ------- |
| Long GPU work | §1.1. While the work uses the GPU, guest display transfers also stop (virgl uses the same GPU). About 2 seconds for 1 second of work |
| Drawing to windows | There is no WSI (swapchain). Results must be read back through memory and copied by the CPU |
| Freeing memory | Freeing mapped memory stops the device for about 80 to 95 ms (T-12). It is better to reuse allocations. Destroying an instance takes about 300 ms |
| Memory types | There is no HOST_CACHED. Mappings are write-combining, so CPU reads are slow |
| External memory and sync | Export and import of fd, dma-buf and sync_fd, and `VK_EXT_map_memory_placed`, are not supported |
| Fence latency | Round trip median 0.09 ms, worst about 12 ms (the host checks every 10 ms) |
| fork | A child process cannot use the parent's Vulkan objects |
| Device reset | When the guest device is reset, programs using it should end with `VK_ERROR_DEVICE_LOST`. The display is recovered |
