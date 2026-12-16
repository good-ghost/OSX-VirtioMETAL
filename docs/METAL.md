# Metal 사용 안내

[English](METAL.en.md) | 한국어

| 항목 | 내용 |
| ---- | ---- |
| 상태 | 시험 단계. 허용한 프로세스에서 compute 커널과 기본 렌더를 실행합니다. WindowServer 합성은 기본 꺼짐인 시험 기능입니다(§8). 시험용 VM(SIP 0x203)에만 설치합니다 |
| 버전 | kext·번들 0.16.2 (§1~§7은 0.10.0(M7) 범위, §8은 0.11.0부터. 0.12.0은 성능 개선(버퍼 메모리 재사용, IOSurface 올리기 건너뛰기)과 측정 스위치(§5). 0.13.0은 원자 연산·SIMD 그룹 함수, Finder로 연 앱의 허용 목록, 깊이 텍스처·기울기 표본·8/16비트 쓰기. 0.14.0은 macOS 13·14·26 지원. 0.15.0은 합성 허용 빌드에 13·14 추가, 합성의 매핑 실패 해결, 허용 앱 호환성 보강. 0.16.0은 BC 압축·큐브 배열·texture buffer·MSAA·가림 질의·병렬 렌더 인코더·argument buffer, 13·14의 완료 지연 단축, 15.8.4·26.7.4 지원. 0.16.1은 26의 합성 충돌 조사. 0.16.2는 카운터, 간접 명령 버퍼, 함수 테이블, ASTC·3D BC·`Depth24Unorm_Stencil8`, 뷰포트 여러 개, 층마다 그리기, 테셀레이션) |
| 확인한 환경 | macOS 13.7.8 `22H730`·14.8.9 `23J631`·15.8.3 `24H241`·15.8.4 `24H326`·26.7.4 `25G429` x86_64 게스트(0.16.2, 26.7.3 `25G342`는 0.16.0까지), QEMU 10.0.13, virglrenderer 1.1.0, 호스트 AMD Radeon(RADV GFX1151) |
| 설계와 근거 | [METAL-DESIGN.md](METAL-DESIGN.md), METAL-ANALYSIS.md |

macOS 게스트의 프로그램이 Metal API로 호스트 GPU를 쓰게 합니다. 번들 `VirtioMetal.bundle`이 Metal 장치를 만들고, Metal 셰이더(AIR)를 SPIR-V로 바꿔 [게스트 Vulkan(Venus)](VULKAN.md) 위에서 실행합니다. 중심은 compute이고, 0.11.0부터 들어간 렌더 파이프라인·텍스처·IOSurface도 허용한 앱이 쓸 수 있습니다. WindowServer가 이 장치로 화면을 그리는 것은 기본 꺼짐인 시험 기능(§8)이며, 꺼져 있으면 데스크톱은 0.9.3과 같이 2D 프레임버퍼로 그립니다.

## 1. 되는 것

