# Venus 전송 설계

[English](VENUS-DESIGN.en.md) | 한국어

| 항목 | 내용 |
| ---- | ---- |
| 상태 | **승인(2026-11-30).** 요구사항은 [REQUIREMENT.md](REQUIREMENT.md) v1.5 §5.9, 변경 근거는 VirtioVGA 저장소(`good-ghost/OSX-VirtioVGA`)의 `docs/VENUS-REQUIREMENT-CHANGES.md`입니다. 구현 전입니다 |
| 작성일 | 2026-11-30 |
| 브랜치 | `feature/venus-metal` |
| 대상 | macOS 15.8.3 x86_64 게스트, QEMU 10.0.13 `virtio-vga-gl`, VirtioVGA 0.9.1 |

## 1. 목표와 단계

| 단계 | 내용 | 이 문서 |
| ---- | ---- | ------- |
| A | kext에 Venus 전송(컨텍스트, blob, fence, 사용자 공간 인터페이스)을 추가합니다 | 상세 설계 |
| B | Mesa의 Venus Vulkan 드라이버를 macOS에서 빌드해 A 위에서 실행합니다 | 연결 지점만 설계 |
| C | Metal | 설계하지 않습니다. B의 결과를 보고 따로 결정합니다 |

A·B를 마치면 Vulkan을 직접 쓰는 프로그램만 호스트 GPU를 씁니다. **투명 효과, Sequoia 배경, 일반 앱의 Metal은 바뀌지 않습니다.**

지키는 조건은 다음과 같습니다.

- 3D를 켜지 않으면 0.9.1과 똑같이 동작합니다. 3D 초기화가 실패해도 2D 화면은 유지합니다.
- SIP는 `0x201`에서 더 풀지 않습니다(A·B 단계).
- 공개 KPI만 씁니다. 비공개 IOAccelerator 인터페이스는 쓰지 않습니다.
- MIT로 독자 구현합니다(§9).

## 2. 확인한 사실

| 항목 | 내용 | 근거 |
| ---- | ---- | ---- |
| 호스트 경로 | Linux 게스트에서 `Virtio-GPU Venus (… RADV GFX1151)` 인식, `vkcube` 종료 코드 0 | 사용자 실측 2026-11-30 |
| 현재 macOS 장치 feature | 비트 0(VIRGL), 1(EDID), 4(CONTEXT_INIT), 28, 29, 32, 40. **비트 3(RESOURCE_BLOB) 없음** | `VVDeviceFeatures` |
| 켜는 데 필요한 옵션 | `venus=on`은 `blob=on`과 `hostmem`이 함께 있어야 합니다 | QEMU 10.0 소스 |
| BAR 배치 변화 | `hostmem`을 켜면 hostmem이 64비트 BAR4, MSI-X가 BAR4 → BAR1로 옮겨집니다. modern 영역은 BAR2 그대로입니다 | QEMU 10.0 소스 |
| fence | 10.0.13은 `INFO_RING_IDX`(컨텍스트별 fence)를 처리합니다 | QEMU 10.0.13 소스 |
| fence 지연 | 10.0.13은 완료를 **10 ms 타이머**로 확인합니다. 11.0부터 비동기 콜백이 있습니다 | QEMU 10.0.13·11.0.0 소스 |
| unmap | `UNMAP_BLOB`(과 매핑된 resource의 `UNREF`)는 끝날 때까지 명령 처리를 멈춥니다 | QEMU 10.0 소스 |
| 공유 메모리 | Venus의 shmem은 `blob_mem=HOST3D`, `blob_id=0`, `MAPPABLE` blob입니다. 게스트 물리 메모리 공유는 필요하지 않습니다 | Mesa `vn_renderer_virtgpu.c` |
| 명령 링 | Venus는 대부분의 명령을 shmem 링으로 보냅니다(기본 링 128 KiB). `SUBMIT_3D`는 링 생성·알림·동기화에 주로 씁니다 | Mesa `vn_instance.c`, `vn_ring.c` |
| 호스트 커널 | RADV 호스트는 6.13 이상이 필요합니다. 현재 7.1.13입니다 | Mesa Venus 문서, 호스트 조회 |

