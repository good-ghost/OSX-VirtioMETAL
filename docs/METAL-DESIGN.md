# Metal 드라이버 설계

[English](METAL-DESIGN.en.md) | 한국어

| 항목 | 내용 |
| ---- | ---- |
| 상태 | **확정(조건부, 2026-12-04, WI-9.006)**. §9의 사용자 결정을 따릅니다. 커널 인터페이스는 **K2로 확정**했습니다(2026-12-04 사용자 결정, WI-11.002c·WI-11.002d 결과) |
| 요구사항 | [REQUIREMENT.md](REQUIREMENT.md) v2.4 §2.7, §5.10, NFR-017~024, Q-18~21 |
| 근거 | METAL-ANALYSIS.md MA-01~27과 결정 자료 3개(Q-18·Q-19, 커널 인터페이스) |
| 범위 | M7: 허용한 프로세스에서 Metal 장치, 버퍼, 명령 큐, blit, compute(REQ-090~103). WindowServer 합성(REQ-110~114)은 범위 밖입니다 |

이 문서의 클래스 이름, 파일 이름, 코드 조각은 의도를 보여 주는 설계입니다. 구현할 때는 METAL-ANALYSIS의 관찰 결과가 우선이고, 다르면 이 문서를 고칩니다.

## 1. 전체 구조

```
  Metal을 쓰는 프로세스 (VVMETAL_ENABLE=1)              그 밖의 모든 프로세스(WindowServer, GUI 앱)
  ┌──────────────────────────────────────────┐          ┌───────────────────────────────┐
  │ Metal.framework                          │          │ Metal.framework               │
  │  └ MTLCopyAllDevices → IOAccelerator 찾기 │          │  └ 같은 번들 로드              │
  │ VirtioMetal.bundle  (/Library/GPUBundles) │          │ VVMetalDevice +allocWithZone: │
  │  ├ VVMetalDevice : _MTLDevice             │          │   → nil (장치 0개, MA-18)      │
  │  ├ 버퍼·큐·명령 버퍼·인코더·파이프라인      │          └───────────────────────────────┘
  │  ├ libvvair2spv (AIR→SPIR-V, LLVM 정적)    │
  │  └ Vulkan 백엔드 → libvulkan_virtio(Mesa)  │
  └──────────────┬───────────────────────────┘
                 │ 기존 Venus user client (0.9.3, VirtioGpuUserClient)
  ┌──────────────▼───────────────────────────┐
  │ VirtioVGA.kext                            │
  │  ├ VirtioGpuDevice (2D·Venus, 0.9.3)      │
  │  └ VVMetalAccelerator : IOAccelerator     │  ← 서비스 공개만. user client는 모두 거절
  └──────────────┬───────────────────────────┘
                 │ virtio-gpu (virtio-vga-gl, venus=on)
            QEMU + virglrenderer(Venus) → 호스트 Vulkan(RADV)
```

- 커널은 Metal.framework가 찾는 `IOAccelerator` 서비스만 공개하고(MA-08, MA-09), GPU 작업은 0.9.3의 Venus 경로가 맡습니다(K2, 결정 자료 "커널 인터페이스").
- Metal API는 번들이 Vulkan 위에 구현합니다. 셰이더는 번들 안의 변환기가 AIR를 SPIR-V로 바꿉니다.
- 번들은 거의 모든 GUI 프로세스에 로드되므로(MA-16) 허용되지 않은 프로세스에서는 아무 일도 하지 않습니다(§4).

## 2. 커널 (P10)

| 항목 | 설계 | 근거 |
| ---- | ---- | ---- |
| 클래스 | `VVMetalAccelerator : IOAccelerator`(공개 헤더 `IOKit/graphics/IOAccelerator.h`), `com.apple.iokit.IOGraphicsFamily`만으로 링크 | MA-09 |
| 매칭 | Info.plist 개성: `IOProviderClass IOPCIDevice`, `IOPCIMatch 0x10501af4`, `IOMatchCategory IOAccelerator`, `MetalPluginName VirtioMetal`, `MetalPluginClassName VVMetalDevice` | MA-01, spike 개성(`VirtioGpuDevice`는 `!registered`라 그 위로는 매칭 불가) |
| 켜는 조건 | `probe()`에서 `vvideo_metal=1`이고 3D(REQ-080)가 켜진 `VirtioGpuDevice`가 같은 PCI 장치에 있을 때만 매칭. 아니면 `nullptr` | REQ-090, NFR-018 |
| user client | K2: `newUserClient`는 모든 type을 `kIOReturnUnsupported`로 거절. WindowServer(type 0·4)와 `MTLIOAccelDevice`(type 5)는 거절돼도 정상 동작했음. 거절만 하므로 권한 검사는 두지 않음. K2 확정으로 type 5는 구현하지 않음(MA-33, §9-1) | MA-14, MA-22, MA-23, WI-10.002 |
| 상태 속성 | REQ-103: 번들이 아닌 커널에서 셀 수 있는 것만 공개. `VirtioGpuDevice`의 `VVMetal`(공개 결과), 서비스의 `VVMetalStats`(`refused=<합> t<type>=<n> … other=<n>`, type 0~15 따로, 포화 증가). 프로세스 이름은 기록하지 않음 | REQ-103, WI-10.002 |
| 번들 상태(WI-11.008) | 허용 프로세스의 번들이 장치·버퍼·파이프라인 생성과 실패, 명령 버퍼 제출·완료·오류를 세고 `stats` 범주 로그로 한 줄 요약을 남김(시작, 값이 바뀌었으면 10초마다, 장치 해제, 프로세스 종료). `scripts/metal-stats.sh [기간]`이 커널 속성과 프로세스별 마지막 요약·합계를 보여 줌. 같은 프로세스 안에서는 `VVMetalCopyStatistics()` | REQ-103 v2.8 |
| 장치 복구·포기 | 복구에 성공하고 3D가 남으면 서비스 유지(Venus와 같음, 돌던 작업은 번들이 장치 손실로 알림). 장치 포기 → `VVMetal = withdrawn:given-up`, 다시 협상하며 3D 손실 → `withdrawn:render-lost`로 서비스를 비동기 종료. `stop`은 게이트 안에서 넘겨받아 동기 종료 | WI-10.003, REQ-102 |
| GPU 작업 | 새 커널 경로 없음. 번들의 Vulkan 백엔드가 기존 Venus user client(`VirtioGpuUserClient`)를 씀 | 0.9.3, VENUS-DESIGN |

## 3. 번들 (P11)

### 3.1 설치와 로드

- 이름 `VirtioMetal.bundle`, 위치 `/Library/GPUBundles`만 가능합니다(MA-10). SIP 0x203이 필요하므로 시험용 VM에서만 설치합니다(Q-18 최종). 정식 스테이징은 Apple·NVIDIA 서명만 받습니다(MA-15).
- ad-hoc 서명으로 hardened runtime 프로세스에도 로드됩니다(MA-16).
- 진입 클래스 `VVMetalDevice`(`NSPrincipalClass`, `MetalPluginClassName`).

### 3.2 장치 클래스 `VVMetalDevice : _MTLDevice`

Metal이 요구하는 순서(MA-13, MA-21, MA-32)에 맞춥니다.

| 단계 | Metal의 호출·검사 | 번들의 처리 |
| ---- | ---------------- | ----------- |
| 1 | `isSubclassOfClass:[_MTLDevice class]` | `_MTLDevice` 상속(Metal.tbd의 내보낸 클래스) |
| 2 | `+allocWithZone:` | §4의 허용 검사. 허용 안 되면 `nil` |
| 3 | `-initWithAcceleratorPort:` | 직접 구현. `[super init]`(→ `-[_MTLDevice init]`) 뒤 Vulkan 백엔드 준비. 실패하면 **객체를 해제하지 않는 경로**로 실패를 표시(§4, MA-17) |
| 4 | `-_setAcceleratorService:` | 서비스 객체를 보관 |
| 5 | `conformsToProtocol:` `MTLDevice`, `MTLDeviceSPI` | 클래스 선언에서 채택 |
| 6 | `-initLimits` | 재정의해 `_limits`(필드 65개, 264바이트, MA-31)를 Vulkan 장치 한계에서 채움. 필드 이름·타입은 런타임 메타데이터의 인코딩에서 읽고, 인코딩이 예상과 다르면 장치를 만들지 않음(대상 빌드 확인, NFR-022) |
| 7 | `-featureProfile`(uint64, MA-30) | 0을 돌려줌(MA-32에서 장치 생성 확인). 유효한 값이 따로 있는지는 MU-12 잔여 |
| 8 | `MTLDeviceSPI` 필수 메서드 중 `_MTLDevice`가 구현하지 않는 19개(MA-30) | 값을 돌려주는 것(`dedicatedMemorySize`, `sharedMemorySize`, `*FPConfig`, `supportsSampleCount:` 등)은 Vulkan 장치 속성에서 답하고, 만들기 메서드(`newIndirect…`, `newVisibleFunctionTable…` 등)는 범위 밖이라 `nil` |
| 이후 | `name`, `registryID`, `newBufferWithLength:options:`, `newCommandQueue`, `newLibraryWithData:error:` 등 | REQ-093~099. 공개 `MTLDevice` 프로토콜의 메서드 |

- 지원하지 않는 기능 조회(`supportsFamily:` 등)는 구현한 범위만 참으로 답합니다(REQ-093).
- 프로토콜 메서드 가운데 구현하지 않은 것은 예외 대신 `nil`/거짓을 돌려줍니다. 어떤 메서드가 불렸는지는 디버그 빌드에서 기록합니다(관찰을 이어 가기 위해).

### 3.3 그 밖의 객체

| Metal 객체 | 번들 클래스(안) | Vulkan 대응 |
| ---------- | --------------- | ----------- |
| `MTLBuffer` | `VVMetalBuffer`(`NSObject` + 공개 `MTLBuffer` 프로토콜, MA-38) | `VkBuffer` + `VkDeviceMemory`. Shared·Managed는 host-visible·coherent로 매핑해 `contents`, Private는 device-local(`contents`는 `NULL`). 상한은 `maxBufferLength`. Private + 초기 데이터는 `nil`. `newBufferWithBytesNoCopy:`는 복사로 흉내(WI-20.003): Shared 버퍼에 사용자 메모리를 복사하고, 명령 버퍼가 처음 쓸 때(인코딩 시점)와 `didModifyRange:` 때 다시 복사, `contents`는 사용자 포인터, 해제 때 deallocator. 같은 메모리가 아니므로 GPU가 쓴 결과는 사용자 메모리에 보이지 않고, 인코딩 뒤 CPU 쓰기는 그 명령 버퍼에 보이지 않음. 페이지 정렬이 아닌 포인터와 Private은 `nil`(MA-79·80) |
| `MTLCommandQueue` | `VVMetalCommandQueue`(`NSObject` + 공개 프로토콜, MA-40) | 장치의 `VkQueue` 하나를 여러 큐가 함께 씀. 제출은 장치의 `VVMetalSubmitter`(제출 잠금 + timeline semaphore 하나 + 완료 스레드 하나). enqueue 순서대로 제출, 끝나지 않은 버퍼가 최대 수(기본 64)면 생성이 기다림 |
| `MTLCommandBuffer` | `VVMetalCommandBuffer`(`NSObject` + 공개 프로토콜, MA-40) | `VkCommandBuffer`(인코더가 붙는 WI-11.006부터, 그 전에는 semaphore 신호만 제출). 처리기는 큐마다 하나인 직렬 큐에서 scheduled → completed. 장치 손실은 `MTLCommandBufferErrorDeviceRemoved` |
| blit 인코더 | `VVMetalBlitEncoder`(`NSObject` + 공개 프로토콜, MA-41) | `vkCmdCopyBuffer`, `vkCmdFillBuffer`. Metal의 바이트 채우기는 4바이트 정렬된 가운데만 fill, 앞뒤 1~3바이트는 장치의 패턴 버퍼에서 복사. 범위 밖·다른 장치 버퍼·같은 버퍼 겹침 복사는 기록하지 않고 로그 |
| (기록) | `VVMetalRecording` | 명령 버퍼마다 `VkCommandPool`(TRANSIENT) 하나. 기록 시작·명령 사이·끝(host 읽기)에 메모리 장벽을 넣어 Metal의 자동 의존성 추적을 대신함(성능 최적화는 NFR-023 단계). 쓴 버퍼는 완료까지 붙잡고 완료 통지 뒤 풀과 함께 해제 |
| compute 인코더 | `VVMetalComputeEncoder`(`NSObject` + 공개 프로토콜, MA-42) | 바인딩 상태를 모았다가 dispatch 때 descriptor set(인코더마다 pool, 완료까지 보관) 갱신 + `vkCmdDispatch`. `setBytes`(4 KiB 이하)는 장치의 업로드 풀(64 KiB Shared 버퍼를 다시 씀, T-12)에 복사해 묶음. 사용 오류(버퍼 빠짐, 크기 초과, 지원하지 않는 명령)는 로그를 남기고 명령 버퍼를 제출하지 않은 채 `MTLCommandBufferErrorInvalidResource`로 끝냄. 나누어떨어지지 않는 `dispatchThreads:`는 크기가 다른 조각 최대 8개로 나눠 실행(§5.3, WI-29.010) |
| `MTLLibrary`·`MTLFunction` | 없음 — Metal의 `_MTLLibrary`·`_MTLFunctionInternal`을 그대로 씀(MA-36, WI-11.002b에서 정정) | 파이프라인을 만들 때 함수 객체의 `-bitcodeData`(AIR 비트코드 래퍼)를 변환기에 넘김 |
| `MTLComputePipelineState` | `VVMetalComputePipeline`(`NSObject` + 공개 프로토콜, MA-42) | 변환한 SPIR-V로 만든 `VkPipeline`(threadgroup 크기·threadgroup 메모리 길이별로 캐시, §5.3). 만들 때 기본 크기로 한 번 만들어 장치가 받는지 확인. 실패는 `nil`과 `MTLLibraryErrorDomain`(변환기 `UNSUPPORTED` → `Unsupported`, 잘못된 입력 → `CompileFailure`). reflection은 변환기가 AIR에서 읽은 인자 정보로 `MTLComputePipelineReflection`의 하위 클래스를 만들어 줌(WI-29.010) |

- 이 객체들도 Metal의 비공개 기반 클래스(`_MTLCommandQueue`, `_MTLCommandBuffer`, `_MTLCommandEncoder`, `_MTLComputePipelineState` 등, Metal.tbd에 있음)를 상속해야 하는지는 런타임 메타데이터와 실기로 관찰해 정했습니다: 모두 필요 없음(MA-38·40·41·42, **MU-15** 해결).
- 장치 손실과 GPU 오류(T-15)는 `MTLCommandBufferStatusError`와 오류 코드로 알립니다(REQ-096).

### 3.4 Vulkan 백엔드