| Metal 기능 | 지원 |
| ---------- | ---- |
| 장치 | `MTLCreateSystemDefaultDevice`, `MTLCopyAllDevices`에 장치 1개(`Virtio GPU`). 허용한 프로세스에서만 보입니다(§3). 13·14의 명령줄 프로그램은 §4를 봅니다 |
| 버퍼 | `newBufferWithLength:`, `newBufferWithBytes:`. 저장 방식 Shared, Managed, Private(Private는 초기 데이터 없이만). 최대 길이는 `maxBufferLength`(호스트에 따라 다름, 확인한 환경 4 GB 남짓) |
| 명령 큐·명령 버퍼 | 여러 큐, `commit`, `waitUntilCompleted`, 완료 처리기, 상태와 오류 |
| blit 인코더 | 버퍼 복사·채우기, 버퍼와 텍스처 사이 복사, mipmap 만들기 |
| compute 인코더 | `setComputePipelineState:`, `setBuffer:offset:atIndex:`, `setBytes:`(4 KiB 이하), `setThreadgroupMemoryLength:atIndex:`, `dispatchThreadgroups:`, `dispatchThreads:`(나누어떨어지지 않는 격자는 0.15.0부터), 간접 dispatch(0.15.0). 0.16.2부터 함수 테이블(`setVisibleFunctionTable:`) |
| 라이브러리 | `newLibraryWithSource:`(Metal 컴파일러), metallib(`newLibraryWithData:`, `URL`, `File`, 기본 라이브러리). metallib은 Metal에 넘기기 전에 형식을 검사하고, 잘못된 파일은 `nil`과 `MTLLibraryErrorDomain` 1로 끝납니다 |
| 텍스처·샘플러 | 1D·2D·3D·2D 배열·큐브 텍스처, 표본, 읽기, 쓰기. 0.16.0부터 BC1~7 압축 텍스처(호스트 GPU가 지원할 때), 큐브 배열, texture buffer. 0.16.2부터 ASTC LDR(올릴 때 풀어 RGBA8로 저장), 3D BC, `Depth24Unorm_Stencil8`(`Depth32Float_Stencil8`로 대신 만듦) |
| 렌더 | 정점·조각 파이프라인, 색·깊이 첨부, 간접 그리기와 깊이 바이어스(0.15.0). 0.16.0부터 MSAA(2·4·8 표본)와 해결, 깊이 clamp, 선으로 채우기, 가림 질의, 병렬 렌더 인코더. 0.16.2부터 뷰포트·가위 여러 개(최대 16), 층마다 그리기(`renderTargetArrayLength`), 테셀레이션(`drawPatches`·`drawIndexedPatches`) |
| argument buffer | 0.16.0부터 Tier 1: 버퍼, 텍스처, 샘플러, 상수와 그 배열. compute·정점·조각에서 쓸 수 있고, 자원은 `useResource:`로 알려야 합니다(§4) |
| 동기화·메모리 | 공유 이벤트와 fence(0.15.0), 힙(자동 배치만, 0.15.0) |
| 간접 명령 버퍼 | 0.16.2부터 CPU에서 채운 렌더·compute 간접 명령 버퍼(그리기, 색인 그리기, 패치, dispatch), 초기화·복사(blit) |
| 카운터 | 0.16.2부터 타임스탬프 카운터 집합(`MTLCommonCounterSetTimestamp`), 인코더의 `sampleCountersInBuffer:`·패스 경계 샘플, `resolveCounters`, `sampleTimestamps:gpuTimestamp:` |
| 시스템 프레임워크 | MPS 흐림·행렬 곱 등, MPSGraph(0.15.0), Core Image 필터, MetalKit 텍스처 읽기 가운데 시험한 것(MA-134·137) |
| compute 파이프라인 | `newComputePipelineStateWithFunction:error:`. 변환할 수 없는 커널은 `nil`과 이유를 담은 오류로 끝납니다 |

셰이더 안에서 쓸 수 있는 것(변환기 범위, [METAL-DESIGN](METAL-DESIGN.md) §5.2~§5.12):

- 32비트·64비트 정수, 32비트 실수, 8·16비트 정수와 `half`, 그 벡터의 사칙 연산·비트 연산·비교·변환
- `sqrt`, `pow`, `exp`, `sin`, `atan2` 같은 수학 함수
- `if`·`for`·`while`·`switch`, 함수 호출(`noinline` 포함), 셰이더 안의 상수 배열
- `device`·`constant`·`threadgroup` 메모리의 읽기·쓰기, `threadgroup_barrier`, 32비트 원자 연산, SIMD 그룹·quad 함수
- 격자·threadgroup·SIMD 그룹의 위치와 크기를 주는 내장 변수

버전마다 더해진 것과 받지 않는 것은 §4 "셰이더 범위"에 있습니다. 받지 않는 기능을 쓰면 파이프라인 생성이 `nil`과 이유를 담은 오류로 끝납니다. CPU 값과 비교하는 기준 커널은 `tests/metal/kernels/`의 `add_arrays`, `matmul`, `prefix_sum`, `reduce_sum`입니다.

## 2. 켜는 법

설치 절차의 세부는 [INSTALL.md](INSTALL.md) §10에 있습니다. 순서만 적습니다.

