# OSX-VirtioMETAL 프로젝트 계획 (VirtioVGA 기반)

[English](PROJECT-PLAN.en.md) | 한국어

| 항목      | 내용                                              |
| --------- | ------------------------------------------------- |
| 기준 문서 | [REQUIREMENT.md](REQUIREMENT.md) v3.1 (2026-12-05) |
| 작성일    | 2026-11-23                                        |

## 1. 개요

OSX-KVM 게스트(macOS 15.8.3, x86_64)에서 QEMU `virtio-vga`(`1af4:1050`)를 구동하는 2D 프레임버퍼 kext를 만듭니다. 현재는 범용 `IONDRVFramebuffer`가 1280×800 한 모드만 쓰고 VRAM을 "3 MB"로 보고합니다. 이 드라이버로 해상도 선택(최대 2560×1600, HiDPI 포함)과 VRAM 표시(128 MiB)를 해결합니다.

Venus/Vulkan은 선택 기능으로 P7·P8에서 진행했습니다 (REQUIREMENT v1.5 §5.9, [설계](VENUS-DESIGN.md)).

**v2.0(2026-12-04)부터 이 저장소는 OSX-VirtioMETAL입니다.** P0~P8은 VirtioVGA 0.9.3까지의 기록입니다. P9~P13은 Venus 위에 Metal 드라이버를 만드는 단계이며 첫 목표(M7)는 허용한 프로세스에서 Metal 장치와 compute를 쓰는 것입니다. WindowServer 합성(Sequoia 배경, 투명 효과)은 M7 뒤에 따로 계획합니다 (REQUIREMENT v2.0 §2.7, §5.10, Q-12). (v3.1, 2026-12-05) M7은 v0.10.0으로 끝났고, M8의 목표는 WindowServer 합성입니다. P14에서 WindowServer가 장치를 쓰는 경로를 조사·설계하고 사용자가 계속 여부를 정합니다(M8). 합성 구현 Phase(P15~)는 그 결정으로 계획합니다.

## 2. 일정

마감이나 전체 기간 제약은 주어지지 않았습니다. 1인 개발 기준 Man-day 추정치만 적습니다. 커널 디버깅 비중이 커서 실제 소요는 늘어날 수 있습니다.

| Phase | 이름                 | WI 수 | Man-day | 누계  | 마일스톤                                   |
| ----- | -------------------- | ----- | ------- | ----- | ------------------------------------------ |
| P0    | 개발 환경            | 8     | 8.0     | 8.0   |                                            |
| P1    | virtio 전송 계층     | 7     | 10.0    | 18.0  |                                            |
| P2    | 2D 단일 모드 출력    | 10    | 12.5    | 30.5  | **M1**: 드라이버가 virtio-gpu로 화면을 출력 |
| P3    | 모드와 VRAM          | 9     | 11.5    | 42.0  | **M2**: 해상도 선택 + VRAM 표시 (핵심 목표) |
| P4    | 커서·전원·최적화     | 5     | 7.0     | 49.0  |                                            |
| P5    | 안정화와 문서        | 10    | 9.5     | 58.5  | **M3**: 안정 버전 (AC-01~09 통과)          |
| P6    | 확장 (선택, Could)   | 2     | 4.5     | 63.0  |                                            |
| P7    | Venus 커널 전송 (선택) | 10  | 19.0    | 82.0  | **M4**: 커널 전송 완료 (AC-10~12)          |
| P8    | 게스트 Vulkan (선택) | 4     | 13.0    | 95.0  | **M5**: 게스트 Vulkan (AC-13)              |
| P9    | Metal 조사와 설계 | 6 | 13.0 | 108.0 | **M6**: Metal 설계 승인·계속 결정 — 조건부 계속(2026-12-04) |
| P10   | 커널 Metal 지원 | 4 | 9.5 | 117.5 | 완료(2026-12-04) |
| P11   | Metal 번들 기초 | 11 | 23.0 | 140.5 | 완료(2026-12-04) |
| P12   | AIR→SPIR-V 변환기 | 8 | 19.5 | 160.0 | 완료(2026-12-04) |
| P13   | Metal compute 통합 시험 | 5 | 9.5 | 169.5 | **M7**: Metal 장치 + compute (AC-14~18) — 완료(2026-12-05, `v0.10.0`) |
| P14   | WindowServer 조사와 설계 | 10 | 30.5 | 200.0 | **M8**: WindowServer 합성 설계와 계속 결정 — 완료(2026-12-05, "A' 단계로 계속") |
| P15   | WindowServer 합성 1단계: 첫 프레임 | 7 | 29.0 | 229.0 | **M9a**: 첫 프레임과 화면 출력 경로를 보고 다음 단계 결정 — 완료(2026-12-06, 결정 B: 변환기 보강 후 재시험) |
| P16   | WindowServer 합성 2단계: 변환기 보강과 재시험 | 4 | 10.5 | 239.5 | **M9b**: 재시험 결과를 보고 다음 단계 결정 — 완료(2026-12-06, 결정 B: 함수 호출 보강 후 재시험) |
| P17   | WindowServer 합성 3단계: 변환기 함수 호출과 재시험 | 4 | 8.0 | 247.5 | **M9c**: 재시험 결과를 보고 다음 단계 결정 — 완료(2026-12-06, 결정 B: 변환 감시 수정 후 재시험) |
| P18   | WindowServer 합성 4단계: 변환 감시와 재시험 | 3 | 2.5 | 250.0 | **M9d**: 재시험·화면 관찰 결과를 보고 다음 단계 결정 — 완료(2026-12-06, 첫 화면 표시, 결정 B: 두 결함 수정·잔상 조사) |
| P19   | WindowServer 합성 5단계: 결함 수정과 잔상 조사 | 4 | 4.5 | 254.5 | **M9e**: 결함 수정 뒤 재시험·잔상 조사 결과를 보고 다음 단계 결정 — 완료(2026-12-07, Dock 표시·낡은 올리기 재현, 결정 B: 낡은 올리기·NoCopy 수정 후 재판단) |
| P20   | WindowServer 합성 6단계: 낡은 IOSurface 올리기와 NoCopy 버퍼 | 7 | 8.5 | 263.0 | **M9f**: 두 원인 수정 뒤 재시험 결과를 보고 다음 단계 결정 — 완료(2026-12-07, 데스크톱 유지, 결정 B: 렌더 상태 기록·재현으로 좁힌 뒤 수정) |
| P21   | WindowServer 합성 7단계: 렌더 결과 결함 | 5 | 6.5 | 269.5 | **M9g**: 기록·재현으로 고친 뒤 재시험 결과를 보고 다음 단계 결정 — 완료(2026-12-07, 글자 검은 상자·로그인 깨짐 해결, 결정 B: 재질 경로 재현·수정) |
| P22   | WindowServer 합성 8단계: 재질 경로 | 5 | 6 | 275.5 | **M9h**: 재질 경로를 고친 뒤 재시험 결과를 보고 다음 단계 결정 — 완료(2026-12-08, 번들 오류 0, 재질 결함은 화면 출력 경로 후보, 결정 B: 화면 출력 경로 조사) |
| P23   | WindowServer 합성 9단계: 화면 출력 경로 조사 | 6 | 4 | 279.5 | **M9i**: 화면 출력 경로 조사 결과로 구현 범위·공수를 정하고, 안정성 맛보기와 함께 다음 단계 결정 — 완료(2026-12-08, 화면 출력 경로는 NFR-020 안에서 구현할 길 없음, 정렬 응답으로 모달 내용 해결, 결정 A: 지금 상태로 M9 마무리) |
| P24   | WindowServer 합성 마무리: 안정성·결함 정리 | 6 | 5 | 284.5 | **M9**: 지금 상태의 WindowServer 합성을 AC-19·21·22로 판정하고 배포·실사용(Q-06·Q-27)과 다음 단계 결정 — 완료(2026-12-08, AC-19·21·22 통과, M9 부분 달성, 결정: v0.11.0·M7 기본·설정 패널과 복구 스크립트) |
| P25   | 마무리: 설정 패널·복구 스크립트·릴리즈 | 7 | 6.5 | 291.0 | **v0.11.0**: 설정 패널·복구 스크립트·에이전트 표시 이름을 넣고 `main` 병합과 `v0.11.0` — 완료(2026-12-08, `v0.11.0`, 라이선스 고지 포함, 소스 공개·GitHub 릴리스) |
| P26   | 보류 항목 정리: 부트 로고·성능·셰이더·바이너리 배포 | 13 | 17.0 | 308.0 | **v0.12.0**: 부트 로고 수정, 성능 측정·개선, 쓰이는 셰이더 기능 보강, 배포 묶음(첨부는 사용자 결정)을 넣고 `main` 병합과 `v0.12.0`. WI-26.007·008 취소(4 man-day, 사용자 결정 2026-12-09) — 완료(2026-12-10, `v0.12.0`, 모드 전환 GPU 평균 26.6 → 1.6 ms, 바이너리 릴리스 없음, 소스 공개·GitHub 릴리스) |
| P27   | compute 실용화·도구 다듬기·셰이더 재개·새 macOS 빌드 조사 | 12 | 17.0 | 325.0 | **v0.13.0**: 원자 연산·SIMD 그룹 함수, Finder로 연 앱 허용, 드라이버를 끈 부팅의 도구, 남은 셰이더 기능, 새 macOS 빌드 조사(지원 확장은 사용자 결정)를 넣고 `main` 병합과 `v0.13.0` WI-27.007 취소(2 man-day, 사용자 결정 2026-12-10) — 완료(2026-12-11, `v0.13.0`, 바이너리 릴리스 없음. 13·14·15·26 지원은 P28) |
| P28   | 지원 빌드 확장과 설치·화면 결함 수정 | 13 | 18.5 | 343.5 | **v0.14.0**: 네 빌드(13·14·15·26) 지원(막히면 Q-31), 부팅 화면 유지·새 VM pkg 설치 결함 수정, 켬 조건 명령 버퍼 미제출 개선, 빌드별 회귀를 넣고 `main` 병합과 `v0.14.0` — 완료(2026-12-12, `v0.14.0`, 바이너리 릴리스 없음) |
| P29   | 켬 조건 확대, 매핑 실패·성능, 허용 앱 호환성, 남은 결함 정리 | 19 | 27.5 | 371.0 | **v0.15.0**: 빌드별 켬 조건 시험으로 13·14·26 합성 허용(Q-32), 켬 조건 매핑 실패·화면 처리 시간(Q-33), 허용 앱 호환성(`supportsFamily:`·reflection·non-uniform threadgroup, Q-34), 1:1 모드 사라짐·13·14 기본 장치·26 S3·새 빌드 추가 스크립트를 넣고 `main` 병합과 `v0.15.0` — 완료(2026-12-14, `v0.15.0`, 바이너리 릴리스 없음) |
| P30   | 앱 Metal 기능 확대, 종료 멈춤, GPU 작업 지연, 설치·유지보수 | 16 | 24.5 | 395.5 | **v0.16.0**: 재시작 멈춤의 빈도와 VM 구성 비교(Q-35), QEMU 11 비교(Q-36)와 완료 지연 줄이기, BC 압축 텍스처·큐브 배열·MSAA·가림 질의·argument buffer(Q-37), 제거·설정 패널 점검, 새 macOS 빌드(Q-38), 배포 판단(Q-39)을 넣고 `main` 병합과 `v0.16.0` — 완료(2026-12-15, `v0.16.0`, 바이너리 릴리스 없음. QEMU 11 비교 WI-30.003은 보류) |
| P31   | 26 WindowServer 합성 허용 | 7 | 9.5 | 405.0 | **v0.16.1**: 26 합성 충돌 조사(조건은 로그인 세션 시작 때 메뉴 막대 요소, 드라이버 쪽 완화 없음), Q-40 C(26 허용하지 않음), `opencore-setup.sh` SIP 0x203 유지 — 완료(2026-12-16, `v0.16.1`, 바이너리 릴리스 없음) |
| P32   | 앱 Metal 기능 추가 | 9 | 15.0 | 420.0 | **v0.16.2**: 허용한 앱의 Metal 기능 추가(타임스탬프 카운터, 간접 명령 버퍼, compute 함수 테이블, ASTC LDR·3D BC·D24S8, 뷰포트 여러 개, 층마다 그리기, 테셀레이션) — 완료(2026-12-17, `v0.16.2`, 바이너리 릴리스 없음) |
| P33   | 투명 효과(Dock 흐림, 메뉴 막대) 재검토 | 5 | 9.0 | 429.0 | 투명 효과 재검토(새 근거 조사·관찰 실험), Q-42 확정(알려진 한계, 바이너리 분석은 OSX-VirtioMETAL2 후보) — 완료(2026-12-17, 코드 변경이 관찰용 시험 비트뿐이라 0.30.0 릴리스 없음) |
| 합계  |                      | 261   | 429.0   |       |                                            |

## 3. 진행 규칙

- WI 하나를 끝내면: 빌드·단위 테스트 통과 → 체크리스트와 상태 표에 `[X]` 표시 → 커밋. 자세한 규칙은 CLAUDE.md.
- kext를 VM에 설치·부팅하는 단계는 매번 사용자 확인을 받습니다. 설치 전 롤백 경로(WI-0.003)를 확인합니다.
- WI ID는 바꾸거나 재사용하지 않습니다. 끼워 넣는 작업은 `WI-2.004b`처럼 파생 ID를 씁니다.
- (v2.0) Apple 비공개 인터페이스에 관한 사실은 확인 방법과 함께 `docs/METAL-ANALYSIS.md`에 먼저 적고 나서 코드와 설계에 씁니다 (NFR-020).
- (v2.0) Metal 시험(kext·번들 설치, 보안 설정 변경)은 overlay에서만 합니다. 원본 VM에는 설치하지 않습니다.

## 4. Phase별 Work Item

### P0. 개발 환경

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-0.001  | 빌드 체계 결정과 빈 kext 빌드                       | 1.5     |
| [X]    | WI-0.002  | OpenCore 주입으로 최소 kext 로드 확인               | 1       |
| [X]    | WI-0.003  | 롤백 절차와 비활성화 boot-arg                       | 1       |
| [X]    | WI-0.004  | KDK·QEMU gdbstub 디버깅과 패닉 로그 수집 절차       | 1.5     |
| [X]    | WI-0.005  | 로깅 매크로와 로그 수준                             | 0.5     |
| [X]    | WI-0.006  | 사용자 공간 단위 테스트 하네스                      | 1       |
| [X]    | WI-0.007  | 환경 수집 스크립트 비교 모드                        | 0.5     |
| [X]    | WI-0.008  | virtio / virtio-gpu 상수·구조체 헤더                | 1       |

- WI-0.001
  - [X] Xcode 26.3에 kext 템플릿이 있는지 확인한 결과를 기록했습니다
  - [X] `scripts/build.sh` 한 번으로 `build/VirtioVGA.kext`가 만들어집니다 (종료 코드 0)
  - [X] `Info.plist`의 `OSBundleLibraries`에 IOGraphicsFamily·IOPCIFamily 의존성이 있습니다
  - [X] `kmutil libraries -p build/VirtioVGA.kext` 검사가 오류 없이 끝납니다
  - [X] CLAUDE.md의 빌드 명령 절이 채워졌습니다
- WI-0.002
  - [X] 매칭 없이 로그만 남기는 최소 kext를 OC `Kernel > Add`로 주입하는 config.plist 항목을 문서화했습니다
  - [X] 재부팅 후 `kmutil showloaded`에 이 kext가 보입니다
  - [X] 부팅 로그에 시작 로그 한 줄이 남습니다 — 통합 로그 대신 IORegistry `VVLog`로 확인 (WI-0.005 결정)
  - [X] SIP 상태가 변경 전과 같습니다 (`csrutil status`)
- WI-0.003
  - [X] `docs/INSTALL.md`에 OC 항목 비활성화(`Enabled=false`)와 호스트 스냅샷 복원 절차가 있습니다
  - [X] boot-arg `-vvideooff`가 있으면 `probe()`가 `nullptr`를 돌려줍니다
  - [X] boot-arg를 넣고 부팅해 `IONDRVFramebuffer`가 유지되는 것을 확인했습니다
- WI-0.004
  - [X] 24H241용 KDK(또는 가장 가까운 빌드) 설치 결과를 기록했습니다 (정확히 24H241, UUID 일치)
  - [X] QEMU gdbstub에 lldb로 붙어 kext 심볼에 중단점을 거는 절차를 `docs/DEBUGGING.md`에 적었습니다 — 연결·kext 심볼·메모리 읽기 확인, 중단점 적중은 실행 경로가 생기는 P1에서 확인. 커널 심볼은 lldb 19 충돌로 불가
  - [X] 패닉 보고서 위치와 수집 명령을 적었습니다 (`scripts/panic-summary.py`, dSYM UUID 보관)
- WI-0.005
  - [X] 오류/정보/디버그 세 수준의 로그 매크로가 있습니다
  - [X] boot-arg 또는 Info.plist 값으로 수준을 바꿀 수 있고, 바뀐 것을 로그로 확인했습니다
- WI-0.006
  - [X] `tests/`에서 `scripts/test.sh`로 커널 비의존 코드를 사용자 공간에서 빌드·실행합니다
  - [X] 예시 테스트 1개가 통과하고, 일부러 실패시키면 종료 코드가 0이 아닙니다
- WI-0.007
  - [X] `collect-env.sh`가 이 드라이버의 IORegistry 속성을 함께 수집합니다
  - [X] 두 수집 결과를 비교하는 방법(스크립트 또는 절차)이 있습니다
- WI-0.008
  - [X] virtio 공통·PCI capability·split virtqueue·virtio-gpu 명령/응답 구조체가 헤더에 있습니다
  - [X] 각 상수에 사양 절 번호 주석이 있습니다
  - [X] 구조체 크기를 `static_assert`로 검증하고 단위 테스트가 통과합니다

### P1. virtio 전송 계층

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-1.001  | AppleVirtIOPCITransport 공존 조사                   | 1.5     |
| [X]    | WI-1.002  | PCI capability 파싱과 BAR 매핑                      | 1.5     |
| [X]    | WI-1.003  | 장치 초기화와 feature 협상                          | 1       |
| [X]    | WI-1.004  | split virtqueue                                     | 2       |
| [X]    | WI-1.005  | MSI-X·INTx 인터럽트와 폴링 모드                     | 2       |
| [X]    | WI-1.006  | 장치 reset 처리와 전송 클래스 분리                  | 1       |
| [X]    | WI-1.007  | 전송 계층 통합 확인 (GET_DISPLAY_INFO 왕복)         | 1       |

- WI-1.001
  - [X] Apple 전송 드라이버가 장치 상태 레지스터를 건드리는지(초기화·reset 여부) 조사한 결과를 남겼습니다 (status=ACK만, 큐·MSI-X·feature 미설정)
  - [X] 공존 방법(그대로 둠 / 매칭 조정 / 우선 점유) 중 하나를 근거와 함께 정했습니다 — A(공존). 점수로 밀어내기는 로드 시점 때문에 실패(실측). 대안 C(kext 분리) 기록
  - [X] 결정이 REQ-003에 맞는지 확인했습니다 — 세 서비스 동시 부착 상태로 부팅·화면 정상. 우리 초기화 후 상태 유지는 WI-1.003에서 확인
- WI-1.002
  - [X] vendor capability(`cfg_type` 1~5)를 모두 찾아 BAR·오프셋·길이를 로그로 남깁니다 (`VVVirtioCaps`, `VVLog`)
  - [X] 범위가 BAR 크기를 넘는 capability를 거절하는 단위 테스트가 통과합니다 (`VirtioPciLayoutTests`, `PciCapWalkTests`)
  - [X] 실제 장치에서 찾은 값을 실측표에 기록했습니다 (WI-1.001 실측과 0.0.9 전송 계층 결과 일치)
- WI-1.003
  - [X] reset → ACKNOWLEDGE → DRIVER → feature → FEATURES_OK 재확인 → DRIVER_OK 순서로 진행합니다 — FEATURES_OK(status 0x0B)까지 실기 확인. DRIVER_OK는 §3.1.1대로 큐 설정 뒤(WI-1.004)에 씁니다
  - [X] `VIRTIO_F_VERSION_1`이 없으면 실패합니다 — 단위 테스트로 확인 (실제 장치는 VERSION_1을 제공하므로 실기로는 시험 불가)
  - [X] 3D/blob feature(`VIRGL`, `RESOURCE_BLOB`, `CONTEXT_INIT`)를 협상하지 않습니다 — 금지 목록과 static_assert, 단위 테스트
  - [X] 장치가 제공한 feature와 협상한 feature를 로그와 IORegistry에 남깁니다 (`VVDeviceFeatures`, `VVDriverFeatures`)
- WI-1.004
  - [X] 디스크립터 테이블·avail·used 링을 DMA 가능한 메모리로 할당하고 주소를 장치에 설정합니다 (`VVDmaBuffer` 물리 연속 1세그먼트, `setupQueue`, 두 큐 enabled=1)
  - [X] 인덱스 wrap-around를 포함한 링 로직 단위 테스트가 통과합니다 (`SplitRingTests`, 70000회 왕복)
  - [X] 큐 크기를 장치가 알려 준 값 이하로 정합니다 (`chooseQueueSize`, 장치 최대 1024 → controlq 64, cursorq 16)
- WI-1.005
  - [X] MSI-X 벡터 3개(config, controlq, cursorq)를 배정하고 인터럽트를 받습니다 — macOS가 이 장치에 MSI-X 소스를 1개만 주어 벡터 0 공유로 구현. WI-1.007 첫 명령의 완료를 MSI-X 인터럽트로 받음(interrupts=1, completions=1)
  - [X] MSI-X를 끄는 디버그 옵션에서 INTx + ISR로 동작합니다 — **이 장치에서는 시험 불가**: 레거시 인터럽트 소스가 없습니다(IOPCIMessagedInterruptController만). 코드는 있고, `vvideo_irq=1`이면 Poll로 내려갑니다
  - [X] 폴링 모드 디버그 옵션에서 인터럽트 없이 동작합니다 — `vvideo_irq=2`에서 GET_DISPLAY_INFO 왕복 성공(interrupts=0, completions=1)
- WI-1.006
  - [X] `DEVICE_NEEDS_RESET`을 감지하면 reset 후 재초기화 경로를 탑니다 (폴링 모드에서 강제로 시험) — 같은 복구 경로를 boot-arg `vvideo_test_reset=1`의 외부 reset 흉내(Lost)로 실기 확인. NEEDS_RESET 비트 판정은 단위 테스트 (QEMU에서 이 비트를 일으킬 방법이 없습니다)
  - [X] 전송 계층이 GPU 코드와 분리된 클래스로 있습니다 (`VirtioPciTransport`, `VirtioQueue`, `VVDmaBuffer` / GPU는 `VirtioGpuDevice`)
- WI-1.007
  - [X] `GET_DISPLAY_INFO` 요청과 응답이 한 번 왕복하고 scanout 0의 1280×800이 로그에 남습니다 (MSI-X, Poll 두 방식)
  - [X] kext를 실은 채 부팅해도 화면은 여전히 `IONDRVFramebuffer`로 정상입니다 (매칭은 아직 하지 않음) — 명령을 받은 뒤에도 QEMU는 VGA 출력 유지

### P2. 2D 단일 모드 출력

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-2.001  | GPU 명령 계층 (직렬화·타임아웃·응답 검사)           | 1.5     |
| [X]    | WI-2.002  | display info 조회                                   | 0.5     |
| [X]    | WI-2.003  | 프레임버퍼 메모리 풀과 backing                      | 1.5     |
| [X]    | WI-2.004  | 2D resource 생명주기와 픽셀 형식                    | 1.5     |
| [X]    | WI-2.005  | IOFramebuffer 하위 클래스 (고정 모드)               | 2.5     |
| [X]    | WI-2.006  | 부트 프레임버퍼 대체 (매칭·probe score)             | 1.5     |
| [X]    | WI-2.007  | 주기 flush 타이머                                   | 1       |
| [X]    | WI-2.008  | 실패 경로와 자원 해제                               | 1       |
| [X]    | WI-2.009  | 부트 화면 이어받기                                  | 1       |
| [X]    | WI-2.010  | virtio-vga-gl 호환 시험                             | 0.5     |

- WI-2.001
  - [X] 명령 제출이 한 번에 하나씩 직렬화됩니다 (IOCommandGate + 진행 중 명령 1개, 워크루프 스레드 호출은 거절)
  - [X] 응답 대기 타임아웃이 상수로 정의되어 있고, 타임아웃 시 오류를 돌려줍니다 (`kCommandTimeoutMs`=1000, kIOReturnTimeout 후 복구. 실제 장치는 항상 응답해 시간 초과는 실기로 일으키지 못함)
  - [X] `RESP_ERR_*`이면 명령 이름·인자를 로그로 남깁니다 (실기: `RESOURCE_UNREF arg=0xfffffff0 -> ERR_INVALID_RESOURCE_ID`)
- WI-2.002
  - [X] scanout별 활성 여부와 선호 크기를 읽고 `num_scanouts` 상한(16)을 검사합니다 (선호 크기가 0·꺼짐·2560×1600 초과면 1280×800 대체, `VVPreferredMode`)
- WI-2.003
  - [X] 128 MiB 상한의 메모리 풀에서 모드 크기만큼 할당합니다 (`VVFramebuffer` 1280×800 4,096,000바이트)
  - [X] `getApertureRange()`에 쓸 수 있는 메모리 형태(물리 연속 여부)를 실측으로 정하고 기록했습니다 (T-01) — 물리 연속 할당, 16 MiB도 부팅 직후 성공, IOMMU 변환 없음
  - [X] `ATTACH_BACKING` 항목 목록을 만들어 보냅니다 — 목록 생성(`vv/MemEntries.hpp`), WI-2.004 시험 패턴에서 전송 성공(항목 1개, 4,096,000바이트)
- WI-2.004
  - [X] create → attach → set_scanout → transfer → flush → detach → unref가 오류 없이 돕니다 (실기: 명령 10개 성공, 시간 초과 0)
  - [X] 색상 패턴(빨강·초록·파랑·흰색)이 바르게 보입니다 (AC-04, 스크린샷) — 사용자가 QEMU 창에서 왼쪽부터 빨강·초록·파랑·흰색으로 확인. 호스트 캡처는 받지 못함
- WI-2.005
  - [X] `IOFramebuffer` 필수 메서드를 구현하고 1280×800 한 모드를 보고합니다
  - [X] `setGammaTable`이 성공을 돌려줍니다, 하드웨어 커서 미지원을 보고합니다
  - [X] WindowServer가 이 프레임버퍼로 데스크톱을 그립니다 (2026-11-24, kext 0.0.23 + NdrvBlocker 0.0.1)
- WI-2.006
  - [X] `ioreg`에서 이 드라이버가 붙고 `IONDRVFramebuffer`는 없습니다 (AC-01)
  - [X] 선택한 probe score와 근거를 기록했습니다 (점수 30000. 단 실제 대체는 점수가 아니라 보조 kext의 AAPL,iokit-ignore-ndrv로 이뤄짐)
- WI-2.007
  - [X] 기본 60 Hz로 transfer + flush가 돕니다, 주기는 설정으로 바뀝니다 (0.0.24: boot-arg `vvideo_flush_ms`, `VVFlushIntervalMs=16`, flush-errors 0)
  - [X] 창 이동·타이핑이 화면에 반영됩니다 (~~녹화~~) — 사용자 육안 확인과 캡처로 판정. **녹화는 취소(사용자 결정 2026-11-25)**. 게스트 `screencapture -V`는 capture error
- WI-2.008
  - [X] 디버그 옵션으로 초기화 각 단계 실패를 주입해도 부팅이 계속되고 `IONDRVFramebuffer`가 남습니다 (AC-06) — 0.0.25: `vvideo_fail=1`(전송 계층)·`2`(장치 초기화)·`3`(프레임버퍼) 모두 IONDRV 복귀, 재차단 없음, 패닉 없음
  - [X] boot-arg `-vvideooff`로 기존 화면으로 부팅됩니다 (AC-05) — 0.0.25: 보조 kext `skipped:-vvideooff`, 본 kext 서비스 0개, IONDRV
- WI-2.009
  - [X] 드라이버가 화면을 넘겨받을 때 Apple 로고·진행 막대가 끊기지 않거나, 끊김이 1회 이내임을 녹화로 확인했습니다 — 2026-11-24 사용자 육안 확인 "검게 끊기지 않음"(virtio-vga-gl 부팅, 녹화 없음). 부트 화면 복사는 virtio-vga에서 `copied`, gl에서는 크기 불일치로 `skipped`
- WI-2.010
  - [X] `-device virtio-vga-gl` + `-display gtk,gl=on`에서 2D 출력이 되는지 시험하고 결과를 기록했습니다 (2026-11-24, kext 0.0.25: VIRGL 제공·미협상, 1600×1000 출력, flush 오류 0)

### P3. 모드와 VRAM

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-3.001  | 모드 테이블 계산                                    | 1       |
| [X]    | WI-3.002  | 모드 전환 (setDisplayMode)                          | 2       |
| [X]    | WI-3.003  | EDID 협상·검증·제공                                 | 2       |
| [X]    | WI-3.004  | 선호 해상도·EDID 모드 병합                          | 1       |
| [X]    | WI-3.005  | 디스플레이 변경 이벤트 처리                         | 1       |
| [X]    | WI-3.006  | HiDPI 모드                                          | 1.5     |
| [X]    | WI-3.007  | 선택 모드 복원                                      | 1       |
| [X]    | WI-3.008  | VRAM 보고                                           | 1.5     |
| [X]    | WI-3.009  | 드라이버 상태 IORegistry 공개                       | 0.5     |

- WI-3.001
  - [X] REQ-040 표준 모드 중 2560×1600 이하이고 풀에 들어가는 모드만 남기는 단위 테스트가 통과합니다 (vv/ModeTable.hpp, 테스트 4개)
- WI-3.002
  - [X] 시스템 설정 > 디스플레이에서 각 모드로 바꾸면 실제 해상도가 바뀝니다 (AC-03) — 0.0.26: 1280×800→1920×1080→2560×1600, 사용자 확인, system_profiler Resolution 일치
  - [X] 전환 중 이전 resource를 해제합니다, 패닉·정지가 없습니다 (resource 1→2→3, flush 오류 0, 패닉 없음)
- WI-3.003
  - [X] EDID 길이·체크섬 검증 단위 테스트가 통과합니다 (vv/Edid.hpp, 테스트 2개)
  - [X] 배경 저장소의 디스플레이 키가 `FFFFFFFF-…`가 아닌 값으로 바뀌는지 확인하고 기록했습니다 — 0.0.29: 새 키 `2043E827-27F6-C3E9-C3EF-99363AC7F093` 추가, 디스플레이 이름 "QEMU Monitor", VendorID 18708(0x4914)·ProductID 4660(0x1234)
- WI-3.004
  - [X] 선호 해상도가 기본 모드로 표시됩니다, 중복 모드가 없습니다 (Default 플래그, 표준과 같으면 표준 ID 사용, 단위 테스트)
- WI-3.005
  - [X] GTK 창 크기 변경 시 `VIRTIO_GPU_EVENT_DISPLAY`가 오는지 확인하고, 오면 모드 목록을 갱신합니다 — gl 구성에서 이벤트 2회(`VVDisplayEvents=2`), display info·EDID 재조회, 모드 목록 재구성 1회. 일반 virtio-vga+GTK에서는 이벤트 없음(WI-1.005). IOGraphics 즉시 반영·자동 전환은 WI-6.001
- WI-3.006
  - [X] 2560×1600에서 1280×800 HiDPI 모드가 시스템 설정에 보이고 선택됩니다 — macOS가 모드 목록에서 스스로 제공. system_profiler "UI Looks like 1280 x 800"
- WI-3.007
  - [X] 모드를 바꾸고 재부팅하면 같은 모드로 시작합니다 — 2560×1600 HiDPI가 0.0.27·0.0.28 재부팅 뒤 그대로 복원
- WI-3.008
  - [X] `IOFBMemorySize`가 128 MiB입니다 (0.0.28: 134217728)
  - [X] `system_profiler`의 VRAM 표시가 128 MB이고 "Kernel Extension Info"에 이 드라이버가 나옵니다 (AC-02) — VRAM 128 MB 확인. REQ-062는 v1.4에서 "'No Kext Loaded'가 사라지고 GPU 이름이 표시된다"로 바뀌었고 0.0.51에서 충족: "No Kext Loaded" 없음, 제목·"Chipset Model: Virtio GPU" (PCI `model` 속성, 2026-11-25)
  - [X] VRAM 표시에 쓰이는 속성을 조사한 결과를 기록했습니다 — IOGraphics가 getVRAMRange 길이로 IOFBMemorySize를 정하고 system_profiler가 그 값을 씁니다. 숫자 덮어쓰기는 무시됨
- WI-3.009
  - [X] 협상 feature, scanout 수, 현재 모드, 큐 통계, 오류 수가 IORegistry에 보입니다 — VVDeviceFeatures·VVDriverFeatures, VVDisplayInfo, VVCurrentMode, VVControlQueue·VVEventCounters, VVScanout

### P4. 커서·전원·최적화

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-4.001  | 하드웨어 커서 (cursorq)                             | 2       |
| [X]    | WI-4.002  | 디스플레이 잠자기·깨우기와 잠금 화면                | 1.5     |
| [X]    | WI-4.003  | 전원 상태 요청 최소 처리                            | 0.5     |
| [X]    | WI-4.004  | 변경 감지 flush                                     | 2       |
| [X]    | WI-4.005  | virtqueue 선택 feature 측정                         | 1       |

- WI-4.001
  - [X] 커서 모양·위치가 cursorq로 갱신됩니다, 모양이 바뀌는 상황(텍스트 입력, 크기 조절)을 녹화로 확인했습니다 — 0.0.40: 화살표·I·창 가장자리·링크 손 모양, 크기(50%)·클릭 위치를 사용자가 확인. `VVCursor images=9 moves=330 drops=0`. 녹화는 없음(게스트 녹화 불가, WI-2.007과 같은 제약)
  - [X] 하드웨어 커서를 끄는 옵션에서 소프트웨어 커서로 동작합니다 — boot-args `keepsyms=1 -vvideoswcursor`: `get(crsr)=0`, `VVCursor images=0 moves=0`, cursorq 0건, 게스트 커서가 화면에 그려져 모양이 바뀜(사용자 확인), 패닉 없음
- WI-4.002
  - [X] 디스플레이 잠자기 → 깨우기 → 잠금 화면 → 로그인 10회 반복에서 깨짐·검은 화면·패닉이 없습니다 (AC-09) — 0.0.36, `scripts/display-sleep-cycles.sh`: 10/10 ok, 패닉 없음, 로그인 뒤 스크린샷 2560×1600. 녹화는 없음(게스트 `screencapture -V` 불가, WI-2.007과 같은 제약)
  - [X] 잠자기 동안 flush 타이머가 멈춥니다 (로그·통계) — `VVDisplayPower sleeps=11 wakes=11`, `VVScanout blanks=11 flush-errors=0`, 잠자기 동안 호스트 창에 "Display output is not active." 
- WI-4.003
  - [X] 시스템 잠자기 요청에 패닉 없이 응답합니다 (복원 기능은 범위 밖, REQ-054 W) — `pmset sleepnow` 2회(0.0.36, 0.0.37) 모두 잠들기까지 패닉 없음. **깨어나기는 미시험**: 키 입력으로 S3의 VM이 깨어나지 않고 QEMU 모니터(`system_wakeup`)가 없음. 1회는 스스로 FullWake까지 갔으나 화면·드라이버 상태는 재시작으로 확인 못 함
- WI-4.004
  - [X] 화면이 멈춰 있을 때 전송량이 줄어든 것을 통계로 확인했습니다 — 0.0.41 정지 화면 30초: 25,188 MiB → 0 MiB (`VVDirtyStats`)
  - [X] 변경 감지를 켠 상태와 끈 상태의 CPU 사용률을 측정해 기록했습니다 — 게스트 `kernel_task` 6.1% → 24.9%, 호스트 QEMU 4.2~4.9% 차이 없음 → 기본값 꺼짐
- WI-4.005
  - [X] `INDIRECT_DESC`, `EVENT_IDX`를 켰을 때와 껐을 때를 측정하고 기본값을 정했습니다 — **켬·끔 비교 측정 없이 분석으로 결정(사용자 승인 2026-11-25)**: 기본값 둘 다 끔. 근거: 명령을 한 번에 하나씩 보내고 완료를 기다리는 구조라 묶어 알릴 완료가 없고(EVENT_IDX), 64칸 큐에서 최대 2칸만 씀(INDIRECT_DESC). 실측 명령 101.5건/s, 인터럽트 102건/s, 시간 초과 0

### P5. 안정화와 문서

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-5.001  | 24시간 연속 사용 시험                               | 1.5     |
| [X]    | WI-5.002  | 모드 전환 100회·누수 시험                           | 1       |
| [X]    | WI-5.003  | 언로드·재로드 가능성 확인                           | 1       |
| [X]    | WI-5.004  | 성능 측정                                           | 1       |
| [X]    | WI-5.005  | 보안 경계 점검                                      | 1       |
| [X]    | WI-5.006  | 호환성 점검 (Lilu/WhateverGreen, macOS 15.x)        | 0.5     |
| [X]    | WI-5.007  | 배경화면·투명 효과 전후 비교 기록                   | 1       |
| [X]    | WI-5.008  | 상태 조회 CLI                                       | 1       |
| [X]    | WI-5.009  | 설치·운영 문서와 라이선스                           | 0.5     |
| [X]    | WI-5.010  | 인수 기준 최종 점검                                 | 1       |