- Mesa Venus 드라이버 `libvulkan_virtio.dylib`를 번들 `Contents/Frameworks`에 넣고 `vk_icdGetInstanceProcAddr`로 직접 씁니다(Vulkan 로더를 거치지 않아 다른 ICD 설정의 영향을 받지 않음). 빌드는 기존 `mesa/build.sh`.
- 인스턴스·장치·큐는 장치 객체마다 하나, `-initWithAcceleratorPort:`에서 만듭니다(WI-11.003에서 정정: 장치를 만들지 판단하려면 초기화 때 있어야 함). Vulkan 장치가 없으면 `[super init]` 뒤 `nil`로 Metal 장치를 만들지 않습니다(REQ-093, MA-35·37).
- ICD는 로더 없이 `vk_icdNegotiateLoaderICDInterfaceVersion`으로 인터페이스 버전(5 이상)을 맞춘 뒤 씁니다. 물리 장치는 CPU 형식(호스트 llvmpipe)을 빼고 Vulkan 1.2·timeline semaphore·compute 큐가 있는 첫 GPU를 고릅니다. 큐는 그래픽+compute 패밀리를 먼저 고릅니다(WI-15.003, §10.4). 한 번 연 ICD는 `dlclose`하지 않습니다(MA-37).
- 장치가 지원하면 `shaderInt64`를 켭니다(변환 결과의 i64 첨자, §5.3). 지원하지 않으면 Int64를 쓰는 셰이더는 파이프라인 생성 오류입니다(WI-11.007).
- 장치 손실을 알면(제출·완료 대기의 `VK_ERROR_DEVICE_LOST`) 그 뒤로는 Vulkan 함수(생성·해제·기록 종료)를 부르지 않습니다. Mesa Venus는 FATAL로 표시된 ring에 명령을 쓰면 프로세스를 abort하기 때문입니다(MA-43). 해제하지 못한 객체는 프로세스가 끝날 때 커널이 회수합니다(REQ-102).
- 번들에는 release ICD만 넣습니다(debug ICD에는 빌드 경로가 남음). Mesa 라이선스(MIT)는 `Contents/Resources/MESA-LICENSE.rst`로 넣습니다(NFR-021).

## 4. 허용 프로세스와 안전 장치 (Q-19, R-18, R-22)

1. `+allocWithZone:`의 **첫 일**로 허용 여부를 판단합니다. 조건: 환경 변수 `VVMETAL_ENABLE=1`, OS 빌드 `24H241`(NFR-022), Metal 비공개 인터페이스(`MTLDeviceSPI`, `_limits` 배치, `_MTLFunctionInternal`의 `-bitcodeData`, WI-11.007), 커널 서비스가 공개됨. 하나라도 아니면 Metal·IOKit·Vulkan을 부르지 않고 `nil`을 돌려줍니다(MA-18). (WI-14.002) WindowServer는 환경 변수를 줄 수 없으므로, 실행 파일 경로가 WindowServer이고 커널 서비스에 `VVMetalWindowServer` 속성(boot-arg `vvideo_metal_ws=1`)이 있을 때 환경 변수 대신 허용합니다(REQ-116, MA-51). 경로 비교가 먼저라 다른 프로세스는 IOKit을 부르지 않습니다. 이렇게 허용됐거나 `VVMETAL_OBSERVE=1`이면 장치를 만들기 전에 관찰 기록(`VVMetalObserve`)을 깝니다.
2. `-initWithAcceleratorPort:`는 **먼저 `[super init]`를 부르고**, 그 뒤 초기화(Vulkan 장치 등)가 실패하면 `nil`을 돌려줘 장치를 만들지 않습니다(MA-35, WI-11.002에서 정정). 상위 초기화 전에 `nil`을 돌려주면 `-[_MTLDevice dealloc]`에서 프로세스가 죽습니다(MA-17). 처음 설계한 "실패한 장치"로 남기는 방식은 쓰지 않습니다.
3. 번들 코드에서 예외를 밖으로 던지지 않습니다. assertion으로 끝나는 Metal의 검사(MA-21)를 통과하지 못하는 상태에서는 장치를 만들지 않습니다.
4. 허용 목록(WI-27.004, REQ-125, Q-28): 환경 변수가 없고 WindowServer가 아니면 `/Library/Application Support/VirtioVGA/metal-apps.txt`를 봅니다. 파일이 없으면 lstat 하나로 끝납니다(대부분의 GUI 프로세스). 있으면 파일과 폴더가 root 소유이고 그룹·다른 사용자가 쓸 수 없는지 보고(아니면 무시하고 오류 기록), 실행 파일이 `/System` 아래이거나 번들 ID가 `com.apple.`로 시작하면 거절, 아니면 `O_NOFOLLOW`로 연 파일(64 KiB 이하)에서 번들 ID 줄을 찾습니다. 결과는 프로세스마다 한 번 계산합니다. 판단 함수는 `bundle/src/VVMetalAllowList.h`(단위 시험 `tests/MetalAllowListTests.cpp`), 목록 관리는 `packaging/metal-apps.sh`.
5. 시험 번들을 `/Library/GPUBundles`에 둔 채 재부팅하기 전에, 허용되지 않은 프로세스에서 `nil`로 끝나는지 먼저 확인합니다(CLAUDE.md).

## 5. 셰이더 변환기 `libvvair2spv` (P12)

### 5.1 구조

```
함수 객체 ─► -bitcodeData ─► AIR 비트코드 래퍼 검증(자체, MIT) ─► 비트코드
                                           │
                                           ▼
                                  LLVM BitReader·Core (정적 링크, Apache-2.0 with LLVM exception)
                                           │ llvm::Module
                                           ▼
                                  AIR 해석: !air.kernel 인자 표, 주소 공간, 내장 변수
                                           │
                                           ▼
                                  SPIR-V 생성기(자체) ─► VkShaderModule   (spirv-val 검증은 시험 때만, REQ-101 v2.9)
```

- 입력은 Metal이 만든 함수 객체의 AIR 비트코드 래퍼입니다(MA-36, WI-11.002b에서 정정: 소스·metallib 모두 Metal이 라이브러리를 만들므로 번들에 metallib 컨테이너 파서가 필요 없음). 래퍼의 머리·길이·오프셋을 모두 검사하고 무작위 입력 시험을 합니다(NFR-019). metallib 형식(MA-25)은 시험용 입력을 만들 때만 씁니다. — WI-13.002b에서 바뀜: 망가진 metallib이 Metal 안의 assert로 앱을 abort시키고(MA-45) LLVM에도 닿으므로, 번들이 Metal에 넘기기 전에 metallib을 검사합니다(2026-12-04 사용자 결정 "metallib 사전 검증 추가"). 구현(WI-13.002b): `VVMetalLibraryCheck`가 헤더·구역 범위·함수 항목 태그·함수 종류(0~8)·모듈 래퍼·(EXECUTE 형식) 해시를 보고, 장치가 `newLibraryWithData:`·`newLibraryWithURL:`·`newLibraryWithFile:`·`newDefaultLibrary`·`newDefaultLibraryWithBundle:`를 재정의해 거부하면 `nil`과 `MTLLibraryErrorDomain` 1을 돌려줍니다. 매직이 `MTLB`가 아닌 형식은 Metal에 맡깁니다(MA-47).
- 변환하는 동안 감시합니다(`VVMetalConversionGuard`, WI-13.002): 5초를 넘거나 프로세스 메모리가 2 GB 넘게 늘면 원인을 fault 로그로 남기고 프로세스를 끝냅니다. macOS의 LLVM이 일부 망가진 비트코드에서 멈추지 않고 메모리를 계속 늘리기 때문입니다(MA-45, 2026-12-04 사용자 결정 "번들 감시로 빨리 끝냄"). 끝나는 범위는 LLVM 충돌과 같은 호출 프로세스 하나입니다(NFR-019 v2.9). — WI-18.001에서 바뀜: 시간은 변환 스레드가 쓴 CPU 시간(`thread_info`)으로 잽니다. 벽시계로 재면 WindowServer가 파이프라인 수십 개를 한꺼번에 변환할 때 CPU 경쟁으로 늦어진 정상 변환도 끝냈습니다(MA-72). 멈춘 LLVM은 CPU를 계속 쓰거나 메모리를 늘리므로 그대로 잡힙니다(MA-73). 스레드 정보를 읽지 못하면 벽시계로 판단합니다.
- AIR 읽기는 LLVM 라이브러리로 합니다(Q-20 A, MA-26). VM에서 쓸 LLVM은 §9 결정 2.
- 변환기는 커널·Metal에 의존하지 않는 C++ 라이브러리로 두고 리눅스·macOS 양쪽에서 단위 시험합니다(NFR-024). 리눅스에서는 `llvm-19`로 바로 시험할 수 있습니다.

### 5.2 M7 지원 범위(MA-27에서 시작)

| AIR 요소 | SPIR-V |
| -------- | ------ |
| 정수·실수 산술(`add`, `sub`, `mul`, `shl`, `lshr`, `fadd`, `fmul`), 비교(`icmp`), 변환(`zext`), `extractelement` | 대응 명령 |
| `br`, `phi`, `ret` | 구조화 제어 흐름(`OpSelectionMerge`, `OpLoopMerge`). 구조화할 수 없는 흐름은 오류(REQ-101). (WI-16.002) `switch`·`unreachable`과 재작성은 §5.7 |
| `load`, `store`, `getelementptr`(주소 공간 1·2·3) | `StorageBuffer`·`Workgroup` 포인터와 `OpAccessChain` |
| `@air.wg.barrier` | `OpControlBarrier` |
| 내장 변수 인자(`air.thread_position_in_grid` 등) | `LocalInvocationId`, `WorkgroupSize`, `WorkgroupId`, `NumWorkgroups`와 격자 값(§5.3 표, WI-29.010) |
| 그 밖의 `@air.*` 내장 함수, 텍스처·샘플러, 부동소수 특수 함수 | M7 범위 밖 → 이름을 담은 오류(REQ-101) |

### 5.3 인자 배치 원칙

WI-12.006에서 확정한 대응입니다(`converter/src/spirv/Generator.cpp`). 번들(WI-11.007)은 파이프라인을 만들 때 이 표대로 descriptor와 specialization constant를 채웁니다.

| Metal | Vulkan(변환 결과) | 번들이 할 일 |
| ----- | ----------------- | ------------ |
| `[[buffer(n)]]` 장치 버퍼(주소 공간 1) | descriptor set 0, binding n, `StorageBuffer` 변수, 형식 `struct { uint words[]; }`(Block, ArrayStride 4) | `setBuffer:offset:atIndex:` n의 버퍼를 binding n에(offset 포함) |
| `[[buffer(n)]]` 상수 버퍼(주소 공간 2) | 위와 같고 변수에 `NonWritable` | 같음 |
| `setBytes:length:atIndex:` | (같은 binding) | 번들이 만든 작은 버퍼(4 KiB 이하는 재사용 풀)를 binding n에 |
| `[[threadgroup(n)]]` 메모리(주소 공간 3) | `Workgroup` 변수 `uint[길이]`, 길이는 SpecId 100+n의 spec 상수(32비트 워드 수, 기본 1) | `setThreadgroupMemoryLength:atIndex:` n ÷ 4를 SpecId 100+n에 |
| threadgroup 크기 | SpecId 0·1·2(기본 1)를 묶은 spec 상수 합성, `BuiltIn WorkgroupSize`로 꾸밈(`LocalSize 1 1 1`을 덮음) | dispatch의 threadsPerThreadgroup를 SpecId 0·1·2에, 크기별로 파이프라인 캐시 |
| dispatch가 정한 threadgroup 크기(WI-29.010) | SpecId 3·4·5(기본 0 = SpecId 0·1·2와 같음). `[[dispatch_threads_per_threadgroup]]`의 값 | 격자의 가장자리 조각에만 threadsPerThreadgroup. 조각의 실제 크기는 SpecId 0·1·2 |
| `[[thread_position_in_grid]]` | `WorkgroupId × dispatch가 정한 크기 + LocalInvocationId`. `GlobalInvocationId`는 조각의 크기로 계산되어 가장자리에서 틀림 | 가장자리 조각은 `VK_PIPELINE_CREATE_DISPATCH_BASE_BIT` 파이프라인과 `vkCmdDispatchBase`(조각의 첫 위치) |
| `[[threads_per_grid]]`, `[[threadgroups_per_grid]]` | push constant 32바이트(offset 0, 16의 uvec3). 0이면 `NumWorkgroups`에서 구함 | 격자를 조각으로 나눈 dispatch만 값을 넣고, 나누어떨어지는 격자와 간접 dispatch는 0 |
| `[[thread_position_in_threadgroup]]` | `BuiltIn LocalInvocationId` | — |
| `[[threadgroup_position_in_grid]]` | `BuiltIn WorkgroupId` | — |
| `[[threads_per_threadgroup]]` | 위 `WorkgroupSize` spec 상수 | — |
| `threadgroup_barrier(mem_flags)` = `@air.wg.barrier(flags, 1)` | `OpControlBarrier Workgroup`, 메모리 범위 Workgroup(장치 메모리 비트가 있으면 Device), 의미 AcquireRelease + WorkgroupMemory(비트 2)·UniformMemory(비트 1) | — |

- 포인터: LLVM 19의 AIR 포인터는 형식이 없으므로(opaque), "어느 버퍼인가 + 바이트 오프셋(uint32)"으로 추적하고 `load`·`store`는 4바이트 워드 단위로 합니다. 32비트 스칼라, 64비트 스칼라(워드 2개), 32비트 원소 벡터만 읽고 씁니다. 더 좁은 형식(char, half, short)과 4바이트로 정렬되지 않은 접근은 이름을 담은 오류입니다(REQ-101).
- `getelementptr`의 오프셋은 AIR datalayout의 자연 정렬 규칙(`converter/src/ir/Layout.cpp`, float3은 16바이트)으로 계산합니다.
- 변환 결과는 `Int64` 기능을 쓸 수 있습니다(첨자가 i64). 번들은 장치가 지원하면 Vulkan 장치를 만들 때 `shaderInt64`를 켭니다(WI-11.007, §3.4).
- 번들은 변환기 결과의 `buffer_mask`·`threadgroup_mask`(선언한 `[[buffer(n)]]`·`[[threadgroup(n)]]` 번호)로 descriptor set layout과 spec 상수를 만듭니다(WI-11.007). 커널이 선언한 버퍼가 묶이지 않았거나 threadgroup 메모리 길이가 없으면 dispatch를 기록하지 않습니다(§3.3).

### 5.4 WindowServer 셰이더 변환 범위 초안 (REQ-118, WI-14.006)

WindowServer(SkyLight)와 QuartzCore의 셰이더 198개를 분석한 결과(METAL-ANALYSIS MA-56)로 정한 초안입니다. 확정은 M8 결정 때 합니다. 이 셰이더들은 WindowServer가 Metal로 합성할 때 쓰는 것인데, WI-14.005b에서 본 첫 단계(가속 표면에 CPU 합성 결과를 받기, MA-55)에는 셰이더가 필요 없습니다.

