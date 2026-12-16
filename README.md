# OSX-VirtioMETAL

[English](README.en.md) | 한국어

OSX-KVM(QEMU/KVM)에서 실행되는 macOS 게스트에 **QEMU `virtio-vga-gl`(Venus)을 통해 Metal 장치를 제공**하려는 프로젝트입니다. [VirtioVGA](https://github.com/good-ghost/OSX-VirtioVGA) 0.9.3(virtio-gpu 2D 프레임버퍼 드라이버와 게스트 Vulkan)을 기반으로 합니다.

> **상태: 시험 단계(2026-12-16, 0.16.2).** macOS 13·14·15·26(빌드별 차이는 [docs/INSTALL.md](docs/INSTALL.md#지원-macos-빌드))의 시험용 VM(SIP 0x203)에서 허용한 프로세스가 Metal compute 커널과 기본 렌더를 실행합니다. WindowServer가 이 Metal 장치로 화면을 합성하는 기능은 **기본 꺼짐인 시험 기능**으로, 시스템 설정의 VirtioVGA 패널에서 켜고 끕니다(투명 효과는 나오지 않고, 켜면 AMFI가 꺼짐). `vvideo_metal`을 켜지 않으면 VirtioVGA 0.9.3과 같이 동작합니다. 켜는 법과 한계는 [docs/METAL.md](docs/METAL.md)를 봅니다.

## 목표와 단계

| 단계 | 내용 | 상태 |
| ---- | ---- | ---- |
| 기반 | 2D 프레임버퍼, 해상도·VRAM, 게스트 Vulkan(Venus, 기본 꺼짐) | VirtioVGA 0.9.3에서 완료 |
| P9 → M6 | Metal 장치 탐색·번들 로드 조건·커널 인터페이스·AIR 형식 조사, 설계, 계속 여부 결정 | 완료(2026-12-04): 조건부 계속 |
| P10~P13 → M7 | 허용한 프로세스에서 Metal 장치, 버퍼, 명령 큐, compute 커널 실행 (AIR→SPIR-V 변환기 포함) | 완료(2026-12-05, `v0.10.0`): AC-14~18 통과, 바이너리 릴리스 없음 |
| P14~P24 → M8·M9 | WindowServer 합성: 렌더 파이프라인, 텍스처, IOSurface, 셰이더 변환 확장, 안정성 시험 | 완료(2026-12-08): M9 부분 달성(AC-19·21·22 통과, AC-20 투명 효과는 달성 불가). 기본 꺼짐인 시험 기능 |
| P25 → `v0.11.0` | 설정 패널, 호스트 복구 스크립트, 창 크기 에이전트 표시 이름, 라이선스 고지, 릴리즈 | 완료(2026-12-08, `v0.11.0`): 바이너리 릴리스 없음 |
| P26 → `v0.12.0` | 부팅 중 빨간 사각형 제거(첫 화면을 검게 엶), 성능 측정과 개선(버퍼 메모리 재사용, 바뀌지 않은 IOSurface 올리기 건너뛰기), 셰이더 기능 조사, 배포 묶음 | 완료(2026-12-10, `v0.12.0`): 모드 전환 GPU 평균 26.6 → 1.6 ms, 바이너리 릴리스 없음 |
| P27 → `v0.13.0` | 원자 연산·SIMD 그룹 함수(SIMD 폭 32), Finder로 연 앱의 Metal 허용 목록(`metal-apps.sh`), 깊이 텍스처·기울기 표본·8/16비트 쓰기, 드라이버를 끈 부팅의 도구, 부팅 중 깜박임을 로그인 직전으로 옮김, 새 macOS 빌드 조사 | 완료(2026-12-11, `v0.13.0`): 바이너리 릴리스 없음. macOS 13·14·26 지원은 다음 Phase(P28) |
| P28 → `v0.14.0` | macOS 13.7.8·14.8.9·26.7.3 지원(13·14는 폴링 인터럽트, AIR v28·13·14 셰이더 형식), 지원 빌드 목록과 켬 조건 허용 빌드(15.8.3만), 부팅 화면 유지 결함 수정, SIP가 켜진 새 VM의 pkg 설치, 켬 조건 모드 전환의 명령 버퍼 미제출 개선 | 완료(2026-12-12, `v0.14.0`): 바이너리 릴리스 없음 |
| P29 → `v0.15.0` | WindowServer 합성 허용 빌드에 13.7.8·14.8.9 추가, 합성을 켰을 때의 메모리 매핑 실패와 화면 멈춤 해결, 허용 앱 호환성(나누어떨어지지 않는 격자, reflection, 공유 이벤트, 배열·큐브 텍스처, MPSGraph, API 검증 레이어), HiDPI와 1:1 해상도를 함께 보이는 `display-modes.sh`, 새 macOS 빌드 점검 스크립트 | 완료(2026-12-14, `v0.15.0`): 바이너리 릴리스 없음. 26.7.3은 합성을 켜면 WindowServer가 충돌해 허용하지 않음 |
| P30 → `v0.16.0` | 앱 Metal 기능 확대(BC 압축 텍스처, 큐브 배열, texture buffer, 깊이 clamp, 선 채우기, MSAA, 가림 질의, 병렬 렌더 인코더, argument buffer Tier 1), 13·14의 완료 지연 단축(약 15 → 9 ms), 종료·재시작 멈춤의 원인 구성(`VirtualSMC`와 `isa-applesmc`를 함께 씀) 안내, 설정 패널 배치 수정, 15.8.4·26.7.4 지원 | 완료(2026-12-15, `v0.16.0`): 바이너리 릴리스 없음. 26.7.4도 합성을 켜면 WindowServer가 충돌해 허용하지 않음 |
| P31 → `v0.16.1` | macOS 26 WindowServer 합성 충돌 조사(로그인 세션이 시작될 때 메뉴 막대 항목이 붙으면서 Core Animation 임시 표면 관리에서 충돌, 드라이버 쪽 대응으로는 막지 못함), `opencore-setup.sh`가 시험용 VM의 SIP 0x203을 낮추지 않게 수정 | 완료(2026-12-16, `v0.16.1`): 바이너리 릴리스 없음. 26은 계속 합성을 허용하지 않음 |
| P32 → `v0.16.2` | 앱 Metal 기능 추가(타임스탬프 카운터, 간접 명령 버퍼, compute 함수 테이블, ASTC LDR·3D BC·`Depth24Unorm_Stencil8`, 뷰포트 여러 개, 층마다 그리기, 테셀레이션) | 완료(2026-12-16, `v0.16.2`): 바이너리 릴리스 없음 |
| P33 | 투명 효과(Dock 흐림, 메뉴 막대) 재검토: SDK·공개 심볼·Info.plist에서 새 근거를 찾고 관찰 실험 | 판정 완료(2026-12-17): 새 근거로도 NFR-020 안에서 구현할 길이 없어 알려진 한계로 확정. 바이너리 분석이 필요한 경로는 별도 프로젝트 후보 |

구조는 세 부분입니다. 커널(kext)이 Metal용 `IOAccelerator` 서비스를 공개하고, 사용자 공간 Metal 번들이 Metal API를 Venus Vulkan 위에 구현하며, 변환기가 Metal 셰이더(AIR/metallib)를 SPIR-V로 바꿉니다. Metal 기능은 boot-arg `vvideo_metal=1`일 때만 켜집니다(기본 꺼짐).

## 원칙

- **라이선스 MIT.** Apple 비공개 인터페이스는 공개 심볼, `Info.plist`, SDK 헤더, 실행 중 관찰만 근거로 독자 분석하고 근거를 `docs/METAL-ANALYSIS.md`에 남깁니다. 디컴파일한 코드를 옮기지 않습니다. Venera·NullMoth 코드와 헤더는 보지 않고 쓰지 않습니다(REQUIREMENT NFR-017, NFR-020).
- 외부 라이브러리는 MIT와 함께 배포할 수 있는 라이선스만 씁니다(NFR-021).
- Metal 시험은 버리는 qcow2 overlay에서만 합니다.

## 대상 환경

- macOS 13.7.8 `22H730`, 14.8.9 `23J631`, 15.8.3 `24H241`, 15.8.4 `24H326`, 26.7.3 `25G342`, 26.7.4 `25G429`(x86_64, 0.14.0부터. 15.8.4와 26.7.4는 0.16.0부터. 빌드별 차이는 [INSTALL](docs/INSTALL.md#지원-macos-빌드)), OpenCore, SIP `csr-active-config` 0x201(Metal 번들을 설치하는 시험용 VM은 0x203)
- QEMU 10.0.13, virglrenderer 1.1.0, `-device virtio-vga-gl,venus=on,blob=on,hostmem=256M`, GTK 디스플레이(`gl=on`)
- 호스트 VM 구성 예시: [docs/OSX-KVM/](docs/OSX-KVM/)

## 빌드

```bash
scripts/build.sh
```

```bash
scripts/test.sh
```

게스트 Vulkan(Mesa) 빌드는 [docs/VULKAN.md](docs/VULKAN.md)를 따릅니다. Metal 번들은 `scripts/build-bundle.sh release`로 만들고, 먼저 Mesa와 LLVM이 있어야 합니다([docs/INSTALL.md](docs/INSTALL.md) §10.1). Xcode(명령줄 도구, macOS SDK)가 필요합니다.

## 문서

| 문서 | 내용 |
| ---- | ---- |
| [docs/METAL.md](docs/METAL.md) | Metal 사용 안내: 되는 것, 켜는 법, 한계, 진단, 롤백 |
| [docs/REQUIREMENT.md](docs/REQUIREMENT.md) | 요구사항 v4.33 (Metal: §2.7, §5.10) |
| [docs/METAL-DESIGN.md](docs/METAL-DESIGN.md) | Metal 드라이버 설계(K2 기본, M6 결정) |
| [docs/PROJECT-PLAN.md](docs/PROJECT-PLAN.md) | 프로젝트 계획과 진행 상태 (P0~P8 VirtioVGA 기록, P9~P33 Metal) |
| [docs/VENUS-DESIGN.md](docs/VENUS-DESIGN.md) | Venus 전송 설계 |
| [docs/VULKAN.md](docs/VULKAN.md) | 게스트 Vulkan 사용법과 한계 |
| [docs/INSTALL.md](docs/INSTALL.md) | 개발용 설치·교체, 설정, 롤백 |
| [docs/NEW-VM-INSTALL.md](docs/NEW-VM-INSTALL.md) | 새 VM에 VirtioVGA pkg로 설치하기 |
| [docs/DEBUGGING.md](docs/DEBUGGING.md) | 상태 조회, 로그, 패닉 분석 |
| [docs/MACOS-PATCH.md](docs/MACOS-PATCH.md) | macOS 게스트 설정 기록 |

`docs/` 바로 아래 문서에는 영어판(`*.en.md`)이 같은 폴더에 있습니다. `docs/phases/`, `docs/work-items/`는 한국어만 둡니다.

공개 저장소에는 Apple 비공개 인터페이스 분석 기록(`docs/METAL-ANALYSIS.md`), 단계별 결정 자료(`docs/work-items/`), Phase 세부 계획(`docs/phases/`)을 넣지 않았습니다. 다른 문서의 `MA-`(분석 기록 항목)·결정 자료·Phase 계획 언급은 공개하지 않은 기록을 가리킵니다.

## 디렉터리

| 경로                | 용도                                                         |
| ------------------- | ------------------------------------------------------------ |
| `kext/`             | 본 드라이버 소스. `kext/include/vv/`는 커널에 의존하지 않는 로직(단위 테스트 대상) |
| `bundle/`           | Metal 번들 `VirtioMetal.bundle` 소스(Metal API를 Venus Vulkan 위에 구현) |
| `converter/`        | 셰이더 변환기 `libvvair2spv`(AIR→SPIR-V), LLVM 빌드 스크립트, 단위 시험 |
| `kext-helper/`      | IONDRV 차단 보조 kext (OpenCore 주입)                        |
| `mesa/`             | 게스트 Vulkan(Mesa Venus) 백엔드, 패치, 빌드·시험 스크립트    |
| `tools/`            | 사용자 공간 도구 (`vvstat`, `vvrender`, `vvresize`)           |
| `packaging/`        | 설치 패키지 빌드, OpenCore 설정·제거 스크립트, WindowServer 합성 전환 스크립트 |
| `prefpane/`         | 설정 패널 `VirtioVGA.prefPane`(시스템 설정)                   |
| `scripts/`          | 빌드, 시험, 측정, 환경 수집, 패닉 요약, 호스트 복구 스크립트(`scripts/host/`) |
| `tests/`            | 단위 테스트 (`scripts/test.sh`), Metal 실기 시험(`tests/metal/`) |
| `docs/`             | 요구사항, 계획, 설계, 설치·디버깅 문서                       |


## 사용 전에 알아 둘 것

- **시험 단계의 소프트웨어입니다.** 커널 드라이버와 Metal 번들은 VM의 화면과 부팅에 영향을 줍니다. 시험용 VM에서 쓰고, 설치·설정을 바꾸기 전에 호스트에서 VM 디스크 사본을 만들어 두세요([docs/INSTALL.md](docs/INSTALL.md) §7).
- **보안 설정을 낮춥니다.** Metal 번들 설치에는 SIP 0x203(파일 시스템 보호 해제)이 필요하고, WindowServer 합성(시험 기능)을 켜면 AMFI(시스템 전체 코드 서명 검사)가 꺼집니다. 기본값은 둘 다 쓰지 않는 상태입니다([docs/METAL.md](docs/METAL.md) §8).
- **서명하지 않은 바이너리입니다.** kext, 번들, 설정 패널, 에이전트는 Apple 개발자 서명·공증이 없습니다.
- **비공개 인터페이스를 씁니다.** Metal 드라이버는 상호 운용을 위해 macOS의 공개되지 않은 인터페이스를 씁니다. 분석 근거는 공개 심볼, SDK 헤더, 실행 중 관찰, Objective-C 런타임 메타데이터로 한정했고 디스어셈블한 코드는 쓰지 않았습니다(REQUIREMENT NFR-020, docs/METAL-ANALYSIS.md). Metal 장치는 확인한 macOS 빌드([INSTALL](docs/INSTALL.md#지원-macos-빌드))에서만 만들고, 다른 빌드에서는 만들지 않습니다.
- MIT 라이선스에 따라 **보증 없이** 제공됩니다. 사용에 따른 책임은 사용자에게 있습니다.
- 보안 문제는 공개 이슈가 아니라 [SECURITY.md](SECURITY.md)의 방법으로 알려 주세요.

## 관련 프로젝트

[VirtioVGA](https://github.com/good-ghost/OSX-VirtioVGA)는 이 프로젝트의 바탕이 된 virtio-gpu **2D 프레임버퍼 드라이버**입니다(Metal 없음). 이 프로젝트에서 만든 2D 개선(부팅 화면, macOS 13·14·26 지원, 설정 패널, 창 크기 에이전트 이름)을 VirtioVGA 0.9.4로 옮겼고, VirtioVGA는 설치 패키지(바이너리)를 GitHub 릴리스로 배포합니다. 두 프로젝트는 같은 kext 이름(`VirtioVGA.kext`)을 쓰므로 한 VM에는 하나만 설치합니다. Metal이 필요 없으면 VirtioVGA를 쓰세요.

## 상표

Apple, macOS, Metal, Mac은 미국과 다른 나라에서 등록된 Apple Inc.의 상표입니다. Vulkan과 SPIR-V는 Khronos Group Inc.의 (등록) 상표입니다. 이 프로젝트는 Apple Inc. 또는 Khronos Group과 관계가 없고, 그들이 승인하거나 후원하지 않습니다. 상표는 호환 대상을 가리키는 데에만 씁니다.

## 라이선스

MIT — [LICENSE](LICENSE)

빌드 결과물에는 Mesa(Venus Vulkan 드라이버)와 LLVM이 들어가며, 그 저작권 표기와 라이선스 전문을 배포물에 함께 넣습니다. 구성 요소와 고지 위치는 [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)에 있습니다. 설치한 뒤에는 시스템 설정 > VirtioVGA > **라이선스…**에서도 볼 수 있습니다.