- WI-5.001
  - [X] 일반 작업·동영상 재생 24시간에서 패닉 0회 (NFR-001), 결과를 기록했습니다 — **12시간으로 줄여 시험하고 한계와 함께 인정(사용자 결정 2026-11-25)**: 0.0.42, 가동 12:19 동안 새 패닉 0, flush-errors·timeouts·device-errors·recoveries 0, 객체 수 변화 없음, 디스플레이 잠자기·깨우기 3회 정상. 한계: 화면이 켜져 쓰인 시간은 약 43분이고 나머지는 디스플레이 잠자기 상태, 고정 메모리 +약 299 MiB(원인 미확인)
- WI-5.002
  - [X] 모드 전환 100회에서 패닉·정지 0회, 메모리 사용량 증가가 없습니다 (NFR-002) — 0.0.41, `scripts/mode-switch-test.sh`: 17개 모드(HiDPI 포함) 100회 모두 ok, 원래 모드 복원, 패닉 0, flush-errors 0, 시간 초과 0. 드라이버 객체 수 전후 같음(VVDmaBuffer 6, VirtioQueue 2), 고정 메모리 487,130 → 486,970 페이지
- WI-5.003
  - [X] OC 주입 kext의 `kmutil unload`가 SIP 켠 상태에서 되는지 확인했습니다 — 대상이 보조 KC(SIP 0x201)로 바뀜. 화면 사용 중 `kmutil unload`: **VM이 패닉 상태로 멈춤**(강제 종료, 보고서 없음). NdrvBlocker는 Boot KC라 원래 언로드 불가
  - [X] 된다면 언로드 시 자원이 모두 해제되고 재로드가 성공합니다, 안 된다면 그 사실과 대안을 NFR-003 변경 제안으로 남겼습니다 — NFR-003을 "재부팅으로 교체"로 변경(REQUIREMENT v1.3, 사용자 승인)
- WI-5.004
  - [X] 1920×1080에서 CPU 사용률 증가분을 측정했습니다 (목표: 한 코어의 10% 이하, NFR-004) — `kernel_task` 4.6%(1920×1080), 3.8%(1280×800) vs IONDRV 1280×800 1.2~3.4% → 증가 0.4~3.4%p, 목표 안. IONDRV는 1280×800 고정이라 1920×1080끼리는 비교 불가
  - [X] 마우스·창 드래그 지연을 IONDRV와 녹화로 비교했습니다 (NFR-005) — 녹화 대신 사용자 육안 비교: "같거나 더 낫다". 게스트 녹화 불가(WI-2.007과 같은 제약)
- WI-5.005
  - [X] 호스트가 주는 모든 값의 범위 검사 위치를 목록으로 점검했습니다 (NFR-006) — 16곳 모두 검사 있음, 빠진 곳 없음
  - [X] user client가 없음을 확인했습니다 (NFR-007) — 하위 클래스·`newUserClient`·`IOUserClientClass` 없음. 설정 입구는 root만 받는 `setProperties` 하나
- WI-5.006
  - [X] Lilu·WhateverGreen이 로드된 상태에서 충돌이 없고, WhateverGreen이 이 장치를 건드리지 않음을 확인했습니다 — Lilu 1.6.8·WEG 1.6.7 로드 상태로 P2~P4 전체(모드 전환·잠자기·커서) 진행. Lilu 장치 분류가 vendor 0x1af4를 제외(소스 확인), GFX0 이름 변경·slot·model 흔적 없음. macOS 15.x 업데이트 없음(제공되는 것은 26.7.3, 범위 밖 Q-05)
- WI-5.007
  - [X] AC-07 다섯 항목을 전후로 캡처·측정해 기록했습니다 — 0.0.42: ① 사진 정상 ② Sequoia 여전히 안 그려짐(흰색 대체) ③ **단색 16 px 테두리 사라짐, 원본 색과 같음** ④ 메뉴 막대·Dock 불투명 ⑤ Metal 0. ②④⑤는 범위 밖(Q-12)
- WI-5.008
  - [X] `tools/`의 CLI가 IORegistry 상태를 읽어 출력합니다 (user client 없음) — `tools/vvstat.c`(`scripts/vvstat.sh`로 빌드·실행): kext 버전(KextManager), 프레임버퍼 연결, 주요 상태 12개, `--log N`, `--all`. 읽기 전용, root 불필요. 종료 코드 0 = driver-ok. 실행 중 발견한 `VVEventCounters` 잘림은 0.0.42에서 고침
- WI-5.009
  - [X] `docs/INSTALL.md`, `docs/DEBUGGING.md`가 최신입니다 — INSTALL: 보조 KC 설치를 본 절차로, OpenCore 일회 설정·boot-args 12개·Info.plist 기본값·끄기·복구·알려진 제약 정리. DEBUGGING: `vvstat` 해석표, 개발 중 패닉 목록. README 갱신
  - [X] MIT `LICENSE` 파일을 사용자가 정한 저작권자 이름으로 추가했습니다 — `Copyright (c) 2026 good-ghost`
- WI-5.010
  - [X] AC-01~AC-09를 모두 다시 확인하고 결과 표를 남겼습니다 — 0.0.42에서 AC-01·02·03·04·05·06·08(NFR-002)·09 재확인, AC-07·AC-08(NFR-001)은 0.0.42 기록 사용. 모두 통과(AC-08은 NFR-001 한계와 함께 인정) (`docs/ACCEPTANCE.md`)
  - [-] ~~시연 녹화를 남겼습니다~~ — **취소(사용자 결정 2026-11-25)**. 게스트 녹화 불가

### P6. 확장 (선택)

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-6.001  | 창 크기에 맞춘 자동 해상도 전환                     | 1.5     |
| [ ]    | WI-6.002  | 다중 scanout (여러 모니터) — **보류**                | 3       |

- WI-6.001
  - [X] GTK 창 크기를 바꾸면 설정에 따라 그 크기의 모드로 자동 전환됩니다 — 0.0.48 + 에이전트 `vvresize`(LaunchAgent): 창 크기 이벤트 → 동적 모드 ID 100 → 연결 변경 통지 → WindowServer가 ID 100으로 전환(깜박임 1회). 사용자 육안 확인(해상도 일치, 화면 정상). 녹화 없음(게스트 녹화 불가)
  - [X] 자동 전환을 끄는 설정이 있습니다 — Info.plist `VVAutoResize`(기본 1), boot-arg `vvideo_autoresize=0` 부팅에서 창 크기를 바꿔도 목록 유지·연결 변경 0회·해상도 그대로 확인
- WI-6.002
  - [ ] `max_outputs=2`에서 모니터 2개가 시스템 설정에 보이고 각각 출력됩니다
  - 보류 (2026-11-25, 사용자 결정): 시험 구현(0.0.49)에서 부팅 때 켜진 두 번째 출력은 그려졌으나, 실행 중 켜진 출력은 WindowServer가 열지 않았고 두 출력 상태에서 키보드 불능·재시작 멈춤·탭 분리 시 화면 꺼짐이 있었습니다. 0.0.48로 복귀, 시험 코드는 보관하지 않음(2026-11-25 정리 때 삭제)

### P7. Venus 커널 전송 (선택)

설계는 [VENUS-DESIGN.md](VENUS-DESIGN.md)를 따릅니다. 개발은 `feature/venus-metal` 브랜치에서 했고(kext 0.9.4~0.9.14), 2026-12-03 0.9.3으로 `main`에 병합했습니다(사용자 결정). 병합본 0.9.3 overlay 확인(같은 날): 3D 끔에서 협상 4294967298, AC-02·03, 모드 전환 100/100, 잠자기 3/3, timeouts·recoveries 0. 3D 켬과 `vvideo_test_reset=2`에서 명령 시간 초과 뒤 복구 1회(`command-timeout`), 이어 `vulkaninfo`·compute·렌더링·`vn_smoke`·`vvrender basic`·`fuzz`·`kill` 실패 0, 자원 0. 새 패닉 0. WI-7.001에서 부팅하지 못하면 이후 WI를 진행하지 않습니다.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-7.001  | 호스트 옵션만 켜고 0.9.1 부팅·2D 확인(V-01, V-02) | 0.5 |
| [X]    | WI-7.002  | 명령 슬롯 전환(3D 없음)과 2D 회귀 시험 | 3 |
| [X]    | WI-7.003  | 공유 메모리 capability, 창 할당기 | 1.5 |
| [X]    | WI-7.004  | feature 협상, capset 조회 | 1 |
| [X]    | WI-7.004b | 장치 reset 뒤 scanout resource 다시 만들기 (T-07) | 0.5 |
| [X]    | WI-7.005  | 컨텍스트, 제출, fence timeline | 3 |
| [X]    | WI-7.006  | blob 생성·매핑·해제와 수명 관리 | 3 |
| [X]    | WI-7.006b | blob 접근 속도와 해제 지연 (T-11, T-12) | 1 |
| [X]    | WI-7.007  | user client, 접근 제한, 입력 검증 | 2.5 |
| [X]    | WI-7.008  | 시험 도구, 강제 종료·무작위 입력·reset 시험 | 3 |

- WI-7.001
  - [X] 새 호스트 옵션(`venus=on,blob=on,hostmem=256M`)과 0.9.1로 부팅하고 화면이 나옵니다 — 2026-11-30 overlay 디스크에서 확인. `driver-ok`, 1600×900, 장치 feature에 RESOURCE_BLOB 추가(1104611901467), 협상 값은 기존과 같음(4294967298)
  - [X] hostmem BAR의 주소·길이와 MSI-X BAR 위치를 기록했습니다 (V-01, V-02) — hostmem `0x90000000`, 256 MiB(4 GiB 아래). 4 KiB BAR(MSI-X)가 목록의 끝에서 BAR0 다음으로 이동. 더 큰 창은 시험하지 않음
  - [X] 인터럽트, 화면 전송, 해상도 전환, 재부팅이 기존과 같습니다 — 인터럽트(MSI-X, 12320회)와 화면 전송(5766회)은 오류·시간 초과·복구 0으로 확인. 해상도 전환과 overlay 안에서의 재부팅은 사용자 육안 확인(정상)
  - [X] 실패하면 호스트 옵션만 되돌려 기존 구성으로 부팅하는 것을 확인했습니다 — 시험 뒤 원본이 정상 부팅(RESOURCE_BLOB 없음, 오류 0)
- WI-7.002
  - [X] 명령 슬롯 풀, 응답 순서 바뀜, 2D 몫 예약의 단위 테스트가 통과합니다 — `CommandSlotsTests` 14개, 전체 100개 통과(ASan·UBSan). kext 0.9.2
  - [X] 3D 명령 없이 2D 시험(모드 전환 100회, 잠자기, 커서)이 기존과 같습니다 — 2026-11-30 overlay(Venus 옵션 켬), 0.9.2: 명령 82146건 모두 완료, timeouts·errors·recoveries·device-errors·flush-errors 0, 패닉 0, 잠자기 3/3, 창 크기 전환 2회, 드라이버 객체 수 전후 같음. 모드 전환 94/100, 실패 6회는 모두 640×480이며 0.9.1(원본)에서도 18개 중 같은 모드 하나만 같은 방식으로 실패(기존 문제, T-06). 장치 reset 복구는 시험하지 않음(WI-7.008). 화면·커서는 사용자 육안 확인(정상)
- WI-7.003
  - [X] `cfg_type` 8 파싱과 범위 검사의 단위 테스트가 통과합니다 — 8개(64비트 값, 짧은 capability, 넘침, BAR 밖, 정렬, 레지스터와 같은 BAR). kext 0.9.3이 찾은 창을 `VVHostVisible`에 기록. 실기 값은 WI-7.004 설치 시험에서 확인
  - [X] 창 할당기의 단위 테스트(단편화, 고갈, 넘침)가 통과합니다 — 9개(무작위 20000회 겹침 검사 포함), 전체 117개 통과. 할당기는 WI-7.006에서 kext에 연결
- WI-7.004
  - [X] `vvideo_3d` 꺼짐·켜짐·기능 부족의 협상 단위 테스트가 통과합니다 — 9개 추가(전체 126개). 장치가 3D 조합을 거절하면 2D로 다시 협상하는 경로는 실기로 일으킬 방법이 없어 코드로만 확인. kext 0.9.4
  - [X] 실기에서 Venus capset을 읽었고, 꺼짐 상태의 협상 값이 0.9.1과 같습니다 — 2026-11-30 overlay, 0.9.4. 꺼짐: 협상 4294967298, `render off`, 오류 0. 켬: 협상 4294967323, capset `1:v1/308 2:v2/1384 4:v0/160`, Venus `ready bytes=160 wire=1`, 모드 전환 100/100(원래 모드 복원만 실패, T-08), timeouts·errors·recoveries 0. reset 흉내: 복구 1회, 3D 재협상 성공, 드라이버 오류 1건(T-07), 호스트에 eglMakeCurrent 오류 다수(T-09). hostmem 창 `bar=4 off=0x0 len=0x10000000 phys=0x90000000`(WI-7.003)
- WI-7.004b
  - [X] 복구 횟수로 잃은 resource를 알아내고, 옛 번호에 명령을 보내지 않습니다 (코드 확인, kext 0.9.5)
  - [X] reset 흉내에서 창 크기 이벤트를 기다리지 않고 화면이 돌아오고 드라이버 오류가 0입니다 — 2026-12-01 0.9.6: 3D 켬·끔 모두 창 크기를 바꾸기 전에 화면 정상(사용자 육안 확인). 3D 켬은 오류 0. 3D 끔은 전송 중이던 명령이 reset으로 중단된 오류 1건(중단 처리의 정상 동작)
- WI-7.005
  - [X] 컨텍스트 생성·해제 1000회에서 오류가 없습니다 — 2026-12-01 overlay, 0.9.6: render-test 10회+250회(컨텍스트 1040개, 제출 4160건) 통과, 완료 4160, zombies·errors·timeouts·recoveries 0. 빈 제출 16건의 완료까지 평균 6.1 ms, 최대 12.5 ms(10 ms 확인 주기와 맞음). 3D 꺼짐에서 큐 64, 켬에서 큐 256
  - [X] fence timeline 단위 테스트가 통과합니다 — 12개 통과(전체 138개), kext 0.9.6
  - [-] ~~긴 작업 중 장치 reset이 없습니다~~ — WI-8.003으로 옮김(사용자 결정 2026-12-01 "옮기고 시작"). Vulkan 드라이버가 있어야 긴 작업을 만들 수 있음
- WI-7.006
  - [X] blob 생성·매핑·해제 1000회 뒤 창 사용량이 시작 값으로 돌아옵니다 — 단위 테스트 10개 추가(전체 148개), kext 0.9.7. 2026-12-01 overlay: blob-test 1·10·1000회 통과(회차마다 blob 2개, 매핑 3회, 1000회 5분 55초), `blobs=0 mapped=0 stuck=0 window=0`, timeouts·errors·recoveries 0. QEMU를 유지한 macOS 재시작 뒤 1000회도 통과, QEMU abort 없음(V-11)
  - [X] 매핑한 메모리의 쓰기·읽기가 일치합니다 (V-03) — mismatch 0, 창의 다른 위치에 다시 매핑해도 같은 내용. 속도는 1 MiB 쓰기 29 ms, 읽기 42 ms로 캐시 없는 접근으로 보임(T-11)
- WI-7.006b
  - [X] 매핑 방식별 속도를 재서 T-11의 원인이 게스트인지 호스트인지 밝혔습니다 (`vvctl cache-test <단계>`, kext 0.9.9) — **게스트(XNU)입니다.** x86 XNU는 관리 대상이 아닌 물리 주소의 페이지 표에 항상 캐시 금지를 켭니다(`pmap_get_cache_attributes`, xnu-11417.140.69). 4바이트당 쓰기: 게스트 RAM 0.2 ns, cached·기본·캐시 금지·물리 주소 설명자 97~100 ns, write-combine 0.35 ns. 읽기는 모두 약 14 ns(호스트 캐시에 남은 내용을 읽은 것으로 추정, blob-test의 DRAM 읽기는 161 ns)이고 VRAM BAR는 157~169 ns. 페이지 표를 직접 읽는 단계는 실행하지 않고 소스로 판정. 0.9.8에서 모든 측정을 한 번에 하다가 VM이 재부팅되어(2026-12-01, 패닉 기록은 overlay에만 남아 원인 미확정) 단계마다 한 가지만 하도록 바꿈
  - [X] blob 접근 속도를 고쳤거나, 고칠 수 없는 이유와 영향을 기록했습니다 — cached를 write-combine으로 매핑(0.9.10). 2026-12-01 0.9.11 실측(프로그램, 1 MiB): memcpy 쓰기 76 µs, 4바이트씩 쓰기 1.8 ms(첫 접근의 page fault 포함), 4바이트씩 읽기 44 ms, memcpy 읽기 4.1 ms, streaming load(`movntdqa`) 읽기 190 µs. 쓰기는 이전 29 ms에서 해결. 읽기는 streaming load를 쓰는 코드만 빠름
  - [X] 해제 지연(T-12)의 영향을 줄이는 방법을 정했습니다 — kext는 매핑을 스스로 해제하지 않고, Mesa 백엔드가 공유 메모리를 재사용하고 blob을 놓을 때만 해제합니다(WI-8.002에서 구현)
  - [X] 시험용 코드(`VirtioGpuDeviceCacheTest.cpp`)를 지웠습니다 (0.9.10). 0.9.8 재부팅의 원인은 찾지 못했고, 0.9.9의 1~8단계에서는 다시 나지 않음
- WI-7.007
  - [X] root와 콘솔 사용자만 열 수 있습니다 — `clientHasPrivilege`의 root·local 검사(로그인한 콘솔 세션의 사용자, XNU 소스 확인). 2026-12-01 0.9.11: 콘솔 사용자는 열림, `nobody`는 `0xe00002c1`로 거절. root로 여는 것은 따로 확인하지 않음
  - [X] 모든 호출의 경계값 시험에서 오류를 돌려주고 패닉이 없습니다 — 2026-12-01 0.9.11 `scripts/vvrender.sh`: basic 50회(725개 확인), bounds 91개, limits 22개(컨텍스트 16, blob 1024, 창 몫), fork 7개 모두 실패 0. fork한 자식은 매핑을 물려받지 않음(SIGSEGV, V-04). 매핑·제출한 채 `kill -9` 3회 뒤 모두 회수(`contexts=0 zombies=0 blobs=0 window=0`). timeouts·errors·recoveries 0, QEMU 오류 없음
- WI-7.008
  - [X] AC-10, AC-11, AC-12를 통과했습니다 — 시험 도구: `scripts/vvrender.sh fuzz|kill|survive|garbage`, `scripts/vvctl.sh reset <1|2>` (kext 0.9.13). 2026-12-01 0.9.12의 fuzz에서 T-13을 발견해 수정. 0.9.13 overlay: fuzz 21000회(시드 1·2, 스레드 4개), `kill -9` 60회, garbage 모두 실패 0. 사용 중 reset 2회(드라이버 복구, 외부 reset 흉내)에서 컨텍스트만 잃고 다시 연결됨, 매핑은 reset 전에 해제, 화면 복구(외부 reset 때 한 번 깜박임, 전송 1건 중단). 매핑한 채 `system_reset` 뒤 basic 20회·blob-test 20회 통과, QEMU abort 없음(V-11). 자원은 모두 0으로 돌아옴. **AC-11 통과, AC-12 통과**(호스트 창 장식이 깨진 것은 T-14). **AC-10 통과**(0.9.13 overlay, 3D 끔): 협상 4294967298(0.9.1과 같음), 3D 서비스 없음, AC-01(`VirtioVideoFramebuffer`), AC-02(VRAM 128 MB), AC-03(10개 모드 캡처 일치, 원래 모드 복원 실패는 T-08), AC-04(색 순서, 커서, 창 크기 변경 사용자 확인), AC-05(`-vvideooff`, 1280×800), AC-06(`vvideo_fail=2`, IONDRV 유지), NFR-002(모드 전환 100/100, 객체 수 전후 같음), AC-09(잠자기 3/3), timeouts·errors·recoveries·flush-errors 0, 새 패닉 0. AC-07(배경화면)과 AC-08의 NFR-001(부팅 반복)은 다시 시험하지 않음
  - [X] 끝나지 않은 fence를 기다리는 프로세스가 `kill -9`로 바로 끝납니다(T-13) — 2026-12-01 첫 시험은 근거로 쓸 수 없음: 종료 시점(2초 뒤)에는 호스트가 fence를 이미 풀었음(`submitted=2 completed=2`, 약 1초). 대기 중임을 확인한 뒤 종료하도록 `vvrender timeout`을 고쳐 같은 날 0.9.13 overlay에서 다시 시험: 500 ms 시간 초과, `kill -9` 389 ms에 종료, `failures=0`, 정리 뒤 `contexts=0 zombies=0 blobs=0`, 제출 18건 모두 완료

### P8. 게스트 Vulkan (선택)

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-8.001  | Mesa Venus macOS 빌드 조사 | 2 |
| [X]    | WI-8.002  | 렌더러 백엔드와 동기화 | 5 |
| [X]    | WI-8.003  | `vulkaninfo`, compute, 오프스크린 렌더링 시험 | 3 |
| [X]    | WI-8.004  | 성능·24시간 시험, 문서 | 3 |

- WI-8.001
  - [X] Mesa 버전을 고정하고 빌드 가능 여부와 필요한 도구를 기록했습니다 (V-10) — 2026-12-02 Mesa 26.2.8, 시험용 복사본에서 3곳을 고쳐 release·debug 빌드와 로드, `vkCreateInstance` 확인(장치 연결 없음). VENUS-DESIGN §6.1
- WI-8.002
  - [X] macOS 렌더러 백엔드로 Vulkan 인스턴스와 장치를 만듭니다 — 2026-12-02 백엔드와 Mesa 패치 작성, 커널을 흉내 낸 단위 시험 5641개 확인 통과(ASan·UBSan, TSan 각 4회). 0.9.14 overlay `vn_smoke`: 물리 장치 2개(`Virtio-GPU Venus (AMD Radeon Graphics (RADV GFX1151))`, 호스트 llvmpipe), 장치마다 GPU가 채운 1 MiB 버퍼를 CPU로 읽어 확인(16회), fence 50회, timeline semaphore(GPU·CPU 신호, 시간 초과)를 25번 반복해 실패 0. HOST_CACHED·외부 메모리 미보고 확인. 실행 중 `kill -9` 5회 뒤 자원 0, timeouts·recoveries 0, 새 패닉 0. 인스턴스를 없애는 데 약 300 ms(공유 메모리 해제, T-12)
- WI-8.003
  - [X] AC-13을 통과했습니다 — 2026-12-02 0.9.14 overlay, Vulkan 로더(`vulkan-sdk-1.4.363.0`) 경유: `vulkaninfo`가 `Virtio-GPU Venus (AMD Radeon Graphics (RADV GFX1151))`(Vulkan 1.3)와 호스트 llvmpipe를 보고. compute 100만 개 × 8회가 CPU 계산과 일치, 256×256 삼각형 렌더링 픽셀 일치. timeouts·recoveries 0, 남은 자원 0
  - [X] 긴 GPU 작업 확인은 WI-8.004로 옮겼습니다(2026-12-02 사용자 승인). 확인한 내용: 게스트 장치 reset은 없었으나, 2초를 넘는 작업이 호스트에서 강제 종료되고 게스트에는 성공으로 보고됨(T-15). 긴 작업 동안 화면 전송이 1~2초 멈춤
- WI-8.004
  - [X] 긴 GPU 작업 중 장치 reset이 없고, 호스트가 끊은 작업을 게스트가 실패로 알 수 있습니다 (WI-8.003에서 옮김, T-15). 호스트 `amdgpu.lockup_timeout` 안내를 문서에 넣습니다 — 2026-12-03 사용자 결정: 알려진 한계로 둠. 게스트 장치 reset은 없었고(12시간 시험 포함), 끊긴 작업은 다음 제출에서 `VK_ERROR_DEVICE_LOST`로 드러남(T-15). 증상과 호스트 설정은 [VULKAN.md](VULKAN.md) §1.1
  - [X] 성능(fence 지연 포함)을 기록했습니다 — 2026-12-02 0.9.14 overlay(`vk_check perf`): 빈 제출 4.1 µs, fence 왕복 평균 3.22 ms·중앙값 0.09 ms·p99 11.85 ms·최대 12.03 ms(200회), 4 MiB host-visible 버퍼 생성·매핑 1.1 ms, CPU 쓰기 4.40 ms, 해제 95.5 ms(T-12), compute 100만 개 9.0 ms, 인스턴스 생성 7 ms·삭제 301 ms
  - [X] NFR-016을 통과했습니다 — 2026-12-02 18:00 ~ 12-03 06:00 12시간: 1393주기, 실패 0, 자원 미회수 0, 제출 1,625,160건 모두 완료, timeouts·recoveries·device-errors·flush-errors 0, 패닉 0. 드라이버 객체 수(VirtioGpuDevice·Render·UserClient·Queue·VVDmaBuffer)는 처음부터 끝까지 같았음. 시스템 전체의 고정 메모리는 자정 무렵 한 번 약 105 MB 늘고 이후 일정(원인 미확인, 반복 증가 없음). 조건: 2026-12-02 사용자 결정으로 이번 시험은 12시간(오후 6시 무렵 시작). `build/t804.sh`: 1분 남짓 주기로 compute·렌더링·`vn_smoke`·`vvrender basic`, 10주기마다 실행 중 `kill -9`, 주기마다 자원 0 확인, 10분마다 커널 객체 수·고정 메모리·패닉 기록. 호스트 제한(T-15) 때문에 2초를 넘는 작업은 넣지 않음

### P9. Metal 조사와 설계

조사 단계입니다. Apple 비공개 인터페이스는 NFR-020의 방법으로만 알아내고 근거를 `docs/METAL-ANALYSIS.md`에 남깁니다. kext·번들 설치와 보안 설정 변경은 overlay(Q-17)에서만, 매번 사용자 확인 뒤에 합니다. 끝에서 사용자가 계속 여부를 정합니다(M6). 세부는 phases/PHASE-PLAN-09.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-9.001 | 분석 기록 체계와 출처 원칙 | 0.5 |
| [X]    | WI-9.002 | Metal 장치 탐색 경로 관찰 | 3 |
| [X]    | WI-9.003 | 번들 로드 조건과 허용 프로세스 제한 방식 | 2 |
| [X]    | WI-9.004 | 커널 인터페이스 결정 | 3 |
| [X]    | WI-9.005 | AIR·metallib 형식과 LLVM 읽기 확인 | 2.5 |
| [X]    | WI-9.006 | Metal 설계 문서와 계속 여부 결정 (M6) | 2 |

- WI-9.001
  - [X] `docs/METAL-ANALYSIS.md`(한·영)에 허용 자료, 금지 자료, 쓰는 도구, 기록 형식이 있습니다 — 2026-12-04 `docs/METAL-ANALYSIS.md`·`.en.md` §2(허용·금지), §3(도구와 SIP 제약), §4(MA·MU 형식)
  - [X] REQUIREMENT §2.7의 사실을 근거(명령과 출력 요지)와 함께 옮겼습니다 — MA-01~05로 옮기고 확인 명령·출력 요지를 붙임. 확인 중 새로 안 사실 MA-06(SIP 디버깅·DTrace 제한), MA-07(Intel·AMD Metal 번들 실행 파일이 디스크에 없음)과 MA-03 보완(AMD kext는 `kpi.private` 미사용), 미확인 MU-01~09
  - [X] 커밋 전 개인 정보 검사(사용자 이름, `/Users/`, `/home/`)에 분석 기록도 포함합니다 — §8 명령(사용자 이름·호스트 이름은 명령이 직접 읽음). 이번 변경에서 출력 없음 확인
- WI-9.002
  - [X] 시험 프로그램의 `MTLCopyAllDevices()` 호출 중 조회되는 IORegistry 매칭 조건과 속성을 기록했습니다 — 해결(2026-12-04): MA-08(매칭), MA-10·13(읽는 속성 `MetalPluginName`, `MetalPluginClassName`)
  - [X] 번들 검색 경로와 진입 클래스를 부르는 방식(선택자, 인자)을 기록했습니다 — `gpu_bundle_find_trusted`가 `/Library/GPUBundles`, `/System/Library/Extensions` 두 곳만 찾음(MA-10). 진입 클래스는 `_MTLDevice` 하위 클래스 검사 뒤 `-initWithAcceleratorPort:`로 초기화(MA-13)
  - [X] 속성만 공개하는 시험 kext와 로그만 남기는 시험 번들로, Metal.framework가 우리 번들을 부르는지 overlay에서 확인했습니다 — overlay 실험 E0~E3(2026-12-04): SIP 0x201에서는 번들을 넣을 수 없어 불리지 않음(MA-11), SIP 0x203(overlay만, 사용자 결정)에서 로드·초기화까지 확인(MA-12·13). WindowServer는 0x201에서 번들을 로드하지 않았고, 0x203에서는 재부팅하지 않아 관찰하지 않음
  - [X] 결과와 근거를 `METAL-ANALYSIS.md`에 남겼습니다 — MA-10~14, MU-10·11 추가. 원본 VM에는 설치하지 않음
- WI-9.003
  - [X] SIP 0x201에서 ad-hoc 서명 번들이 일반 프로세스와 hardened runtime 프로세스에 로드되는지 기록했습니다 — 2026-12-04: SIP 0x201에서는 번들을 `/Library/GPUBundles`에 넣을 수 없어(MA-11) 로드 시험 자체가 불가. SIP 0x203(overlay)에서 (a)(b)(c)와 시스템 바이너리 모두 로드(MA-16)
  - [X] 로드되지 않으면 필요한 최소 설정을 overlay에서 확인하고 Q-18 결정 자료를 남겼습니다 — 필요한 최소 설정은 SIP 0x203(파일 시스템 보호 해제), AMFI 해제 불필요. 정식 경로는 Apple·NVIDIA 서명만(MA-15). 결정 자료와 권장안은 METAL-ANALYSIS '결정 자료: Q-18·Q-19'
  - [X] 허용 프로세스에만 장치를 보여 주는 방식(Q-19)의 후보를 시험했고, WindowServer에 장치가 보이지 않음을 확인했습니다 — `+allocWithZone:`에서 환경 변수 확인 방식이 안전(MA-18), `-initWithAcceleratorPort:`에서 nil은 로그인 불가(MA-17). 재부팅 뒤 WindowServer·로그인 정상, 모든 프로세스 장치 0개(허용 프로세스 제외). WindowServer의 번들 로드 여부는 미확인
- WI-9.004
  - [X] `MTLIOAccel*` 기반 클래스를 쓸 때 커널에 필요한 user client 종류와 호출을 관찰 가능한 범위에서 기록했습니다 — 2026-12-04: `MTLIOAccelDevice`는 user client type 5를 엶, 거절 시 안전 실패(MA-22). 호출 내용은 거절해서 미확인(MU-13)
  - [X] `MTLDevice` 프로토콜을 직접 구현한 시험 번들을 Metal.framework가 장치로 받아들이는지 확인했습니다 — 받지 않음. `_MTLDevice` 하위 클래스 + `MTLDevice`·`MTLDeviceSPI` 채택 + `_setAcceleratorService:`·`featureProfile`·한계값 필요, 조건 미충족 시 프로세스 중단(MA-21)
  - [X] 서드파티 kext가 `IOAcceleratorFamily2`와 `com.apple.kpi.private`에 링크할 수 있는지 빌드와 `kmutil libraries`로 확인했습니다 — `IOAccelerator`는 `kpi.private` 없이 링크됨(MA-09). `IOAcceleratorFamily2`는 디스크 심볼이 없어 링크 빌드 시험 불가(MA-20)
  - [X] 두 방식(기존 Venus user client 재사용, `IOAcceleratorFamily2` 하위 클래스)의 비교표와 권장안을 남겼습니다 — METAL-ANALYSIS '결정 자료: 커널 인터페이스'에 K1·K1'·K2 비교표, 권장 K2(위험 MU-12). WindowServer는 type 0·4 사용(MA-23)
- WI-9.005
  - [X] Xcode 26.3의 `xcrun metal`로 기준 compute 커널의 metallib를 만들고 컨테이너 구조를 기록했습니다 — 2026-12-04: `tests/metal/kernels/`의 4개, `build.sh`로 `.air`·`.metallib` 빌드(Metal Toolchain 17C7003j 설치 필요, MA-24). 컨테이너 구조는 MA-25
  - [X] 공개 LLVM(버전 기록)이 AIR 비트코드를 읽는지 확인했습니다. 도구 내려받기는 사용자 승인 뒤 해시를 고정해 합니다 (Q-20) — Debian LLVM 19.1.7(호스트 gen-dev, 사용자 설치)로 `.air`와 metallib 모듈 모두 읽힘(MA-26). macOS x86_64 공식 바이너리는 없음
  - [X] `newLibraryWithSource:`가 드라이버에 넘기는 형식과 컴파일 경로를 관찰했습니다 (REQ-098) — **이동(2026-12-04, 사용자 승인 "P11로 이동")**: 장치 객체가 있어야 부를 수 있어(MU-12) WI-11.002b로 옮김
  - [X] M7 부분집합에 필요한 AIR 내장 함수·메타데이터 목록을 남겼습니다 — MA-27(내장 함수 `@air.wg.barrier`, 내장 변수는 인자+메타데이터, 주소 공간 1·2·3, 명령 17종)
- WI-9.006
  - [X] `docs/METAL-DESIGN.md`(한·영)에 구조(커널, 번들, 변환기), 인터페이스, 허용 프로세스 방식, 지원 범위 표, 시험 계획이 있습니다 — 2026-12-04 `docs/METAL-DESIGN.md`·`.en.md`
  - [X] REQ-090~103에서 바꿔야 할 문장을 변경 제안으로 정리했습니다 — REQ-091·092·094 변경 제안, 사용자 승인(REQUIREMENT v2.4)
  - [X] Q-18~21의 결정을 REQUIREMENT에 반영했습니다 — Q-18 최종(v2.3), Q-19 방식(REQ-094), Q-20 A 유효(MA-26), Q-21 A
  - [X] 사용자가 P10 이후 계속 여부를 결정했습니다 — **M6: 조건부 계속**(2026-12-04 사용자 결정). P10, WI-11.002c·WI-11.002d 뒤 방식 확정과 P11 계속 여부 재결정

### P10. 커널 Metal 지원

[METAL-DESIGN.md](METAL-DESIGN.md) §2를 따릅니다. 세부 작업은 Phase를 시작할 때 `phases/PHASE-PLAN-10.md`에 씁니다.

