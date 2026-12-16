# OSX-VirtioMETAL 요구사항 정의서 (VirtioVGA 기반)

[English](REQUIREMENT.en.md) | 한국어

## 1. 문서 정보

| 항목      | 내용                                                         |
| --------- | ------------------------------------------------------------ |
| 문서      | `docs/REQUIREMENT.md`                                        |
| 버전      | 3.0                                                          |
| 작성일    | 2026-11-23                                                   |
| 상태      | 확정(v4.34). Q-22~26은 권장안으로 확정했으며 Q-23·24는 P14 결과로 M8에서 다시 정합니다. M7(v0.10.0) 완료. 변경은 변경 이력에 남깁니다 |
| 대상      | OSX-KVM 게스트 macOS용 virtio-gpu 2D 프레임버퍼 드라이버(kext), Venus 기반 게스트 Vulkan, Metal 드라이버(v2.0, 개발 중) |

### 1.1 변경 이력

| 버전 | 날짜       | 구분 | 내용      |
| ---- | ---------- | ---- | --------- |
| 0.1  | 2026-11-23 | ADD  | 최초 작성 |
| 0.2  | 2026-11-23 | ENHANCE | 사용자 지시 "Use the recommendations"에 따라 Q-01·02·03·05·06·07·09·10을 권장안으로 확정. REQ-036·040·061·073, NFR-008, §4.2, §7, §9.2 반영. Q-04·08은 정보 요청이라 열어 둠 |
| 0.3  | 2026-11-23 | ENHANCE | 사용자가 준 호스트 정보(QEMU 10.0.13, `-device` 목록)로 §8.1 추가, HST-002·A-2 보완, Q-04 일부 답변 반영 |
| 0.4  | 2026-11-23 | ENHANCE | 사용자 캡처로 Q-08 답변. §2.5(배경화면 현상 측정) 추가, §2.4-3·AC-07·R-03 보완, Q-11 추가 |
| 0.5  | 2026-11-23 | ENHANCE | Q-11 시험 결과 반영: 사진 배경(Sonoma.heic)은 테두리 없이 표시, 메뉴 막대는 여전히 불투명. 사용자 보고(사진으로 설정했는데 단색 표시)와 디스플레이 UUID 관찰을 §2.5에 추가. REQ-025·AC-07 보완 |
| 0.6  | 2026-11-23 | ENHANCE | 사용자 보고(Sequoia 사진 → Cyan 단색 표시)와 Metal 장치 확인 결과로 원인 규명(§2.5.2). G-5·R-03 수정, Q-11 답변 완료, Q-12 추가 |
| 0.7  | 2026-11-23 | ENHANCE | 사용자가 준 `virtio-vga,help` 출력으로 §8.1 기본값 표 추가. 1280×800 원인 확정, HST-002·A-2·REQ-014·REQ-016·REQ-036 보완 |
| 0.8  | 2026-11-23 | ENHANCE | 사용자 정보: 디스플레이 백엔드 GTK, `-display gtk,gl=on`이면 `virtio-vga-gl` 사용 가능. §8.1.2 추가, 범위·REQ-007·REQ-027·HST-001·HST-004·Q-12 보완, Q-13 추가 |
| 0.9  | 2026-11-23 | ENHANCE | 사용자 지시 "Use recommendations"로 Q-12(A+B), Q-13(A) 확정. §4.2, §8.1.2, R-03 반영 |
| 1.0  | 2026-11-23 | ENHANCE | Q-04 답변(시스템 잠자기 사용 안 함, 일정 시간 후 로그인 화면으로 전환)으로 확정. REQ-053 우선순위 M, REQ-054 W, AC-09·R-09 추가, §8.1.3 추가 |
| 1.1  | 2026-11-24 | ENHANCE | **Q-01 변경**(사용자 승인 "Yes, try it"): T-04 확정(IOGraphicsFamily 심볼을 쓰는 kext는 OC 주입으로 로드 불가)에 따라 `/Library/Extensions`(보조 kernel collection) 설치와 SIP 부분 해제(`csr-active-config` 0x201) 시험으로 전환. REQ-070·071·073과 INSTALL.md는 시험 결과를 본 뒤 고칩니다 |
| 1.2  | 2026-11-24 | ENHANCE | Q-01 변경 시험 성공으로 확정: SIP 0x201 + `/Library/Extensions`(보조 kernel collection) + `kmutil load -z`. REQ-070·071 설치·롤백 경로를 이 방식으로 바꿈 |
| 1.3  | 2026-11-25 | ENHANCE | **NFR-003 변경**(사용자 승인 "Change to reboot"): 화면 사용 중 `kmutil unload`가 VM을 패닉 상태로 멈추게 함(WI-5.003). "언로드 후 재로드"를 "재부팅으로 교체"로 바꿈 |
| 1.4  | 2026-11-25 | ENHANCE | **REQ-062 변경**(사용자 승인 "요구사항 문구 변경하고, 카드이름 'Virtio GPU' 사용"): `SPDisplaysReporter`에는 "Kernel Extension Info"의 값으로 "No Kext Loaded" 문구만 있고, 프레임버퍼가 IONDRV일 때만 그 줄을 보여 주는 것으로 보여 드라이버 이름을 표시할 수 없습니다. "No Kext Loaded"가 사라지는 것과 GPU 이름 표시로 바꿈 |
| 1.5  | 2026-11-30 | ENHANCE | **Venus/Vulkan을 선택 기능으로 추가**(사용자 승인 "권장안 승인", Q-14~17 모두 A): §4.1·4.2, REQ-007·010·024·027·074, NFR-007, HST-001, Q-12를 보완하고 REQ-080~088, NFR-014~017, HST-007, AC-10~13, R-10~15, P7·P8, Q-14~17을 추가. 기본값(`vvideo_3d` 꺼짐)의 동작과 SIP 0x201은 바꾸지 않음. 설계는 VENUS-DESIGN.md |
| 2.0  | 2026-12-04 | ADD | **Metal 드라이버를 범위에 추가**(사용자 결정 2026-12-04: VirtioVGA METAL-REVIEW의 선택지 D, 출처 원칙 "독자 분석·MIT 유지", 셰이더 변환기 자체 작성, 첫 목표는 Metal 장치 노출과 compute). 저장소를 `OSX-VirtioMETAL`로 분리. Q-12 변경, §2.7·§5.10 추가, §3·§4·R-03 보완, REQ-090~103·110~114, NFR-018~024, AC-14~18, R-16~23, P9~P13, Q-18~21 추가. 기본값(`vvideo_metal` 꺼짐)에서 0.9.3 동작은 바꾸지 않음 |
| 2.1  | 2026-12-04 | ENHANCE | 사용자 지시 "Q-18~21 권장안으로 확정"에 따라 Q-18~21을 A로 확정. 요구사항 문장은 바꾸지 않음 |
| 2.2  | 2026-12-04 | ENHANCE | §2.7 사실 2 정정: 기반 클래스 `IOAccelerator`의 커널 헤더는 SDK에 있음(WI-9.002, METAL-ANALYSIS MA-02 정정·MA-09). 요구사항 문장은 바꾸지 않음 |
| 2.3  | 2026-12-04 | ENHANCE | **Q-18 최종 결정**(WI-9.003 결과로 사용자 결정 "시험용 VM에서만 0x203"): Metal 시험은 시험용 VM(overlay·별도 디스크)에서만 SIP 0x203. 원본 VM·기본 설치는 0x201 유지. Q-19 방식 확정(`+allocWithZone:`에서 `VVMETAL_ENABLE=1`), R-17 보완, §7-3 보완 |
| 2.4  | 2026-12-04 | ENHANCE | **M6 결정(WI-9.006, 사용자 승인 "제안대로 변경")**: REQ-091(필요한 속성 확정), REQ-092(K2 기본, K1' 병행 조사 뒤 확정 — 사용자가 "K1'도 함께 조사"를 골라 승인안의 "K2 확정"을 이렇게 맞춤), REQ-094(허용 판단 위치) 문장 변경. REQ-098은 WI-11.002b 관찰 뒤 결정(문장 유지). 설계는 METAL-DESIGN.md |
| 2.5  | 2026-12-04 | ENHANCE | **NFR-020 변경**(WI-11.002c, 사용자 결정 "런타임 메타데이터까지 허용"): 공개 Objective-C 런타임 API(`class_copyMethodList`, `class_copyIvarList`, `protocol_copyMethodDescriptionList` 등)로 읽은 이름과 타입 인코딩을 근거 자료에 추가. 코드·기계어는 계속 보지 않음. §4.2 금지 항목 문장도 맞춤 |
| 2.6  | 2026-12-04 | ENHANCE | **REQ-092 확정**(WI-11.002d, 사용자 결정 "K2로 확정"): K2는 `-initLimits` 재정의로 장치 생성까지 확인(MA-32), K1'은 type 5 응답 구조체를 더 알아내야 함(MA-33). K1' 비교 문장을 지움 |
| 2.7  | 2026-12-04 | ENHANCE | **REQ-098 확정**(WI-11.002b, 사용자 결정 "권장안으로 확정"): `newLibraryWithSource:`도 지원. 소스 컴파일은 Metal이 `MTLCompilerService`로 AIR까지 하고 라이브러리·함수 객체도 Metal이 만들므로(MA-36), 드라이버는 함수 객체의 AIR만 변환 |
| 2.8  | 2026-12-04 | ENHANCE | **REQ-103 변경**(WI-11.008, 사용자 결정 "로그 기반 조회"): 번들 값은 각 프로세스 안에만 있고 허용되지 않은 프로세스(WindowServer 등)에서는 번들이 아무 일도 하지 않으므로, "번들 로드 수"를 "장치를 만든 프로세스 수"로 바꾸고 조회 방식을 로그 요약으로 정함 |
| 2.9  | 2026-12-04 | ENHANCE | **NFR-019·REQ-101 변경**(WI-12.007, 사용자 결정 "범위 조정과 기록", "시험 때만 검증"): 무작위 입력 시험에서 LLVM 비트코드 리더가 망가진 입력의 약 1.5%에서 프로세스를 죽임(우리 코드는 0). NFR-019는 우리 코드 무충돌과 LLVM 충돌 비율 기록으로, REQ-101의 실행 중 SPIR-V 검증은 시험 때 `spirv-val` 검증으로 바꿈. 별도 프로세스 변환은 후속 후보 |
| 3.0  | 2026-12-05 | ADD | **M8 범위 추가**(사용자 결정 2026-12-05: 목표 "WindowServer 쪽", 진행 방식 "조사 뒤 결정"). M7은 v0.10.0으로 완료(PROJECT-PLAN P13, `docs/METAL.md`). G-6, §2.7(M7에서 확인한 사실), §4, R-03, R-18을 보완하고 REQ-110~113의 우선순위를 W에서 "P14 뒤 확정"으로 바꿈. REQ-115~120, NFR-025·026, AC-19~22(후보), R-24~27, P14와 이후 Phase 후보, Q-22~26 추가. M8은 P9·M6처럼 조사 Phase(P14) 끝의 결정 지점이고, 구현 Phase는 그 결정으로 확정합니다 |
| 3.1  | 2026-12-05 | ENHANCE | 사용자 지시 "권장안으로 확정"에 따라 Q-22~26을 A로 확정. REQ-116에 켬 조건(boot-arg `vvideo_metal_ws=1`, 이름은 P14 설계에서 확정)을 적음 |
| 3.2  | 2026-12-05 | ENHANCE | WI-14.001 결과 반영: REQ-117의 복구 절차를 "SSH·Recovery"에서 "SSH·호스트 overlay 사본"으로 바꿈(Recovery가 Apple 로고에서 멈춤, 사용자 결정 "Recovery 제외"). Q-22 권장 근거 중 "OpenCore 부팅 화면에서 boot-args 수정"을 정정. 결정(A, boot-arg)은 그대로 |
| 3.3  | 2026-12-05 | ENHANCE | **NFR-020 해석 명시**(WI-14.005, 사용자 결정 "A. 블랙박스 실험"): 응답을 바꿔 가며 반응을 관찰하는 실험을 허용 근거에 넣음. 디스어셈블 허용(NFR-020 변경)은 하지 않기로 함(출처·라이선스·법적 위험, R-15·21) |
| 3.4  | 2026-12-05 | ENHANCE | **M8 결정**(WI-14.007, 사용자 결정 "B. 판단 실험 먼저", "제안대로"): WindowServer 합성(M9)으로 바로 가지 않고 판단 실험(WI-14.008)으로 Venus 전송을 가속기 서비스로 옮겨 WindowServer가 Metal 합성기로 가는 조건을 본 뒤 다시 결정(WI-14.009). Q-23은 커널 작업 허용(근거 있는 것만), Q-24는 그 뒤 다시 정함. REQ-110~113·118, AC-19~22는 그때까지 후보 그대로 |
| 3.5  | 2026-12-05 | ENHANCE | **M8 재결정**(WI-14.009, 사용자 결정 "A' 단계로 계속"): 판단 실험(WI-14.008, METAL-ANALYSIS MA-57)에서 WindowServer가 우리 장치로 Metal 합성기를 켰음. M9를 단계로 나누고 첫 Phase P15를 "첫 프레임까지"로 둠(끝에 M9a 판단). REQ-111·112·118을 M으로, REQ-110·113은 P15 뒤 확정. Q-27(실사용 AMFI 해제) 추가. Phase 후보 P15 |
| 3.6  | 2026-12-06 | ENHANCE | **M9a 결정**(WI-15.007, 사용자 결정 "B. 변환기 보강 후 재판단"): P15의 WindowServer 시험은 렌더 파이프라인과 IOSurface 렌더 패스까지 갔고, QuartzCore가 실행 중에 만든 셰이더의 변환 실패(구조화되지 않은 제어 흐름)로 멈춤(METAL-ANALYSIS MA-64). P16(변환기 보강과 재시험, 끝에 M9b 판단) 추가. REQ-110·113은 M9b 뒤 확정. Q-27은 A 유지(시험 VM만) |
| 3.7  | 2026-12-06 | ENHANCE | **M9b 결정**(WI-16.004, 사용자 결정 "B. 함수 호출 보강 후 재판단"): P16의 변환기 보강 뒤 WindowServer 합성기가 파이프라인 16개를 만들고 그리기를 제출했고, QuartzCore UberShader `Xgc`의 인라인되지 않은 내부 함수 호출·참조 지역 변수에서 멈춤(METAL-ANALYSIS MA-68). Phase 후보 P17(함수 호출과 재시험, 끝에 M9c) 추가. Q-27은 A 유지 |
| 3.8  | 2026-12-06 | ENHANCE | **M9c 결정**(WI-17.004, 사용자 결정 "B. 감시 수정 후 재판단"): P17의 변환기 보강 뒤 WindowServer 합성기가 변환 실패 없이 파이프라인 30개를 만들고 명령 버퍼 16개를 완료했고, 동시 변환 부하로 `Xgc` 변환이 벽시계 5초를 넘어 번들 변환 감시가 중단시킴(METAL-ANALYSIS MA-72). Phase 후보 P18(변환 감시와 재시험, 끝에 M9d) 추가. Q-27은 A 유지 |
| 3.9  | 2026-12-06 | ENHANCE | **M9d 결정**(WI-18.003, 사용자 결정 "B. 두 결함 수정·잔상 조사"): 변환 감시를 CPU 시간 기준으로 고친 뒤 WindowServer가 우리 Metal 장치로 데스크톱을 합성해 화면에 표시함(**첫 화면**, METAL-ANALYSIS MA-74). 남은 결함은 3D 텍스처 생성 실패(Dock), 선 그리기 topology class 거절(확인 모달), 창 이동 끊김·잔상. Phase 후보 P19(결함 수정과 잔상 조사, 끝에 M9e) 추가. Q-27은 A 유지 |
| 4.0  | 2026-12-07 | ENHANCE | **M9e 결정**(WI-19.004, 사용자 결정 "B. 두 원인 수정 후 재판단"): 3D 텍스처와 topology class Unspecified를 고친 뒤 WindowServer 재시험에서 Dock이 보이고 창 이동이 원활해졌지만, 흐림·투명 재질(Dock 바탕, 메뉴 막대, 확인 모달)과 포커스 잃은 창·로그인 중 깨짐이 남음. 잔상 원인 하나(같은 IOSurface의 낡은 올리기)를 허용 앱에서 재현했고, 남은 번들 오류는 `newBufferWithBytesNoCopy` 거절뿐(METAL-ANALYSIS MA-77). Phase 후보 P20(낡은 올리기 막기, NoCopy 조사·흉내, 재시험, 끝에 M9f) 추가. Q-27은 A 유지 |
| 4.1  | 2026-12-07 | ENHANCE | **M9f 결정**(WI-20.005, 사용자 결정 "B. 기록·재현으로 좁힌 뒤 수정"): 낡은 IOSurface 올리기 막기, NoCopy 흉내, 재시험 중 막힌 곳(버퍼 텍스처, `globalTraceObjectID`, compute 텍스처·샘플러, 변환기 `rint`)을 고친 뒤 WindowServer가 로그인 뒤 데스크톱을 유지함(METAL-ANALYSIS MA-82). 남은 결함(포커스 없는 창 글자 뒤 검은 상자, Dock·메뉴 막대 재질, 빈 모달, 부트 로고·로그인 중 깨짐)은 오류 기록 없이 보임. Phase 후보 P21(렌더 상태 기록, 허용 앱 재현, 결함 수정, 재시험, 끝에 M9g) 추가. Q-27은 A 유지 |
| 4.2  | 2026-12-07 | ENHANCE | **M9g 결정**(WI-21.005, 사용자 결정 "B. 재질 경로 재현·수정 후 재판단"): 렌더 상태 기록과 CARenderer 허용 앱 재현으로 셰이더 쪽 혼합의 렌더 장벽 결함을 찾아 고쳐, WindowServer의 포커스 없는 창 글자 뒤 검은 상자와 로그인 중 깨짐이 사라짐(METAL-ANALYSIS MA-84~86). 남은 결함은 모달 내용 없음, Dock 흐림 없음, 메뉴 막대 투명, 부트 로고. Phase 후보 P22(재질 경로 재현·수정, 1D 배열 텍스처, 재시험, 끝에 M9h) 추가. Q-27은 A 유지 |
| 4.3  | 2026-12-08 | ENHANCE | **M9h 결정**(WI-22.005, 사용자 결정 "B. 화면 출력 경로 조사 후 재판단"): 재질 장면이 허용 앱에서 모두 맞아 번들 렌더링 결함은 드러나지 않았고, 로그인 뒤 화면 전체 합성을 우리 Metal로 하지 않는 것이 남은 재질 결함(Dock·메뉴 막대·모달 내용)의 원인 후보로 나옴(METAL-ANALYSIS MA-87). 1D 배열 텍스처를 받아 WindowServer 번들 오류 0(MA-89). Phase 후보 P23(화면 출력 경로 조사, 안정성 맛보기, 끝에 M9i) 추가. Q-27은 A 유지 |
| 4.4  | 2026-12-08 | ENHANCE | **M9i 결정**(WI-23.005, 사용자 결정 "A. 지금 상태로 M9 마무리"): 로그인 뒤 화면 합성이 우리 장치에서 빠지는 원인은 CoreDisplay가 우리 프레임버퍼에서 디스플레이 파이프를 찾지 못하는 것으로 좁혀졌고(METAL-ANALYSIS MA-90·93), type 0·4 블랙박스 실험으로도 바뀌지 않아 NFR-020 안에서 화면 출력 경로를 구현할 길이 없음(METAL-DESIGN §10.6). 선형·IOSurface 텍스처 정렬 응답을 고쳐 종료 확인 모달 내용이 보임(MA-91). AC-20(투명 효과)을 NFR-020 안에서 달성할 수 없는 것으로 기록. Phase 후보 P24(안정성·결함 정리, M9 판정) 추가. Q-27은 A 유지 |
| 4.5  | 2026-12-08 | ADD | **M9 판정**(WI-24.006, 사용자 결정): release 번들로 AC-19·21·22 통과, AC-20 달성 불가 → M9 부분 달성. `main` 병합과 `v0.11.0`(바이너리 릴리스 없음)은 P25 끝에서. Q-06은 개인 사용 유지(나중에 GitHub 저장소 public 전환 검토). Q-27은 C(실사용 기본은 M7)로 닫되, 사용자 요청으로 설정 패널(REQ-121)과 호스트 복구 스크립트(REQ-122) 추가. Phase 후보 P25(마무리: 설정 패널·복구 스크립트·문서·병합), 부트 로고·나머지 셰이더·성능 개선은 보류 |
| 4.6  | 2026-12-08 | ADD | **P25 계획 요청**(사용자): REQ-121 보강(패널에 자세한 설명과 M7로 되돌리는 방법을 함께 보여 줌), REQ-123 추가(로그인 항목의 "vvresize"를 "VirtioVGA Dynamic Resize"로 표시) |
| 4.7  | 2026-12-08 | ENHANCE | **소스 공개**(사용자 결정): Q-06을 "소스만 GitHub 공개"로 바꿈. 개발 이력은 비공개 개발 저장소에 그대로 두고, `scripts/export-public.py`로 만든 공개본(작업 지침·METAL-ANALYSIS·Work Item·Phase 문서 제외, VM 식별값은 예시값)을 새 이력으로 공개 저장소 `good-ghost/OSX-VirtioMETAL`에 올림. `v0.11.0` GitHub 릴리스는 노트만 내고 바이너리는 첨부하지 않음(R-15·R-21 판단 전). SECURITY.md(GitHub 비공개 취약점 신고) 추가 |
| 4.8  | 2026-12-08 | ADD | **P26 계획**(사용자 선택: 네 가지 모두): M9 판정에서 보류한 부트 로고·나머지 셰이더·성능 개선과 바이너리 배포 준비를 Phase 후보 P26으로 옮김. REQ-124 추가(배포 묶음, 첨부는 R-15·R-21 판단 뒤). 성능은 목표 없이 전후 값을 기록(NFR-026) |
| 4.9  | 2026-12-09 | ENHANCE | **REQ-035 변경**(WI-26.002, 사용자 지시 "검은 화면으로 첫 scanout 하도록 변경"): 부트 화면 복사를 그만두고 첫 scanout을 검은 화면으로 엶. 첫 SET_SCANOUT 직후 약 0.7초 동안 호스트(QEMU `virtio-vga-gl`, GTK GL 표시)가 복사한 부트 화면을 다른 색으로 보여 주어 로고 뒤 빨간 사각형이 보였고(METAL-ANALYSIS MA-99·100), 게스트 쪽 우회가 통하지 않았음. 대신 그동안 로고와 진행 막대가 사라졌다 다시 나타남 |
| 4.10 | 2026-12-09 | ENHANCE | **바이너리 배포 판단**(WI-26.009, 사용자 결정 "A. 소스만 유지"): R-15(Venera 헤더 열람, 전문가 확인 전)·R-21 판단 자료를 보고 공개 저장소 릴리스에 바이너리를 첨부하지 않기로 함. REQ-124의 배포 묶음은 만들어 시험하되 첨부하지 않음 |
| 4.11 | 2026-12-10 | ADD | **P27 계획**(사용자 선택: 네 가지 모두): compute 실용화(원자 연산·SIMD 그룹 함수, Finder로 연 앱 허용), 도구·부팅 다듬기, 취소한 셰이더 기능 재개, 새 macOS 빌드 조사를 Phase 후보 P27로 둠. REQ-120 우선 C → S, REQ-125(Finder 허용)·REQ-126(드라이버를 끈 부팅의 도구)·REQ-127(새 빌드 조사) 추가, Q-28(허용 방식)·Q-29(조사할 빌드) 추가. NFR-022의 빌드 판정은 WI-27.010 사용자 결정 전까지 그대로 |
| 4.12 | 2026-12-10 | ENHANCE | **부팅 화면 깜박임 옮김**(WI-27.006, 사용자 결정 "기본으로 바꿈"): REQ-035에 첫 SET_SCANOUT 미루기를 넣음. 부팅 중간의 0.7초 깜박임 대신 로그인 화면 직전 검은 화면 약 0.5초(호스트 화면 녹화 4회) |
| 4.13 | 2026-12-10 | DECIDE | **Q-28 확정**(WI-27.004, 사용자 선택 "root 소유 허용 목록 파일"): REQ-125를 root 소유 목록 파일(번들 ID)로 구현. WindowServer·`/System` 실행 파일·Apple 번들 ID는 제외 |
| 4.14 | 2026-12-10 | DECIDE | **Q-29 확정**(WI-27.009, 사용자 결정 "Ventura, Sonoma, Tahoe, Sequoia의 이미지에서 차례대로 검증"): 13·14·15 최신·26 네 빌드를 조사함(MA-114). NFR-022의 빌드 판정은 WI-27.010 사용자 결정 전까지 그대로 |
| 4.15 | 2026-12-10 | DECIDE | **지원 빌드 결정**(WI-27.010, 사용자 선택 "C 13·14도 추가", "네 빌드 모두", "다음 Phase(P28)로"): Q-05를 A(15만)에서 C(13 이상)로 바꿈. 목표는 Ventura·Sonoma·Sequoia·Tahoe 네 빌드이고, 도구 사슬의 배포 대상·kext KPI 낮추기, Ventura `_limits` 64필드, 변환기의 AIR v28 읽기 형식, 빌드별 시험 VM을 P28에서 계획·구현함. P27의 NFR-022 판정은 그대로(`24H241`) |
| 4.16 | 2026-12-11 | ADD | **P28 계획**(사용자 선택: "결함 2건 수정", "미제출 1건 개선", 지원 빌드 확장은 v4.15 결정): REQ-128(네 빌드 지원)·REQ-129(켬 조건 명령 버퍼 미제출 없음) 추가, REQ-035·124 보강(MA-116 결함), NFR-008·022에 P28 대상 표기, Q-30(켬 조건 허용 빌드)·Q-31(13·14가 막힐 때), R-28, Phase 후보 P28 |
| 4.17 | 2026-12-11 | DECIDE | **부팅 화면 유지 끝 시점**(WI-28.001, 사용자 선택 "A 같은 모드 설정에서 바로 끝냄"): REQ-035를 WindowServer의 첫 모드 설정(해상도가 같아도)에서 화면을 넘겨받는 것으로 정함. 같은 해상도 결함(MA-116)은 없어지고, 부팅 중 약 0.8초 깜박임(v4.9 동작)이 모든 조건에서 돌아옴(MA-117) |
| 4.19 | 2026-12-11 | DECIDE | **Q-30 확정**(WI-28.007, 사용자 선택 "C 시험 통과 빌드만"): 켬 조건은 빌드별 켬 조건 시험을 통과한 빌드에서만 허용합니다. 지금은 `24H241`만이고, 번들(`VVMetalBuilds.h`)·`metal-ws.sh`·설정 패널이 같은 목록을 씁니다. 다른 빌드는 시험을 통과하면 목록에 더합니다 |
| 4.20 | 2026-12-12 | ADD | **P29 계획**(사용자 선택: "켬 조건을 13·14·26에 열기", "메모리 매핑 실패·성능", "허용 앱 Metal 호환성", "남은 결함·유지보수"): REQ-130(켬 조건 허용 빌드 확대)·REQ-131(켬 조건 매핑 실패와 화면 처리 시간)·REQ-132(허용 앱 호환성)·REQ-133(남은 결함과 새 빌드 추가 절차) 추가, Q-32(켬 조건 시험에서 큰 결함이 나온 빌드)·Q-33(매핑 실패 대응 방식)·Q-34(호환성 시험의 외부 예제), R-29, Phase 후보 P29 |
| 4.21 | 2026-12-13 | DECIDE | **Q-32 확정**(WI-29.004, 사용자 선택 "B 수정 WI를 더해 계속"): 켬 조건에서 큰 결함이 나온 빌드(지금은 26 `25G342`)는 수정 WI를 더해 이어서 다룹니다. 결함이 남은 동안에는 허용 목록에 넣지 않습니다(MA-130) |
| 4.22 | 2026-12-13 | DECIDE | **Q-30 허용 빌드 추가**(WI-29.004, 사용자 결정 "13·14 추가"): 켬 조건 허용 목록에 13.7.8 `22H730`과 14.8.9 `23J631`을 더해 `22H730 23J631 24H241`이 됩니다(0.15.0부터). 26 `25G342`은 WindowServer 충돌이 남아 넣지 않고 WI-29.004b에서 다룹니다(MA-130) |
| 4.23 | 2026-12-13 | DECIDE | **Q-33 확정**(WI-29.005, 사용자 결정 "D + A2"): WindowServer 컨텍스트의 커널 창 몫을 128에서 192 MiB로 늘리고(D, 측정 뒤 더한 안), 올리기도 되돌리기도 없는 사용은 임시 버퍼를 빌리지 않습니다(A2). `hostmem`은 바꾸지 않습니다. 구현은 WI-29.006(MA-131) |
| 4.24 | 2026-12-13 | DECIDE | **Q-34 확정과 호환성 범위 변경**(WI-29.008, 사용자 결정 "실제 동작 보강", "우리 도구만"): 외부 예제는 쓰지 않습니다(A). `supportsFamily:`는 근거가 없어 계속 NO로 답하고(REQ-132), WI-29.009는 틀린 기능 응답과 조용한 실패를 고치는 일로 바꾸며, 변환기 실패 상위 항목을 파생 WI-29.010b로 더합니다(MA-134) |
| 4.25 | 2026-12-14 | ADD | **P30 계획**(사용자 선택: "앱 Metal 기능 확대", "종료·재시작 멈춤 해결", "GPU 작업 지연 줄이기", "설치·배포·유지보수 정리"): REQ-134(종료·재시작 멈춤)·REQ-135(GPU 작업 완료 지연)·REQ-136(허용 앱 기능 확대)·REQ-137(설치·배포·유지보수) 추가, Q-35(멈춤 대응)·Q-36(호스트 QEMU 버전)·Q-37(argument buffer 방식)·Q-38(새 macOS 빌드)·Q-39(바이너리 배포 재검토), R-30, Phase 후보 P30 |
| 4.26 | 2026-12-15 | DECIDE | **Q-35 확정**(WI-30.002, 사용자 결정): 종료·재시작 멈춤은 `VirtualSMC`와 QEMU `isa-applesmc`를 함께 쓸 때만 나므로 QEMU에서 `isa-applesmc`를 빼고 안내합니다(INSTALL §2.1). 시험 VM의 OpenCore를 1.0.8로 올림(MA-146) |
| 4.27 | 2026-12-15 | DECIDE | **Q-37 확정**(WI-30.005, 권장안 적용): argument buffer는 자리에 장치 주소와 자원 번호를 넣는 방식(A)으로 구현합니다(METAL-DESIGN §5.11, MA-147) |
| 4.28 | 2026-12-15 | DECIDE | **Q-38 확정**(WI-30.012, 사용자 결정 A): 지원 빌드에 15.8.4 `24H326`·26.7.4 `25G429`를 더하고 WindowServer 합성 허용에 `24H326`을 더합니다(REQ-128, MA-151) |
| 4.29 | 2026-12-15 | DECIDE | **Q-39 확정**(WI-30.013, 사용자 결정 A): 바이너리는 계속 배포하지 않고 소스만 공개합니다. 판단 자료는 WI-30.013 |
| 4.30 | 2026-12-15 | DECIDE | **Q-36 확정**(사용자 결정 C): QEMU 11·backports 패키지를 쓰지 않고 배포판 QEMU를 기본으로 함. WI-30.003 취소. REQ-135의 QEMU 11 비교는 하지 않음 |
| 4.31 | 2026-12-15 | ADD | **P31~P33 계획**(사용자 지시: 다음 계획은 B·C·D, 각각 한 Phase, 순서 C→B→D): REQ-138(26 합성 허용), REQ-139(앱 Metal 기능 추가), REQ-140(투명 효과 재검토), Q-40~42, R-31, Phase 후보 P31~P33. 새 macOS 빌드 유지보수와 QEMU 11 지원은 향후 방향(TODO)으로만 기록 |
| 4.32 | 2026-12-16 | DECIDE | **Q-40 확정**(사용자 결정 C): 26은 WindowServer 합성을 허용하지 않음. 26.7.4 합성 충돌은 로그인 세션 시작 때 메뉴 막대 요소가 붙을 때 나고(MA-158·159), 번들 응답으로는 막지 못함(MA-161). REQ-138은 허용 없이 끝남 |
| 4.33 | 2026-12-16 | DECIDE | **Q-41 확정**(사용자 결정 B): P32는 카운터, 간접 명령 버퍼, 함수 테이블, ASTC·3D BC·`Depth24Unorm_Stencil8`, 뷰포트 여러 개·층마다 그리기·테셀레이션을 모두 넣음. 장치에 없는 ASTC·D24S8은 대체 구현(MA-165) |
| 4.34 | 2026-12-17 | DECIDE | **Q-42 확정**(권장안 적용, 사용자 위임 2026-12-16): P33 새 근거 조사(MA-174)로도 투명 효과를 NFR-020 안에서 구현할 근거가 없어 알려진 한계로 확정. 디스플레이 파이프·Paravirt 경로는 바이너리 분석이 필요해 OSX-VirtioMETAL2 후보로 넘김(METAL-DESIGN §10.9). WI-33.003 취소 |
| 4.18 | 2026-12-11 | DECIDE | **Q-31 확정**(WI-28.004, 사용자 선택 "계속: MSI-X 조사 + 폴링 대체"): 13·14 사전 확인에서 도구 사슬·설치·kext 로드는 되고 MSI-X 인터럽트 등록이 실패함(MA-120). 13·14를 계속 지원 목표로 두고 MSI-X를 조사하며, 해결하지 못하면 MSI-X 실패 때 폴링으로 떨어지게 함 |

### 1.2 용어

| 용어            | 뜻                                                                                     |
| --------------- | -------------------------------------------------------------------------------------- |
| 게스트          | QEMU/KVM 위에서 실행되는 macOS (이 문서가 다루는 드라이버가 설치되는 쪽)               |
| 호스트          | OSX-KVM을 실행하는 Linux + QEMU                                                         |
| virtio-vga      | QEMU 장치. VGA 호환 레거시 프레임버퍼(BAR0)와 virtio-gpu 기능을 함께 가집니다            |
| scanout         | virtio-gpu가 화면(모니터)으로 내보내는 출력 하나                                       |
| resource        | virtio-gpu가 관리하는 2D 이미지 버퍼. 게스트 메모리(backing)를 붙여 씁니다                |
| controlq / cursorq | virtio-gpu의 명령 큐(0번) / 커서 큐(1번)                                            |
| GOP             | UEFI Graphics Output Protocol. 부팅 시 OVMF가 설정하는 단일 해상도 프레임버퍼           |
| IONDRVFramebuffer | Apple `IONDRVSupport.kext`의 범용 프레임버퍼 드라이버. 전용 드라이버가 없을 때 GOP 화면을 그대로 씁니다 |
| OC              | OpenCore 부트로더                                                                      |
| KDK             | Apple Kernel Debug Kit. 커널 심볼과 디버그 커널                                        |

## 2. 배경과 현상 분석

### 2.1 확인한 게스트 환경 (2026-11-23, `scripts/collect-env.sh`와 같은 명령으로 수집)

| 항목              | 값                                                                 |
| ----------------- | ------------------------------------------------------------------ |
| macOS             | 15.8.3 (빌드 24H241), Sequoia                                      |
| 아키텍처          | x86_64, CPU 표시명 "Intel Core Processor (Skylake, IBRS, no TSX)"  |
| SMBIOS 모델       | iMac19,1                                                           |
| 메모리            | 32 GiB                                                             |
| SIP               | enabled, `csr-active-config` = `00000000`                          |
| boot-args         | `keepsyms=1`                                                       |
| 로드된 서드파티 kext | Lilu 1.6.8, WhateverGreen 1.6.7 (OpenCore 주입으로 추정 — Q-01)  |
| Xcode             | 26.3 (17C529), SDK `MacOSX26.2.sdk`                                |
| 커널 헤더         | SDK `Kernel.framework`에 `IOKit/graphics/IOFramebuffer.h`, `IOKit/pci/IOPCIDevice.h` 존재 |
| KDK               | 설치되어 있지 않음 (`/Library/Developer/KDKs` 없음)                |

### 2.2 디스플레이 장치

| 항목              | 값                                                                  |
| ----------------- | ------------------------------------------------------------------- |
| PCI 위치          | 07:00.0 (PCIe 루트 포트 아래, 링크 x1)                             |
| Vendor / Device   | `0x1af4` / `0x1050` (virtio 장치 타입 16 = GPU, modern 전용 ID)     |
| Revision          | `0x01`                                                              |
| Class code        | `0x030000` (VGA 호환) → QEMU `virtio-vga`. `virtio-gpu-pci`였다면 `0x038000` |
| Subsystem         | `0x1af4` / `0x1100`                                                 |
| BAR0              | 메모리 `0x80000000`, 8 MiB — VGA/GOP 프레임버퍼                     |
| BAR2              | 메모리 `0x81600000`, 16 KiB, prefetchable — virtio modern capability 영역으로 추정 |
| BAR4              | 메모리 `0x81000000`, 4 KiB — MSI-X 테이블로 추정                    |
| Expansion ROM     | `0x80800000`, 64 KiB                                                 |

BAR 해석은 ioreg `assigned-addresses` 인코딩을 읽은 것입니다. 각 BAR의 실제 역할(common/notify/isr/device cfg 위치)은 Phase 1에서 PCI capability 목록을 읽어 확정합니다.

### 2.3 현재 드라이버 상태

- 디스플레이 장치에 붙은 서비스
  - `.Display_boot` — `IONDRVFramebuffer` (`com.apple.iokit.IONDRVSupport`), `IONameMatch "display"`, `IOProbeScore 20000`, `IOMatchCategory IOFramebuffer`
  - `AppleVirtIOPCITransport` (`com.apple.driver.AppleVirtIO` 230.100.3) — 모든 `0x1af4` 장치에 붙습니다. GPU용 클라이언트가 없어 하위 서비스는 없습니다.
- 모드 목록: `IOFBConfig.IOFBModes`에 ID 100 하나(1280×800)만 있습니다.
- `IOFBMemorySize` = 4,096,000 = 1280 × 800 × 4 바이트.
- `system_profiler`: "VRAM (Total): 3 MB", "Kernel Extension Info: No Kext Loaded".
- `AppleParavirtGPU.kext`는 `IOPCIMatch 0xEEEE106B`(Apple Virtualization.framework 전용 장치)만 매칭하므로 이 장치에는 쓸 수 없습니다.

### 2.4 원인

1. **VRAM 3 MB 표시**: 실제 비디오 메모리 한계가 아닙니다. 범용 드라이버가 GOP 프레임버퍼 크기(4,096,000 바이트 ≈ 3.9 MiB)를 `IOFBMemorySize`로 보고하고, 이것이 MB 단위로 내림되어 "3 MB"로 보입니다.
2. **해상도 고정**: `IONDRVFramebuffer`는 펌웨어가 정한 모드 하나만 압니다. 모드 전환, EDID, 호스트 창 크기 변경을 처리할 수단이 없습니다.
3. **배경화면 등 표시 이상**: 측정과 원인 확인은 §2.5에 있습니다. 게스트에는 Metal 장치가 없습니다(`MTLCopyAllDevices()` = 빈 목록). Sequoia 배경은 Metal로 그리는 확장이라 표시되지 못하고 Cyan 단색으로 대체됩니다. 메뉴 막대·Dock이 불투명한 것도 같은 원인으로 추정합니다. **2D 드라이버로는 해결되지 않습니다** (R-03, Q-12).

### 2.5 배경화면 현상 측정 (2026-11-23, Q-08)

근거: 사용자 캡처(1280×800)를 픽셀 단위로 측정했고, 설정은 `osascript`, `defaults`, `~/Library/Application Support/com.apple.wallpaper/Store/Index.plist`로 읽었습니다.

| 항목                 | 측정값                                                                                     |
| -------------------- | ------------------------------------------------------------------------------------------ |
| 설정된 배경 그림     | `/System/Library/Desktop Pictures/Solid Colors/Cyan.png` (128×128 단색, 모든 데스크톱 동일) |
| 배경 그림이 그려진 영역 | x 16~1263, y 40~783 — 메뉴 막대(24 px) 아래부터 사방 16 px씩 안쪽                       |
| 테두리               | 사방 16 px, 색 RGB(0,124,143) — 배경색보다 어두운 청록                                     |
| 안쪽 배경색          | RGB(0,188,217). 원본 파일 RGB(20,175,208)과의 차이는 색 관리 변환으로 보입니다(확인 못 함)   |
| 메뉴 막대            | y 0~23, 불투명 단색 RGB(218,218,218). 배경색이 비치지 않습니다                               |
| Dock 배경            | 불투명 단색 RGB(200,200,200)                                                                |
| 투명도 줄이기 설정   | `com.apple.universalaccess reduceTransparency` 키 없음 (사용자가 켜지 않음)                |

해석:

- 배경 그림 자체는 지정한 색으로 그려집니다. 이상한 점은 **사방 16 px 테두리**와 **투명 효과 없음**입니다.
- 사용자가 투명도 줄이기를 켜지 않았는데 메뉴 막대와 Dock이 불투명합니다. 시스템이 GPU 가속이 없다고 보고 투명·블러 효과를 끈 것으로 추정합니다.
- 테두리가 생기는 원인은 확인하지 못했습니다. 가속이 없을 때의 WindowServer/WallpaperAgent 대체 경로, 또는 디스플레이 정보(EDID·물리 크기 없음)에서 오는 배치 문제를 후보로 둡니다. 2D 드라이버가 EDID와 모드 정보를 제공한 뒤 테두리가 사라지는지 확인합니다.
- 사용자 보고(2026-11-23): **System Settings에서는 사진 배경으로 설정했는데 단색으로 표시됩니다.** 그러나 이 시점에 배경 저장소(`Index.plist`)에 기록된 값은 이미 `Solid Colors/Cyan.png`였습니다. 즉 사용자가 고른 사진이 저장소에 남지 않았거나, 시스템이 단색으로 대체해 저장한 것으로 보입니다. 어느 쪽인지는 확인하지 못했습니다.
- 배경 저장소의 디스플레이 키가 `FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF`입니다. 정상적인 모니터라면 EDID의 제조사·제품·일련번호로 만든 UUID가 들어갑니다. 지금은 디스플레이를 식별할 정보가 없다는 뜻으로 보이며, 배경 설정이 저장·적용되지 않는 현상과 관련 있을 수 있습니다 (추정).

#### Q-11 시험 (2026-11-23, 사용자 허락 후 진행)

`osascript`로 배경을 `/System/Library/Desktop Pictures/Sonoma.heic`로 바꾸고 4초 뒤 `screencapture`로 캡처한 다음, 원래 저장소 값인 `Solid Colors/Cyan.png`로 되돌렸습니다.

| 항목       | 결과                                                                                  |
| ---------- | ------------------------------------------------------------------------------------- |
| 적용 결과  | `get picture`가 `/System/Library/CoreServices/DefaultDesktop.heic`를 돌려줌 (시스템이 경로를 바꿔 기록) |
| 표시       | 사진이 화면 끝(x 0, y 799)까지 그려짐. **16 px 테두리 없음**                          |
| 메뉴 막대  | 배경과 관계없이 RGB(218,218,218) 불투명 — 투명 효과 없음은 그대로                     |

결론:

- 사진 파일을 직접 지정하면 정상적으로 그려집니다. 따라서 "사진이 단색으로 보이는" 현상은 렌더링 실패라기보다 **선택한 배경이 저장·적용되는 과정의 문제**일 가능성이 높습니다. 후보는 ① 디스플레이 식별 정보 없음(UUID `FFFF…`) ② 사용자가 고른 배경이 다운로드형(`.madesktop`, Aerial/동적 배경)이라 GPU 없이 재생하지 못해 단색으로 대체됨. 둘 다 확인하지 못했습니다.
- 16 px 테두리는 단색 그림(Cyan.png)을 표시할 때만 나타났습니다. 드라이버 문제라기보다 단색 배경의 표시 방식일 수 있습니다.
- 메뉴 막대·Dock 불투명은 배경 종류와 관계없이 나타납니다. GPU 가속 부재 추정(R-03)과 일치합니다.

#### 2.5.2 원인 확인: Sequoia 배경은 Metal로 그립니다 (2026-11-23)

사용자 보고: **System Settings에서 "Sequoia" 배경을 고르면 Cyan 단색으로 표시됩니다.**

| 확인 항목 | 결과 |
| --------- | ---- |
| Sequoia 배경 파일 | `/System/Library/Desktop Pictures/`에 Sequoia 이미지 파일이 없습니다. 배경은 `/System/Library/ExtensionKit/Extensions/WallpaperSequoiaExtension.appex`가 실시간으로 그립니다 |
| 확장의 Metal 사용 | `WallpaperSequoiaExtension.appex`(그리고 `WallpaperMacintoshExtension.appex`)의 Resources에 `default.metallib`(Metal 셰이더)가 있습니다 |
| 게스트의 Metal 장치 | `MTLCreateSystemDefaultDevice()` = `nil`, `MTLCopyAllDevices()` = `[]` — **Metal 장치가 없습니다** |
| 저장소 값 | Sequoia를 골랐는데 `Index.plist`에는 `Solid Colors/Cyan.png`가 기록돼 있었습니다 |
| 비교 | 일반 이미지 파일(`Sonoma.heic`)은 Metal 없이도 정상 표시됩니다 (§2.5 Q-11 시험) |

결론:

- **사진이 단색으로 보이는 원인은 Metal 장치가 없어서 Sequoia 배경 확장이 그림을 그리지 못하고, 시스템이 Cyan 단색으로 대체하기 때문입니다.** 대체 과정 자체를 로그로 보지는 못했습니다(최근 3시간 로그에 관련 기록 없음). 다만 위 네 가지 사실이 모두 이 설명과 맞습니다.
- 이 프로젝트의 2D 프레임버퍼 드라이버는 Metal 장치를 만들지 않습니다 (§4.2 Out-of-Scope). **따라서 이 드라이버로는 Sequoia 배경 문제가 해결되지 않습니다.** 메뉴 막대·Dock 투명 효과도 같은 이유로 해결되지 않을 가능성이 높습니다.
- 지금 쓸 수 있는 우회책: 정적 이미지 배경(`.heic`, `.jpg`, `.png` — 예: `Sonoma.heic`, `iMac *.heic`, 직접 넣은 사진)을 씁니다. Metal을 쓰는 확장형 배경(Sequoia, Macintosh 등)과 다운로드형 `.madesktop` 중 동적·영상 배경은 표시되지 않을 수 있습니다.
- Metal 지원은 Apple이 공개하지 않은 GPU 드라이버 인터페이스가 필요합니다. 별도 프로젝트 수준의 일이라 이번 범위에 넣지 않습니다 (Q-12).

### 2.6 드라이버 없이 가능한 완화책 (참고)

드라이버 개발과 별개로, OpenCore `UEFI > Output > Resolution` 또는 OVMF 해상도 설정으로 GOP 해상도를 올리면 `IOFBMemorySize`도 비례해서 커집니다. 다만 GOP 프레임버퍼는 BAR0(현재 8 MiB) 안에 있어야 하므로 32bpp 기준 1920×1080(7.9 MiB)이 상한이고, 런타임 해상도 변경은 여전히 안 됩니다. 이 프로젝트의 드라이버는 게스트 RAM을 backing으로 쓰므로 BAR0 크기 제약을 받지 않습니다.

### 2.7 Metal 장치 구조 (2026-12-03~04 확인한 사실, v2.0)

VirtioVGA 저장소의 `docs/METAL-REVIEW.md`(2026-12-03)와 이 프로젝트 시작 때 게스트(macOS 15.8.3 `24H241`)에서 확인한 내용입니다. 근거는 시스템 kext·번들의 `Info.plist`, `nm`이 보여 주는 공개 심볼표, `otool -L` 링크 목록뿐입니다. 코드는 디스어셈블하지 않았습니다.

1. GPU kext가 `IOMatchCategory IOAccelerator`인 서비스를 공개하고, 속성 `MetalPluginName`·`MetalPluginClassName`으로 사용자 공간 Metal 드라이버 번들과 진입 클래스를 지정합니다(예: `AppleParavirtGPU.kext` → `AppleParavirtGPUMetal`, `AppleParavirtDevice`).
2. x86 GPU 드라이버(Intel, AMD, `AppleParavirtGPU`)는 `com.apple.iokit.IOAcceleratorFamily2`(485.2, 호환 버전 2.0.0)를 씁니다. `AppleParavirtGPUIOGPUFamily`는 `AppleARMPlatform`에 의존하므로 x86의 기반이 아닙니다. `IOAcceleratorFamily2`의 바이너리는 kernel collection 안에만 있고, SDK에는 그 클래스들의 커널 헤더가 없습니다. 다만 Metal.framework가 찾는 기반 클래스 `IOAccelerator`(IOGraphicsFamily)는 SDK `Kernel.framework`의 `IOKit/graphics/IOAccelerator.h`에 공개돼 있습니다(v2.2 정정, METAL-ANALYSIS MA-08·09). 사용자 공간 헤더는 `IOKit/graphics/IOAccelClientConnect.h`, `IOAccelSurfaceConnect.h`, `IOAccelTypes.h`입니다.
3. Apple GPU kext는 `com.apple.kpi.private`에 링크합니다. 서드파티 kext가 여기에 링크할 수 있는지는 확인하지 않았습니다.
4. `AppleParavirtGPUMetal.bundle`(x86_64·arm64e)은 Metal.framework가 내보내는 기반 클래스 `MTLIOAccelDevice`, `MTLIOAccelCommandQueue`, `MTLIOAccelCommandBuffer`, `MTLIOAccelBuffer`, `MTLIOAccelTexture`, `MTLIOAccelHeap`, `MTLIOAccelResourcePool`, `_MTLCommandEncoder`, `_MTLComputePipelineState` 등을 상속하고, 비공개 `IOAccelerator.framework`와 `IOSurface.framework`에 링크합니다. 진입 클래스는 `NSPrincipalClass`입니다.
5. 이 프로젝트의 Venus 경로(커널 전송, Mesa `libvulkan_virtio.dylib`)는 0.9.3에서 동작합니다(AC-13). Metal 번들은 이 Vulkan 위에 만듭니다.

확인하지 못한 것(P9에서 조사): Metal.framework가 장치를 찾는 매칭 조건, 번들 검색 경로(`/System/Library/Extensions` 외 위치 허용 여부), 진입 클래스의 초기화 방식, 서명 없는 번들이 hardened runtime 프로세스에 로드되는 조건, `MTLIOAccel*` 기반 클래스를 쓰지 않고 `MTLDevice` 프로토콜을 직접 구현할 수 있는지.

M7(P9~P13, v0.10.0)에서 확인한 사실(v3.0, 근거는 `docs/METAL-ANALYSIS.md`):

6. 번들은 Metal을 쓰는 거의 모든 GUI 프로세스에 로드되고(MA-16), 진입 클래스의 `+allocWithZone:`에서 `nil`을 돌려주면 그 프로세스에는 장치가 생기지 않습니다(MA-18). M7은 이 방법으로 WindowServer에 장치를 보여 주지 않았습니다.
7. WindowServer는 Metal 서비스가 있으면 부팅 때, 해상도를 바꿀 때, 디스플레이 잠자기에서 깨어날 때 커널 서비스의 user client type 0·4를 직접 엽니다(MA-23, MA-29). 커널이 모두 거절해도 화면 동작에는 문제가 없었습니다. type 0·4의 호출 규약은 모릅니다(MU-14).
8. Apple의 x86 Metal 번들은 `MTLIOAccel*` 기반 클래스(장치, 큐, 명령 버퍼, 버퍼, 텍스처, 힙)를 상속하고 `IOAccelerator.framework`·`IOSurface.framework`에 링크합니다(§2.7-4). 이 프로젝트의 번들은 `_MTLDevice` 하위 클래스와 공개 프로토콜 객체로 compute를 구현했습니다(K2, MA-32·38·40~42). WindowServer가 어떤 Metal 기능과 비공개 인터페이스를 쓰는지는 조사하지 않았습니다.
9. 단일 GPU 작업의 완료를 기다리는 데 약 10 ms가 걸립니다(QEMU 10.0.13의 완료 확인 주기, MA-49, VENUS-DESIGN V-05).

## 3. 목표

| ID  | 목표                                                                         |
| --- | ---------------------------------------------------------------------------- |
| G-1 | macOS 안에서 여러 해상도를 선택하고 런타임에 바꿀 수 있습니다                     |
| G-2 | 호스트 창 크기·EDID에 맞춘 해상도를 자동으로 제공합니다                         |
| G-3 | VRAM이 드라이버가 실제로 관리하는 프레임버퍼 메모리 크기로 표시됩니다          |
| G-4 | 드라이버가 실패해도 기존 부트 프레임버퍼로 돌아가 VM이 계속 부팅됩니다         |
| G-5 | 배경화면 문제의 원인을 밝히고 문서화합니다 — 완료(§2.5.2: Metal 장치 부재). 드라이버 적용 후에도 결과가 같은지 AC-07로 기록합니다 |
| G-6 | (v2.0) 게스트에 Metal 장치를 제공합니다. 1단계(M7)는 허용한 프로세스에서 Metal 장치를 얻고 버퍼와 compute 커널을 실행하는 것입니다 — 완료(v0.10.0). (v3.0) 다음 목표는 WindowServer 합성(Sequoia 배경, 투명 효과)입니다. M8은 WindowServer가 Metal 장치를 쓰는 경로를 조사·설계하고 계속 여부를 정하는 결정 지점이고, 합성 구현(M9)은 그 결정에 따릅니다 |

## 4. 범위

### 4.1 In-Scope

- macOS 15 (Sequoia) x86_64 게스트용 IOKit kext (C++, `Kernel.framework`)
- QEMU `virtio-vga` 장치(`1af4:1050`, class `0x030000`). 호환 범위로 `virtio-gpu-pci`(class `0x038000`)와 `virtio-vga-gl`(같은 ID, 3D 기능은 쓰지 않고 2D 경로로만 동작 — REQ-007)
- virtio 1.x modern PCI 전송 계층(게스트 쪽 자체 구현)
- virtio-gpu **2D** 명령 세트, EDID, 하드웨어 커서
- `IOFramebuffer` 하위 클래스: 모드 목록, 모드 전환, 커서, 감마(수용만), 전원 상태
- 선택 기능(기본 꺼짐): Venus 전송과 게스트 Vulkan — `vvideo_3d=1`일 때만 (§5.9, v1.5)
- (v2.0) 선택 기능(기본 꺼짐): Metal 드라이버 — `vvideo_metal=1`일 때만. 커널의 `IOAccelerator` 서비스, 사용자 공간 Metal 번들(Venus Vulkan 위), AIR(metallib)→SPIR-V 변환기 (§5.10)
- OpenCore 주입 방식 설치·롤백 절차와 보조 스크립트
- 상태 확인용 사용자 공간 도구(IORegistry 조회)
- 개발 환경: 빌드, 디버그(KDK, QEMU gdbstub), 로그 수집 절차

### 4.2 Out-of-Scope

- 3D 가속 중 virgl 명령, OpenGL 드라이버. Venus/Vulkan은 v1.5, Metal과 `IOAccelerator`는 v2.0에서 범위에 들어왔습니다. `virtio-vga-gl` 장치 자체는 2D 호환 대상입니다
- ~~Metal 가속은 이번 범위 밖~~ — **v2.0에서 변경**(Q-12): Metal은 §5.10의 단계로 진행합니다. 다만 M7에서는 WindowServer 합성, 렌더 파이프라인, 텍스처, 디스플레이 연동을 하지 않습니다(REQ-110~114, W). **v3.0**: M8에서 WindowServer 경로 조사(REQ-115)를 범위에 넣고, REQ-110~113은 P14 결과로 우선순위를 정합니다. 성능 목표(REQ-114)는 계속 범위 밖입니다
- (v2.0) Venera·NullMoth 코드·헤더의 열람과 사용, `metal2vulkan` 등 Venera 쪽 변환기 (NFR-017, NFR-020)
- (v2.0) Apple 바이너리를 디컴파일한 코드를 옮기는 것. 분석은 인터페이스(심볼, 속성, 호출 순서, 관찰한 값, 런타임 메타데이터의 이름·타입 인코딩)를 알아내는 데까지만 합니다 (NFR-020)
- 비디오 디코드/인코드 가속 (`virtio-video` 장치 타입과는 무관)
- Apple Silicon 게스트, Apple Virtualization.framework
- 호스트(QEMU) 코드 수정. 호스트 쪽은 실행 옵션 변경만 요구합니다 (§8)
- DriverKit(dext) 구현: DriverKit에는 디스플레이/프레임버퍼 패밀리가 없습니다
- 바이너리 배포와 Apple kext 서명·공증 (Q-06 v4.7: 소스만 GitHub에 공개. 바이너리 배포는 R-15·R-21 판단 뒤 다시 검토)

## 5. 기능 요구사항

우선순위는 MoSCoW(M=Must, S=Should, C=Could, W=Won't this time)입니다.

### 5.1 장치 매칭과 초기화

| ID      | 요구사항                                                                                                  | 우선 |
| ------- | --------------------------------------------------------------------------------------------------------- | ---- |
| REQ-001 | `IOPCIDevice`를 provider로 하여 `IOPCIMatch 0x10501af4`로 매칭합니다. class code로 virtio-vga/virtio-gpu-pci를 구분해 기록합니다 | M |
| REQ-002 | `IOMatchCategory IOFramebuffer`에서 `IONDRVFramebuffer`(score 20000)보다 우선하도록 probe score를 정하고, 실제로 부트 프레임버퍼를 대체하는지 검증합니다 | M |
| REQ-003 | 같은 장치에 붙는 `AppleVirtIOPCITransport`와 충돌하지 않음을 확인합니다. 충돌하면 회피 방법(매칭 조정 등)을 설계 문서에 남깁니다 | M |
| REQ-004 | `probe()`에서 장치 응답(virtio capability, feature, num_scanouts)을 확인하고, 조건을 만족하지 못하면 매칭을 거절해 `IONDRVFramebuffer`가 남게 합니다 | M |
| REQ-005 | `start()` 중 어느 단계에서 실패해도 할당한 자원을 모두 해제하고 장치를 reset한 뒤 실패를 반환합니다 | M |
| REQ-006 | `com.apple.iokit.IOGraphicsFamily`, `com.apple.iokit.IOPCIFamily` 등 의존성을 `OSBundleLibraries`에 명시합니다 | M |
| REQ-007 | `virtio-vga-gl` 장치에서도 2D 드라이버로 동작합니다. `VIRTIO_GPU_F_VIRGL`은 기본값에서 협상하지 않으며, `vvideo_3d=1`이면 REQ-080을 따릅니다(v1.5). 호스트 virgl 렌더러가 3D 미협상 게스트의 2D 명령을 처리하는지는 확인하지 못했으므로 Phase 2에서 시험합니다 (Q-13) | S |

### 5.2 virtio modern PCI 전송 계층

| ID      | 요구사항                                                                                                  | 우선 |
| ------- | --------------------------------------------------------------------------------------------------------- | ---- |
| REQ-010 | PCI vendor capability(`cfg_type` 1~5)를 순회해 common/notify/ISR/device cfg 영역의 BAR·오프셋·길이를 찾습니다. 범위가 BAR 크기를 넘으면 거절합니다. `cfg_type` 8(공유 메모리, 64비트)도 찾되, 없어도 2D 초기화는 성공합니다 (v1.5) | M |
| REQ-011 | 초기화 순서를 사양대로 지킵니다: reset → ACKNOWLEDGE → DRIVER → feature 협상 → FEATURES_OK 재확인 → 큐 설정 → DRIVER_OK | M |
| REQ-012 | `VIRTIO_F_VERSION_1`을 필수로 협상합니다. 없으면 거절합니다                                                 | M |
| REQ-013 | split virtqueue를 구현합니다. 디스크립터 테이블·avail·used 링은 `IOBufferMemoryDescriptor` + `IODMACommand`로 DMA 주소를 얻습니다 | M |
| REQ-014 | MSI-X 인터럽트를 `IOFilterInterruptEventSource`/`IOInterruptEventSource`로 처리합니다. 현재 장치는 벡터 3개(§8.1.1)이므로 config·controlq·cursorq에 하나씩 배정합니다. MSI-X를 못 쓰면 레거시 INTx + ISR로 동작합니다 | M |
| REQ-015 | 인터럽트 없이도 동작을 확인할 수 있도록 폴링 모드를 디버그 옵션으로 둡니다                               | S |
| REQ-016 | `VIRTIO_F_RING_INDIRECT_DESC`, `VIRTIO_F_RING_EVENT_IDX`는 현재 장치가 제공합니다(§8.1.1). 사용 여부는 성능 측정 후 정합니다 | C |
| REQ-017 | 장치가 `DEVICE_NEEDS_RESET`을 보고하면 장치를 reset하고 현재 모드를 다시 설정합니다                        | S |
| REQ-018 | 전송 계층은 virtio-gpu와 분리된 클래스로 둡니다 (다른 virtio 장치에 재사용할 수 있게)                     | S |

### 5.3 virtio-gpu 2D 명령

| ID      | 요구사항                                                                                                  | 우선 |
| ------- | --------------------------------------------------------------------------------------------------------- | ---- |
| REQ-020 | `VIRTIO_GPU_CMD_GET_DISPLAY_INFO`로 scanout별 활성 여부와 선호 해상도를 읽습니다                           | M |
| REQ-021 | `RESOURCE_CREATE_2D`, `RESOURCE_ATTACH_BACKING`, `SET_SCANOUT`, `TRANSFER_TO_HOST_2D`, `RESOURCE_FLUSH`, `RESOURCE_DETACH_BACKING`, `RESOURCE_UNREF`를 구현합니다 | M |
| REQ-022 | 픽셀 형식은 macOS 32bpp(ARGB8888, 바이트 순서 BGRA)에 맞는 `VIRTIO_GPU_FORMAT_B8G8R8X8_UNORM`(또는 A8 변형)을 씁니다. 색이 뒤바뀌지 않음을 화면으로 확인합니다 | M |
| REQ-023 | 모든 명령의 응답 타입을 확인합니다. `RESP_ERR_*`이면 명령 이름·인자와 함께 로그를 남기고 호출자에게 오류를 돌려줍니다 | M |
| REQ-024 | 명령 제출은 직렬화하고 응답 대기에 타임아웃을 둡니다. 타임아웃 값은 상수로 정의합니다. 3D 명령은 여러 개를 동시에 보낼 수 있고, fence가 붙은 제출에는 장치 reset을 부르는 시간 제한을 두지 않습니다 (v1.5) | M |
| REQ-025 | `VIRTIO_GPU_F_EDID`를 협상하고 `GET_EDID`로 받은 EDID를 검증(길이, 체크섬)한 뒤 `IODisplay`에 제공합니다. 적용 후 배경 저장소의 디스플레이 키가 `FFFFFFFF-…`가 아닌 고유 UUID가 되는지 확인합니다 (§2.5) | S |
| REQ-026 | 장치 config의 `events_read`에서 `VIRTIO_GPU_EVENT_DISPLAY`를 받으면 display info를 다시 읽고 모드 목록을 갱신합니다 | S |
| REQ-027 | `VIRTIO_GPU_F_VIRGL`, `VIRTIO_GPU_F_RESOURCE_BLOB`, `VIRTIO_GPU_F_CONTEXT_INIT` 등 3D/blob 관련 feature는 협상하지 않습니다. 예외는 `vvideo_3d=1`일 때의 REQ-080뿐입니다 (v1.5) | M |

### 5.4 프레임버퍼 메모리와 화면 갱신

| ID      | 요구사항                                                                                                  | 우선 |
| ------- | --------------------------------------------------------------------------------------------------------- | ---- |
| REQ-030 | 프레임버퍼는 게스트 RAM에서 할당하고(wired, page 정렬), scatter-gather 목록으로 resource에 붙입니다. 물리 연속일 필요는 없습니다 | M |
| REQ-031 | `getApertureRange()`가 현재 모드의 프레임버퍼 메모리를 돌려줍니다. WindowServer가 이 메모리에 직접 그립니다    | M |
| REQ-032 | IOFramebuffer에는 변경 영역 통지가 없으므로, 타이머로 `TRANSFER_TO_HOST_2D` + `RESOURCE_FLUSH`를 주기적으로 보냅니다. 기본 주기 60 Hz, 설정으로 바꿀 수 있습니다 | M |
| REQ-033 | 화면이 바뀌지 않을 때 전송량을 줄이기 위해 타일 단위 변경 감지(비교 또는 해시)를 둡니다. 효과는 측정 후 기본값을 정합니다 | S |
| REQ-034 | 모드 전환 시 새 resource를 만들고 `SET_SCANOUT`으로 바꾼 뒤 이전 resource를 해제합니다. 전환 중 커널 패닉이나 정지가 없어야 합니다 | M |
| REQ-035 | 드라이버가 화면을 넘겨받을 때 부팅 화면(Apple 로고·진행 막대)이 끊기지 않게 합니다. (v4.9) 첫 scanout은 검은 화면으로 열고, 호스트 표시 결함(MA-99·100) 때문에 그 직후 약 0.7초 동안 로고와 진행 막대가 사라졌다 다시 나타나는 것은 받아들입니다. (v4.12) 부팅 화면 동안에는 첫 SET_SCANOUT을 미루고 우리 화면을 VGA 메모리에 비춰 로고·진행 막대를 이어 보이고, 로그인 창 전 첫 모드 전환(또는 30초)에서 검은 화면으로 SET_SCANOUT합니다. 그 결함은 로그인 화면 직전의 검은 화면 약 0.5초로 옮겨집니다. boot-arg `vvideo_boot_hold=0`이면 v4.9 동작입니다 (v4.16) WindowServer가 부팅 때와 같은 해상도로 모드를 설정해도 그때 유지를 끝내고, 시간 초과로 끝날 때는 그린 화면을 지우지 않습니다(MA-116 결함 1, P28) (v4.17) WindowServer는 24H241에서도 시작하자마자 부팅 때와 같은 해상도로 먼저 모드를 설정하므로, 그때 끝내면 v4.12의 옮김 효과는 없어지고 부팅 중 약 0.8초 깜박임(v4.9)이 돌아옵니다. 같은 해상도 결함을 없애는 쪽을 택했습니다(WI-28.001 사용자 결정 A, MA-117) | S |
| REQ-036 | 프레임버퍼 메모리 풀의 최대 크기를 설정값으로 둡니다. 기본값은 128 MiB (Q-03 확정). 호스트 `max_hostmem`(256 MiB)을 넘지 않습니다                          | M |

### 5.5 디스플레이 모드

| ID      | 요구사항                                                                                                  | 우선 |
| ------- | --------------------------------------------------------------------------------------------------------- | ---- |
| REQ-040 | 표준 모드 목록을 제공합니다: 1024×768, 1280×800, 1280×1024, 1440×900, 1600×900, 1680×1050, 1920×1080, 1920×1200, 2560×1440, 2560×1600. 최대 해상도는 2560×1600 (Q-02 확정). 메모리 풀에 들어가지 않는 모드는 뺍니다 | M |
| REQ-041 | display info의 선호 해상도와 EDID의 모드를 목록에 추가하고, 선호 해상도를 기본 모드로 표시합니다           | S |
| REQ-042 | 시스템 설정 > 디스플레이에서 모드를 바꾸면 화면이 그 해상도로 바뀝니다 (`setDisplayMode`)                  | M |
| REQ-043 | 호스트 창 크기가 바뀌면(REQ-026) 그 크기의 모드를 동적으로 추가하고, 설정에 따라 자동 전환합니다           | C |
| REQ-044 | HiDPI(Retina) 배율 모드(예: 2560×1600을 1280×800 UI로)를 제공합니다                                        | S |
| REQ-045 | 마지막으로 선택한 모드를 다음 부팅에서 복원합니다 (macOS 디스플레이 환경설정 저장 방식과 호환)             | S |
| REQ-046 | 다중 scanout(여러 모니터)을 지원합니다. `num_scanouts`만큼 `IOFramebuffer` 인스턴스를 만듭니다               | C |

### 5.6 커서, 감마, 전원

| ID      | 요구사항                                                                                                  | 우선 |
| ------- | --------------------------------------------------------------------------------------------------------- | ---- |
| REQ-050 | `setCursorImage`/`setCursorState`를 cursorq의 `UPDATE_CURSOR`/`MOVE_CURSOR`로 구현합니다 (64×64 ARGB)      | S |
| REQ-051 | 하드웨어 커서를 쓸 수 없으면 소프트웨어 커서로 동작합니다 (드라이버가 하드웨어 커서 미지원을 보고)         | M |
| REQ-052 | `setGammaTable`은 값을 받아 저장하고 성공을 돌려줍니다 (virtio-gpu 2D에는 감마 명령이 없습니다)                | M |
| REQ-053 | 디스플레이 잠자기(현재 `displaysleep 10`분)와 깨우기 시 flush 타이머를 멈추고 재개합니다. 깨어난 뒤 잠금(로그인) 화면이 정상 표시되어야 합니다 (§8.1.3) | M |
| REQ-054 | 시스템 잠자기/깨우기 후 장치를 다시 초기화하고 모드를 복원합니다 — Q-04 확정(시스템 잠자기 사용 안 함)으로 이번 범위에서 제외. 다만 전원 상태 변경 요청에 패닉 없이 응답하는 최소 처리는 REQ-005·NFR-001 범위에서 유지합니다 | W |

### 5.7 VRAM 표시와 상태 보고

| ID      | 요구사항                                                                                                  | 우선 |
| ------- | --------------------------------------------------------------------------------------------------------- | ---- |
| REQ-060 | `IOFBMemorySize`를 프레임버퍼 메모리 풀 크기로 보고합니다                                                  | M |
| REQ-061 | `system_profiler SPDisplaysDataType`의 "VRAM (Total)"이 REQ-060 값과 같게 표시되도록 필요한 레지스트리 속성을 조사해 설정합니다. 어떤 속성을 읽는지는 아직 확인하지 못했습니다 | M |
| REQ-062 | 드라이버를 적용하면 `system_profiler SPDisplaysDataType`의 "Kernel Extension Info: No Kext Loaded" 표시가 사라지고, GPU 이름("Chipset Model")이 `Virtio GPU`로 표시됩니다 | S |
| REQ-063 | 드라이버 상태(협상한 feature, scanout 수, 현재 모드, 큐 통계, 오류 수)를 IORegistry 속성으로 공개합니다    | S |
| REQ-064 | 로그는 `os_log` 계열(또는 `IOLog`)로 남기고 수준(오류/정보/디버그)을 boot-arg 또는 Info.plist 설정으로 고릅니다 | M |

### 5.8 설치, 롤백, 도구

| ID      | 요구사항                                                                                                  | 우선 |
| ------- | --------------------------------------------------------------------------------------------------------- | ---- |
| REQ-070 | 설치 절차를 문서로 제공합니다: OpenCore `csr-active-config`(0x201) 설정, `/Library/Extensions` 설치, `kmutil load -z`로 보조 kernel collection 재생성, 재부팅 (Q-01 v1.2). OpenCore 주입 절차는 참고로 남깁니다 | M |
| REQ-071 | 롤백 절차를 문서로 제공합니다: `-vvideooff`, 안전 모드(`-x`)로 부팅 후 kext 삭제·`kmutil` 재생성, Recovery `kmutil trigger-panic-medic`, SIP 원복, 호스트 디스크 스냅샷 복원 | M |
| REQ-072 | 드라이버를 끄는 boot-arg(예: `-vvideooff`)를 둡니다. 이 값이 있으면 `probe()`에서 거절합니다                  | M |
| REQ-073 | 개발 중 빠른 반복을 위한 `kmutil load` 방식 절차를 문서화합니다 — Q-01 확정(OpenCore 주입만, SIP 유지)으로 이번 범위에서 제외 | W |
| REQ-074 | `tools/`에 상태 조회 CLI를 둡니다 (IORegistry 속성 읽기만, user client 없음). Venus 인터페이스는 REQ-085로 따로 둡니다 (v1.5) | C |
| REQ-075 | `scripts/collect-env.sh`로 적용 전/후 환경을 같은 형식으로 수집합니다                                       | M |

### 5.9 Venus 전송과 게스트 Vulkan (선택, 기본 꺼짐, v1.5)

| ID      | 요구사항 | 우선 |
| ------- | -------- | ---- |
| REQ-080 | `vvideo_3d=1`이고 VIRGL·RESOURCE_BLOB·CONTEXT_INIT·hostmem이 모두 있을 때만 3D feature를 협상합니다. 하나라도 없으면 2D로 동작합니다 | M |
| REQ-081 | capset을 읽고 Venus capset이 있을 때만 3D 인터페이스를 공개합니다 | M |
| REQ-082 | 컨텍스트 생성·해제와 명령 제출을 구현합니다. 3D가 2D 화면 전송을 막지 않도록 큐 자원을 예약합니다 | M |
| REQ-083 | HOST3D blob의 생성·매핑·해제를 구현합니다. 사용자 매핑을 먼저 해제한 뒤 호스트 매핑을 해제합니다 | M |
| REQ-084 | 컨텍스트·ring별 fence timeline과 대기를 구현합니다 | M |
| REQ-085 | 사용자 공간 인터페이스를 제공하고 버전을 조회할 수 있게 합니다 | M |
| REQ-086 | 프로세스 종료와 장치 reset 때 컨텍스트·resource·매핑을 모두 회수합니다. 2D 화면은 복구합니다 | M |
| REQ-087 | Mesa Venus를 macOS에서 빌드해 `vulkaninfo`와 오프스크린 렌더링을 실행합니다 | S |
| REQ-088 | 상태 조회 속성(협상 여부, 컨텍스트·blob 수, 창 사용량, 제출·완료·오류 수)을 공개합니다 | S |

### 5.10 Metal 드라이버 (선택, 기본 꺼짐, v2.0)

설계는 P9 조사 뒤 `docs/METAL-DESIGN.md`에 씁니다. 아래 문장 중 클래스 구조를 정하는 부분은 P9 결과에 따라 바꿀 수 있고, 바꿀 때는 변경 이력에 남깁니다.

| ID      | 요구사항 | 우선 |
| ------- | -------- | ---- |
| REQ-090 | `vvideo_metal=1`이고 3D(REQ-080)가 협상됐을 때만 Metal용 `IOAccelerator` 서비스를 공개합니다. 하나라도 없으면 공개하지 않고 0.9.3과 같이 동작합니다 | M |
| REQ-091 | `IOAccelerator`를 상속한 서비스를 PCI 장치(`IOPCIDevice`, `0x10501af4`)에 `IOMatchCategory IOAccelerator`로 매칭하고, 속성 `MetalPluginName`(번들 이름)과 `MetalPluginClassName`(진입 클래스)을 둡니다. Metal.framework는 `{IOProviderClass = IOAccelerator}` 게시 알림으로 서비스를 찾고 이 두 속성을 읽습니다(v2.4, METAL-ANALYSIS MA-08~10·13, METAL-DESIGN §2) | M |
| REQ-092 | K2로 확정합니다(v2.6, 사용자 결정 "K2로 확정"): 번들의 진입 클래스는 `_MTLDevice` 하위 클래스이고 `-initLimits`를 재정의해 한계값을 채우며, GPU 작업은 0.9.3의 Venus user client로 보내고, 커널의 Metal 서비스는 user client를 모두 거절합니다. `MTLIOAccelDevice` + 커널 user client type 5(K1')는 쓰지 않습니다(METAL-ANALYSIS MA-32·33). `IOAcceleratorFamily2` 하위 클래스(K1)는 쓰지 않습니다. 어느 쪽이든 NFR-014의 입력 검증·접근 제한·자원 회수를 지킵니다 | M |
| REQ-093 | 허용한 프로세스에서 `MTLCreateSystemDefaultDevice()`와 `MTLCopyAllDevices()`가 이 장치를 돌려줍니다. 이름은 `Virtio GPU`이고, 기능 조회(`supportsFamily:` 등)는 실제로 구현한 범위만 참으로 답합니다 | M |
| REQ-094 | M7에서는 Metal 장치를 허용한 프로세스에만 보여 줍니다(Q-19). 허용 판단은 진입 클래스의 `+allocWithZone:`에서 환경 변수 `VVMETAL_ENABLE=1`과 OS 빌드(NFR-022)로 하고, 아니면 다른 호출 없이 `nil`을 돌려줍니다. `-initWithAcceleratorPort:`에서 거절하지 않습니다(v2.4, MA-17·18). WindowServer와 다른 프로세스에는 지금과 같이 Metal 장치가 없습니다 | M |
| REQ-095 | `MTLBuffer`를 만들고(`StorageModeShared`, `StorageModePrivate`), CPU에서 `contents`로 읽고 쓰고, 해제합니다. 크기 상한을 두고 상한을 넘으면 `nil`을 돌려줍니다 | M |
| REQ-096 | `MTLCommandQueue`, `MTLCommandBuffer`의 `commit`, `waitUntilCompleted`, `addCompletedHandler:`, `status`, `error`를 구현합니다. GPU 오류와 장치 손실은 `MTLCommandBufferStatusError`와 오류 코드로 알립니다 | M |
| REQ-097 | blit 인코더의 `copyFromBuffer:…toBuffer:…`와 `fillBuffer:range:value:`를 구현합니다 | S |
| REQ-098 | `newLibraryWithData:`·`newLibraryWithURL:`(metallib)와 `newLibraryWithSource:`로 라이브러리를 만들고 `newFunctionWithName:`으로 함수를 얻습니다. 라이브러리·함수 객체 생성과 소스 컴파일(`MTLCompilerService`)은 Metal 자체 경로에 맡기고, 드라이버는 파이프라인을 만들 때 함수 객체의 AIR 비트코드를 받아 변환합니다(v2.7, METAL-ANALYSIS MA-36). AIR을 받는 비공개 선택자가 없으면 장치를 만들지 않습니다(NFR-022) | M |
| REQ-099 | `newComputePipelineStateWithFunction:error:`와 compute 인코더(`setBuffer:offset:atIndex:`, `setBytes:length:atIndex:`, `setThreadgroupMemoryLength:atIndex:`, `dispatchThreadgroups:`, `dispatchThreads:`)를 구현합니다 | M |
| REQ-100 | AIR(metallib) → SPIR-V 변환기를 이 저장소에 직접 작성합니다. M7 범위는 compute 셰이더의 부분집합(정수·실수 산술, 비교·선택, 분기·반복, 장치·threadgroup 메모리 버퍼, 스레드 위치 내장 변수, threadgroup barrier)입니다. 지원 범위는 설계 문서의 표로 관리합니다 | M |
| REQ-101 | 변환기가 지원하지 않는 기능이나 잘못된 metallib를 만나면 파이프라인 생성이 `nil`과 원인을 담은 `NSError`로 끝납니다. 잘못된 SPIR-V를 장치에 보내지 않습니다. 변환 결과의 검증은 시험에서 `spirv-val`로 합니다(기준 커널, 흐름 모양, 무작위 입력에서 성공한 결과). 실행 중에는 검증기를 쓰지 않습니다(v2.9, 사용자 결정 "시험 때만 검증": 게스트 앱은 Metal을 거치지 않고도 Venus Vulkan으로 임의 SPIR-V를 보낼 수 있어 실행 중 검증은 호스트 보호가 아니라 변환기 결함 대비일 뿐임). LLVM 비트코드 리더 안의 충돌은 NFR-019를 따릅니다 | M |
| REQ-102 | 프로세스 종료, 장치 손실, 장치 reset 때 Metal 쪽 자원(Vulkan 객체, blob, 컨텍스트)을 모두 회수하고 2D 화면과 다른 프로세스의 Vulkan은 계속 동작합니다 | M |
| REQ-103 | Metal 상태(장치를 만든 프로세스 수, 장치 수, 파이프라인 생성 성공·실패 수, 제출·완료·오류 수)를 조회할 수 있습니다. 커널 값은 IORegistry 속성으로, 번들 값은 허용 프로세스가 남기는 로그 요약(os_log, category `stats`)으로 공개하고 `scripts/metal-stats.sh`로 모아 봅니다(v2.8, 사용자 결정 "로그 기반 조회") | S |
| REQ-110 | WindowServer가 이 Metal 장치로 화면을 합성합니다(Sequoia 배경, 투명 효과). 켬 조건은 REQ-116 | S (P15 뒤 확정, v3.5) |
| REQ-111 | 렌더 파이프라인(정점·조각 셰이더), 렌더 패스, 렌더 인코더 | M (M9 1단계 P15, v3.5) |
| REQ-112 | 텍스처, 샘플러, IOSurface 공유 | M (M9 1단계 P15, v3.5) |
| REQ-113 | `CAMetalLayer`·drawable로 화면에 그리기 | S (P15 뒤 확정, v3.5) |
| REQ-114 | 성능 목표(M7은 측정·기록만, NFR-023) | W |
| REQ-115 | (v3.0) WindowServer가 Metal 장치를 쓰는 경로를 조사해 METAL-ANALYSIS에 기록합니다: WindowServer·QuartzCore가 장치에 부르는 Metal API와 비공개 인터페이스, 요구하는 기능 조회(`supportsFamily:` 등)와 한계값, 커널 user client type 0·4의 역할과 호출 규약(MU-14), IOSurface와 화면 출력의 연결 방식, 장치를 쓰다 실패할 때 WindowServer의 동작. 근거 원칙은 NFR-020을 따릅니다 | M |
| REQ-116 | (v3.0) WindowServer에 장치를 보여 주는 것은 따로 켜는 조건(Q-22 확정: boot-arg `vvideo_metal_ws=1`, 이름은 P14 설계에서 확정. 커널이 서비스 속성으로 알리고 번들이 읽음)이 있을 때만입니다. 그 조건이 없으면 장치 공개 범위는 M7(REQ-094)과 같습니다 | M |
| REQ-117 | (v3.0) WindowServer가 이 장치로 합성하다 실패해도 사용자가 화면과 로그인을 되찾을 수 있습니다: 켬 조건을 끄고 재부팅하면 M7과 같이 동작하고, 로그인할 수 없을 때는 SSH로 번들이나 켬 조건을 지우는 절차와, 호스트에 둔 overlay 사본으로 되돌리는 절차가 있습니다(v3.2: 이 시험 환경에서는 Recovery가 부팅되지 않아 제외, 2026-12-05 사용자 결정 "Recovery 제외", WI-14.001). 실행 중 2D로 스스로 물러날 수 있는지는 P14에서 조사합니다 | M |
| REQ-118 | (v3.0) 변환기가 WindowServer가 쓰는 셰이더를 변환합니다: 정점·조각 진입점, `half`·16비트 정수, 수학 내장 함수, 텍스처 읽기·샘플링 등. 범위는 P14에서 WindowServer 셰이더를 관찰해 설계 문서의 표로 정합니다 | M (P15는 SkyLight가 실제로 쓰는 셰이더부터, v3.5) |
| REQ-119 | (v3.0) 기능 조회(`supportsFamily:`, `supportsFeatureSet:`, 한계값)를 구현한 범위에 맞게 답합니다. WindowServer가 요구하는 패밀리가 구현 범위보다 넓으면 P14 결정 자료에 적습니다 | S |
| REQ-120 | (v3.0) compute 실용화 항목(원자 연산, SIMD 그룹 함수, Finder로 연 앱의 허용 방식, 번들 배포 묶음)은 WindowServer에 필요한 것만 M8·M9에서 하고 나머지는 뒤로 미룹니다(Q-25). (v4.11) 원자 연산과 SIMD 그룹 함수는 Venus 장치가 지원하는 것만 P27에서 변환기에 넣습니다. 지원하지 않는 것은 REQ-101대로 이름을 담아 거절합니다. Finder 허용은 REQ-125, 배포 묶음은 REQ-124 | S |
| REQ-121 | (v4.5) VM의 시스템 설정에 설정 패널을 두어 WindowServer 켬 조건(`vvideo_metal_ws=1`과 AMFI 해제)을 켜고 끌 수 있게 합니다. 기본은 꺼짐(M7)이고, 켤 때는 위험(AMFI 해제로 시스템 전체 코드 서명 검사가 꺼짐, 재부팅 필요)을 알리고 관리자 인증을 받습니다. 바꾼 설정은 재부팅 뒤 적용됩니다. (v4.6) 패널에는 스위치만이 아니라 자세한 설명(하는 일, 되는 것과 안 되는 것, 위험, 사전 조건과 지금 상태)과 문제가 생겼을 때 M7로 되돌리는 방법(패널에서 끄기, 호스트 복구 스크립트 REQ-122, 호스트 디스크 사본)을 함께 보여 줍니다 | S |
| REQ-122 | (v4.5) WindowServer 켬 조건에서 로그인할 수 없을 때를 위해, 호스트에서 SSH로 VM에 접속해 켬 조건을 끄고(M7 상태) 재부팅하는 스크립트를 제공합니다(REQ-117의 절차를 자동화). 암호는 스크립트에 두지 않고 실행할 때 입력받습니다 | S |
| REQ-123 | (v4.6) 창 크기 자동 전환 에이전트(REQ-043)가 시스템 설정 > 일반 > 로그인 항목 및 확장 프로그램에 "vvresize"가 아니라 "VirtioVGA Dynamic Resize"로 표시됩니다 | S |
| REQ-124 | (v4.8) 공개 릴리스용 배포 묶음(kext pkg, Metal 번들, 설치 스크립트, 제3자 고지, 설치 안내, 파일별 sha256)을 만드는 스크립트를 둡니다. 묶음에는 개인 경로·VM 식별값·Apple 셰이더 덤프가 들어가지 않습니다. 릴리스에 첨부하는 것은 R-15·R-21에 대한 사용자 판단 뒤입니다 (v4.16) SIP가 켜진 새 VM에서도 설치 안내대로 하면 pkg 설치가 실패로 끝나지 않습니다(MA-116 결함 2, P28) | S |
| REQ-125 | (v4.11) `VVMETAL_ENABLE=1` 없이 Finder로 연 앱에도 사용자가 고른 경우에 한해 Metal 장치를 보여 줍니다. 방식은 Q-28로 정하고, 허용 판단은 REQ-094와 같이 `+allocWithZone:`에서 다른 호출 없이 합니다. WindowServer와 시스템 프로세스는 허용 목록에 있어도 장치를 만들지 않습니다(켬 조건은 REQ-116). 허용 상태를 조회할 수 있고, 끄는 방법을 문서에 둡니다 | S |
| REQ-126 | (v4.11) 설치 도구(`tests/metal/p10-overlay.sh`, `scripts/metal-bundle.sh`)가 드라이버를 끈 부팅(`-vvideooff`)에서도 시험 VM(overlay)을 알아보고, 원본 VM에서는 계속 거절합니다 | C |
| REQ-127 | (v4.11) 새 macOS 빌드(Q-29)에서 M7·WindowServer 경로가 쓰는 비공개 인터페이스를 NFR-020의 방법으로 비교하고, 지원 빌드를 넓힐지 판단 자료를 냅니다. 빌드 판정(NFR-022)은 사용자 결정 뒤에만 바꿉니다 | S |
| REQ-128 | (v4.16) 드라이버와 Metal 번들을 macOS 13.7.8 `22H730`, 14.8.9 `23J631`, 15.8.3 `24H241`, 26.7.3 `25G342`(x86_64)에서 동작하게 합니다(Q-05 v4.15). 산출물은 배포 대상 13.0 한 벌이고 빌드별 차이는 실행 중에 판단합니다. 큰 장애로 막히는 빌드는 Q-31로 정합니다 | S |
| REQ-129 | (v4.16) WindowServer 켬 조건의 모드 전환에서 임시 버퍼를 만들지 못해도(커널 창 몫, MA-115) 명령 버퍼를 버리지 않고 제출합니다 | S |
| REQ-130 | (v4.20) WindowServer 합성 켬 조건을 지원 빌드 가운데 켬 조건 시험(부트 로고, 로그인, 모드 전환, 잠자기)을 통과한 빌드에 엽니다(Q-30 C). 시험은 디버그 번들과 시험 표시가 있을 때만 목록 밖 빌드에서 할 수 있고, 허용 목록은 사용자 결정으로만 늘립니다 | S |
| REQ-131 | (v4.20) 켬 조건에서 임시 버퍼 매핑 실패(`vkMapMemory -5`, 커널 창 몫)를 측정하고 줄이며, 한 프레임의 Venus 왕복·복사 시간을 v0.14.0보다 나빠지지 않게 줄입니다. 호스트(QEMU) 수정과 `hostmem` 변경은 사용자 결정으로만 합니다 | S |
| REQ-132 | (v4.20) 허용한 앱이 기대하는 Metal 동작을 보강합니다: 근거 있는 `supportsFamily:` 응답, 파이프라인 reflection, 나누어떨어지지 않는 `dispatchThreads:`, 검증 레이어에서 장치가 빠지는 문제 조사(MU-17). 실제로 못 하는 기능은 있다고 답하지 않습니다 | S |
| REQ-133 | (v4.20) 남은 결함과 유지보수: 큰 HiDPI 모드 뒤 1:1 모드가 목록에서 사라지는 문제(MA-95), 13·14 기본 장치 조건(MA-125), 26 VM의 S3 깨우기(MA-121)를 조사해 고치거나 알려진 한계로 정하고, 새 macOS 빌드를 더하는 절차(덤프·비교·회귀)를 스크립트로 둡니다 | C |
| REQ-134 | (v4.25) 14·26에서 가끔 나는 종료·재시작 멈춤(`AppleSMC`, MA-144)의 빈도를 재고, VM 구성(`VirtualSMC`, QEMU `isa-applesmc`)별로 비교해 대응을 정합니다. 시험은 사본에서만 하고 사용자 VM 설정은 사용자 결정으로만 바꿉니다 | S |
| REQ-135 | (v4.25) GPU 작업 하나의 완료를 기다리는 시간(약 10 ms, §2.7-9)을 줄입니다: 완료를 바로 알리는 QEMU 11 이상을 비교해 사용 여부를 사용자가 정하고, 13·14의 커널 폴링과 번들의 대기를 줄입니다. 쉴 때의 CPU 사용을 늘리지 않습니다 | S |
| REQ-136 | (v4.25) 허용한 앱에서 거절되는 기능을 더합니다: BC 압축 텍스처, 큐브 배열, texture buffer, 깊이 clamp, 선 채우기, MSAA, 가림 질의, 병렬 렌더 인코더, argument buffer(Tier 1). 장치가 실제로 되는 범위만 지원한다고 답합니다 | S |
| REQ-137 | (v4.25) 제거 스크립트와 설정 패널을 지원 빌드에서 끝까지 점검하고, 새 macOS 빌드를 점검해 더하며, 바이너리 배포 여부를 다시 검토합니다 | C |
| REQ-138 | (v4.31) macOS 26(26.7.3·26.7.4)에서 WindowServer 합성을 켰을 때의 충돌(MA-142·151)을 재현 빈도로 재고 15와의 합성 경로 차이를 관찰로 좁힌 뒤, 드라이버 쪽 대응으로 충돌이 없어지면 켬 조건 시험을 거쳐 합성 허용 빌드에 더합니다(Q-40). Apple 코드를 고치거나 디컴파일하지 않습니다 | S |
| REQ-139 | (v4.31) 허용한 앱에서 거절되는 남은 기능을 쓰임 조사로 고른 범위에서 더합니다(Q-41): 카운터, 간접 명령 버퍼, 함수 테이블, ASTC·3D BC·`Depth24Unorm_Stencil8`, 뷰포트 여러 개·층마다 그리기·테셀레이션. 장치가 지원하는 범위만 지원한다고 답합니다 | S |
| REQ-140 | (v4.31) 투명 효과(Dock 흐림, 메뉴 막대 투명, AC-20)의 구현 가능성을 NFR-020 안의 새 근거로 다시 판정하고(Q-42), 근거가 있으면 프로토타입을 만들며 없으면 알려진 한계로 확정합니다. 바이너리 분석이 필요하면 이 저장소에서는 하지 않고 별도 프로젝트 OSX-VirtioMETAL2로 구성합니다(라이선스 변경 필요, 사용자 지시) | C |

## 6. 비기능 요구사항

| ID      | 분류     | 요구사항                                                                                        |
| ------- | -------- | ----------------------------------------------------------------------------------------------- |
| NFR-001 | 안정성   | 24시간 연속 사용(일반 데스크톱 작업, 동영상 재생)에서 커널 패닉 0회                             |
| NFR-002 | 안정성   | 모드 전환 100회 반복에서 패닉·화면 정지 0회, 메모리 누수 없음(`zprint`/IORegistry 통계로 확인) |
| NFR-003 | 안정성   | kext 교체는 재부팅으로 합니다 (`kmutil load -z -p` 후 재부팅). 화면을 맡은 동안의 언로드는 지원하지 않습니다 (v1.3, WI-5.003) |
| NFR-004 | 성능     | 1920×1080 60 Hz flush에서 게스트 CPU 사용률 증가분을 측정해 기록합니다. 목표: 한 코어의 10% 이하 (측정 후 조정) |
| NFR-005 | 성능     | 마우스 이동·창 드래그 시 체감 지연이 현재(IONDRV)보다 나쁘지 않습니다. 녹화로 비교합니다              |
| NFR-006 | 보안     | 호스트가 준 값(응답 길이, `num_scanouts` ≤ 16, EDID 길이 ≤ 1024, 해상도 상한)을 모두 범위 검사합니다 |
| NFR-007 | 보안     | user client를 만들지 않습니다. 만들어야 하면 entitlement 검사와 입력 검증을 함께 설계합니다. `vvideo_3d=1`일 때만 하나를 만들고 NFR-014를 따릅니다 (v1.5) |
| NFR-008 | 호환성   | 대상 macOS 15.x, 시험 기준 15.8.3(24H241). macOS 14 이하는 지원하지 않습니다 (Q-05 확정) (v4.16) P28에서 대상을 13.7.8·14.8.9·15.8.3·26.7.3(REQ-128)으로 넓힘. 시험 기준은 15.8.3 그대로 |
| NFR-009 | 호환성   | Lilu/WhateverGreen이 로드된 상태에서 충돌하지 않습니다. WhateverGreen이 이 장치를 건드리는지 확인합니다 |
| NFR-010 | 유지보수 | 커널 의존 없는 로직(모드 계산, EDID 파싱, 타일 비교, virtqueue 인덱스 계산)은 사용자 공간 단위 테스트로 검증합니다 |
| NFR-011 | 유지보수 | 매직 넘버를 두지 않습니다. virtio/virtio-gpu 상수는 사양 절 번호를 주석으로 단 헤더에 모읍니다      |
| NFR-012 | 라이선스 | GPL 코드(Linux virtio-gpu, QEMU)를 복사하지 않습니다. 동작 이해용 참고만 하고 출처를 문서에 남깁니다 |
| NFR-013 | 관찰성   | 패닉 시 원인을 찾을 수 있도록 `keepsyms=1` 유지, 주요 상태 전이를 로그로 남깁니다                 |
| NFR-014 | 보안 | 모든 입력과 장치 응답을 검증하고 개수·크기·메모리 상한을 둡니다. root 또는 콘솔 사용자만 쓸 수 있습니다. 다른 컨텍스트의 resource에는 접근할 수 없습니다 |
| NFR-015 | 호환성 | `vvideo_3d`가 꺼져 있으면 feature 협상과 2D 동작이 0.9.1과 같습니다 |
| NFR-016 | 안정성 | 24시간 반복 시험에서 패닉 0, 장치 reset 0, 자원 누수 0 (2026-12-02 사용자 결정: 이번 M5 시험은 12시간으로 진행) |
| NFR-017 | 라이선스 | Venera·NullMoth 코드를 쓰지 않습니다. 참고한 자료를 문서에 남깁니다 |
| NFR-018 | 호환성 | `vvideo_metal`이 꺼져 있으면 2D와 게스트 Vulkan 동작이 0.9.3과 같습니다 (v2.0) |
| NFR-019 | 보안 | Metal 번들과 변환기는 metallib·인자·크기를 모두 검증합니다. 변환기의 우리 코드(비트코드 래퍼 검증, 내부 표현 옮기기, 구조화, 생성)는 무작위 입력 시험에서 충돌이 없어야 합니다. LLVM 비트코드 리더는 망가진 입력에 견고하지 않아 호출 프로세스가 죽을 수 있으며, 이 충돌은 입력을 준 앱 프로세스 안에 한정되므로(커널·호스트·다른 앱 영향 없음) 비율을 측정해 기록합니다 (v2.0, v2.9 범위 조정: 사용자 결정 "범위 조정과 기록") |
| NFR-020 | 라이선스 | Apple 비공개 인터페이스는 공개 심볼, `Info.plist`, SDK 헤더, 실행 중 관찰한 호출·값, Objective-C 런타임 메타데이터(공개 런타임 API로 읽은 클래스·프로토콜·메서드·ivar의 이름과 타입 인코딩, v2.5)만 근거로 독자 분석합니다. 디컴파일 코드를 옮기지 않고 Venera·NullMoth 자료를 보지 않습니다. 분석 근거와 방법을 `docs/METAL-ANALYSIS.md`에 남깁니다. 법적 허용 범위의 판단은 사용자가 합니다 (v2.0) (v3.3) 우리 코드가 응답을 바꿔 가며 상대 프로세스(WindowServer 등)의 반응을 관찰하는 실험(블랙박스 실험)도 "실행 중 관찰한 호출·값"에 넣습니다. 실험에서 정한 응답 값과 관찰한 반응을 함께 기록하고, 응답 값은 근거(관찰·공개 헤더) 또는 "실험 값"임을 밝힙니다. Apple 코드의 디스어셈블·디컴파일은 계속 하지 않습니다 |
| NFR-021 | 라이선스 | 변환기와 번들이 쓰는 외부 라이브러리는 MIT와 함께 배포할 수 있는 라이선스(MIT, BSD, Apache-2.0, Apache-2.0 with LLVM exception)만 씁니다. GPL·LGPL은 쓰지 않습니다 (v2.0) |
| NFR-022 | 호환성 | Metal 기능은 macOS 15.8.3 `24H241` x86_64에서만 켭니다. 다른 빌드에서는 비공개 인터페이스가 다를 수 있으므로 번들이 장치를 만들지 않고 이유를 기록합니다 (v2.0) (v4.15) WI-27.010 결정으로 P28에서 13·14·15·26으로 넓힘. 그때까지는 `24H241`만 (v4.16) P28에서 네 빌드의 목록으로 판정(REQ-128) |
| NFR-023 | 성능 | M7은 성능 목표를 두지 않고 기준 compute 커널의 실행 시간을 CPU·Vulkan 직접 실행과 비교해 기록합니다 (v2.0) |
| NFR-024 | 유지보수 | metallib 파서와 변환기는 커널·Metal에 의존하지 않는 코드로 두고 사용자 공간 단위 시험(ASan·UBSan)으로 검증합니다. 변환 결과는 `spirv-val`로 검증합니다 (v2.0) |
| NFR-025 | 안정성 | (v3.0) WindowServer에 장치를 보여 주는 시험은 시험용 VM(SIP 0x203 overlay)에서만 하고, 시험 전에 REQ-117의 복구 경로가 동작하는지 먼저 확인합니다. 원본 VM과 기본 설치는 v0.10.0(M7)과 같이 동작합니다 |
| NFR-026 | 성능 | (v3.0) M8에서는 성능 목표를 두지 않고 측정합니다(합성 한 프레임의 GPU 왕복 수와 시간, WindowServer CPU). 목표는 M8 결정 때 정합니다(Q-24). QEMU의 10 ms 완료 확인 주기(§2.7-9)는 호스트 코드를 고치지 않는다는 원칙(§4.2) 안에서 다룹니다 |

## 7. 기술 제약과 설계 방침

1. **kext만 가능합니다.** DriverKit에는 `IOFramebuffer`에 해당하는 패밀리가 없습니다. 서드파티 디스플레이 드라이버는 `IOGraphicsFamily`의 `IOFramebuffer`를 상속하는 kext로 만듭니다. `IOGraphicsFamily`(599)는 현재 게스트에 로드되어 있습니다.
2. **전송 계층은 직접 구현합니다 (Q-07 확정).** `AppleVirtIOTransport`는 비공개 API라 헤더가 없고 macOS 업데이트에 따라 바뀔 수 있습니다. 공개 API인 `IOPCIDevice`만 씁니다.
3. **로드 방식** (v2.3 추가: Metal 번들 시험은 시험용 VM에서만 SIP 0x203, Q-18): SIP가 켜져 있으므로 서명 없는 kext를 `kmutil load`로 올릴 수 없습니다. OpenCore 주입은 SIP를 켠 채로 쓸 수 있습니다. **개발과 설치 모두 OpenCore `Kernel > Add` 주입만 씁니다 (Q-01 확정).** 시험할 때마다 재부팅이 필요합니다. SIP는 바꾸지 않습니다.
   - **2026-11-24 변경 (v1.1)**: T-04 확정으로 OC 주입만으로는 프레임버퍼 kext를 올릴 수 없습니다. `/Library/Extensions` 설치(보조 kernel collection)와 SIP 부분 해제(`CSR_ALLOW_UNTRUSTED_KEXTS` 0x1 + `CSR_ALLOW_UNAPPROVED_KEXTS` 0x200)를 시험합니다 (Q-01).
4. **빌드 도구**: Xcode 26.3에 kext 프로젝트 템플릿이 남아 있는지 확인하지 못했습니다. Phase 0에서 확인하고, 없으면 `xcrun clang -mkernel` 기반 Makefile을 씁니다. 대상 SDK는 설치된 `MacOSX26.2.sdk`, 배포 대상(`MACOSX_DEPLOYMENT_TARGET`)은 15.0입니다.
5. **디버깅**: QEMU gdbstub(`-s`)와 빌드 24H241용 KDK로 소스 수준 디버깅을 합니다. KDK는 Apple Developer 사이트에서 사용자가 받아 설치합니다 (sudo 필요).
6. **화면 갱신 방식**: virtio-vga는 virtio-gpu 드라이버가 `SET_SCANOUT`을 하면 VGA(BAR0) 출력을 멈춥니다. 따라서 BAR0을 계속 쓰는 방식은 해상도 제약(§2.6)을 풀지 못하며, 게스트 RAM backing + 주기 flush 방식을 씁니다.

## 8. 호스트(QEMU) 쪽 요구사항

호스트 설정은 이 프로젝트가 수정하지 않습니다. 다음 조건을 사용자가 맞춥니다.

### 8.1 현재 호스트 설정 (2026-11-23 사용자 제공)

| 항목          | 값                                                                                  |
| ------------- | ----------------------------------------------------------------------------------- |
| QEMU          | 10.0.13                                                                             |
| `-device`     | `qemu-xhci,id=xhci`, `usb-kbd,bus=xhci.0`, `usb-tablet,bus-xhci.0`(아래 참고), `usb-ehci,id=ehci`, `isa-applesmc`, `ich9-intel-hda`, `ich9-ahci`, `virtio-vga` |
| 디스플레이 장치 | `virtio-vga` 속성 지정 없음 → 아래 기본값을 그대로 씁니다 |
| 디스플레이 백엔드 | GTK (`-display gtk`). 사용자 보고: `-display gtk,gl=on`으로 바꾸면 `virtio-vga-gl`을 쓸 수 있습니다 |

해석:

- 속성을 지정하지 않았으므로 virtio-gpu 기본값 `xres=1280`, `yres=800`이 적용됩니다. **게스트의 1280×800 고정 해상도(§2.3)는 이 기본값 때문입니다** (사용자가 준 `help` 출력으로 확인).

#### 8.1.1 `virtio-vga` 기본값 중 드라이버 설계와 관련된 것 (QEMU 10.0.13, `qemu-system-x86_64 -device virtio-vga,help`)

| 속성             | 기본값          | 설계 영향                                                                                   |
| ---------------- | --------------- | ------------------------------------------------------------------------------------------- |
| `xres` / `yres`  | 1280 / 800      | 장치가 알려 주는 선호 해상도. REQ-041의 기본 모드가 됩니다                                    |
| `edid`           | on              | `VIRTIO_GPU_F_EDID`가 제공됩니다. REQ-025를 바로 시험할 수 있습니다                               |
| `max_outputs`    | 1               | scanout 1개. 다중 모니터(REQ-046)는 호스트 설정 변경 없이는 시험할 수 없습니다                  |
| `max_hostmem`    | 268435456 (256 MiB) | 호스트 쪽 resource 메모리 상한으로 보입니다(확인 필요). 128 MiB 풀(REQ-036)과 2560×1600 버퍼(16 MiB)는 이 안에 들어갑니다 |
| `blob`           | off             | blob resource 없음. REQ-027(협상 안 함)과 맞습니다                                              |
| `disable-legacy` | auto            | PCIe 슬롯이라 legacy 인터페이스가 꺼지는 것으로 보입니다. modern 전송만 구현합니다(REQ-010~012) |
| `disable-modern` | off             | modern 인터페이스 사용 가능                                                                  |
| `indirect_desc`  | on              | `VIRTIO_F_RING_INDIRECT_DESC` 제공 (REQ-016)                                                |
| `event_idx`      | on              | `VIRTIO_F_RING_EVENT_IDX` 제공 (REQ-016)                                                    |
| `packed`         | off             | packed virtqueue 없음. split virtqueue만 구현합니다 (REQ-013)                                  |
| `vectors`        | 3               | MSI-X 벡터 3개 — config 변경 1 + controlq 1 + cursorq 1로 배정할 수 있습니다 (REQ-014)          |
| `page-per-vq`    | off             | notify 영역에서 큐마다 `queue_notify_off × notify_off_multiplier`로 주소를 계산합니다          |
| `queue_reset`    | on              | `VIRTIO_F_RING_RESET` 제공. 이번 범위에서는 쓰지 않습니다                                     |
| `ioeventfd`      | off             | 호스트 성능 관련. 게스트 드라이버 동작에는 영향 없음                                         |

#### 8.1.2 `virtio-vga-gl` (`-display gtk,gl=on`)에 대한 판단

- `virtio-vga-gl`은 호스트 쪽에 virgl 3D 렌더러를 켠 장치입니다. 게스트가 3D를 쓰려면 게스트 안에 **virgl 명령을 만들어 내는 3D 드라이버**가 있어야 합니다. Linux는 Mesa(virgl Gallium 드라이버)가 그 역할을 하지만, macOS에는 해당 드라이버가 없습니다. macOS 앱은 Metal을 쓰므로, Metal 드라이버(비공개 `IOGPUFamily`·Metal 드라이버 번들 인터페이스)를 새로 만들어 virgl/Venus 명령으로 번역해야 합니다. 이 작업의 가능성과 규모는 확인하지 못했고, 이번 2D 드라이버의 범위를 크게 넘습니다.
- 따라서 **`virtio-vga-gl`로 바꿔도 이 드라이버만으로는 게스트에 Metal 장치가 생기지 않고 Sequoia 배경 문제(§2.5.2)도 그대로입니다.**
- 호스트 `gl=on`은 호스트 화면 출력에 GPU를 쓰므로 호스트 쪽 표시 성능에는 도움이 될 수 있습니다(측정하지 않음).
- 1차 개발·시험 장치는 현재 쓰고 있는 `virtio-vga`로 하고, `virtio-vga-gl`은 호환성 시험 대상(REQ-007)으로 둡니다 (Q-13 확정).
- 현재 `virtio-vga`는 3D가 없는 장치이므로 HST-001을 만족합니다.
- GTK 백엔드는 창 크기가 바뀌면 QEMU에 새 표시 크기를 알립니다. 이것이 게스트에 `VIRTIO_GPU_EVENT_DISPLAY`로 전달되는지는 Phase 1~3에서 확인합니다 (REQ-026, REQ-043).
- 제공된 목록의 `usb-tablet,bus-xhci.0`은 `bus=xhci.0`의 오타로 보입니다. 옮겨 적을 때 생긴 오타일 수 있으며 이 프로젝트와는 관계없습니다.
- 드라이버 개발에 당장 필요한 호스트 변경은 없습니다. HST-002(선호 해상도), HST-005(gdbstub)는 해당 Phase에서 필요할 때 사용자가 추가합니다.


#### 8.1.3 전원·잠금 동작 (2026-11-23 사용자 답변과 `pmset -g`, `sysadminctl -screenLock status`)

| 항목                 | 값                                                                       |
| -------------------- | ------------------------------------------------------------------------ |
| 시스템 잠자기        | 사용자 답변: 사용하지 않음. 단 `pmset`의 `sleep` 값은 1(분)입니다 (R-09)    |
| 디스플레이 잠자기    | `displaysleep 10` (10분)                                                 |
| 화면 잠금            | `screenLock delay is immediate` — 디스플레이가 꺼지면 바로 잠깁니다         |
| 사용자 보고          | 일정 시간 후 로그인 화면으로 전환됩니다                                    |

해석: "일정 시간 후 로그인 화면"은 디스플레이 잠자기(10분) 뒤 즉시 잠금이 걸리는 동작으로 보입니다. 따라서 드라이버는 시스템 잠자기(REQ-054, 제외)가 아니라 **디스플레이 잠자기·깨우기와 잠금 화면 전환(REQ-053, AC-09)**을 반드시 처리해야 합니다.
### 8.2 호스트 조건

| ID      | 요구사항                                                                                          |
| ------- | ------------------------------------------------------------------------------------------------- |
| HST-001 | 1차 시험 장치는 `-device virtio-vga`. `virtio-vga-gl`(`-display gtk,gl=on` 필요)은 REQ-007 호환 시험에만 씁니다. Venus 시험에도 씁니다 (HST-007, v1.5) |
| HST-002 | `edid`는 기본값 on (확인). 선호 해상도를 바꾸려면 `xres=`, `yres=`를 지정합니다. 예: `-device virtio-vga,xres=1920,yres=1080`. 드라이버가 완성되기 전에는 이 설정만으로도 GOP 해상도가 바뀌는지 시험해 볼 수 있습니다(§2.6, BAR0 8 MiB 한도) |
| HST-003 | 다중 모니터를 시험할 때만 `max_outputs=N`                                                         |
| HST-004 | 동적 해상도(REQ-043)는 창 크기 변경 이벤트를 보내는 디스플레이 백엔드에서만 시험할 수 있습니다. 현재 GTK 백엔드는 이 조건에 해당하는 것으로 보며, 실제 이벤트 전달은 Phase 3에서 확인합니다 |
| HST-005 | 디버깅용으로 gdbstub(`-s` 또는 `-gdb tcp::1234`)를 켤 수 있어야 합니다                              |
| HST-006 | 드라이버 설치 전 게스트 디스크 스냅샷을 만듭니다 (qcow2 `snapshot` 또는 파일 복사)                  |
| HST-007 | Venus 시험에는 `virtio-vga-gl,venus=on,blob=on,hostmem=<크기>`와 virgl 렌더 서버가 필요합니다. 복사본 또는 overlay 디스크로 시험합니다 |

## 9. 검증과 인수 기준

### 9.1 인수 기준

| ID     | 기준                                                                                             | 관련 요구사항     |
| ------ | ------------------------------------------------------------------------------------------------ | ----------------- |
| AC-01  | `ioreg -c IOFramebuffer`에서 이 드라이버 클래스가 디스플레이 장치에 붙어 있고 `IONDRVFramebuffer`는 없습니다 | REQ-001, 002 |
| AC-02  | `system_profiler SPDisplaysDataType`의 VRAM이 REQ-060 값으로 표시됩니다                            | REQ-060, 061      |
| AC-03  | 시스템 설정 > 디스플레이에 REQ-040 모드 목록이 보이고, 각 모드로 바꾸면 실제 해상도가 바뀝니다(스크린샷 크기로 확인) | REQ-040, 042 |
| AC-04  | 색상 확인 패턴(빨강·초록·파랑·흰색) 화면에서 색이 뒤바뀌지 않습니다                               | REQ-022           |
| AC-05  | boot-arg로 드라이버를 끄면 기존 1280×800 부트 프레임버퍼로 부팅됩니다                               | REQ-072, G-4      |
| AC-06  | 장치 초기화를 강제로 실패시켜도(디버그 옵션) 부팅이 계속되고 `IONDRVFramebuffer`가 남습니다         | REQ-004, 005      |
| AC-07  | 드라이버 적용 전/후로 비교해 기록합니다. ① 정적 사진 배경(Sonoma.heic) 정상 표시 유지 ② Sequoia 배경 표시 여부(해결 기대 없음, 기록만) ③ 단색 배경의 16 px 테두리 ④ 메뉴 막대·Dock 투명 효과 ⑤ `MTLCopyAllDevices()` 결과 | G-5 |
| AC-08  | NFR-001, NFR-002 시험을 통과하고 결과를 기록합니다                                                 | NFR-001, 002      |
| AC-09  | 디스플레이 잠자기 → 깨우기 → 잠금 화면 → 로그인을 10회 반복해 화면 깨짐·검은 화면·패닉이 없습니다. 각 회차 해상도가 유지됩니다 | REQ-053, NFR-001 |
| AC-10 | 3D를 끈 상태에서 AC-01~09의 해당 항목이 그대로 통과합니다 | NFR-015 |
| AC-11 | 컨텍스트와 blob을 1000회 만들고 해제해도 자원이 시작 값으로 돌아옵니다 | REQ-082, 083 |
| AC-12 | 강제 종료·잘못된 입력·장치 reset 시험에서 패닉이 없고 화면이 유지됩니다 | REQ-086, NFR-014 |
| AC-13 | macOS 게스트의 `vulkaninfo`가 RADV Venus 장치를 보고하고 compute·렌더링 결과가 기준과 같습니다 | REQ-087 |
| AC-14 | `vvideo_metal`을 끈 상태에서 AC-10·AC-13이 그대로 통과합니다 | NFR-018 |
| AC-15 | 허용한 시험 프로세스에서 `MTLCopyAllDevices()`가 `Virtio GPU` 장치 하나를 돌려주고, 허용하지 않은 프로세스와 WindowServer에는 Metal 장치가 없습니다 | REQ-090~094 |
| AC-16 | 기준 compute 커널 묶음(배열 덧셈, 행렬 곱, 누적합, threadgroup 메모리 사용 커널 등, 설계 문서에서 확정)의 결과가 CPU 기준값과 같습니다 | REQ-095~100 |
| AC-17 | 지원하지 않는 metallib·잘못된 metallib·무작위 입력에서 파이프라인 생성이 오류로 끝나고 프로세스·커널이 죽지 않습니다 | REQ-101, NFR-019 |
| AC-18 | 시험 프로세스 강제 종료·장치 reset 시험에서 패닉이 없고 자원이 시작 값으로 돌아오며 2D 화면과 다른 Vulkan 프로세스가 계속 동작합니다 | REQ-102 |
| AC-19 | (v3.0 후보, P14 뒤 확정) WindowServer 켬 조건에서 로그인, 데스크톱 표시, 모드 전환 100회, 잠자기 3회가 동작하고 패닉이 없습니다 | REQ-110, 116, 117 |
| AC-20 | (v3.0 후보) Sequoia 배경이 표시되고 메뉴 막대·Dock에 투명 효과가 나타납니다(AC-07 ②④를 다시 기록). (v4.4) Sequoia 배경은 표시되지만 메뉴 막대·Dock의 투명 효과는 화면 출력 경로(디스플레이 파이프)가 필요해 NFR-020 안에서 달성할 수 없음으로 기록하고 M9 판정에서 뺍니다(METAL-DESIGN §10.6) | REQ-110~113, G-5 |
| AC-21 | (v3.0 후보) WindowServer 켬 조건을 끄면 v0.10.0(M7)과 같이 동작합니다(AC-14~18 다시 통과) | REQ-116, NFR-025 |
| AC-22 | (v3.0 후보) WindowServer가 장치를 쓰는 중에 Metal 오류·장치 reset이 일어나도 패닉이 없고, 화면이 복구되거나 REQ-117의 경로로 되찾을 수 있습니다 | REQ-102, 117 |

### 9.2 기록

- 적용 전/후 `scripts/collect-env.sh` 출력을 날짜별로 남깁니다.
- 화면 확인 결과는 스크린샷과 동작 녹화로 남깁니다. 녹화에는 지금 하는 동작을 설명하는 자막을 넣습니다.
- 이 프로젝트는 웹 UI가 없어 Playwright E2E 대상이 아닙니다. 대신 시스템 설정 > 디스플레이 조작을 `screencapture -v`로 녹화하고 자막을 넣습니다 (Q-09 확정). 녹화 간격은 전역 규칙을 따릅니다: 화면 전환 사이 1.5초, 같은 화면의 값 입력 사이 0.3~0.5초.

## 10. 가정, 제약, 리스크

### 10.1 가정

- A-1: 게스트는 OpenCore로 부팅하며 사용자가 EFI 파티션의 `config.plist`와 `Kexts/`를 고칠 수 있습니다.
- A-2: 호스트 QEMU는 10.0.13이고 `edid` 기본값이 on임을 확인했습니다. `VIRTIO_GPU_EVENT_DISPLAY` 지원은 `help` 출력에 나오지 않아 확인하지 못했습니다. Phase 1에서 게스트가 읽은 feature 비트와 config 값으로 확정합니다.
- A-3: 개발과 시험은 이 VM 안에서 하고, 문제가 생기면 호스트에서 디스크 스냅샷으로 복구할 수 있습니다.

### 10.2 리스크

| ID   | 리스크                                                                                 | 영향 | 대응                                                                 |
| ---- | -------------------------------------------------------------------------------------- | ---- | -------------------------------------------------------------------- |
| R-01 | kext 결함으로 부팅 중 패닉 → VM 부팅 불가                                              | 높음 | REQ-072 boot-arg, OC 부팅 항목 분리, HST-006 스냅샷                  |
| R-02 | `AppleVirtIOPCITransport`가 같은 장치를 이미 초기화·점유하고 있어 충돌                 | 높음 | Phase 1 첫 작업으로 확인 (REQ-003)                                   |
| R-03 | Sequoia 등 확장형 배경과 투명·블러 효과는 Metal이 필요해 2D 드라이버로 해결되지 않음 (§2.5.2로 Metal 부재 확인) | 높음 | 사용자에게 범위 밖임을 알림. 정적 이미지 배경으로 우회. Metal 지원은 범위 밖, 2D 완료 후 별도 조사(Q-12 확정). **v2.0**: Metal을 §5.10으로 진행. WindowServer 합성은 M7 뒤 단계. **v3.0**: M8에서 WindowServer 경로 조사(REQ-115) |
| R-04 | 주기 flush로 CPU 사용률이 높거나 화면 찢김 발생                                        | 중간 | REQ-033 변경 감지, 주기 조정, NFR-004 측정                           |
| R-05 | macOS 업데이트로 `IOGraphicsFamily` 동작 변경 또는 지원 축소                           | 중간 | 대상 빌드를 고정해 시험, 업데이트 전 스냅샷                          |
| R-06 | WindowServer가 부트 프레임버퍼에서 새 드라이버로 넘어가지 않음 (probe 순서·카테고리 문제) | 높음 | Phase 2 초기에 최소 드라이버로 대체 여부부터 확인 (REQ-002)          |
| R-07 | 빌드 24H241에 맞는 KDK를 구할 수 없음                                                  | 낮음 | 가까운 빌드 KDK 사용 또는 로그 기반 디버깅                            |
| R-08 | `system_profiler` VRAM 표시가 `IOFBMemorySize` 외 비공개 속성에 의존                   | 낮음 | REQ-061 조사, 안 되면 `IOFBMemorySize` 기준으로 인수 기준 조정(승인 필요) |
| R-09 | `pmset`의 시스템 잠자기 값이 `sleep 1`(1분)로 설정돼 있습니다. 지금은 다른 프로세스의 잠자기 방지 요청 때문에 실제로 잠들지 않았을 수 있습니다. 사용자는 잠자기를 쓰지 않는다고 했으므로, 실제로 잠들면 REQ-054 제외 범위에 걸립니다 | 중간 | 사용자가 `sudo pmset -a sleep 0`으로 잠자기를 끄는 것을 권장(사용자 직접 실행). 드라이버는 잠자기 요청에 패닉 없이 응답만 합니다 |
| R-10 | hostmem BAR를 켜면 OVMF 또는 macOS가 부팅하지 못함 | 높음 | 복사본 디스크, 작은 창부터 시험, 호스트 옵션만 되돌림 |
| R-11 | user client와 명령 전달로 커널·호스트의 공격 면이 늘어남 | 높음 | 기본 꺼짐, 접근 제한, 입력 검증, 무작위 입력 시험 |
| R-12 | 명령 계층 변경이 안정화된 2D 경로를 깨뜨림 | 높음 | 별도 브랜치, 슬롯 전환을 3D보다 먼저 단독으로 시험 |
| R-13 | fence 10 ms 확인 주기로 성능이 낮음 | 중간 | 측정 후 QEMU 버전 변경 여부를 사용자가 결정 |
| R-14 | 종료 멈춤의 커널 단계 원인이 남아 있을 수 있음 | 중간 | 종료 반복 시험, 시리얼 로그 |
| R-15 | 열람한 Venera 헤더 때문에 라이선스 논란이 생길 수 있음 | 중간 | 출처 기록, 소스 미열람, 배포 전 확인. (v4.10) 전문가 확인 전이라 바이너리는 배포하지 않음(WI-26.009). (v4.29) 다시 검토해도 같음(WI-30.013) |
| R-16 | Metal.framework와 드라이버 번들 사이의 비공개 인터페이스를 알아내지 못하거나, 알아낸 구조가 너무 커서 M7에 닿지 못함 | 높음 | P9을 조사 단계로 두고 끝에서 계속 여부를 사용자가 결정(M6). 클래스 상속 대신 `MTLDevice` 프로토콜 직접 구현 가능성도 조사 |
| R-17 | 서명 없는 번들이 hardened runtime·library validation 때문에 로드되지 않아 SIP·AMFI를 더 풀어야 함 | 높음 | WI-9.003 실측. 더 푸는 설정은 시험 VM(overlay)에서만, 기본 설치에 넣기 전 사용자 결정(Q-18) **현실화(WI-9.003)**: SIP 0x203 필요, AMFI는 불필요. 번들은 library validation과 무관하게 모든 GUI 프로세스에 로드됨(MA-16) |
| R-18 | Metal 장치가 생기자마자 WindowServer·CoreAnimation이 그 장치를 써서 데스크톱이 깨짐 | 높음 | 허용한 프로세스에만 장치를 보여 줌(REQ-094, Q-19), `vvideo_metal` 기본 꺼짐, overlay에서만 시험. **v3.0**: M8부터는 일부러 WindowServer에 보여 주므로 R-26으로 이어짐 |
| R-19 | Apple AIR 비트코드를 공개 LLVM으로 읽지 못함(비트코드 버전·Apple 전용 확장) | 높음 | WI-9.005에서 Xcode 26.3의 `metal`이 만든 metallib로 먼저 확인. 안 되면 자체 비트코드 리더(Q-20) |
| R-20 | macOS 업데이트마다 비공개 인터페이스가 바뀜 | 중간 | 대상 빌드 고정(NFR-022), 다른 빌드에서는 장치를 만들지 않음 |
| R-21 | 역분석의 법적 허용 범위(macOS 사용권, 상호운용 예외) | 중간 | 분석 범위를 인터페이스로 제한하고 방법을 기록(NFR-020). 판단은 사용자 |
| R-22 | Metal 번들이 모든 Metal 사용 프로세스에 로드되어 결함이 시스템 전체로 퍼짐 | 높음 | R-18 대응과 같음. 번들은 대상 빌드·허용 프로세스가 아니면 아무것도 하지 않고 즉시 돌아감 |
| R-23 | 호스트 GPU 2초 제한(T-15)으로 긴 compute 작업이 실패 | 중간 | 알려진 한계로 문서화, 시험 커널은 짧게 |
| R-24 | (v3.0) WindowServer가 커널 user client type 0·4로 GPU 메모리·IOSurface·화면 출력을 직접 다뤄, 커널에 비공개 규약(MU-14)을 구현해야 함. K2(커널은 user client를 모두 거절)로는 안 될 수 있음 | 높음 | P14에서 조사하고 M8 결정 자료에 커널 작업 규모를 적음(Q-23) |
| R-25 | (v3.0) WindowServer·QuartzCore가 `MTLIOAccel*` 기반 클래스나 장치 SPI(텍스처, 힙, IOSurface 텍스처, 공유 이벤트 등)를 요구해 공개 프로토콜 객체로 만든 번들(K2)로 감당하지 못함 | 높음 | P14에서 WindowServer가 부르는 메서드를 관찰해 결정 자료에 적음. 감당하지 못하면 M8에서 중단 여부를 사용자가 결정 |
| R-26 | (v3.0) WindowServer에서 번들 결함이 나면 로그인 화면·데스크톱을 쓸 수 없게 됨 | 높음 | 따로 켜는 조건(REQ-116), 시험 VM 전용과 복구 경로 사전 확인(NFR-025, REQ-117) |
| R-27 | (v3.0) 합성 한 프레임마다 Venus 왕복과 QEMU 10 ms 완료 확인이 들어가 화면이 느림 | 중간 | NFR-026으로 측정한 뒤 M8 결정 때 목표와 대응(QEMU 버전·설정은 사용자 결정, R-13)을 정함 |
| R-28 | (v4.16) 지원 빌드가 넷이 되어 빌드마다 시험 VM·회귀가 필요하고, 한 빌드의 수정이 다른 빌드를 깨뜨릴 수 있음 | 중간 | 개발 VM(`24H241`) 회귀를 기준으로 하고 다른 빌드는 회귀 묶음·설치 시험. 한 벌 산출물과 실행 중 판단, 빌드별 결과표(WI-28.010) |
| R-29 | (v4.20) 목록 밖 빌드에서 켬 조건을 시험하다 시험 VM의 로그인·화면이 막힘 | 중간 | 시험은 디버그 번들과 시험 표시가 있을 때만, 시험 전 호스트 디스크 사본과 SSH 복구 경로 확인(P29 §3) |
| R-30 | (v4.25) 호스트 QEMU를 올리면 화면 표시, Venus, 부팅 동작이 달라져 잘 되던 VM에 문제가 생김 | 중간 | 시스템 패키지를 바꾸지 않고 나란히 실행해 비교한 뒤 사용자가 결정(Q-36). 10.0.13에서도 계속 동작하게 둠 |
| R-31 | (v4.31) 26의 합성 실험이나 투명 효과 프로토타입이 시험 VM의 로그인을 막거나 세션을 끝냄 | 중간 | `-snapshot`과 디버그 번들·시험 표시에서만 실험, 호스트 복구 스크립트, 실제 이미지는 바꾸지 않음 |

## 11. Phase 후보

| Phase | 이름                     | 주요 내용                                                                 | 관련 REQ                  |
| ----- | ------------------------ | ------------------------------------------------------------------------- | ------------------------- |
| P0    | 개발 환경                | 빌드 체계 확정, 빈 kext 빌드·로드, OC 주입·롤백 절차, KDK·gdbstub 디버깅 | REQ-006, 070~072, 075     |
| P1    | virtio 전송 계층         | AppleVirtIO 충돌 확인, capability 파싱, 초기화, virtqueue, 인터럽트       | REQ-003, 010~018          |
| P2    | 2D 단일 모드 출력        | display info, resource·backing·scanout·flush, IOFramebuffer 고정 모드, 대체 확인 | REQ-001, 002, 004, 005, 007, 020~024, 027, 030~032, 034, 035 |
| P3    | 모드와 VRAM              | 모드 목록, 모드 전환, EDID, 디스플레이 이벤트, VRAM 보고                  | REQ-025, 026, 036, 040~045, 060~064 |
| P4    | 커서·전원·최적화         | 하드웨어 커서, 감마, 잠자기, 변경 감지 flush                              | REQ-033, 050~054          |
| P5    | 안정화와 문서            | NFR 시험, 배경화면 비교(AC-07), 설치 문서 정리, 도구                      | REQ-074, NFR 전체         |
| P6    | 확장(선택)               | 다중 모니터, 동적 리사이즈 자동 전환                                      | REQ-043, 046              |
| P7    | Venus 커널 전송(선택)    | 명령 슬롯, 공유 메모리, 컨텍스트, blob, fence, user client               | REQ-080~086, 088, NFR-014~017 |
| P8    | 게스트 Vulkan(선택)      | Mesa Venus macOS 빌드, 렌더러 백엔드, 시험                               | REQ-087, NFR-016          |
| P9    | Metal 조사와 설계(v2.0)  | 장치 탐색·번들 로드 조건·커널 인터페이스·AIR 형식 조사, 설계와 계속 여부 결정 | REQ-091, 092, 098, NFR-020~022 |
| P10   | 커널 Metal 지원          | `IOAccelerator` 서비스 공개, 커널 인터페이스, 회귀 시험                  | REQ-090~092, 102, NFR-018 |
| P11   | Metal 번들 기초          | 번들 골격, 장치, 버퍼, 명령 큐, blit, compute 인코더                     | REQ-093~099, 102, 103     |
| P12   | AIR→SPIR-V 변환기        | metallib 파서, AIR 읽기, compute 부분집합 변환, 검증                     | REQ-100, 101, NFR-019, 021, 024 |
| P13   | Metal compute 통합 시험  | 기준 커널, 무작위 입력, 강제 종료·reset, 문서                            | AC-14~18, NFR-023         |
| P14   | WindowServer 조사와 설계(v3.0) | WindowServer·QuartzCore가 쓰는 Metal 기능·SPI 관찰, user client type 0·4 규약, IOSurface·화면 출력 연결, 복구 경로, 설계와 계속 여부 결정(M8) | REQ-115~117, 119, NFR-025·026, R-24~27 |
| P15   | WindowServer 합성 1단계: 첫 프레임(v3.5) | 명령 버퍼 SPI, 샘플러·깊이·스텐실, 텍스처·IOSurface 텍스처, 변환기 정점·조각·텍스처·수학, 렌더 파이프라인·인코더, 첫 프레임 관찰과 화면 출력 경로(M9a) | REQ-111, 112, 118, 119 |
| P16   | WindowServer 합성 2단계: 변환기 보강과 재시험(v3.6) | 변환 실패 진단과 실행 중 셰이더 수집, 구조화 제어 흐름·`switch`, 작은 빈틈(16비트 인자, bool 변환, 정수 수학·텍스처, 점 크기), WindowServer 재시험(M9b) | REQ-111, 118, NFR-019·025 |
| P17   | WindowServer 합성 3단계: 변환기 함수 호출과 재시험(v3.7) | 내부 함수 호출 인라인, 참조 지역 변수(`alloca`), WindowServer 재시험(M9c) | REQ-111, 118 |
| P18   | WindowServer 합성 4단계: 변환 감시와 재시험(v3.8) | 변환 감시를 CPU 시간 기준으로, WindowServer 재시험과 화면 출력 경로 관찰(M9d) | REQ-110, 111, 101, NFR-019·025 |
| P19   | WindowServer 합성 5단계: 결함 수정과 잔상 조사(v3.9) | 3D 텍스처, topology class Unspecified, WindowServer 재시험(Dock·모달), 잔상·끊김 원인 조사(M9e) | REQ-110, 111, 112, NFR-025 |
| P20   | WindowServer 합성 6단계: 낡은 IOSurface 올리기와 NoCopy 버퍼(v4.0) | 낡은 IOSurface 올리기 막기, `newBufferWithBytesNoCopy` 조사·흉내, WindowServer 재시험(재질·모달·잔상, M9f) | REQ-110, 111, 112, NFR-025 |
| P21   | WindowServer 합성 7단계: 렌더 결과 결함(v4.1) | 렌더 상태 기록(debug), 허용 앱 재현, 드러난 결함 수정, WindowServer 재시험(M9g) | REQ-110, 111, 112, NFR-025 |
| P22   | WindowServer 합성 8단계: 재질 경로(v4.2) | 재질(흐림·투명) 경로 허용 앱 재현·수정, 1D 배열 텍스처, WindowServer 재시험(M9h) | REQ-110, 111, 112, NFR-025 |
| P23   | WindowServer 합성 9단계: 화면 출력 경로 조사(v4.3) | 로그인 뒤 화면 합성이 우리 Metal로 오지 않는 이유(가속기 type 0·4, 표면 교환), 구현 범위·공수, 안정성 맛보기(M9i) | REQ-110, 113, 116, NFR-025 |
| P24   | WindowServer 합성 마무리: 안정성·결함 정리(v4.4) | HiDPI 큰 모드의 staging 매핑 실패·blob 증가, 모드 목록에서 1:1 모드가 사라지는 문제, 안정성 시험(AC-19·21·22), 성능 측정, M9 판정과 배포·실사용 판단 자료(Q-06·Q-27) | REQ-110, 116, 117, NFR-025, AC-19·21·22 |
| P25   | 마무리: 설정 패널·복구 스크립트·릴리즈(v4.5·v4.6) | 켬 조건 전환 스크립트, 시스템 설정 패널(상태·스위치·설명·되돌리는 방법), 호스트 SSH 복구 스크립트, 창 크기 에이전트 표시 이름, 패키지·사용 문서, `main` 병합과 `v0.11.0` | REQ-116, 117, 121, 122, 123, NFR-025 |
| P26   | 보류 항목 정리: 부트 로고·성능·셰이더·바이너리 배포(v4.8) | 켬 조건 부팅의 부트 로고 결함, release에서도 켤 수 있는 성능 측정과 명령 버퍼 간격·복사 개선, 실제로 쓰이는 셰이더 기능(framebuffer fetch 등) 보강, R-15·R-21 판단 자료와 배포 묶음, `v0.12.0` | REQ-110, 111, 118, 124, NFR-019, 025, 026 |
| P27   | compute 실용화·도구 다듬기·셰이더 재개·새 macOS 빌드 조사(v4.11) | 원자 연산·SIMD 그룹 함수 변환, Finder로 연 앱 허용, 드라이버를 끈 부팅의 도구, 첫 scanout 깜박임, framebuffer fetch 등 남은 셰이더 기능, 새 빌드 비교와 지원 판단, `v0.13.0` | REQ-035, 111, 118, 120, 125, 126, 127, NFR-019, 022 |
| P28   | 지원 빌드 확장과 설치·화면 결함 수정(v4.16) | 배포 대상 13.0 한 벌 빌드, kext·번들의 네 빌드 지원(13·14·15·26), 변환기 AIR 형식(v28, 13·14), 부팅 화면 유지 끝 조건, 새 VM의 pkg 설치, 켬 조건 명령 버퍼 미제출, 빌드별 회귀, `v0.14.0` | REQ-035, 124, 128, 129, NFR-008, 022, 025, 026 |
| P29   | 켬 조건 확대, 매핑 실패·성능, 허용 앱 호환성, 남은 결함 정리(v4.20) | 빌드별 켬 조건 시험과 허용 빌드(13·14·26), 매핑 실패 측정·대응, 화면 처리 시간, `supportsFamily:`·reflection·non-uniform threadgroup·검증 레이어, 1:1 모드 사라짐, 13·14 기본 장치, 26 S3, 새 빌드 추가 스크립트, `v0.15.0` | REQ-130, 131, 132, 133, NFR-019, 022, 025, 026 |
| P30   | 앱 Metal 기능 확대, 종료 멈춤, GPU 작업 지연, 설치·유지보수(v4.25) | 재시작 멈춤의 빈도·구성 비교, QEMU 11 비교, 13·14 폴링·번들 대기, BC 압축 텍스처·큐브 배열·texture buffer·MSAA·가림 질의·병렬 렌더 인코더·argument buffer, 제거·설정 패널 점검, 새 macOS 빌드, 배포 재검토, `v0.16.0` | REQ-134, 135, 136, 137, NFR-004, 008, 019, 022, 025, 026 |
| P31   | 26 WindowServer 합성 허용(v4.31) | 재현 빈도, 15·26 합성 경로 비교, 드라이버 쪽 대응, 허용 결정(Q-40), 0.16.1 | REQ-138 |
| P32   | 앱 Metal 기능 추가(v4.31) | 쓰임 조사(Q-41), 카운터, 간접 명령 버퍼, 함수 테이블, 텍스처 형식, 렌더 확장, 0.16.2 | REQ-139 |
| P33   | 투명 효과 재검토(v4.31) | 새 근거 조사, 판정(Q-42), 근거가 있을 때만 프로토타입, 0.30.0 | REQ-140 |

향후 방향(TODO, 지금 Phase 아님, 2026-12-15 사용자 지시): 새 macOS 빌드 유지보수(26.7.4 뒤 빌드·macOS 27 점검, R-15 확인 뒤 바이너리 배포 재검토)와 QEMU 11 이상 지원(virt-manager가 쓰는 배포판 패키지가 11 이상이 되면 Q-36을 다시 엶). PROJECT-PLAN "향후 방향"에 있습니다.


## 12. Open Questions

답변 형식 예: `Q-01: A`, `Q-03: 권장안`. 2026-11-23 사용자 지시("Use the recommendations")로 선택형 질문은 권장안으로 확정했습니다. **상태** 열이 "확정"인 항목은 결정이 끝난 것입니다. Q-04·Q-08은 선택이 아니라 정보 요청이라 열려 있습니다.

| ID   | 상태 | 질문                                                                                     | 선택지                                                                                         | 권장안 |
| ---- | ---- | ---------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------- | ------ |
| Q-01 | 확정 | 개발 중 kext를 어떻게 올릴까?                                                            | A) OpenCore 주입만(SIP 유지, 매번 재부팅) B) SIP 부분 해제 + `kmutil load`(빠름, 보안 약화) C) A를 기본으로, 필요할 때만 B | A. 재부팅이 필요하지만 SIP를 유지하고 실패 시 OC에서 바로 끌 수 있습니다. Lilu/WhateverGreen이 OC로 주입되는지도 함께 확인 필요 | **변경 (2026-11-24, v1.1)**: OC 주입으로는 IOFramebuffer 하위 클래스를 올릴 수 없음이 확정되어(T-04), 보조 kernel collection 설치 + SIP 부분 해제(0x201)를 시험합니다. 시험 결과에 따라 최종 확정 | **확정 (v1.2)**: 0.0.21 시험 성공 |
| Q-02 | 확정 | 지원할 최대 해상도는?                                                                    | A) 1920×1200 B) 2560×1600 C) 3840×2160                                                         | B. 버퍼 하나에 약 16 MiB로 메모리 부담이 작고 HiDPI 1280×800을 지원할 수 있습니다 |
| Q-03 | 확정 | 프레임버퍼 메모리 풀(= 보고할 VRAM) 기본 크기는?                                         | A) 현재 모드 크기만 B) 64 MiB C) 128 MiB D) 256 MiB                                             | C. 최대 모드 버퍼 2개 + 여유. 메모리 32 GiB 중 wired 128 MiB는 부담이 작습니다 |
| Q-04 | 확정 | 호스트 실행 정보: OSX-KVM 실행 스크립트의 장치 옵션, QEMU 버전, 디스플레이 백엔드(GTK/SPICE/VNC), VM 잠자기 사용 여부 | 실행 스크립트 내용 공유 | 받음: QEMU 10.0.13, `-device` 목록(§8.1), `virtio-vga` 기본값(§8.1.1), 백엔드 GTK(§8.1.2), 잠자기 사용 안 함·일정 시간 후 로그인 화면(§8.1.3) |
| Q-05 | 확정 | macOS 14 이하도 지원할까?                                                                | A) 15만 B) 14·15 C) 13 이상                                                                     | A. 현재 VM이 15이고 시험 환경이 하나입니다. 필요해지면 그때 확장 **변경(v4.15, 2026-12-10 사용자 결정 WI-27.010): C. 13 이상, 13·14·15·26 네 빌드. 구현은 P28** |
| Q-06 | 확정 | 배포 범위는?                                                                             | A) 개인 사용 B) GitHub 공개(빌드 결과물, 서명 없음, OC 주입 전제) C) Apple kext 서명 포함 공개  | A로 시작, 안정화 후 B 검토. C는 Apple의 kext 서명 인증서가 필요합니다. (v4.5) M9 판정 뒤에도 A 유지, 나중에 GitHub 저장소 public 전환을 검토. (v4.7) 2026-12-08 소스를 공개 저장소로 공개, GitHub 릴리스는 노트만(바이너리 없음). (v4.10) 2026-12-09 바이너리 배포 판단(WI-26.009): 소스만 유지, 릴리스에 바이너리 첨부하지 않음 |
| Q-07 | 확정 | virtio 전송 계층을 직접 구현할까, Apple `AppleVirtIOTransport`에 붙을까?                 | A) 직접 구현(공개 API만) B) Apple 비공개 API 사용                                               | A. 비공개 API는 헤더가 없고 업데이트에 따라 깨질 수 있습니다 |
| Q-08 | 답변 | "배경화면 등이 제대로 표현이 안 된다"는 구체적으로 어떤 모습인가? | 검은 배경 / 바뀌지 않음 / 흐림·투명 효과 없음 / 깨짐 등 | 사용자 캡처와 보고로 답변. 사진으로 설정했는데 단색으로 표시됨, 단색 표시 시 16 px 테두리, 메뉴 막대·Dock 불투명 (§2.5) |
| Q-09 | 확정 | 검증 기록 방식                                                                          | A) 시스템 설정 조작을 `screencapture -v`로 녹화 + 자막 B) 스크린샷만                            | A. 전역 규칙(스크린샷·동영상·자막)을 드라이버 프로젝트에 맞게 적용 |
| Q-10 | 확정 | 라이선스                                                                                 | A) MIT B) BSD-2-Clause C) Apache-2.0 D) 미정(비공개)                                            | A(MIT)로 확정. 권장안이 "A 또는 B"였으므로 선택지 순서상 앞인 A를 택했습니다. GPL 코드를 쓰지 않으므로 허용적 라이선스를 쓸 수 있습니다 |
| Q-11 | 답변 | 사진 배경에서도 같은 현상인가? | A) 사진 배경으로 잠시 바꿔 캡처 B) 단색 기준만 사용 | A로 시험 완료. 정적 사진(Sonoma.heic)은 정상, 사용자가 고른 배경은 Sequoia(Metal 확장형)로 Cyan 대체 (§2.5.2) |
| Q-12 | 확정 | Sequoia 배경·투명 효과를 위해 Metal 가속을 목표에 넣을까? | A) 이번 범위 밖 유지(2D 드라이버 먼저) B) 2D 완료 후 별도 프로젝트로 가능성 조사 C) 호스트 GPU 패스스루 등 드라이버 밖의 방법 검토 D) `virtio-vga-gl` + virgl 위에 Metal 드라이버 개발 | **확정: A + B.** D는 macOS용 virgl 3D 드라이버가 없어 Metal 드라이버를 새로 만들어야 하고(§8.1.2), 비공개 인터페이스라 가능성 자체가 불확실합니다. 2026-11-30 추가: B의 조사 결과로 Venus 전송과 게스트 Vulkan을 진행합니다(Q-14). Metal 여부는 M5 뒤에 다시 정합니다. **변경(v2.0, 2026-12-04 사용자 결정): D.** Venus(virtio-vga-gl) 위에 자체 Metal 드라이버를 만듭니다. 출처 원칙은 독자 분석·MIT 유지, 셰이더 변환기는 자체 작성, 첫 목표는 Metal 장치 노출과 compute(§5.10) |
| Q-13 | 확정 | 1차 개발·시험 장치를 무엇으로 할까? | A) `virtio-vga` 1차, `virtio-vga-gl`은 호환 시험(REQ-007) B) `virtio-vga-gl` 1차 C) `virtio-vga`만 | **확정: A.** 지금 VM 설정 그대로 개발할 수 있고, 2D 드라이버는 gl 변형의 3D 기능을 쓰지 않습니다 |
| Q-14 | 확정 | Venus/Vulkan을 선택 기능으로 범위에 넣을까? | A) VENUS-REQUIREMENT-CHANGES §1~3 승인 B) 커널 전송(M4)까지만 C) 보류 | 2026-11-30 확정(사용자 승인 "권장안 승인"): A. 다만 WI-7.001 결과에 따라 중단 |
| Q-15 | 확정 | 사용자 공간 접근 범위는? | A) root 또는 콘솔 사용자 B) root만 C) 모든 사용자 | 2026-11-30 확정(사용자 승인 "권장안 승인"): A. 일반 Vulkan 프로그램을 쓸 수 있고 범위가 좁습니다 |
| Q-16 | 확정 | Mesa 패치를 어디에 둘까? | A) 이 저장소의 별도 폴더(MIT 패치만) B) 별도 저장소 | 2026-11-30 확정(사용자 승인 "권장안 승인"): A |
| Q-18 | 확정 | 서명 없는 Metal 번들을 로드하려고 보안 설정을 더 풀어야 하면 어떻게 할까? | A) WI-9.003 실측 뒤 결정. 그때까지 SIP 0x201 유지, 더 푸는 설정은 overlay에서만 시험 B) 지금 AMFI 해제(`amfi_get_out_of_my_way=1`)를 전제로 진행 C) 풀어야 하면 Metal 중단 | A. 필요한지부터 확인합니다. AMFI 해제는 모든 코드 서명 검사를 끄므로 기본 설치에 넣기 전에 따로 결정해야 합니다 **확정(2026-12-04, 사용자 지시 "권장안으로 확정"): A.** WI-9.003까지 SIP 0x201을 유지하고, 더 푸는 설정이 필요하면 그 결과와 함께 다시 묻습니다 **최종(2026-12-04, WI-9.003 결과로 사용자 결정 "시험용 VM에서만 0x203")**: Metal 번들은 `/Library/GPUBundles`에만 둘 수 있고 정식 스테이징은 Apple·NVIDIA 서명만 허용해(METAL-ANALYSIS MA-11·15) SIP 파일 시스템 보호 해제(0x203)가 필요합니다. AMFI 해제는 필요 없습니다(MA-16). M7까지 Metal 시험은 시험용 VM(overlay·별도 디스크)에서만 0x203을 쓰고, 원본 개발 VM과 기본 설치(pkg)는 0x201을 유지합니다. 배포 방침은 M7 결과를 본 뒤 다시 정합니다 |
| Q-19 | 확정 | M7에서 Metal 장치를 어느 프로세스에 보여 줄까? | A) 허용한 프로세스만(환경 변수 등, 방식은 P9에서 정함) B) 모든 프로세스 | A. 모든 프로세스에 보이면 WindowServer가 바로 그 장치를 써서 render 기능이 없는 M7에서는 화면이 깨질 수 있습니다(R-18) **확정(2026-12-04, 사용자 지시 "권장안으로 확정"): A.** 제한 방식은 WI-9.003에서 정합니다 방식(WI-9.003, MA-18): 진입 클래스의 `+allocWithZone:`에서 환경 변수 `VVMETAL_ENABLE=1`을 확인합니다. `-initWithAcceleratorPort:`에서 거절하면 `-[_MTLDevice dealloc]`에서 죽어 로그인이 불가능해집니다(MA-17) |
| Q-20 | 확정 | AIR 비트코드를 무엇으로 읽을까? | A) LLVM 라이브러리(Apache-2.0 with LLVM exception)로 읽고 SPIR-V 생성은 자체 코드 B) 비트코드 리더까지 자체 작성 C) SPIRV-LLVM-Translator(Apache-2.0 with LLVM exception) 활용 검토 | A. 비트코드 형식 구현은 규모가 큽니다. 다만 공개 LLVM이 Apple AIR를 읽을 수 있는지 WI-9.005에서 먼저 확인하고, 안 되면 B로 바꿉니다 **확정(2026-12-04, 사용자 지시 "권장안으로 확정"): A.** WI-9.005에서 읽지 못하면 B로 바꾸자고 다시 제안합니다 |
| Q-21 | 확정 | 이름·버전·저장소는? | A) kext·bundle id는 VirtioVGA(`local.virtiovga.*`)를 유지하고 Metal 번들은 `local.virtiovga.metal`, 버전은 0.10.0부터, 새 GitHub 저장소 `OSX-VirtioMETAL`은 사용자가 만듦 B) kext 이름까지 새로 정함 | A. 같은 장치를 맡는 같은 드라이버라 VirtioVGA와 함께 설치할 수 없고, 이름을 바꾸면 설치·롤백 문서와 boot-arg를 모두 고쳐야 합니다 **확정(2026-12-04, 사용자 지시 "권장안으로 확정"): A.** 저장소 `good-ghost/OSX-VirtioMETAL`은 사용자가 만들었고 첫 푸시를 마쳤습니다. 버전 0.10.0은 처음으로 kext를 바꾸는 WI에서 올립니다 |
| Q-17 | 확정 | 시험 디스크는? | A) qcow2 overlay B) 전체 복사본 C) 원본 | 2026-11-30 확정(사용자 승인 "권장안 승인"): A. 원본을 보존하고 공간을 적게 씁니다. 다만 overlay를 쓰는 동안 원본 VM을 켜면 안 되므로, 원본도 계속 쓰신다면 B입니다 |
| Q-22 | 확정 | (v3.0) WindowServer에 장치를 보여 주는 켬 조건을 무엇으로 할까? | A) boot-arg 값 추가(예: `vvideo_metal_ws=1`). 커널이 서비스 속성으로 알리고 번들이 읽음 B) 번들이 읽는 설정 파일(예: `/Library/Application Support/VirtioMetal`) C) WindowServer의 launchd 환경 변수 | A. 재부팅으로만 바뀌어 상태가 분명하고, 로그인이 안 될 때 SSH로 boot-args를 고쳐 끌 수 있습니다(REQ-117). (v3.2 정정: 처음에 적은 "OpenCore 부팅 화면에서 boot-args를 고친다"는 이 설정에서 할 수 없음을 WI-14.001에서 확인. 부팅 때마다 `config.plist` 값이 NVRAM에 다시 쓰임) C는 시스템 launchd 설정을 고쳐야 합니다 **확정(2026-12-05, 사용자 지시 "권장안으로 확정"): A.** |
| Q-23 | 확정 | (v3.0) P14에서 커널 user client type 0·4 구현이 필요하다고 나오면? | A) 조사 결과와 규모를 결정 자료에 적고 M8에서 사용자가 정함 B) 커널 작업은 하지 않음(K2 유지). 필요하면 WindowServer 목표 중단 | A. type 0·4가 무엇을 하는지 모르는 지금 정하면 근거가 없습니다 **확정(2026-12-05, 사용자 지시 "권장안으로 확정"): A.** **M8 결정(2026-12-05, WI-14.007, 사용자 결정 "제안대로"): 커널 작업 허용.** type 0 가속 표면(공개 헤더 근거)과 가속기 서비스의 Venus 전송은 하고, type 4·디스플레이 파이프는 근거가 생길 때만(MA-54·55) |
| Q-24 | 확정 | (v3.0) WindowServer 합성의 성능 목표는? | A) M8은 측정만 하고 목표는 M8 결정 때 정함 B) 지금 목표를 정함(예: 1920×1080에서 60 fps) | A. 프레임당 GPU 왕복 수와 10 ms 완료 확인의 영향을 재기 전에는 현실적인 목표를 정할 수 없습니다 **확정(2026-12-05, 사용자 지시 "권장안으로 확정"): A.** **M8 결정(2026-12-05): 목표 없이 판단 실험(WI-14.008) 뒤 다시 정함.** 장치가 만들어지지 않아 측정하지 못함(MA-53) |
| Q-25 | 확정 | (v3.0) compute 실용화 항목(원자 연산, SIMD 그룹, Finder로 연 앱 허용, 번들 배포 묶음)은? | A) WindowServer에 필요한 것만 M8·M9에서, 나머지는 그 뒤 B) M8에 함께 넣음 | A. 사용자가 정한 M8 목표(WindowServer)에 집중하고, 변환기 확장 중 겹치는 부분(수학 함수, `half`)은 REQ-118로 함께 됩니다 **확정(2026-12-05, 사용자 지시 "권장안으로 확정"): A.** |
| Q-26 | 확정 | (v3.0) 대상 OS 빌드는? | A) macOS 15.8.3 `24H241` 유지(NFR-022) B) 새 빌드로 옮김 | A. M7의 비공개 인터페이스 확인이 이 빌드 기준이고, 빌드를 옮기면 M7 결과를 다시 확인해야 합니다 **확정(2026-12-05, 사용자 지시 "권장안으로 확정"): A.** |
| Q-27 | 확정 | (v3.5) WindowServer 합성을 실제로 쓰려면 AMFI 해제(`amfi_get_out_of_my_way=1`, 시스템 전체 코드 서명 검사 꺼짐)가 필요합니다(METAL-ANALYSIS MA-53). 이것을 실사용 설정으로 받아들일까? | A) 시험 VM에서만 쓰고 실사용 판단은 M9 결과 뒤 B) 실사용 VM에서도 받아들임(문서에 위험 명시) C) 받아들이지 않음(WindowServer 합성은 시험용으로만) | A. 지금은 동작하는지조차 확인 전이라 실사용 위험을 정할 근거가 부족합니다. 배포 판단(Q-06) 전에 정합니다. (v3.6) M9a에서 A 유지, M9b 뒤 다시 봅니다. (v3.7) M9b에서도 A 유지, 첫 화면과 성능을 본 뒤 다시 봅니다. (v3.8) M9c에서도 A 유지. (v3.9) M9d(첫 화면)에서도 A 유지, 결함을 고치고 성능을 본 뒤 다시 봅니다. (v4.0) M9e에서도 A 유지, 재질·모달 결함과 잔상을 고치고 성능을 본 뒤 다시 봅니다. (v4.1) M9f에서도 A 유지, 재질·글자·모달 결함을 고치고 성능을 본 뒤 다시 봅니다. (v4.2) M9g에서도 A 유지, 재질 결함과 안정성 시험 뒤 다시 봅니다. (v4.3) M9h에서도 A 유지, 화면 출력 경로 판단과 안정성 시험 뒤 다시 봅니다. (v4.4) M9i에서도 A 유지, P24 안정성 시험 뒤 다시 봅니다. (v4.5) **C로 확정**: 실사용 기본은 M7. 켜고 끄기는 설정 패널(REQ-121), 문제가 생기면 호스트 복구 스크립트(REQ-122) |
| Q-28 | 확정 | (v4.11) Finder로 연 앱에 Metal 장치를 어떻게 허용할까? | A) root 소유 허용 목록 파일(번들 ID 또는 실행 파일 경로) B) `launchctl setenv VVMETAL_ENABLE 1`(로그인 세션의 모든 앱) C) 앱마다 Info.plist·실행 인자 | A. 고른 앱만 허용되고, 권한 검사로 일반 사용자가 범위를 넓히지 못하며, 지우면 바로 원래대로입니다. B는 모든 앱에 퍼져 R-22를 키웁니다. WI-27.004 시작 때 확정 **확정(2026-12-10, 사용자 선택): A.** 관리 스크립트 `metal-apps.sh` |
| Q-29 | 확정 | (v4.11) 어느 macOS 빌드를 조사할까? | A) 최신 macOS 15.x(Sequoia) 빌드 B) macOS 26(Tahoe, Intel 마지막 판) C) 둘 다 | A. 같은 주 버전이라 바뀐 것이 적을 가능성이 크고 시험 VM을 쉽게 만들 수 있습니다. C는 VM 두 개와 공수가 더 듭니다. WI-27.009 시작 때 확정(사용자가 VM 준비) **확정(2026-12-10, 사용자 결정 "Ventura, Sonoma, Tahoe, Sequoia의 이미지에서 차례대로 검증"): A·B에 13·14를 더함.** 결과는 METAL-ANALYSIS MA-114, 지원 판단은 WI-27.010 |
| Q-30 | 확정 | (v4.16) WindowServer 합성 켬 조건을 어느 빌드에서 허용할까? | A) 지금처럼 `24H241`만 B) 지원하는 네 빌드 모두 C) 빌드별 켬 조건 시험을 통과한 빌드만 | C. 켬 조건은 AMFI를 끄고 화면 전체에 영향을 주므로 시험한 빌드만 엽니다. 시험 전에는 A와 같습니다. WI-28.007 시작 때 확정 | **확정(2026-12-11, WI-28.007, 사용자 선택): C.** 지금은 `24H241`만 허용합 **추가(2026-12-13, WI-29.004, 사용자 결정): `22H730`·`23J631`** |
| Q-31 | 확정 | (v4.16) 13·14 사전 확인(WI-28.004)에서 큰 장애(도구 사슬 빌드 불가, kext 로드 불가, 장치 생성 불가)가 나오면? | A) 그 빌드는 이번 Phase에서 빼고 기록 B) 우회 작업을 새 WI로 넣어 계속 C) 그 빌드는 2D 드라이버만 지원 | A. 규모를 모르는 우회로 Phase가 길어지는 것을 막습니다. 장애가 Metal에만 있으면 C가 맞을 수 있습니다. 장애가 나오면 확정 **확정(2026-12-11, 사용자 선택 "계속: MSI-X 조사 + 폴링 대체", WI-28.004): 13·14를 계속 지원 목표로 두고, kext의 MSI-X 등록 실패는 WI-28.006에서 상한 1 man-day로 조사, 해결하지 못하면 폴링으로 대체(MA-120)** |
| Q-32 | 확정 | (v4.20) 켬 조건 시험(WI-29.002·003)에서 어떤 빌드에 공수를 정할 수 없는 큰 결함(로그인 불가, 26에서 늘어난 SPI 요구 등)이 나오면? | A) 그 빌드는 열지 않고 결과와 원인 후보를 기록 B) 수정 WI를 새로 넣어 계속 C) 그 빌드는 시험 기능으로도 열지 않고 다음 Phase 후보로 | A. 다른 빌드의 진행을 막지 않고, 원인 후보가 남아 나중에 다시 판단할 수 있습니다. **2026-12-13 B로 확정**(사용자 결정) |
| Q-33 | 확정 | (v4.20) 켬 조건의 매핑 실패를 어떻게 줄일까? | A) 큰 올리기를 정해진 크기로 나누고 임시 버퍼 크기·상한 조정(번들만) B) 쓰지 않는 blob을 일찍 돌려주기(커널·번들) C) 호스트 `hostmem` 늘리기(QEMU 설정, 사용자 VM 설정 변경) | A와 B를 측정 결과(WI-29.005)에 따라. C는 사용자 환경을 바꾸므로 측정에서 창 몫 자체가 한계로 나올 때만 사용자 결정. WI-29.005 끝에 확정 **확정(2026-12-13, 사용자 결정): D + A2.** D) WindowServer 컨텍스트의 커널 창 몫을 192 MiB로(측정 뒤 더한 안), A2) 복사가 없는 사용은 임시 버퍼를 빌리지 않기(MA-131) |
| Q-34 | 확정 | (v4.20) 허용 앱 호환성 시험에 외부 공개 예제를 쓸까? | A) 우리 시험 프로그램만 B) 라이선스(MIT·BSD·Apache-2.0)와 SHA256을 확인하고 사용자 승인을 받은 공개 예제도 씀(저장소에는 넣지 않음) | B. 일반 앱의 장치 선택·기능 조회 방식을 우리 프로그램만으로는 다 볼 수 없습니다. WI-29.008 시작 때 확정 **확정(2026-12-13, 사용자 결정): A.** `mtlcompat`과 macOS 프레임워크로 시험(MA-134) |
| Q-35 | 확정 | (v4.25) 종료·재시작 멈춤이 없어지는 VM 구성을 찾으면 어떻게 할까? | A) 구성 변경 방법을 문서로 안내하고, 사용자 VM에는 확인을 받아 적용 B) 문서 안내만 C) 알려진 제약으로 둠 | A. 멈출 때마다 VM을 강제로 리셋해야 해서 실제로 불편하고 파일 손상 위험도 있습니다. 구성을 찾지 못하면 C. WI-30.002 끝에 확정 **확정(2026-12-14, 사용자 결정): A.** QEMU에서 `isa-applesmc`를 빼고 `VirtualSMC`만 씀. 시험 VM 다섯에 적용(MA-146) |
| Q-36 | 확정 | (v4.25) 호스트 QEMU를 11 이상으로 올릴까? | A) 비교 결과가 좋으면 권장 버전으로 안내하고 사용자 호스트도 올림 B) 10.0.13을 유지하고 11은 선택으로 안내 C) 10.0.13만 지원 | 비교(WI-30.003)에서 지연이 줄고 회귀가 없으면 A, 일부만 좋으면 B. 모든 VM에 영향을 주는 호스트 변경이라 사용자가 정합니다. WI-30.003 끝에 확정 **확정(2026-12-15, 사용자 결정): C.** QEMU 11과 backports 패키지는 쓰지 않고, virt-manager가 쓰는 배포판 QEMU(지금 Debian trixie 10.0.13)를 기본으로 함. WI-30.003 취소 |
| Q-37 | 확정 | (v4.25) argument buffer를 어떤 방식으로 구현할까? | A) 버퍼 안에 장치 주소와 자원 번호를 넣고 셰이더가 읽음(Vulkan buffer device address, descriptor indexing) B) 만들 때 내용을 파이프라인 바인딩으로 펼침 C) 이번에는 넣지 않음 | A. 실행 중에 내용이 바뀌는 앱도 동작합니다. 다만 게스트 장치에 필요한 기능이 모두 있어야 하므로 WI-30.005에서 확인한 뒤 확정 **확정(2026-12-15, 권장안 적용: 사용자가 밤 동안 권장안으로 진행하도록 위임): A.** 필요한 장치 기능이 모두 있음(MA-147) |
| Q-38 | 확정 | (v4.25) 어떤 새 macOS 빌드를 더할까? | A) 지원 중인 버전(13·14·15·26)의 최신 빌드 B) 26만 C) 더하지 않음 | A. 보안 업데이트를 설치한 사용자가 계속 쓸 수 있습니다. 빌드마다 시험이 필요하므로 그때 나온 빌드 수를 보고 확정합니다. WI-30.012 시작 때 확정 **확정(2026-12-15, 사용자 결정): A.** 새 빌드는 15.8.4 `24H326`·26.7.4 `25G429`(13·14는 새 빌드 없음). 둘 다 지원 목록에 넣고, WindowServer 합성은 15.8.4만 허용(26.7.4는 MA-142 충돌이 남음, MA-151) |
| Q-39 | 확정 | (v4.25) 바이너리를 배포할까(WI-26.009 재검토)? | A) 지금처럼 소스만 B) GitHub 릴리스에 배포 묶음 첨부 | A. R-15·R-21의 판단이 바뀔 새 근거가 없으면 유지합니다. 판단은 사용자가 합니다. WI-30.013에서 확정 **확정(2026-12-15, 사용자 결정): A.** 판단을 바꿀 새 근거가 없음(R-15 전문가 확인 전). 배포 묶음은 만들어 시험하되 첨부하지 않음(WI-30.013) |
| Q-40 | 확정 | (v4.31) 26의 합성 충돌 대응 결과를 어떻게 반영할까? | A) 정한 횟수의 켬 조건 시험에서 충돌 0이면 26 빌드를 합성 허용에 더함 B) 충돌이 줄기만 해도 경고와 함께 허용 C) 고치지 못하면 지금처럼 허용하지 않음 | A, 못 고치면 C. 가끔 나는 충돌은 로그인 세션을 끝내므로 0이 아니면 허용하지 않습니다. WI-31.004에서 확정 **확정(2026-12-16, 사용자 결정): C.** 26은 WindowServer 합성을 허용하지 않음. 로그인 세션이 시작될 때(로그인 7~8초 뒤) 메뉴 막대 요소가 붙으면서 Core Animation 단언으로 WindowServer가 거의 매번 충돌해 세션이 끝나고(MA-158·159), 드라이버 쪽 완화는 찾지 못함(MA-161) |
| Q-41 | 확정 | (v4.31) 앱 Metal 기능을 어디까지 더할까? | A) 쓰임 조사(시스템 프레임워크·시험 앱·공개 예제)에서 쓰이는 것이 확인된 기능부터 B) 남은 거절과 없는 기능 전부 C) 카운터와 간접 명령 버퍼만 | A. 공수가 큰 기능(간접 명령 버퍼, 테셀레이션)은 쓰임이 확인될 때만 넣습니다. WI-32.001에서 확정 **확정(2026-12-16, 사용자 결정): B.** 남은 거절과 없는 기능을 모두 넣음. 쓰임 조사(MA-165)에서 시스템 프레임워크의 쓰임은 확인되지 않음. 장치가 지원하지 않는 ASTC와 `Depth24Unorm_Stencil8`은 번들 쪽 대체 구현(ASTC는 올릴 때 풀어서 저장, D24S8은 D32S8로 대체)으로 넣고, 대체할 수 없는 부분은 지원하지 않는다고 답함 |
| Q-42 | 확정(v4.34, 2026-12-17, 권장안 적용(사용자 위임 2026-12-16)): A의 판정 결과 NFR-020 안의 근거가 없어 알려진 한계로 확정, 바이너리 분석은 D(OSX-VirtioMETAL2 후보, METAL-DESIGN §10.9) | (v4.31) 투명 효과를 다시 시도할까? | A) 새 근거가 있으면 프로토타입, 없으면 알려진 한계로 확정 B) 근거 없이 블랙박스 응답 실험(NFR-020 v3.3 범위)까지 C) 시작하지 않음 D) 바이너리 분석이 필요하면 별도 프로젝트 OSX-VirtioMETAL2(라이선스 변경)로 넘김 | A, 바이너리 분석 없이는 안 되면 D. M9 판정의 근거 부족이 그대로면 같은 결론이 나므로, 새 근거를 먼저 찾습니다. WI-33.002에서 확정 |