| 묶음 | 요소 | 쓰는 함수 수(SkyLight / QuartzCore) | SPIR-V·Vulkan 대응 | 제안 |
| ---- | ---- | ----------------------------------- | ------------------ | ---- |
| 진입점 | 정점·조각 셰이더, 단계 입출력, 위치, 보간 | 32 / 143 | `Vertex`·`Fragment` 실행 모델, `Location`·`BuiltIn Position` | 1단계 |
| 텍스처 | 2D 표본(`sample_texture_2d`), 읽기·쓰기, 크기 조회, 샘플러 | 23 / 75 표본, 5·5 / 19·8 읽기·쓰기 | `OpImageSampleImplicitLod`·`OpImageRead`·`OpImageWrite`, combined image sampler | 1단계 |
| 형식 | `half`(f16), 형 변환(`convert`), 16비트 정수 | half 5 / 69, 변환 12 / 45 | `Float16`·`Int16` 기능(장치 지원 확인 필요) | 1단계 |
| 수학 | `dot`, `fmax`·`fmin`, `sqrt`·`rsqrt`, `saturate`·`clamp`, `mix`, `fma`, `floor`·`ceil`·`fract`, `fabs`, `pow`·`exp`·`log`·`atan2`, `sign` | 대부분의 함수 | `GLSL.std.450` 확장 명령, `OpDot` | 1단계 |
| 조각 전용 | 미분(`dfdx`·`dfdy`·`fwidth`), `discard_fragment` | 미분 3 / 5 이상, discard 1 / 0 | `OpDPdx`·`OpDPdy`·`OpFwidth`, `OpKill` 또는 `OpDemoteToHelperInvocation` | 1단계 |
| 함수 상수 | `normalize_function_constant_predicate`, `is_function_constant_defined` | 8 / 7 | specialization constant | 1단계 |
| 그 밖의 텍스처 | 1D·1D 배열·3D 표본, 빈 텍스처 | 5 / 6 | 같은 이미지 명령, 차원만 다름 | 2단계 |
| SIMD·quad | `simd_shuffle_and_fill_down`, `simd_sum`, `quad_shuffle_xor`, `get_simdgroup_size` | 0 / 7 이상 | subgroup 연산(`GroupNonUniform*`) | 2단계 |
| imageblock·타일 | `load/store.implicit_imageblock`, 타일 함수 | 0 / 13 | 대응 없음 | 범위 밖(x86에서 쓰는지 미확인) |

- 1단계는 SkyLight의 합성(`UberComposite*`, `SimpleTexture*`, 그림자 흐림)에 필요한 것, 2단계는 QuartzCore의 나머지입니다. 묶음 나눔은 함수 이름과 기호 빈도로 정한 것이라 실제로 어떤 함수가 불리는지는 Metal 합성이 동작한 뒤 관찰로 확인해야 합니다.
- 렌더 파이프라인, 렌더 패스, 텍스처 객체(REQ-111·112)는 변환기 밖의 번들 일입니다.

### 5.5 정점·조각 단계 입출력 (WI-15.004)

변환기의 `vvair2spv_convert_function`이 커널·정점·조각 함수를 받습니다(`vvair2spv_convert`는 커널만). AIR 구조는 MA-61입니다. 렌더 파이프라인(WI-15.006)은 정점 함수를 먼저 바꾸고, 그 결과의 `varyings`(사용자 출력의 varying 이름, Location 순서)를 `vvair2spv_options`로 넘겨 조각 함수를 바꿉니다.

| Metal | Vulkan(변환 결과) | 번들이 할 일 |
| ----- | ----------------- | ------------ |
| 정점 함수, 조각 함수 | `Vertex`, `Fragment` 실행 모델(진입점 `main`). 조각은 `OriginUpperLeft` | — |
| `[[vertex_id]]`, `[[instance_id]]` | `BuiltIn VertexIndex`, `InstanceIndex`(둘 다 시작 정점·인스턴스를 더한 값으로 Metal과 같음) | 그리기의 시작 정점·인스턴스를 `firstVertex`·`firstInstance`에 |
| `[[base_vertex]]`, `[[base_instance]]` | `BuiltIn BaseVertex`, `BaseInstance`(`DrawParameters` 기능) | 장치 기능 `shaderDrawParameters` |
| `[[stage_in]]`의 `[[attribute(n)]]` | `Input` 변수 `Location n`(형식은 셰이더 선언), 결과 `vertex_input_mask` 비트 n | 정점 서술자 → `VkVertexInputAttributeDescription`(location n) |
| 정점 버퍼를 `[[vertex_id]]`로 읽음 | §5.3의 버퍼와 같음 | §5.3 |
| `[[position]]` 출력 | `Output` 변수 `BuiltIn Position` | 뷰포트 높이를 음수로(Metal 정규화 좌표는 y가 위쪽 +1) |
| 사용자 출력(구조체 필드) | `Output` 변수 `Location k`(k = 정점 함수의 사용자 출력 순서), 결과 `varyings[k]` = varying 이름 | 조각 변환에 `varyings`를 넘김 |
| 조각 `[[position]]` | `BuiltIn FragCoord`(왼쪽 위 원점, 픽셀 중심 .5, 깊이, 1/w로 Metal과 같음) | — |
| `[[front_facing]]` | `BuiltIn FrontFacing`(bool) | `frontFacingWinding`을 같은 값의 `frontFace`로(음수 높이 뷰포트에서 감기 방향이 Metal과 같아짐, render-run으로 확인) |
| 조각 `[[stage_in]]` 필드 | `Input` 변수, `Location` = 정점 `varyings`에서 같은 이름의 번호. `[[flat]]` → `Flat`(정수 입력은 늘 `Flat`), `center_no_perspective` → `NoPerspective`, `centroid_*` → `Centroid`, `sample_*` → `Sample`(`SampleRateShading`) | — |
| 정점이 내지 않는 조각 입력 | 쓰지 않는 입력(`air.arg_unused`)이면 변수를 만들지 않음. 쓰면 `VVAIR2SPV_UNSUPPORTED`(Metal도 파이프라인을 만들지 않음) | — |
| `[[color(n)]]`(이중 소스 `index(i)`) | `Output` 변수 `Location n`(i가 1이면 `Index 1`), 결과 `render_target_mask` 비트 n | 색 첨부 n |
| `[[buffer(n)]]` | 정점 단계 descriptor set 0, 조각 단계 set 1의 binding n(§5.3의 형식). 읽기만 하는 장치 버퍼(`air.read`)도 `NonWritable` | 파이프라인 layout은 set 0(정점)·set 1(조각) |
| `float(uint)` 등 형 변환 `@air.convert.*` | `OpConvertUToF`·`OpConvertSToF`·`OpConvertFToU/S`·`OpFConvert`·`OpUConvert/SConvert` | — |

- 구조체 반환은 LLVM packed 구조체(`<{...}>`)를 `insertvalue`로 채운 값이고, 출력 메타데이터 순서가 필드 순서입니다. `ret`에서 필드마다 `OpCompositeExtract` 후 Output 변수에 씁니다.
- `flat` 입력은 Vulkan 기본(첫 정점)의 값을 씁니다. Metal이 어느 정점 값을 쓰는지는 확인하지 않았습니다(WI-15.006의 VM 렌더로 확인).
- 아직 없는 것(이름을 담은 `VVAIR2SPV_UNSUPPORTED`): 깊이·`sample_mask`·점 크기·clip distance 출력, `sample_id` 입력, 텍스처·샘플러·수학 함수·`discard`·half(WI-15.005), bool varying.

### 5.6 텍스처·샘플러·수학·조각 전용 기능 (WI-15.005)

AIR 형식은 MA-62입니다. 변환 결과의 `bindings`(종류, binding 번호, Metal 번호, 이미지 차원·배열 여부, 상수 샘플러 값)가 번들이 descriptor set layout을 만들 근거입니다.

| Metal | Vulkan(변환 결과) | 번들이 할 일 |
| ----- | ----------------- | ------------ |
| `texture1d`·`texture1d_array`·`texture2d`·`texture2d_array`·`texture3d`·`texturecube`의 `float`·`half` | `UniformConstant` 변수 `OpTypeImage`(표본 형식 float32, 형식 Unknown), binding `32 + n`(단계별 set). `sample`·`read` 접근은 sampled image(Sampled 1), `write`·`read_write`는 storage image(Sampled 2, 쓰기 전용은 `NonReadable`) | `VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE`·`STORAGE_IMAGE`, 이미지 뷰 종류는 결과의 차원·배열 여부, 레이아웃 GENERAL(§10.4) |
| `sampler` 인자 `[[sampler(n)]]` | `OpTypeSampler` 변수, binding `160 + n` | `VK_DESCRIPTOR_TYPE_SAMPLER`, `setFragmentSamplerState:atIndex:` n의 VkSampler |
| 셰이더 안 `constexpr sampler` | `OpTypeSampler` 변수, binding `176 + k`(k = 모듈 안 순번), 결과에 AIR 값 `[2 x i64]` | `vvair2spv_decode_constant_sampler`로 풀어(`MTLSamplerDescriptor`와 같은 번호) VkSampler를 만들어 묶음 |
| `t.sample(s, uv[, offset][, bias/level/min_lod_clamp])` | `OpSampledImage` + `OpImageSampleImplicitLod`(조각, `Bias`) 또는 `ExplicitLod`(level, 그리고 조각 밖은 LOD 0), `ConstOffset`, `MinLod`(기능 `MinLod`). half 결과는 `OpFConvert` | 조각 밖 LOD 0은 Metal 규칙과 같음. `shaderResourceMinLod` |
| 1D 배열 표본(배열 번호) | 좌표 `(x, float(번호))` | — |
| `t.read(uint2/ushort2[, lod])` | sampled image는 `OpImageFetch`(`Lod`), storage image는 `OpImageRead`(LOD 0만) | `shaderStorageImageReadWithoutFormat` |
| `t.write(value, coord)` | `OpImageWrite`(half 값은 float로 넓힘, LOD 0만) | `shaderStorageImageWriteWithoutFormat` |
| `get_width`·`get_height`·`get_num_mip_levels` | `OpImageQuerySizeLod`·`OpImageQuerySize`·`OpImageQueryLevels`(기능 `ImageQuery`) | — |
| 수학(`fabs`·`floor`·`ceil`·`fract`·`trunc`·`round`·`rint`(WI-20.007, `RoundEven`)·`sqrt`·`rsqrt`·`exp`·`exp2`·`log`·`log2`·`sin`·`cos`·`tan`·`sign`·`fmin`·`fmax`·`pow`·`powr`·`atan2`·`step`·`clamp`·`mix`·`fma`·`smoothstep`·`saturate`, `fast_` 변형 포함) | `GLSL.std.450`(`saturate`는 `FClamp(x, 0, 1)`), `dot` → `OpDot`, `any`·`all` → `OpAny`·`OpAll` | — |
| `dfdx`·`dfdy`·`fwidth`(조각만) | `OpDPdx`·`OpDPdy`·`OpFwidth` | — |
| `discard_fragment()`(조각만) | `OpDemoteToHelperInvocation`(`SPV_EXT_demote_to_helper_invocation`) | `shaderDemoteToHelperInvocation`(Vulkan 1.3) |
| bool 벡터 → 수(`float3(bool3)`) | `OpSelect(b, 1, 0)` | — |
| 버퍼의 8·16비트 값 읽기(`bool`·`char`·`ushort`·`half`, 벡터 4개까지) | 원소를 담은 워드를 읽어 밀고 `OpUConvert`로 좁힘(half는 `OpBitcast`) | `shaderInt8`·`shaderInt16`·`shaderFloat16` |
| 계산 단계 `ushort`·`ushort2` 내장 변수 | uint 값을 `OpUConvert`로 좁힘 | `shaderInt16` |
| 함수 상수 | 받지 않음(특수화하지 않은 모듈은 이름을 담은 `VVAIR2SPV_UNSUPPORTED`). Metal이 `newFunctionWithName:constantValues:`로 특수화한 함수의 비트코드는 상수가 접히고 인라인되어 함수 1개다(MA-62) | 특수화한 함수 객체의 비트코드를 넘김 |
| (WI-16.003) 정수 텍스처 `int`·`short`·`uint`·`ushort` | 표본 형식 32비트 정수(`int`·`short`는 부호 있는 `OpTypeInt 32 1`, 이미지 형식 SINT와 맞춤), 결과·쓰기 값은 `uint4`·`int4`(부호 있는 값은 `OpBitcast`, 16비트는 좁히거나 넓힘) | 정수 형식(`RGBA8Uint` 등)의 뷰, 필터링 없음 |
| (WI-16.003) 수 → bool(`@air.convert.u.i1.f.f32` 등) | 실수는 `OpFUnordNotEqual`(NaN도 참), 정수는 `OpINotEqual`, 0과 비교 | — |
| (WI-16.003) 정수 `min`·`max`·`clamp`·`abs`(`@air.min.s.i32` 등) | `GLSL.std.450`의 `SMin`·`UMin`·`SMax`·`UMax`·`SClamp`·`UClamp`·`SAbs`(부호는 이름의 `s`·`u`, 부호 없는 `abs`는 값 그대로) | — |
| (WI-16.003) `unpack_unorm4x8_to_float` 등, `pack_float_to_snorm4x8` 등(4×8·2×16, unorm·snorm) | `GLSL.std.450` `Unpack*`·`Pack*`(half는 float로 넓히거나 좁힘) | — |
| (WI-16.003) `ushort` `vertex_id`·`instance_id`·`base_*`, `thread_index_in_threadgroup`(`uint`·`ushort`), `threadgroups_per_grid` | uint 내장 변수(`VertexIndex` 등, `LocalInvocationIndex`, `NumWorkgroups`)를 읽고 ushort면 `OpUConvert` | `shaderInt16` |
| (WI-16.003) 정점 출력 `[[point_size]]`, 조각 입력 `[[point_coord]]` | `PointSize`, `PointCoord`(둘 다 왼쪽 위 원점) | 점 그리기 topology |
| (WI-16.003) 같은 주소 공간의 포인터 `bitcast` | 기준 메모리·오프셋을 그대로 넘김(명령 없음) | — |
| (WI-17.003) `texture3d`의 `sample`(`@air.sample_texture_3d.*`, QuartzCore 3D LUT) | 2D와 같은 `OpImageSample*`(좌표 float3, 상수 오프셋 int3) | 3D 이미지 뷰 |
| (WI-17.003) `fmin3`·`fmax3`·`fmedian3` | `GLSL.std.450` `FMin`·`FMax`를 이어 붙임(median = max(min(a, b), min(max(a, b), c))) | — |
| (WI-17.003) half 값의 `dfdx`·`dfdy`·`fwidth` | float로 넓혀 미분하고 좁힘(SPIR-V 미분은 32비트 실수만) | — |
| (WI-17.003) 같은 내장 입력(`[[position]]` 등)을 받는 인자가 여럿 | 입력 변수 하나를 같이 씀(Vulkan은 같은 BuiltIn 입력 변수를 하나만 허용) | — |