1. **시험용 VM을 준비합니다.** 원본 디스크를 바탕으로 한 qcow2 overlay를 씁니다. 번들은 거의 모든 GUI 프로세스에 로드되므로(METAL-ANALYSIS MA-16) 결함이 시스템 전체로 퍼질 수 있습니다.
2. **SIP를 0x203으로 바꿉니다**(OpenCore `csr-active-config` `03020000`). Metal은 `/Library/GPUBundles`와 `/System/Library/Extensions`에서만 번들을 찾고, `/Library/GPUBundles`는 SIP의 파일 시스템 보호가 막습니다(MA-10). AMFI는 끄지 않습니다.
3. **boot-args에 `vvideo_3d=1 vvideo_metal=1`을 넣습니다**([INSTALL.md](INSTALL.md) §5.1). 둘 다 있어야 커널이 Metal 서비스를 공개합니다.
4. **같은 버전의 kext와 번들을 설치합니다.** 번들은 `scripts/build-bundle.sh release`로 만들고 `sudo scripts/metal-bundle.sh install`로 설치합니다. 빌드에는 Mesa Venus([VULKAN.md](VULKAN.md) §3)와 LLVM(`converter/llvm/build-llvm.sh`)이 먼저 있어야 합니다.
5. **재부팅합니다.**
6. **확인합니다.** `scripts/metal-bundle.sh status`에서 `MetalPluginName = VirtioMetal`이 보이고, 아래 §3처럼 실행한 프로그램에서 장치가 1개면 됩니다.

## 3. 쓰는 법

장치는 환경 변수 `VVMETAL_ENABLE=1`로 실행한 프로세스와, 0.13.0부터 허용 목록에 넣은 앱(Finder나 `open`으로 연 앱)에만 보입니다. 그 밖의 프로세스(WindowServer, 목록에 없는 앱 등)에서는 번들이 장치를 만들지 않으므로 0.9.3과 같이 동작합니다.

```bash
VVMETAL_ENABLE=1 ./my-metal-tool
```

- Finder로 여는 앱(허용 목록, 0.13.0): pkg가 설치한 `metal-apps.sh`로 앱의 번들 ID를 목록(`/Library/Application Support/VirtioVGA/metal-apps.txt`, root 소유)에 넣습니다. 그 앱을 새로 실행할 때부터 장치가 보입니다. WindowServer, `/System` 아래 실행 파일, Apple 앱(`com.apple.*`)은 목록에 있어도 장치를 받지 않습니다. 목록 파일이 root 소유가 아니거나 다른 사용자가 쓸 수 있으면 번들이 목록을 무시합니다.

  ```bash
  sudo "/Library/Application Support/VirtioVGA/metal-apps.sh" add /Applications/MyMetalApp.app
  "/Library/Application Support/VirtioVGA/metal-apps.sh" list
  sudo "/Library/Application Support/VirtioVGA/metal-apps.sh" remove /Applications/MyMetalApp.app
  sudo "/Library/Application Support/VirtioVGA/metal-apps.sh" clear
  ```

  허용한 앱의 결함은 그 앱에만 미칩니다. 쓰지 않을 때는 목록에서 빼거나 `clear`로 지웁니다.
- 확인용 시험: `tests/metal/build-tools.sh`로 도구를 만든 뒤 `VVMETAL_ENABLE=1 build/metal-tools/mtlcompute "$PWD"`(기준 커널을 CPU 값과 비교, 끝에 `failures=0`).
- 장치를 만들려면 이 밖에도 OS 빌드가 지원 빌드(`22H730`·`23J631`·`24H241`·`24H326`·`25G342`·`25G429`, 0.13.0까지는 `24H241`만, `24H326`·`25G429`는 0.16.0부터)이고, Metal 비공개 인터페이스가 확인한 모양과 같고, 커널 서비스가 공개돼 있어야 합니다. 하나라도 아니면 장치 0개입니다(설계 §4).
- 호스트 GPU 작업은 Venus를 거치므로 dispatch 하나를 기다리는 데 약 9~10 ms가 걸립니다(QEMU 10.0.13이 10 ms마다 완료를 확인). 13·14는 0.15.0까지 폴링 때문에 약 15 ms였고, 0.16.0부터 다른 빌드와 같습니다(MA-150). 여러 dispatch를 한 명령 버퍼에 담으면 하나당 0.04~0.4 ms로 줄어듭니다(기준 커널 측정, MA-49).

## 4. 알려진 한계

