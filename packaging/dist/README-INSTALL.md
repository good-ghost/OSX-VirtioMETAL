# OSX-VirtioMETAL @VERSION@ 설치 안내

[English](README-INSTALL.en.md) | 한국어

QEMU `virtio-vga-gl`(Venus) 위의 macOS 게스트를 위한 실험용 드라이버입니다. **시험 단계입니다.** 시험용 VM(디스크 사본을 만들어 둔 VM)에만 설치해 주세요.

| 항목 | 조건 |
| ---- | ---- |
| macOS | x86_64 13.7.8 `22H730`, 14.8.9 `23J631`, 15.8.3 `24H241`, 15.8.4 `24H326`, 26.7.3 `25G342`, 26.7.4 `25G429`. 다른 빌드에서는 Metal 장치가 생기지 않습니다. WindowServer 합성(시험 기능)은 `22H730`·`23J631`·`24H241`·`24H326`에서만 켤 수 있고, 13·14는 드라이버가 폴링으로 동작합니다. 시스템 잠자기는 끄고 쓰세요(INSTALL §8) |
| 호스트 | QEMU 10.0.13에서 시험함. `-device virtio-vga-gl,venus=on,blob=on,hostmem=256M`, `-display gtk,gl=on`(또는 같은 GL 표시). OpenCore가 `VirtualSMC`를 넣으면 QEMU의 `isa-applesmc`는 빼 주세요(종료·재시작이 가끔 멈춤, INSTALL §2.1) |
| 부트로더 | OpenCore |
| 서명 | 없음. Apple 서명·공증을 받지 않았습니다 |

자세한 설명은 저장소 문서에 있습니다: [INSTALL](https://github.com/good-ghost/OSX-VirtioMETAL/blob/v@VERSION@/docs/INSTALL.md), [METAL](https://github.com/good-ghost/OSX-VirtioMETAL/blob/v@VERSION@/docs/METAL.md), [README "사용 전에 알아 둘 것"](https://github.com/good-ghost/OSX-VirtioMETAL/blob/v@VERSION@/README.md).

## 묶음 구성

| 파일 | 내용 |
| ---- | ---- |
| `VirtioVGA-@VERSION@.pkg` | 2D 드라이버 kext, OpenCore 보조 kext와 설정 스크립트, 설정 패널, 창 크기 에이전트, 제거 스크립트 |
| `VirtioMetal.bundle` | Metal 번들(선택, Venus·Vulkan으로 호스트 GPU 사용) |
| `metal-bundle.sh` | Metal 번들 설치·제거 |
| `LICENSE`, `THIRD-PARTY-NOTICES.txt` | 이 프로젝트의 MIT 라이선스와 제3자 고지(Mesa, LLVM) |
| `SHA256SUMS` | 파일별 SHA-256 |

먼저 파일이 맞는지 확인합니다.

```bash
shasum -a 256 -c SHA256SUMS
```

## 1. 드라이버 설치

1. 패키지를 설치합니다. 서명이 없어 Finder에서 열면 막힐 수 있으니 터미널에서 설치합니다.
   ```bash
   sudo installer -pkg VirtioVGA-@VERSION@.pkg -target /
   ```
   SIP가 아직 켜진 새 VM에서는 kext 등록을 OpenCore 설정 뒤로 미룬다는 안내가 나옵니다(설치는 성공).
2. 처음 한 번 OpenCore 설정을 합니다. EFI를 찾아 `config.plist`를 백업한 뒤 보조 kext와 설정을 넣습니다(INSTALL §2).
   ```bash
   sudo "/Library/Application Support/VirtioVGA/opencore-setup.sh"
   ```
   1번에서 등록을 미뤘다면 "완료했습니다(1/2)"가 나옵니다. 재부팅한 뒤 같은 명령을 한 번 더 실행합니다. 이번에는 kext를 등록하고 보조 kext를 켭니다.
3. 재부팅한 뒤 확인합니다.
   ```bash
   "/Library/Application Support/VirtioVGA/vvstat"
   ```

## 2. Metal 번들 (선택)

Metal 번들은 `/Library/GPUBundles`에 들어가야 하고, 이 폴더는 SIP가 막습니다. 그래서 **SIP를 0x203(파일 시스템 보호 해제)으로 낮춰야** 합니다. 시험용 VM에서만 해 주세요.

1. EFI를 마운트하고 `config.plist`를 백업합니다(`diskutil list`로 OpenCore EFI를 확인해 `disk0s1` 자리에 넣습니다).
   ```bash
   sudo diskutil mount disk0s1
   ```
   ```bash
   sudo cp -p /Volumes/EFI/EFI/OC/config.plist /Volumes/EFI/EFI/OC/config.plist.bak-metal
   ```
2. SIP를 0x203으로 하고, boot-args에 `vvideo_3d=1 vvideo_metal=1`을 넣습니다. 기존 boot-args가 있으면 그 값 뒤에 붙여 주세요.
   ```bash
   sudo plutil -replace NVRAM.Add.7C436110-AB2A-4BBB-A880-FE41995C9F82.csr-active-config -data AwIAAA== /Volumes/EFI/EFI/OC/config.plist
   ```
   ```bash
   sudo /usr/libexec/PlistBuddy -c "Set :NVRAM:Add:7C436110-AB2A-4BBB-A880-FE41995C9F82:boot-args keepsyms=1 vvideo_3d=1 vvideo_metal=1" /Volumes/EFI/EFI/OC/config.plist
   ```
   ```bash
   plutil -lint /Volumes/EFI/EFI/OC/config.plist
   ```
3. 재부팅한 뒤 번들을 설치하고, 다시 재부팅합니다.
   ```bash
   sudo ./metal-bundle.sh install
   ```
4. 확인: `./metal-bundle.sh status`. 장치는 허용한 프로세스(환경 변수 `VVMETAL_ENABLE=1`로 실행했거나 `metal-apps.sh`로 허용한 앱)에만 보입니다(METAL §3).

WindowServer 합성(시험 기능, 기본 꺼짐)은 시스템 설정의 VirtioVGA 패널에서 켜고 끕니다. 켜면 **AMFI(시스템 전체 코드 서명 검사)가 꺼집니다.** 위험과 되돌리는 방법은 METAL §8과 패널의 설명을 먼저 읽어 주세요.

## 3. 제거

```bash
sudo ./metal-bundle.sh purge
```
```bash
sudo "/Library/Application Support/VirtioVGA/uninstall.sh"
```

그다음 재부팅합니다. SIP를 0x201로 되돌리려면 번들을 지운 뒤 `config.plist`를 백업본으로 돌리거나 `csr-active-config`를 `AQIAAA==`로 바꿉니다.

## 4. 문제가 생기면

- 로그인이 안 되거나 화면이 이상하면: INSTALL §7(Recovery·호스트 복구), METAL §8.2(호스트에서 SSH로 기본 상태로 되돌리기).
- 디스크 사본으로 되돌리는 것이 가장 확실합니다.
- 보안 문제는 공개 이슈가 아니라 [SECURITY.md](https://github.com/good-ghost/OSX-VirtioMETAL/blob/main/SECURITY.md)의 방법으로 알려 주세요.
