# 제3자 구성 요소와 고지

[English](THIRD-PARTY-NOTICES.en.md) | 한국어

이 프로젝트(OSX-VirtioMETAL, VirtioVGA)의 소스는 [MIT](LICENSE)입니다. 이 문서는 빌드 결과물에 함께 들어가는 제3자 구성 요소와, 그 고지가 배포물의 어디에 있는지를 정리합니다. 고지 전문은 빌드할 때 `scripts/make-notices.sh`가 실제로 쓰인 파일에서 모아 `THIRD-PARTY-NOTICES.txt`로 만듭니다.

## 배포물에 들어가는 제3자 코드

| 구성 요소 | 들어가는 곳 | 라이선스 | 고지 |
| --------- | ----------- | -------- | ---- |
| Mesa 3D, Venus Vulkan 드라이버(`libvulkan_virtio.dylib`) | `VirtioMetal.bundle/Contents/Frameworks` | 대부분 MIT. 일부 파일은 Apache-2.0(Khronos 헤더), BSL-1.0(C11 스레드), BSD-2-Clause(xxhash), BSD(softfloat), zlib, SGI Free Software License B, 퍼블릭 도메인, BLAKE3(CC0-1.0 선택) | `THIRD-PARTY-NOTICES.txt`의 Mesa 절: 쓰인 파일 470개의 저작권 표기와 라이선스 전문(SPDX 표기는 Mesa `licenses/` 전문, 그 밖은 파일 머리말 문구) |
| LLVM(Support·Core·BitReader 등, 정적 링크) | `VirtioMetal.bundle/Contents/MacOS/VirtioMetal` | Apache-2.0 WITH LLVM-exception. 안에 든 제3자 코드: xxhash(BSD-2-Clause), Henry Spencer regex(BSD), OpenBSD strlcpy(ISC), ConvertUTF(Unicode), MD5(퍼블릭 도메인) | `THIRD-PARTY-NOTICES.txt`의 LLVM 절, `LLVM-LICENSE.TXT` |

고지가 들어가는 곳:

- `VirtioMetal.bundle/Contents/Resources/THIRD-PARTY-NOTICES.txt` (그리고 `MESA-LICENSE.rst`, `LLVM-LICENSE.TXT`)
- 설치 패키지: `/Library/Application Support/VirtioVGA/LICENSE`, `THIRD-PARTY-NOTICES.txt`
- 설정 패널: 시스템 설정 > VirtioVGA > **라이선스…** 버튼(패널 번들 안 `THIRD-PARTY-NOTICES.txt`)

kext, 보조 kext, 설정 패널, 창 크기 에이전트, `vvstat`, 스크립트는 이 프로젝트의 코드만으로 되어 있습니다(macOS 시스템 프레임워크에만 링크).

## 배포물에 들어가지 않는 것

| 구성 요소 | 쓰이는 곳 | 비고 |
| --------- | --------- | ---- |
| Vulkan 헤더(Khronos, Apache-2.0·MIT) | 번들 빌드 때 포함 | 헤더의 선언만 씀 |
| Apple SDK, Xcode, Metal 컴파일러 | 빌드 | 재배포하지 않음. 시험 fixture(`converter/tests/fixtures`)는 이 저장소의 `.metal` 소스를 Apple Metal 컴파일러로 컴파일한 결과 |
| QEMU, virglrenderer, OpenCore, OSX-KVM | 호스트·부팅 환경 | 각자의 라이선스. 이 저장소에 넣지 않음 |
| Apple 셰이더(WindowServer·QuartzCore) | 분석(METAL-ANALYSIS) | 저장소에 넣지 않음(NFR-020, 실행 중에 모은 비트코드는 저장소 밖에만 둠) |
| Mesa 소스 | `mesa/patches/`의 패치 1개 | Mesa Venus 파일(MIT)을 고치는 패치. 새 파일은 없음 |

## 상표

Apple, macOS, Metal, Mac은 미국과 다른 나라에서 등록된 Apple Inc.의 상표입니다. Vulkan과 SPIR-V는 Khronos Group Inc.의 (등록) 상표입니다. 이 프로젝트는 Apple Inc. 또는 Khronos Group과 관계가 없고, 그들이 승인하거나 후원하지 않습니다. 상표는 호환 대상을 가리키는 데에만 씁니다.