| 항목 | 내용 |
| ---- | ---- |
| 허용 프로세스만 | `VVMETAL_ENABLE=1`로 실행한 프로세스와 허용 목록의 앱(0.13.0)만 장치를 봅니다. WindowServer와 일반 앱은 Metal 장치 없이 동작합니다(Sequoia 배경·투명 효과는 계속 없음) |
| 없는 기능 | mesh 셰이더, raytracing, BC·ASTC LDR이 아닌 압축 텍스처(ETC2, ASTC HDR, 3D ASTC 등)가 없습니다. 만들기 메서드는 `nil`이나 오류를, 인코더 명령은 명령 버퍼 오류를 돌려줍니다. 공유 이벤트, fence, 간접 그리기·dispatch, 깊이 바이어스는 0.15.0부터, MSAA·argument buffer 등 §1의 0.16.0 기능은 0.16.0부터, 카운터·간접 명령 버퍼·함수 테이블·ASTC·테셀레이션 등 §1의 0.16.2 기능은 0.16.2부터 됩니다 |
| 간접 명령 버퍼 | 내용은 인코더가 `executeCommandsInBuffer:`를 기록할 때 읽습니다. 그 뒤 명령 버퍼를 제출하기 전에 CPU에서 바꾼 내용은 반영되지 않습니다. GPU가 채우는 것(셰이더의 `command_buffer`)과 실행 범위를 GPU 버퍼로 주는 것은 명령 버퍼 오류입니다(장치에 생성 명령 확장이 없음, MA-167). `gpuResourceID`는 0입니다 |
| 카운터 | 타임스탬프 집합만 있습니다(단계별 통계는 없음). 렌더 단계 경계의 샘플은 패스의 시작·끝과 같은 값이고, 타일 경계 샘플(`supportsCounterSampling:` 타일)은 `NO`입니다(MA-166) |
| 함수 테이블 | compute 파이프라인만 됩니다. 렌더 단계의 함수 테이블(`supportsFunctionPointersFromRender`)은 `NO`이고, 테이블의 함수는 파이프라인의 `linkedFunctions`에 있어야 합니다(MA-168) |
| ASTC·D24S8 | ASTC는 올릴 때(`replaceRegion:`, 버퍼 → 텍스처 blit) 풀어 RGBA8로 저장하므로 메모리가 블록 크기에 따라 4~36배 듭니다. 되읽기(`getBytes:`, 텍스처 → 버퍼 복사), 렌더 대상, 셰이더 쓰기, 1D·3D·다중 표본 ASTC는 오류입니다. 해독 결과는 Khronos 사양에 맞춰 시험했지만 다른 해독기와는 비교하지 못했습니다. `Depth24Unorm_Stencil8`의 깊이 면을 버퍼로 복사하는 것은 명령 버퍼 오류입니다(MA-169) |
| 테셀레이션 | 패치 색인 버퍼, 색인 패치의 간접 그리기, `stage_in` 제어점이 있는 간접 그리기, 32비트가 아닌 `stage_in` 필드·패치 속성 형식, 계수 배율(`tessellationFactorScaleEnabled`)은 오류입니다. 결과 삼각형이 감기는 방향과 삼각형 패치의 가장자리 계수 순서가 실제 Metal과 같은지는 비교하지 못했습니다(MA-170·171) |
| argument buffer | 중첩 argument buffer, 구조체 배열, 함수 테이블·간접 명령 버퍼를 담은 것은 encoder가 `nil`입니다. 서로 다른 자리의 버퍼 포인터를 조건에 따라 골라 쓰거나 메모리의 포인터를 따라가는 셰이더(연결 목록)는 파이프라인 생성 오류입니다(MA-148) |
| 가림 질의 | 한 인코더에서 같은 결과 자리를 나눠서 다시 쓰거나, 세는 동안 렌더 장벽을 넣으면 명령 버퍼 오류입니다 |
| 기능 조회 | `supportsFamily:`는 모든 패밀리에 `NO`를 답합니다. 패밀리로 기능을 고르는 프로그램은 장치를 쓰지 않을 수 있습니다 |
| 셰이더 범위 | §1의 범위 밖(큐브 텍스처 읽기·쓰기, 렌더 단계의 함수 테이블, 64비트 원자 연산, imageblock 등)은 파이프라인 생성 오류입니다. 0.13.0부터 장치·threadgroup 메모리의 32비트 정수 원자 연산과 실수 원자 더하기·빼기, 커널 안의 `threadgroup` 변수, SIMD 그룹·quad 함수(축소·스캔·shuffle·투표·SIMD 장벽)와 그 내장 인자, 버퍼의 8·16비트 쓰기(`uchar`·`half` 등), 깊이 텍스처(`depth2d`)의 비교 표본·표본·읽기, 기울기 표본(`gradient2d`)을 받습니다. 0.15.0부터 2D 배열·큐브·3D 텍스처의 표본·읽기·쓰기와 `gather`, 셰이더 안의 상수 배열, 조건에 따라 다른 버퍼를 가리키는 포인터, 비트 세기·`sincos`·`tanh` 등의 함수, 조각 함수의 `[[depth]]` 출력, compute 파이프라인의 연결 함수(`linkedFunctions`)를 받습니다. MPSGraph·MPS의 덧셈·행렬 곱·합성곱·softmax 등 시험한 11종이 동작합니다(MA-137). 0.16.2부터 compute의 함수 테이블 호출, 정점 함수의 `[[viewport_array_index]]`·`[[render_target_array_index]]` 출력(조각 입력 포함), 테셀레이션 뒤 정점 함수(`[[patch]]`, `[[position_in_patch]]`, `[[patch_id]]`, `stage_in` 제어점)를 받습니다. framebuffer fetch(`[[color(n)]]` 읽기)는 받지 않습니다(Apple GPU 계열 전용 기능이라 x86 앱이 쓰지 않음) |
| SIMD 폭 | 장치가 subgroup 크기를 고정할 수 있으면 compute 파이프라인을 SIMD 폭 32로 실행하고 `threadExecutionWidth`도 32입니다(0.12.0까지는 장치 기본값 64). 고정할 수 없는 장치에서는 장치 기본값입니다 |
| 실수 원자 연산 | 장치에 실수 원자 확장이 없어 비교 교환 반복으로 처리합니다. 많은 스레드가 같은 주소에 더하면 느립니다(2^20 스레드가 한 주소에 더하면 약 1.6초, 호스트 GPU 2초 제한에 가까움). 주소를 나누면 정수와 비슷합니다 |
| reflection | 0.15.0부터 compute·렌더 파이프라인의 인자 이름, 번호, 형식, 구조체 필드를 줍니다. 정점 서술자가 쓰는 버퍼(`[[stage_in]]`)는 목록에 없고, 열거형처럼 이름으로 알 수 없는 형식은 `MTLDataTypeNone`입니다(MA-136) |
| 검증 레이어 | 0.15.0부터 API 검증(`MTL_DEBUG_LAYER=1`)을 쓸 수 있습니다(MA-138). 이때 `read_write` 텍스처, 연결 함수, `R8Unorm_sRGB`·`RG8Unorm_sRGB` 텍스처는 레이어가 앱을 중단시킵니다. 0.16.0의 argument encoder, 깊이 clamp, 깊이 해결, 개수를 세는 가림 질의, 렌더 장벽도 같습니다(레이어가 GPU 패밀리나 함수의 인자 목록으로 판단, MA-147·148). BC 텍스처는 이 모드에서 지원하지 않는다고 답합니다. 셰이더 검증(`MTL_SHADER_VALIDATION=1`)은 지원하지 않아 장치가 목록에서 빠집니다 |
| 긴 GPU 작업 | 호스트 GPU 시간 제한(약 2초, [VULKAN.md](VULKAN.md) §1.1, T-15)을 넘은 작업은 결과가 틀린 채 성공으로 끝나고, 다음 명령 버퍼가 `MTLCommandBufferErrorDeviceRemoved`로 끝납니다. 그때마다 커널에 zombie 컨텍스트가 1개 남고 장치 reset 때 회수됩니다(MA-43) |
| 망가진 셰이더 | 해시까지 맞춘 망가진 metallib은 macOS LLVM의 비트코드 읽기에서 프로세스가 끝날 수 있습니다(1000개 중 64개, MA-47). LLVM이 멈추고 메모리를 늘리면 번들의 변환 감시가 5초 또는 2 GB 증가에서 프로세스를 끝내고 fault 로그를 남깁니다. 다른 프로세스와 시스템에는 영향이 없습니다 |
| 장치 reset | `scripts/vvctl.sh reset` 등으로 장치가 reset되면 그 순간 일하던 Metal 프로세스는 끝날 수 있습니다(MA-46). 새 프로세스는 정상으로 동작합니다 |
| OS 빌드 고정 | 지원 빌드(`22H730`·`23J631`·`24H241`·`24H326`·`25G342`·`25G429`) 밖의 macOS에서는 장치를 만들지 않습니다. macOS 업데이트 뒤에는 비공개 인터페이스를 다시 확인해야 합니다(NFR-022) |
| 13·14의 기본 장치 | CoreGraphics가 올라와 있지 않은 명령줄 프로그램에서는 `MTLCreateSystemDefaultDevice`가 `nil`입니다(Apple 문서의 조건). CoreGraphics를 링크하거나 `MTLCopyAllDevices`로 고릅니다(일반 GUI 앱은 영향 없음, MA-125·140) |
| 메모리 해제 비용 | Vulkan과 같이 매핑한 메모리를 놓을 때 장치가 약 100 ms 멈출 수 있습니다(T-12). 번들은 Shared·Managed 버퍼(32 MiB 이하)의 메모리를 놓지 않고 다시 써서(쉬는 메모리 상한 64 MiB, WI-26.004) 대부분 피하지만, 그보다 큰 버퍼나 상한을 넘을 때는 그대로 멈춥니다 |
| 켬 조건의 앱 메모리 | WindowServer 합성을 켠 상태에서 2560×1600 같은 큰 해상도를 여러 번 오가면, 그 뒤 1분쯤 허용 앱이 합쳐서 약 64 MiB의 Shared·Managed 버퍼도 만들지 못해 `nil`을 받을 수 있습니다. 평소에는 앱이 128 MiB까지 쓸 수 있습니다(0.15.0, MA-132·135) |