- (WI-27.008) 깊이 텍스처 `depth2d`·`depth2d_array<float>`는 Depth 1인 이미지 형식이고, `sample_compare_depth_2d`는 `OpImageSampleDref*`(비교 함수는 샘플러의 compareOp: 번들이 `compareFunction`과 상수 샘플러의 `compare_func`에서 정함), `sample_depth_2d`는 표본의 x, `read_depth_2d`는 `OpImageFetch`의 x입니다. AIR의 깊이 함수에는 샘플러 뒤에 `i32 1`이 하나 더 있습니다. 기울기 표본 `sample_texture_2d_grad`(텍스처, 샘플러, 좌표, dPdx, dPdy, min_lod_clamp, i1, 오프셋, i32)는 `OpImageSampleExplicitLod` + Grad입니다.
- (WI-27.008) 버퍼의 8·16비트 쓰기: 원소 전체가 4바이트 배수이고 4바이트로 정렬되면(`uchar4`, `half2`, `half4`) 워드로 묶어 그대로 쓰고, 아니면 원소가 든 워드에서 자기 바이트만 바꿉니다(장치·threadgroup 메모리는 원자 and로 지우고 원자 or로 넣음, 지역 변수는 읽고 고쳐 쓰기). 같은 워드의 다른 원소를 다른 스레드가 동시에 써도 서로 지우지 않습니다. LLVM `freeze`는 값 복사입니다(WI-27.003).
- framebuffer fetch(조각에서 `[[color(n)]]` 읽기, WI-27.007 취소)는 받지 않습니다(이름을 담은 `VVAIR2SPV_UNSUPPORTED`). 정수 텍스처는 WI-16.003, 함수 호출과 지역 변수는 WI-17.001·002(§5.8)에서 넣었습니다. 상수가 아닌 표본 오프셋은 SPIR-V `Offset` 피연산자가 Vulkan에서 gather 명령에만 허용되어(VUID-RuntimeSpirv-Offset-10213), LOD가 0으로 정해진 표본만 좌표에 오프셋 ÷ 텍스처 크기를 더해 처리합니다(WI-29.010b). 이때 픽셀 좌표 샘플러를 묶으면 명령 버퍼가 오류로 끝납니다. 다른 LOD는 mip 단계 선택이 달라져 받지 않습니다(WI-17.003).
- 2D 배열·큐브·3D·1D 텍스처의 표본(큐브 읽기·쓰기 제외), 읽기, 쓰기, 크기와 네 텍셀 모으기(`gather`)를 받습니다(WI-29.010b). 배열 번호는 좌표의 마지막 성분이 됩니다. 조각 함수의 `[[depth]]` 출력은 `FragDepth`입니다.
- 상수 샘플러의 비교 함수는 `less`만 관찰했습니다. 다른 비교 함수의 값은 거절합니다.

### 5.7 구조화 제어 흐름 재작성 (WI-16.002)

SPIR-V(Shader)는 구조화 제어 흐름만 받습니다(§2.11). Metal 컴파일러가 남기는 흐름 가운데 짧은 회로 `a || b`(MA-65의 `TimgXc_Ialp`), `switch`, 조건문 갈래 안의 break는 그대로 옮길 수 없어 WI-15까지는 오류였습니다. 구조화(`Structurizer`) 앞뒤에 의미를 바꾸지 않는 재작성(`CfgRewrite`)을 둡니다.

| 단계 | 하는 일 | 고치는 모양 |
| ---- | ------- | ----------- |
| 정규화(항상) | 같은 앞 블록의 phi 항목 중복 제거, `unreachable`로 끝나는 갈래를 다른 갈래로, `ret` 블록이 여럿이면 하나로(반환 값은 phi), 반복문 출구 대상이 여럿이면 선택 값 phi를 둔 출구 블록 하나와 분배 블록(`icmp`·`br`)으로(안쪽 반복문부터) | 이른 반환, break와 return이 섞인 반복문, 모든 경우를 다룬 `switch`의 unreachable 기본 대상 |
| 꼬리 복제(구조화가 알려 줄 때) | 구문 밖 가운데로 들어가는 간선의 대상이 지배하는 블록들을 복제해 그 간선만 복제본으로 보냄. 한 번에 4096 명령까지 | 짧은 회로, `switch` 경우 넘어감(fallthrough), 다른 갈래로 들어가는 분기 |
| break 모으기(구조화가 알려 줄 때) | 반복문 안 break 간선을 continue 블록 앞의 모음 블록으로 돌리고, 모음 블록이 표시 값(phi)으로 나가거나 continue로 감. `switch`에서 나가는 경우는 전달 블록으로 나눔 | 조건문 갈래 안의 break(직후 후지배자가 반복문 밖) |
| SSA 복구(재작성 뒤) | 정의가 사용을 지배하지 않게 된 값마다 반복 지배 경계에 phi(정의가 없는 경로는 `OpUndef`) | 위 재작성이 만든 경로의 값 |

- 구조화가 재작성으로 고칠 수 있는 곳에서 실패하면, 재작성한 뒤 처음 함수부터 다시 구조화합니다. 재작성은 64번, 함수 크기는 처음의 4배 + 1024 명령까지입니다. 넘으면 이유를 담은 `VVAIR2SPV_UNSUPPORTED`입니다.
- `switch`는 `OpSelectionMerge` + `OpSwitch`(경우 값 리터럴은 선택 값 너비, 부호 없음)입니다. 반복문의 머리·합류·continue로 바로 가는 경우는 전달 블록을 두어 경우 구문 안에서 break·continue 합니다.
- 비가역 흐름, 모든 갈래가 `unreachable`인 조건문, 포인터 값이 재작성한 흐름을 건너는 경우는 그대로 오류입니다.
- 재작성이 필요 없는 함수의 출력은 바뀌지 않습니다(기존 fixture의 SPIR-V가 WI-16.002 전과 바이트 단위로 같음, MA-66).

### 5.8 함수 호출 인라인 (WI-17.001)

Metal 컴파일러는 대부분의 함수를 인라인하지만 `noinline` 함수(QuartzCore UberShader의 `apply_color_opcode_noinline` 등)와 큰 함수는 호출로 남깁니다(MA-68). SPIR-V 함수로 따로 내보내면 포인터 인자(버퍼·텍스처·샘플러·지역 변수)를 함수 경계 너머로 추적해야 하므로, 생성 전에 IR 단계에서 모두 진입 함수 안으로 인라인합니다. LLVM 인라인 라이브러리(TransformUtils)는 더하지 않습니다(번들 크기와 VM의 LLVM 빌드를 그대로 둠).

| 단계 | 하는 일 |
| ---- | ------- |
| 읽기 | 리더가 진입 함수에서 (다른 함수를 거쳐서도) 닿는 모듈 안 함수(정의가 있고 `@air.*`·`@llvm.*`가 아닌 것)를 `ir::Module::functions`로 읽습니다 |
| 호출된 함수 준비 | 그 함수 안의 호출을 먼저 인라인하고, 그 함수를 혼자 구조화합니다(§5.7의 정규화·재작성). 입구 하나·`ret` 하나인 구조화된 영역이 되어 호출한 쪽에 넣어도 구조가 깨지지 않습니다. 먼저 구조화하지 않으면 호출된 함수의 이른 반환이 호출한 쪽 나머지 전체로 가는 분기가 됩니다 |
| 인라인 | 호출 지점에서 블록을 나누고, 준비한 함수의 블록·명령을 복제해 인자를 실제 값으로 바꾸고, `ret`는 이어지는 블록으로 가는 분기와 반환 값(phi)으로 바꿉니다 |
| 오류 | 재귀 호출(`recursive call to <이름>`), 인라인 뒤 명령 2^18개 초과. 모듈 밖 함수·간접 호출은 생성 단계의 `call to <이름> is not supported` |

- 구조화 재작성(§5.7)에 더한 것: 공유 꼬리가 256 명령보다 크면 복제 대신 모음 블록 J로 고칩니다. 공유 대상 s(직접 지배자 P, P의 직후 후지배자 M)로 들어가는 간선과, P의 구문 안 s 밖에서 M으로 가는 간선을 J로 모으고, J의 표시 값(phi)으로 s나 M으로 갑니다. 짧은 회로 `if (a || b) { 큰 본문 }`을 `t = a || b; if (t) { 본문 }`으로 바꾸는 것과 같습니다. 인라인한 UberShader의 본문은 4천 명령이 넘었습니다(MA-69).
- (WI-17.002) 지역 변수 `alloca`(주소 공간 0, 원소 수 상수): 워드 배열 `Function` 변수(입구 블록 맨 앞)로 만들고, 읽기·쓰기·`getelementptr`는 버퍼·threadgroup과 같은 기준 메모리 + 바이트 오프셋으로 다룹니다. 참조 인자(`thread T &`), 동적 첨자 배열, 구조체가 여기에 해당합니다. 16 KB 초과, 원소 수가 변하는 `alloca`는 오류입니다. `llvm.lifetime.*`은 무시합니다.
- 구조화는 흐름 분석을 흐름이 바뀔 때만 다시 하고, 지배 관계는 지배자 트리의 전위·후위 번호로 봅니다. 인라인한 `Xgc`의 변환 시간은 리눅스 release 빌드에서 약 2.2초 → 0.6초입니다(MA-69).

### 5.9 compute 원자 연산·SIMD 그룹 함수 (WI-27.001, REQ-120)

장치 지원과 사용 수(METAL-ANALYSIS MA-109)로 정한 넣을 목록입니다. 순서는 사용 수가 많은 것부터이고, 장치가 지원하지 않는 것은 이름을 남기고 거절합니다(REQ-101).

| 묶음 | AIR 호출 | SPIR-V·Vulkan 대응 | 넣는 곳 |
| ---- | -------- | ------------------ | ------- |
| 정수 원자(32비트) | `air.atomic.{global,local}.{add,sub,min,max,and,or,xor}.{u,s}.i32`, `xchg`, `cmpxchg.weak`, `load`, `store` | `OpAtomicIAdd`·`ISub`·`SMin`/`UMin`·`SMax`/`UMax`·`And`·`Or`·`Xor`·`Exchange`·`CompareExchange`·`Load`·`Store`. 범위는 장치 메모리 Device, threadgroup 메모리 Workgroup, 의미는 relaxed(0) | WI-27.002 |
| 실수 원자 | `air.atomic.global.{add,sub}.f32` | 장치에 `VK_EXT_shader_atomic_float`가 없어 `OpAtomicCompareExchange` 반복(비트 변환). 진입 함수 뒤의 보조 함수(기준 메모리마다 하나, 인자는 워드 번호와 값 비트)로 두어 진입 함수의 블록 구조를 바꾸지 않음. 교환은 `OpAtomicExchange` | WI-27.002 (사용자 결정 "비교-교환 반복으로 넣음") |
| 64비트 원자 | (시스템 라이브러리에서 쓰이지 않음) | 장치는 지원(`Int64Atomics`). 쓰임이 확인되면 넣음 | — |
| SIMD 내장 변수 | `thread_index_in_simdgroup`, `simdgroup_index_in_threadgroup`, `threads_per_simdgroup`, `simdgroups_per_threadgroup`, `get_simdgroup_size` | `SubgroupLocalInvocationId`, `SubgroupId`, `SubgroupSize`, `NumSubgroups` | WI-27.003 |
| SIMD 축소·스캔 | `simd_{sum,product,max,min,and,or,xor}`, `simd_prefix_{inclusive,exclusive}_sum` | `OpGroupNonUniform{FAdd,IAdd,FMul,…}` Reduce·InclusiveScan·ExclusiveScan | WI-27.003 |
| SIMD 이동 | `simd_shuffle`, `_down`, `_up`, `_xor`, `simd_broadcast`, `_first`, `simd_shuffle_and_fill_{down,up}` | `OpGroupNonUniformShuffle`·`ShuffleDown`·`ShuffleUp`·`ShuffleXor`·`Broadcast`·`BroadcastFirst`, fill은 shuffle과 선택의 조합 | WI-27.003 |
| SIMD 투표 | `simd_any`, `simd_all`, `simd_ballot`, `simd_is_first` | `OpGroupNonUniformAny`·`All`·`Ballot`·`Elect` | WI-27.003 |
| quad | `quad_shuffle*`, `quad_sum` 등, `thread_index_in_quadgroup` | `OpGroupNonUniformQuad*`, clustered reduce(4), 레인 번호 & 3 | WI-27.003 |
| 장벽 | `air.simdgroup.barrier` | `OpControlBarrier` Subgroup 범위 | WI-27.003 |

- 비교 교환(`cmpxchg.weak`)은 이전 값을 돌려주고 기대값 포인터에 이전 값을 씁니다(호출한 쪽이 이전 값과 기대값을 비교해 성공을 판단, 시험 커널 IR로 확인). 순서는 relaxed만 받고 범위는 메모리 종류로 정합니다(장치 Device, threadgroup Workgroup). 64비트 원자 연산은 이름을 남기고 거절합니다.
- 커널 안의 `threadgroup` 변수(AIR의 주소 공간 3 전역 변수)는 담는 형식 크기의 워드 배열 Workgroup 변수로 만듭니다(WI-27.002에서 함께 넣음, 원자 변수를 그렇게 선언하는 경우가 많음).
- SIMD 폭(WI-27.003에서 확정): Metal 코드는 폭 32를 가정하는 경우가 많습니다. 장치가 `subgroupSizeControl`을 지원하고 32가 compute 단계의 [min, max]에 들면 **모든** compute 파이프라인에 `requiredSubgroupSize=32`를 주고 `threadExecutionWidth`도 32로 답합니다(파이프라인마다 폭이 다르면 threadgroup 크기를 고르는 코드가 헷갈림). `computeFullSubgroups`는 주지 않습니다(Metal도 threadgroup이 폭의 배수가 아니면 마지막 SIMD 그룹이 덜 참). 지원하지 않는 장치에서는 장치 크기로 답합니다. half·short 값의 SIMD 함수를 위해 `shaderSubgroupExtendedTypes`를 켭니다.
- shuffle 계열은 레인 번호를 계산해 `OpGroupNonUniformShuffle` 하나로 만듭니다. 범위 밖 레인은 Metal처럼 자기 값을 유지합니다(`simd_shuffle_down`의 위쪽 delta개, `simd_shuffle_up`의 아래쪽 delta개, quad는 4레인 안). `simd_shuffle_and_fill_{down,up}`(data, filling, delta, modulo)는 modulo개 묶음 안에서 옮기고 넘친 자리를 filling의 같은 위치 레인으로 채웁니다(shuffle 두 번과 선택).
- quad 내장 인자: `thread_index_in_quadgroup` = subgroup 안 번호 & 3, `quadgroup_index_in_threadgroup` = threadgroup 안 번호 >> 2, `quadgroups_per_threadgroup` = threadgroup 스레드 수 / 4. quad 축소·투표는 묶음 크기 4의 clustered reduce입니다.
- 받지 않는 것: `simd_shuffle_rotate_*`를 뺀 회전·`quad_is_first`·`quad_active_threads_mask` 등 쓰임이 1개 이하인 함수, 정점·조각 단계의 SIMD 내장 인자(이름을 남기고 거절).
- imageblock·타일 함수는 계속 범위 밖입니다(§5.4).

### 5.10 포인터 추적과 연결 함수 (WI-29.010b, REQ-132, MA-137)