## 13. 참고 자료

| 자료                                                         | 용도                                     |
| ------------------------------------------------------------ | ---------------------------------------- |
| OASIS *Virtual I/O Device (VIRTIO) Version 1.2/1.3* — §4.1 PCI 전송, §2.7 split virtqueue, §5.7 GPU Device | 전송 계층과 GPU 명령의 기준 사양 |
| Apple `Kernel.framework` 헤더: `IOFramebuffer.h`, `IOGraphicsTypes.h`, `IOPCIDevice.h` (설치된 SDK) | IOKit API 기준 |
| Apple IOGraphics 오픈소스 (apple-oss-distributions/IOGraphics) | `IONDRVFramebuffer` 동작, 모드 처리 참고 |
| QEMU `hw/display/virtio-gpu*.c`, `virtio-vga.c` (GPL — 동작 이해용, 복사 금지) | 호스트 쪽 동작·BAR 배치 확인 |
| OpenCore Configuration.pdf — `Kernel > Add`, `UEFI > Output`  | 설치·롤백 절차                           |
| VirtioVGA 저장소(`good-ghost/OSX-VirtioVGA`) `docs/METAL-REVIEW.md`, `docs/DEVELOP_PROCESS.md` (2026-12-03) | Metal 선택지 검토, 0.9.3까지의 진행 기록 (v2.0) |
| Apple *Metal Shading Language Specification*, Metal API 공개 문서, SDK의 `Metal.framework` 헤더 | Metal API 동작 기준 (v2.0) |
| Khronos *SPIR-V Specification* 1.6, *Vulkan* 1.3 사양, SPIRV-Tools(`spirv-val`) | 변환 결과와 검증 기준 (v2.0) |
| LLVM Bitcode File Format 문서 | AIR 비트코드 읽기 (v2.0) |