## 5. 진단

```bash
scripts/metal-stats.sh 1h
```

- 커널: Metal 서비스 상태(`VVMetal = published`), user client 거절 수(`VVMetalStats`), Venus 렌더 통계(`VVRenderStats`).
- 번들: 기간 안에 장치를 만든 프로세스마다 마지막 요약(장치, 버퍼, 파이프라인, 제출, 완료, 오류)과 합계.
- 번들 로그: `/usr/bin/log show --last 10m --predicate 'subsystem == "local.virtiovga.VirtioMetal"'`(zsh에는 같은 이름의 내장 명령 `log`가 있어 경로를 붙입니다). 거부한 metallib, 변환하지 못한 커널, 사용 오류의 이유가 남습니다.
- 상태 비교용 기록: `tests/metal/p11-bundle-state.sh`(설치 전·후·제거 뒤 출력 비교).
- 관찰 기록(시험용, WI-14.002): `VVMETAL_ENABLE=1 VVMETAL_OBSERVE=1`로 실행하면 장치·객체에 불린 메서드와 반환값 요지가 남고 `scripts/metal-observe.sh [기간] [프로세스]`로 모아 봅니다. 호출마다 기록 비용이 들어 평소에는 켜지 않습니다.
- 변환 실패 진단(debug 번들, WI-16.001): `VVMETAL_DUMP_FAILED=1`이거나 WindowServer로 허용됐을 때 변환에 실패한 함수의 AIR 비트코드와 이유를 `/private/tmp/vvmetal-failed`(또는 `VVMETAL_DUMP_DIR`)에 남깁니다. `scripts/metal-failed.sh <출력 폴더> [기간]`으로 모으고 리눅스에서 `converter/run-dumps.sh <폴더>`로 다시 변환합니다. 모인 비트코드는 Apple 셰이더일 수 있어 저장소에 넣지 않습니다.
- 성능 측정(WI-26.003, release에서도 됨): 앱은 `VVMETAL_MEASURE=1`, WindowServer는 문 파일 `/private/var/tmp/vvmetal-measure`(부팅 전에 만듦)로 켭니다. 켜진 프로세스는 stats 기록에 IOSurface 올리기·되돌리기, GPU 시간, 명령 버퍼 완료 간격(구간별 횟수 포함), NoCopy 복사, 낡은 올리기 수를 남기고, `scripts/metal-timing.py --last 5m [--process 이름]`이 구간 값을 계산합니다. 기준 절차는 `tests/metal/perf-apps.sh`(허용 앱)와 `tests/metal/perf-ws.sh`(WindowServer 켬 조건, 가만히·창 이동·모드 전환)입니다. 꺼져 있으면 기록하지 않습니다.
- 커널 쪽 조회와 패닉 분석은 [DEBUGGING.md](DEBUGGING.md)를 봅니다.