SPIR-V의 Logical 주소 지정에는 포인터 값이 없습니다. 변환기는 포인터를 **뿌리(버퍼·threadgroup 인자, 전역 변수, 지역 변수) + uint 바이트 오프셋**으로 나눠 다룹니다.

| 쓰임 | 처리 |
| ---- | ---- |
| `getelementptr`, bitcast, `phi`, `select`, `p < end` 비교 | 뿌리가 하나면 오프셋만 uint로 계산. null은 실제로 쓰이지 않는 오프셋 값 하나 |
| 뿌리가 여럿인 포인터(조건에 따라 다른 버퍼) | 어느 메모리인지(번호)도 값으로 함께 다니고, 읽기·쓰기는 번호로 갈라지는 보조 함수로 함. 원자 연산과 8·16비트 쓰기는 받지 않음. 함께 고르는 지역 변수는 Private 변수로 만듦 |
| 포인터를 담은 구조체(텍스처·샘플러 묶음 포함) | 값으로 만들지 않고, 꺼낼 때 넣은 값을 거슬러 찾음 |
| 지역 변수에 넣은 포인터 | 8바이트 자리에 오프셋과 번호를 저장. 뿌리 후보는 그 자리에 쓰는 명령들에서 정적으로 구함 |
| 셰이더 안의 상수 배열(주소 공간 2의 전역) | 초기값이 있는 Private 워드 배열 |
| 버퍼에서 읽은 포인터(argument buffer) | 0.15.0까지 받지 않음. 0.16.0부터 장치 주소(`PhysicalStorageBuffer`)로 받음(§5.11) |

- 다른 메모리와 골라 쓰는 버퍼 인자는 앱이 비워 둘 수 있습니다. 번들은 0으로 채운 4 KiB 버퍼를 대신 묶습니다. 쓰지 않는 인자(`air.arg_unused`)는 묶기를 요구하지 않습니다. 그 밖의 빠진 버퍼는 지금처럼 명령 버퍼 오류입니다.
- 연결 함수: 셰이더가 부르는 `<이름>.MTL_VISIBLE_FN_REF`를 compute 파이프라인 서술자의 `linkedFunctions`(`functions`·`privateFunctions`)에서 찾아 비트코드를 함께 읽고 인라인합니다. 없으면 이름을 담아 거절합니다. 함수 테이블(실행 중에 고르는 호출)은 0.16.2부터 함수 번호 분기로 지원합니다(§10.8, MA-168).
- 반복문 안의 조건문에서 직후 후지배자가 다음 반복을 거쳐야 나오면, 반복 한 번 안에서 두 갈래가 만나는 블록을 합류 블록으로 씁니다(§5.7).

### 5.11 앱 기능의 텍스처·조각 입출력과 argument buffer (WI-30.005, REQ-136, MA-147)

| Metal | AIR(관찰) | Vulkan(변환 결과) |
| ----- | --------- | ----------------- |
| `texturecube_array` | `air.sample_texture_cube_array`(좌표 float3 뒤에 배열 번호), `air.get_*_texture_cube_array` | `Cube` + Arrayed, 좌표 `(x, y, z, 번호)`, `SampledCubeArray`(`imageCubeArray`) |
| `texture_buffer` | `air.read_texture_buffer_1d`·`air.write_texture_buffer_1d`·`air.get_width_texture_buffer_1d`(LOD 인자 없음) | `Dim Buffer` 이미지, texel buffer descriptor. 결과의 `dimension`은 5 |
| `texture2d_ms`·`depth2d_ms`(배열 포함) | `air.read_texture_2d_ms`(좌표, 표본 번호), `air.read_depth_2d_ms`, `air.get_num_samples_*` | MS 1인 이미지, `OpImageFetch … Sample`, `OpImageQuerySamples`. 결과의 `multisampled`는 1 |
| `[[sample_id]]`, `[[sample_mask]]` 입력·출력 | `air.sample_id`, `air.sample_mask_in`, `air.sample_mask` | `SampleId`(`SampleRateShading`), `SampleMask`(uint 배열의 첫 원소) |

**argument buffer 방식: Q-37 A(장치 주소와 자원 번호). WI-30.009·010에서 구현했습니다(0.16.0, MA-148).**

- AIR에서 argument buffer 인자는 `air.indirect_buffer`이고 내용은 보통 구조체입니다. 버퍼·텍스처·샘플러 자리는 8바이트이고 상수는 자기 크기·정렬 그대로입니다. 셰이더는 이 자리에서 포인터(주소 공간 1·2)를 읽어 씁니다.
- 자리의 내용은 번들이 정합니다: 버퍼는 64비트 장치 주소(`bufferDeviceAddress`), 텍스처와 샘플러는 descriptor 배열의 번호(아래 32비트).
- 변환기: 인자 자체는 지금의 버퍼 binding 그대로입니다. 거기서 읽은 포인터를 메모리로 쓰면 `PhysicalStorageBuffer` 주소 계산으로, 텍스처·샘플러로 쓰면 set 2의 런타임 descriptor 배열(표본 이미지, 저장 이미지, 샘플러, texel buffer)에서 번호로 꺼냅니다. 이미지의 차원·표본 형식·접근은 부르는 `air.*` 함수의 이름과 인자로 정합니다. 번호는 스레드마다 다를 수 있으므로 `NonUniform`을 붙입니다.
- 받지 않는 것(이름을 담은 오류): 서로 다른 자리에서 읽은 버퍼 포인터를 골라 쓰는 흐름, 간접 명령 버퍼·함수 테이블·가속 구조를 담은 argument buffer.

필요한 Vulkan 기능과 게스트 장치의 값은 모두 "지원"입니다(`tests/metal/vkcaps`): `textureCompressionBC`, `imageCubeArray`, `depthClamp`, `fillModeNonSolid`, `sampleRateShading`, `alphaToOne`, `occlusionQueryPrecise`, 표본 수 1·2·4·8(정수 색은 1만), 깊이·스텐실 해결, `bufferDeviceAddress`, `runtimeDescriptorArray`, partially bound, update after bind, 비균일 색인.

### 5.12 뷰포트 여러 개, 층마다 그리기, 테셀레이션 (WI-32.006, REQ-139, MA-170)

| Metal | AIR(관찰) | Vulkan(변환·번들) |
| ----- | --------- | ----------------- |
| `[[viewport_array_index]]` 출력·입력 | `air.viewport_array_index` | `ViewportIndex`(`ShaderViewportIndex`), 뷰포트·가위는 `*_WITH_COUNT` 동적 상태, 최대 16 |
| `[[render_target_array_index]]` 출력·입력 | `air.render_target_array_index` | `Layer`(`ShaderLayer`), 첨부는 slice부터 `renderTargetArrayLength`개 층의 2D 배열 뷰, `layerCount` |
| 테셀레이션 뒤 정점 함수 | 진입 메타데이터 `air.patch`(`triangle`·`quad`, 제어점 수), 인자 `air.position_in_patch`·`air.patch_id` | TES(`Triangles`·`Quads`, 분할·감는 방향은 파이프라인 서술자), `TessCoord` |

테셀레이션 파이프라인의 정점 단계는 세 셰이더입니다. 앞의 둘은 변환기가 파이프라인마다 만듭니다(`vvair2spv_tessellation_shaders`, `converter/src/spirv/TessShaders.cpp`).

1. 통과 정점 셰이더: stage_in 제어점 속성 n(정점 입력 Location n, 정점 서술자의 PerPatchControlPoint 버퍼)을 32비트 그대로 uvec4에 담아 Location n+1로 넘기고, Location 0으로 (정점 번호 / 패치 정점 수, 인스턴스 번호)를 넘깁니다. 패치 정점 수는 stage_in 제어점이 있으면 함수의 제어점 수, 없으면 1입니다.
2. 통과 제어 셰이더(출력 정점 = 패치 정점 수): 제어점 속성을 옮기고, 호출 0이 계수 버퍼(set 0 binding 31)에서 half 계수를 읽어 step function, `maxTessellationFactor`, pow2 올림을 적용해 `TessLevel`에 씁니다. Patch 출력으로 (패치 번호, 인스턴스 번호)(Location 0)와 패치 속성(Location n+1)을 냅니다. 패치 속성(PerPatch 버퍼)은 set 0 binding = 버퍼 번호에서 `패치 번호 × stride + offset`의 32비트 값을 읽습니다. push constant는 계수 버퍼 오프셋, instanceStride, 패치 번호 기준입니다.
3. 변환한 TES: `patch_id`·`instance_id`·패치 속성을 Patch 입력에서, 제어점 함수 `<형식>.MTL_CONTROL_POINT_FN(번호, stage_in)` 호출을 제어점 입력 배열 읽기로 바꿉니다.

그리기는 다음과 같습니다.

| Metal | Vulkan |
| ----- | ------ |
| `drawPatches` | `vkCmdDraw(patchCount × 패치 정점 수, 인스턴스, patchStart × 패치 정점 수, baseInstance)`. 패치 번호는 정점 번호 / 패치 정점 수 |
| `drawIndexedPatches`(제어점 색인 버퍼) | `vkCmdDrawIndexed`(색인 형식은 `tessellationControlPointIndexType`, firstIndex = patchStart × 패치 정점 수). 정점 번호가 제어점 색인이라 패치 번호는 `PrimitiveId + patchStart`(push constant) |
| 간접 `drawPatches` | 패치 정점 수가 1일 때만: `MTLDrawPatchIndirectArguments`가 `VkDrawIndirectCommand`와 같은 배치 |
| 간접 명령 버퍼의 패치 명령 | 실행할 때 위 메서드로 옮김 |

거절하는 것: 패치 색인 버퍼, 색인 패치의 간접 그리기, stage_in 제어점이 있는 간접 그리기, 32비트가 아닌 패치 속성 형식, 32비트가 아닌 stage_in 필드 형식(half 등), 계수 배율(`tessellationFactorScaleEnabled`).

## 6. 시험 계획

| 인수 기준 | 시험 | WI |
| --------- | ---- | -- |
| AC-14 | `vvideo_metal` 끔: 2D 회귀(모드 전환, 잠자기), `vk_check` | WI-10.004, WI-13.003 |
| AC-15 | `mtlprobe` 확장: 허용 프로세스 장치 1개, 허용 안 된 프로세스·WindowServer 0개 | WI-11.002, WI-13.001 |
| AC-16 | 기준 커널 4개(`tests/metal/kernels/`) 결과를 CPU 값과 비교하는 시험 앱 | WI-11.007, WI-13.001 |
| AC-17 | 변환기 무작위 입력·잘린 metallib(ASan·UBSan), 지원 밖 커널의 오류 | WI-12.002, WI-12.007, WI-13.002, WI-13.002b |
| AC-18 | 시험 앱 강제 종료·`vvctl reset` 반복 뒤 자원 수와 2D·Vulkan 동작 | WI-10.003, WI-13.002 |

- 모든 실기 시험은 SIP 0x203 시험용 VM(overlay)에서 합니다. 원본 VM에는 번들을 설치하지 않습니다.
- 변환기 단위 시험은 리눅스 호스트에서도 돌려 빠르게 반복합니다.

## 7. 출처와 라이선스

- MIT 저장소에 들어가는 코드는 모두 직접 작성합니다. Apple 바이너리의 디컴파일 코드, Venera·NullMoth 자료를 쓰지 않습니다(NFR-017, NFR-020).
- LLVM(Apache-2.0 with LLVM exception)은 정적 링크하고 라이선스 문서를 번들에 넣습니다(NFR-021). Mesa(MIT)는 기존처럼 패치로 둡니다.
- 비공개 인터페이스는 METAL-ANALYSIS에 확인 방법과 함께 적은 것만 씁니다.

### 7.1 외부 구성 요소와 라이선스 (NFR-021, WI-12.001에서 정리)

| 구성 요소 | 버전 | 라이선스 | 쓰는 곳 | 배포물에 들어가는지 |
| --------- | ---- | -------- | ------- | ------------------- |
| Mesa Venus(`libvulkan_virtio.dylib`) | 26.2.8 + 저장소 패치 | MIT | 번들 `Contents/Frameworks`(WI-11.003) | 예. `Contents/Resources/MESA-LICENSE.rst` 포함 |
| Vulkan-Headers | vulkan-sdk-1.4.363.0 | Apache-2.0 OR MIT | 번들·시험 도구 컴파일 때 헤더만 | 아니요(헤더 정의만 씀) |
| LLVM(BitReader·Core와 의존 라이브러리 8개) | 19.1.7(리눅스 Debian `llvm-19-dev`, VM은 `converter/llvm/build-llvm.sh`로 같은 버전을 정적 빌드, WI-12.001b) | Apache-2.0 WITH LLVM-exception | 변환기의 AIR 읽기(WI-12.003부터) | 예(정적 링크, 라이브러리 11.7 MB, 링크한 번들 바이너리 6.7 MB, WI-11.007). 번들에 `Contents/Resources/LLVM-LICENSE.TXT`로 넣음. 링크되는 코드는 모두 LLVM 자체 코드이고 `third-party`(benchmark, unittest)는 링크되지 않음 |
| SPIRV-Tools(`spirv-val`) | Debian 2025.1~rc1 | Apache-2.0 | 리눅스 시험에서 변환 결과 검증만(`converter/build.sh`) | 아니요. 실행 중에는 쓰지 않음(REQ-101 v2.9, WI-12.007 결정) |
| SPIR-V 상수 | SPIR-V 사양(unified) | 공개 사양 | `converter/src/spirv/Spirv.hpp`에 필요한 값만 직접 정의 | 외부 코드 아님 |

- 변환기 `libvvair2spv`(`converter/`)는 C++17로 직접 작성하고, 공개 API는 C(`converter/include/vvair2spv/vvair2spv.h`)입니다. GPL·LGPL 구성 요소는 없습니다.

## 8. 미확인 사항과 위험

| ID | 내용 | 영향 | 다룰 곳 |
| -- | ---- | ---- | ------- |
| MU-12 | `-featureProfile`의 타입·값과 `initLimits`가 요구하는 한계값을 채우는 방법 — 해결(MA-30~32). 잔여: 0 말고 유효한 값이 있는지, 0이 기능 조회에 주는 영향 | 낮음 | WI-11.002 |
| MU-13 | K1'의 user client type 5 호출 규약 — 일부 확인(MA-33). K2 확정으로 더 조사하지 않음 | 없음 | — |
| MU-15 | 버퍼·큐·명령 버퍼·인코더·파이프라인이 Metal 비공개 기반 클래스를 상속해야 하는지, 그 SPI — 해결: 모두 필요 없음(MA-38·40·41·42) | 없음 | WI-11.004~11.007 |
| MU-17 | Metal 검증 레이어가 우리 장치를 빼는 조건(MA-39) | 중간. 앱 개발자가 검증 레이어를 켜면 장치가 보이지 않음 | 해결(WI-29.011, MA-138): 검증 모드에서 `-_deviceWrapper`로 `MTLDebugDevice`를 만들어 줌(`VVMetalValidation`). 셰이더 검증은 지원하지 않아 장치를 숨김 |
| MU-16 | 초기화 실패를 표시한 장치를 Metal이 어떻게 다루는지(§4-2) — 해결(MA-35) | 없음 | WI-11.002 |
| R-22 | 번들 결함이 시스템 전체로 퍼짐 | 높음 | §4 안전 장치, overlay 전용 시험 |
| T-15 | 호스트 GPU 2초 제한. Metal에서도 끊긴 작업은 성공으로 끝나고 손실은 다음 명령 버퍼에서 `DeviceRemoved`로 드러남. 실행마다 커널 zombie 컨텍스트 1개(장치 reset 때 회수, MA-43) | 중간 | 시험 커널을 짧게, VULKAN.md 안내. 손실 뒤 번들은 Vulkan을 부르지 않음(§3.4) |
| — | LLVM 정적 링크로 번들 크기 증가(수십 MB 예상, 미측정) | 낮음 | WI-12.001에서 측정 |