## 3. 현재 코드와 맞지 않는 점

| 현재(0.9.1) | 문제 | 설계 |
| ----------- | ---- | ---- |
| 명령을 한 번에 하나만 보냅니다(`mCommandInFlight`, 버퍼 4 KiB 1개) | fence가 붙은 제출은 GPU가 끝날 때까지 응답이 오지 않아 화면 전송까지 막힙니다 | §4.2 |
| 1초 안에 응답이 없으면 장치를 reset합니다 | 긴 GPU 작업이 화면과 모든 컨텍스트를 날립니다 | §4.3 |
| VIRGL·BLOB·CONTEXT_INIT을 금지합니다(`kForbiddenFeatures`) | Venus를 쓸 수 없습니다 | §4.1 |
| 공유 메모리 capability(`cfg_type` 8)를 무시합니다 | hostmem 창을 찾지 못합니다 | §4.4 |
| user client가 없습니다(NFR-007) | 사용자 공간 드라이버가 접근할 수 없습니다 | §5 |

## 4. 커널 쪽 설계

### 4.1 feature 협상

`negotiateFeatures`를 2D와 3D 두 묶음으로 나눕니다. 3D 묶음은 **전부 또는 전무**입니다.

- 조건: boot-arg `vvideo_3d=1`, 장치 feature에 VIRGL·RESOURCE_BLOB·CONTEXT_INIT, 유효한 hostmem 영역.
- 하나라도 없으면 2D 묶음만 협상합니다. 기본값은 꺼짐입니다.
- 장치가 3D 조합의 FEATURES_OK를 거절하면 reset하고 2D만으로 다시 협상합니다. 이후 복구에서도 3D를 시도하지 않습니다.
- feature 협상 뒤 Venus capset(`id=4`)을 확인합니다. 없으면 3D 인터페이스를 공개하지 않습니다.
- `RESOURCE_UUID`는 계속 협상하지 않습니다.

### 4.2 명령 슬롯

명령 버퍼 하나를 **슬롯 풀**로 바꿉니다. 슬롯은 요청·응답 버퍼, 디스크립터 head, 상태, 완료 처리 함수를 가집니다.

- 완료는 `head`로 슬롯을 찾습니다. 응답 순서가 바뀌어도 됩니다.
- 2D 명령은 지금처럼 응답을 기다립니다. fence가 붙은 제출은 기다리지 않고 완료 때 timeline을 올립니다.
- **2D 몫을 예약합니다.** 3D가 쓸 수 있는 동시 슬롯 수에 상한을 두어, 3D가 가득 차도 화면 전송과 커서가 막히지 않게 합니다. 상한에 닿은 제출은 기다립니다.
- 3D를 켰을 때만 controlq 크기를 64에서 256으로 늘리고 렌더 슬롯 버퍼를 잡습니다(장치 최대 1024). 3D 명령은 최대 48개로 시작하고 측정해 조정합니다. 3D가 꺼져 있으면 큐 크기와 버퍼 크기는 0.9.1과 같습니다(NFR-015).
- 2D 명령은 지금처럼 하나씩 보냅니다(화면 슬롯 1개). 상대 순서가 그대로 유지됩니다.
- 버려진 슬롯은 기다리던 주인이 깨어나 놓을 때까지 다시 쓰지 않습니다. 보내지 않은 명령의 완료가 오면 장치 오류로 보고 복구합니다(WI-7.002).

### 4.3 시간 초과와 복구

| 종류 | 시간 초과 처리 |
| ---- | -------------- |
| 2D 명령, fence 없는 3D 제어 명령 | 1초가 지나면 링을 직접 확인하고 한 번 더 기다린 뒤 복구(T-13). 다만 UNMAP·UNREF는 명령 처리를 멈추므로 별도 상한(5초로 시작)을 둡니다 |
| fence가 붙은 `SUBMIT_3D` | **장치를 reset하지 않습니다.** 대기하는 쪽만 시간 초과를 받습니다 |

