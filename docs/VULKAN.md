# 게스트 Vulkan (Venus) 사용 안내

[English](VULKAN.en.md) | 한국어

| 항목 | 내용 |
| ---- | ---- |
| 상태 | 시험 단계(선택 기능). kext 0.9.3 이상. 개발 브랜치(`feature/venus-metal`)에서 0.9.4~0.9.14로 시험한 뒤 0.9.3으로 `main`에 합침 |
| 확인한 환경 | macOS 15.8.3 게스트, QEMU 10.0.13, virglrenderer 1.1.0, 호스트 AMD Radeon(RADV GFX1151), Mesa 26.2.8 |
| 설계 | [VENUS-DESIGN.md](VENUS-DESIGN.md) |

macOS 게스트의 프로그램이 Vulkan으로 호스트 GPU를 쓰게 합니다. 게스트의 Mesa Venus 드라이버가 Vulkan 명령을 virtio-gpu로 보내고, 호스트의 virglrenderer가 호스트 Vulkan 드라이버(RADV 등)로 실행합니다. **Metal, OpenGL, 창에 그리기(WSI)는 지원하지 않습니다.** 결과는 메모리로 읽어 씁니다.

## 1. 호스트 설정

QEMU 장치 옵션에 Venus와 공유 메모리 창을 켭니다. 호스트에 virglrenderer의 렌더 서버(`virgl_render_server`)가 있어야 합니다.

```text
-device virtio-vga-gl,venus=on,blob=on,hostmem=256M
```

- `hostmem`은 게스트가 매핑하는 메모리 창입니다. 프로그램 하나(컨텍스트)가 쓸 수 있는 매핑 합계는 그 절반입니다.
- 처음에는 원본 디스크 대신 qcow2 overlay로 시험하기를 권합니다(설계 §7).

### 1.1 GPU 작업 시간 제한 (알려진 한계 T-15)

호스트 amdgpu는 정해진 시간(확인한 호스트에서 약 2초)을 넘는 GPU 작업을 강제로 끝냅니다. 이때 virglrenderer가 그 작업도 **성공으로 알리므로 게스트는 결과가 틀린 것을 알 수 없습니다.** 같은 프로그램의 다음 제출에서야 `VK_ERROR_DEVICE_LOST`가 돌아옵니다. 다른 프로그램은 영향을 받지 않습니다.

한 번에 2초를 넘는 GPU 작업이 필요하면 호스트에서 제한을 늘려야 합니다. 값은 ms이며 GFX, Compute, SDMA, Video 순서입니다.

```text
# /etc/modprobe.d/amdgpu.conf (적용: initramfs를 다시 만들고 재부팅) 또는 커널 명령줄 amdgpu.lockup_timeout=...
options amdgpu lockup_timeout=10000,60000,10000,10000
```

제한을 늘리면 호스트 GPU가 실제로 멈췄을 때 호스트 화면도 그만큼 오래 멈춥니다. 호스트 설정이므로 직접 판단해 바꿔 주세요. 현재 값은 `cat /sys/module/amdgpu/parameters/lockup_timeout`으로 볼 수 있습니다(비어 있으면 커널 기본값).

## 2. 게스트 설정

1. kext 0.9.3 이상을 설치합니다([INSTALL.md](INSTALL.md) §3).
2. OpenCore boot-args에 `vvideo_3d=1`을 넣고 재부팅합니다([INSTALL.md](INSTALL.md) §5.1).
3. 확인: `scripts/vvstat.sh`의 `render` 줄이 `enabled capset=ready`여야 합니다. `off`이면 boot-args나 호스트 옵션을 확인합니다.

접근은 root 또는 화면에 로그인한 사용자만 할 수 있습니다.

## 3. Mesa Venus 빌드

저장소에는 패치와 백엔드 소스(`mesa/`)만 있습니다. 아래 파일을 **저장소 옆 `mesa-venus` 폴더**(바꾸려면 `VV_MESA_WORK`)에 미리 받아 둡니다. 스크립트는 내려받지 않고, 받은 파일의 SHA256을 확인합니다.

| 위치 | 내용 |
| ---- | ---- |
| `dl/mesa-26.2.8.tar.xz` | archive.mesa3d.org. SHA256 `58878dbad3a4bf7ec29639f5db8e2905631a52169729282a2f2614adf3cecbcf` |
| `tools/venv/` | Python 3.10 이상의 가상 환경에 meson 1.12.1, ninja 1.13.2, Mako, PyYAML, packaging (시스템 Python 3.9는 쓸 수 없음) |
| `dl/*-vulkan-sdk-1.4.363.0.tar.gz` | 시험용. GitHub KhronosGroup의 Vulkan-Headers, Vulkan-Loader, Vulkan-Tools, glslang. 해시는 `mesa/build-tools.sh`에 있음 |
| `tools/venv/`의 cmake 4.5.1 | 시험용 도구 빌드에만 필요 |

```bash
mesa/build.sh release
```
```bash
mesa/build-tools.sh
```
```bash
mesa/tests/build-tests.sh
```

결과는 `mesa-venus/out/release/`(`libvulkan_virtio.dylib`, `virtio_icd.json`)와 `mesa-venus/vk/`(로더, `vulkaninfo`)입니다. `sudo`나 시스템 설치는 쓰지 않습니다. 백엔드 단위 시험은 `mesa/test.sh`입니다.

## 4. 사용

Vulkan 로더에 드라이버 위치를 알려 줍니다.

```bash
export VK_DRIVER_FILES=~/Projects/mesa-venus/out/release/virtio_icd.json
```
```bash
DYLD_LIBRARY_PATH=~/Projects/mesa-venus/vk/lib ~/Projects/mesa-venus/vk/bin/vulkaninfo --summary
```

`Virtio-GPU Venus (호스트 GPU 이름)`이 보이면 됩니다. 호스트에 llvmpipe(CPU 렌더러)가 있으면 그것도 장치로 보입니다. 확인 시험은 `mesa-venus/out/vk_check`(compute, 렌더링)입니다.

## 5. 알려진 한계

| 항목 | 내용 |
| ---- | ---- |
| 긴 GPU 작업 | §1.1. 작업이 GPU를 쓰는 동안 게스트 화면 전송도 멈춥니다(virgl이 같은 GPU를 씀). 1초 작업 때 약 2초 |
| 창에 그리기 | WSI(스왑체인)가 없습니다. 결과를 메모리로 읽어 CPU로 복사해야 합니다 |
| 메모리 해제 | 매핑한 메모리를 놓을 때 약 80~95 ms 동안 장치가 멈춥니다(T-12). 할당한 메모리는 다시 쓰는 편이 좋습니다. 인스턴스를 없애는 데 약 300 ms |
| 메모리 종류 | HOST_CACHED가 없습니다. 매핑은 write-combine이라 CPU 읽기가 느립니다 |
| 외부 메모리·동기화 | fd, dma-buf, sync_fd 내보내기·가져오기, `VK_EXT_map_memory_placed`를 지원하지 않습니다 |
| fence 지연 | 왕복 중앙값 0.09 ms, 최악 약 12 ms(호스트가 10 ms마다 확인) |
| fork | 자식 프로세스는 부모의 Vulkan 객체를 쓸 수 없습니다 |
| 장치 reset | 게스트 장치가 reset되면 쓰던 프로그램은 `VK_ERROR_DEVICE_LOST`로 끝나야 합니다. 화면은 복구됩니다 |