## 9. 결정 (M6, 2026-12-04 사용자 결정)

1. **커널 인터페이스: K2 확정(2026-12-04 사용자 결정 "K2로 확정", WI-11.002d)**. K2는 `-initLimits` 재정의로 장치 생성까지 확인했고(MA-32) 커널 작업이 필요 없습니다. K1'은 type 5의 600바이트 응답 구조체와 그 뒤 규약을 모두 알아내야 해서(MA-33) 고르지 않았습니다. 결정 전 경위: K2를 기본으로 설계했습니다. P11 앞부분에서 파생 WI-11.002c "장치 SPI 조사(MU-12, K2)"와 WI-11.002d "user client type 5 규약 조사(MU-13, K1')"(각 3 man-day)를 나란히 하고, 그 결과로 K2와 K1' 중 하나를 확정해 이 문서와 REQ-092를 고칩니다. K1은 출처 원칙에 맞지 않아 제외합니다.
2. **VM에서 쓸 LLVM(사용자 결정 "소스에서 부분 정적 빌드")**: `llvm-project-<버전>.src.tar.xz`(버전·SHA256 고정, 내려받기는 그 WI에서 다시 승인)에서 Support, Core, BitReader, BitstreamReader 등 필요한 라이브러리만 VM에서 정적 빌드합니다(파생 WI-12.001b, 2 man-day). 공식 macOS x86_64 바이너리는 없습니다(MA-26).
3. **계속 여부(사용자 결정 "조건부 계속")**: P10(커널 서비스)과 WI-11.002c·WI-11.002d를 먼저 진행합니다. 두 조사 결과로 방식을 확정하고, P11 나머지를 진행할지 다시 정합니다.

## 10. WindowServer 합성 설계 (M8 자료, WI-14.007)

P14 조사(METAL-ANALYSIS MA-51~56) 뒤의 설계 초안입니다. 구현 여부와 범위는 M8 결정(WI-14.007 결정 자료)을 따릅니다.

### 10.1 WindowServer가 거치는 경로

```
WindowServer (플랫폼 바이너리, 샌드박스, _windowserver)
 ├─ 가속기 서비스 user client type 0 ── 가속 표면(공개 헤더 IOAccelSurfaceConnect.h)   ← 번들 없이 커널만
 │    SetIDMode → SetShapeBackingAndLength·SetShape → Write/ReadLock(IOAccelSurfaceInformation) → Flush
 ├─ 가속기 서비스 user client type 4 ── 화면 갱신마다 선택자 4·7·8 (규약 모름)
 └─ Metal.framework → VirtioMetal.bundle (AMFI가 막음, 시험 VM은 amfi_get_out_of_my_way=1)
      └─ Venus 전송: VirtioGpuRender의 user client는 샌드박스가 막음 → 가속기 서비스로 옮겨야 함
           └─ Metal 합성기(CompositorMTL로 추정): 고르는 조건 모름. 셰이더 198개(§5.4), 텍스처·IOSurface·디스플레이 파이프 필요
```

(WI-23.001~003 관찰) Metal 합성기는 켜지지만 디스플레이 파이프를 찾지 못하고, 로그인 뒤 화면 크기 합성은 우리 장치에서 빠집니다. type 0·4에 답해도 바뀌지 않았습니다. 구현 후보와 판단은 §10.6에 있습니다.

### 10.2 구성 요소 설계(안)

| 구성 요소 | 설계 | 근거 | 열린 점 |
| --------- | ---- | ---- | ------- |
| 커널: 가속 표면(type 0) | `VVMetalAccelerator`의 type 0 user client가 표면 번호·모드, backing(WindowServer가 준 사용자 주소, 줄 길이, 길이), 모양 영역을 받고, 잠금에 `IOAccelSurfaceInformation`으로 답함. backing을 받지 않은 화면 표면에는 프레임버퍼(또는 커널이 만든 공유 메모리)를 WindowServer 작업 공간에 매핑해 주소를 줌. flush 때 그 내용을 화면 resource로 옮김 | 공개 헤더, MA-54·55 | 화면 표면의 메모리를 어떻게 줄지(매핑 방법, 모드 전환 때), flush와 기존 2D 갱신의 관계. 구현하지 않기로 판단(§10.6 H1) |
| 커널: type 4 | 근거가 생길 때까지 지금처럼 거절 | MA-55 | 역할을 모름. 블랙박스 실험(NFR-020 v3.3)으로만 알아봄. 성공으로 답해도 화면 합성은 그대로(MA-93, §10.6) |
| 커널: Venus 전송 | 샌드박스를 통과하도록 `VVMetalAccelerator`에 Venus용 user client type(0~5와 겹치지 않는 번호)을 두고 `VirtioGpuUserClient`와 같은 일을 함. 접근 제한은 Q-15 + 켬 조건일 때 `_windowserver`(WI-14.004) | MA-53, MA-54 | 샌드박스가 제공 서비스로 판단하는지 확인 필요(MU-19). Mesa 백엔드가 이 서비스를 찾도록 바꿔야 함 |
| 번들 | WindowServer 허용(WI-14.002), 그래픽 객체(텍스처, IOSurface 텍스처, 샘플러, 렌더 파이프라인·인코더, drawable) | REQ-111~113, MA-52 | `MTLIOAccel*` 기반 클래스가 필요한지(R-25), 기능 조회 응답(REQ-119) |
| 변환기 | §5.4 1단계 | MA-56 | 실제로 불리는 셰이더 |
| 켬 조건·복구 | `vvideo_metal_ws=1`, AMFI 해제, SSH·호스트 사본 복구 | REQ-116·117, MA-53 | 실사용에서 AMFI 해제를 받아들일지(사용자) |

### 10.3 시험

- 시험 VM에서만, 단계마다 호스트 사본과 SSH 복구를 먼저 확인합니다(NFR-025).
- 단계별 판정: 장치 생성(WindowServer 로그) → WindowServer가 부르는 API(관찰 기록) → 합성기 선택(SkyLight 로그) → 화면 표시(AC-19·20) → 끄면 M7과 같음(AC-21) → 오류·reset 복구(AC-22).

### 10.4 텍스처와 IOSurface 텍스처 (WI-15.003)

| 항목 | 설계 | 근거·비용 |
| ---- | ---- | --------- |
| 이미지 | 모든 텍스처는 장치 전용 메모리의 `VkImage`(최적 타일링). 레이아웃은 늘 `GENERAL`이라 따로 추적하지 않음. 만들 때 `UNDEFINED → GENERAL` 장벽을 제출만 하고 기다리지 않음(뒤 제출은 큐 순서상 그 뒤, 장벽 두 번째 범위 `ALL_COMMANDS`). 명령 사이는 기록의 전역 메모리 장벽 | 단순함 우선. `GENERAL`은 일부 장치에서 압축을 끄므로 성능 단계(NFR-023)에서 다시 봄 |
| 종류·형식 | 2D, 2D 배열, 큐브, 3D(WI-19.001), 1D·1D 배열(WI-22.003: `VK_IMAGE_TYPE_1D`와 1D·1D 배열 뷰, 높이 1, 렌더 대상 아님, 1D와 다른 종류 사이 뷰·복사는 거절, 셰이더는 `sample`만 변환). 형식 표는 색 46개(8·16·32비트 정규화·정수·실수, sRGB, 팩 형식)와 깊이·스텐실 4개. 압축, A8, YUV, Depth24는 없음. 색 형식은 `MUTABLE_FORMAT`으로 만들어 뷰가 텍셀 크기가 같은 다른 형식을 쓸 수 있음 | MA-58(BGRA8, RG8), MA-60 |
| 용도 | 전송은 늘 켬. 표본·첨부는 장치가 지원하면 늘 켬(요청했는데 지원하지 않으면 `nil`). 저장 이미지는 `ShaderWrite`나 용도 미지정일 때만 | `CAMetalLayer`는 용도 0(미지정)으로 만듦(MA-60) |
| CPU 접근 | `replaceRegion`·`getBytes`는 임시 버퍼(장치별 풀, 2의 거듭제곱 크기, 쉬는 버퍼 합 80 MB까지 재사용)와 복사를 제출하고 기다림. Private은 무시(Metal 사용 오류), 깊이+스텐실 복합 형식은 아직 없음 | 호출마다 큐 왕복 약 3~7 ms. 읽기는 write-combine 메모리라 느림(1080p 약 38 ms) |
| IOSurface 텍스처 | 내용은 IOSurface 메모리. CPU 접근은 IOSurface를 바로 읽고 씀. 명령 버퍼가 처음 쓸 때(인코딩 시점) IOSurface → 임시 버퍼 → 이미지로 올리고, GPU가 썼으면 끝낼 때 이미지 → 임시 버퍼를 기록하고 완료 처리기 전에 임시 버퍼 → IOSurface로 되돌림(IOSurface 잠금 안에서) | Venus에 `VK_EXT_external_memory_host`가 없음(PHASE-PLAN-15 §2) |
| IOSurface 비용 | 올리기는 1080p·4K 모두 약 3.5~4 ms(빈 명령 버퍼 왕복과 비슷). 되돌리기는 1080p 약 27 ms, 4K 약 102 ms | CPU가 write-combine 메모리를 읽는 비용(VULKAN.md §5). GPU로 그린 4K 화면을 매 프레임 되돌리면 약 10 fps가 상한(P15-R1) |
| 알려진 한계 | (1) 인코딩 뒤 커밋 전에 CPU가 IOSurface에 쓴 내용은 그 명령 버퍼에 보이지 않음. (2) 명령 버퍼 실행 중 CPU가 IOSurface에 쓴 내용은 되돌리기가 덮어씀. (3) 텍스처를 쓰는 명령은 지금은 blit뿐이고, 렌더 인코더(WI-15.006)도 같은 연결을 씀. (4) (WI-20.001에서 고침) 같은 IOSurface를 쓰는 앞 명령 버퍼가 끝나기 전에 다음 명령 버퍼를 인코딩하면 앞 결과가 없는 IOSurface 내용을 올려 앞 결과를 덮어쓰던 문제(MA-77). 지금은 아래 'IOSurface 이미지 공유'와 같이 올리기를 건너뜀(MA-78). 나눌 수 없는 텍스처(형식·용도가 맞지 않음)끼리는 남음 |
| 버퍼 텍스처 (WI-20.006) | `MTLBuffer newTextureWithDescriptor:offset:bytesPerRow:`와 비공개 `newLinearTextureWithDescriptor:offset:bytesPerRow:bytesPerImage:`(QuartzCore `copy_image_to_texture`가 NoCopy 버퍼로 부름). 2D·mip 1·색 형식, offset·bytesPerRow는 텍셀 크기의 배수. IOSurface 텍스처와 같은 연결: 명령 버퍼가 처음 쓸 때 버퍼 → 이미지(GPU 복사), GPU가 썼으면 끝낼 때 이미지 → 버퍼, CPU 접근은 버퍼 메모리를 바로 씀. 공개 Metal 객체에 비공개 `globalTraceObjectID`(객체 주소)를 더함(MPS가 부름) | Venus에 선형 이미지를 버퍼 메모리에 얹는 길이 없음(MA-81). NoCopy 버퍼면 GPU가 쓴 결과는 사용자 메모리에 보이지 않음(§3.3) |
| 선형·IOSurface 텍스처 정렬 (WI-23.006) | 장치가 답하는 선형·IOSurface 텍스처 정렬(한계값 `linearTextureAlignmentBytes`, `deviceLinear…`, `iosurface…AlignmentBytes`, `minimumTextureBufferAlignmentForPixelFormat:`)은 16바이트(지원 형식의 가장 큰 텍셀). 복사 연결이라 실제 조건은 시작·줄 길이가 텍셀 크기의 배수인 것뿐이고, 그것은 만들 때 검사함 | 256으로 답하면 QuartzCore가 줄 길이가 256 배수가 아닌 IOSurface 층 내용(WindowServer의 창·모달 표면)을 텍스처로 만들지 않고 뺌(MA-90·91) |
| 창 몫과 쉬는 임시 버퍼 (WI-24.001) | host-visible 버퍼를 만들다 실패하면(커널의 컨텍스트별 창 몫 128 MiB에 막힘) 프로세스의 모든 임시 버퍼 풀이 쉬는 버퍼를 내놓고 한 번만 다시 만듦. 쉬는 버퍼 상한(80 MiB)은 그대로 | 풀을 줄이면 큰 화면마다 버퍼를 다시 만들어 매핑 해제 멈춤(T-12)이 늘어남. 실패할 때만 내놓음(MA-94) |
| 창 몫의 상한과 놓는 시점 (WI-29.006) | 커널 몫은 앱 128, WindowServer 192 MiB(`vv::render::windowQuota`). 번들(`VVMetalReclaim`)은 매핑한 합을 몫 - Mesa 자리(앱 32, WindowServer 48 MiB) 안에 두려고 매핑하기 전에 쉬는 메모리를 놓고, 그래도 막히면 놓을 것이 없을 때까지 되풀이. 필요한 크기가 들어가는 가장 작은 것부터 고름. 3초 이상 조용하면 1초에 하나씩 놓아 임시 버퍼 32·풀 16 MiB까지 줄임. 풀 상한은 앱 64, WindowServer 112 MiB. 올릴 것이 없는 IOSurface 사용은 쓰기가 기록될 때만 임시 버퍼를 빌림. WI-24.001의 "한 번만 다시"와 "모두 내놓기"를 대신함 | 놓을 때마다 크기와 관계없이 약 0.1초 멈추므로 수를 줄이고 시점을 옮김. 창이 가득 차면 Mesa가 명령을 기록하지 못해 WindowServer가 끝남(MA-131·132) |
| 매핑 메모리 읽기 (WI-29.007) | IOSurface 올리기·되돌리기와 텍스처 `getBytes`의 CPU 복사는 `VVMetalStreamCopy`(SSE4.1 스트리밍 읽기)를 씀. 원본이 일반 메모리여도 결과는 같음 | 매핑이 write-combine이라 `memcpy` 읽기는 약 250 MiB/s, 스트리밍 읽기는 약 5 GiB/s(MA-133) |
| 이벤트·fence (WI-29.009) | 명령 버퍼를 `encodeSignalEvent:`·`encodeWaitForEvent:`에서 조각으로 잘라 차례로 제출. 신호는 앞 조각의 완료와 되돌리기 뒤에 별도 직렬 큐에서 올리고, 대기는 CPU에서 기다리며 그 명령 큐의 뒤 제출만 미룸. 실패해도 신호는 올림. fence는 객체만 있고 순서는 늘 넣는 장벽이 지킴 | `VkQueue`가 하나라 Vulkan semaphore로 기다리면 신호를 보낼 다른 명령 큐까지 막힘(MA-135) |
| 못 하는 명령 (WI-29.009) | 렌더·compute·blit 인코더의 지원하지 않는 명령은 명령 버퍼를 오류로 끝냄. 병렬 렌더 인코더는 nil과 함께 오류로 알림. 결과가 같은 설정(기본값, 큐 장벽, 미룬 저장 방식의 Store·DontCare)은 받음 | 로그만 남기면 앱은 틀린 결과를 성공으로 봄(MA-134·135) |
| 버퍼 메모리 재사용 (WI-26.004) | host-visible(Shared·Managed) 버퍼의 메모리는 크기 단위(4 KiB~32 MiB, 2의 거듭제곱 구간을 8칸으로 나눈 값, WI-26.013)로 잡고, 버퍼를 해제할 때 VkBuffer만 지우고 메모리는 매핑한 채 프로세스의 풀에 넣음(쉬는 메모리 상한 64 MiB). 새 버퍼는 같은 단위·메모리 종류의 메모리를 다시 쓰고(VkBuffer는 요청 길이 그대로), 처음 내용이 없으면 0으로 채움. 창 몫에 막히면 임시 버퍼 풀과 함께 이 풀도 비우고 다시 시도. 풀은 Vulkan 백엔드를 붙잡지 않고, 백엔드가 장치를 없애기 직전에 자기 항목을 놓음 | 매핑 메모리 해제가 약 100 ms 장치를 멈춰(T-12) WindowServer 모드 전환 때 해제 275회가 각각 막혔음(MA-102). 32 MiB보다 큰 버퍼는 풀에 넣지 않음(창 몫). 처음의 2의 거듭제곱 단위는 쓰는 중인 버퍼를 최대 2배로 키워 큰 HiDPI 모드에서 창 몫을 채웠음(MA-105) |
| IOSurface 올리기 건너뛰기 (WI-26.005) | IOSurface 이미지마다 이미지와 IOSurface 내용이 같아졌을 때의 IOSurface seed를 기록(올린 직후는 잠글 때 받은 seed, GPU 결과를 되돌린 직후는 쓰기 잠금을 푼 뒤의 seed). 다음 올리기에서 seed가 그대로면 CPU 복사와 GPU 복사를 건너뜀. 되돌리기를 버리거나 되돌리기 잠금이 실패하면 기록을 지움. 되돌리기는 줄이지 않음(다른 프로세스가 CPU로 읽을 수 있음) | WindowServer 모드 전환의 올리기가 대부분 바뀌지 않은 IOSurface였음(MA-103). 알려진 한계: 되돌린 뒤 잠금을 풀고 seed를 읽는 사이에 다른 쪽이 쓰면 그 쓰기를 놓칠 수 있음(같은 IOSurface에 GPU 결과와 다른 CPU 쓰기가 동시에 오는 경우로, 순서가 정해지지 않음) |
| IOSurface 이미지 공유 (WI-20.001) | 장치 안에서 같은 IOSurface(ID·평면·크기)를 감싼 텍스처는 VkImage 하나를 나눔(형식이 같거나 텍셀 크기가 같은 색 형식이고, 이미지가 새 텍스처의 용도를 모두 가질 때. 아니면 따로 만듦). 이미지는 "쓰기를 기록했지만 아직 되돌리지 않은 명령 버퍼 수"를 셈(기록이 처음 쓸 때 늘리고, 되돌리기 복사 뒤나 기록을 버릴 때 줄임). 0보다 크면 새 명령 버퍼는 IOSurface에서 올리지 않고 이미지를 그대로 씀(한 장치의 명령 버퍼는 한 Vulkan 큐에 커밋 순서로 제출) | 앞 결과를 지키고 올리기도 줄임(MA-78). 되돌리기가 남은 동안 CPU가 IOSurface에 쓴 내용은 이미지에 반영되지 않음(한계 (2)와 같은 종류) | 정확성 우선(PHASE-PLAN-15 §3) |
| 3D 텍스처 (WI-19.001) | `VK_IMAGE_TYPE_3D`(층 1개, 깊이는 `depth`, 각 변 최대 2048)와 `VK_IMAGE_VIEW_TYPE_3D`. 표본·저장 뷰만 만들고 렌더 대상(`RenderTarget` 용도)은 거절. 뷰는 3D끼리만(형식·mip 범위는 바꿀 수 있음). CPU 접근은 층마다 `bytesPerImage` 간격으로 복사하고, `bytesPerImage`가 없는 짧은 형식은 줄 × 높이로 봄. blit은 버퍼 ↔ 3D(`bufferImageHeight` = `bytesPerImage / bytesPerRow`, 줄 길이의 배수여야 함), 텍스처 사이 3D 영역(z 위치·깊이, 겹침 판정도 z 포함), mipmap 생성(z 방향도 줄임). 2D ↔ 3D 복사와 뷰는 거절 | WindowServer 투명 효과의 3D LUT(MA-74). 2D·3D 사이 뷰는 `2D_ARRAY_COMPATIBLE`가 필요하고 Metal 쪽 수요가 보이지 않아 만들지 않음(MA-75) |
| 큐 | 그래픽+compute 패밀리를 먼저 고르고 없으면 compute만. 그래픽이 없으면 mipmap 생성(`vkCmdBlitImage`)과 렌더를 거절 | Venus(RADV)는 패밀리 0이 그래픽+compute |