UNMAP·UNREF가 진행 중인 동안에는 2D 명령의 1초 기한도 멈춥니다. 뒤에 줄 선 전송이 늦어지는 것은 고장이 아니기 때문입니다.

blob 매핑·해제 명령에는 5초 한도를 두고, 그동안과 그 직후의 다른 명령은 기한을 다시 받습니다.

장치 reset이 일어나면 모든 컨텍스트를 `lost`로 표시하고, 기다리던 호출을 깨우고, 사용자 매핑을 해제합니다. `lost` 컨텍스트의 호출은 모두 오류를 돌려주며, 사용자 공간은 `VK_ERROR_DEVICE_LOST`로 처리합니다. 2D 화면은 기존 복구 경로로 되살립니다.

### 4.4 hostmem 창

- capability 파서에 `cfg_type` 8(`virtio_pci_cap64`)을 추가합니다. `id=1`(HOST_VISIBLE)만 씁니다.
- 64비트 offset·length의 덧셈 넘침과 BAR 범위를 검사합니다. BAR 길이가 0이거나 범위를 벗어나거나, page 정렬이 아니거나, 레지스터 영역과 같은 BAR면 3D를 끕니다.
- 창 안의 주소는 커널 의존이 없는 범위 할당기(`vv/RangeAllocator.hpp`)로 나눠 줍니다. 4 KiB 단위로 시작합니다.
- 창 전체를 커널에 매핑하지 않습니다. 필요한 부분만 사용자 task에 매핑합니다.
- 캐시 속성은 장치가 준 `map_info`를 봅니다. 2=uncached와 3=write-combine은 그대로 따르고, **1=cached는 write-combine으로 매핑합니다.** x86 XNU는 장치 메모리를 캐시하도록 매핑하지 못해 cached를 요청하면 캐시 금지가 되기 때문입니다(WI-7.006b). 프로그램에는 실제 속성을 알려 줍니다. 모르는 값은 거절합니다.
- write-combine은 쓰기 순서를 보장하지 않습니다. 명령 링처럼 순서가 필요한 곳은 쓰는 쪽(Mesa 백엔드)이 `sfence`를 넣어야 합니다. 호스트가 캐시한 내용과의 일관성은 M5에서 확인합니다(V-03).

### 4.5 객체와 수명

```text
VirtioGpuDevice ── Venus3D(컨텍스트 표, resource 표, 창 할당기)
                      └─ Context(ctx_id, ring별 timeline) ── Resource(res_id, 크기, 창 범위, IOMemoryMap)
VirtioGpuUserClient ── Context 1개
```

- `ctx_id`와 `resource_id`는 커널이 정합니다. `resource_id`는 2D와 같은 번호 공간을 씁니다.
- resource는 만든 컨텍스트만 쓸 수 있습니다. 컨텍스트 사이 공유는 A 단계에 없습니다. QEMU는 `CTX_ATTACH_RESOURCE`의 소유권을 검사하지 않으므로(소스에 "TODO add security") **커널이 막아야 합니다.**
- 해제 순서: ① 새 호출 거절, 남은 제출을 최대 3초 기다림 ② 대기 깨움 ③ 사용자 매핑 해제 ④ `UNMAP_BLOB` 완료 ⑤ `CTX_DETACH` → `UNREF` ⑥ `CTX_DESTROY` ⑦ 창 범위 반환.
- **④보다 ③이 반드시 먼저입니다.** 매핑이 남은 채 창을 비우면 게스트가 빈 주소를 읽게 됩니다. 그래서 매핑은 `clientMemoryForType`에 맡기지 않고 커널이 만들어 `IOMemoryMap`을 소유합니다.
- 프로세스가 죽으면 `clientDied`가 같은 순서로 정리합니다. 워크루프 밖에서 실행합니다.

### 4.6 fence와 timeline

