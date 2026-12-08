# 보안 정책

[English](SECURITY.en.md) | 한국어

OSX-VirtioMETAL(VirtioVGA)은 macOS 커널 확장(kext)과, 거의 모든 GUI 프로세스에 로드되는 Metal 번들을 포함합니다. 결함이 시스템 전체에 영향을 줄 수 있으므로 보안 문제는 공개 이슈가 아니라 아래 방법으로 알려 주세요.

## 지원하는 버전

| 버전 | 보안 수정 |
| ---- | --------- |
| 0.11.x | 받음 |
| 0.10.x 이하 | 받지 않음(최신 버전으로 올려 주세요) |

지원하는 macOS 빌드는 `24H241`(macOS 15.8.3, x86_64)뿐입니다.

## 알리는 방법

- GitHub의 **비공개 취약점 신고**를 써 주세요: 저장소의 **Security** 탭 > **Report a vulnerability**.
- 공개 이슈, 풀 리퀘스트, 토론에는 취약점의 세부 내용을 적지 말아 주세요.
- 다음을 함께 알려 주시면 확인이 빠릅니다.
  - 영향받는 구성 요소(kext, Metal 번들, 설정 패널, 스크립트 등)와 버전
  - macOS 빌드, QEMU·virglrenderer 버전, 관련 boot-args(`vvideo_*` 등)
  - 재현 방법과, 가능하면 패닉 보고서나 충돌 보고서
  - 영향(권한 상승, 커널 메모리 손상, 서비스 거부 등)

## 처리

- 개인이 운영하는 시험 단계 프로젝트라 응답과 수정 일정을 약속할 수 없습니다. 받은 신고는 확인하는 대로 답하고, 수정이 나오면 릴리스 기록에 적습니다.
- 수정이 공개되기 전까지는 내용을 공개하지 말아 주세요. 신고자를 기록에 밝힐지는 신고자의 뜻을 따릅니다.

## 범위

대상:

- 이 저장소의 코드: `kext/`, `kext-helper/`, `bundle/`, `converter/`, `mesa/`, `prefpane/`, `packaging/`, `scripts/`, `tools/`
- 예: kext user client의 입력 검증 누락, 허용하지 않은 프로세스에서 Metal 장치가 만들어지는 문제, 설정 패널·스크립트의 권한 처리 결함

대상이 아닌 것:

- macOS, QEMU, virglrenderer, Mesa, LLVM, OpenCore 자체의 결함(각 프로젝트에 알려 주세요)
- 설계상 낮추는 보안 설정: Metal 번들 설치에 필요한 SIP 0x203, WindowServer 합성(시험 기능)을 켤 때 꺼지는 AMFI. 이는 [README](README.md)의 "사용 전에 알아 둘 것"과 [docs/METAL.md](docs/METAL.md) §8에 적힌 알려진 위험입니다
- 시험용이 아닌 환경(실사용 Mac, 원본 VM)에 설치해 생긴 문제