### 10.5 렌더 파이프라인·렌더 패스·렌더 인코더 (WI-15.006)

| 항목 | 설계 | 근거 |
| ---- | ---- | ---- |
| Vulkan 장치 | 인스턴스를 1.3으로 요청(지원하면). 장치가 지원하는 기능만 켬: 동적 렌더링, demote, `shaderFloat16`·`shaderInt8`·`shaderInt16`, 형식 없는 storage image 읽기·쓰기, `shaderResourceMinLod`, `independentBlend`, `sampleRateShading`, `shaderDrawParameters`. 동적 렌더링과 그래픽 큐가 없으면 렌더 파이프라인·렌더 인코더를 만들지 않고 compute는 그대로 | §5.6, PHASE-PLAN-15 WI-15.006 |
| 렌더 파이프라인 | 정점 함수를 변환하고 그 결과의 varyings로 조각 함수를 이어 변환(§5.5). 변환 결과가 쓰는 SPIR-V 기능을 장치 기능과 대조. 단계별 descriptor set(정점 0, 조각 1, binding은 §5.6), 셰이더 안 constexpr sampler는 immutable sampler. 정점 서술자 → 정점 입력(속성 n = Location n, 버퍼 b = 입력 binding b, 단계 함수 정점·인스턴스, 비율 1만). 색 첨부 형식·혼합(인자·연산 대응)·쓰기 마스크, 깊이·스텐실 형식. 표본 수 1만 | MTLBlendOperation과 VkBlendOp 순서 같음, MTLColorWriteMask는 비트 순서가 반대 |
| 동적 상태 | 뷰포트, 가위, 컬링, 감기, 토폴로지(파이프라인은 `inputPrimitiveTopology`의 묶음. 지정하지 않으면(Unspecified) 삼각형 묶음을 만들고, 점·선 묶음의 변형은 그 묶음을 처음 그릴 때 만들어 파이프라인에 둠(WI-19.002, MA-76)), primitive restart, 깊이 시험·쓰기·비교, 스텐실 시험·연산·마스크·참조, 혼합 상수 | Vulkan 1.3 핵심 |
| 렌더 인코더 | 상태를 모아 그리기마다 descriptor set을 채우고 명령 블록을 쌓았다가 `endEncoding` 때 `vkCmdBeginRendering`·블록·`vkCmdEndRendering`을 기록. 인코딩 중의 IOSurface 올리기 복사(§10.4)가 패스 앞에 놓이게 하려는 것(Vulkan은 패스 안 복사를 허용하지 않음) | — |
| 패스 | 첨부의 level·slice 하나를 뷰로, 레이아웃 GENERAL, 불러오기·저장·지우기 그대로. 다중 표본 해결·계층 렌더링은 아직 없음 | — |
| 렌더 장벽 (WI-21.003) | `memoryBarrierWithScope:…`·`memoryBarrierWithResources:…`·`textureBarrier`는 다음 그리기 앞을 표시. `endEncoding` 재생 때 그 자리에서 Vulkan 렌더링을 끝내고, 첨부·셰이더 쓰기 → 조각 셰이더·첨부 읽기 메모리 장벽(ALL_GRAPHICS) 뒤 모든 첨부를 Load로 다시 시작. 앞 구간은 저장 동작이 DontCare여도 저장하고 마지막 구간만 원래 저장 동작. 뒤 그리기가 같은 첨부를 텍스처로 읽고 쓰는 것(GENERAL 레이아웃)은 Vulkan 정의상 정해지지 않은 되먹임이지만 RADV에서 결과가 맞음 | QuartzCore 셰이더 쪽 혼합(plus-darker 등)이 렌더 대상을 `[[texture(0)]]`로 읽음(MA-84·85) |
| 좌표 | 뷰포트 높이를 음수로(y = originY + height, height = −height) 두어 Metal 정규화 좌표를 그대로 씀. 감기는 같은 값의 `VkFrontFace` | MA-61 render-run |
| 사용 오류 | 형식이 파이프라인과 다름, 토폴로지 묶음이 다름(묶음을 지정한 파이프라인만), 셰이더가 쓰는 버퍼·텍스처·샘플러가 없음 → 명령 버퍼 오류(compute 인코더와 같음) | — |
| 표시 | `presentDrawable:`은 완료 처리기에서 `[drawable present]`(IOSurface 되돌리기 뒤) | §10.4 |
| compute 커널의 텍스처 (WI-20.007) | 렌더 파이프라인과 같은 binding(텍스처 32+n, 샘플러 160+n, constexpr sampler 176+k는 immutable)으로 compute descriptor layout을 만들고, compute 인코더의 `setTexture`·`setSamplerState`로 묶음. IOSurface·버퍼 텍스처는 dispatch 때 올리기를 기록. 묶지 않은 텍스처·샘플러는 사용 오류(명령 버퍼 오류) | MPS 이미지 커널(WindowServer 창 효과, MA-81). `mtlmps`로 가우시안 흐림·박스·쌍선형·Lanczos 확인 |
| SPI | 공개 `MTLRenderCommandEncoder` 129개·`MTLRenderPipelineState` 18개는 모두 구현. SPI(`MTLRenderCommandEncoderSPI` 36, `MTLRenderPipelineStateSPI` 60)는 텍스처·샘플러 한 번에 걸기와 `endEncodingAndRetrieveProgramAddressTable` 말고는 실험 값(없음·0). 타일·메시·테셀레이션·함수 표·간접 그리기·저장 동작 지연은 로그만 | NFR-020 v3.3 |

### 10.6 화면 출력 경로 구현 후보 (WI-23.003)

P23 조사(METAL-ANALYSIS MA-90·93)에서 확인한 것과 구현 후보를 정리합니다. 근거는 NFR-020 안의 것(관찰한 호출·로그, 공개 SDK 헤더, 공개 심볼 이름)만 씁니다.

**확인한 것**

- WindowServer는 우리 장치로 Metal 합성기를 켭니다(`Metal compositor activated.`). 그런데 CoreDisplay가 우리 프레임버퍼에서 디스플레이 파이프를 찾지 못합니다(`Unable to find display pipe for IOFB service`). 이 오류는 부팅과 모드 전환 때마다 나옵니다.
- 로그인 창과 로그인 직후 약 10초에는 화면 크기 IOSurface에 우리 장치로 합성하지만 횟수가 적습니다. 로그인 직후 그 대상을 모두 해제하며 `Unsupported sw composite destination.`을 수천 번 남깁니다. 그 뒤로 화면 크기 합성은 우리 장치로 오지 않습니다. 메뉴 막대 조각과 창 표면은 계속 우리 장치로 그립니다.
- type 0·4에 성공으로 답해도(실험 1·4) 위 동작은 바뀌지 않았습니다. WindowServer가 그다음으로 요구한 것은 표면 잠금뿐입니다. 잠금 응답은 `IOAccelSurfaceInformation`이고, 메모리 주소가 들어갑니다. 메모리 매핑·알림·연결 요청은 없었습니다.
- 공개 헤더 `IOKit/graphics/IOFramebuffer.h`에는 프레임버퍼 알림 그룹 `kIOFBNotifyGroupID_AppleIOAccelDisplayPipe`가 있습니다. 이름으로 보면 디스플레이 파이프는 IOAcceleratorFamily 쪽 구성 요소(`IOAccelDisplayPipe`)이고, 프레임버퍼와 짝을 이룹니다. 공개 심볼 이름으로는 이 이상을 알 수 없었습니다. CoreDisplay는 `CGXConstructVirtualFramebufferFromBackingStore`, `CGXDisplayEnableYUVModeOnDisplayPipe` 같은 이름을 내보내지만 뜻은 모릅니다.

**구현 후보**

| 후보 | 하는 일 | 근거 | 모르는 값과 알아낼 방법 | 공수(일) | 판단 |
| ---- | ------- | ---- | ----------------------- | -------- | ---- |
| H1. type 0 가속 표면(§10.2 초안) | 표면 잠금에 화면 표면 메모리를 WindowServer에 매핑해 주고, flush 때 화면 resource로 옮김 | 공개 헤더 `IOAccelSurfaceConnect.h`·`IOAccelTypes.h`, MA-54·55·93 | 잠금 정보의 형식·flags 값, 화면 표면(backing이 0인 표면)에 줄 메모리의 뜻. 블랙박스 실험으로 값을 정해야 하고, 0 주소에서 충돌이 반복됨(MA-55). NFR-020의 "값을 지어내지 않음"과 맞지 않음 | 4~6(추정) | 하지 않음. 이 경로는 CPU 합성 쪽으로 보이고, 고쳐도 Metal 합성기의 "디스플레이 파이프 없음"이 풀린다는 근거가 없음 |
| H2. type 4 | 화면 갱신마다 오는 선택자 4·7·8에 뜻 있는 응답 | MA-55·93(호출 모양만) | 16,408바이트·280바이트 입력과 출력 값의 뜻. 헤더 없음 | 알 수 없음 | 할 수 없음(NFR-020). 성공으로만 답해도 변화 없음(MA-93) |
| H3. 디스플레이 파이프(`IOAccelDisplayPipe`) | 프레임버퍼와 짝을 이루는 디스플레이 파이프를 제공해 Metal 합성기가 화면으로 내보내게 함 | 헤더의 알림 그룹 이름, CoreDisplay 로그 | 클래스·속성·호출 규약 전부. IOAcceleratorFamily2 쪽으로 보이고, 이 패밀리는 공개 자료로 진행할 수 없음(MA-20) | 알 수 없음 | 할 수 없음(NFR-020, MA-20). 디스어셈블을 허용하는 NFR-020 변경은 v3.3에서 하지 않기로 함 |
| H4. 지금 상태 유지 | 화면 출력은 지금 경로 그대로 둠. 우리 장치는 창·메뉴 막대 표면과 모달까지 그림 | MA-89·91·92 | — | 0 | 가능. Dock 흐림·메뉴 막대 투명은 남고 AC-20(투명 효과)은 통과하지 못함 |