- 컨텍스트마다 ring 0~63의 timeline을 둡니다. 64비트 순번이 하나씩 늘어납니다.
- 요청에 `FENCE | INFO_RING_IDX`를 함께 켭니다. 응답이 오면 해당 ring의 완료 순번을 **큰 쪽으로만** 올립니다.
- 응답이 오류이면 그 컨텍스트를 `lost`로 표시합니다.
- 컨텍스트 하나가 걸어 둘 수 있는 제출은 16개입니다. 명령 슬롯 48개를 하나가 독차지하지 못하게 합니다.
- QEMU 10.0.13은 fence를 만들지 못해도 오류를 알리지 않아 응답이 오지 않을 수 있습니다(소스 확인). 그런 컨텍스트는 없앨 때 3초를 기다린 뒤 자리와 슬롯을 남겨 두며(Zombie), 화면 몫에는 영향이 없습니다. 장치 reset이 일어나면 모두 회수됩니다.
- 큐가 묶이지 않은 ring에 제출하면 virglrenderer 1.1.0은 그 컨텍스트의 작업 프로세스를 끝내고, 잠시 뒤(확인 100번, 길어도 약 1초) 남은 fence를 **성공으로** 돌려줍니다(소스와 0.9.13 실측으로 확인: 호스트 로그 `submit_fence: invalid ring_idx 1`, `failed to dispatch context op 6`). 게스트에는 오류가 보이지 않으므로 fence 성공은 작업 성공을 뜻하지 않습니다. Mesa 백엔드는 공유 링의 상태로 작업 프로세스가 살아 있는지 확인해야 합니다(WI-8.002).
- 응답 헤더의 `fence_id`·`ctx_id`·`ring_idx`는 믿지 않고 슬롯에 적어 둔 값을 씁니다.

## 5. 사용자 공간 인터페이스

`VirtioGpuUserClient`(`IOUserClient` 상속)를 둡니다. 현재 SDK의 공개 커널 헤더에는 `IOUserClient2022` 선언이 없어 쓰지 않습니다. 구성은 Mesa Venus가 렌더러에 요구하는 기능(`vn_renderer.h`)에서 정했습니다.

| 호출 | 입력 | 출력 |
| ---- | ---- | ---- |
| `QueryDevice` | - | 인터페이스 버전, 창 크기, capset 목록, 상한값 |
| `ReadCapset` | capset id, 버전 | capset 바이트 |
| `OpenContext` | capset id | - (연결당 1회, id는 Venus만) |
| `AllocBlob` | 종류, 플래그, 크기, blob id | 핸들, `resource_id` |
| `MapBlob` | 핸들 | 주소, 크기, 실제 캐시 속성 |
| `FreeBlob` | 핸들 | - |
| `Submit` | ring, 명령 바이트 | 순번 |
| `Wait` | ring, 순번, 시간 | 완료 여부 |

서비스 `VirtioGpuRender`는 3D 준비가 끝났을 때만 등록합니다. 호출 번호와 구조체는 `kext/include/vv/RenderApi.h`(C 헤더)에 있습니다.

`resource_id`는 Venus 명령 안에 들어가므로 돌려주지만, 호출 인자로는 연결 안에서만 유효한 **핸들**만 받습니다.

### 5.1 입력 검증과 접근 제한

- 호출별 검사표(`IOExternalMethodDispatch`)로 개수·크기를 먼저 검사합니다.
- `blob_mem`은 HOST3D만, 플래그는 MAPPABLE·SHAREABLE만 받습니다.
- 크기는 0이 아니고 page 단위로 올림할 때 넘치지 않아야 합니다.
- `Submit` 크기는 4의 배수, 상한 64 KiB로 시작합니다. 사용자 버퍼는 **커널로 복사한 뒤** 보냅니다.
- `Wait`는 한 번에 최대 1초만 잡니다. 중단(signal)할 수 있게 기다립니다.
- 연결 16개, 컨텍스트당 blob 4096개, 창 사용량은 컨텍스트당 창의 절반을 상한으로 시작합니다(WindowServer 컨텍스트는 WI-29.006부터 4분의 3).
- 화면 관련 호출(scanout)은 A 단계에 두지 않습니다.