## 6. 끄기와 롤백

| 하고 싶은 것 | 방법 | 적용 |
| ------------ | ---- | ---- |
| Metal만 끄기 | boot-args에서 `vvideo_metal=1`을 뺌 | 재부팅 뒤. 번들이 남아 있어도 로드되지 않고 0.9.3과 같이 동작합니다(AC-14 확인, MA-48) |
| 이전 번들로 | `sudo scripts/metal-bundle.sh rollback` | 새로 시작하는 프로세스부터, 모두에 적용하려면 재부팅 |
| 번들 제거 | `sudo scripts/metal-bundle.sh remove` | 같음. 이전 판 보관본은 남음 |
| 설치 전 상태로 | `sudo scripts/metal-bundle.sh purge` | 같음. 번들과 보관 폴더를 모두 지움 |
| 로그인이 안 될 때 | [INSTALL.md](INSTALL.md) §10.5(SSH 또는 Recovery에서 번들 삭제) | 재부팅 뒤 |

SIP를 0x201로 되돌리려면 먼저 번들을 지운 뒤 OpenCore 설정을 바꿉니다. SIP가 켜지면 `/Library/GPUBundles`를 고칠 수 없습니다.

## 7. 시험 결과 요약 (M7, 2026-12-05 overlay)

| 인수 기준 | 결과 | 근거 |
| --------- | ---- | ---- |
| AC-14 `vvideo_metal` 끔 | 번들을 설치한 채·제거한 채 모두 장치 0, 모드 전환 100회·잠자기 3회·`vk_check`가 0.9.3·WI-10.004와 같음 | MA-48 |
| AC-15 장치 공개 범위 | 허용 프로세스 1개, 허용 안 된 프로세스와 WindowServer 0개 | MA-44 |
| AC-16 기준 커널 | 4개 커널 × 소스·metallib × Shared·Private, 경계 크기, 동시 제출, 무작위 크기가 모두 CPU 값과 같음 | MA-44 |
| AC-17 잘못된 입력 | 망가진 metallib에서 우리 코드 충돌 0, Metal 안 abort 0, 멈춤 0. LLVM 안 충돌은 기록(위 한계) | MA-45, MA-47 |
| AC-18 강제 종료·reset | `kill -9` 50회, 장치 reset 3회에서 패닉 0, 자원이 시작 값 | MA-46 |
| NFR-023 성능 | 목표 없이 기록. 단일 dispatch 약 10 ms, 묶으면 Vulkan 직접과 비슷 | MA-49 |
| 장시간 | 1시간 부하에서 프로세스 71개 성공, 패닉 0, 자원이 시작 값 | MA-50 |