**결론(M9i 자료)**: 화면 출력 경로를 NFR-020 안에서 구현할 길은 찾지 못했습니다. H1은 값을 지어내야 하고 효과의 근거도 없습니다. H2·H3은 근거 자료가 없습니다. 남은 재질 결함(Dock 흐림, 메뉴 막대 배경)을 고치려면 근거 원칙(NFR-020)을 바꾸거나, 결함을 받아들이고 H4로 M9를 마무리해야 합니다. 마무리 쪽 공수는 다음과 같습니다(M9h 자료 §3).

- 안정성 시험 AC-19·21·22: 2~3일
- 성능 측정: 1일
- 부트 로고: 1일
- HiDPI 큰 모드의 staging 매핑 실패(MA-92): 0.5~1일
- 모드 목록에서 1:1 모드가 사라지는 문제(MA-92): 0.5일

### 10.7 앱 기능 (WI-30.006~008, REQ-136)

| 항목 | 설계 | 시험(`mtlfeature`) |
| ---- | ---- | ------------------ |
| BC1~7 | 형식 표에 블록(4×4) 형식을 더하고 복사·범위 검사를 블록 단위로 함. 2D·2D 배열·큐브·큐브 배열만, 렌더 대상·셰이더 쓰기·mipmap 생성은 거절. 뷰는 같은 블록의 다른 해석(sRGB, SNORM)만. 장치가 지원할 때만 `supportsBCTextureCompression` YES | 형식마다 단색 블록의 해제 값, `getBytes`, blit, sRGB 뷰 |
| 큐브 배열 | `VK_IMAGE_VIEW_TYPE_CUBE_ARRAY`. `arrayLength`는 큐브 수, slice는 6배 | 면·큐브마다 다른 색, 뷰, 크기 조회 |
| texture buffer | `VkImage` 없이 버퍼 메모리의 `VkBufferView`. 복사가 없어 GPU가 쓴 값이 바로 버퍼에 있음. 종류가 다른 텍스처를 묶으면 명령 버퍼 오류 | 읽기·쓰기, 정수 형식, CPU 접근 |
| 깊이 clamp, 선으로 채우기 | 동적 상태로 바꿀 수 없어 파이프라인 변형을 처음 쓸 때 만듦(토폴로지 묶음 3 × 채우기 2 × clamp 2) | 범위 밖 깊이의 삼각형, 선으로 그린 픽셀 |
| MSAA | 텍스처·파이프라인·패스의 표본 수를 맞춤(다르면 오류). 해결은 동적 렌더링의 resolve attachment: 색은 평균, 정수 색은 첫 표본, 깊이는 첫 표본·최소·최대. 미룬 저장 동작은 `endEncoding` 전에 정하면 됨. 렌더 장벽으로 패스를 나누면 마지막 구간에서만 해결 | 표본 위치로 계산한 덮임과 비교, 표본마다 읽기, 표본 번호·마스크, 깊이 해결 |
| 가림 질의 | 인코더마다 `VkQueryPool` 하나, 패스 뒤에 결과를 버퍼로 복사(Counting은 `PRECISE`). 같은 자리를 나눠서 다시 쓰거나, 세는 중에 렌더 장벽을 넣으면 오류 | 픽셀·표본 수, 가려진 그리기, Boolean |
| 병렬 렌더 인코더 | 하위 인코더는 명령만 모으고(기록 접근은 잠금), 부모가 끝날 때 만든 순서대로 한 패스로 재생 | 8개 스레드로 나눈 그림 = 한 인코더의 그림 |

argument buffer(WI-30.009·010, 셰이더 쪽은 §5.11):

- `VVMetalArgumentEncoder`는 자리 배치를 AIR 메타데이터(`vvair2spv_describe_function`)나 `MTLArgumentDescriptor`에서 얻어 버퍼의 CPU 메모리에 바로 씁니다. 버퍼는 `gpuAddress`(`vkGetBufferDeviceAddress`), 텍스처·샘플러는 `gpuResourceID`(배열 번호)입니다.
- `VVMetalResourceHeap`은 장치마다 하나인 descriptor set(표본·저장 이미지와 texel buffer 16384, 샘플러 2048)입니다. 자원을 처음 argument buffer에 넣을 때 번호를 주고 자원이 해제될 때 돌려받습니다. 번호 0은 비워 둡니다.
- `useResource:`·`useHeap:`은 자원을 GPU 완료까지 붙잡고, IOSurface·버퍼를 감싼 텍스처는 올리기·되돌리기를 연결합니다.
- 함수에서 encoder를 만드는 선택자는 함수 객체의 클래스(`_MTLFunctionInternal`)에 더합니다(MA-148). `argumentBuffersSupport`는 Tier 1로 답합니다.

- 정수 색 첨부는 정수 값으로 지웁니다(전에는 실수의 비트가 들어가 틀렸습니다).
- Metal 검증 레이어(`MTL_DEBUG_LAYER`)는 이 기능을 대부분 `supportsFamily:`로 판단하고, 우리 장치는 패밀리를 답하지 않습니다(Q-34). 그래서 깊이 clamp·렌더 장벽·깊이 해결·Counting은 검증 레이어에서 중단됩니다. BC는 검증 레이어가 0으로 나누다 죽으므로, 검증 모드에서는 지원하지 않는다고 답합니다.

### 10.8 P32 앱 기능 추가 (WI-32.001, REQ-139, Q-41 B)

쓰임 조사(MA-165)에서 시스템 프레임워크는 아래 기능을 지원 여부만 물었습니다. Q-41 B(사용자 결정 2026-12-16)에 따라 모두 넣습니다. 장치에 없는 기능은 번들 쪽 대체 구현으로 넣고, 대체할 수 없는 부분은 지원하지 않는다고 답합니다. 표의 설계는 의도를 보이는 초안이고, 구현할 때는 관찰값과 시험 결과가 우선입니다.

| 기능 | WI | 필요한 Vulkan 기능(MA-165) | 설계 | 시험 |
| ---- | -- | -------------------------- | ---- | ---- |
| 카운터(타임스탬프) | 32.002 | `timestampComputeAndGraphics`, 큐 `timestampValidBits` 64, `VK_EXT_calibrated_timestamps`, `hostQueryReset` | `counterSets`는 timestamp 집합 하나. 샘플 버퍼는 `VK_QUERY_TYPE_TIMESTAMP` query pool. `sampleCountersInBuffer:`와 인코더 경계 샘플은 `vkCmdWriteTimestamp`, `resolveCounterRange:`는 결과를 ns로 바꾼 `NSData`. `sampleTimestamps:gpuTimestamp:`는 보정 타임스탬프로 CPU·GPU 시각을 함께 읽음 | 값의 단조 증가, 인코더 앞뒤 차이 > 0, CPU 시간과의 대응, `mtlcompat counter-sets` |
| 간접 명령 버퍼 | 32.003 | `multiDrawIndirect`, `drawIndirectFirstInstance`, `drawIndirectCount`(GPU에서 채우는 확장 `device_generated_commands`는 없음) | `MTLIndirectCommandBuffer`를 번들 객체로 두고 명령을 CPU 메모리 배열에 기록. `executeCommandsInBuffer:withRange:`에서 Vulkan 그리기·dispatch로 풀어 냄. GPU에서 채우는 경우는 범위를 정해(예: 그리기 인자만 GPU가 쓰는 형태를 `drawIndirect`로) 시험하고, 나머지는 지원하지 않는다고 답함 | CPU로 채운 compute·렌더 결과 = 직접 호출 결과, `mtlcompat indirect-command-buffer` |
| 함수 테이블과 연결 함수 확장 | 32.004 | (셰이더 변환기) 함수 포인터가 없어 번호로 고르는 분기 | visible function table의 함수를 변환할 때 커널에 함께 넣고, 표의 함수 번호로 `switch` 분기. `functionHandle`은 번호 | 표로 함수를 골라 부르는 compute 결과 = 기준값 |
| ASTC | 32.005 | 없음(`textureCompressionASTC_LDR`=no) | 대체: 올릴 때 블록을 풀어 RGBA8(sRGB는 RGBA8 sRGB)로 저장. 셰이더 쓰기·렌더 대상·되돌리기(ASTC 그대로 읽기)는 거절. 해독기는 Khronos 공개 사양으로 쓰거나 허용 라이선스 라이브러리를 승인받아 씀(NFR-021) | 블록 크기별 해독 결과 = 기준 그림, 메모리 크기 |
| 3D BC | 32.005 | BC1·BC7 3D 이미지 됨 | BC 형식에 `MTLTextureType3D`를 허용 | 3D BC 올리기·표본·복사 |
| `Depth24Unorm_Stencil8` | 32.005 | 없음(`D24_UNORM_S8_UINT`=no), `D32_SFLOAT_S8_UINT` 됨 | 대체: D32S8로 만들고, 버퍼로 복사할 때 깊이를 24비트 unorm으로 바꿈(반대 방향도). 깊이 비교는 float32라 결과는 같거나 더 정확함 | 깊이·스텐실 시험, 복사 값 |
| 뷰포트 여러 개 | 32.006 | `multiViewport`(16), `shaderOutputViewportIndex` | `setViewports:count:`·`setScissorRects:count:`, 셰이더 `[[viewport_array_index]]` → `ViewportIndex` | 뷰포트마다 다른 영역의 그림 |
| 층마다 그리기 | 32.006 | `shaderOutputLayer`, 층 1,024 | `renderTargetArrayLength`로 층 첨부, `[[render_target_array_index]]` → `Layer` | 층마다 다른 색 |
| 테셀레이션 | 32.006 | `tessellationShader`(단계 64, 패치 32) | Metal의 테셀레이션 계수 버퍼를 읽는 통과 TCS를 만들고, post-tessellation 정점 함수를 TES로 변환 | 계수별 삼각형 수·그림 |

넣는 순서는 PROJECT-PLAN 순서(32.002 → 32.006)를 따릅니다. 각 기능은 `mtlfeature`에 시험을 더하고, `mtlcompat`의 해당 항목이 됨으로 바뀌는지 봅니다.

**결과(0.16.2, MA-166~171)**: 표의 기능을 모두 넣었고 `mtlcompat`의 거절이 0이 됐습니다(`mtlfeature` 387 실패 0). 초안과 달라진 점은 다음과 같습니다.

- 간접 명령 버퍼: 내용은 `executeCommandsInBuffer:`를 기록할 때 읽습니다. GPU가 채우는 경우와 GPU 버퍼로 주는 실행 범위는 장치 확장이 없어 명령 버퍼 오류로 거절합니다. 패치 명령은 테셀레이션(WI-32.006)과 함께 연결했습니다.
- 함수 테이블: compute 파이프라인만입니다. 변환기가 LLVM 단계에서 테이블 호출을 같은 형식의 연결 함수들 사이의 `switch`로 바꿉니다(§5.10).
- ASTC: 해독기는 Khronos 사양에 따라 직접 썼습니다(`bundle/src/VVAstcDecode.h`, 외부 라이브러리 없음).
- `Depth24Unorm_Stencil8`: 깊이를 24비트로 바꾸는 복사 대신 깊이 면의 버퍼 복사를 거절합니다(스텐실 면은 됨).
- 테셀레이션: §5.12. 통과 정점·제어 셰이더는 변환기가 파이프라인마다 만듭니다.

### 10.9 투명 효과 재판정 (WI-33.002, REQ-140, Q-42)

P33 조사(METAL-ANALYSIS MA-174)의 새 근거로 §10.6의 후보를 다시 보고 새 후보를 더했습니다. 근거는 NFR-020 안의 것(SDK 헤더·stub 심볼 이름, 공개 Info.plist, 공개 런타임 메타데이터, 관찰한 로그와 요청)만 씁니다.

| 후보 | 하는 일 | 새 근거 | 모르는 값 | 공수(일) | 판단 |
| ---- | ------- | ------- | --------- | -------- | ---- |
| H1·H2 | §10.6과 같음 | 없음 | §10.6과 같음 | — | 그대로 하지 않음 |
| H3. 디스플레이 파이프 | 프레임버퍼와 짝을 이루는 디스플레이 파이프를 제공 | 사용자 공간 API 이름 30개(`IOAccelDisplayPipeCreate`, `…TransactionSetPlaneIOSurface` 등), 능력 속성 이름과 값 | CoreDisplay가 프레임버퍼의 디스플레이 파이프를 찾는 조건(레지스트리 ID로 찾는 표가 있음), API가 여는 user client type·선택자·구조체, 트랜잭션의 뜻 | 알 수 없음 | 할 수 없음(NFR-020). 이름은 늘었지만 호출 규약은 공개 자료에 없음 |
| H5. 능력 속성만 붙이기 | 가속기 서비스에 `IOAccelDisplayPipeCapabilities`(Intel·Paravirt와 같은 값) | 공개 Info.plist | — | 0.5 | 시험함(MA-174): CoreDisplay의 판단이 바뀌지 않고 새 요청도 없음. 효과 없음 |
| H6. AppleParavirtGPU 경로 | QEMU가 Apple의 paravirt GPU(PCI `0xEEEE106B`)를 흉내 내 Apple 드라이버가 디스플레이 파이프를 제공하게 함 | Info.plist의 매칭·능력 값 | 장치 프로토콜 전부. 호스트 QEMU는 배포판 것만 씀 | 알 수 없음 | 할 수 없음(NFR-020, 호스트 QEMU 변경 불가) |
| H7. 뒤 배경 대신할 색 | WindowServer가 뒤 배경을 모으지 못할 때 쓰는 색(`CABackdropLayer.substituteColor`, `CARenderOGLSetBackdropSubstituteColor`) | 런타임 메타데이터·심볼 이름 | WindowServer가 이 값을 정하는 곳. 앱이 아니라 WindowServer 안의 결정 | — | 할 수 없음. 우리 장치가 바꿀 수 있는 값이 아님 |
| H4. 지금 상태 유지 | §10.6과 같음 | — | — | 0 | 가능 |

**결정(Q-42, 2026-12-17, 권장안 적용(사용자 위임 2026-12-16))**: 권장안 A에 따라 새 근거로 다시 판정했으나 NFR-020 안에서 구현할 근거가 없으므로 투명 효과(Dock 흐림, 메뉴 막대 투명, AC-20)는 알려진 한계로 확정합니다(H4). 디스플레이 파이프(H3)·Paravirt 경로(H6)를 진행하려면 Apple 바이너리 분석이 필요하므로, 그 작업은 별도 프로젝트 OSX-VirtioMETAL2의 후보로 넘깁니다(Q-42 D). 이 저장소에서는 프로토타입(WI-33.003)을 만들지 않습니다.