접근은 `vvideo_3d=1`일 때만 허용합니다. A 단계에서는 **root 또는 현재 콘솔 사용자**로 제한합니다(`clientHasPrivilege`의 root·local 검사. local의 실제 판정 범위는 시험으로 확인합니다). 샌드박스 앱은 시스템 정책상 이 user client를 열 수 없을 것으로 예상하며, 우회하지 않습니다.

**남는 위험:** Venus 명령 바이트는 호스트의 virglrenderer가 해석합니다. 커널은 내용을 검증할 수 없습니다. 이 기능을 켜면 게스트 프로그램이 호스트 GPU 드라이버까지 닿는 공격 면이 생깁니다.

## 6. B 단계: Mesa Venus 연결

- Mesa에 macOS용 렌더러 백엔드(`vn_renderer` 구현)를 추가합니다. Linux용 `vn_renderer_virtgpu.c`가 하던 일을 §5 호출로 바꿉니다.
- timeline 동기화는 Linux의 syncobj 대신 프로세스 안 객체와 `Wait`로 만듭니다.
- dma-buf, sync_file 내보내기는 지원하지 않는다고 보고합니다.
- 매핑이 write-combine이므로 명령 링의 꼬리를 갱신하기 전에 `sfence`를 넣고, HOST_CACHED 메모리를 제공하지 않는 것으로 보고합니다. 해제가 느리므로(T-12) 공유 메모리를 재사용합니다. 백엔드가 매핑한 메모리를 읽을 때는 streaming load를 씁니다(일반 읽기보다 20배 이상 빠름, WI-7.007 실측).
- **WSI(창에 그리기)는 처음에 넣지 않습니다.** 오프스크린 렌더링 결과를 읽어 확인합니다. 창 표시는 CPU로 복사하는 시험 프로그램만 둡니다.
- 빌드에 Meson·Ninja 등이 필요합니다(§6.1).
- Mesa 버전을 고정하고 패치를 별도 폴더에 둡니다. 저장소에 Mesa 소스를 넣지 않습니다.

### 6.1 빌드 조사 결과 (WI-8.001, 2026-12-02)

**Mesa 26.2.8**(`mesa-26.2.8.tar.xz`, SHA256 `58878dbad3a4bf7ec29639f5db8e2905631a52169729282a2f2614adf3cecbcf`)로 고정합니다. macOS 15.8.3, Xcode 26.3, x86_64 게스트에서 확인했습니다.

| 도구 | 버전 | 비고 |
| ---- | ---- | ---- |
| Python | 3.12.16 | Mesa가 3.10 이상을 요구. 시스템 Python(3.9.6)은 쓸 수 없음 |
| meson, ninja | 1.12.1, 1.13.2 | PyPI |
| Mako, PyYAML, packaging, MarkupSafe | 1.4.3, 6.0.4, 26.4, 3.0.4 | PyPI, 해시 고정 |
| zlib, expat, flex | 시스템 | |

LLVM, glslang, Rust, libdrm, 새 bison은 **필요 없습니다.** `sudo`나 시스템 설치 없이 저장소 밖 폴더 하나에 두면 됩니다.

```text
meson setup <build> <mesa> -Dvulkan-drivers=virtio -Dgallium-drivers= -Dopengl=false -Dglx=disabled \
  -Degl=disabled -Dgbm=disabled -Dplatforms= -Dllvm=disabled -Dzstd=disabled -Dshader-cache=disabled \
  -Dbuildtype=release --wrap-mode=nodownload
```

- 고치지 않은 소스는 설정을 통과하고 컴파일 오류는 1건(`vn_renderer_vtest.c`의 `SOCK_CLOEXEC`)이었습니다.
- 아래 1~3만 고친 시험용 복사본은 release와 debug 모두 빌드됐습니다. `libvulkan_virtio.dylib`(release 1.5 MB)를 `dlopen`해 ICD 함수 협상, 인스턴스 버전(1.4.354), `vkCreateInstance` 성공을 확인했습니다. **장치에는 연결하지 않았습니다.** 렌더러가 없어도 인스턴스는 만들어지며 물리 장치가 없는 상태입니다.