## 8. WindowServer 합성 (시험 기능, 0.11.0)

0.11.0부터 macOS 화면 합성(WindowServer)이 이 Metal 장치로 화면을 그리게 할 수 있습니다. **기본은 꺼짐**이고, 꺼져 있으면 위 §1~§7(M7)과 같이 동작합니다. 실사용 VM에서는 켜지 않기를 권합니다(REQUIREMENT Q-27 C).

| 항목 | 내용 |
| ---- | ---- |
| 되는 것 | 로그인, 데스크톱, 창과 글자, 창 이동, Dock, 메뉴, 확인 창, 해상도 바꾸기(HiDPI 포함), 디스플레이 잠자기 뒤 복귀, 로그아웃·로그인 |
| 안 되는 것 | Dock 바탕 흐림과 메뉴 막대 배경 같은 투명 효과(디스플레이 파이프가 없어 지금 방식으로는 구현할 수 없음, METAL-DESIGN §10.6. 2026-12-17에 새 근거로 다시 판정했으나 결론이 같아 알려진 한계로 확정, §10.9). 10비트 동영상도 나오지 않지만 켬·끔과 관계없는 macOS 쪽 한계로 보입니다([INSTALL](INSTALL.md#지원-macos-빌드)) |
| 성능 | 가만히 있을 때 WindowServer CPU는 켬 0.9%·끔 0.7%로 비슷함(MA-96). 빨라지지 않음. 0.15.0에서 해상도를 바꿀 때의 매핑 실패가 없어지고 화면이 멈추는 시간이 줄었습니다(15에서 전환 40회 합계 22.9초 → 2~3초, MA-132) |
| 사전 조건 | §2의 번들 설치(SIP 0x203), boot-args `vvideo_3d=1 vvideo_metal=1` |
| 위험 | 켜면 boot-args에 `amfi_get_out_of_my_way=1`이 들어가 **시스템 전체의 코드 서명 검사(AMFI)가 꺼집니다**. 장치 reset이 일어나면 WindowServer가 다시 시작되어 로그인 세션이 끝납니다(MA-97). 켤 수 있는 OS 빌드는 0.14.0까지 `24H241`뿐이고, 0.15.0부터 `22H730`과 `23J631`, 0.16.0부터 `24H326`도 됩니다. `25G342`·`25G429`(26)는 켜면 로그인할 때마다 WindowServer가 충돌해 세션이 끝나므로 허용하지 않습니다(MA-130, MA-142, MA-158, MA-161, Q-40 C) |

### 8.1 켜고 끄기

- **설정 패널**: 시스템 설정 맨 아래 **VirtioVGA**에서 "WindowServer Metal 합성(시험 기능)" 스위치를 켜거나 끕니다. 확인 창과 관리자 인증 뒤 OpenCore `config.plist`의 boot-args가 바뀌고, **재부팅 뒤** 적용됩니다. 패널에는 지금·다음 부팅 상태, 사전 조건, 자세한 설명과 되돌리는 방법이 함께 보입니다.
- **터미널**: 같은 일을 하는 스크립트입니다.

  ```bash
  "/Library/Application Support/VirtioVGA/metal-ws.sh" status
  sudo "/Library/Application Support/VirtioVGA/metal-ws.sh" on
  sudo "/Library/Application Support/VirtioVGA/metal-ws.sh" off
  ```

  `on`·`off`는 boot-args에서 `vvideo_metal_ws=1`과 `amfi_get_out_of_my_way=1`만 넣거나 빼고, 고치기 전에 `config.plist`를 백업합니다. `on`은 사전 조건이 맞지 않으면 이유를 말하고 멈춥니다.

### 8.2 문제가 생기면 (M7로 되돌리기)

1. **로그인할 수 있으면**: 설정 패널에서 끄고 재부팅합니다.
2. **로그인할 수 없거나 화면이 나오지 않으면**: 호스트(Linux)에서 저장소의 복구 스크립트를 실행합니다. SSH로 VM에 접속해 켬 조건을 끄고 재부팅합니다. VM의 원격 로그인(시스템 설정 > 일반 > 공유 > 원격 로그인)이 켜져 있어야 하고, 암호는 실행할 때 입력합니다.

   ```bash
   scripts/host/vv-recover-m7.sh <사용자>@<VM 주소>
   ```

   `--dry-run`은 상태만 보고, `--no-reboot`은 재부팅하지 않습니다. 접속이 안 되면 스크립트가 다른 방법을 안내합니다.
3. **SSH도 되지 않으면**: 켜기 전에 만들어 둔 호스트의 VM 디스크 사본으로 되돌립니다. 켜기 전에 사본을 만들어 두세요.

### 8.3 시험 결과 요약 (M9, 2026-12-08 overlay, release 번들)

| 인수 기준 | 결과 | 근거 |
| --------- | ---- | ---- |
| AC-19 켬 조건 동작 | 로그인, 모드 전환 100회, 잠자기 3회에서 패닉·WindowServer 충돌 없음, 명령 버퍼 오류 0 | MA-96 |
| AC-20 투명 효과 | 달성할 수 없음(NFR-020 안에서 화면 출력 경로를 구현할 길이 없음). P33에서 다시 판정해도 같아 한계로 확정 | METAL-DESIGN §10.6·§10.9 |
| AC-21 끄면 M7 | AC-14~18이 v0.10.0과 같음 | MA-98 |
| AC-22 오류·reset 복구 | 다른 앱의 장치 손실은 영향 없음, 장치 reset 때 패닉 없이 WindowServer가 다시 시작해 로그인 창으로 돌아옴 | MA-97 |