**M6 결정(2026-12-04, 사용자): 조건부 계속.** P10과 WI-11.002c·WI-11.002d를 먼저 하고, 그 결과로 커널 인터페이스(K2 또는 K1')를 확정하고 P11 나머지를 진행할지 다시 정합니다. WI-10.002의 범위는 그 결정에 따라 달라집니다(K2면 user client 거절만).

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-10.001 | `vvideo_metal` 조건과 `IOAccelerator` 서비스 공개 | 2 |
| [X]    | WI-10.002 | Metal 번들용 커널 인터페이스 | 4 |
| [X]    | WI-10.003 | 자원 회수와 장치 reset | 2 |
| [X]    | WI-10.004 | 커널 회귀 시험 | 1.5 |

- WI-10.001
  - [X] boot-arg와 3D 협상 조합의 단위 테스트가 통과합니다 — 2026-12-04: `tests/MetalPolicyTests.cpp` 4개 포함 155개 통과, release·debug 빌드 종료 코드 0, `kpi.private` 없음. 버전 0.10.0
  - [X] 꺼짐에서 IORegistry와 협상 값이 0.9.3과 같습니다 (overlay) — overlay `vvideo_3d=1`: `VVMetal = not-requested`, `IOAccelerator` 서비스 없음
  - [X] 켬에서 서비스와 REQ-091 속성이 보입니다 (overlay) — overlay `vvideo_3d=1 vvideo_metal=1`: `VVMetalAccelerator`에 `MetalPluginName VirtioMetal`·`MetalPluginClassName VVMetalDevice`, Metal이 번들 경로를 찾음(MA-28). `vvideo_metal=1`만: `render-unavailable`
- WI-10.002
  - [X] 설계 문서의 호출 목록을 구현하고 입력 검증 단위 테스트가 통과합니다 — 2026-12-04: K2라 호출 목록은 "모두 거절". 거절 집계 `vv::metal::countRefusal`(type 0~15, 기타, 포화) 단위 시험 3개 포함 158개 통과, 빌드 종료 코드 0
  - [X] 접근 제한이 Q-15(root 또는 콘솔 사용자)와 같습니다 — 거절만 하므로 권한 검사가 필요 없음. K1'로 바뀌면 type 5에 Q-15 검사 적용(METAL-DESIGN §2)
  - [X] 무작위 입력 시험에서 패닉이 없습니다 — `uc-fuzz` 10000회 모두 거절(열림 0), 패닉 없음. 부팅 뒤 WindowServer 거절 `t0=13 t4=2`, 로그인·Dock·Finder 정상
- WI-10.003
  - [X] 프로세스 종료 뒤 커널 자원 수가 시작 값으로 돌아옵니다 — 2026-12-04: K2라 프로세스가 만드는 Metal 커널 자원이 없음. `uc-fuzz` 10000회와 reset 3회 뒤에도 `VirtioGpuUserClient` 0, 클래스별 객체 수 전후 같음
  - [X] reset 흉내(`vvctl reset`)에서 패닉이 없고 2D 화면이 돌아옵니다 — `vvctl reset 1·2·3`에서 패닉 없음, 화면 복귀(사용자 확인), `VVMetal` 유지. 서비스를 내리는 경로(포기·3D 손실)는 시험용 reset이 복구 한도에서 거절해 단위 시험으로만 확인
- WI-10.004
  - [X] `vvideo_metal` 꺼짐·켬 각각에서 2D 회귀(모드 전환, 잠자기)와 Vulkan 시험(`vk_check`)이 통과합니다 — 2026-12-04 overlay, 설치 직후 첫 부팅: 끔·켬 모두 모드 전환 100회 실패 0(복원 T-08), 잠자기 3/3, `vk_check` 실패는 long job(T-15)만, 객체 수 같음, 새 패닉 없음. WindowServer CPU는 끔·켬 비슷(MA-29)

### P11. Metal 번들 기초

사용자 공간 Metal 번들을 Venus Vulkan 위에 만듭니다. 세부 작업은 Phase를 시작할 때 `phases/PHASE-PLAN-11.md`에 씁니다. WI-11.007은 P12의 변환기가 필요합니다.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-11.001 | 번들 빌드 체계와 설치·롤백 절차 | 2 |
| [X]    | WI-11.002 | 장치 객체, 허용 프로세스 제한, 빌드 확인 | 2.5 |
| [X]    | WI-11.002b | `newLibraryWithSource:` 컴파일 경로 관찰 (MU-09, WI-9.005에서 이동) | 0.5 |
| [X]    | WI-11.002c | 장치 SPI 조사 (MU-12, K2) — M6 조건 | 3 |
| [X]    | WI-11.002d | user client type 5 규약 조사 (MU-13, K1') — M6 조건 | 3 |
| [X]    | WI-11.003 | Vulkan 백엔드 연결 | 2 |
| [X]    | WI-11.004 | `MTLBuffer` | 3 |
| [X]    | WI-11.005 | 명령 큐, 명령 버퍼, 완료 통지 | 3 |
| [X]    | WI-11.006 | blit 인코더 | 1 |
| [X]    | WI-11.007 | compute 파이프라인과 인코더 | 2.5 |
| [X]    | WI-11.008 | Metal 상태 조회 | 0.5 |

- WI-11.001
  - [X] 빌드 스크립트의 종료 코드로 성공을 판정하고 개인 경로가 산출물에 남지 않습니다 — 2026-12-04 `scripts/build-bundle.sh` debug·release 종료 코드 0. 스크립트가 이름·진입 클래스와 커널 속성 일치, ad-hoc 서명, 개인 정보(사용자 이름·홈 경로·호스트 이름) 없음을 검사하고 어긋나면 실패. prefix map 없이 빌드한 오브젝트는 2건 검출, 산출물 0건
  - [X] 설치·제거 절차를 문서로 남기고 overlay에서 제거 뒤 원래 상태로 돌아옴을 확인했습니다 — 2026-12-04 INSTALL §10, `scripts/metal-bundle.sh install|remove|rollback|purge|status`. overlay(`vvideo_3d=1 vvideo_metal=1`): 설치 뒤 새 프로세스에 번들 로드·장치 0개, 설치한 채 재부팅·로그인 정상, 재설치→rollback→remove→purge·재부팅 뒤 `tests/metal/p11-bundle-state.sh`가 설치 전과 같음(폴더 수정 시각만 다름)
- WI-11.002
  - [X] 허용 프로세스에서 장치 이름과 기능 조회가 REQ-093대로 답합니다 — 2026-12-04 overlay: `MTLCopyAllDevices`·`MTLCreateSystemDefaultDevice` 모두 `Virtio GPU` 1개, `registryID`는 커널 서비스와 같음, GPU family 모두 아님(compute 일부만 구현), 필수 메서드 미구현 0(MTLDevice 118, MTLDeviceSPI 392), 번들을 둔 채 재부팅·로그인 정상(MA-34). 한계값·메모리 속성은 WI-11.003에서 Vulkan 값으로 바꿈
  - [X] 허용하지 않은 프로세스와 대상이 아닌 macOS 빌드에서는 장치를 만들지 않고 이유를 기록합니다 (REQ-094, NFR-022) — 2026-12-04 `+allocWithZone:`에서 환경 변수→OS 빌드→`MTLDeviceSPI`→`_limits` 배치→커널 서비스 순으로 판단. 허용 안 함: 0개, debug 로그 `VVMETAL_ENABLE is not 1`. 다른 빌드(debug hook으로 `24A335`): 0개, error 로그. 상위 초기화 뒤 실패는 `nil`로 안전(MA-35, MU-16 해결)
- WI-11.002b
  - [X] `newLibraryWithSource:`가 드라이버에 넘기는 형식과 컴파일 경로를 관찰해 METAL-ANALYSIS에 기록했습니다 — 2026-12-04 Metal이 `MTLCompilerService`(`MTLBuildLibraryFromSourceToArchive`)로 AIR까지 컴파일해 `_MTLLibrary`·`_MTLFunctionInternal`을 만들고, 함수의 비트코드는 metallib 경로와 같은 AIR 래퍼. 드라이버 백엔드 요청 없음(MA-36)
  - [X] REQ-098의 `newLibraryWithSource:` 지원 여부를 결정해 REQUIREMENT에 반영했습니다 — 2026-12-04 사용자 결정 "권장안으로 확정": 지원. 라이브러리·컴파일은 Metal 경로, 드라이버는 함수의 AIR만 변환(REQUIREMENT v2.7, METAL-DESIGN §3.3·§4·§5.1). WI-12.002 범위를 AIR 비트코드 래퍼 검증으로 바꿈
- WI-11.002c
  - [X] `-featureProfile`의 타입·값과 `initLimits`가 요구하는 한계값을 관찰로 알아내 METAL-ANALYSIS에 기록했습니다(추측한 값을 넣지 않음) — 2026-12-04 타입 uint64(MA-30), 한계값 구조체 65필드는 런타임 메타데이터로 확인하고 `-initLimits` 재정의로 채움(MA-31). Apple 값을 추측해 넣지 않고 0과 공개 문서 기준 시험값을 씀
  - [X] 허용 프로세스에서 `MTLCopyAllDevices()`가 장치 1개를 돌려주는지, 안 되면 막힌 단계와 이유를 기록했습니다 — 2026-12-04 장치 1개(MA-32)
- WI-11.002d
  - [X] 시험 kext가 type 5 user client를 받아 호출(선택자·입력 크기)을 기록하고, `MTLIOAccelDevice`가 요구하는 규약을 METAL-ANALYSIS에 기록했습니다 — 2026-12-04 선택자 9(16바이트 "Metal")·2(600바이트 출력), 출력 내용은 미확인(MA-33)
  - [X] WI-11.002c와 비교해 K2·K1' 중 하나를 권장하고, 사용자가 확정해 METAL-DESIGN·REQ-092에 반영했습니다 — 2026-12-04 K2 권장, 사용자 결정 "K2로 확정"(METAL-DESIGN §9-1, REQUIREMENT v2.6)
- WI-11.003
  - [X] 번들이 Venus ICD로 Vulkan 인스턴스·장치·큐를 만들고 해제합니다 — 2026-12-04 로더 없이 번들 안 ICD로 RADV GPU(llvmpipe 제외)의 장치·compute 큐 생성, 만들기·해제 20회 실패 0, 커널 객체·오류 카운터 전후 같음. 한계값·메모리 속성을 Vulkan 값으로 답함(MA-37)
  - [X] Vulkan 장치가 없으면 Metal 장치를 만들지 않습니다 — 2026-12-04 ICD를 찾지 못하면(debug hook) `device not created: no Vulkan backend`, 장치 0개, 프로세스 정상 종료(MA-35·37)
- WI-11.004
  - [X] Shared·Private 버퍼의 생성, CPU 읽기·쓰기, 해제가 동작하고 상한을 넘으면 `nil`입니다 — 2026-12-04 `tests/metal/mtlbuffer.m` 29개 검사 통과: Shared·Managed·Private, 64 MiB Shared, 1 GiB Private, 길이 0·`maxBufferLength`+1·Private+초기 데이터·NoCopy는 `nil`. `NSObject` 기반으로 충분(MA-38, MU-15 버퍼 해결). 검증 레이어에서 장치가 빠지는 문제는 MU-17로 분리(MA-39)
  - [X] 1000회 생성·해제 뒤 자원이 시작 값으로 돌아옵니다 — 2026-12-04 Shared·Private 번갈아 1000회(50.6초, T-12), 2초 뒤 커널 `VVRenderStats`(contexts=1 blobs=2 mapped=2 window=1183744)와 살아 있는 버퍼 0이 장치 생성 직후와 같음. 프로세스 종료 뒤 contexts=0 blobs=0(MA-38)
- WI-11.005
  - [X] `commit`, `waitUntilCompleted`, `addCompletedHandler:`, `status`가 REQ-096대로 동작합니다 — 2026-12-04 `tests/metal/mtlqueue.m basic` 16개 통과: 처리기 scheduled → completed, enqueue 순서, 빈 버퍼 1000개 순서대로(개당 117~180 µs), 최대 수 대기, 남은 버퍼 0. `NSObject` 기반으로 충분(MA-40)
  - [X] 장치 손실을 오류 상태로 알립니다 (T-15 흉내 포함) — 2026-12-04 debug hook으로 손실 흉내: 이후 버퍼와 새 커밋이 `MTLCommandBufferErrorDeviceRemoved`. 실제 장치 reset(`vvctl reset 1`)에서도 같은 오류로 정상 종료, reset 뒤 컨텍스트·blob 0, 새 프로세스 정상(MA-40). 긴 GPU 작업으로 일으키는 T-15 자체는 compute 인코더가 생기는 WI-11.007에서 시험
- WI-11.006
  - [X] 버퍼 복사와 채우기 결과가 CPU 기준과 같습니다 — 2026-12-04 `tests/metal/mtlblit.m` 31개 통과: 비정렬·의존 복사, Private 왕복, 채우기 9가지, 명령 버퍼 사이 순서, 범위 밖 무시, 무작위 200·5000개가 CPU 미러와 같음. 남은 기록·명령 버퍼 0(MA-41)
- WI-11.007
  - [X] metallib에서 함수를 얻어 파이프라인을 만들고 dispatch 결과가 기준과 같습니다 — 2026-12-04 overlay: 기준 커널 4개를 소스(`newLibraryWithSource:`)와 `reference.metallib`(`newLibraryWithURL:`) 두 경로에서 파이프라인으로 만들어 add_arrays·matmul·prefix_sum·reduce_sum 9가지 크기와 한 명령 버퍼 안의 blit→compute→compute 연결이 CPU 값과 같음(`tests/metal/mtlcompute.m` 1회 56개, 20회 835개 검사 통과). 파이프라인·인코더는 `NSObject` 기반으로 충분(MU-15 해결). 시험 뒤 번들·커널 자원이 시작 값으로 돌아옴, 기존 시험 통과(METAL-ANALYSIS MA-42)
  - [X] 지원하지 않는 함수는 `nil`과 `NSError`로 끝납니다 (REQ-101) — 2026-12-04 `converter/tests/fixtures/unsupported.metal`의 커널 6개가 모두 `nil`과 `MTLLibraryErrorDomain` `MTLLibraryErrorUnsupported`, 기능 이름을 담은 원인으로 끝남. 사용 오류 4종은 명령 버퍼가 `MTLCommandBufferErrorInvalidResource`로 끝나고 큐는 계속 동작(MA-42)
  - [X] 긴 compute 작업으로 일으킨 장치 손실(T-15)을 명령 버퍼 오류로 알립니다 (WI-11.005에서 이동) — 2026-12-04 overlay `mtlcompute --long-job 20`: 호스트가 약 2초에 끊은 작업은 Vulkan 경로와 같이 성공으로 끝나고(값은 틀림), 손실은 다음 명령 버퍼가 `MTLCommandBufferErrorDeviceRemoved`로 알림. 손실 뒤 Mesa Venus가 ring 명령에서 abort하던 문제를 찾아, 번들이 손실 뒤 Vulkan을 부르지 않게 고침(종료 코드 134 → 0). 실행마다 커널 zombie 컨텍스트 1개가 남음(장치 reset 때 회수, MA-43)
- WI-11.008
  - [X] REQ-103의 값을 도구로 조회할 수 있습니다 — 2026-12-04 `scripts/metal-stats.sh`: 커널 속성과 프로세스별 종료 요약이 `tests/metal/mtlstats.m`의 기대값과 같음(buffers=5 bufferFailures=1 submitted=10 completed=10 errors=0), 25초 실행에서 시작·10초마다·종료 요약 확인. REQ-103 v2.8(로그 기반, 사용자 결정)

### P12. AIR→SPIR-V 변환기

커널·Metal에 의존하지 않는 라이브러리로 만들고 사용자 공간 단위 시험으로 검증합니다(NFR-024). 비트코드 읽기 방식은 Q-20 결정을 따릅니다. 세부 작업은 PHASE-PLAN-12에 있습니다(2026-12-04 시작). 시험용 `spirv-val`은 리눅스 `gen-dev` 컨테이너의 Debian `spirv-tools`를 씁니다(사용자 결정 2026-12-04). P11과 함께 진행할 수 있습니다.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-12.001 | 변환기 골격과 시험 하네스 | 1.5 |
| [X]    | WI-12.001b | LLVM 소스에서 필요한 라이브러리만 정적 빌드(VM, M6 결정) | 2 |
| [X]    | WI-12.002 | AIR 비트코드 래퍼 검증 (metallib 컨테이너 파서에서 변경, WI-11.002b 결정. P12 시작 때 2.5 → 1로 재추정, 사용자 결정 2026-12-04) | 1 |
| [X]    | WI-12.003 | AIR 비트코드 읽기 | 3 |
| [X]    | WI-12.004 | SPIR-V 생성 기초 | 3 |
| [X]    | WI-12.005 | 구조화된 제어 흐름 | 4 |
| [X]    | WI-12.006 | 메모리, 버퍼 인자, 내장 변수, barrier | 3 |
| [X]    | WI-12.007 | 미지원 감지, 오류 보고, 무작위 입력 시험 | 2 |

- WI-12.001
  - [X] 빌드·단위 시험 스크립트가 종료 코드로 판정되고 `spirv-val` 검증이 시험에 들어 있습니다 — 2026-12-04 `converter/build.sh`: ASan·UBSan 단위 시험 9개, 리눅스는 `spirv-val --target-env vulkan1.2`(SPIRV-Tools 2025.1) 검증까지 종료 코드 0, macOS는 `--no-spirv-val` 명시 때만 검증 생략. 망가뜨린 모듈은 spirv-val이 종료 코드 1로 거절
  - [X] 쓰는 외부 라이브러리와 라이선스를 기록했습니다 (NFR-021) — 2026-12-04 METAL-DESIGN §7.1(Mesa, Vulkan-Headers, LLVM, SPIRV-Tools, SPIR-V 상수)
- WI-12.001b
  - [X] 내려받을 LLVM 소스의 버전·SHA256을 고정하고 사용자 승인 뒤 받았습니다 — 2026-12-04 사용자 승인 "내려받기 승인". GitHub llvm/llvm-project 릴리스 `llvmorg-19.1.7`의 llvm·cmake·third-party 소스(monorepo 대신 3개), LLVM 릴리스 키 `D574BD5D1D0E98895E3BF90044F2485E45D59042`(Tobias Hieta)로 gpg 서명 확인. SHA256을 `converter/llvm/build-llvm.sh`에 고정: `llvm-19.1.7.src.tar.xz` `96f833c6ad99a3e8e1d9aca5f439b8fd2c7efdcf83b664e0af1c0712c5315910`, `cmake-19.1.7.src.tar.xz` `11c5a28f90053b0c43d0dec3d0ad579347fc277199c005206b963c19aae514e3`, `third-party-19.1.7.src.tar.xz` `b96deca1d3097c7ffd4ff2bb904a50bdd56bec7ed1413ffb0d1d01af87b72c12`
  - [X] VM에서 Support·Core·BitReader 등 필요한 라이브러리만 정적 빌드하는 스크립트가 종료 코드 0으로 끝나고, 크기와 라이선스를 기록했습니다 — 2026-12-04 `converter/llvm/build-llvm.sh`(작업 폴더 저장소 옆 `llvm-air`) 종료 코드 0, 148초(4코어). 백엔드·도구·시험·zlib 등 모두 끄고 `bitreader core`에 필요한 8개(BitReader, Core, Remarks, BinaryFormat, TargetParser, BitstreamReader, Support, Demangle)만 빌드, 라이브러리 11.7 MB·헤더 28 MB, 시스템 라이브러리 `-lm`, 개인 경로 검사 통과. 링크 확인 프로그램(`converter/llvm/link-check.cpp`)이 기준 커널 4개의 `.air`를 모두 읽음(리눅스 Debian LLVM도 같음). 라이선스는 METAL-DESIGN §7.1
- WI-12.002
  - [X] 기준 커널 함수 객체의 `-bitcodeData`(AIR 비트코드 래퍼)에서 머리·길이·오프셋을 검증하고 비트코드 구간을 꺼냅니다 — 2026-12-04 `converter/src/air/BitcodeWrapper.cpp`: LLVM 공개 Bitcode Wrapper 형식(magic·version 0·offset·size)과 비트코드 매직 'BC' 0xC0DE를 검사하고 구간을 꺼냄(래퍼 없는 비트코드도 받음). fixture 8개(커널 4개 × 소스·metallib 경로의 `-bitcodeData`, `converter/tests/fixtures/`)를 모두 받음. C API는 잘못된 래퍼를 `VVAIR2SPV_INVALID_INPUT`과 원인으로 돌려줌
  - [X] 잘린 파일·넘치는 길이·무작위 입력 시험이 ASan·UBSan에서 통과합니다 — 2026-12-04 리눅스·macOS 모두 통과(시험 15개): 잘못된 래퍼 10가지가 원인과 함께 거절, 모든 앞부분 길이 32,744가지 중 비트코드가 끝난 뒤 72가지만 받음, 무작위 입력 60,000개(바이트 변형 40,000 + 무작위 버퍼 20,000) 충돌 없음(리눅스 0.12초, macOS 0.19초)
- WI-12.003
  - [X] 기준 커널의 함수, 인자, 기본 블록, 명령을 내부 표현으로 읽습니다 — 2026-12-04 `converter/src/air/AirReader.cpp`(LLVM BitReader)가 fixture 8개를 모두 내부 표현(`converter/src/ir/Ir.hpp`: 형식·상수·명령·블록·`!air.kernel` 인자 역할·위치·주소 공간·접근)으로 읽음. 지원 밖 명령 0, 모든 참조가 범위 안, add_arrays의 인자 5개·블록 3개·명령 순서, matmul의 `uint2` 위치·구조체 GEP·phi, prefix_sum·reduce_sum의 threadgroup 인자·내장 변수 3종·`air.wg.barrier`를 기준대로 확인. 리눅스(Debian LLVM)·macOS(정적 LLVM) 모두 시험 21개 통과
  - [X] 읽을 수 없는 비트코드는 원인을 담은 오류로 끝납니다 — 2026-12-04 망가진 비트코드는 `VVAIR2SPV_INVALID_INPUT`과 LLVM 원인(예: `cannot read bitcode: Malformed block`), 없는 커널 이름은 `VVAIR2SPV_INVALID_ARGUMENT`과 있는 커널 목록으로 끝남. 무작위 비트코드 시험은 WI-12.007
- WI-12.004
  - [X] 모듈·타입·상수·함수·산술 변환 결과가 `spirv-val`을 통과합니다 — 2026-12-04 `converter/src/spirv/Generator.cpp`: 형식(bool, i8~i64, f16~f64, 벡터 2~4, 배열, 구조체)·상수(정수, 실수, bool, undef/poison, 0, 합성)·진입점 함수·정수/실수 산술·icmp 10종·fcmp 16종·select·변환 10종·벡터 원소 접근을 생성. 시험 모듈 6개(정수, 실수, 변환과 폭별 기능, bool, 벡터, 하네스)가 리눅스 `spirv-val --target-env vulkan1.2`를 통과하고, macOS가 만든 같은 모듈이 바이트 단위로 같음. 시험 28개(리눅스·macOS). 분기·phi는 WI-12.005, 커널 인자·메모리·호출은 WI-12.006으로 담당 WI를 담은 오류로 끝남
- WI-12.005
  - [X] 분기·반복이 있는 기준 커널의 변환 결과가 `spirv-val`을 통과하고 실행 결과가 기준과 같습니다 — 2026-12-04 구조화(`converter/src/spirv/Structurizer.cpp`)와 phi·분기·합류 명령 생성. 흐름 모양 시험 8개 + WI-12.006 뒤 기준 커널 8개(커널 4개 × 소스·metallib 경로)가 C API로 끝까지 바뀌어 리눅스 `spirv-val`을 통과하고 macOS 결과와 바이트 단위로 같음. 리눅스 호스트의 RADV GFX1151(VM의 Venus가 명령을 넘기는 같은 GPU·드라이버)에서 `converter/run-kernels.sh`로 실행해 CPU 기준값과 비교 16건 모두 일치(add_arrays 1000·4096, matmul 17×23×31·64×64×64, prefix_sum 1000/64·256/256, reduce_sum 1000/64·4096/128, 두 경로 각각). 대조: add_arrays를 빈 커널로 바꾸면 불일치로 실패. 번들 경로에서의 실행은 WI-11.007·P13에서 다시 확인
- WI-12.006
  - [X] Metal 인자 번호와 Vulkan descriptor 배치의 대응표를 설계 문서에 남겼습니다 — 2026-12-04 METAL-DESIGN §5.3(버퍼 set 0 binding n, threadgroup 메모리 SpecId 100+n, threadgroup 크기 SpecId 0·1·2, 내장 변수 4종, barrier, 번들이 할 일)
  - [X] threadgroup 메모리와 barrier를 쓰는 기준 커널의 결과가 기준과 같습니다 — 2026-12-04 prefix_sum·reduce_sum 포함 기준 커널 8개(커널 4개 × 소스·metallib 경로)가 C API로 끝까지 바뀌어 리눅스 `spirv-val`을 통과하고 macOS 결과와 바이트 단위로 같음. 리눅스 호스트의 RADV GFX1151(VM의 Venus가 명령을 넘기는 같은 GPU·드라이버)에서 `converter/run-kernels.sh`로 실행해 CPU 기준값과 비교 16건 모두 일치(add_arrays 1000·4096, matmul 17×23×31·64×64×64, prefix_sum 1000/64·256/256, reduce_sum 1000/64·4096/128, 두 경로 각각). 대조: add_arrays를 빈 커널로 바꾸면 불일치로 실패. 번들 경로에서의 실행은 WI-11.007·P13에서 다시 확인
- WI-12.007
  - [X] 지원 범위 밖의 명령·내장 함수를 만나면 이름을 담은 오류를 돌려줍니다 — 2026-12-04 `converter/tests/fixtures/unsupported.metal`의 커널 6개를 우리 장치에서 컴파일한 비트코드로 시험: 텍스처 인자(`air.texture`), 원자 연산(`air.atomic.global.add.u.i32`), 수학 함수(`air.fast_sin.f32`), half(`f16`), uchar(`i8`), SIMD(`air.simd_sum.f32`) 모두 `VVAIR2SPV_UNSUPPORTED`와 이름을 담은 원인으로 끝남
  - [X] 무작위 입력 시험(시간과 횟수 기록)에서 충돌이 없습니다 (NFR-019) — 2026-12-04 fixture 14개의 비트코드를 무작위로 바꾸거나 잘라 입력마다 fork한 자식에서 끝까지 변환(`converter/tests/FuzzTests.cpp`). 리눅스 기본(fixture마다 300회) 4,200건 117.7초: LLVM 파싱 중 충돌 61건(1.45%). 리눅스 큰 시험(fixture마다 1,500회) 21,000건 684.8초: LLVM 파싱 중 충돌 372건(1.77%), 성공 출력 14종. macOS(ASan) 4,200건 2,185.6초: LLVM 파싱 중 충돌 61건(1.45%), 출력 27개가 리눅스와 바이트 단위로 같음. 우리 코드 충돌 0, 성공한 결과는 모두 spirv-val 통과. 시험 도중 잘못된 SPIR-V 8건(규칙을 어긴 IR 7건, 구조화되지 않은 흐름 1건)을 찾아 LLVM 검증기(`verifyModule`)와 구조화기 출구 검사로 막음. LLVM 파싱 중 충돌은 NFR-019 v2.9(사용자 결정)대로 비율만 기록

### P13. Metal compute 통합 시험

M7의 인수 기준(AC-14~18)을 overlay에서 확인합니다. 세부 작업은 PHASE-PLAN-13에 있습니다(2026-12-04 시작).

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-13.001 | 기준 compute 커널 묶음과 결과 비교 도구 | 2 |
| [X]    | WI-13.002 | 무작위 입력, 강제 종료, reset 시험 | 2 |
| [X]    | WI-13.002b | metallib 사전 검증 (파생, 2026-12-04 사용자 결정) | 2.5 |
| [X]    | WI-13.003 | 회귀와 성능 기록 | 1.5 |
| [X]    | WI-13.004 | 문서와 배포 판단 | 1.5 |

- WI-13.001
  - [X] AC-16의 기준 커널 묶음이 모두 CPU 기준과 같습니다 — 2026-12-04 overlay `tests/metal/mtlcompute.m`: 기준 커널 4개 × 소스·metallib × Shared·Private, 경계 크기(원소 1, threadgroup 1024, 원소 400만), 한 인코더의 잇단 dispatch 16개, 4개 큐 동시 제출, 무작위 크기 500건이 모두 CPU 값과 같음(5회 731개·무작위 521개 검사 실패 0). 시험 뒤 번들·커널 자원이 시작 값. AC-15도 그대로(허용 프로세스만 장치 1개, WindowServer 0개) (METAL-ANALYSIS MA-44)
- WI-13.002
  - [X] AC-17·AC-18을 통과했습니다 — 2026-12-05 overlay: AC-18 통과(강제 종료 50회·장치 reset 3회에서 패닉 없음, 자원이 시작 값, 다른 Vulkan 프로세스·화면 정상, reset 순간 일하던 Metal 프로세스의 SIGSEGV는 V-12로 기록, MA-46). AC-17 통과: 망가뜨린 metallib에서 우리 코드 충돌 0, Metal 안 abort 0(WI-13.002b 뒤), 멈춤 0. LLVM 비트코드 파싱 안 충돌은 NFR-019 v2.9대로 기록(WI-13.002 77건, 해시를 다시 맞춘 1000개에서 64건, 메모리를 늘리는 경우는 변환 감시가 1초 남짓에 끝냄). macOS 변환기 무작위 입력 재확인 4,200건에서 우리 코드 충돌 0 (MA-45, MA-47)
- WI-13.002b
  - [X] metallib 형식(헤더, 함수 목록, 해시)을 우리 파일과 Apple 도구 출력의 대조로 확인해 METAL-ANALYSIS에 기록했습니다 (NFR-020) — 2026-12-05 overlay: 해시는 함수 모듈의 SHA-256, 함수 종류 0~8, 태그 인코딩 확인(MA-47)
  - [X] 번들이 metallib을 Metal에 넘기기 전에 검사하고, 잘못된 metallib은 `nil`과 `NSError`로 끝납니다 (REQ-101) — 2026-12-05 overlay: `VVMetalLibraryCheck`, data·URL·file·기본 라이브러리 다섯 경로에서 `MTLLibraryErrorDomain` 1, 정상 metallib 279개 거부 0(MA-47)
  - [X] 망가뜨린 metallib 시험에서 Metal 안 abort가 0이고, 정상 metallib과 기준 커널 결과는 그대로입니다 (AC-17) — 2026-12-05 overlay: 망가뜨린 1000개 모두 `nil`, 해시를 다시 맞춘 1000개에서 Metal 안 abort 0(LLVM 안 64건 기록), `mtlcompute` 실패 0(MA-47)
- WI-13.003
  - [X] AC-14를 통과했습니다 — 2026-12-05 overlay: `vvideo_metal` 끔(번들 설치한 채·제거한 채) 모두 Metal 장치 0, 모드 전환 100회 실패 0(T-08 복원 제외), 잠자기 3회(사용자), `vk_check` long job만 실패(T-15), 객체 수·패닉 변화 없음. 부팅 직후 WindowServer CPU는 WI-10.004와 비슷, 번들 제거 직후 첫 부팅의 높은 부하는 완전 재시작 뒤 재현 안 됨(MA-48)
  - [X] NFR-023의 실행 시간 비교를 기록했습니다 — 2026-12-05 overlay `mtlbench`·`vkbench`: 단일 dispatch는 Metal·Vulkan 직접 모두 약 10 ms(V-05), 256개 묶음의 하나당 비용은 두 경로가 비슷, Metal 생성 1~3 ms(변환 포함), CPU 값과 같음(MA-49). Metal 부하 1시간: 프로세스 71개 성공, 끝 자원 시작 값, 새 패닉 없음(MA-50)
- WI-13.004
  - [X] `docs/METAL.md`(한·영)와 INSTALL에 켜는 법, 한계, 롤백을 적었습니다 — 2026-12-05: `docs/METAL.md`·`METAL.en.md`(되는 것, 켜는 법, 쓰는 법, 한계, 진단, 롤백, 시험 요약), INSTALL §10을 절차 전용으로 정리하고 METAL.md로 연결, README 상태·문서·폴더 갱신. 문서의 명령(`metal-stats.sh`, 번들 로그, `mtlcompute`)과 변환 범위 밖 예(`sqrt`)를 overlay에서 확인. 배포 판단 자료 WI-13.004-release-decision
  - [X] 배포 여부와 버전을 사용자가 정했습니다 — 2026-12-05 사용자 결정 "A안": `main` 병합과 `v0.10.0` 태그, 바이너리 릴리스 없음(개인 사용, Q-06 A). release 빌드 확인(2026-12-05 overlay): 번들 release 빌드 설치, `mtlcompute` 255개 실패 0, 망가뜨린 metallib 1000개 모두 `nil`, 해시를 다시 맞춘 1000개에서 Metal 안 abort 0·멈춤 0·파이프라인 단계 66건(debug 64건, 늘어난 237·629번도 리눅스 ASan으로 LLVM 안 메모리 오류, 우리 코드 0), 10분 부하 프로세스 14개 성공·자원 시작 값·새 패닉 없음(끝 복원 실패는 T-08), 허용 안 함 0개·허용 1개, 시험 도구 밖 충돌 보고서 0. kext release 빌드, 단위 시험 161개·변환기 시험 45개 실패 0

### P14. WindowServer 조사와 설계

M8의 조사 단계입니다(REQUIREMENT v3.1 §5.10, REQ-115~117·119, NFR-025·026). WindowServer가 Metal 장치를 쓰려면 무엇이 필요한지 관찰해 METAL-ANALYSIS에 적고, 합성 구현(M9)의 설계와 규모를 정리한 뒤 사용자가 계속 여부를 정합니다. 시험은 새 시험용 VM(overlay, SIP 0x203)에서만, 위험이 낮은 관찰(허용 프로세스, 커널 기록)부터 합니다. WindowServer에 장치를 보여 주는 시험(WI-14.004) 전에 복구 경로(WI-14.001)를 먼저 확인합니다. 세부는 phases/PHASE-PLAN-14.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-14.001 | 시험 환경 재구성과 복구 경로 확인 | 1.5 |
| [X]    | WI-14.002 | WindowServer 켬 조건과 관찰 기록 장치 | 2 |
| [X]    | WI-14.003 | 허용 프로세스에서 QuartzCore·CAMetalLayer 경로 관찰 | 2.5 |
| [X]    | WI-14.004 | WindowServer가 장치에 부르는 Metal API 관찰 | 3 |
| [X]    | WI-14.005 | user client type 0·4의 역할과 호출 관찰 | 3 |
| [X]    | WI-14.005b | type 0·4 블랙박스 실험 (파생, 2026-12-05 사용자 결정) | 3 |
| [X]    | WI-14.006 | WindowServer 셰이더와 변환 범위 | 2 |
| [X]    | WI-14.007 | 설계와 계속 여부 결정 (M8) | 2.5 |
| [X]    | WI-14.008 | M8 판단 실험: Venus 전송을 가속기 서비스로, WindowServer의 Metal 합성기 조건 관찰 | 10 |
| [X]    | WI-14.009 | M8 재결정 | 1 |

- WI-14.001
  - [X] 원본 디스크에서 새 overlay를 만들고 kext 0.10.0, release 번들, SIP 0x203, `vvideo_3d=1 vvideo_metal=1`로 M7 상태(`mtlcompute` 실패 0)를 다시 만들었습니다 — 2026-12-05 overlay: 장치 허용 안 함 0개·허용 1개, `mtlcompute` 255개 실패 0. SIP 변경은 `tests/metal/p10-overlay.sh sip 0x203`으로 추가
  - [X] 복구 경로를 실제로 해 봤습니다 (REQ-117, NFR-025) — 2026-12-05: OpenCore 부팅 화면에서는 boot-args를 바꿀 수 없어(부팅마다 `config.plist` 값이 NVRAM에 다시 쓰임, OpenShell 항목 없음) 경로를 바꿈(사용자 결정 "바꿔서 시험"). (b) SSH로 번들 제거·재부팅 성공, (d) 호스트 overlay 사본 되돌리기 성공, Recovery는 Apple 로고에서 멈춰 제외(사용자 결정 "Recovery 제외")
  - [X] 절차를 INSTALL §10.5에 맞춰 고치고 시험 VM 준비 순서를 PHASE-PLAN-14에 남겼습니다 — INSTALL §10.5·§7.1(한·영), REQUIREMENT v3.2(REQ-117, Q-22 근거 정정), PHASE-PLAN-14 §3
- WI-14.002
  - [X] `vvideo_metal_ws=1`일 때만 커널이 서비스 속성으로 알리고 번들이 WindowServer를 허용합니다. 없으면 M7과 같습니다(단위 시험과 overlay 확인) (REQ-116, Q-22) — 2026-12-05: 커널 `allowWindowServer`(단위 시험 `metal_windowServer_needsPublishAndRequest`, 전체 162개 실패 0), 속성 `VVMetalWindowServer`. overlay(켬 조건 없음): 속성 없음, WindowServer로 가장한 프로세스도 장치 0개, WindowServer 번들 로그 0줄(MA-51). 켬 조건이 있을 때 실제로 허용되는지는 WindowServer에 장치를 보이는 일이라 WI-14.004 첫 단계에서 확인
  - [X] 번들이 장치·객체에 불린 선택자(구현하지 않은 것 포함), 기능 조회, 만든 객체 종류를 프로세스별로 기록합니다(시험용 기록, 켬 조건이 있을 때만) — `VVMetalObserve`(반환값 요지, `respondsToSelector:` NO, 인식하지 못한 선택자), `scripts/metal-observe.sh`. 켜는 조건은 `VVMETAL_OBSERVE=1` 또는 WindowServer 허용(WI-14.003이 WindowServer 없이 관찰하도록 나눔). 메서드 821개 관찰, 비트필드 6개만 제외, 관찰을 켜도 `mtlcompute`·`mtlbench` 결과 같음(MA-51)
  - [X] 켬 조건 없이 AC-14·15가 그대로 통과합니다 — AC-15: 허용 안 함 0개·허용 1개·WindowServer 0개. 새 kext로 `p10-regress.sh`: 모드 전환 100회 실패 0, `vk_check` long job만 실패(T-15), 패닉 없음. 첫 실행에서 디스플레이 잠자기로 전환 22회 실패 → 스크립트가 `caffeinate -d`로 잠자기를 막게 고침. AC-14의 Metal 끔 상태는 다시 돌리지 않음(끔일 때 바뀐 코드 경로 없음, 단위 시험으로 확인)
- WI-14.003
  - [X] `VVMETAL_ENABLE=1`로 실행한 시험 앱(CALayer 합성, `CAMetalLayer` drawable)에서 QuartzCore가 장치에 부르는 API와 요구하는 기능을 기록했습니다 — 2026-12-05 `MtlCALayer.app` layer·metal·iosurface 모드: 층 합성·흐림은 장치를 쓰지 않음(장치 식별 질의만), `CAMetalLayer`는 drawable마다 `newTextureWithDescriptor:iosurface:plane:`을 요구, `respondsToSelector:` NO·인식 못한 선택자 0(MA-52)
  - [X] 텍스처·IOSurface·drawable·공유 이벤트 등 지금 없는 객체 가운데 필요한 것의 목록이 있습니다 — IOSurface 텍스처(REQ-112), 렌더 인코더와 clear·store 렌더 패스(REQ-111), drawable 표시(REQ-113). 힙·공유 이벤트·샘플러는 요구되지 않음. `acceleratorPort`가 0인 영향은 MU-18로 남김
  - [X] 결과를 METAL-ANALYSIS(MA-51~)에 남겼습니다 — MA-52, MU-18. 시험 뒤 커널 자원이 시작 값, 새 충돌·패닉 없음
- WI-14.004
  - [X] WI-14.001의 복구 경로를 확인한 뒤, 켬 조건을 켜고 재부팅해 WindowServer가 장치를 쓰려 할 때 부른 API, 요구한 기능, 실패 지점과 WindowServer·로그인 동작을 기록했습니다 — 2026-12-05: 장벽 셋(AMFI 라이브러리 검증, Venus user client 접근 제한, WindowServer 샌드박스의 `VirtioGpuUserClient` 열기 거부). 시험 설정(AMFI 해제, uid 88 허용)으로 앞의 둘을 넘어도 샌드박스에서 막혀 장치가 만들어지지 않아 Metal API 호출은 없음(MA-53, MU-19)
  - [X] 장치를 쓰다 실패할 때 WindowServer가 다른 경로(2D)로 물러나는지, 로그인할 수 없게 되는지를 기록했습니다 (REQ-117) — 모든 단계에서 `Software compositor activated`로 CPU 합성으로 물러남. 로그인·화면·모드 전환 정상. 시험 뒤 SSH로 되돌려 M7 상태(AC-15) 확인
  - [X] 합성 한 프레임에 필요한 명령 버퍼 수(또는 추정)와 그에 따른 10 ms 완료 확인의 영향을 기록했습니다 (NFR-026) — 측정 불가: 장치가 만들어지지 않음(MA-53). 사용자 결정(2026-12-05 "완료 처리")으로 이 측정은 WindowServer 경로가 열린 뒤(M9)로 넘김
- WI-14.005
  - [X] 시험용 커널이 type 0·4 user client를 열게 하고 각 호출(선택자, 입력·출력 크기)을 기록한 뒤 실패로 돌려주어, WindowServer가 부르는 순서를 METAL-ANALYSIS에 남겼습니다 (MU-14) — 2026-12-05 `spike/ws-uc` `VVAccelProbeUserClient`: type 0을 13번(선택자 7, scalar 2), type 4를 2번(선택자 0, scalar 입력 1·출력 1) 열고 첫 호출 실패 뒤 다시 열지 않음. 샌드박스 거부 없음(MA-54)
  - [X] 공개 헤더(`IOAccelClientConnect.h`, `IOAccelSurfaceConnect.h`, `IOAccelTypes.h`)와 관찰을 대조해 각 호출의 역할을 아는 만큼 적고 모르는 것은 MU로 남겼습니다 — type 0 = `kIOAccelSurfaceClientType`, 선택자 7 = 헤더 순서의 `kIOAccelSurfaceSetIDMode`(값의 뜻은 헤더 비트와 맞지 않아 미확인), type 4는 헤더에 없음. MU-19 일부 해결(MA-54)
  - [X] IOSurface와 화면 출력(프레임버퍼)이 어떻게 이어지는지 관찰 결과를 기록했습니다 — 관찰 불가: WindowServer가 첫 호출에서 멈춤(MA-54). 사용자 결정(2026-12-05 "A. 블랙박스 실험")으로 파생 WI-14.005b에서 응답을 바꿔 가며 계속
- WI-14.005b
  - [X] type 0 선택자 7과 type 4 선택자 0에 성공으로 답하는 단계부터, 단계마다 응답 값(근거 또는 "실험 값")과 WindowServer의 다음 호출·동작을 METAL-ANALYSIS에 기록했습니다 (NFR-020 v3.3) — 2026-12-05 부팅 실험 4회(boot-arg 7·15·143·79): type 0은 선택자 7 → 17·9 → 3(잠금, 88바이트 = `IOAccelSurfaceInformation`)으로 진행, type 4는 선택자 0 → 4·7·8 반복. 응답 값과 근거는 MA-55
  - [X] 정한 범위(3 man-day 또는 부팅 실험 12회) 안에서 IOSurface·표면 메모리·화면 출력과 이어지는 호출까지 갔거나, 더 갈 수 없는 이유를 기록했습니다 — 표면 메모리까지 감: 잠금에 표면 정보를 주자 WindowServer가 그 주소에 합성 결과를 씀(backing 없는 표면은 주소 0이라 충돌). 더 갈 수 없는 이유: 화면 표면의 실제 메모리와 type 4 입력의 뜻을 정해야 함(멈추는 조건). 12회 중 4회 사용
  - [X] 실험마다 복구(SSH 또는 호스트 사본)와 M7 상태 재확인을 했습니다 — 실험 3은 WindowServer 충돌 반복으로 로그인 불가 → SSH로 boot-args 복구. 실험마다 M7 상태(AC-15, `mtlcompute` 255개 실패 0) 확인
- WI-14.006
  - [X] WindowServer·QuartzCore가 파이프라인을 만들 때 넘긴 함수 비트코드를 모아 변환기에 넣고, 지원하지 않는 AIR 요소의 목록과 빈도를 만들었습니다 — 2026-12-05: 실행 중에는 WindowServer가 파이프라인을 만들지 않아(MA-53~55) 디스크의 SkyLight·QuartzCore metallib(함수 198개)을 입력으로 씀. 변환 0개·충돌 0개, 정점·조각 175개는 진입점 종류, 계산 23개는 텍스처·imageblock 인자에서 끝남. 내장 함수 계열별 빈도와 half 사용(74개)은 MA-56
  - [X] REQ-118의 변환 범위 표 초안(정점·조각 진입점, `half`, 수학 함수, 텍스처)을 METAL-DESIGN에 남겼습니다 — METAL-DESIGN §5.4(1단계: 정점·조각, 2D 텍스처·샘플러, half·변환, 수학, 미분·discard, 함수 상수 / 2단계: 그 밖의 텍스처, SIMD·quad / 범위 밖: imageblock·타일)
- WI-14.007
  - [X] METAL-DESIGN에 WindowServer 합성 설계(번들 구조 K2 확장 대 `MTLIOAccel*`, 커널 type 0·4 필요 여부, 텍스처·IOSurface, 복구) 와 규모 추정이 있습니다 — 2026-12-05 METAL-DESIGN §10(경로, 구성 요소 설계안, 시험)과 결정 자료 3절(규모 약 60~110 man-day)
  - [X] AC-19~22를 확정하거나 고칠 문장, REQ-110~113·118의 우선순위 제안, Q-23(커널 작업)·Q-24(성능 목표)의 결정 자료가 있습니다 — 결정 자료 5절(Q-23·Q-24, REQ-110~113·118, AC-19~22, AMFI 해제)
  - [X] P15 이후 Phase·WI 초안과 공수가 있습니다 — 결정 자료 3절(가~바, 공수와 불확실성). Phase·WI로 옮기는 것은 WI-14.009 결정 뒤
  - [X] 사용자가 계속 여부를 결정했습니다 (M8) — 2026-12-05 사용자 결정 "B. 판단 실험 먼저"(Q-23 커널 작업 허용, Q-24 뒤로). M8 결정 지점은 WI-14.009로 옮김
- WI-14.008
  - [X] 가속기 서비스의 user client로 Venus 전송을 제공하고, WindowServer(AMFI 해제, `vvideo_metal_ws=1`)에서 샌드박스 거부 없이 Metal 장치가 만들어지는지 확인했습니다 (MU-19) — 2026-12-05: 커널 type 0x56(`VirtioGpuUserClient`를 가속기 서비스에서, 켬 조건일 때만), Mesa `VN_VVIDEO_SERVICE=accelerator`, 번들이 WindowServer일 때 설정. WindowServer에서 샌드박스 거부 없이 장치 생성(MU-19 해결)
  - [X] 장치를 받은 WindowServer가 부르는 API·기능 조회와 합성기 선택 결과(SkyLight 로그)를 METAL-ANALYSIS에 기록했습니다 — `isHeadless`=NO면 "Metal compositor activated", 실제 `acceleratorPort`면 합성기 만들기로 진입, 명령 큐 SPI 25개를 채우자 샘플러·깊이·스텐실(nil)에서 되풀이(MA-57)
  - [X] 정한 범위(10 man-day 또는 부팅 실험 12회) 안에서 Metal 합성기로 가는 조건을 찾았거나, 더 갈 수 없는 이유를 기록했습니다. 실험마다 복구와 M7 상태 확인을 했습니다 — 부팅 실험 4회: 합성기 조건을 찾음. 실험 3은 충돌 반복으로 SSH 복구. 실험 뒤 M7 상태(AC-15, `mtlcompute`, `vk_check`, `p10-regress.sh`)
- WI-14.009
  - [X] WI-14.008 결과로 결정 자료를 고치고 사용자가 M9 계속·범위 축소·멈춤을 결정했습니다 (M8) — 2026-12-05 결정 자료 §7, 사용자 결정 "A' 단계로 계속". P15 추가, REQUIREMENT v3.5(REQ-111·112·118 M, Q-27 추가)

### P15. WindowServer 합성 1단계: 첫 프레임

M9의 첫 단계입니다(REQUIREMENT v3.5, M8 재결정 "A' 단계로 계속"). WindowServer의 Metal 합성기(METAL-ANALYSIS MA-57)가 우리 장치로 첫 프레임을 그리기까지 필요한 객체와 셰이더를 만들고, 끝에서 화면 출력 경로를 관찰해 다음 단계를 정합니다(**M9a**). 시험은 시험 VM(SIP 0x203, `vvideo_metal_ws=1`, `amfi_get_out_of_my_way=1`)에서만, 매번 호스트 사본과 SSH 복구를 먼저 확인합니다(NFR-025). 기본 상태(켬 조건 없음)는 M7과 같아야 합니다. 세부는 phases/PHASE-PLAN-15.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-15.001 | 명령 버퍼 SPI와 합성기 요구 메서드 목록 확장 | 2 |
| [X]    | WI-15.002 | 샘플러·깊이·스텐실 상태 객체 | 2 |
| [X]    | WI-15.003 | 텍스처(일반·IOSurface 텍스처)와 텍스처 blit | 5 |
| [X]    | WI-15.004 | 변환기: 정점·조각 진입점과 단계 입출력 | 5 |
| [X]    | WI-15.005 | 변환기: 텍스처 표본·샘플러, half, 수학 함수, 함수 상수, 미분·discard | 6 |
| [X]    | WI-15.006 | 렌더 파이프라인·렌더 패스·렌더 인코더 | 6 |
| [X]    | WI-15.007 | 첫 프레임 관찰과 화면 출력 경로 조사, 다음 판단 (M9a) | 3 |

- WI-15.001
  - [X] `MTLCommandBufferSPI`·`MTLDeviceSPI`에서 합성기가 부르는 메서드를 런타임 메타데이터와 관찰 기록으로 정리하고, 필수 메서드를 채웠습니다 — 2026-12-06: `MTLCommandBufferSPI` 필수 19개 채움, `MTLDeviceSPI`는 빠진 것 없음. WindowServer 합성기가 요구한 것: 샘플러 5종·깊이·스텐실 1종·힙 1종(MA-58). 그 뒤 객체는 WI-15.002 뒤 같은 관찰로 이어 봄
  - [X] 관찰 기록에 WindowServer가 만든 객체의 서술자(형식·크기·용도) 요지가 남습니다 — `VVMetalObserve`의 `desc` 기록(텍스처·샘플러·깊이·스텐실·렌더 파이프라인·힙·렌더 패스·IOSurface), `scripts/metal-observe.sh`에 표시
- WI-15.002
  - [X] `newSamplerStateWithDescriptor:`와 `newDepthStencilStateWithDescriptor:`가 Vulkan 객체를 만들어 돌려주고, 허용 앱 시험으로 확인했습니다 (REQ-112) — 2026-12-06: `mtlstate` 286개 실패 0, 해제는 호스트 렌더 서버 메모리로 확인. WindowServer 합성기는 다음으로 IOSurface 텍스처를 요구하고, nil이면 WindowServer가 중단됨(MA-59). 다음 WindowServer 시험은 WI-15.003 뒤
- WI-15.003
  - [X] 2D 텍스처(합성기가 요구하는 형식), IOSurface 텍스처(`newTextureWithDescriptor:iosurface:plane:`), 텍스처 업로드·읽기·blit이 허용 앱 시험에서 맞습니다 (REQ-112) — 2026-12-06: `mtltexture` 146개 실패 0, IOSurface 왕복 포함. GPU → IOSurface 되돌리기 1080p 약 27 ms·4K 약 102 ms(MA-60)
  - [X] `CAMetalLayer` 시험 앱의 drawable 텍스처가 생깁니다(MA-52) — 150프레임 모두 drawable 텍스처 있음(MA-60)
- WI-15.004
  - [X] 변환기가 정점·조각 진입점, 단계 입출력(위치·보간), 정점 버퍼 인자를 SPIR-V로 만들고 `spirv-val`과 리눅스 RADV 실행으로 확인했습니다 (REQ-118) — 2026-12-06: 시험 셰이더 7개, `converter/run-render.sh` 8개 비교 불일치 0, `[[stage_in]]` 속성 포함, 커널 결과는 변경 전과 바이트 동일(MA-61, METAL-DESIGN §5.5)
- WI-15.005
  - [X] 텍스처 표본·읽기·쓰기, 샘플러, half, `GLSL.std.450` 수학 함수, 함수 상수, 미분·discard를 변환하고 SkyLight 셰이더 중 합성기가 실제로 쓰는 것이 변환됩니다 (REQ-118, METAL-DESIGN §5.4) — 2026-12-06: SkyLight 특수화 모듈 46개 중 43개 변환·`spirv-val` 통과(남은 3개는 framebuffer fetch), RADV 렌더 비교 13개 불일치 0. 함수 상수는 Metal 특수화 결과를 받는 것으로 바꿈(MA-62, METAL-DESIGN §5.6)
- WI-15.006
  - [X] 렌더 파이프라인·렌더 패스·렌더 인코더(그리기, 정점·조각 인자, 텍스처·샘플러 바인딩)로 허용 앱 시험의 결과 이미지가 기준과 같습니다 (REQ-111) — 2026-12-06: `mtlrender` 이미지 9개 불일치 0, `MtlCALayer` 창에 렌더 패스 결과 표시(사용자 확인), 기존 시험 그대로(MA-63, METAL-DESIGN §10.5)
- WI-15.007
  - [ ] WindowServer가 Metal 합성기로 우리 장치에 제출한 첫 프레임과 그 뒤 화면 출력에 쓰는 경로(IOSurface, type 0·4, 디스플레이 파이프)를 METAL-ANALYSIS에 기록했습니다 — 2026-12-06: 첫 프레임 전 단계까지 기록(MA-64: 파이프라인·IOSurface 렌더 패스까지, QuartzCore 셰이더 변환 실패로 중단). 첫 프레임과 출력 경로는 M9b로 넘김(사용자 결정)
  - [X] 다음 단계(P16~) 계획과 공수, Q-27 판단 자료가 있고 사용자가 결정했습니다 (M9a) — 2026-12-06: `work-items/WI-15.007-m9a-decision.md`, 결정 B(변환기 보강 약 8일 후 WindowServer 재시험, M9b), Q-27 A 유지

### P16. WindowServer 합성 2단계: 변환기 보강과 재시험

M9a 결정 B(2026-12-06, REQUIREMENT v3.6)에 따른 단계입니다. P15의 WindowServer 시험은 QuartzCore가 실행 중에 만든 셰이더의 변환 실패(구조화되지 않은 제어 흐름)로 멈췄습니다(METAL-ANALYSIS MA-64). 변환 실패 진단으로 실제 셰이더를 모으고, 구조화 제어 흐름·`switch`와 작은 빈틈을 보강한 뒤 WindowServer를 다시 시험해 다음 단계를 정합니다(**M9b**). framebuffer fetch, imageblock, 성능은 범위 밖입니다. 시험 조건과 복구는 P15와 같습니다(NFR-025). 세부는 phases/PHASE-PLAN-16.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-16.001 | 변환 실패 진단과 실행 중 셰이더 수집 | 1.5 |
| [X]    | WI-16.002 | 변환기: 구조화 제어 흐름 확장과 `switch` | 4 |
| [X]    | WI-16.003 | 변환기: 작은 빈틈(16비트 인자, bool 변환, 정수 수학·텍스처, 점 크기) | 3 |
| [X]    | WI-16.004 | WindowServer 재시험과 다음 판단 (M9b) | 2 |

- WI-16.001
  - [X] WindowServer가 변환에 실패한 함수의 비트코드를 모아 리눅스에서 같은 실패를 재현하고, 실패 이유별 집계를 METAL-ANALYSIS에 남겼습니다. 기본 상태는 M7과 같습니다 — 2026-12-06: `TimgXc_Ialp` 1개(짧은 회로 `||`, "branch into another construct"). 합성기가 첫 실패에서 끝나 한 번에 하나씩 모임(MA-65). 허용 앱 `mtlfaildump` 실패 0, 로그 조각 복원 바이트 동일, 시험 뒤 M7 회귀 통과
- WI-16.002
  - [X] 다른 구조로 들어가는 분기, 이른 반환, 반복문 중간 탈출, 출구가 여럿인 반복문, `switch`의 시험 셰이더가 변환·`spirv-val`·RADV 비교를 통과하고, 모은 셰이더 가운데 제어 흐름 때문에 실패하던 것이 변환됩니다. 기존 시험 그대로, 무작위 입력 시험에서 우리 코드 충돌 0 (REQ-118, NFR-019) — 2026-12-06: 구조화 재작성과 `OpSwitch`(METAL-DESIGN §5.7). 시험 커널 8개와 `TimgXc_Ialp` 변환(전 4/9 → 9/9), RADV 24·번들 `mtlcompute` 273 검사 실패 0, 기존 fixture 출력 바이트 동일, 충돌 0(MA-66)
- WI-16.003
  - [X] 항목별 시험 셰이더가 변환·`spirv-val`·RADV 비교를 통과하고 QuartzCore 기본 라이브러리 변환율을 다시 쟀습니다 (REQ-118) — 2026-12-06: 정수 텍스처·정수 수학·bool 변환·pack/unpack·16비트 내장 변수·`threadgroups_per_grid`·`point_size`·`point_coord`·포인터 `bitcast`. RADV 커널 29·렌더 24, 번들 `mtlcompute` 289·`mtlrender` 40 실패 0. QuartzCore 100 → 131/168, 남은 것 imageblock 13·framebuffer fetch 8·사용자 함수 호출 13·SIMD 1(MA-67)
- WI-16.004
  - [X] WindowServer 재시험 결과와 다음 장애를 METAL-ANALYSIS에 기록했고, 사용자가 다음 단계를 정했습니다 (M9b). 시험 뒤 기본 상태는 M7과 같습니다 — 2026-12-06: 파이프라인 16개·명령 버퍼 2개 제출 뒤 `Xgc`(함수 호출·`alloca`)에서 중단(MA-68). `work-items/WI-16.004-m9b-decision.md`, 결정 B(P17: 함수 호출 인라인·지역 변수 약 6일 후 재시험, M9c), Q-27 A 유지

### P17. WindowServer 합성 3단계: 변환기 함수 호출과 재시험

M9b 결정 B(2026-12-06, REQUIREMENT v3.7)에 따른 단계입니다. P16의 재시험에서 합성기는 파이프라인 16개를 만들고 그리기를 제출했지만, QuartzCore UberShader `Xgc`의 인라인되지 않은 내부 함수 호출과 참조 지역 변수(`alloca`)에서 멈췄습니다(METAL-ANALYSIS MA-68). 변환기 IR 단계의 인라인(LLVM 라이브러리 추가 없음)과 `Function` 저장소 지역 변수를 넣고 WindowServer를 다시 시험해 다음 단계를 정합니다(**M9c**). 시험 조건과 복구는 P15·P16과 같습니다(NFR-025). 세부는 phases/PHASE-PLAN-17.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-17.001 | 변환기: 내부 함수 호출 인라인 | 3 |
| [X]    | WI-17.002 | 변환기: 지역 변수 `alloca` | 2 |
| [X]    | WI-17.003 | 시험과 분석 입력 재측정 | 1 |
| [X]    | WI-17.004 | WindowServer 재시험과 다음 판단 (M9c) | 2 |

- WI-17.001
  - [X] `noinline` 함수(값·포인터·텍스처 인자, 여러 반환, 함수 안의 호출)를 쓴 시험 셰이더가 변환·`spirv-val`·RADV 비교를 통과합니다. 재귀·간접 호출은 이름을 담은 오류, 함수 호출이 없는 기존 fixture 출력은 바이트 동일 (REQ-118) — 2026-12-06: IR 인라인(METAL-DESIGN §5.8). RADV 커널 31·렌더 25, 번들 `mtlcompute` 296 실패 0, 기존 출력 80개 동일. QuartzCore 131 → 141/168, `Xgc`는 `alloca`에서 멈춤(VM 변환 약 0.8초, MA-69)
- WI-17.002
  - [X] 참조 인자, 지역 배열(동적 첨자), 지역 구조체를 쓴 시험 셰이더가 변환·`spirv-val`·RADV 비교를 통과합니다. `alloca`가 없는 기존 fixture 출력은 바이트 동일 (REQ-118) — 2026-12-06: `Function` 변수. RADV 커널 34, 번들 `mtlcompute` 306 실패 0, 기존 출력 83개 동일. `Xgc`는 다음으로 3D 텍스처 표본에서 멈춤(MA-70)
- WI-17.003
  - [X] 시험 셰이더 결과가 RADV·번들에서 CPU 기준과 같고, `Xgc`가 변환·`spirv-val`을 통과합니다. QuartzCore 사용자 함수 호출 실패 13개가 사라지거나 남은 이유를 기록했습니다. 무작위 입력에서 우리 코드 충돌 0 (REQ-118, NFR-019) — 2026-12-06: 3D 텍스처 표본·`fmax3` 계열·half 미분·내장 입력 공유. `Xgc` 통과(VM 약 0.75초), QuartzCore 144/168, RADV 렌더 28·커널 34, 번들 `mtlcompute` 306 실패 0(MA-71)
- WI-17.004
  - [X] WindowServer 재시험 결과와 다음 장애를 METAL-ANALYSIS에 기록했고, 사용자가 다음 단계를 정했습니다 (M9c). 시험 뒤 기본 상태는 M7과 같습니다 — 2026-12-06: 파이프라인 30개·명령 버퍼 16개 완료 뒤, 동시 변환으로 `Xgc`가 벽시계 5초를 넘어 변환 감시가 중단(MA-72). `work-items/WI-17.004-m9c-decision.md`, 결정 B(P18: 감시를 CPU 시간 기준으로, 재시험·화면 관찰, M9d), Q-27 A 유지

### P18. WindowServer 합성 4단계: 변환 감시와 재시험

M9c 결정 B(2026-12-06, REQUIREMENT v3.8)에 따른 단계입니다. P17의 재시험에서 합성기는 변환 실패 없이 파이프라인 30개를 만들고 명령 버퍼 16개를 완료했지만, 로그인 중 동시 변환 부하로 `Xgc` 변환이 벽시계 5초를 넘어 번들의 변환 감시가 WindowServer를 끝냈습니다(METAL-ANALYSIS MA-72). 감시를 변환 스레드의 CPU 시간 기준으로 바꾸고 WindowServer를 다시 시험해 화면 출력 경로를 관찰한 뒤 다음 단계를 정합니다(**M9d**). 세부는 phases/PHASE-PLAN-18.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-18.001 | 변환 감시를 변환 스레드 CPU 시간 기준으로 | 0.5 |
| [X]    | WI-18.002 | WindowServer 재시험과 화면 관찰 | 1.5 |
| [X]    | WI-18.003 | 다음 판단 (M9d) | 0.5 |

- WI-18.001
  - [X] 큰 셰이더를 vCPU보다 많은 스레드로 동시에 변환해도 프로세스가 끝나지 않고, 멈춤 입력(MA-45)은 지금처럼 감시로 끝납니다. 기존 회귀 그대로 (REQ-101, NFR-019) — 2026-12-06: CPU 시간 기준, 시험 훅(spin 5.1초 CPU에서 SIGABRT, sleep 생존), 메모리 경로 그대로, `mtlguard` 24개 생성, 회귀 실패 0(MA-73)
- WI-18.002
  - [X] WindowServer 재시험 결과(첫 프레임 여부, 화면 관찰, 출력 경로 또는 다음 장애)를 METAL-ANALYSIS에 기록했습니다. 시험 뒤 기본 상태는 M7과 같습니다 (REQ-110·111, NFR-025) — 2026-12-06: 데스크톱이 우리 Metal 장치로 합성되어 표시됨(명령 버퍼 5802개 완료). 3D 텍스처·선 topology·Dock·모달·잔상이 남음(MA-74)
- WI-18.003
  - [X] M9d 결정 자료가 있고 사용자가 다음 단계를 정했습니다 — 2026-12-06: `work-items/WI-18.003-m9d-decision.md`, 결정 B(P19: 3D 텍스처·topology class 수정, 재시험·잔상 조사, M9e), Q-27 A 유지

### P19. WindowServer 합성 5단계: 결함 수정과 잔상 조사

M9d 결정 B(2026-12-06, REQUIREMENT v3.9)에 따른 단계입니다. P18의 재시험에서 WindowServer가 우리 Metal 장치로 데스크톱을 합성해 표시했지만(METAL-ANALYSIS MA-74, 첫 화면), Dock이 보이지 않고 종료 확인 모달이 경계만 보이며 창 이동에 끊김·잔상이 남았습니다. 번들 기록에 나온 두 결함(3D 텍스처, topology class Unspecified의 선 그리기)을 고치고, WindowServer를 다시 시험해 Dock·모달을 확인하며 잔상·끊김의 원인을 조사한 뒤 다음 단계를 정합니다(**M9e**). 세부는 phases/PHASE-PLAN-19.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-19.001 | 번들: 3D 텍스처 | 1.5 |
| [X]    | WI-19.002 | 번들: topology class Unspecified 파이프라인 | 1 |
| [X]    | WI-19.003 | WindowServer 재시험과 잔상·끊김 조사 | 1.5 |
| [X]    | WI-19.004 | 다음 판단 (M9e) | 0.5 |

- WI-19.001
  - [X] 3D 텍스처 왕복·blit·표본 시험이 CPU 기준과 같고, 기존 텍스처 시험은 그대로입니다 (REQ-112) — 2026-12-06: 3D 이미지·뷰, CPU 왕복(bytesPerImage), 버퍼·텍스처 사이 3D blit, 3D mipmap, 표본이 CPU 기준과 같음. `mtltexture` 168·`mtlrender` 46, 회귀 실패 0(MA-75)
- WI-19.002
  - [X] topology class를 지정하지 않은 파이프라인의 삼각형·선·점 그리기가 CPU 기준과 같고, 기존 렌더·사용 오류 시험은 그대로입니다 (REQ-111) — 2026-12-06: Unspecified 파이프라인은 묶음별 변형을 처음 그릴 때 만듦. 한 파이프라인으로 삼각형·선·선 스트립·점이 CPU 기준과 같고, class를 지정한 파이프라인의 선 그리기는 그대로 명령 버퍼 오류. `mtlrender` 51, 회귀 실패 0(MA-76)
- WI-19.003
  - [X] 재시험 결과(Dock·모달·잔상 관찰)와 잔상·끊김의 원인 후보·측정값을 METAL-ANALYSIS에 기록했습니다. 시험 뒤 기본 상태는 M7과 같습니다 (REQ-110, NFR-025) — 2026-12-07: Dock 표시(바탕 불투명), 메뉴 막대 투명, 모달은 경계만, 창 이동 원활, 포커스 잃은 창 깨짐. 측정: 명령 버퍼 초당 약 60개·오류 0, GPU 한 프레임 초과 63회, 낡은 IOSurface 올리기 61회(허용 앱에서 20/20 재현), NoCopy 거절 601회. 시험 뒤 M7과 같음(MA-77)
- WI-19.004
  - [X] M9e 결정 자료가 있고 사용자가 다음 단계를 정했습니다 — 2026-12-07: `work-items/WI-19.004-m9e-decision.md`, 결정 B(P20: 낡은 IOSurface 올리기 막기, NoCopy 버퍼 조사·흉내, 재시험, M9f), Q-27 A 유지

### P20. WindowServer 합성 6단계: 낡은 IOSurface 올리기와 NoCopy 버퍼

M9e 결정 B(2026-12-07, REQUIREMENT v4.0)에 따른 단계입니다. P19의 재시험에서 Dock이 보이고 창 이동이 원활해졌지만, 흐림·투명 재질(Dock 바탕, 메뉴 막대, 종료 확인 모달)과 포커스 잃은 창·로그인 중 깨짐이 남았습니다(METAL-ANALYSIS MA-77). 원인 후보인 낡은 IOSurface 올리기(허용 앱에서 재현)와 `newBufferWithBytesNoCopy` 거절(남은 유일한 번들 오류)을 고치고, WindowServer를 다시 시험한 뒤 다음 단계를 정합니다(**M9f**). 세부는 phases/PHASE-PLAN-20.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-20.001 | 번들: IOSurface 이미지 공유와 낡은 올리기 막기 | 1.5 |
| [X]    | WI-20.002 | NoCopy 버퍼 조사(debug 기록, WindowServer 기록 1회) | 0.5 |
| [X]    | WI-20.003 | 번들: NoCopy 버퍼 흉내 | 2 |
| [X]    | WI-20.004 | WindowServer 재시험 | 1 |
| [X]    | WI-20.005 | 다음 판단 (M9f) | 0.5 |
| [X]    | WI-20.006 | 번들: 버퍼 텍스처와 추적 ID(재시험 중 추가) | 1 |
| [X]    | WI-20.007 | 번들: compute 텍스처·샘플러, 변환기 `rint`(재시험 중 추가) | 2 |

- WI-20.001
  - [X] `mtlsurfaceseq`의 nowait 모드가 모든 회차에서 앞 결과를 남기고, 같은 IOSurface를 감싼 두 텍스처 시험이 CPU 기준과 같으며, 기존 텍스처·렌더 시험은 그대로입니다 (REQ-112) — 2026-12-07: 같은 IOSurface의 텍스처가 이미지를 나누고 되돌리지 않은 쓰기가 있으면 올리기를 건너뜀. `mtlsurfaceseq` wait·nowait·twotex 50회 모두 0회 어긋남, 낡은 올리기 0, 회귀 실패 0(MA-78)
- WI-20.002
  - [X] NoCopy 버퍼의 크기·옵션·부른 곳과 흉내 방식을 METAL-ANALYSIS에 기록했습니다. 시험 뒤 기본 상태는 M7과 같습니다 (REQ-110, NFR-025) — 2026-12-07: NoCopy는 거의 모두 QuartzCore `copy_image_to_texture`의 4~64 KiB Managed 버퍼(281회, 페이지 정렬, deallocator 없음)와 SkyLight 창 효과 356 KiB 3회. 흉내는 사용자 메모리 → Shared 버퍼 복사(만들 때·첫 사용 때), 되돌리기 없음. 낡은 올리기 0이어도 화면 결함은 남음. 시험 뒤 M7과 같음(MA-79)
- WI-20.003
  - [X] NoCopy 버퍼 시험이 CPU 기준과 같고 deallocator가 한 번 불리며, 기존 버퍼·compute·렌더 시험은 그대로입니다 (REQ-111) — 2026-12-07: NoCopy를 Shared 버퍼 복사로 흉내(만들 때·첫 사용 때·`didModifyRange:`), contents는 사용자 포인터, 해제 때 deallocator. blit·compute 읽기, 명령 버퍼 사이 CPU 쓰기, deallocator 한 번 확인. `mtlbuffer` 40, 회귀 실패 0(MA-80)
- WI-20.004
  - [X] 재시험 결과(재질·모달·잔상 관찰)와 측정값, 남은 결함의 원인 후보를 METAL-ANALYSIS에 기록했습니다. 시험 뒤 기본 상태는 M7과 같습니다 (REQ-110, NFR-025) — 2026-12-07: 데스크톱 유지. 남은 결함: 포커스 없는 창 글자 뒤 검은 상자, Dock 흐림 없음, 메뉴 막대 투명, 모달 내용 없음, 부트 로고·로그인 중 깨짐. 번들 오류는 1D 배열 텍스처 1회, 낡은 올리기 0. 중간에 새 장애 셋(버퍼 텍스처, globalTraceObjectID, compute 텍스처)을 WI-20.006·007로 고침. 시험 뒤 M7과 같음(MA-81·82)
- WI-20.005
  - [X] M9f 결정 자료가 있고 사용자가 다음 단계를 정했습니다 — 2026-12-07: `work-items/WI-20.005-m9f-decision.md`, 결정 B(P21: 렌더 상태 기록·허용 앱 재현·결함 수정·재시험, M9g), Q-27 A 유지
- WI-20.006
  - [X] 버퍼 텍스처(공개·비공개 생성)의 CPU·GPU 읽기·쓰기가 버퍼 기준과 같고, 기존 텍스처 시험은 그대로입니다 (REQ-112) — 2026-12-07: 공개·비공개 버퍼 텍스처를 복사 연결로 구현, `globalTraceObjectID` 추가. `mtltexture` 183, 회귀 실패 0(MA-81)
- WI-20.007
  - [X] compute 커널이 텍스처·샘플러를 읽고 쓰는 결과가 CPU 기준과 같고, MPS 이미지 커널이 허용 앱에서 동작하며, 기존 compute 시험은 그대로입니다 (REQ-111·118) — 2026-12-07: compute 텍스처·샘플러 binding, 변환기 `rint`. `mtlmps` 17(MPS 4종 포함), `mtlcompute` 305, 회귀 실패 0(MA-81)

### P21. WindowServer 합성 7단계: 렌더 결과 결함

M9f 결정 B(2026-12-07, REQUIREMENT v4.1)에 따른 단계입니다. P20의 재시험에서 WindowServer는 로그인 뒤 데스크톱을 유지했지만(METAL-ANALYSIS MA-82), 포커스 없는 창의 글자 뒤 검은 상자, Dock·메뉴 막대 재질, 빈 종료 모달, 부트 로고·로그인 중 깨짐이 번들 오류 없이 남았습니다. 쓰인 렌더 상태를 기록하고 의심 조합을 허용 앱에서 재현해 원인을 좁힌 뒤, 드러난 결함을 고치고 WindowServer를 다시 시험해 다음 단계를 정합니다(**M9g**). 세부는 phases/PHASE-PLAN-21.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-21.001 | 렌더 상태 기록(debug, WindowServer 기록 1회) | 1 |
| [X]    | WI-21.002 | 허용 앱 재현 | 2 |
| [X]    | WI-21.003 | 결함 수정(상한 3) | 2 |
| [X]    | WI-21.004 | WindowServer 재시험 | 1 |
| [X]    | WI-21.005 | 다음 판단 (M9g) | 0.5 |

- WI-21.001
  - [X] 결함 구간과 그 밖의 구간에서 쓰인 렌더 상태와 의심 조합 목록을 METAL-ANALYSIS에 기록했습니다. 시험 뒤 기본 상태는 M7과 같습니다 (REQ-110, NFR-025) — 2026-12-07: debug 렌더 상태 기록(`VVMetalTrace`)과 구간 표시. 의심 후보 S1 셰이더 쪽 혼합(포커스 구간), S2 IOSurface 대상 DontCare 불러오기, S3 더하기 혼합(Dock·모달), S4 흐림 경로, S5 로그인 경로 RGBA8 대상. 시험 뒤 M7과 같음(MA-83)
- WI-21.002
  - [X] 의심 조합마다 재현 결과(같음, 다름과 그 단계)를 METAL-ANALYSIS에 기록했고, 다른 조합은 실패하는 허용 앱 시험으로 남겼습니다 (REQ-111·112) — 2026-12-07: `mtlcarender`(CARenderer) 9장면 중 `plusD` 회색 바탕 1장면만 다름(결과 0.6, 기대 0.4). 원인: 셰이더 쪽 혼합이 렌더 대상을 `[[texture(0)]]`로 읽는데 번들의 `memoryBarrierWithScope:`·`textureBarrier`가 빈 구현(S1 확인). S2~S5는 재현되지 않음. 실패 시험은 `mtlcarender`의 blend 장면(MA-84)
- WI-21.003
  - [X] WI-21.002의 실패 시험이 통과하고 기존 회귀(번들 시험, 변환기 fixture)는 그대로입니다. 넘긴 원인은 이유와 함께 기록했습니다 (REQ-111·112·118) — 2026-12-07: 렌더 장벽(memoryBarrier·textureBarrier)을 Vulkan 렌더링 끊기로 구현. `mtlrender` 58(장벽 시험 3개), `mtlcarender` 9장면 모두 같음, 회귀 실패 0, 리눅스 변환기 build·RADV 커널 34·렌더 28 통과(MA-85). 넘긴 원인 없음
- WI-21.004
  - [X] 재시험 결과(관찰·스크린샷)와 측정값, 남은 결함의 원인 후보를 METAL-ANALYSIS에 기록했습니다. 시험 뒤 기본 상태는 M7과 같습니다 (REQ-110, NFR-025) — 2026-12-07: 포커스 없는 창 글자 뒤 검은 상자·로그인 중 깨짐 해결, 모달은 Enter로 동작. Dock 흐림 없음·메뉴 막대 투명·모달 내용 없음·부트 로고는 남음(재질 경로 후보). 충돌·변환 실패 없음, 번들 오류는 1D 배열 텍스처 3회. 시험 뒤 M7과 같음(MA-86)
- WI-21.005
  - [X] M9g 결정 자료가 있고 사용자가 다음 단계를 정했습니다 — 2026-12-07: `work-items/WI-21.005-m9g-decision.md`, 결정 B(P22: 재질 경로 재현·수정, 1D 배열 텍스처, 재시험, M9h), Q-27 A 유지

### P22. WindowServer 합성 8단계: 재질 경로

M9g 결정 B(2026-12-07, REQUIREMENT v4.2)에 따른 단계입니다. P21에서 렌더 장벽을 고쳐 포커스 없는 창 글자 뒤 검은 상자와 로그인 중 깨짐이 사라졌지만(METAL-ANALYSIS MA-86), 종료 모달 내용 없음, Dock 흐림 없음, 메뉴 막대 투명이 번들 오류 없이 남았습니다. P21과 같은 방법(기록 → 허용 앱 재현 → 수정)으로 재질(흐림·투명) 경로를 고치고, 1D 배열 텍스처를 받게 한 뒤, WindowServer를 다시 시험해 다음 단계를 정합니다(**M9h**). 세부는 phases/PHASE-PLAN-22.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-22.001 | 재질 경로 재현(허용 앱, 필요하면 WindowServer 기록) | 2 |
| [ ]    | WI-22.002 | 재질 결함 수정(상한 3) | 2 |
| [X]    | WI-22.003 | 번들: 1D·1D 배열 텍스처 | 0.5 |
| [X]    | WI-22.004 | WindowServer 재시험 | 1 |
| [X]    | WI-22.005 | 다음 판단 (M9h) | 0.5 |

- WI-22.001
  - [X] 재질 장면마다 재현 결과(같음, 다름과 그 단계)를 METAL-ANALYSIS에 기록했고, 다른 장면은 실패하는 허용 앱 시험으로 남겼습니다 (REQ-111·112) — 2026-12-07: 재질 장면 6개(뒤 배경 층·IOSurface 대상·반투명 더하기·모달 구성)를 더해 `mtlcarender` 15장면 모두 같음(실패 시험 없음). WindowServer 기록: 로그인 뒤 화면 전체 합성을 우리 장치로 하지 않고, 메뉴 막대 재질의 흐림 임시 대상에 뒤 배경이 그려지지 않음. 원인 후보는 화면 출력 경로(확인하지 않음). 시험 뒤 M7과 같음(MA-87)
- WI-22.002
  - [ ] WI-22.001의 실패 시험이 통과하고 기존 회귀(번들 시험 10종, 변환기 시험)는 그대로입니다. 넘긴 원인은 이유와 함께 기록했습니다 (REQ-111·112·118) — 2026-12-08: 진행하지 않음. WI-22.001에서 실패 장면이 없어 고칠 번들 결함이 드러나지 않음(원인 후보는 화면 출력 경로, MA-87). M9h에서 P23으로 넘김
- WI-22.003
  - [X] 1D·1D 배열 텍스처 시험이 CPU 기준과 같고, 기존 텍스처 시험은 그대로입니다 (REQ-112) — 2026-12-07: 1D·1D 배열을 `VK_IMAGE_TYPE_1D`로(변환기가 Dim1D를 쓰므로 높이 1인 2D 대신). CPU 왕복·blit·뷰·compute 1D 표본 확인, 1D 배열 `arrayLength` 결함 고침. `mtltexture` 194·`mtlmps` 19, 회귀 실패 0(MA-88)
- WI-22.004
  - [X] 재시험 결과(관찰)와 측정값, 남은 결함의 원인 후보를 METAL-ANALYSIS에 기록했습니다. 시험 뒤 기본 상태는 M7과 같습니다 (REQ-110, NFR-025) — 2026-12-08: 번들 오류 0(1D 배열 텍스처를 받음), 종료 모달을 닫을 때 잔상·흰 영역 없음. Dock·메뉴 막대·모달 내용·부트 로고는 그대로(화면 출력 경로 후보, MA-87). 시험 뒤 M7과 같음(MA-89)
- WI-22.005
  - [X] M9h 결정 자료가 있고 사용자가 다음 단계를 정했습니다 — 2026-12-08: `work-items/WI-22.005-m9h-decision.md`, 결정 B(P23: 화면 출력 경로 조사·안정성 맛보기, M9i), Q-27 A 유지

### P23. WindowServer 합성 9단계: 화면 출력 경로 조사

M9h 결정 B(2026-12-08, REQUIREMENT v4.3)에 따른 단계입니다. P22에서 재질 장면이 허용 앱에서 모두 맞고 번들 오류가 0이 되었지만(METAL-ANALYSIS MA-87·89), Dock 흐림 없음, 메뉴 막대 투명, 종료 모달 내용 없음이 남았습니다. WindowServer는 로그인 구간 처음 약 12초에만 화면 크기 IOSurface를 우리 Metal 장치로 합성했습니다(MA-87). 이 Phase는 구현하지 않고, 화면 출력 경로(가속기 user client type 0·4 포함)를 상한을 두고 조사합니다(약 3일, WindowServer 시험 2~3회). 그 결과로 구현 범위·공수를 정하고, 안정성 맛보기와 함께 다음 단계를 정합니다(**M9i**). WI-23.006은 WI-23.001에서 나온 번들 쪽 후보(IOSurface 텍스처 정렬, MA-90)로 2026-12-08 사용자 결정에 따라 추가했습니다. 세부는 phases/PHASE-PLAN-23.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-23.001 | 화면 합성 전환 기록(로그인 전후, WindowServer 시험 1회) | 1 |
| [X]    | WI-23.002 | type 0·4 블랙박스 실험(시험 커널 비트, 상한 2) | 1.5 |
| [X]    | WI-23.003 | 화면 출력 경로 구현 범위·공수 정리 | 0.5 |
| [X]    | WI-23.004 | 안정성 맛보기(로그인 반복, 모드 전환 10회, 잠자기 1회) | 0.5 |
| [X]    | WI-23.005 | 다음 판단 (M9i) | 0.5 |
| [X]    | WI-23.006 | 번들: IOSurface·선형 텍스처 정렬 응답과 재시험 | 0.5 |

- WI-23.001
  - [X] 로그인 전후 화면 합성 전환을 시간순으로 METAL-ANALYSIS에 기록했고, 바뀌는 계기 후보를 확인함·확인하지 않음으로 나눠 적었습니다. 시험 뒤 기본 상태는 M7과 같습니다 (REQ-110·115, NFR-025) — 2026-12-08: 부팅 때 `Metal compositor activated.`와 `Unable to find display pipe for IOFB service`, 로그인 직후(11:13:22) 화면 크기 합성 대상을 모두 해제하며 `Unsupported sw composite destination.` 4,159번, 그 뒤 화면 크기 합성 없음(모드 전환 포함). 새 후보: QuartzCore가 줄 길이가 256 배수가 아닌 IOSurface의 Metal 텍스처를 만들지 않음(번들이 정렬 256으로 답함, 3,042번). 거절 수는 로그인 때 그대로. 번들 오류 0, 시험 뒤 M7과 같음(MA-90)
- WI-23.002
  - [X] 실험마다 응답, 관찰한 호출, 화면 합성의 변화와 멈춘 지점·이유를 METAL-ANALYSIS에 기록했습니다. 비트가 없는 커널과 시험 뒤 기본 상태는 M7과 같습니다 (REQ-115·116, NFR-020·025) — 2026-12-08: 실험 1(비트 7)·4(비트 79). 두 실험 모두 로그인 뒤 화면 크기 합성이 빠지는 것과 `Unable to find display pipe`는 그대로. 실험 4에서 WindowServer가 다음으로 요구한 것은 표면 잠금(주소가 든 88바이트)뿐이라 §3의 멈추는 조건에서 멈춤. 메모리 매핑·알림·연결 요청 0. 비트 없는 커널과 시험 뒤 상태는 M7과 같음(MA-93)
- WI-23.003
  - [X] 구현 후보별 범위·근거·공수·NFR-020 적합성을 METAL-DESIGN §10에 적었고, 구현할 수 없는 후보는 이유를 적었습니다 (REQ-110, NFR-020) — 2026-12-08: METAL-DESIGN §10.6. H1(type 0 가속 표면)은 값을 지어내야 하고 효과 근거가 없어 하지 않음, H2(type 4)·H3(디스플레이 파이프 `IOAccelDisplayPipe`, 공개 헤더의 알림 그룹 이름)은 근거 자료가 없어 할 수 없음(NFR-020, MA-20), H4(지금 상태 유지)만 가능. §10.1·10.2에 관찰 반영
- WI-23.004
  - [X] 로그인 반복·모드 전환 10회·잠자기 1회의 결과(패닉·충돌·오류 수, 자원, 관찰)를 METAL-ANALYSIS에 기록했습니다. 시험 뒤 기본 상태는 M7과 같습니다 (AC-19 후보, NFR-025) — 2026-12-08: WI-23.006과 같은 부팅. 모드 전환 10회·로그아웃·로그인 3회·잠자기 1회에서 패닉·WindowServer 충돌 없음. HiDPI 큰 모드에서 `vkMapMemory -5`로 명령 버퍼 1개 미제출. blob 9 → 353, 창 15 → 106 MB. 모드 목록에서 1600×900 1:1이 사라져 되돌리기 실패(재부팅 뒤 현재 모드는 1600×900 1:1, 호스트 QEMU 창 크기는 사용자가 손으로 되돌림). 시험 뒤 M7과 같음(MA-92)
- WI-23.005
  - [X] M9i 결정 자료가 있고 사용자가 다음 단계를 정했습니다 — 2026-12-08: `work-items/WI-23.005-m9i-decision.md`, 결정 A(지금 상태로 M9 마무리, P24: 안정성·결함 정리, AC-20은 NFR-020 안에서 달성 불가로 기록), Q-27 A 유지
- WI-23.006
  - [X] 바꾼 정렬 응답과 근거를 기록했고, 정렬이 맞지 않는 IOSurface·버퍼 텍스처 시험이 CPU 기준과 같으며 기존 회귀는 그대로입니다. WindowServer 재시험의 정렬 메시지 수와 관찰을 기록했고, 시험 뒤 기본 상태는 M7과 같습니다 (REQ-110·112, NFR-025) — 2026-12-08: 정렬 응답 256 → 16(한계값 5개). 허용 앱에서 줄 192 IOSurface 층이 빠지던 것을 재현하고 고침(`mtlcarender` 17장면, `mtltexture` 209). WindowServer: 정렬 메시지 3,042 → 0, **종료 확인 모달 내용이 처음으로 정상 표시**. Dock 회색·메뉴 막대 투명은 그대로(화면 출력 경로 후보). 시험 뒤 M7과 같음(MA-91)

### P24. WindowServer 합성 마무리: 안정성·결함 정리

M9i 결정 A(2026-12-08, REQUIREMENT v4.4)에 따른 단계입니다. P23까지 WindowServer 켬 조건에서 로그인, 데스크톱, 창, Dock, 메뉴, 종료 확인 모달이 동작하고 번들 오류가 0이 되었습니다(METAL-ANALYSIS MA-91). Dock 흐림과 메뉴 막대 투명은 화면 출력 경로가 필요해 NFR-020 안에서 고칠 수 없어 AC-20을 달성할 수 없는 것으로 기록했습니다(METAL-DESIGN §10.6). 이 Phase는 새 기능 없이 안정성 맛보기(MA-92)에서 드러난 결함을 고치고, release 번들로 AC-19·21·22를 시험해 M9를 판정합니다(**M9**). 세부는 phases/PHASE-PLAN-24.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-24.001 | 번들: HiDPI staging 매핑 실패와 blob 증가(상한 1.5) | 1 |
| [X]    | WI-24.002 | 모드 목록에서 1:1 모드가 사라짐과 되돌리기 | 0.5 |
| [X]    | WI-24.003 | 안정성 시험 AC-19와 성능 측정(release 번들) | 1.5 |
| [X]    | WI-24.004 | 오류·reset 복구 AC-22 | 1 |
| [X]    | WI-24.005 | 켬 조건을 끈 상태 AC-21(AC-14~18 다시) | 0.5 |
| [X]    | WI-24.006 | M9 판정(Q-06·Q-27) | 0.5 |

- WI-24.001
  - [X] 매핑 실패와 blob 증가의 원인을 METAL-ANALYSIS에 기록했고, 고친 경우 큰 표면 반복 시험이 통과하며 기존 회귀는 그대로입니다. 고치지 못한 원인은 이유와 함께 M9 판정 자료로 넘겼습니다 (REQ-110·112, NFR-025) — 2026-12-08: 원인은 쉬는 임시 버퍼가 커널의 컨텍스트별 창 몫(128 MiB)을 차지한 것. 매핑 실패 때 쉬는 임시 버퍼를 내놓고 한 번 다시 만들게 고침. `mtlbuffer` 창 몫 시험 10 → 14개(기준 13), 회귀 실패 0. blob 증가는 WindowServer가 붙잡은 버퍼(로그아웃 때 줄어듦)로 번들 누수 아님. WindowServer 확인은 WI-24.003(MA-94)
- WI-24.002
  - [X] 1:1 모드가 사라지는 조건과 원인을 기록했고, 고친 경우 HiDPI 모드를 거친 뒤에도 `mode-cycle`이 시작 모드로 되돌립니다. 기존 회귀와 커널 단위 테스트는 그대로입니다 (REQ-110, AC-19) — 2026-12-08: WindowServer 켬과 관계없음(M7 재현). macOS가 EDID 기본 타이밍(QEMU 창 크기)보다 큰 모드를 HiDPI로만 보여 줌. 드라이버 모드 표는 그대로라 고치지 않고, `mode-cycle`이 되돌린 실제 모드를 확인해 다르면 MISMATCH·종료 코드 1(불일치 출력은 재현되지 않아 확인하지 않음). 창 크기를 맞추면 1:1이 돌아옴. 번들·커널 변경 없음(MA-95)
- WI-24.003
  - [X] AC-19의 결과(통과 또는 실패와 원인 후보)와 성능 측정값(켬·끔 비교)을 METAL-ANALYSIS에 기록했습니다. 시험 뒤 기본 상태는 M7과 같습니다 (AC-19, REQ-110·116, NFR-025·026) — 2026-12-08: release 번들로 **AC-19 통과**(로그인, 모드 전환 100회, 잠자기 3회, 패닉·WindowServer 충돌 없음). 매핑 실패 13번 모두 다시 만들어져 명령 버퍼 오류 0. 가만히 있을 때 WindowServer CPU 켬 0.9%·끔 0.7%. 되돌리기는 MA-95대로 실패해 창 크기로 맞춤. 시험 뒤 M7과 같음(MA-96)
- WI-24.004
  - [X] Metal 오류와 장치 reset 각각에서 패닉 여부, WindowServer 동작, 화면 복구 또는 REQ-117 경로로 되찾은 결과를 기록했습니다. 시험 뒤 기본 상태는 M7과 같습니다 (AC-22, REQ-102·117) — 2026-12-08: release 번들로 **AC-22 통과**. 다른 앱의 장치 손실(긴 compute)은 WindowServer에 영향 없음. 장치 reset 1회에서 패닉 없고, WindowServer가 Mesa ring 쓰기에서 SIGBUS로 죽은 뒤 스스로 다시 시작해 로그인 창으로 돌아옴(세션은 끝남, SSH 복구 불필요). 시험 뒤 M7과 같음(MA-97)
- WI-24.005
  - [X] AC-14~18의 결과가 v0.10.0과 같음(또는 차이와 원인)을 기록했습니다 (AC-21, REQ-116, NFR-025) — 2026-12-08: release 번들로 **AC-21 통과**(AC-14~18이 v0.10.0과 같음). 실패로 나온 두 건은 디스플레이 잠자기(모드 전환 미적용)와 `p13-reset.sh`의 복구 수 읽기 결함(고침)이었음. 부팅 직후 WindowServer CPU가 v0.10.0보다 높음(원인 미확인). reset 뒤 호스트 `eglMakeCurrent failed`는 알려진 T-09(MA-98)
- WI-24.006
  - [X] M9 판정 자료가 있고 사용자가 M9 판정과 Q-06·Q-27, 다음 단계를 정했습니다 — 2026-12-08: `work-items/WI-24.006-m9-verdict.md`, M9 부분 달성(A, main 병합·v0.11.0은 P25 끝), Q-06 개인 사용 유지(나중에 public 검토), Q-27 C(M7 기본) + 설정 패널·호스트 복구 스크립트(REQ-121·122), 다음 단계 A(마무리, P25)

### P25. 마무리: 설정 패널·복구 스크립트·릴리즈

M9 판정(2026-12-08, REQUIREMENT v4.5·v4.6)에 따른 마무리 단계입니다. 실사용 기본은 M7로 두고(Q-27 C), 사용자 요청으로 WindowServer 켬 조건을 켜고 끄는 시스템 설정 패널(자세한 설명과 M7로 되돌리는 방법 포함), 호스트 SSH 복구 스크립트, 창 크기 에이전트의 표시 이름("VirtioVGA Dynamic Resize")을 넣은 뒤 `main` 병합과 `v0.11.0`으로 마무리합니다(**v0.11.0**). 세부는 phases/PHASE-PLAN-25.md.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-25.001 | 켬 조건 전환 스크립트(`metal-ws.sh status·on·off`) | 1 |
| [X]    | WI-25.002 | 시스템 설정 패널(상태·스위치·설명·되돌리는 방법) | 2 |
| [X]    | WI-25.003 | 호스트 복구 스크립트(SSH로 M7) | 0.5 |
| [X]    | WI-25.004 | 창 크기 에이전트 표시 이름 "VirtioVGA Dynamic Resize" | 0.5 |
| [X]    | WI-25.005 | 패키지와 문서 | 1 |
| [X]    | WI-25.006 | 통합 확인(패널·스크립트로 켜고 끄기) | 1 |
| [X]    | WI-25.007 | 릴리즈: 0.11.0, `main` 병합, `v0.11.0` | 0.5 |

- WI-25.001
  - [X] `status`·`on`·`off`가 `config.plist`의 boot-args를 기대대로 바꾸고 다른 인자를 보존하며 백업을 남깁니다. 사전 조건이 맞지 않으면 `on`은 이유와 함께 멈춥니다 (REQ-116·121) — 2026-12-08: `packaging/metal-ws.sh`. VM에서 확인: `status`(root 없이, `--keys` 포함), 없는 EFI 지정 → 멈춤(종료 코드 1), `off --dry-run`(바꿀 것 없음), `on --dry-run`(두 인자만 더하고 다른 인자 보존), `on` → 백업·`plutil -lint` 통과·다음 부팅 on, `off` → 두 인자만 빠지고 최종 `config.plist`가 시작과 바이트 단위로 같음. 다음 부팅 상태는 상태 파일(`metal-ws.state`, root 없이 읽힘)로 패널에 전달. 사전 조건 미충족으로 `on`이 멈추는 경로는 이 VM에서 조건을 바꾸지 않아 실제로는 확인하지 않음. 백업 때 EFI(FAT)에 `._` 파일이 함께 생김(기존 `opencore-setup.sh`와 같음)
- WI-25.002
  - [X] 시스템 설정에 패널이 보이고 상태·사전 조건·설명·되돌리는 방법이 한국어·영어로 표시되며, 스위치가 관리자 인증 뒤 켬 조건을 바꿉니다. 라이트·다크 캡처와 모든 버튼·스위치 확인 결과가 있습니다 (REQ-121) — 2026-12-08: `prefpane/`(AppKit `NSPreferencePane`, nib 없이 코드로 화면 구성, 한국어·영어 `Localizable.strings`), `prefpane/build.sh`, `scripts/prefpane.sh install|uninstall`. 서명 없는 패널이 macOS 15 시스템 설정 맨 아래에 뜸(`legacyLoader` 프로세스). 사용자 시험: 스위치 켜기 → 확인 → 인증 취소 시 꺼짐으로 돌아옴, 켜기 → 인증 → 다음 부팅 On·재부팅 알림·재부팅 버튼 켜짐, 재부팅 확인 취소 → 재부팅 안 함, 끄기 → Off, 새로 고침 모두 정상. 끝에 `config.plist`·상태 파일이 시험 전과 같음. 화면은 패널을 직접 불러 PNG로 그리는 도구(`tests/prefpane/render.m`)로 한국어·영어 × 라이트·다크를 확인해 `docs/screenshots/prefpane/`에 저장(이 폴더는 `.gitignore`로 저장소에서 빠짐, VM에만 있음)(빈 알림 줄 숨김, 줄바꿈 폭 고정, 상태 표 빈 행을 고침). 실제 시스템 설정에서 한국어(시스템 언어 변경 뒤)·영어 표시와 설명 끝까지 스크롤을 사용자가 확인. 브라우저 UI가 아니라 Playwright 대신 이 방법을 씀
- WI-25.003
  - [X] 호스트에서 `--dry-run`이 VM 상태를 보여 주고, `off`가 켬 조건 없는 상태에서 아무것도 바꾸지 않습니다. 암호를 저장하지 않습니다 (REQ-117·122) — 2026-12-08: `scripts/host/vv-recover-m7.sh`(Linux 호스트, bash). 호스트에서 확인: 문법(`bash -n`), 인자 없음·잘못된 옵션 → 사용법·종료 코드 2, 닿지 않는 주소 → 접속 실패 안내와 다른 복구 방법·종료 코드 1, `--dry-run` → VM 상태만 보임·종료 코드 0. 사용자 시험: `--no-reboot`으로 `off` → VM sudo 암호 입력 뒤 "다음 부팅부터 M7"로 끝나고, 켬 조건이 이미 꺼져 있어 `config.plist`는 바뀌지 않음(새 백업 없음). 재부팅까지 하는 경로와 VM에 전환 스크립트가 없는 경로는 WI-25.006·확인하지 않음으로 남김
- WI-25.004
  - [X] 로그인 항목에 "VirtioVGA Dynamic Resize"로 보이고(캡처) 창 크기 자동 전환이 그대로 동작합니다 (REQ-043·123) — 2026-12-08: 에이전트를 앱 번들 `VirtioVGA Dynamic Resize.app`(`packaging/build-vvresize-app.sh`, 백그라운드 앱)으로 바꿈. 계획한 `AssociatedBundleIdentifiers` 연결만으로는 그대로 "vvresize"(확인되지 않은 개발자)로 보였음(이 연결은 같은 Team ID로 서명된 경우에만 쓰임, 서명 없음은 Q-06 A). 그래서 번들 안 실행 파일 이름 자체를 "VirtioVGA Dynamic Resize"로 두자 로그인 항목에 그 이름으로 보임(사용자 확인). 연결 설정은 나중 서명을 위해 남김. LaunchAgent·`build-pkg.sh`·postinstall(예전 `vvresize` 삭제)·개발용 `vvresize-agent.sh`를 맞춤. 창 크기 자동 전환 동작 확인(1853×1009, 1834×1011 전환 성공, 창을 되돌리자 1600×900)
- WI-25.005
  - [X] 패키지 설치로 전환 스크립트·패널·에이전트가 들어가고 제거로 모두 지워지며, 문서의 명령이 VM에서 동작합니다 (REQ-121·122·123) — 2026-12-08: `build-pkg.sh`가 `metal-ws.sh`, 설정 패널(`/Library/PreferencePanes`), 에이전트 앱 번들을 넣음. `uninstall.sh`는 먼저 켬 조건을 끄고(`metal-ws.sh off`) 설정 패널까지 지움. 패키지 빌드(커널 빌드·단위 테스트 포함) 종료 코드 0, 홈 경로 검사 통과. 설치 확인: `installer`로 설치·재부팅 뒤 패널·전환 스크립트·에이전트(실행 중)·kext 제자리, M7 회귀 실패 0. 제거 확인(호스트 사본 `pre-wi25005` 뒤): 패널·지원 폴더·LaunchAgent·kext·패키지 기록이 지워지고 에이전트가 멈추며 OpenCore 보조 kext가 꺼짐, Metal 번들은 남음(`metal-bundle.sh`로 따로 관리, 문서대로). 확인 뒤 사본으로 복원하고 회귀 실패 0. 문서: METAL(§8 WindowServer 합성, 상태·버전), INSTALL(구성 표, §10.5), README(상태·단계·문서·폴더), 한국어·영어. 패키지 버전은 아직 0.10.0(0.11.0은 WI-25.007)
- WI-25.006
  - [X] 패널로 켜고 끄기와 호스트 스크립트로 M7 되돌리기가 실제 재부팅으로 동작하고, 끝 상태는 M7과 같습니다 (REQ-117·121·122, NFR-025) — 2026-12-08: 호스트 사본 `pre-wi25006` 뒤. (1) 패널로 켬 → 패널의 재부팅 버튼으로 재부팅 → boot-args에 두 인자, 이번·다음 부팅 on, WindowServer가 장치를 만들고 `Metal compositor activated.`, 명령 버퍼 오류 0, 화면 정상(사용자). (2) 호스트에서 `vv-recover-m7.sh`(재부팅 포함) → VM이 다시 뜬 뒤 두 인자가 빠지고 이번·다음 부팅 off, WindowServer 장치 생성 0, compute 정상. (3) 패널로 켰다가 재부팅 없이 다시 끔 → 재부팅 → off 유지, M7 회귀 실패 0. 끝 상태는 M7과 같음
- WI-25.007
  - [X] 0.11.0 빌드로 회귀가 통과하고 `main`과 `v0.11.0`이 원격에 있습니다 — 최종(2026-12-08): 라이선스 고지 보강을 넣은 커밋으로 단위 테스트·번들·패키지를 다시 빌드하고, 패키지와 번들을 설치·재부팅해 kext 0.11.0, 번들·패키지·패널에 고지 포함, 전체 회귀 실패 0을 확인. `main`을 다시 fast-forward하고 주석 태그 `v0.11.0`을 이 최종 커밋에 새로 만듦(바이너리 릴리스 없음). 다시 연 이유: 라이선스 고지 보강(제3자 고지 모음, 패널의 라이선스 버튼, README 상표·주의)을 넣으려고 사용자 지시로 `v0.11.0` 태그를 지움(로컬·원격). 최종 업데이트 뒤 다시 태그를 만듦. 이전 기록: — 2026-12-08: kext·보조 kext `Info.plist` 0.11.0(번들·설정 패널·에이전트·패키지가 따름). 커널 단위 테스트 164개, 리눅스 변환기(빌드·커널 34·렌더 28) 통과. `VirtioVGA-0.11.0.pkg`와 번들을 설치·재부팅해 kext 0.11.0 로드, 전체 회귀 실패 0(`mtlfaildump`은 debug 전용). `main`을 `feature/metal`로 fast-forward 병합하고 주석 태그 `v0.11.0` 푸시(바이너리 릴리스 없음, 사용자 확인)
- 릴리스 뒤(WI 밖, 사용자 요청, REQUIREMENT v4.7)
  - 2026-12-08: 공개 저장소 `good-ghost/OSX-VirtioMETAL`을 새 이력으로 만들고 `v0.11.0` 태그를 담. 공개본은 `scripts/export-public.py`로 만들고, 내보내기 전 점검에서 MACOS-PATCH의 실제 MAC·ROM 값을 예시값으로 바꿈. 저장소 Wiki·Projects 끔, 토픽 추가, 비공개 취약점 신고 켬(사용자)
  - 2026-12-08: SECURITY.md(ko/en)를 넣고 공개 저장소 `main`에 반영(태그 뒤 1커밋). GitHub 릴리스 `OSX-VirtioMETAL 0.11.0`을 노트만으로 발행(바이너리 없음, Latest)

### P26. 보류 항목 정리: 부트 로고·성능·셰이더·바이너리 배포

M9 판정에서 보류한 부트 로고·나머지 셰이더·성능 개선과, 소스 공개(REQUIREMENT v4.7) 뒤 남은 바이너리 배포 준비를 한 Phase에서 정리합니다(2026-12-08 사용자 선택, REQUIREMENT v4.8). 네 갈래는 서로 기다리지 않고, 끝에 통합 재시험과 `v0.12.0`으로 마무리합니다(**v0.12.0**). 바이너리를 릴리스에 첨부할지는 WI-26.009에서 사용자가 정합니다. 세부는 phases/PHASE-PLAN-26.md에 있습니다.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-26.001 | 부트 로고 결함 재현과 원인 | 1 |
| [X]    | WI-26.002 | 부트 로고 수정과 재시험 | 1 |
| [X]    | WI-26.003 | 성능 측정 기준(release에서도 켤 수 있는 측정, v0.11.0 기준값) | 1 |
| [X]    | WI-26.004 | 성능 개선: 명령 버퍼 간격 | 2 |
| [X]    | WI-26.005 | 성능 개선: 업로드·되돌리기 복사 | 2 |
| [X]    | WI-26.006 | 셰이더 기능 조사(실제 사용 수, Vulkan 대응, 장치 지원) | 0.5 |
| [-]    | WI-26.007 | ~~변환기: framebuffer fetch와 첨부 읽기~~ (취소) | 2 |
| [-]    | WI-26.008 | ~~변환기: 나머지 쓰이는 기능~~ (취소) | 2 |
| [X]    | WI-26.009 | 바이너리 배포 판단 자료(R-15·R-21, 사용자 결정) | 1 |
| [X]    | WI-26.010 | 배포 묶음과 설치 안내 | 1.5 |
| [X]    | WI-26.011 | 통합 재시험 | 1.5 |
| [X]    | WI-26.012 | 릴리스: 0.12.0, `main` 병합, `v0.12.0`, 공개 저장소 | 0.5 |
| [X]    | WI-26.013 | 버퍼 메모리 풀 크기 단위(WI-26.011에서 추가) | 1 |

- WI-26.001
  - [X] 빨간 사각형이 보이는 시점·영역과 그때 번들이 처리한 작업이 기록돼 있고, 원인(또는 원인 후보와 그 근거)이 METAL-ANALYSIS에 있습니다 (REQ-110, NFR-025) — 2026-12-09: 원인은 Metal 번들이 아니라 이 저장소의 커널 드라이버가 부팅 중 화면을 넘겨받는 과정(METAL-ANALYSIS MA-99). 호스트 화면 녹화로 진행 막대 약 10~15%에서 0.7~0.9초 동안 로고 이미지 사각형이 (243, 0, 0), 진행 막대가 시안이 되는 것을 측정. 켬 조건, 번들이 WindowServer를 거절한 켬 조건, AMFI 해제만, M7에서 모두 보이고 드라이버를 끄면(`-vvideooff`) 안 보임. 그 무렵 번들 활동은 없음. 조사 중 로고 이미지 경로(`mtlcarender gray` 장면 추가)와 부팅 구간의 색 변환 셰이더(호스트 RADV 실행)는 정상으로 확인. 원인 후보: 드라이버의 첫 제어 명령과 첫 SET_SCANOUT 사이 틈에 QEMU가 픽셀의 X 바이트를 빨강으로 읽은 화면을 보여 줌(확인하지 않음). debug 번들에 조사용 문 파일 스위치(부팅 화면 저장, 셰이더 비트코드·그리기 입력 기록, WindowServer 거절)를 남김. 끝 상태 M7, release 번들로 회귀 실패 0
- WI-26.002
  - [X] M7과 켬 조건 부팅의 호스트 화면 녹화에서 빨간 프레임이 보이지 않고, 커널 단위 테스트와 M7 회귀 실패 0입니다. 고칠 수 없으면 근거와 사용자 결정이 기록돼 있습니다(WI-26.001 결과로 고칠 곳이 커널 드라이버의 화면 인계로 바뀜) (REQ-110, NFR-025) — 2026-12-09: 부트 화면 복사를 그만두고 첫 scanout을 검은 화면으로 엶(사용자 지시, REQ-035 v4.9, METAL-ANALYSIS MA-100). QEMU 10.0 소스상 표시는 첫 SET_SCANOUT에서 VGA → virtio-gpu로 바뀌고, 빨간 프레임은 그 직후 약 0.7초 동안 복사한 부트 화면을 호스트가 다르게 보여 준 것. X 바이트 채우기(우리 화면, VGA 메모리)와 B8G8R8A8 형식은 효과가 없어 되돌림. M7 부팅 녹화: 빨간 프레임 0, 로고·진행 막대가 0.7초 사라졌다 다시 나타남. 드라이버 기록에 부팅 뒤 시각(`t=<ms>`)을 붙임. INSTALL §8에 깜박임을 적고 METAL §8·설정 패널 도움말의 빨간 사각형 문장을 뺌(패널 한/영·라이트/다크 렌더 확인). 끝 상태 M7: 커널 단위 테스트 164개, 전체 회귀 실패 0(로그인 직후 첫 실행의 일시적 Vulkan 초기화 실패는 MA-100에 기록)
- WI-26.003
  - [X] release 번들에서 측정을 켜고 끌 수 있고(끄면 기록 없음), 측정 절차와 v0.11.0 기준값이 METAL-ANALYSIS에 있습니다 (NFR-026) — 2026-12-09: 측정을 release에서도 켤 수 있게 함(`VVMETAL_MEASURE=1` 또는 문 파일 `/private/var/tmp/vvmetal-measure`, 끄면 `timing` 줄 0), GPU 시간·완료 간격에 구간별 횟수 추가. 요약 `scripts/metal-timing.py`, 절차 `tests/metal/perf-apps.sh`·`tests/metal/perf-ws.sh`. 측정 비용: 끔/켬 실행 시간 같음(`mtlrender` 6.42/6.42 s 등). 기준값(METAL-ANALYSIS MA-101): 허용 앱 GPU 평균 4~6 ms·한 프레임 넘음 0, WindowServer 가만히 GPU 2.2 ms·CPU 1.7%, 창 이동 GPU 평균 24.8 ms·넘음 26%, 모드 전환 평균 26.6 ms·넘음 27%(50~100 ms 구간에 몰림), 낡은 올리기 0. METAL §5에 측정 안내. 끝 상태 M7, 전체 회귀 실패 0
- WI-26.004
  - [X] 바꾼 것과 전후 값(간격 분포, GPU 한 프레임 초과 비율, WindowServer CPU)이 기록돼 있고, 나빠진 값이 없으며, 회귀 실패 0입니다 (NFR-026) — 2026-12-09: 구간을 나눠 원인을 찾음: WindowServer 모드 전환의 GPU 시간이 50~100 ms에 몰린 것은 버퍼 해제(매핑 메모리 해제, T-12)가 275회 각각 평균 105 ms 막힌 것(METAL-ANALYSIS MA-102). host-visible 버퍼 메모리를 2의 거듭제곱 단위로 잡아 해제 때 풀(상한 64 MiB)에 넣고 다시 씀(0 채움, 창 몫 실패 때 비움, 백엔드 정리 전 놓음). 모드 전환 10회 GPU 평균 30.1 → 1.5 ms, 한 프레임 넘음 31% → 0.7%, 버퍼 해제 275 → 9회. 허용 앱 `mtlcompute` 64.4 → 7.3 s, 나머지 GPU 평균 그대로. 가만히 WindowServer CPU 1.7 → 1.4%. 창 이동 구간은 제출 수가 너무 적어 비교하지 못함(기록). 측정 항목(commit·submit·service·deliver·depth·free·imagefree) 추가, `mtlbuffer`에 풀 비움 뒤 비교와 0 채움 시험 추가. METAL §4·METAL-DESIGN 갱신. 끝 상태 M7, 전체 회귀 실패 0
- WI-26.005
  - [X] 복사 횟수·바이트의 전후 값이 기록돼 있고, 허용 앱 장면이 모두 기준과 같으며, WindowServer 낡은 올리기 0, 회귀 실패 0입니다 (NFR-026) — 2026-12-09: IOSurface seed가 이미지와 맞춘 뒤 그대로면 올리기를 건너뜀(METAL-ANALYSIS MA-103, METAL-DESIGN). `mtlsurfaceseq`에 CPU 고침 사이 시험(cpuedit) 추가, 바꾸기 전·후 번들 모두 통과. WindowServer 모드 전환 10회: 올리기 315회 249 MiB → 117회 69 MiB(건너뜀 84회), 낡은 올리기 0, GPU 평균 1.5 ms 그대로, 화면 이상 없음(사용자). 되돌리기는 다른 프로세스가 읽을 수 있어 줄이지 않음. 끝 상태 M7, 전체 회귀 실패 0
- WI-26.006
  - [X] 기능별 사용 수, Vulkan 대응 방법과 장치 지원 여부, 넣을 목록이 METAL-ANALYSIS에 있습니다 (REQ-111·118) — 2026-12-09: 미지원 기능 사용 수(METAL-ANALYSIS MA-104): QuartzCore 161·SkyLight 37 함수를 새 도구 `mtlfuncdump`로 꺼내 변환(130·25 변환), framebuffer fetch 11, imageblock 13, SIMD 그룹 번호 1, 상수가 아닌 오프셋 2. WindowServer 실행 중 변환 실패 0(켬 조건 5부팅)이고 장치가 GPU family에 모두 아니오로 답해 QuartzCore가 이 경로를 고르지 않음. Vulkan 대응: framebuffer fetch → `VK_KHR_dynamic_rendering_local_read`(호스트·Venus 지원), SIMD 그룹 번호 → `SubgroupId`, imageblock 대응 없음. 넣을 목록: 실행 중 쓰이는 것 없음 → WI-26.007·008은 사용자 결정 대기
- WI-26.007
  - [-] ~~시험 셰이더가 변환·`spirv-val`을 통과하고 허용 앱 결과가 기준과 같으며, 리눅스 변환기 시험과 회귀 실패 0입니다(쓰이지 않으면 취소 근거) (REQ-111·118, NFR-019)~~ — **취소(사용자 결정 2026-12-09)**: framebuffer fetch는 실행 중에 쓰이지 않음(METAL-ANALYSIS MA-104)
- WI-26.008
  - [-] ~~넣은 기능마다 시험이 통과하고 QuartzCore 기본 라이브러리 변환 수의 전후 값이 있으며, 리눅스 변환기 시험과 회귀 실패 0입니다 (REQ-111·118, NFR-019)~~ — **취소(사용자 결정 2026-12-09)**: 넣을 기능 가운데 실행 중에 쓰이는 것이 없음(MA-104)
- WI-26.009
  - [X] 판단 자료(`work-items/WI-26.009-binary-release-decision.md`)가 있고, 사용자 결정이 날짜와 함께 기록돼 있습니다 (REQ-124, Q-06, R-15·R-21) — 2026-12-09: 판단 자료 `work-items/WI-26.009-binary-release-decision.md`(R-15 Venera 헤더 열람 기록·전문가 확인 전, R-21 분석 원칙, 바이너리 내용 확인: 우리 코드와 Mesa·LLVM만·Apple 코드·셰이더 없음·고지 포함, 비슷한 프로젝트 배포 방식, 선택지 A·B·C). 사용자 결정 "A. 소스만 유지": 릴리스에 바이너리를 첨부하지 않음(REQUIREMENT v4.10). 배포 묶음(WI-26.010)은 만들어 시험하되 첨부하지 않음
- WI-26.010
  - [X] 묶음 스크립트가 묶음과 sha256을 만들고(종료 코드 0), 검사에 걸리는 것이 없으며, 묶음과 안내만으로 시험 VM 사본에 설치·제거가 됩니다 (REQ-124) — 2026-12-09: `packaging/make-dist.sh`(묶음, 파일별 SHA256SUMS, zip과 sha256), 설치 안내 `packaging/dist/README-INSTALL.md`·`.en.md`, `metal-bundle.sh` 배포 모드(옆 번들, 24H241·드라이버·SIP 확인, remove·purge는 sudo만). 검사(번들 서명, `.metallib` `.air` `.bc` `.dSYM` 없음, 묶음·펼친 패키지에 사용자 이름·홈·호스트 이름 없음) 통과, 홈 경로를 넣으면 종료 코드 1로 실패 확인. 시험 VM 사본(`pre-wi26010`)에서 개발판을 지운 뒤 묶음과 안내만으로 드라이버·Metal 번들 설치, 전체 회귀 실패 0, 안내대로 제거해 모두 지워짐, 사본으로 되돌림. INSTALL §10·§11, CLAUDE.md. 공개 릴리스에는 첨부하지 않음(WI-26.009)
- WI-26.011
  - [X] 전체 회귀 실패 0, 켬 조건 시험에서 패닉·WindowServer 충돌과 부트 로고 빨간 프레임이 없고(첫 scanout 검은 화면, WI-26.002), 성능이 v0.11.0 기준보다 나빠지지 않았으며, 끝 상태가 M7과 같습니다 (AC-19·21·22, NFR-025·026) — 2026-12-10: release 빌드(단위 164, 변환기 커널 34·렌더 28) 설치 뒤 켬 조건: 부트 로고 빨간 프레임 0(녹화), 로그인, `perf-ws.sh all`, 모드 전환 20회, 잠자기 3회, 패닉·WindowServer 충돌 없음, GPU 평균 1.5~1.6 ms·한 프레임 넘음 0.3~0.8%(v0.11.0 26.6 ms·27%), 낡은 올리기 0. 첫 측정에서 버퍼 풀 회귀(큰 HiDPI 모드에서 매핑 실패를 복구 못 해 명령 버퍼 5개 미제출)를 찾아 WI-26.013으로 고친 뒤 다시 측정해 모두 복구. 끝 상태 M7, 전체 회귀 실패 0(METAL-ANALYSIS MA-105·106)
- WI-26.012
  - [X] 0.12.0 빌드로 회귀가 통과하고, 개발·공개 저장소에 `main`과 `v0.12.0`이 있으며, 공개 저장소의 릴리스가 WI-26.009 결정대로입니다 (REQ-124) — 2026-12-10: kext·보조 kext `Info.plist` 0.12.0(번들·설정 패널·패키지·배포 묶음이 따름). 커널 단위 테스트 164개, 리눅스 변환기(빌드·커널 34·렌더 28) 통과. `VirtioVGA-0.12.0.pkg`와 번들을 설치·재부팅해 kext 0.12.0 로드, 전체 회귀 실패 0. 배포 묶음 0.12.0 검사 통과(첨부하지 않음). 사용자 확인("전부 진행") 뒤 `main` fast-forward 병합과 주석 태그 `v0.12.0`, 공개 저장소에 공개본·태그 `v0.12.0`·GitHub 릴리스(노트만, 바이너리 없음, WI-26.009). OpenCore 보조 kext는 소스가 바뀌지 않아 EFI의 예전 판(0.9.0)을 그대로 둠
  - 공개 기록(2026-12-10): 공개 저장소 `main`에 공개본 커밋 `38cae18`(44개 파일, 개인정보 검사·깨진 링크 0, 바이너리 없음)과 주석 태그 `v0.12.0`. GitHub 릴리스 `OSX-VirtioMETAL 0.12.0`을 노트만으로 발행(한/영, 바이너리 없음, Latest). `v0.11.0` 태그와 릴리스는 그대로
- WI-26.013
  - [X] 큰 HiDPI 모드에서 매핑 실패가 모두 복구되어 미제출 명령 버퍼가 0이고, GPU 시간이 WI-26.004 수준이며, 회귀 실패 0입니다 (NFR-026, REQ-102) — 2026-12-10: 버퍼 메모리 풀 크기 단위를 2의 거듭제곱에서 옥타브 8칸으로(늘어남 12.5% 미만), 최소 4 KiB. 같은 측정에서 매핑 실패 6번 모두 복구·미제출 0, GPU 평균 그대로(1.5 ms), 허용 앱 회귀 실패 0(METAL-ANALYSIS MA-105, METAL-DESIGN)

### P27. compute 실용화·도구 다듬기·셰이더 재개·새 macOS 빌드 조사

P26 뒤 남은 네 갈래(compute 실용화, 도구·부팅 다듬기, 취소한 셰이더 기능 재개, 새 macOS 빌드 조사)를 한 Phase에서 다룹니다(2026-12-10 사용자 선택, REQUIREMENT v4.11). 네 갈래는 서로 기다리지 않고, 끝에 통합 재시험과 `v0.13.0`으로 마무리합니다(**v0.13.0**). Finder 허용 방식(Q-28)과 조사할 빌드(Q-29)는 해당 WI 시작 때, 지원 빌드 확장은 WI-27.010에서 사용자가 정합니다. 세부는 phases/PHASE-PLAN-27.md에 있습니다.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-27.001 | compute 기능 조사(장치 지원, AIR 호출, 넣을 목록) | 0.5 |
| [X]    | WI-27.002 | 변환기: 원자 연산 | 2 |
| [X]    | WI-27.003 | 변환기: SIMD 그룹 함수와 내장 변수 | 2 |
| [X]    | WI-27.004 | Finder로 연 앱의 허용 방식(Q-28) | 2 |
| [X]    | WI-27.005 | 도구: 드라이버를 끈 부팅에서 overlay 판단 | 0.5 |
| [X]    | WI-27.006 | 첫 scanout 깜박임 관찰과 개선 시도 | 1 |
| [-]    | WI-27.007 | ~~변환기: framebuffer fetch와 첨부 읽기(WI-26.007 재개)~~ (취소) | 2 |
| [X]    | WI-27.008 | 변환기: 나머지 셰이더 기능(WI-26.008 재개) | 2 |
| [X]    | WI-27.009 | 새 macOS 빌드 조사(Q-29, 사용자가 VM 준비) | 2 |
| [X]    | WI-27.010 | 지원 빌드 판단 자료(사용자 결정) | 1 |
| [X]    | WI-27.011 | 통합 재시험 | 1.5 |
| [X]    | WI-27.012 | 릴리스: 0.13.0, `main` 병합, `v0.13.0`, 공개 저장소 | 0.5 |

- WI-27.001
  - [X] 장치 지원, AIR 호출 이름과 SPIR-V 대응, 넣을 목록이 METAL-ANALYSIS에 있습니다 (REQ-120) — 2026-12-10: 장치(새 도구 `vkcaps`): subgroup 연산 모두 지원(기본 64, `subgroupSizeControl`로 32 고정 가능), 32·64비트 정수 원자 지원, 실수 원자 확장 없음. 시험 커널의 AIR 호출 이름과 SPIR-V 대응, 시스템 metallib 118개 중 46개가 원자·SIMD·quad 사용(가장 많은 것: 정수 원자 더하기 20, `simd_shuffle_down` 18). 지금 변환기는 이름을 남기고 거절. 넣을 목록은 METAL-DESIGN §5.9(METAL-ANALYSIS MA-109)
- WI-27.002
  - [X] 시험 커널이 변환·`spirv-val`을 통과하고 결과가 CPU 값과 같으며, 리눅스 변환기 시험과 회귀 실패 0입니다 (REQ-120, NFR-019) — 2026-12-10: 32비트 정수 원자 연산 전부(장치·threadgroup), 실수 더하기·빼기(비교 교환 반복, 사용자 결정 "비교-교환 반복으로 넣음")와 교환, 커널 안 `threadgroup` 변수를 넣음. 시험 커널 6개(`atomic.metal`)가 리눅스 RADV(검사 40)와 VM 번들(`mtlcompute` 323, 4회)에서 CPU 기준값과 같음. 변환기 단위 67·spirv-val 116·렌더 28, 무작위 221, 허용 앱 회귀 실패 0. 실수 원자 더하기는 한 주소 경합에서 느림(2^20 스레드 1.57초, 알려진 제약으로 METAL 문서에 적음)(METAL-ANALYSIS MA-110)
- WI-27.003
  - [X] 시험 커널이 변환·`spirv-val`을 통과하고 결과가 CPU 값과 같으며, `threadExecutionWidth`가 장치 값과 맞고, 회귀 실패 0입니다 (REQ-120, NFR-019) — 2026-12-10: SIMD 내장 인자 7종, 축소·스캔·shuffle(범위 밖 레인 유지)·fill·broadcast·투표·ballot·quad 함수·SIMD 장벽, LLVM `freeze`를 넣음. 번들은 모든 compute 파이프라인을 subgroup 크기 32로 고정하고 `threadExecutionWidth` 32(이전 64), `shaderSubgroupExtendedTypes` 켬. 시험 커널 9개(`simd.metal`)가 리눅스 RADV(검사 49)와 VM 번들(`mtlcompute` 351, 4회)에서 CPU 기준값과 같음. 변환기 단위 68·spirv-val 127·렌더 28, 무작위 221, 허용 앱 회귀·`vk_check` 실패 0(METAL-ANALYSIS MA-111)
- WI-27.004
  - [X] 목록에 넣은 앱을 Finder로 열면 장치가 보이고, 목록에 없는 앱·WindowServer에는 보이지 않으며, 로그인·재부팅에 문제가 없고, 회귀 실패 0입니다 (REQ-125, REQ-094) — 2026-12-10: Q-28 결정("root 소유 허용 목록 파일")대로 번들이 `/Library/Application Support/VirtioVGA/metal-apps.txt`(root 소유, 번들 ID)를 봄. WindowServer·`/System`·`com.apple.*` 제외, 관리 스크립트 `metal-apps.sh`(pkg 포함). 시험 앱을 `open`으로: 목록에 있으면 장치·계산 정상, 없으면 장치 0. 목록이 있는 상태로 재부팅해 로그인·WindowServer 정상, 충돌 0. 단위 168, 회귀 실패 0. 허용 상태는 `metal-apps.sh list`와 번들 기록으로 봄(METAL-ANALYSIS MA-112)
- WI-27.005
  - [X] `-vvideooff` 부팅의 overlay에서 두 도구가 동작하고, 원본 VM 판정은 그대로이며, 단위 테스트·회귀 실패 0입니다 (REQ-126) — 2026-12-10: 드라이버가 붙어 있으면 지금처럼 `VVDeviceFeatures`로, 없으면 virtio-gpu PCI BAR4 크기(시험용 hostmem 256 MiB, 원본 MSI-X 4 KiB, 기준 64 MiB)로 판단. 호스트 QEMU 비교로 원본 쪽 BAR4 확인, 함수 시험에서 원본 흉내 거절. `-vvideooff` 부팅에서 사용자가 `metal-bundle.sh install`·`p10-overlay.sh args` 실행해 멈추지 않음. INSTALL ko/en 갱신. 단위 164, 끝 상태 M7·회귀 실패 0(METAL-ANALYSIS MA-107)
- WI-27.006
  - [X] 시험한 방법과 녹화 결과가 METAL-ANALYSIS에 있고, 나아진 방법이 있으면 넣고 없으면 알려진 제약으로 두며, 빨간 프레임 0, 회귀 실패 0입니다 (REQ-035) — 2026-12-10: 첫 SET_SCANOUT을 첫 모드 전환(또는 30초)까지 미루고 그동안 우리 화면을 VGA 메모리에 50 ms마다 비춤(4번째 바이트에 파랑 바이트, 호스트 VGA 표시가 그 바이트를 파랑으로 읽음). 녹화 4회: 부팅 중간 0.7초 깜박임 없음, 로고·진행 막대 연속, 로그인 화면 직전 검은 화면 약 0.5초, 빨간 프레임 0. 사용자 결정 "기본으로 바꿈"(`vvideo_boot_hold=0`이면 예전 동작), REQ-035 v4.12, INSTALL ko/en. 단위 164, 끝 상태 M7·회귀 실패 0(METAL-ANALYSIS MA-108)
- WI-27.007
  - [-] ~~시험 셰이더가 변환·`spirv-val`을 통과하고 허용 앱 결과가 기준과 같으며, 리눅스 변환기 시험과 회귀 실패 0입니다 (REQ-111·118, NFR-019)~~ — **취소(사용자 결정 "다시 취소하고 WI-27.008로", 2026-12-10)**: Venus 장치(확장 104개)에 `VK_KHR_dynamic_rendering_local_read`·`VK_EXT_rasterization_order_attachment_access`가 없고(호스트 RADV는 지원), 남는 방법은 그리기마다 렌더 대상을 텍스처로 복사하는 것뿐이며(한 그리기 안 겹친 도형 순서는 보장 못 함), x86 macOS 앱은 framebuffer fetch를 Apple GPU 계열에서만 써 우리 장치(계열 모두 아니오)에서는 쓰지 않음(MA-104 실행 중 사용 0)
- WI-27.008
  - [X] 넣은 기능마다 시험이 통과하고 QuartzCore 기본 라이브러리 변환 수의 전후 값이 있으며, 리눅스 변환기 시험과 회귀 실패 0입니다 (REQ-111·118, NFR-019) — 2026-12-10: 깊이 텍스처(`depth2d`) 비교 표본·표본·읽기, 기울기 표본, 버퍼의 8·16비트 쓰기(워드 묶음 또는 원자 and·or)를 넣음. 시험: 좁은 쓰기 5개가 리눅스 RADV(검사 54)와 VM(`mtlcompute` 366)에서, 깊이·기울기가 VM `mtlsample` 15에서 CPU 값과 같음. 변환기 단위 70·spirv-val 139·렌더 28, 회귀 실패 0. QuartzCore 변환 130 → 131, SkyLight 25 그대로(남은 실패는 framebuffer fetch·imageblock·특수화 전 함수 상수·상수가 아닌 오프셋)(METAL-ANALYSIS MA-113)
- WI-27.009
  - [X] 빌드별 비교표와 시험 결과가 METAL-ANALYSIS에 있고, 원본·기존 시험 VM은 건드리지 않았습니다 (REQ-127, NFR-020·022) — 2026-12-10: 사용자 결정(Q-29)대로 Ventura 13.7.8 `22H730`·Sonoma 14.8.9 `23J631`·Tahoe 26.7.3 `25G342`·Sequoia 15.8.3 `24H241` 이미지를 차례로 조사. `mtlifacedump`·`iface-compare.py` 비교: `_limits`는 Sonoma·Tahoe 같음, Ventura 필드 64개(번들이 거절). `bitcodeData`는 모두 `_MTLFunction`. 늘어난 필수 메서드는 `_MTLDevice`가 구현하거나 번들이 이미 구현(SDK 26.2). 산출물은 배포 대상 15.0·kext KPI 24라 13·14에서 실행 불가(실행 시험 못 함). Tahoe 시험 VM(사용자 설치)에서 kext·번들이 그대로 동작하고 빌드 판정 우회 시 장치 생성, compute·텍스처·상태·blit·버퍼·큐 시험 실패 0. 실패는 Tahoe 컴파일러의 새 읽기 형식(`air.get_read_sampler`, AIR v28) 하나로, 읽기 셰이더 3개·QuartzCore·MPS가 변환 실패. 개발 VM은 빌드만 함, Ventura·Sonoma·Sequoia 이미지는 실행만 함(METAL-ANALYSIS MA-114)
- WI-27.010
  - [X] 판단 자료(`work-items/WI-27.010-macos-build-decision.md`)와 사용자 결정이 날짜와 함께 기록돼 있고, 결정대로 NFR-022와 코드가 맞습니다 (REQ-127, NFR-022) — 2026-12-10: 판단 자료 `work-items/WI-27.010-macos-build-decision.md`(선택지 A 그대로·B Tahoe 추가·C 13·14 추가·D Tahoe로 옮김, 각각의 규모, 추천 B1). 사용자 결정 **C. 13·14·15·26 네 빌드, 다음 Phase(P28)에서**. 규모(8 man-day 이상)가 커서 P27에서는 판정을 바꾸지 않음: NFR-022는 v4.15에서 P28까지 `24H241` 유지로 적고 코드도 그대로(REQUIREMENT v4.15, Q-05 변경)
- WI-27.011
  - [X] 전체 회귀 실패 0, 켬 조건 시험에서 패닉·WindowServer 충돌과 부트 로고 빨간 프레임이 없고, 성능이 v0.12.0보다 나빠지지 않았으며, 끝 상태가 M7과 같습니다 (AC-19·21·22, NFR-025·026) — 2026-12-11: release 빌드(`e140d12`) 설치 뒤 변환기(단위 70·커널 54·렌더 28)·단위 168·M7 회귀 실패 0. 켬 조건: 부트 로고 빨간 프레임 0(녹화), 로그인, `perf-ws.sh all`(가만히 CPU 1.5%, 모드 전환 GPU 평균 1.50 ms·한 프레임 넘음 0.26%, 낡은 올리기 0), 모드 전환 20회, 잠자기 3회, Finder로 연 허용 앱 동작, 패닉·WindowServer 충돌 없음. 매핑 실패 17번 가운데 1번이 복구되지 않아 명령 버퍼 1개 미제출(한 프레임) — 사용자 결정 "알려진 한계로 기록"(MA-92와 같은 창 몫 한계, P28 후보). 끝 상태 M7, 회귀 실패 0(METAL-ANALYSIS MA-115)
- WI-27.012
  - [X] 0.13.0 빌드로 회귀가 통과하고, 개발·공개 저장소에 `main`과 `v0.13.0`이 있으며, 공개 릴리스는 노트만입니다 (REQ-124) — 2026-12-11: kext·보조 kext `Info.plist` 0.13.0(번들·설정 패널·패키지·배포 묶음이 따름). 커널 단위 테스트 168개, 리눅스 변환기(단위 70·커널 54·렌더 28) 통과. `VirtioVGA-0.13.0.pkg`와 번들을 설치·재부팅해 kext 0.13.0 로드, 전체 회귀 실패 0. 배포 묶음 0.13.0 검사 통과(첨부하지 않음). 사용자 확인("전부 진행") 뒤 `main` fast-forward 병합과 주석 태그 `v0.13.0`을 개발 저장소에 푸시, 공개 저장소에 공개본·태그·노트만 릴리스
  - 공개 기록(2026-12-11): 공개 저장소 `main`에 공개본 커밋 `caa2d0a`(78개 파일, 개인정보 검사·깨진 링크 0, 바이너리 없음)과 주석 태그 `v0.13.0`. GitHub 릴리스 `OSX-VirtioMETAL 0.13.0`을 노트만으로 발행(한/영, 바이너리 없음, Latest). `v0.11.0`·`v0.12.0` 태그와 릴리스는 그대로

### P28. 지원 빌드 확장과 설치·화면 결함 수정

P27의 지원 빌드 결정(WI-27.010: 13·14·15·26 네 빌드, Q-05 v4.15)과 v0.13.0 뒤에 찾은 결함(MA-115·116)을 한 Phase에서 다룹니다(2026-12-11 사용자 선택: 결함 2건 수정, 미제출 1건 개선, REQUIREMENT v4.16). 결함 세 가지를 먼저 고치고, 13·14 사전 확인(Q-31)으로 계속 여부를 정한 뒤 배포 대상 13.0 한 벌 빌드, kext·번들의 빌드별 처리, 변환기 AIR 형식, 빌드별 회귀로 이어 `v0.14.0`으로 마무리합니다(**v0.14.0**). 켬 조건의 허용 빌드는 Q-30으로 사용자가 정합니다. 세부는 phases/PHASE-PLAN-28.md에 있습니다.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-28.001 | 결함: 부팅 화면 유지 끝 조건 | 1 |
| [X]    | WI-28.002 | 결함: SIP가 켜진 새 VM의 pkg 설치 | 0.5 |
| [X]    | WI-28.003 | 켬 조건 모드 전환의 명령 버퍼 미제출 | 1.5 |
| [X]    | WI-28.004 | 13·14 사전 확인(Q-31) | 1.5 |
| [X]    | WI-28.005 | 배포 대상 13.0 한 벌 빌드 | 2 |
| [X]    | WI-28.006 | kext: 네 빌드 로드와 2D 동작(13·14 MSI-X 조사·폴링 대체, Q-31) | 2.5 |
| [X]    | WI-28.007 | 번들: 빌드 목록 판정과 빌드별 차이(Q-30) | 2 |
| [X]    | WI-28.008 | 변환기: AIR v28 읽기 형식 | 1 |
| [X]    | WI-28.009 | 변환기: 13·14 컴파일러의 AIR | 1.5 |
| [X]    | WI-28.010 | 빌드별 회귀 | 2 |
| [X]    | WI-28.011 | 문서: 지원 빌드 표와 설치 순서 | 1 |
| [X]    | WI-28.012 | 통합 재시험 | 1.5 |
| [X]    | WI-28.013 | 릴리스: 0.14.0, `main` 병합, `v0.14.0`, 공개 저장소 | 0.5 |

- WI-28.001
  - [X] 같은 해상도 조건에서 `VVBootScreen`이 시간 초과가 아닌 모드 설정으로 끝나고, 녹화에서 색 틀어짐·검은 영역·빨간 프레임이 없으며, 다른 해상도 조건의 동작이 v0.13.0과 같고, 단위 테스트·회귀 실패 0입니다 (REQ-035) — 2026-12-11: `changeMode`가 같은 모드여도 유지를 끝내고(`endBootHoldForModeSet`), 시간 초과 때는 화면을 지우지 않음(`vv/BootHold.hpp`, 단위 174). 1280×800 부팅에서 `held 16ms end=mode-set`, 녹화 색 틀어짐·검은 영역·빨간 프레임 0. 1600×900 부팅은 WindowServer가 먼저 같은 모드를 설정해 부팅 중 약 0.8초 깜박임(v0.12.0 동작)이 돌아옴 — 사용자 결정 "A 같은 모드 설정에서 바로 끝냄"으로 "다른 해상도 조건이 v0.13.0과 같음"은 이 동작으로 대신함(REQUIREMENT v4.17). M7 회귀 실패 0. Tahoe 확인은 WI-28.010(METAL-ANALYSIS MA-117)
- WI-28.002
  - [X] SIP가 켜진 새 VM에서 안내대로 하면 설치가 한 번에 끝나고, SIP가 풀린 VM의 설치는 그대로이며, 회귀 실패 0입니다 (REQ-124) — 2026-12-11: postinstall이 SIP 때문에 등록하지 못하면 "등록 대기" 표시 파일을 남기고 성공으로 끝냄. `opencore-setup.sh`는 등록 대기 중 SIP가 켜져 있으면 보조 kext를 꺼 둔 채 SIP만 낮추고(1/2), 재부팅 뒤 다시 실행하면 확인 뒤 등록·보조 kext 켜기. README-INSTALL·INSTALL ko/en 순서 갱신. 깨끗한 Sequoia(SIP 켜짐)에서 실패 메시지·멈춘 화면 없이 설치 완료, 확인 N이면 아무것도 바뀌지 않음, SIP가 풀린 VM의 재설치는 그대로, 개발 VM에 최종 pkg 설치 뒤 M7 회귀 실패 0(METAL-ANALYSIS MA-118)
- WI-28.003
  - [X] 재현 시험과 켬 조건 모드 전환 40회에서 명령 버퍼 미제출 0이고, 성능이 v0.13.0보다 나빠지지 않으며, 회귀 실패 0입니다 (REQ-129, NFR-026) — 2026-12-11: 원인은 기록 객체와 임시 버퍼가 인코딩 스레드의 자동 해제 풀에 남아 GPU 완료 뒤에도 돌아오지 않던 것. `NS_RETURNS_RETAINED`, 인코더가 `endEncoding`에서 기록을 놓음, IOSurface 올리기·CPU 복사 안의 자동 해제 풀, 반납 최대 0.5초 기다리기. 새 재현 시험(`mtlbuffer` in-flight staging) 수정 전 3/3 실패 → 수정 뒤 3/3 통과. 켬 조건 모드 전환 40회 미제출 0, GPU 평균 1.55 ms·넘음 0.04%(v0.13.0 1.50 ms·0.26%). 허용 앱 A/B에서 `mtlrender` 6.7 → 2.5초 등 빨라짐. M7 회귀 실패 0(METAL-ANALYSIS MA-119)
- WI-28.004
  - [X] 구성 요소별 13·14 빌드·로드 결과와 남은 일이 METAL-ANALYSIS에 있고, 계속 여부(필요했다면 Q-31 사용자 결정)가 날짜와 함께 기록돼 있습니다 (REQ-128) — 2026-12-11: 배포 대상 13.0 시험 빌드는 번들 코드 4곳(15.0·14.0 API에 사용 가능 표시)만 고치면 통과. Ventura·Sonoma에서 pkg 설치(새 VM 경로)와 kext(KPI 22.0) 로드는 됨. 13·14 모두 MSI-X 인터럽트 등록 실패(Ventura INTx는 인터럽트 0). Sonoma 폴링에서 2D 정상, 장치 생성, 회귀 10/12 통과(실패 2건은 14 상수 샘플러 형식). Ventura는 `_limits` 64필드로 거절. 사용자 결정 Q-31 "계속: MSI-X 조사 + 폴링 대체"(METAL-ANALYSIS MA-120)
- WI-28.005
  - [X] 모든 산출물의 최소 OS가 13.0이고 경고 없이 빌드되며, 개발 VM의 회귀 실패 0입니다 (REQ-128, NFR-008) — 2026-12-11: 배포 대상을 `scripts/macos-target.sh`(`VV_MACOS_MIN=13.0`, `VV_KERNEL_MIN=22.0.0`) 한 곳에 두고 빌드 스크립트 12개가 읽게 함. `Info.plist` 템플릿 3개는 `@MIN_MACOS@`, kext·보조 kext KPI 22.0과 `opencore-setup.sh` 최소 커널 22.0.0은 빌드 때 공용 값과 같은지 검사. 번들은 15.0 API 9개·14.0 상수 1개에 사용 가능 표시(MA-120). 개발 VM에서 LLVM·Vulkan 로더·Mesa·kext·번들·도구·pkg·배포 묶음을 처음부터 빌드: 산출물 최소 OS 13.0(번들, ICD, 로더, 도구, pkg 안 kext·설정 패널·에이전트·`vvstat`, LLVM), pkg 설치 조건 13.0, 15.0 빌드 대비 새 경고 없음. 단위 174, 리눅스 변환기(단위 70·커널 54·렌더 28), 13.0 빌드 설치 뒤 M7 회귀 실패 0
- WI-28.006
  - [X] 네 빌드에서 kext가 로드되고 2D 시험(모드 전환 10회, 커서, 잠자기 1회, 자동 전환)이 통과하며, 단위 테스트·회귀 실패 0입니다 (REQ-128, NFR-008) — 2026-12-11: 13·14는 공개 API로 MSI-X를 구성하지 못해(`configureInterrupts` → Unsupported) MSI-X 실패 때 폴링으로 대체(`VVIrqFallback`), 15·26은 그대로 MSI-X. 폴링 CPU는 MSI-X와 비슷(`kernel_task` 3.3%). 네 빌드에서 모드 전환 10회·잠자기 1회·커서·자동 전환 통과(장치 오류 0, 모드 실패 3건은 드라이버 밖). 14의 WindowServer 되돌리기로 생긴 자동 전환 반복을 에이전트가 멈추게 함(감지 경로 자체는 재현되지 않아 확인하지 못함). 26 VM의 S3 깨우기 실패는 사용자 결정으로 알려진 제약. 단위 174, 개발 VM M7 회귀 실패 0(MA-121)
- WI-28.007
  - [X] 네 빌드에서 허용 프로세스가 장치를 받고 목록 밖 빌드는 거절되며, 켬 조건 허용이 Q-30 결정과 같고, 회귀 실패 0입니다 (REQ-128, NFR-022) — 2026-12-11: 번들 판정을 빌드 목록(`VVMetalBuilds.h`, 13·14·15·26)으로 바꾸고 13의 `_limits` 64필드를 받음. 네 빌드에서 허용 프로세스가 디버그 우회 없이 장치를 받고(13·14·26 `device allowed`), 시험용 값 `24H999`·`24G90`은 거절. WindowServer 실행 파일 경로는 네 빌드가 같음. Q-30 결정 C로 켬 조건 허용은 `24H241`만(번들·`metal-ws.sh`·설정 패널, 13·14·26에서 `on` 거절 확인). 설정 패널에 빌드 행을 더하고 알림 잘림·위쪽 잘림을 고침(13·15 렌더 확인). 단위 177, 개발 VM M7 회귀 실패 0(MA-122)
- WI-28.008
  - [X] v28 시험 파일이 변환·`spirv-val`을 통과하고 리눅스 RADV 결과가 CPU 값과 같으며, Tahoe의 표본·렌더·MPS·Core Animation 시험이 실패 0이고, 리눅스 변환기 시험과 회귀 실패 0입니다 (REQ-128, NFR-019) — 2026-12-12: 변환기가 `air.get_read_sampler`와 인자가 늘어난 `air.read_texture_2d`(6개)·`air.read_depth_2d`(7개)를 받음(샘플러가 그 호출의 결과이고 오프셋이 0일 때). Tahoe에서 만든 시험 파일 5개가 v27과 같은 SPIR-V로 바뀜(`V28Tests.cpp`, spirv-val 통과, RADV 결과는 같은 SPIR-V라 같음). 리눅스 변환기 72·spirv-val 144·커널 54·렌더 28 실패 0. Tahoe에서 `mtlsample` 15·`mtlrender` 58·`mtlmps` 19·`mtlcarender` 19장면 실패 0. 개발 VM 단위 177·M7 회귀 실패 0. macOS ASan 변환기 무작위 시험은 52분 넘어 멈춤(리눅스에서 통과)(MA-123)
- WI-28.009
  - [X] 13·14의 AIR 형식과 차이가 METAL-ANALYSIS에 있고, 시험 셰이더가 두 빌드에서 변환·실행되며, 리눅스 변환기 시험과 회귀 실패 0입니다 (REQ-128, NFR-019) — 2026-12-12: 13·14 컴파일러의 차이는 둘. `constexpr sampler`가 `[2 x i64]` 대신 `i64` 하나(15와 아래 63비트가 같고 맨 위 비트만 켜짐)이고, 13은 `switch (a & 15)`를 `trunc → i4`·`switch i4`(`i3`도)로 만듦. 변환기가 둘을 받아 13·14에서 꺼낸 시험 함수 73개씩이 모두 변환·spirv-val 통과. 시험 파일 6개(`a13.*`·`a14.*`). 리눅스 변환기 74·spirv-val 150·커널 56·렌더 28 실패 0. 13·14 시험 VM 회귀(`mtlcompute` 604·무작위 221, 표본·렌더·텍스처·상태·blit·버퍼·MPS·CA 등) 실패 0. 개발 VM 단위 177·M7 회귀 실패 0(MA-124)
- WI-28.010
  - [X] 지원하기로 한 빌드마다 회귀 실패 0이고, 빌드별 결과표가 METAL-ANALYSIS에 있으며, 끝 상태가 각 VM의 M7과 같습니다 (REQ-128, NFR-025) — 2026-12-12: `423a655` 배포 묶음을 네 VM에 설치. 13·14·15·26 모두 회귀 묶음(compute 604·무작위 221, 표본 15·렌더 58·텍스처 209, 상태 286·blit 31·버퍼 49, MPS 19·CA 19장면, 표면·큐 16·라이브러리, 허용 앱) 실패 0, 시험 중 충돌 없음. 13·14는 AppKit을 링크하지 않은 프로세스에서 `MTLCreateSystemDefaultDevice`가 nil이어서 허용 앱 도구가 AppKit을 링크하게 고침(번들 변경 없음). 켬 조건 시험(15만, Q-30): 로그인, 모드 전환 10회, 잠자기 1회 정상, 새 WindowServer 충돌 없음. 끝 상태는 각 VM의 M7(시험 VM은 켬 조건 꺼짐·허용 목록 없음)(MA-125)
- WI-28.011
  - [X] 문서의 지원 빌드·제약이 WI-28.010 결과와 같고, 공개본 깨진 링크 0입니다 (REQ-124, REQ-128) — 2026-12-12: INSTALL(한·영)에 지원 빌드 표(13.7.8 `22H730`·14.8.9 `23J631`·15.8.3 `24H241`·26.7.3 `25G342`, 2D·인터럽트·허용 앱 Metal·WindowServer 합성)와 빌드별 설명을 두고, README·SECURITY·NEW-VM-INSTALL·METAL·README-INSTALL(한·영)이 같은 내용을 가리킴. 알려진 제약에 13·14 명령줄 프로그램의 기본 장치(MA-125), 14 창 크기 자동 전환 되돌리기(MA-121)를 더하고 26 VM 시스템 잠자기는 WI-28.006에서 넣음. 시험 VM 준비 절차(OpenCore를 VM 디스크 EFI로 옮기기, 설치 순서, 빌드별 회귀)를 DEBUGGING §4(한·영)와 `scripts/efi-migrate.sh`로 둠. 공개본 451개 내보냄, 깨진 링크 0
- WI-28.012
  - [X] 전체 회귀 실패 0, 켬 조건에서 패닉·WindowServer 충돌·부트 로고 결함·명령 버퍼 미제출이 없고, 성능이 v0.13.0보다 나빠지지 않았으며, 끝 상태가 M7과 같습니다 (AC-19·21·22, REQ-129, NFR-025·026) — 2026-12-12: HEAD `5452044` 배포 묶음. 리눅스 변환기 74·spirv-val 150·커널 56·렌더 28, 단위 177 실패 0. 개발 VM M7 회귀(켬 조건 전·후) 실패 0. 켬 조건: 부트 로고 빨강·시안 0(0.8초 깜박임은 WI-28.001 결정 A), WindowServer CPU 1.1%(v0.13.0 1.5%), 모드 전환 10회 평균 1.43 ms·한 프레임 넘음 0(v0.13.0 1.50 ms·2), 모드 전환 20회·잠자기 3회 실패 0, 패닉·WindowServer 충돌 0, `vkMapMemory -5` 3번 모두 복구해 명령 버퍼 미제출 0. 끈 뒤 M7. Ventura·Sonoma·Tahoe는 체크섬 확인·설치·회귀·허용 앱 실패 0(MA-126)
- WI-28.013
  - [X] 0.14.0 빌드로 회귀가 통과하고, 개발·공개 저장소에 `main`과 `v0.14.0`이 있으며, 공개 릴리스는 노트만입니다 (REQ-124) — 2026-12-12: kext·보조 kext `Info.plist` 0.14.0(번들·설정 패널·패키지·배포 묶음이 따름). README·SECURITY·METAL(한·영) 버전과 P28 단계. 커널 단위 테스트 177개, 리눅스 변환기(단위 74·spirv-val 150·커널 56·렌더 28) 통과. `VirtioVGA-0.14.0.pkg`와 번들 0.14.0을 개발 VM에 설치(번들은 빌드 결과와 같음) 뒤 전체 회귀(허용 앱·`vk_check` 포함) 실패 0. `main` 병합과 `v0.14.0` 태그, 공개 저장소 공개본·태그·노트만 있는 GitHub 릴리스(사용자 "전부 진행")
  - 공개 기록(2026-12-12): 공개 저장소 `main`에 공개본 커밋 `3251db6`(85개 파일, 개인정보 검사·깨진 링크 0, 바이너리 없음)과 주석 태그 `v0.14.0`. GitHub 릴리스 `OSX-VirtioMETAL 0.14.0`을 노트만으로 발행(한/영, 지원 빌드 표, 바이너리 없음, Latest). `v0.11.0`~`v0.13.0` 태그와 릴리스는 그대로

### P29. 켬 조건 확대, 매핑 실패·성능, 허용 앱 호환성, 남은 결함 정리

v0.14.0 뒤에 남은 일을 네 갈래로 다룹니다(2026-12-12 사용자 선택: "켬 조건을 13·14·26에 열기", "메모리 매핑 실패·성능", "허용 앱 Metal 호환성", "남은 결함·유지보수", REQUIREMENT v4.20). 빌드별 켬 조건 시험으로 13·14·26의 WindowServer 합성을 시험하고 통과한 빌드만 사용자 결정으로 엽니다(Q-30 C, Q-32). 켬 조건의 매핑 실패를 측정해 줄이고(Q-33) 화면 처리 시간을 줄이며, 허용한 앱이 기대하는 기능 조회·reflection·non-uniform threadgroup을 보강합니다(Q-34). 1:1 모드 사라짐, 13·14 기본 장치, 26 S3를 정리하고 새 빌드 추가 절차를 스크립트로 둔 뒤 `v0.15.0`으로 마무리합니다(**v0.15.0**). 세부는 phases/PHASE-PLAN-29.md에 있습니다.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-29.001 | 켬 조건 시험 수단(디버그 번들·시험 표시에서만 목록 밖 허용) | 0.5 |
| [X]    | WI-29.002 | 26 켬 조건 시험과 조사 | 2 |
| [X]    | WI-29.003 | 13·14 켬 조건 시험과 조사 | 2 |
| [X]    | WI-29.004 | 켬 조건 결함 수정과 허용 빌드 결정(Q-32) | 2 |
| [X]    | WI-29.004b | 26 켬 조건의 WindowServer 충돌 원인 조사와 수정(파생, Q-32 B) | 2 |
| [X]    | WI-29.005 | 매핑 실패 측정(Q-33) | 1 |
| [X]    | WI-29.006 | 매핑 실패 대응 | 2 |
| [X]    | WI-29.007 | 켬 조건 화면 처리 시간 | 1.5 |
| [X]    | WI-29.008 | 허용 앱 호환성 조사(Q-34) | 1 |
| [X]    | WI-29.009 | 틀린 기능 응답과 조용한 실패 고치기(간접 그리기·dispatch, 이벤트, BC·MSAA 응답) | 1.5 |
| [X]    | WI-29.010 | reflection과 non-uniform threadgroup | 2 |
| [X]    | WI-29.010b | 변환기 실패 상위 항목(포인터, 배열·큐브 텍스처, 정수 min/max, MPSGraph)(파생) | 2 |
| [X]    | WI-29.011 | 검증 레이어 조사(상한 1) | 1 |
| [X]    | WI-29.012 | 1:1 모드 사라짐(MA-95) | 1 |
| [X]    | WI-29.013 | 13·14 기본 장치와 26 S3 | 1 |
| [X]    | WI-29.014 | 새 빌드 추가 절차 스크립트 | 1.5 |
| [X]    | WI-29.015 | 문서 | 1 |
| [X]    | WI-29.016 | 통합 재시험 | 2 |
| [X]    | WI-29.017 | 릴리스: 0.15.0, `main` 병합, `v0.15.0`, 공개 저장소 | 0.5 |

- WI-29.001
  - [X] 디버그 번들과 시험 표시가 있을 때만 목록 밖 빌드의 WindowServer가 장치를 받고, release 번들·시험 표시 없음에서는 거절되며, 단위 테스트·회귀 실패 0입니다 (REQ-130, R-29) — 2026-12-12: 번들이 디버그 번들과 root 소유 시험 표시(`/private/var/tmp/vvmetal-ws-test`)가 있을 때만 목록 밖 빌드의 WindowServer를 허용(`VVMetalWindowServerBuildAllowed`, 단위 178). `Info.plist`에 `VVBuildConfiguration`, `metal-ws.sh on --test`(디버그 번들 전용, 표시 만듦)·`off`(표시 지움)·`status`. Tahoe에서 release 번들은 `--test`를 거절하고 표시가 있어도 WindowServer를 거절, debug 번들은 표시로 허용. 개발 VM M7 회귀 실패 0. 26 켬 조건의 첫 장애(`setResponsibleProcess:`)는 WI-29.002로(MA-127)
- WI-29.002
  - [X] 26 켬 조건의 결과와 막히는 곳·원인 후보가 METAL-ANALYSIS에 있고, 시험 뒤 VM이 M7로 돌아왔습니다 (REQ-130, NFR-025) — 2026-12-12: `setResponsibleProcess:`(`-(void)…:(int)`, 새 도구 `mtlselfind`로 확인)를 버퍼에 구현해 로그인까지 감. 다음 장애는 Metal 힙 미지원: QuartzCore가 시작 때 `newHeapWithDescriptor:`(4096, private, automatic)로 nil을 받고 임시 표면을 찾지 못해 `push_surface` assert로 WindowServer가 5번 끝남(화면 멈춤·강제 로그아웃). 디버그 삼키기 모드로 그 밖에 빠진 메서드 0건. `timed out fence` 2번은 힙과의 관계 미확인. 녹화에 부트 로고 구간 없음(WI-29.004에서 다시). 재부팅 멈춤은 WI-29.013. 시험 뒤 M7(MA-128)
- WI-29.003
  - [X] 13·14 켬 조건의 결과와 막히는 곳·원인 후보가 METAL-ANALYSIS에 있고, 시험 뒤 VM이 M7로 돌아왔습니다 (REQ-130, NFR-025) — 2026-12-12: 13·14 모두 WindowServer가 우리 장치로 합성, 충돌·빠진 메서드 0, 힙 nil에도 진행. 13: 부트 로고 빨강·시안 0, 로그인·배경·앱, 모드 전환 10회 실패 0, 잠자기 정상(허용 후보). 14: 같은 항목 정상이나 로그인 뒤 배경 그림이 검음(WallpaperAgent `No display descriptor`, M7에서는 없음), 모드 전환 10회 중 2건(확인 시점, 남은 창 크기 모드). 재부팅 멈춤은 WI-29.013. 두 VM 모두 M7 복귀 확인(MA-129)
- WI-29.004
  - [X] 허용 목록이 사용자 결정과 같고, 목록에 든 빌드마다 켬 조건 시험(부트 로고, 로그인, 모드 전환 10회, 잠자기 1회)이 통과하며, 개발 VM 회귀·켬 조건 시험 실패 0입니다 (REQ-130, NFR-022·025) — 2026-12-13: 힙(`VVMetalHeap`)과 버퍼의 `newTiledTextureWithDescriptor:…`(nil)를 더해 13의 로그인 때 충돌을 고침. 사용자 결정으로 목록에 `22H730`·`23J631` 추가. release 번들·시험 표시 없이 13·14·15 모두 충돌 증가 0, 부트 화면 빨강·시안 0, 잠자기 1회 정상, 모드 전환 10회 실패 0(13은 첫 묶음 1회 실패 뒤 40회 연속 성공). 개발 VM M7 회귀 실패 0, 단위 178. 14의 빈 배경은 10비트 동영상이며 번들 없이도 같음. 15 켬 조건의 앱·영상 화면은 잠금 때문에 확인하지 못함. 26은 충돌이 남아 WI-29.004b로 나눔(MA-130)
- WI-29.004b
  - [X] 26에서 켬 조건으로 로그인한 뒤 WindowServer 충돌이 0이거나, 막히는 원인과 우리 쪽에서 고칠 수 없는 근거가 METAL-ANALYSIS에 있고 `25G342`를 허용할지 사용자가 결정했습니다 (REQ-130, NFR-020) — 2026-12-14: 26에서 켬일 때 창 투명도를 바꾸면 매번 충돌함을 재현(26 끔, 13·14 켬은 정상). macOS의 소프트웨어 합성 코드 안이며 장치 응답과 CoreAnimation 옵션 11개를 바꿔도 막지 못함. 사용자 결정으로 `25G342`는 계속 허용하지 않음. 검증 모드 밖의 `_deviceWrapper`를 nil로 고침. 네 빌드 회귀 20/20, 단위 181 실패 0. 15는 화면 잠금 때문에 투명도 시험을 하지 못함(MA-142)
- WI-29.005
  - [X] 매핑 실패가 나는 조건과 그때의 창 사용 내역이 METAL-ANALYSIS에 있고, 대응 후보와 공수가 정리돼 있습니다 (REQ-131) — 2026-12-13: 번들에 창 사용량 측정(`VVMetalWindowUse`)과 `scripts/metal-window.py`를 더해 켬 조건 모드 전환 40회를 잼. 매핑 실패 15에서 13번, 14에서 1번, 모두 복구(미제출 0). 원인 ① 쉬는 메모리 상한 합 144 MiB가 쓸 수 있는 몫 약 119 MiB보다 큼, ② HiDPI 큰 모드에서 쓰는 중인 메모리가 107 MiB까지 올라감. 대응 후보 A1·A2·A3·D와 공수를 정리(Q-33: 사용자 결정 D + A2). 개발 VM M7 회귀 실패 0(MA-131)
- WI-29.006
  - [X] 켬 조건 모드 전환 40회(HiDPI 포함)에서 매핑 실패가 0이거나 결정한 목표 이하이고, 명령 버퍼 미제출 0, 성능이 v0.14.0보다 나빠지지 않으며, 회귀 실패 0입니다 (REQ-131, NFR-026) — 2026-12-13: Q-33 D + A2. 커널이 WindowServer에 창 192 MiB를 허락하고, 복사가 없으면 임시 버퍼를 빌리지 않으며, 쉬는 메모리는 만들기 전에 필요한 크기만, 또는 조용할 때 하나씩 놓음. 켬 조건 모드 전환 80회씩 13·14·15 모두 매핑 실패 0(전 15에서 14), 미제출 0, 충돌 증가 0. 15에서 화면 멈춤 40회에 22.9초 → 약 2.9초, GPU 평균 1.62 → 1.79 ms(한 프레임 넘음 0.2 → 0.3%), 14는 7.75 → 8.22 ms(3.4 → 3.7%). 도중에 찾은 WindowServer 종료(창이 가득 차 Mesa가 기록 실패)와 임시 버퍼 반환 경합을 고침. 한계: 15에서 큰 HiDPI 모드를 오간 뒤 허용 앱의 64 MiB 버퍼가 실패할 수 있음(평소에는 M7과 같음). M7 회귀 실패 0(세 VM), 단위 180(MA-132)
- WI-29.007
  - [X] 측정 결과와 넣은 개선의 전후 수치가 METAL-ANALYSIS에 있고, 모드 전환·창 이동의 GPU 평균 시간이 v0.14.0보다 나빠지지 않으며, 회귀 실패 0입니다 (REQ-131, NFR-026) — 2026-12-13: 구간을 나눠 재니 가장 큰 비용은 GPU 결과를 되돌리는 복사(write-combine 읽기, 278 MiB/s). 스트리밍 읽기(`VVMetalStreamCopy`)로 바꿔 되돌리기 평균 15에서 5.20 → 0.84 ms, 14에서 0.39 → 0.09, 13에서 1.28 → 0.14. GPU 평균은 모드 전환 1.81 → 1.74 ms(15), 창 이동 10.94 → 9.92 ms(14). 창 이동은 CPU 합성이라 GPU 제출이 80초에 20번 정도. `kIOMapPrefault`는 효과가 없어 되돌림. 새 도구 `mtlreadback`·`winmove`. M7 회귀 실패 0(세 VM), 단위 181. v0.14.0과의 비교는 WI-29.005·006의 값(모드 전환 1.62~1.80 ms)으로 함(MA-133)
- WI-29.008
  - [X] 시험한 프로그램과 실패 목록·원인 분류가 METAL-ANALYSIS에 있고, WI-29.009~011의 범위가 정해져 있습니다 (REQ-132) — 2026-12-13: 새 도구 `mtlcompat`으로 흔한 기능 30개를 프로세스마다 하나씩 시험(15·14 같은 결과). 됨 14, 거절 13, 오류 없이 틀림 2(간접 그리기, 이벤트 신호), 중단 1(MPSGraph). BC 압축·32비트 MSAA를 있다고 답하는 것은 사실과 다름. 시스템 셰이더 변환 1,674·실패 578(상수 필요 1,290 제외)과 이유별 집계. 사용자 결정으로 패밀리는 NO 유지, WI-29.009 범위 변경, WI-29.010b 추가, 외부 예제 안 씀(Q-34 A)(MA-134)
- WI-29.009
  - [X] 간접 그리기·간접 dispatch·공유 이벤트 신호와 대기가 `mtlcompat`에서 맞는 결과를 내고, 장치가 답하는 공개 속성이 실제 동작과 같으며, 허용 앱·켬 조건 회귀 실패 0입니다 (REQ-132, NFR-019) — 2026-12-13: 공유 이벤트 신호·대기, fence, 간접 그리기·dispatch, 깊이 바이어스를 넣고, BC 압축·32비트 MSAA 응답 6개를 NO로 바꾸고, 무시하던 명령을 명령 버퍼 오류로 바꿈. `mtlcompat` 됨 14 → 18, 조용히 틀림 2 → 0(세 빌드 같음). 새 시험 `mtlevent` 23개 항목 실패 0(15에서 40회). 켬 조건 13·14·15 매핑 실패·충돌 증가 0, M7 회귀 실패 0(세 VM), 단위 181. 켬 조건에서 큰 해상도를 오간 직후 허용 앱이 합 64 MiB쯤의 버퍼도 못 만들 수 있음을 확인해 한계에 적음(MA-135)
- WI-29.010
  - [X] reflection 시험과 나누어떨어지지 않는 격자 시험이 CPU 값과 같고, 리눅스 변환기 시험과 회귀 실패 0입니다 (REQ-132, NFR-019) — 2026-12-13: 나누어떨어지지 않는 격자를 크기가 다른 조각으로 나눠 실행하고(격자 10종, 스레드마다 CPU 값과 같음), compute·렌더 파이프라인의 인자 이름·형식·구조체 필드를 AIR에서 읽어 줌. 새 시험 `mtlgrid` 48개 항목 실패 0(13·14·15), `mtlcompat` 됨 18 → 21. 리눅스 단위 78, spirv-val 153, 실행 69, 렌더 28 실패 0. 켬 조건 매핑 실패·충돌 증가 0, M7 회귀 실패 0(세 VM), 단위 181(MA-136)
- WI-29.010b
  - [X] MA-134의 실패 이유 가운데 고른 항목이 시험 커널에서 CPU 값과 같고, 시스템 셰이더 변환 수와 `spirv-val` 결과가 전후로 METAL-ANALYSIS에 있으며, `mtlcompat`의 MPSGraph가 중단되지 않고, 회귀 실패 0입니다 (REQ-132, NFR-019·020) — 2026-12-13: 포인터 추적, 배열·큐브·3D 텍스처와 gather, 비트·실수 함수, 셰이더 안의 상수 배열, 연결 함수를 넣어 시스템 셰이더 변환 실패 571 → 36, 변환된 2,216개 모두 `spirv-val` 통과(`traceEdges_lines` 포함). `mtlcompat` 됨 21 → 22, 중단 0. 새 시험 `mtlreach` 77개와 MPSGraph·MPS 연산 11종(`mtlgraph`) 실패 0(13·14·15). 리눅스 단위 81, spirv-val 163, 실행 91, 렌더 28 실패 0. 켬 조건 매핑 실패·충돌 증가 0, M7 회귀 실패 0(세 VM), 단위 181(MA-137)
- WI-29.011
  - [X] 원인 또는 좁힌 범위가 METAL-ANALYSIS에 있고, 고친 경우 검증 레이어에서 기준 커널이 실패 0입니다 (REQ-132) — 2026-12-13: 원인은 검증 모드의 Metal이 `-_deviceWrapper`로 드라이버의 감싼 장치를 요구하는데 우리 장치가 nil을 준 것. `MTLDebugDevice`로 감싸 주고 레이어가 묻는 속성을 채워, `MTL_DEBUG_LAYER=1`에서 기준 커널 시험 `mtlcompute` 361개와 MPSGraph·MPS 11종 실패 0(13·14·15). 셰이더 검증은 지원하지 않음을 한계로 기록. 켬 조건 매핑 실패·충돌 증가 0, M7 회귀 실패 0(세 VM), 단위 181(MA-138)
- WI-29.012
  - [X] 원인과 결정(고침 또는 알려진 한계)이 METAL-ANALYSIS에 있고, 고친 경우 HiDPI 모드를 거친 `mode-cycle 20`이 시작 모드로 돌아오며, 단위 테스트·회귀 실패 0입니다 (REQ-133) — 2026-12-13: 원인은 macOS HiDPI 설정(`DisplayResolutionEnabled`)이 켜져 있을 때 EDID 첫 상세 타이밍보다 넓은 모드를 HiDPI로만 내는 것(MA-95 정정). 드라이버를 바꾸지 않고 디스플레이 재정의 파일을 두는 `display-modes.sh on|off|status`를 pkg에 더해, HiDPI 모드를 거친 `mode-cycle 20`이 시작 모드로 돌아옴(15·14, 전에는 `error 1000`). 창 크기 자동 전환과 새 설치의 시작 해상도는 그대로. 단위 181(MA-139)
- WI-29.013
  - [X] 두 문제의 비교 결과와 결정(고침 또는 알려진 한계)이 METAL-ANALYSIS에 있고, 문서의 제약 설명이 결과와 같습니다 (REQ-133) — 2026-12-13: (기본 장치) CoreGraphics가 올라와 있지 않으면 Metal이 장치에 묻지 않고 nil을 줌. Apple 문서의 조건이며 번들이 바꿀 수 없음. (S3) 우리 장치가 없는 표준 VGA 구성(26·15)과 드라이버가 있는 26·15·14 모두 깨운 뒤 네트워크가 돌아오지 않음. 드라이버 책임이 아님. 둘 다 알려진 한계로 정하고 INSTALL 제약 설명을 결과에 맞게 고침. 드라이버·번들은 바꾸지 않음(MA-140)
- WI-29.014
  - [X] 스크립트로 기존 네 빌드 중 하나에서 덤프·비교·회귀가 한 번에 돌고, 결과가 WI-28.009·010과 같으며, 문서가 그 순서를 안내합니다 (REQ-133, NFR-022) — 2026-12-13: `tests/metal/regkit.sh`·`regkit-run.sh`·`regress-baseline.txt`와 `scripts/host/vv-new-build.sh`를 만듦. 13·14·15·26 네 빌드 모두 재변환 83/83, 회귀 20/20, 허용 앱 통과로 종료 코드 0이고 WI-28.009·010의 검사 수와 같음. 26의 예전 번들에서는 차이를 알리고 종료 코드 1. 절차는 DEBUGGING §4.1(MA-141)
- WI-29.015
  - [X] 문서가 WI-29.004·006·009~013 결과와 같고, 공개본 깨진 링크 0입니다 (REQ-130~133) — 2026-12-13: README·INSTALL·METAL·README-INSTALL(한·영)의 지원 빌드(26은 합성 불가와 이유), 알려진 제약, 되는 기능(METAL §1), 합성 안내(METAL §8)를 WI-29.004~014 결과에 맞춤. 지원 빌드 절 제목에서 버전을 빼 앵커를 고정함. 설정 패널 설명의 "잠자기"를 "디스플레이 잠자기"로 바로잡음(MA-140)
- WI-29.016
  - [X] 전체 회귀 실패 0, 허용 빌드마다 켬 조건에서 패닉·WindowServer 충돌·부트 로고 결함·명령 버퍼 미제출이 없고, 성능이 v0.14.0보다 나빠지지 않았으며, 끝 상태가 각 VM의 M7과 같습니다 (AC-19·21·22, REQ-130·131, NFR-025·026) — 2026-12-14: 커밋 `00450af`의 배포 묶음을 네 VM에 설치해 회귀 20/20, 13·14·15 켬 조건에서 부트 로고 빨강·시안 0, 모드 전환 20회 실패 0, 디스플레이 잠자기 3회 정상, 새 패닉·충돌 0, 미제출 0. 15의 앱·8비트 영상 화면도 확인. v0.14.0 번들보다 모드 전환 때 GPU 평균 4.3~5.2 → 1.9~2.2 ms, 쉼·앱 성능은 같음(번들만 비교). 네 VM 모두 M7로 돌아옴(MA-143)
- WI-29.017
  - [X] 0.15.0 빌드로 회귀가 통과하고, 개발·공개 저장소에 `main`과 `v0.15.0`이 있으며, 공개 릴리스는 노트만입니다 (REQ-124) — 2026-12-14: kext·보조 kext `Info.plist` 0.15.0(번들·설정 패널·패키지·배포 묶음이 따름). README·SECURITY·METAL(한·영) 버전과 P29 단계. 단위 181, 변환기(단위 81·spirv-val 163·커널 91·렌더 28), 네 VM에 0.15.0 설치 뒤 회귀 20/20 실패 0. 26의 종료 멈춤은 `AppleSMC` 쪽임을 확인하고 알려진 제약으로 적음(MA-144). `main` 병합과 `v0.15.0` 태그, 공개 저장소 공개본·태그·노트만 있는 GitHub 릴리스(사용자 "전부 진행")
  - 공개 기록(2026-12-14): 공개 저장소 `main`에 공개본 커밋 `a40a56f`(154개 파일, 개인정보 검사·깨진 링크 0, 바이너리 없음)과 주석 태그 `v0.15.0`. GitHub 릴리스 `OSX-VirtioMETAL 0.15.0`을 노트만으로 발행(한/영, 바이너리 없음, Latest, 노트의 링크 모두 열림). `v0.11.0`~`v0.14.0` 태그와 릴리스는 그대로

### P30. 앱 Metal 기능 확대, 종료 멈춤, GPU 작업 지연, 설치·유지보수

v0.15.0 뒤에 남은 일을 네 갈래로 다룹니다(2026-12-14 사용자 선택: "앱 Metal 기능 확대", "종료·재시작 멈춤 해결", "GPU 작업 지연 줄이기", "설치·배포·유지보수 정리", REQUIREMENT v4.25). 가끔 나는 종료·재시작 멈춤(`AppleSMC`)을 VM 구성별로 비교해 대응을 정하고(Q-35), QEMU 11에서 GPU 완료가 빨라지는지 비교하며(Q-36) 게스트 쪽 대기도 줄입니다. 허용한 앱에는 BC 압축 텍스처·큐브 배열·MSAA·가림 질의·argument buffer를 더합니다(Q-37). 제거·설정 패널과 새 macOS 빌드(Q-38)를 점검하고 바이너리 배포를 다시 검토한(Q-39) 뒤 `v0.16.0`으로 마무리합니다(**v0.16.0**). 세부는 phases/PHASE-PLAN-30.md에 있습니다.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-30.001 | 종료·재시작 멈춤 재현 도구와 기준 빈도 | 1 |
| [X]    | WI-30.002 | 구성별 비교와 멈춤 대응(Q-35) | 1.5 |
| [-]    | WI-30.003 | ~~QEMU 11 시험 실행과 완료 지연 측정(Q-36)~~ (취소) | 1.5 |
| [X]    | WI-30.004 | 완료 지연 줄이기 | 2 |
| [X]    | WI-30.005 | 앱 기능 기준 시험과 설계(Q-37) | 1 |
| [X]    | WI-30.006 | 압축 텍스처·큐브 배열·texture buffer·깊이 clamp·선 채우기 | 2.5 |
| [X]    | WI-30.007 | MSAA 렌더와 resolve | 2 |
| [X]    | WI-30.008 | 가림 질의와 병렬 렌더 인코더 | 1.5 |
| [X]    | WI-30.009 | 변환기: argument buffer | 2.5 |
| [X]    | WI-30.010 | 번들: argument encoder와 자원 사용 | 2.5 |
| [X]    | WI-30.011 | 제거와 설정 패널 점검 | 1 |
| [X]    | WI-30.012 | 새 macOS 빌드 추가(Q-38) | 1.5 |
| [X]    | WI-30.013 | 바이너리 배포 다시 검토(Q-39) | 0.5 |
| [X]    | WI-30.014 | 문서 갱신 | 1 |
| [X]    | WI-30.015 | 통합 재시험 | 2 |
| [X]    | WI-30.016 | 릴리스: 0.16.0, `main` 병합, `v0.16.0`, 공개 저장소 | 0.5 |

- WI-30.001
  - [X] 스크립트 하나로 횟수·멈춤 수·스택 요약이 나오고, 26·14의 기준 빈도와 드라이버 없는 구성의 빈도가 METAL-ANALYSIS에 있습니다 (REQ-134, NFR-008) — 2026-12-14
- WI-30.002
  - [X] 구성마다 재시작 횟수와 멈춤 수가 있고, 대응(구성 변경 안내 또는 알려진 제약 유지)이 Q-35 결정으로 정해졌으며 INSTALL에 반영됐습니다 (REQ-134) — 2026-12-15
- WI-30.003
  - [-] ~~두 버전의 완료 지연·매핑 해제·회귀 결과가 METAL-ANALYSIS에 있고, 호스트 QEMU를 올릴지 Q-36으로 결정됐습니다 (REQ-135, R-30)~~ — 2026-12-15 취소(사용자 결정 Q-36 C: QEMU 11과 backports 패키지는 쓰지 않고 virt-manager가 쓰는 배포판 QEMU를 기본으로 함)
- WI-30.004
  - [X] 단일 dispatch 왕복의 전후 값이 네 빌드에 있고, 13·14에서 v0.15.0보다 줄었으며, 쉴 때 kernel_task CPU가 v0.15.0보다 0.5%p 넘게 늘지 않고 회귀 실패 0입니다 (REQ-135, NFR-004, NFR-026) — 2026-12-15
- WI-30.005
  - [X] 기능마다 범위·시험·필요한 Vulkan 기능이 METAL-DESIGN에 있고, argument buffer 방식이 Q-37로 결정됐습니다 (REQ-136, NFR-020) — 2026-12-15
- WI-30.006
  - [X] 형식·종류마다 새 시험이 기준 값과 같고, `mtlcompat`의 BC·큐브 배열·texture buffer가 됨으로 바뀌며, 변환기 시험과 네 빌드 회귀 실패 0입니다 (REQ-136, NFR-019) — 2026-12-15
- WI-30.007
  - [X] 4x 렌더와 resolve 결과가 기준 그림과 같고, `mtlcompat`의 MSAA가 됨으로 바뀌며, 회귀 실패 0입니다 (REQ-136, NFR-019) — 2026-12-15
- WI-30.008
  - [X] 가림 결과가 기대 값과 같고, 여러 스레드로 기록한 그림이 한 인코더로 그린 그림과 같으며, 회귀 실패 0입니다 (REQ-136) — 2026-12-15
- WI-30.009
  - [X] 시험 셰이더가 변환·`spirv-val`을 통과하고 RADV 실행 결과가 기준과 같으며, 범위 밖 입력은 오류로 끝나고 변환기 시험 실패 0입니다 (REQ-136, NFR-019, NFR-020) — 2026-12-15
- WI-30.010
  - [X] 버퍼·텍스처·샘플러를 담은 argument buffer를 쓰는 compute·렌더 결과가 기준과 같고, `mtlcompat`의 argument buffer가 됨으로 바뀌며, 네 빌드 회귀 실패 0입니다 (REQ-136) — 2026-12-15
- WI-30.011
  - [X] 네 빌드에서 제거 뒤 남는 파일이 문서와 같고 정상 부팅하며, 설정 패널 캡처에 깨진 곳이 없습니다 (REQ-137, NFR-010) — 2026-12-15
- WI-30.012
  - [X] 고른 빌드의 점검 결과가 METAL-ANALYSIS에 있고, 통과한 빌드는 지원 목록에 들어갔습니다. 새 빌드가 없거나 고르지 않았으면 그 사실을 적고 끝냅니다 (REQ-137, NFR-022) — 2026-12-15. 15.8.4 `24H326`·26.7.4 `25G429` 추가, 합성 허용은 `24H326`만
- WI-30.013
  - [X] 갱신한 판단 자료가 있고, 사용자 결정(Q-39)이 날짜와 함께 기록돼 있습니다 (REQ-124, REQ-137, R-15, R-21) — 2026-12-15. A(소스만 유지), WI-30.013
- WI-30.014
  - [X] 문서의 지원 기능·제약이 시험 결과와 같고, 공개본 깨진 링크 0입니다 (REQ-128) — 2026-12-15
- WI-30.015
  - [X] 전체 회귀 실패 0, 허용 빌드마다 켬 조건에서 패닉·WindowServer 충돌·부트 로고 결함·명령 버퍼 미제출이 없고, 성능이 v0.15.0보다 나빠지지 않았으며, 끝 상태가 각 VM의 M7과 같습니다 (AC-19, AC-21, AC-22, NFR-025, NFR-026) — 2026-12-15. MA-152
- WI-30.016
  - [X] 0.16.0 빌드로 회귀가 통과하고, 개발·공개 저장소에 `main`과 `v0.16.0`이 있으며, 공개 릴리스가 Q-39 결정과 같습니다 (REQ-124) — 2026-12-15: kext·보조 kext `Info.plist` 0.16.0(번들·설정 패널·패키지·배포 묶음이 따름). README·SECURITY(한·영) 버전과 P30 단계. 단위 184, 변환기 커널 91·렌더 28, 여섯 빌드에 0.16.0 설치 뒤 회귀 실패 0. `main` 병합과 `v0.16.0` 태그, 공개 저장소 공개본·태그·노트만 있는 GitHub 릴리스(사용자 "전부 진행")
  - 공개 기록(2026-12-15): 공개 저장소 `main`에 공개본 커밋 `26d39d4`(108개 파일 변경, 개인정보 검사·깨진 링크 0, 바이너리 없음)과 주석 태그 `v0.16.0`. GitHub 릴리스 `OSX-VirtioMETAL 0.16.0`을 노트만으로 발행(한/영, 바이너리 없음, Latest)

### P31. 26 WindowServer 합성 허용

macOS 26(26.7.3·26.7.4)에서 WindowServer 합성을 켜면 macOS의 소프트웨어 합성 코드 안에서 WindowServer가 충돌합니다(MA-142·151). 재현 빈도를 재고, 15와 26의 합성 경로 차이를 관찰로 좁힌 뒤, 드라이버 쪽에서 피할 길을 실험합니다. 결과로 26을 합성 허용 빌드에 더할지 정합니다(Q-40). Apple 코드는 고치거나 디컴파일하지 않습니다(NFR-020). 세부는 phases/PHASE-PLAN-31.md에 있습니다.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-31.001 | 재현 도구와 기준 빈도 | 1.5 |
| [X]    | WI-31.001b | opencore-setup.sh가 시험용 VM의 SIP 0x203을 낮추지 않게 | 0.5 |
| [X]    | WI-31.002 | 15·26 합성 경로 비교 | 2 |
| [X]    | WI-31.003 | 드라이버 쪽 대응 실험 | 2.5 |
| [X]    | WI-31.004 | 26 허용 결정과 반영(Q-40) | 1 |
| [X]    | WI-31.005 | 통합 재시험과 문서 | 1.5 |
| [X]    | WI-31.006 | 릴리스 0.16.1 | 0.5 |

- WI-31.001
  - [X] `wslayers` 항목별·전체 실행과 로그인·모드 전환을 정해진 횟수만큼 돌려 충돌을 "N번 중 M번"으로 세는 도구가 있고, 26.7.4(켬)·26.7.4(끔)·15.8.4(켬)의 기준 빈도와 충돌 보고서의 호출 위치 요약이 METAL-ANALYSIS에 있습니다 (REQ-138, NFR-020, NFR-022, NFR-025) — 2026-12-16. MA-153: 26.7.4 켬 74단계 중 1·286단계 중 1(둘 다 로그인 뒤 첫 창. 해석은 MA-155에서 정정), 26.7.4 끔·15.8.4 켬 각 74단계 중 0
- WI-31.001b
  - [X] `opencore-setup.sh`가 config의 `csr-active-config`가 0x203이면 그대로 두고, 0x201·다른 값·없음이면 0x201로 둡니다. `-snapshot` 15.8.4에서 네 경우를 확인했습니다 (REQ-138, NFR-022) — 2026-12-16. MA-154: 0x203→0x203, 0x201·0x000·없음→0x201
- WI-31.002
  - [X] 같은 장면에서 15와 26이 쓰는 합성 경로(Metal 합성·소프트웨어 합성의 갈림, 중간 표면, 번들 호출 기록, WindowServer 로그)를 관찰한 차이와 충돌 조건 후보가 METAL-ANALYSIS에 있고, 확인한 것과 확인하지 못한 것이 나뉘어 있습니다 (NFR-020) (REQ-138, NFR-020, NFR-022, NFR-025) — 2026-12-16. MA-160: 15·26 모두 Metal 합성기, 15만 `Unsupported sw composite destination` 거절(부팅마다 2천~21만 줄), 26은 거절 없이 임시 표면 단언. 계기는 로그인 때 메뉴 막대 요소(MA-158·159). 번들 호출 기록 나란히 비교는 미확인
  - 진행 2026-12-16: MA-155(계기는 부팅 직후 loginwindow 잠금 화면의 시간 초과·전환 창, 퍼지 상태 응답 수정은 효과 없음). MA-156: 잠금 화면 없이도 지연 로그인 항목(메뉴 막대 항목) 뒤 0.6초에 충돌(3번 중 3번), 15.8.4는 같은 잠금 조건(`autoLoginUserScreenLocked`)에서 3번 중 0번. 메뉴 막대 프로세스를 나중에 다시 띄우면 10번 중 0번. MA-157: 부팅 창이 지난 뒤 CPU 4개 모두에 부하를 걸어도 59분 유휴·재시작·창 열기 21번 중 0번(부하 가설 제외). MA-158: 로그인을 부팅 5분 뒤로 늦추면 로그인 화면 300초는 3번 중 0번, 로그인 7~8초 뒤 3번 중 3번 충돌. 조건은 부팅 뒤 시간이 아니라 로그인 세션 시작. MA-159: 메뉴 막대 에이전트 7개를 끄면 4번 중 0번, 일부만 끄면 대부분 충돌(특정 프로세스 하나가 아니라 메뉴 막대 요소의 양). 동영상 배경화면은 필요조건이 아님. 15.8.4는 기본 배경화면이라 15·26 비교에 배경화면 조건 차이가 남음. 남은 것: 15.8.4를 동영상 배경화면으로 맞춘 비교
- WI-31.003
  - [X] WI-31.002의 후보마다 디버그 번들에서 응답·표면 처리를 바꾼 실험의 충돌 빈도가 기준과 함께 있고, 충돌을 없애는 변경이 있으면 release 번들에 넣었으며 회귀 실패 0입니다. 없으면 그 사실과 시험 범위를 적었습니다 (REQ-138, NFR-020, NFR-022, NFR-025) — 2026-12-16. MA-161: 충돌 직전 번들 호출은 메뉴 막대 표면 그리기 → `commit` → `waitUntilScheduled`. E1(즉시 Scheduled) 2번 중 2번 충돌, 퍼지·별칭 수정(MA-155)도 효과 없음. 드라이버 쪽 완화 없음(사용자 결정), release 번들 변경 없음. 추가 MA-162: 게스트 CPU를 Cascade Lake(AVX-512)로 바꿔도 3번 중 3번 충돌
- WI-31.004
  - [X] Q-40이 날짜와 함께 결정돼 있고, 허용하면 켬 조건 시험(부트 로고, 로그인, 모드 전환 20회, 잠자기 3회, `wslayers` 전체 반복)을 통과한 26 빌드가 목록 네 곳에 들어갔으며, 허용하지 않으면 INSTALL·METAL의 제약 설명이 결과와 같습니다 (REQ-138, NFR-020, NFR-022, NFR-025) — 2026-12-16. Q-40 C(사용자 결정, REQUIREMENT v4.32): 26은 허용하지 않음. INSTALL·METAL(ko/en)의 제약 설명을 MA-158·161 결과로 고침. 허용 목록 네 곳은 바꾸지 않음
- WI-31.005
  - [X] 지원 빌드 전체 회귀 실패 0, 합성 허용 빌드마다 켬 조건에서 패닉·WindowServer 충돌·명령 버퍼 미제출이 없고, README·METAL·INSTALL(한·영)이 결과와 같습니다 (REQ-138, NFR-020, NFR-022, NFR-025) — 2026-12-16. MA-163: 다섯 빌드(13·14·15.8.3·15.8.4·26.7.4) 회귀 실패 0, 켬 조건 네 빌드에서 패닉·WindowServer 충돌·부트 로고 결함·미제출 0, 공개본 깨진 링크 0. 26.7.3은 이미지가 26.7.4로 병합돼 재시험하지 않음. README의 P31 행은 WI-31.006에서 더함
- WI-31.006
  - [X] 0.16.1 빌드로 회귀가 통과하고, 개발·공개 저장소에 `main`과 `v0.16.1`이 있으며, 공개 릴리스가 Q-39 결정과 같습니다 (REQ-138, NFR-020, NFR-022, NFR-025) — 2026-12-16. MA-164
  - 진행 2026-12-16: 버전 0.16.1(kext·보조 kext Info.plist), README(ko/en) P31 행·상태 줄. MA-164: 단위 184·변환기 91/28 실패 0, 다섯 빌드 회귀 실패 0, 켬 조건 네 빌드 정상. 26.7.4 설치기 preboot 오류(3번 중 2번)를 INSTALL 알려진 제약에 더함. 남은 것: `main` 병합, `v0.16.1` 태그, 공개 저장소, 노트만 있는 릴리스(사용자 확인 뒤)
  - 공개 기록(2026-12-16): 공개 저장소 `main`에 공개본 커밋 `71b7a1d`(18개 파일 변경, 개인정보 검사·깨진 링크 0, 바이너리 없음)과 주석 태그 `v0.16.1`. GitHub 릴리스 `OSX-VirtioMETAL 0.16.1`을 노트만으로 발행(한/영, 바이너리 없음, Latest). 개발 저장소 `main`은 `bdde17f`까지 fast-forward, 태그 `v0.16.1`

### P32. 앱 Metal 기능 추가

허용한 앱에서 아직 거절되는 기능을 더합니다. `mtlcompat`의 남은 거절(간접 명령 버퍼, 카운터, `Depth24Unorm_Stencil8`)과 METAL.md의 "없는 기능"(함수 테이블, ASTC, 3D BC, 뷰포트 여러 개, 층마다 그리기, 테셀레이션 등) 가운데, 먼저 쓰임을 조사해 범위를 정합니다(Q-41). 장치(Venus·호스트 GPU)가 지원하는 범위만 지원한다고 답합니다. 세부는 phases/PHASE-PLAN-32.md에 있습니다.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-32.001 | 쓰임 조사와 범위 결정(Q-41) | 1 |
| [X]    | WI-32.002 | 카운터(타임스탬프 샘플) | 1.5 |
| [X]    | WI-32.003 | 간접 명령 버퍼 | 3 |
| [X]    | WI-32.004 | 함수 테이블과 연결 함수 확장 | 2 |
| [X]    | WI-32.005 | 텍스처 형식(ASTC, 3D BC, Depth24Unorm_Stencil8) | 2 |
| [X]    | WI-32.006 | 렌더 확장(뷰포트 여러 개, 층마다 그리기, 테셀레이션) | 2.5 |
| [X]    | WI-32.007 | 문서 갱신 | 1 |
| [X]    | WI-32.008 | 통합 재시험 | 1.5 |
| [X]    | WI-32.009 | 릴리스 0.16.2 | 0.5 |

- WI-32.001
  - [X] 시스템 프레임워크·시험 앱·공개 예제가 쓰는 기능의 목록과 게스트 장치의 Vulkan 기능 값이 METAL-ANALYSIS에 있고, 기능마다 넣을지·시험·필요한 Vulkan 기능이 METAL-DESIGN에 있으며, Q-41이 결정돼 있습니다 (NFR-020) (REQ-139, NFR-019, NFR-020, NFR-026) — 2026-12-16. MA-165(장치 기능 값, 시스템 프레임워크는 지원 여부 질의만), METAL-DESIGN §10.8, Q-41 B(사용자 결정, 전부 넣기, ASTC·D24S8은 대체 구현)
- WI-32.002
  - [X] 카운터 집합 조회와 타임스탬프 샘플 버퍼가 동작하고 값이 단조 증가하며 CPU 시간과 대응하고, `mtlcompat`에서 카운터가 됨으로 바뀌고 회귀 실패 0입니다 (REQ-139, NFR-019, NFR-020, NFR-026) — 2026-12-16. MA-166: `mtlfeature` 293(카운터 16) 실패 0, `mtlcompat` counter-sets 됨(거절 3 → 2), 15.8.3·15.8.4 회귀 기준과 같음·켬 조건 정상
- WI-32.003
  - [X] compute·렌더 간접 명령 버퍼를 CPU에서 채워 실행한 결과가 기준값과 같고, GPU에서 채우는 경우는 범위를 정해 시험했으며, `mtlcompat`에서 됨으로 바뀌고 변환기·회귀 실패 0입니다 (REQ-139, NFR-019, NFR-020, NFR-026) — 2026-12-16. MA-167: CPU로 채운 렌더·compute ICB = 직접 호출, GPU가 정하는 실행 범위·셰이더에서 채우기는 명령 버퍼 오류로 거절(장치에 device_generated_commands 없음), `mtlfeature` 307 실패 0, `mtlcompat` 거절 1, 변환기·15.8.3·15.8.4 회귀 실패 0
- WI-32.004
  - [X] visible function table로 함수를 골라 부르는 compute 셰이더의 결과가 기준값과 같고 변환기 시험과 회귀 실패 0입니다. Q-41에서 빼기로 했으면 취소로 표시합니다 (REQ-139, NFR-019, NFR-020, NFR-026) — 2026-12-16. MA-168: 변환기가 테이블 호출을 함수 번호 분기로 바꾸고 번들이 핸들·테이블·묶기를 제공, `mtlfeature` 314 실패 0, 변환기·15.8.3·15.8.4 회귀 실패 0. 렌더 단계 테이블·argument buffer의 테이블은 범위 밖
- WI-32.005
  - [X] 장치가 지원하는 형식마다 만들기·올리기·표본·복사 시험이 기준값과 같고, 지원하지 않는 형식은 지금처럼 지원하지 않는다고 답하며, 그 판정 근거(Vulkan 형식 기능 값)가 METAL-ANALYSIS에 있습니다 (REQ-139, NFR-019, NFR-020, NFR-026) — 2026-12-16. MA-169: 3D BC(장치 지원), D24S8(D32S8 대체, 깊이 면 복사만 거절), ASTC LDR(사양대로 해독해 RGBA8로, HDR·3D·되돌리기 거절). 단위 191·`mtlfeature` 356 실패 0, `mtlcompat` 거절 0, 15.8.3·15.8.4 회귀 기준과 같음
- WI-32.006
  - [X] Q-41이 고른 항목마다 렌더 결과가 기준 그림과 같고 변환기·회귀 실패 0입니다. 고르지 않은 항목은 취소로 표시합니다 (REQ-139, NFR-019, NFR-020, NFR-026) — 2026-12-16. MA-170·171: 뷰포트 최대 16개, 층마다 그리기, 테셀레이션(버퍼·stage_in 제어점, 패치 속성, 색인 패치, 간접, 간접 명령 버퍼의 패치 명령). `mtlfeature` 387 실패 0, 변환기 91·28 실패 0, 15.8.3·15.8.4 회귀 기준과 같음·켬 조건 정상. 감는 방향은 실제 Metal과 비교하지 못함, 패치 색인 버퍼·색인 패치의 간접 그리기는 거절
- WI-32.007
  - [X] METAL·METAL-DESIGN·README(한·영)의 지원 기능·제약이 시험 결과와 같고 공개본 깨진 링크 0입니다 (REQ-139, NFR-019, NFR-020, NFR-026) — 2026-12-16. METAL §1(간접 명령 버퍼·카운터 행 추가, 함수 테이블·ASTC·3D BC·D24S8·뷰포트·층·테셀레이션)·§4(없는 기능에서 P32 항목을 빼고 기능별 제약 행 5개 추가), METAL-DESIGN §5.12·§10.8 결과, README P32 행·문서 표. `export-public.py` 555개 파일, 깨진 링크 0
- WI-32.008
  - [X] 지원 빌드 전체 회귀와 새 기능 시험 실패 0, 합성 허용 빌드의 켬 조건에서 패닉·충돌·미제출이 없고, 성능이 v0.16.1보다 나빠지지 않았습니다 (REQ-139, NFR-019, NFR-020, NFR-026) — 2026-12-16. MA-172: 다섯 빌드(13·14·15.8.3·15.8.4·26.7.4) 회귀 기준과 같음·`mtlfeature` 387 실패 0, 켬 조건 네 빌드에서 패닉·WindowServer 충돌·부트 로고 결함·미제출 0, 15.8.3 성능(쉼 CPU, 모드 전환 GPU, 도구 시간)이 v0.16.1 번들과 같음. METAL의 확인한 환경을 0.16.2로
- WI-32.009
  - [X] 0.16.2 빌드로 회귀가 통과하고, 개발·공개 저장소에 `main`과 `v0.16.2`이 있으며, 공개 릴리스가 Q-39 결정과 같습니다 (REQ-139, NFR-019, NFR-020, NFR-026) — 2026-12-17. 버전 0.16.2, 다섯 빌드 재시험 실패 0(MA-173), 사용자 확인(2026-12-17) 뒤 공개 단계 진행
  - 공개 기록(2026-12-17): 개발 저장소 `main`은 `f85da69`까지 fast-forward, 주석 태그 `v0.16.2`. 공개 저장소 `main`에 공개본 커밋 `b20a6d5`(74개 파일 변경, 555개 파일, 개인정보 검사·깨진 링크 0, 새 바이너리는 변환기 시험용 `.bc` 4개뿐)와 주석 태그 `v0.16.2`. GitHub 릴리스 `OSX-VirtioMETAL 0.16.2`를 노트만으로 발행(한/영, 바이너리 없음, Latest)

### P33. 투명 효과(Dock 흐림, 메뉴 막대) 재검토

M9 판정(METAL-DESIGN §10.6)은 화면 출력 경로(디스플레이 파이프)를 NFR-020 안에서 구현할 근거가 없어 투명 효과를 알려진 한계로 두었습니다. 이 Phase는 P31에서 얻은 합성 경로 관찰과 macOS 26 SDK·공개 자료에서 새 근거를 찾아 다시 판정합니다(Q-42). 근거가 있을 때만 프로토타입을 만들고, 없으면 한계를 확정하고 끝냅니다. 바이너리 분석(디스어셈블·디컴파일)이 필요하다고 판정되면 이 저장소에서는 하지 않습니다. 라이선스 변경이 필요하므로 별도 프로젝트 OSX-VirtioMETAL2로 구성합니다(2026-12-15 사용자 지시). 세부는 phases/PHASE-PLAN-33.md에 있습니다.

| Status | ID        | Description                                         | Man-day |
| ------ | --------- | --------------------------------------------------- | ------- |
| [X]    | WI-33.001 | 새 근거 조사 | 2 |
| [X]    | WI-33.002 | 구현 가능성 판정(Q-42) | 1 |
| [-]    | WI-33.003 | ~~프로토타입(근거가 있을 때만)~~ (취소) | 4 |
| [X]    | WI-33.004 | 재시험과 문서 | 1.5 |
| [-]    | WI-33.005 | ~~릴리스 0.30.0~~ (취소) | 0.5 |

- WI-33.001
  - [X] macOS 13~26 SDK 헤더·공개 심볼·런타임 메타데이터·로그에서 디스플레이 파이프와 백드롭(흐림) 합성에 관한 새 사실이 확인 방법과 함께 METAL-ANALYSIS에 있고, M9 때와 달라진 점이 정리돼 있습니다 (NFR-020) (REQ-140, NFR-020, NFR-025) — 2026-12-17. MA-174: SDK 15.4·26.2(13·14 SDK는 없어 15 이후만) 그래픽 헤더 같음, 비공개 stub에 사용자 공간 `IOAccelDisplayPipe*` 30개, Intel·Paravirt Info.plist의 `IOAccelDisplayPipeCapabilities`, 흐림 관련 심볼·`CABackdropLayer` 속성. 능력 속성을 붙인 15.8.3 켬 조건 실험에서 CoreDisplay의 "디스플레이 파이프 없음"이 그대로. 권장안 적용(사용자 위임 2026-12-16)
- WI-33.002
  - [X] 구현 후보마다 근거·모르는 값·공수·NFR-020 적합성이 METAL-DESIGN §10에 있고 Q-42가 날짜와 함께 결정돼 있습니다 (REQ-140, NFR-020, NFR-025) — 2026-12-17. METAL-DESIGN §10.9(H1~H7), Q-42 확정(REQUIREMENT v4.34): 알려진 한계로 확정, 바이너리 분석은 OSX-VirtioMETAL2 후보. 권장안 적용(사용자 위임 2026-12-16)
- WI-33.003
  - [-] ~~디버그 번들에서 Dock 흐림 또는 메뉴 막대 투명이 기준 그림과 비교해 나타나는지가 기록돼 있고, 켬 조건 회귀 실패 0입니다. Q-42가 한계 확정이면 취소로 표시합니다 (REQ-140, NFR-020, NFR-025)~~ — **취소(Q-42 한계 확정, 2026-12-17)**
- WI-33.004
  - [X] 결과(동작 또는 한계 확정)가 METAL·README·INSTALL(한·영)과 같고, 지원 빌드 전체 회귀 실패 0입니다 (REQ-140, NFR-020, NFR-025) — 2026-12-17. MA-175: 다섯 빌드 회귀 기준과 같음, 켬 조건 네 빌드 정상. METAL·README(한·영)에 한계 확정 반영(INSTALL은 끔 상태 설명이라 그대로). 권장안 적용(사용자 위임 2026-12-16)
- WI-33.005
  - [-] ~~0.30.0 빌드로 회귀가 통과하고, 개발·공개 저장소에 `main`과 `v0.30.0`이 있으며, 공개 릴리스가 Q-39 결정과 같습니다. P33에 코드 변경이 없으면 문서만 반영하고 릴리스는 Q-42 결과에 따라 건너뜁니다 (REQ-140, NFR-020, NFR-025)~~ — 2026-12-17 취소(사용자 결정). P33의 코드 변경은 boot-arg로만 켜지는 관찰용 시험 비트뿐이라 사용자에게 달라지는 점이 없음. 결과(투명 효과는 알려진 한계)는 0.16.2 공개 문서와 릴리스 노트에 이미 반영됨

### 버전 규칙 (2026-12-15 사용자 지시)

P31·P32는 0.16.x의 패치 번호로 냅니다(P31 → 0.16.1, P32 → 0.16.2, 그 뒤 수정은 0.16.3…). P33(투명 효과)은 0.30.0부터 시작하고 그 뒤 0.30.1…로 올립니다.

### 향후 방향 (TODO, 지금 계획 범위 아님)

사용자 지시(2026-12-15): 아래는 지금 진행하는 Phase가 아니라 앞으로의 방향입니다. 시작할 때 Phase로 만듭니다.

- [ ] **새 macOS 빌드 유지보수**: 26.7.5 이후와 macOS 27이 나오면 Q-38 절차(사본 업데이트, `vv-new-build.sh`, 켬 조건 시험)로 점검해 지원·합성 허용 목록에 더합니다. 바이너리 배포는 R-15의 전문가 확인 뒤 다시 봅니다(Q-39).
- [ ] **QEMU 11 이상 지원**: 지금은 배포판 QEMU(10.0.13)만 씁니다(Q-36 C). virt-manager가 쓰는 배포판 패키지가 11 이상이 되면 Q-36을 다시 열어 완료 지연·매핑 해제·회귀를 비교합니다. backports 패키지는 쓰지 않습니다.

## 5. 요구사항 추적

`W`(이번 범위 제외)인 요구사항은 WI가 없습니다.

| 요구사항 | 우선 | WI                              |
| -------- | ---- | ------------------------------- |
| REQ-001  | M    | WI-2.005, WI-2.006              |
| REQ-002  | M    | WI-2.006                        |
| REQ-003  | M    | WI-1.001                        |
| REQ-004  | M    | WI-2.008                        |
| REQ-005  | M    | WI-2.008                        |
| REQ-006  | M    | WI-0.001                        |
| REQ-007  | S    | WI-2.010                        |
| REQ-010  | M    | WI-1.002                        |
| REQ-011  | M    | WI-1.003                        |
| REQ-012  | M    | WI-1.003                        |
| REQ-013  | M    | WI-1.004                        |
| REQ-014  | M    | WI-1.005                        |
| REQ-015  | S    | WI-1.005                        |
| REQ-016  | C    | WI-4.005                        |
| REQ-017  | S    | WI-1.006                        |
| REQ-018  | S    | WI-1.006                        |
| REQ-020  | M    | WI-1.007, WI-2.002              |
| REQ-021  | M    | WI-2.004                        |
| REQ-022  | M    | WI-2.004                        |
| REQ-023  | M    | WI-2.001                        |
| REQ-024  | M    | WI-2.001                        |
| REQ-025  | S    | WI-3.003                        |
| REQ-026  | S    | WI-3.005                        |
| REQ-027  | M    | WI-1.003                        |
| REQ-030  | M    | WI-2.003                        |
| REQ-031  | M    | WI-2.005                        |
| REQ-032  | M    | WI-2.007                        |
| REQ-033  | S    | WI-4.004                        |
| REQ-034  | M    | WI-3.002                        |
| REQ-035  | S    | WI-2.009, WI-26.002, WI-27.006, WI-28.001 |
| REQ-036  | M    | WI-2.003, WI-3.001              |
| REQ-040  | M    | WI-3.001                        |
| REQ-041  | S    | WI-3.004                        |
| REQ-042  | M    | WI-3.002                        |
| REQ-043  | C    | WI-6.001                        |
| REQ-044  | S    | WI-3.006                        |
| REQ-045  | S    | WI-3.007                        |
| REQ-046  | C    | WI-6.002                        |
| REQ-050  | S    | WI-4.001                        |
| REQ-051  | M    | WI-2.005, WI-4.001              |
| REQ-052  | M    | WI-2.005                        |
| REQ-053  | M    | WI-4.002                        |
| REQ-054  | W    | (제외) 최소 처리만 WI-4.003     |
| REQ-060  | M    | WI-3.008                        |
| REQ-061  | M    | WI-3.008                        |
| REQ-062  | S    | WI-3.008                        |
| REQ-063  | S    | WI-1.003, WI-3.009              |
| REQ-064  | M    | WI-0.005                        |
| REQ-070  | M    | WI-0.002, WI-5.009              |
| REQ-071  | M    | WI-0.003                        |
| REQ-072  | M    | WI-0.003, WI-2.008              |
| REQ-073  | W    | (제외)                          |
| REQ-074  | C    | WI-5.008                        |
| REQ-075  | M    | WI-0.007                        |
| REQ-080  | M    | WI-7.004                        |
| REQ-081  | M    | WI-7.004                        |
| REQ-082  | M    | WI-7.002, WI-7.005              |
| REQ-083  | M    | WI-7.003, WI-7.006              |
| REQ-084  | M    | WI-7.005                        |
| REQ-085  | M    | WI-7.007                        |
| REQ-086  | M    | WI-7.006, WI-7.008              |
| REQ-087  | S    | WI-8.001, WI-8.002, WI-8.003    |
| REQ-088  | S    | WI-7.008                        |
| REQ-090  | M    | WI-10.001 |
| REQ-091  | M    | WI-9.002, WI-10.001 |
| REQ-092  | M    | WI-9.004, WI-10.002, WI-11.002c, WI-11.002d |
| REQ-093  | M    | WI-11.002 |
| REQ-094  | M    | WI-9.003, WI-11.002 |
| REQ-095  | M    | WI-11.004 |
| REQ-096  | M    | WI-11.005 |
| REQ-097  | S    | WI-11.006 |
| REQ-098  | M    | WI-9.005, WI-11.002b, WI-11.007, WI-12.002 |
| REQ-099  | M    | WI-11.007 |
| REQ-100  | M    | WI-12.001b, WI-12.003, WI-12.004, WI-12.005, WI-12.006 |
| REQ-101  | M    | WI-12.007, WI-11.007, WI-13.002b, WI-18.001 |
| REQ-102  | M    | WI-10.003, WI-13.002 |
| REQ-103  | S    | WI-11.008 |
| REQ-110  | S    | WI-14.004, WI-14.007, WI-14.008, WI-14.009, WI-15.007, WI-16.004, WI-17.004, WI-18.002, WI-19.003, WI-20.002, WI-20.004, WI-21.001, WI-21.004, WI-22.001, WI-22.004, WI-23.001, WI-23.003, WI-24.001, WI-24.002, WI-24.003, WI-26.001, WI-26.002, WI-26.011 (첫 화면 MA-74, 결함 수정은 P19~P22, 화면 출력 경로 조사는 P23, 안정성·판정은 P24) |
| REQ-111  | M    | WI-14.003, WI-14.007, WI-15.006, WI-16.004, WI-17.004, WI-18.002, WI-19.002, WI-20.003, WI-20.007, WI-21.002, WI-21.003, WI-22.001, WI-22.002, WI-26.006, WI-26.007, WI-26.008, WI-27.007, WI-27.008 |
| REQ-112  | M    | WI-14.003, WI-14.005, WI-14.007, WI-15.002, WI-15.003, WI-19.001, WI-20.001, WI-20.006, WI-21.002, WI-21.003, WI-22.001, WI-22.002, WI-22.003, WI-23.006 |
| REQ-113  | S    | WI-14.003, WI-14.007, WI-15.003 (drawable 텍스처), 화면 표시는 M9b 결정 뒤 |
| REQ-114  | W    | (제외, M7 뒤 단계) |
| REQ-115  | M    | WI-14.003, WI-14.004, WI-14.005, WI-14.005b, WI-14.006, WI-14.008, WI-23.001, WI-23.002 |
| REQ-116  | M    | WI-14.002, WI-23.002, WI-24.003, WI-24.005 |
| REQ-117  | M    | WI-14.001, WI-14.004, WI-24.004 |
| REQ-118  | M    | WI-14.006 (범위 표), WI-15.004, WI-15.005, WI-16.001, WI-16.002, WI-16.003, WI-17.001, WI-17.002, WI-17.003, WI-26.006, WI-26.007, WI-26.008, WI-27.007, WI-27.008 |
| REQ-119  | S    | WI-14.003, WI-14.004, WI-14.007 |
| REQ-120  | S    | WI-14.007 (WindowServer에 필요한 것만 결정 자료에), WI-27.001, WI-27.002, WI-27.003 |
| REQ-121  | S    | WI-25.001, WI-25.002, WI-25.005, WI-25.006 |
| REQ-122  | S    | WI-25.003, WI-25.005, WI-25.006 |
| REQ-123  | S    | WI-25.004, WI-25.005 |
| REQ-124  | S    | WI-26.009, WI-26.010, WI-26.012, WI-27.012, WI-28.002, WI-28.011, WI-28.013, WI-30.013, WI-30.016 |
| REQ-125  | S    | WI-27.004 |
| REQ-126  | C    | WI-27.005 |
| REQ-127  | S    | WI-27.009, WI-27.010 |
| REQ-128  | S    | WI-28.004, WI-28.005, WI-28.006, WI-28.007, WI-28.008, WI-28.009, WI-28.010, WI-28.011, WI-30.014 |
| REQ-129  | S    | WI-28.003, WI-28.012 |
| REQ-130  | S    | WI-29.001, WI-29.002, WI-29.003, WI-29.004, WI-29.004b, WI-29.015, WI-29.016 |
| REQ-131  | S    | WI-29.005, WI-29.006, WI-29.007, WI-29.016 |
| REQ-132  | S    | WI-29.008, WI-29.009, WI-29.010, WI-29.010b, WI-29.011, WI-29.015 |
| REQ-133  | C    | WI-29.012, WI-29.013, WI-29.014, WI-29.015 |
| REQ-134  | S    | WI-30.001, WI-30.002, WI-30.015 |
| REQ-135  | S    | WI-30.003, WI-30.004, WI-30.015 |
| REQ-136  | S    | WI-30.005, WI-30.006, WI-30.007, WI-30.008, WI-30.009, WI-30.010, WI-30.015 |
| REQ-137  | C    | WI-30.011, WI-30.012, WI-30.013 |
| REQ-138  | S    | WI-31.001, WI-31.001b, WI-31.002, WI-31.003, WI-31.004, WI-31.005, WI-31.006 |
| REQ-139  | S    | WI-32.001, WI-32.002, WI-32.003, WI-32.004, WI-32.005, WI-32.006, WI-32.007, WI-32.008, WI-32.009 |
| REQ-140  | C    | WI-33.001, WI-33.002, WI-33.003, WI-33.004, WI-33.005 |
| NFR-001  |      | WI-4.003, WI-5.001              |
| NFR-002  |      | WI-5.002                        |
| NFR-003  |      | WI-5.003                        |
| NFR-004  |      | WI-4.004, WI-5.004, WI-30.004 |
| NFR-005  |      | WI-5.004                        |
| NFR-006  |      | WI-1.002, WI-2.002, WI-3.003, WI-5.005 |
| NFR-007  |      | WI-5.005                        |
| NFR-008  |      | WI-5.006, WI-28.005, WI-28.006, WI-30.001 |
| NFR-009  |      | WI-5.006                        |
| NFR-010  |      | WI-0.006, WI-30.011 |
| NFR-011  |      | WI-0.008                        |
| NFR-012  |      | WI-0.008, WI-5.009              |
| NFR-013  |      | WI-0.004                        |
| NFR-014  |      | WI-7.007                        |
| NFR-015  |      | WI-7.004, WI-7.008              |
| NFR-016  |      | WI-8.004                        |
| NFR-017  |      | WI-7.008, WI-8.004              |
| NFR-018  |      | WI-10.004, WI-13.003 |
| NFR-019  |      | WI-10.002, WI-12.007, WI-13.002, WI-16.002, WI-17.003, WI-18.001, WI-26.007, WI-26.008, WI-27.002, WI-27.003, WI-27.007, WI-27.008, WI-29.010, WI-30.006, WI-30.007, WI-30.009 |
| NFR-020  |      | WI-9.001, WI-14.005b, WI-23.002, WI-23.003, WI-29.004b, WI-30.005, WI-30.009 |
| NFR-021  |      | WI-9.005, WI-12.001, WI-12.001b |
| NFR-022  |      | WI-11.002, WI-27.009, WI-27.010, WI-28.007, WI-29.004, WI-29.014, WI-30.012 |
| NFR-023  |      | WI-13.003 |
| NFR-024  |      | WI-12.001 |
| NFR-025  |      | WI-14.001, WI-14.004, WI-16.001, WI-16.004, WI-17.004, WI-18.002, WI-19.003, WI-20.002, WI-20.004, WI-21.001, WI-21.004, WI-22.004, WI-23.001, WI-23.002, WI-23.004, WI-23.006, WI-24.001, WI-24.003, WI-24.004, WI-24.005, WI-26.001, WI-26.002, WI-26.011, WI-27.011, WI-28.010, WI-28.012, WI-29.002, WI-29.003, WI-29.004, WI-29.016, WI-30.015 |
| NFR-026  |      | WI-14.004, WI-14.007, WI-14.008, WI-26.003, WI-26.004, WI-26.005, WI-26.011, WI-26.013, WI-28.003, WI-28.012, WI-29.006, WI-29.007, WI-29.016, WI-30.004, WI-30.015 |

## 6. 계획 단계에서 발견한 기술 확인 사항

요구사항을 바꾸지는 않았습니다. 해당 WI에서 실측한 뒤 필요하면 요구사항 변경을 제안합니다.

| ID   | 내용                                                                                                                                       | 확인 WI  |
| ---- | ------------------------------------------------------------------------------------------------------------------------------------------ | -------- |
| T-01 | **해결(2026-11-24, WI-2.003)**: 프레임버퍼를 물리 연속으로 할당합니다. 2560×1600(16 MiB)도 부팅 직후 연속 할당 성공, 장치 주소 = CPU 물리 주소(IOMMU 없음). REQ-030(연속 아니어도 됨)과 충돌하지 않으므로 요구사항은 바꾸지 않습니다. 남은 위험: 실행 중 모드 전환 때 단편화로 큰 연속 할당이 실패할 수 있음 → WI-3.002에서 확인. 원래 내용: | `IOFramebuffer::getApertureRange()`는 `IODeviceMemory`(물리 주소 범위)를 돌려줍니다. 프레임버퍼가 물리적으로 연속이어야 할 가능성이 있어 REQ-030("물리 연속일 필요 없음")과 충돌할 수 있습니다 | WI-2.003 |
| T-02 | NFR-003(언로드 후 재로드)은 OC 주입만 쓰기로 한 Q-01 결정과 함께 성립하는지 확인되지 않았습니다 — **해소(2026-11-25)**: 화면 사용 중 언로드 불가 확인, NFR-003을 재부팅 교체로 변경                                                   | WI-5.003 |
| T-03 | REQ-043은 REQUIREMENT §11에서 P3과 P6 양쪽에 적혀 있습니다. 우선순위 C에 맞춰 P6(WI-6.001)에 배치했습니다                                            | —        |
| T-04 | OC 주입 kext는 부트 kernel collection에 들어가고 IOGraphicsFamily는 시스템 collection에 있어, 이 드라이버는 시스템 collection 로드 후에 로드됩니다 (WI-0.002 실측). 부트 프레임버퍼 대체·부트 화면 이어받기에 영향이 있는지 확인 필요 **2026-11-24 확정 (kext 0.0.21): IOGraphicsFamily 심볼을 쓰는 kext는 OC 주입으로 로드되지 않습니다. IOFramebuffer 하위 클래스는 보조 collection 등 다른 로드 경로가 필요** | WI-2.006, WI-2.009 |
| T-05 | AppleVirtIOPCITransport가 GPU 장치를 먼저 차지합니다. 우리 kext는 늦게 로드되어(T-04) 같은 카테고리에서 점수로 밀어낼 수 없습니다(WI-1.001 실측). 공존 방식으로 진행하고, 우리 초기화 후 외부 reset이 관찰되면 kext 분리로 바꿉니다 | WI-1.003, WI-1.006 |
| T-06 | 640×480 창으로 부팅하면 그 크기가 동적 모드로 등록되고, 창이 커진 뒤 드라이버는 목록에서 지우지만(0.9.1 로그: `mode list rebuilt (10 modes)`) WindowServer에는 남습니다. 그 모드로 바꾸면 오류 없이 무시됩니다(0.9.1·0.9.2 실측 2026-11-30). 다른 모드에는 영향이 없습니다. 고칠지는 정하지 않음 | — |
| T-07 | 장치 reset 복구 뒤 scanout resource 번호를 그대로 씁니다. 커서는 복구 횟수로 잃은 것을 알지만 scanout은 전송 오류로만 압니다. `virtio-vga-gl`의 QEMU 10.0.13은 없는 resource에 대한 TRANSFER·FLUSH에 오류를 주지 않으므로(소스 확인) 스스로 다시 만들지 않습니다. 2026-11-30 시험에서는 reset으로 창 크기가 바뀌어 모드가 다시 설정되면서 새 resource가 연결됐고, 옛 번호의 UNREF가 오류 1건을 남겼습니다. 0.9.1에도 있는 문제입니다. 0.9.5에서 수정. 2026-12-01 0.9.6(3D 켬)에서 창 크기 이벤트 없이 `scanout resource 4 lost by device reset` 뒤 바로 새 resource를 연결했고 드라이버 오류 0. 3D를 끈 reset에서는 기다리던 전송 1건이 reset으로 중단되어(`kIOReturnAborted`) 오류 1건, 이어서 새 resource 연결. 두 경우 모두 창 크기를 바꾸기 전에 화면이 정상으로 돌아옴(사용자 육안 확인) — **해결** | WI-7.004b |
| T-08 | 1280×800 창으로 부팅한 0.9.4(3D 켬)에서 macOS가 1440×900 이상의 1배 모드를 보여 주지 않아 모드가 18개가 아니라 10개였고, 원래 모드(1600×900 1배) 복원이 `error 1000`으로 실패했습니다. 640×480으로 부팅한 0.9.1에는 1배 모드가 있습니다. 2026-12-01 0.9.6에서 3D를 꺼도 1280×800으로 부팅하면 같은 10개와 같은 복원 실패가 나와 **3D와 무관함을 확인**했습니다. 원인은 조사하지 않음 | — |
| T-09 | 3D를 켠 채 장치 reset을 흉내 낸 부팅에서 호스트 QEMU(GTK)가 `Gdk-WARNING: eglMakeCurrent failed`를 많이 남겼습니다(앞부분은 남지 않아 시작 시점과 횟수를 모름). 2026-12-01 0.9.6에서 3D 켬 77734줄, 3D 끔 46069줄로 **3D와 무관하게** 납니다. 첫 오류는 부팅과 로그인 뒤에 났습니다(사용자 보고). reset 흉내(시작 30초 뒤) 시점과 맞는 것으로 추정하며, reset이 없는 0.9.7 부팅(2026-12-01, macOS 재시작 포함)에서는 0줄이므로 **장치 reset 흉내 때만** 납니다. 0.9.6의 reset 시험에서도 화면은 정상이었습니다. 2026-11-30 시험에서는 화면과 커서가 정상으로 돌아왔습니다(사용자 육안 확인) | WI-7.008 |
| T-10 | reset을 흉내 낸 부팅(3D 켬·끔 모두)에서 창 크기를 바꾸면 창이 원래 크기로 돌아간다는 사용자 보고(2026-12-01). 자동 해상도 전환(WI-6.001)이 reset 뒤에 동작하지 않는 것인지, reset이 없는 부팅에서도 같은지 확인하지 않았습니다 | WI-7.008 |
| T-11 | 매핑한 blob의 접근이 4바이트당 쓰기 약 112 ns, 읽기 약 161 ns로 느립니다(0.9.7 실측). 장치는 cached(1)를 알렸고 드라이버는 `kIOMapCopybackCache`로 매핑했으므로, 원인은 XNU가 장치 메모리를 캐시하지 않는 것입니다(WI-7.006b). 쓰기는 write-combine으로 고쳤습니다(1 MiB 29 ms → 76 µs). 읽기는 일반 코드로 1 MiB 4~44 ms로 느리고 streaming load는 190 µs이므로, 매핑한 메모리를 직접 읽는 프로그램(readback)이 느립니다 | WI-7.006b, WI-8.002 |
| T-12 | 호스트 매핑 해제(`UNMAP_BLOB`)가 한 번에 약 77 ms 걸리고, 그동안 QEMU가 화면 명령도 처리하지 않습니다(0.9.7 실측, V-06). 자주 해제하면 화면이 끊길 수 있습니다. QEMU 10.0.13 소스에서 해제 완료는 RCU 콜백을 기다리는데, 콜백이 30개보다 적으면 10 ms씩 최대 5번 쉬므로 50 ms 이상이 기본으로 걸립니다(실측과 맞음). 호스트 코드는 고치지 않으므로(§4.2) 해제 횟수를 줄이는 방법만 쓸 수 있습니다. 0.9.11 시험 중 눈에 띄는 화면 끊김은 없었습니다(사용자 육안 확인) | WI-7.006b |
| T-13 | `IOCommandGate::commandSleep`은 `THREAD_TIMED_OUT` 등을 돌려주는데 `kIOReturnTimeout`·`kIOReturnAborted`와 비교해, 기한이 지나도 알지 못하고 CPU를 쓰며 돌았습니다. **0.9.1을 포함한 모든 이전 버전에서 명령 시간 초과와 복구(REQ-024)가 동작하지 않았고, 이전 시험의 `timeouts=0`은 근거가 되지 못합니다.** 2026-12-01 `vvrender fuzz`가 멈추며 발견(끝나지 않는 fence를 기다리는 프로세스가 `kill -9`로도 끝나지 않음). 0.9.13에서 수정: 기한이 지나면 링을 직접 확인하고 한 번 더 기다린 뒤 복구하며, 10분 동안 문제가 없으면 복구 횟수를 다시 셉니다. 0.9.13 시험에서 fuzz가 12초에 끝나고 평소 동작에서 `timeouts`·`recoveries`가 0이었으나(이때부터 의미 있는 값), fence 대기 시간 초과는 `vvrender timeout`에서 정확히 500 ms에 확인. 명령 시간 초과 뒤 장치 복구는 `main`에 옮긴 0.9.2에서 확인(`vvideo_test_reset=2`, timeouts=1·recoveries=1). 이 브랜치의 슬롯 방식 코드는 2026-12-01 0.9.14 overlay에서 `vvctl reset 3`(복구 때까지 controlq를 알리지 않음)으로 확인: 3D 켬·끔 모두 timeouts=1·recoveries=1(`command-timeout`), 화면 resource 재생성, 전송 초당 62회로 계속. 3D 사용 중이던 프로그램은 매핑이 먼저 해제되고 Aborted를 받았으며(`survive` 실패 0), 복구 뒤 basic 20회 통과, 자원 모두 0. 공개한 0.9.1에는 남아 있음 | WI-7.008 |
| T-14 | 0.9.13 묶음 3(매핑한 채 `system_reset`, 재시작)에서 호스트 QEMU 창의 제목 표시줄과 메뉴 막대가 제대로 그려지지 않았습니다(2026-12-01 사용자 보고). 같은 로그에 `eglMakeCurrent failed`가 111725줄 있습니다. 게스트 화면은 정상이었습니다. QEMU의 GTK 창 그리기 문제로 보이며 T-09와 같은 원인으로 추정합니다. 장치 reset이 없었던 재시작(0.9.7)에서는 EGL 오류가 0줄이었습니다. `hold` 상태의 일반 재시작 2회도 macOS는 정상으로 재시작했고 창 장식만 깨졌습니다(사용자 보고). 0.9.2(3D 없음) 시험에서도 같은 QEMU를 켠 채 reset 시험 두 번을 하고 재시작한 뒤 깨졌습니다(EGL 오류 255105줄). 3D와 무관하며 QEMU를 다시 켤 때까지 남는 것으로 추정합니다. QEMU를 새로 켜고 reset 시험을 하지 않은 0.9.2 pkg 설치 시험(모드 전환 100회, 잠자기 1회)에서는 창 장식이 정상이었습니다(사용자 확인). 호스트 코드는 고치지 않습니다(§4.2) | — |
| T-15 | 2026-12-02 WI-8.003: 목표 8초의 compute 작업이 2.12초 만에 **성공으로** 끝났지만 확인한 값 17개 중 15개가 틀렸습니다. 호스트 커널 로그에 Venus 작업 프로세스(`virgl-1-gpu_ren`, `vkr-ring-1`)의 `ring gfx_0.0.0 timeout`과 ring reset이 있습니다. 호스트 amdgpu가 시간 제한(이 호스트는 기본값, 약 2초로 추정)을 넘은 작업을 끝내고, virglrenderer 1.1.0은 그 fence도 성공으로 알리므로(소스 확인) 게스트는 실패를 알 수 없습니다. 재시험(같은 날, 시간 맞추기를 고친 `vk_check`)에서 1.12초 작업은 결과가 맞았고, 목표 4초 작업은 2.06초에 끝나며 17개 모두 틀렸습니다. 호스트 로그에는 그 시각에 `ring gfx_0.0.0 timeout`이 정확히 1건 늘었습니다(`dmesg -T` 시각은 실제보다 약 1시간 46분 늦게 찍힘). **호스트의 GPU 작업 제한은 약 2초로 확인했습니다.** 긴 작업 동안 화면 전송이 그 시간만큼 멈췄습니다(1.12초 작업 때 약 2초, 2초 작업 때 약 3~4초 동안 전송 62회). virgl이 화면 전송에도 같은 GPU를 쓰기 때문으로 봅니다. 사용자는 마우스와 화면이 정상이었다고 보고했습니다. 2026-12-03 실험(`vk_check lost`): 끊긴 작업 자체는 여전히 성공으로 보고되지만, **그 컨텍스트의 다음 제출**에서 호스트 RADV가 `context is guilty of a hard recovery`로 거절하고 virglrenderer가 컨텍스트를 끝내며, 백엔드의 생존 확인이 이를 잡아 `VK_ERROR_DEVICE_LOST`를 돌려줬습니다. 다른 프로그램(새 컨텍스트)은 바로 정상 동작. **알려진 한계로 둠(2026-12-03 사용자 결정).** 호스트 `amdgpu.lockup_timeout` 안내는 [VULKAN.md](VULKAN.md) §1.1 | WI-8.004 |