| # | 고칠 곳 | 내용 |
| - | ------- | ---- |
| 1 | `vn_renderer_vtest.c` | macOS에 없는 `SOCK_CLOEXEC`. 우리 백엔드를 넣으면 macOS 빌드에서 뺄 수 있음 |
| 2 | `vn_common.h` `vn_gettid` | macOS의 `SYS_gettid`(286)는 스레드 번호가 아님. `pthread_threadid_np` 사용 |
| 3 | `vulkan/meson.build` 링크 옵션 | `-Wl,-undefined,dynamic_lookup`(약한 진입점, Mesa의 kosmickrisp와 같은 방법)과 `-Wl,-dead_strip`. 뒤의 옵션이 없으면 쓰지 않는 `vtn_*` 3개 때문에 로드 실패. 앞의 옵션은 실제 누락도 링크 때 숨기므로, 빌드 뒤 약하지 않은 미해결 심볼이 0개인지 검사 |
| 4 | `vn_renderer.h`, 새 `vn_renderer_vvideo.c` | 백엔드 선택과 구현(`submit`·`wait`, shmem, bo, sync). 포인터가 채워지지 않은 `create_from_dma_buf`·`export_*`가 불리지 않게 `has_dma_buf_import`·`has_external_sync`를 끔 |
| 5 | `vn_physical_device.c` | 캐시되는 메모리 종류가 없으면 첫 coherent 종류에 `HOST_CACHED`를 강제로 붙임. 우리 매핑은 write-combine이므로 빼야 함 |
| 6 | 링 꼬리 저장 | 26.2.8은 `seq_cst` 저장이라 x86에서 잠금 명령이 되고 write-combine 버퍼를 비울 것으로 봄. `sfence`를 따로 넣을지는 WI-8.002에서 확인 |

패치는 저장소의 `mesa/`에 있습니다(Q-16). 시험용 Vulkan 로더, `vulkaninfo`, glslang은 Khronos `vulkan-sdk-1.4.363.0` 소스를 `mesa/build-tools.sh`로 빌드합니다(cmake 4.5.1, PyPI). 소스 압축 파일은 공식 해시가 없어 내려받은 파일의 SHA256을 스크립트에 고정했습니다.

### 6.2 백엔드 구성 (WI-8.002)

저장소에는 `mesa/`만 둡니다: `src/vn_renderer_vvideo.c`(백엔드, MIT), `patches/`(Mesa 26.2.8 수정), `build.sh`, `test.sh`, `tests/`.

- **동기화:** sync마다 CPU 값과 아직 끝나지 않은 지점(값, ring, 순번) 목록을 둡니다. 커널의 ring별 순번이 늘기만 하므로 ring의 완료 순번 하나로 끝난 지점을 모두 정리합니다. 제출 전 대기는 조건 변수로 처리합니다. 커널은 한 번에 순번 하나만 기다릴 수 있으므로 "하나라도" 대기는 10 ms씩 번갈아 기다립니다(호스트의 fence 확인 주기와 같음).
- **생존 확인:** fence가 제출 뒤 300 ms를 넘겨 끝나면 CPU ring(0)에 빈 제출을 보내 대답을 확인합니다. 대답이 없으면 `VK_ERROR_DEVICE_LOST`입니다(§4.6). 죽은 프로세스가 CPU ring에 대답하지 않는 것을 0.9.14에서 확인했습니다(`vvrender dead`: ring 1 fence가 599 ms 뒤 성공으로 돌아온 뒤 CPU ring은 3초 동안 대답 없음, 호스트 로그 `invalid ring_idx 1`).
- **write-combine 순서:** 링 꼬리는 잠금 명령(버스 잠금이 걸림) 대신 `mfence`로 앞뒤를 감싼 보통 저장을 씁니다. 완료를 알리는 값(링 머리, feedback, query)을 읽은 뒤에는 `lfence`를 넣습니다. x86은 write-combine 읽기의 순서를 보장하지 않습니다.
- **보고하지 않는 기능:** HOST_CACHED, 외부 메모리(fd·dma-buf), `VK_EXT_map_memory_placed`, `VK_EXT_physical_device_drm`, 외부 동기화
- **메모리 재사용:** 공유 메모리 보관 시간을 3초에서 60초로 늘렸습니다. 매핑한 VkDeviceMemory를 놓을 때는 여전히 약 80 ms가 걸립니다(T-12).
- **한계:** 매핑할 수 있는 합계는 컨텍스트당 창의 절반입니다(WindowServer는 4분의 3, WI-29.006). `fork` 뒤 자식에서는 쓸 수 없습니다.

## 7. 호스트 설정

```text
-device virtio-vga-gl,venus=on,blob=on,hostmem=256M
```

- 창 크기는 256 MiB로 시작합니다. OVMF와 macOS가 64비트 BAR를 배정하는지 먼저 확인한 뒤 늘립니다.
- **macOS VM의 원본 디스크로 시험하지 않습니다.** qcow2 overlay 또는 복사본을 씁니다. overlay를 쓰는 동안에는 원본 VM을 켜지 않습니다. 원본이 바뀌면 overlay를 쓸 수 없게 됩니다. OVMF 변수 파일도 복사본을 씁니다.
- libvirt에서는 QEMU 실행 사용자의 렌더 노드 권한과 속성 지정 방법을 따로 확인해야 합니다.

## 8. 시험

| 시험 | 방법 | 통과 기준 |
| ---- | ---- | --------- |
| 커널 비의존 로직 | capability 64비트 파싱, 범위 할당기, timeline, feature 협상, 슬롯 예약 단위 테스트(ASan·UBSan) | 종료 코드 0 |
| 옵션만 켠 상태 | 새 호스트 옵션 + 기존 0.9.1 | 부팅, 화면, 2D 시험이 기존과 같음 |
| 3D 꺼짐 | 새 kext, `vvideo_3d` 없음 | 협상 feature와 2D 동작이 0.9.1과 같음 |
| 전송 | capset 읽기, 컨텍스트 생성·해제 1000회, blob 생성·매핑·해제 1000회 | 오류 0, 창 사용량이 시작 값으로 돌아옴 |
| 비정상 종료 | 매핑·제출·대기 중 프로세스 강제 종료 | 패닉 0, 자원 회수 |
| 잘못된 입력 | 모든 호출에 경계값·무작위 입력 | 패닉 0, 오류 반환 |
| 화면 유지 | 긴 GPU 작업 중 화면 전송 | flush 오류 0, 장치 reset 0 |
| reset | 사용 중 장치 reset | 컨텍스트만 `lost`, 2D 화면 복구 |
| Vulkan(B) | `vulkaninfo`, compute 결과 비교, 오프스크린 렌더링 픽셀 비교 | RADV Venus 인식, 결과 일치 |

## 9. 출처와 라이선스

| 자료 | 라이선스 | 쓰는 방법 |
| ---- | -------- | --------- |
| OASIS VirtIO 사양 | 사양 문서 | 상수·구조체의 1차 근거 |
| Linux `include/uapi/linux/virtio_gpu.h` | BSD(머리말 확인) | 사양에 본문이 없는 `SUBMIT_3D`, `CTX_*_RESOURCE` 구조체 확인 |
| Mesa Venus | MIT | 렌더러 요구 기능의 근거. B 단계에서 수정해 사용 |
| QEMU | GPL | 호스트 동작 확인만. 코드를 옮기지 않습니다 |
| Linux `drivers/gpu/drm/virtio` | GPL 등 | 보지 않습니다 |
| Venera, NullMoth | PolyForm Noncommercial | 코드를 쓰지 않습니다 |

**기록:** 설계 전에 Venera의 README, NOTICE와 헤더 2개(`VirtioGPUUserAPI.h`, `VirtioGPUAPI.h`)를 열람했습니다. 따라서 이 설계는 엄밀한 의미의 클린룸이 아닙니다. 기능 구성이 일부 비슷한 것은 같은 Mesa 요구를 따르기 때문이며, 이름·호출 번호·객체 모델은 따로 정했습니다. 구현 중에는 Venera와 NullMoth의 소스를 보지 않습니다. 공개 배포 전에 라이선스 판단이 필요하면 전문가 확인을 받으셔야 합니다.

## 10. 미확인 사항과 위험

| ID | 내용 | 확인 방법 |
| -- | ---- | --------- |
| V-01 | OVMF·macOS가 hostmem 64비트 BAR를 배정하는지 | **해결(WI-7.001, 256 MiB).** 더 큰 창은 미확인 |
| V-02 | MSI-X BAR가 옮겨져도 Apple 전송 드라이버와 공존하고 인터럽트가 오는지 | **해결(WI-7.001).** 공존·인터럽트 정상 |
| V-03 | KVM에서 macOS의 캐시 속성이 호스트 매핑과 맞는지 | **해결(WI-8.002).** 게스트 안의 쓰기·읽기 일치(WI-7.006), write-combine 사용(WI-7.006b). GPU가 채운 1 MiB 버퍼를 CPU가 읽는 시험 16회 × 25번 모두 일치 |
| V-04 | 매핑을 해제한 뒤 남은 접근이나 fork한 자식의 매핑이 어떻게 되는지 | **해결(WI-7.007).** 자식은 매핑을 물려받지 않음. 해제 뒤 접근은 매핑이 없어 SIGSEGV |
| V-05 | fence 10 ms 확인 주기가 성능에 주는 영향 | 빈 제출의 fence 왕복 평균 2.3~8.5 ms, 최대 11.8 ms(WI-8.002, RADV와 호스트 llvmpipe). 실제 작업량의 성능은 WI-8.004에서 측정. 크면 QEMU 11 이상 검토(사용자 결정). 2026-12-15: 13·14의 폴링을 일이 있는 동안 1 ms로 줄여 단일 dispatch 왕복이 네 빌드 모두 약 9 ms가 됨. 남은 값은 이 10 ms 확인 주기(MA-150). QEMU 11은 쓰지 않기로 함(Q-36 C, 배포판 QEMU 기본) |
| V-06 | unmap 중 명령 처리가 멈춰 화면이 끊기는지 | 화면 유지 시험. 매핑 캐시로 줄임 |
| V-07 | virgl 협상이 기존 2D 경로를 바꾸는지 | 2D 회귀 시험 |
| V-08 | 시스템 종료 때 진행 중인 컨텍스트가 종료를 막는지 | 매핑과 컨텍스트를 쥔 채 macOS 재시작 2회가 정상으로 끝남(WI-7.008, 사용자 확인). 종료 반복 시험과 시리얼 로그는 남음 |
| V-09 | 디스플레이 잠자기와 3D 작업의 동시 동작 | AC-09 반복 |
| V-10 | Mesa Venus의 macOS 빌드 가능 여부 | **해결(WI-8.001).** 26.2.8을 작은 수정 3곳으로 빌드·로드. 장치 연결은 WI-8.002 |
| V-11 | QEMU 10.0.13은 매핑한 blob의 객체(`blob[번호]`)를 장치 reset이나 게스트 재부팅 때 지우지 않고, 같은 번호를 다시 매핑하면 abort합니다(소스 확인) | resource 번호를 시각으로 정해 부팅 사이에도 겹치지 않게 함(`blobIdSeed`). 매핑한 채 `system_reset` 1회 뒤 정상 동작 확인(WI-7.008) |
| V-12 | 장치 reset 때 프로그램의 매핑을 없애므로, 그 메모리를 쓰던 프로그램은 오류로 끝날 수 있음 | WI-7.008. VM이 빈 주소 접근으로 멈추는 것을 막기 위한 선택 |
