# 설치·설정·롤백 절차

[English](INSTALL.en.md) | 한국어

대상 환경: OSX-KVM 게스트 macOS 13·14·15·26(지원 빌드는 아래 표), OpenCore 1.0.6·1.0.8, EFI 파티션 `disk0s1`, QEMU `-device virtio-vga`.
2026-11-25 기준으로 다시 썼습니다(WI-5.009). 설정이 바뀌면 이 문서도 고칩니다.

kext는 커널에서 돕니다. 설치·갱신할 때마다 §1의 준비를 먼저 해 주세요.

**새 VM에 설치할 때는 [NEW-VM-INSTALL.md](NEW-VM-INSTALL.md)(pkg)를 따라 주세요.** 이 문서는 소스에서 빌드해 개별 파일을 손으로 설치·교체하는 개발용 절차와 설정·롤백의 상세를 다룹니다. 0.9.0에서 이름이 바뀌었습니다(`VirtioVideo` → `VirtioVGA`, bundle id `local.virtiovideo.*` → `local.virtiovga.*`).

## 지원 macOS 빌드

| macOS | 빌드 | 2D 드라이버 | 인터럽트 | 허용한 앱의 Metal | WindowServer 합성(시험 기능) |
| ----- | ---- | ----------- | -------- | ----------------- | ---------------------------- |
| 13.7.8 Ventura | `22H730` | 됨 | 폴링 | 됨 | 허용(0.15.0부터) |
| 14.8.9 Sonoma | `23J631` | 됨 | 폴링 | 됨 | 허용(0.15.0부터) |
| 15.8.3 Sequoia | `24H241` | 됨 | MSI-X | 됨 | 허용 |
| 15.8.4 Sequoia | `24H326` | 됨 | MSI-X | 됨(0.16.0부터) | 허용(0.16.0부터) |
| 26.7.3 Tahoe | `25G342` | 됨 | MSI-X | 됨 | 허용하지 않음(켜면 WindowServer가 충돌) |
| 26.7.4 Tahoe | `25G429` | 됨 | MSI-X | 됨(0.16.0부터) | 허용하지 않음(켜면 WindowServer가 충돌) |

- 모두 x86_64입니다. 위 빌드 밖에서는 2D 드라이버가 로드돼도 Metal 장치를 만들지 않습니다(빌드마다 비공개 인터페이스를 확인함). 같은 macOS 버전이라도 빌드가 다르면 지원 밖입니다.
- 13·14는 PCI 계층이 MSI-X를 구성하지 않아 드라이버가 폴링(일이 있는 동안 1 ms, 쉴 때 10 ms)으로 동작합니다. 화면 속도는 같고 쉬는 동안 CPU 사용은 MSI-X와 비슷합니다.
- WindowServer 합성은 빌드마다 켬 조건 시험을 통과한 빌드에서만 켤 수 있습니다(0.14.0은 15.8.3 `24H241`만, 0.15.0부터 13.7.8 `22H730`과 14.8.9 `23J631`도, 0.16.0부터 15.8.4 `24H326`도). 다른 빌드에서는 `metal-ws.sh on`과 설정 패널이 켜지 않습니다. 26.7.3과 26.7.4는 합성을 켜면 로그인할 때마다(로그인 7~8초 뒤, 메뉴 막대 항목이 붙을 때) WindowServer가 거의 매번 충돌해 로그인 세션이 끝나고 로그인 화면으로 돌아가므로 허용하지 않습니다. macOS Core Animation의 임시 표면 관리 안에서 나는 충돌이고, 우리 번들이 받는 요청은 15와 같으며 드라이버 쪽 응답을 바꿔도 막지 못했습니다(MA-142, MA-158, MA-161, Q-40 C 2026-12-16).
- 새 macOS 빌드를 점검해 목록에 더하는 순서는 [DEBUGGING.md](DEBUGGING.md) §4.1에 있습니다.
- 10비트 동영상은 화면에 나오지 않습니다(빈 자리로 보임). Metal 번들이 없어도 같으며, macOS가 화면을 소프트웨어로 합성할 때의 한계로 보입니다. 14의 기본 배경이 10비트 동영상이라 로그인 뒤 배경이 사라지면 정지 이미지 배경으로 바꿉니다.

## 구성 한눈에 보기

| 구성 요소 | 위치 | 로드 방식 | 역할 |
| --------- | ---- | --------- | ---- |
| `VirtioVGA.kext` (본 드라이버) | `/Library/Extensions` | 보조 kernel collection (`kmutil load -z -p` 후 재부팅) | virtio-gpu 장치 초기화, `IOFramebuffer`, 화면 전송, 커서, EDID |
| `VirtioVGANdrvBlocker.kext` (보조) | `EFI/OC/Kexts` | OpenCore 주입 (Boot KC) | 부팅 초기에 GPU PCI 장치에 `AAPL,iokit-ignore-ndrv`를 붙여 IONDRV가 붙지 않게 합니다 |
| `vvresize` (로그인 항목 이름 "VirtioVGA Dynamic Resize", 0.11.0부터 앱 번들 `VirtioVGA Dynamic Resize.app`) | pkg: `/Library/Application Support/VirtioVGA` + `/Library/LaunchAgents`, 개발용: `~/Library/Application Support/VirtioVGA` (`scripts/vvresize-agent.sh install`) | 로그인 때 시작 | 호스트 창 크기 자동 전환을 마무리합니다 (§5.4). 둘 중 하나만 둡니다 |
| 도구 (pkg) | `/Library/Application Support/VirtioVGA` | — | `opencore-setup.sh`(OpenCore 설정), `uninstall.sh`(제거), `vvstat`(상태 조회), `metal-ws.sh`(WindowServer 합성 켬 조건 전환, 0.11.0), `metal-apps.sh`(Finder로 연 앱의 Metal 허용 목록, 0.13.0), `display-modes.sh`(HiDPI와 1:1 해상도를 모두 보이기, 0.15.0) |
| 설정 패널 (pkg, 0.11.0) | `/Library/PreferencePanes/VirtioVGA.prefPane` | 시스템 설정 맨 아래 **VirtioVGA** | WindowServer Metal 합성(시험 기능)을 켜고 끄고, 상태·설명·되돌리는 방법을 보여 줍니다([METAL.md](METAL.md) §8). 개발용 설치: `prefpane/build.sh && sudo scripts/prefpane.sh install` |

- 본 드라이버를 OpenCore로 주입하지 않는 이유: IOGraphicsFamily 심볼을 쓰는 kext는 OpenCore 주입으로 로드되지 않습니다(T-04).
- SIP: `csr-active-config` = `01020000`(0x201, Kext Signing만 해제). 이보다 더 풀지 않습니다.
- kext 교체는 **재부팅으로** 합니다. 화면을 맡은 동안 `kmutil unload`를 하면 VM이 패닉 상태로 멈춥니다(NFR-003 v1.3, WI-5.003).

## 1. 준비 (설치·갱신할 때마다)

1. **호스트 디스크 스냅샷**을 만들어 주세요. VM을 끈 상태에서 실행합니다 (켜진 상태의 qcow2에 `qemu-img snapshot`을 쓰면 이미지가 손상될 수 있습니다).

   ```bash
   qemu-img snapshot -c before-virtiovga-<날짜> <게스트 디스크 이미지 경로>.qcow2
   ```

   목록 확인과 복원:

   ```bash
   qemu-img snapshot -l <게스트 디스크 이미지 경로>.qcow2
   ```

   ```bash
   qemu-img snapshot -a before-virtiovga-<날짜> <게스트 디스크 이미지 경로>.qcow2
   ```

   게스트 디스크가 qcow2가 아니면 이미지 파일을 복사해 둡니다.

2. 빌드와 시험: `scripts/build.sh`, `scripts/test.sh` (둘 다 종료 코드 0), `kmutil libraries -p build/VirtioVGA.kext` (종료 코드 0).
3. 설치할 빌드의 dSYM이 `build/dsym-archive/<UUID>.dSYM`에 있는지 확인해 주세요 (패닉 분석에 필요, [DEBUGGING.md §2.3](DEBUGGING.md)). UUID: `dwarfdump --uuid build/VirtioVGA.kext/Contents/MacOS/VirtioVGA`

## 2. 처음 한 번만 하는 설정 (OpenCore)

EFI를 마운트합니다 (관리자 비밀번호, 사용자가 직접 입력). 마운트 위치 `/Volumes/EFI`, 재부팅하면 풀립니다.

```bash
sudo diskutil mount disk0s1
```

고치기 전에 백업해 주세요 (§9 목록에 적습니다).

```bash
sudo cp -p /Volumes/EFI/EFI/OC/config.plist /Volumes/EFI/EFI/OC/config.plist.bak-<날짜>-<사유>
```

`packaging/opencore-setup.sh`(pkg에서는 `/Library/Application Support/VirtioVGA/opencore-setup.sh`)가 아래 설정과 보조 kext 복사를 백업 후 한 번에 합니다. SIP가 켜진 새 VM에 pkg로 설치하면 pkg가 본 kext 등록을 미루고("등록 대기"), 이 스크립트는 첫 실행에서 SIP만 낮추고 보조 kext를 꺼 둔 채 "완료했습니다(1/2)"로 끝납니다. 재부팅한 뒤 한 번 더 실행하면 본 kext를 등록하고 보조 kext를 켭니다(WI-28.002. 본 kext 없이 IONDRV를 막으면 부팅 화면이 멈춘 채 남기 때문입니다). 손으로 할 때는 `config.plist`에 다음이 있어야 합니다.

| 위치 | 값 |
| ---- | -- |
| `NVRAM > Add > 7C436110-AB2A-4BBB-A880-FE41995C9F82 > csr-active-config` | `01020000` (data) |
| `NVRAM > Delete > 7C436110-…` | `csr-active-config`, `boot-args` 포함 |
| `NVRAM > Add > 7C436110-… > boot-args` | `keepsyms=1` (기본) |
| `Kernel > Add` VirtioVGANdrvBlocker | `Arch x86_64`, `BundlePath VirtioVGANdrvBlocker.kext`, `ExecutablePath Contents/MacOS/VirtioVGANdrvBlocker`, `PlistPath Contents/Info.plist`, `MinKernel 24.0.0`, `Enabled true`. Lilu·WhateverGreen보다 뒤 |
| `Kernel > Add` VirtioVGA (예전 OpenCore 주입 항목) | 있으면 `Enabled false` (2026-11-24부터) |

- data 값은 PlistBuddy로 넣으면 ASCII 문자열로 들어갑니다. `plutil -replace … -data AQIAAA==`(= `01020000`)를 씁니다.
- 배열에 항목을 넣을 때는 PlistBuddy 대신 `plutil -insert Kernel.Add -json '{…}' -append`를 씁니다 (PlistBuddy로 넣으면 위치가 어긋났습니다).
- 수정 후 `plutil -lint /Volumes/EFI/EFI/OC/config.plist`가 `OK`여야 합니다.

보조 kext 복사 (처음, 그리고 보조 kext를 바꿀 때):

```bash
sudo rm -rf /Volumes/EFI/EFI/OC/Kexts/VirtioVGANdrvBlocker.kext && sudo ditto --norsrc --noextattr build/VirtioVGANdrvBlocker.kext /Volumes/EFI/EFI/OC/Kexts/VirtioVGANdrvBlocker.kext && sudo dot_clean -m /Volumes/EFI/EFI/OC
```

재부팅 후 `csrutil status`가 Custom Configuration(Kext Signing: disabled)인지 봐 주세요.

### 2.1 QEMU의 `isa-applesmc`를 뺍니다 (권장)

OpenCore가 `VirtualSMC.kext`를 넣는 구성이면 QEMU 실행 스크립트에서 `-device isa-applesmc,…` 줄을 빼 주세요. 둘을 함께 쓰면 26과 14에서 종료·재시작이 가끔 멈춥니다(26에서 60번 중 9번). 하나만 쓰면 60번 모두 정상이었습니다(MA-146).

- 빼기 전에 `VirtualSMC`가 로드되는지 확인합니다: `kmutil showloaded --list-only | grep VirtualSMC`. 나오지 않으면 `isa-applesmc`를 빼지 마세요. 둘 다 없으면 macOS가 부팅하지 않을 수 있습니다(시험하지 않음).
- 되돌리려면 그 줄을 다시 넣습니다.

### 2.2 OpenCore 1.0.6 → 1.0.8 올리기 (선택)

멈춤을 고치지는 않습니다. 13·14·15·26의 시험 VM에서 이 절차로 올려 회귀가 같음을 확인했습니다(MA-146). **먼저 VM을 끄고 디스크 이미지를 복사해 두세요.** 공식 저장소(`acidanthera`)의 릴리스에서 `OpenCore-1.0.8-RELEASE.zip`을 받아 `~/Downloads/OpenCore-1.0.8-RELEASE`에 풀고 EFI를 마운트한 뒤 실행합니다.

```bash
cd ~/Downloads/OpenCore-1.0.8-RELEASE/X64/EFI && sudo cp BOOT/BOOTx64.efi /Volumes/EFI/EFI/BOOT/ && sudo cp OC/OpenCore.efi /Volumes/EFI/EFI/OC/ && for f in $(ls /Volumes/EFI/EFI/OC/Drivers); do [ -f OC/Drivers/$f ] && sudo cp OC/Drivers/$f /Volumes/EFI/EFI/OC/Drivers/; done
```

```bash
i=0; while sudo /usr/libexec/PlistBuddy -c "Print :UEFI:Drivers:$i" /Volumes/EFI/EFI/OC/config.plist >/dev/null 2>&1; do sudo /usr/libexec/PlistBuddy -c "Add :UEFI:Drivers:$i:HideVerbose bool false" /Volumes/EFI/EFI/OC/config.plist; i=$((i+1)); done
```

```bash
sudo ~/Downloads/OpenCore-1.0.8-RELEASE/Utilities/ocvalidate/ocvalidate /Volumes/EFI/EFI/OC/config.plist
```

`No issues found`가 나온 뒤 재시작하고, `nvram 4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:opencore-version`이 `REL-108`로 시작하는지 봅니다. `config.plist`·`Kexts`·`ACPI`는 덮어쓰지 않습니다. `Lilu`(1.7.2)와 `VirtualSMC`(1.3.8)는 `EFI/OC/Kexts`의 같은 이름 폴더를 바꿉니다. `WhateverGreen`을 쓰는 구성이면 1.7.1로 같은 방법으로 바꿀 수 있습니다(시험 VM 네 빌드에서 회귀와 재시작 40번이 같음). 1.0.6이 아닌 버전에서 올리면 바뀐 설정 항목이 더 있을 수 있으니 `ocvalidate`의 안내를 따릅니다.

## 3. 본 드라이버 설치·갱신

사용자가 터미널에서 비밀번호를 입력합니다.

```bash
sudo rm -rf /Library/Extensions/VirtioVGA.kext && sudo ditto --norsrc --noextattr build/VirtioVGA.kext /Library/Extensions/VirtioVGA.kext && sudo chown -R root:wheel /Library/Extensions/VirtioVGA.kext && sudo kmutil load -z -p /Library/Extensions/VirtioVGA.kext
```

- 정상 결과는 Code 28 "requires a reboot"입니다. 그다음 재부팅해 주세요.
- `-z`(승인 검사 건너뛰기)가 없으면 Code 27(not approved)로 실패합니다. 서명 없는 kext는 시스템 설정의 허용 버튼으로 승인되지 않았습니다.
- 재부팅 전 확인(선택): `kmutil inspect -B /Library/KernelCollections/AuxiliaryKernelExtensions.kc | grep virtiovga`

## 4. 설치 확인

```bash
scripts/vvstat.sh
```

- 종료 코드 0이면 드라이버가 장치를 초기화했고(`init driver-ok`) 프레임버퍼가 붙어 있습니다.
- 첫 줄에서 kext 버전을, `--log 20`으로 최근 로그를 봅니다. 자세한 해석은 [DEBUGGING.md §1](DEBUGGING.md).
- 로드 위치: `kmutil showloaded --collection aux | grep -i virtiovga` (본 드라이버), `kmutil showloaded --collection boot | grep -i virtiovga` (보조 kext)
- IONDRV 차단: `ioreg -r -c IOPCIDevice -l -w0 | grep VVNdrvBlocked` → `"set"`

## 5. 설정

### 5.1 boot-args

boot-args는 OpenCore가 **부팅할 때마다 config.plist 값으로 다시 씁니다** (`NVRAM > Delete`에 `boot-args`가 있음). macOS나 Recovery에서 `nvram boot-args=...`로 바꿔도 다음 부팅에 덮어써지므로 config.plist를 고쳐 주세요.

```bash
sudo /usr/libexec/PlistBuddy -c "Set :NVRAM:Add:7C436110-AB2A-4BBB-A880-FE41995C9F82:boot-args keepsyms=1 <추가할 값>" /Volumes/EFI/EFI/OC/config.plist
```

| boot-arg | 값 | 기본 | 용도 |
| -------- | -- | ---- | ---- |
| `-vvideooff` | 플래그 | 없음 | 드라이버 끄기. 보조 kext가 속성을 붙이지 않고 본 kext도 매칭을 거절해 IONDRV가 화면을 맡습니다 (§6) |
| `-vvideoswcursor` | 플래그 | 없음 | 하드웨어 커서를 끄고 소프트웨어 커서 사용 (REQ-051) |
| `vvideo_cursor_scale` | 50 / 100 | Info.plist 값 | 커서 크기 비율 (§5.2) |
| `vvideo_flush_ms` | 4~1000 | 16 | 화면 전송 주기(ms). 범위 밖이면 기본값 |
| `vvideo_dirty` | 0 / 1 | Info.plist 값 | 바뀐 영역만 전송 (§5.2) |
| `vvideo_dirty_tile` | 16~256의 2의 거듭제곱 | Info.plist 값 | 변경 감지 타일 크기 |
| `vvideo_autoresize` | 0 / 1 | Info.plist 값 | 호스트 창 크기 자동 전환 (§5.4) |
| `vvideo_log` | 0 / 1 / 2 | 1 | 로그 수준 (0 오류, 1 정보, 2 디버그) |
| `vvideo_irq` | 0 / 1 / 2 | 0 | 인터럽트 방식 (MSI-X / INTx / Poll). 이 장치에서 1은 Poll로 내려갑니다 |
| `vvideo_3d` | 0 / 1 | 0 | 시험 단계(0.9.3~): 게스트 Vulkan(Venus)을 켭니다. 호스트에 `venus=on,blob=on,hostmem=`이 있어야 하며, 조건이 안 맞으면 2D로 동작합니다. 사용 방법은 [VULKAN.md](VULKAN.md) |
| `vvideo_fail` | 1 / 2 / 3 | 없음 | 시험용: 전송 계층·장치 초기화·프레임버퍼 단계 실패 주입 (IONDRV로 돌아가는지 확인) |
| `vvideo_test_reset` | 1, 2 | 없음 | 시험용: 30초 뒤 1은 장치 reset 흉내, 2는 복구될 때까지 명령을 장치에 알리지 않아 시간 초과와 복구 확인(0.9.2~. 실행 중에는 `vvctl reset 3`, 0.9.3~) |
| `vvideo_test_pattern` | 1 | 없음 | 시험용: 90초 뒤 색 띠 15초 |
| `vvideo_takeover` | 1 | 없음 | 시험용: 실행 중 IONDRV 넘겨받기. **패닉이 날 수 있습니다** |

### 5.2 kext Info.plist 기본값

EFI를 고치지 않고 kext 설치만으로 정하는 기본값입니다. `kext/Info.plist`의 `IOKitPersonalities > VirtioGpuDevice`에 있습니다. 바꾸면 다시 빌드·설치해 주세요. 같은 이름의 boot-arg가 있으면 boot-arg가 이깁니다.

| 키 | 기본 | 의미 |
| -- | ---- | ---- |
| `VVCursorScale` | 100 | 하드웨어 커서 크기(%). QEMU GTK는 커서를 창 배율 없이 그립니다. HiDPI 게스트(2560×1600)를 호스트 창 1280×800처럼 절반으로 줄여 볼 때는 50으로 맞춥니다(boot-arg `vvideo_cursor_scale=50`). 0.9.1부터 기본값 100 (WI-4.001) |
| `VVDirtyFlush` | 0 | 바뀐 영역만 전송. 측정 결과 호스트 이득이 없고 게스트 CPU만 늘어 꺼 둡니다 |
| `VVDirtyTile` | 64 | 변경 감지 타일 크기 |
| `VVAutoResize` | 1 | 호스트 창 크기 자동 전환 (§5.4). 0이면 창 크기가 바뀌어도 모드 목록을 바꾸지 않습니다 |

### 5.3 실행 중 바꾸기 (측정용)

`VVDirtyFlush`·`VVDirtyTile`만 재부팅 없이 바꿀 수 있습니다. root가 필요합니다.

```bash
scripts/vvctl.sh dirty 1
```

### 5.4 호스트 창 크기 자동 전환 (WI-6.001)

호스트에서 QEMU 창 크기를 바꾸면 게스트 해상도가 그 크기로 바뀝니다. 드라이버와 에이전트 두 부분으로 됩니다.

1. 드라이버: 창 크기 이벤트를 받으면 그 크기를 동적 모드(ID 100)로 넣고, 이벤트가 600 ms 멎으면 IOGraphics에 연결 변경을 알립니다. WindowServer가 모드 목록을 다시 읽고 EDID 기본 해상도(= 창 크기)인 ID 100으로 바꿉니다.
2. 에이전트(`vvresize`): WindowServer는 그 뒤 디스플레이 설정에 저장된 모드로 돌아갑니다. 저장된 모드가 표준 모드(예: 시스템 설정에서 고른 1920×1080)면 에이전트가 ID 100으로 다시 바꾸고 설정에 저장합니다. 한 번 저장되면 그다음부터는 WindowServer만으로 바뀝니다.

설치·확인·제거 (sudo 필요 없음, 로그 `~/Library/Logs/vvresize.log`):

```bash
scripts/vvresize-agent.sh install
```

```bash
scripts/vvresize-agent.sh status
```

```bash
scripts/vvresize-agent.sh uninstall
```

- 끄기: boot-arg `vvideo_autoresize=0` 또는 Info.plist `VVAutoResize` 0. 에이전트는 드라이버 설정을 따라 아무것도 하지 않습니다.
- 창 크기를 바꿀 때 화면이 한 번 깜박입니다. 해상도가 바뀌기까지 약 1초 걸립니다(저장된 모드가 표준 모드면 약 3초, 깜박임 2번).
- 에이전트는 바꾼 모드를 디스플레이 설정에 저장합니다. 시스템 설정에서 해상도를 고르면 그 값이 다시 저장됩니다.
- 상태: `scripts/vvstat.sh`의 `auto resize` 줄 (`on handler=enabled connect-changes=N last=WxH`).

## 6. 드라이버를 끄거나 빼는 방법

가벼운 것부터 써 주세요. pkg로 설치했다면 완전히 빼는 것은 `sudo "/Library/Application Support/VirtioVGA/uninstall.sh"`로 합니다(보조 kext를 먼저 끈 뒤 본 kext를 지웁니다). 보조 kext만 남고 본 kext가 없으면 IONDRV도 막혀 화면이 나오지 않습니다.

1. **boot-arg `-vvideooff`** (§5.1): kext는 로드되지만 장치에 붙지 않습니다. 확인: `scripts/vvstat.sh`가 프레임버퍼 `not attached` 또는 `VirtioGpuDevice: not found`.
2. **보조 kext 끄기**: `Kernel > Add`의 VirtioVGANdrvBlocker `Enabled false`. 본 kext는 IONDRV가 먼저 붙어 있으면 프레임버퍼로 매칭하지 않습니다.
3. **본 kext 빼기**: `sudo rm -rf /Library/Extensions/VirtioVGA.kext` 후 `sudo kmutil rebuild`, 재부팅. (이 절차는 아직 실행해 보지 않았습니다.)

## 7. 부팅이 안 될 때

부팅은 되는데 화면이 이상하면 §7.3, 부팅 자체가 안 되면 §7.1부터.

### 7.1 OpenCore 부팅 선택 화면에서 Recovery로 부팅

현재 설정: `ShowPicker=true`, `Timeout=2`(초), `HideAuxiliary=true`, `PickerMode=External`.

1. VM을 켜고 2초 안에 부팅 선택 화면에서 방향키를 눌러 자동 부팅을 멈춰 주세요.
2. `HideAuxiliary=true`라 Recovery가 숨겨져 있습니다. **Space** 키를 눌러 보조 항목을 표시하고 macOS Recovery를 골라 주세요.
3. Recovery의 유틸리티 > 터미널에서 (Recovery 터미널은 root라 비밀번호가 필요 없습니다):

   ```bash
   diskutil mount disk0s1
   ```

   ```bash
   ls /Volumes/EFI/EFI/OC/config.plist.bak-*
   ```

   ```bash
   cp /Volumes/EFI/EFI/OC/config.plist.bak-<가장 최근 정상 백업> /Volumes/EFI/EFI/OC/config.plist
   ```

4. 재부팅해 주세요.

백업으로 되돌리는 대신 같은 터미널에서 boot-args에 `-vvideooff`를 넣어도 됩니다(§5.1의 PlistBuddy 명령, Recovery에서는 `sudo` 없이).

본 kext 자체를 빼야 하면: 안전 모드(boot-arg `-x` 또는 부팅 때 Shift)로 들어가 `sudo rm -rf /Library/Extensions/VirtioVGA.kext` 후 `sudo kmutil rebuild`, 그래도 안 되면 Recovery에서 `kmutil trigger-panic-medic --volume-root /Volumes/<볼륨>`. (둘 다 아직 실행해 보지 않았습니다.)

Recovery에서도 OpenCore가 보조 kext(NdrvBlocker)를 주입합니다. Recovery마저 부팅되지 않으면 §7.2로 갑니다. 2026-12-05 Metal 시험용 overlay(kext 0.10.0)에서는 Recovery가 Apple 로고와 진행 막대에서 멈췄습니다(§10.5).

### 7.2 호스트 스냅샷 복원

VM을 끄고 §1의 `qemu-img snapshot -a`로 되돌려 주세요. EFI 파티션도 같은 디스크(`disk0s1`)에 있으므로 함께 되돌아갑니다.

### 7.3 부팅은 되는데 화면이 이상할 때 (호스트에서 SSH로 복구)

macOS는 계속 돌고 있으므로 원격 로그인(SSH)으로 `-vvideooff`를 넣습니다. 게스트의 원격 로그인이 켜져 있어야 합니다 (2026-11-24 켜져 있음, 게스트 IP `192.168.122.75`).

```bash
ssh <user>@192.168.122.75
```

게스트 셸에서 (비밀번호는 사용자가 입력):

```bash
sudo diskutil mount disk0s1
```

```bash
sudo /usr/libexec/PlistBuddy -c "Set :NVRAM:Add:7C436110-AB2A-4BBB-A880-FE41995C9F82:boot-args keepsyms=1 -vvideooff" /Volumes/EFI/EFI/OC/config.plist && plutil -lint /Volumes/EFI/EFI/OC/config.plist
```

```bash
sudo shutdown -r now
```

화면이 멈춰도 Claude 데스크톱 세션은 게스트 안에서 계속 돕니다. 다른 기기에서 Remote Control로 이어서 진단할 수 있습니다.

## 8. 알려진 제약

| 항목 | 내용 |
| ---- | ---- |
| 실행 중 언로드 | 지원하지 않습니다. 화면을 맡은 동안 `kmutil unload`를 하면 VM이 패닉 상태로 멈춥니다 (WI-5.003) |
| 시스템 잠자기 | 쓰지 않는 설정(`sudo pmset -a sleep 0`)을 권합니다. 잠들기는 되지만, QEMU에서 깨워도(`system_wakeup`) 네트워크가 돌아오지 않아 VM을 리셋해야 합니다. macOS 14·15·26에서 모두 같고 이 드라이버가 없는 표준 VGA 구성(15·26)에서도 같으므로, 드라이버가 아닌 QEMU VM의 S3 복귀 문제입니다. 26에서는 `sleep 0`이어도 로그인 화면에서 잠든 경우가 있었습니다. 디스플레이 잠자기는 됩니다 (WI-4.003, MA-121·140) |
| 종료·재시작 멈춤 | 14와 26에서 종료하거나 재시작할 때 가끔 화면이 멈춥니다(26에서 재시작 60번 중 9번, 14에서는 30번 중 0번). macOS의 `AppleSMC`가 끝나는 처리를 되풀이하다 커널 스택이 넘치는 문제이며, 이 드라이버를 지운 표준 VGA 구성에서도 같은 멈춤이 납니다(30번 중 6번). **`VirtualSMC`와 QEMU `isa-applesmc`를 함께 쓸 때 나며, §2.1대로 `isa-applesmc`를 빼면 60번 모두 정상이었습니다.** 멈췄을 때는 QEMU에서 VM을 리셋하거나 끄면 됩니다. 다음 로그인 때 문제 때문에 재시작됐다는 안내가 나올 수 있습니다 (WI-30.001·002, MA-144~146) |
| 14에서 제거 직후의 패닉 | 드라이버를 제거하고 처음 부팅한 뒤 1분 안에 `pkgutil`을 실행하면 macOS 커널이 패닉(divide error)으로 재시작할 때가 있습니다(5번 중 2번). 명령을 실행하지 않으면 5번 중 0번, 드라이버가 설치된 상태에서는 5번 중 0번이었습니다. 이때 이 드라이버는 올라와 있지 않고, 재시작한 뒤에는 정상입니다. 원인은 모릅니다. 제거한 뒤 처음 부팅하면 몇 분 기다렸다가 쓰기를 권합니다 (WI-30.011, MA-149) |
| 26에서 설치기의 preboot 오류 | 26.7.4에서 `installer`가 가끔 끝에 `The upgrade failed … Failed to update preboot volume.`을 냅니다(2026-12-16 시험 3번 중 2번, 13·14·15에서는 0번). macOS 설치기가 preboot 볼륨의 복구 부팅 파일을 갱신하는 단계의 오류(DiskManagement `-69854`)이고, 이때도 kext와 번들은 설치돼 재부팅 뒤 동작했습니다. 이 메시지가 나오면 설치 명령을 한 번 더 실행합니다 (WI-31.006, MA-164) |
| 13·14의 명령줄 프로그램 | CoreGraphics가 올라와 있지 않은 프로세스에서는 `MTLCreateSystemDefaultDevice`가 `nil`입니다. Apple 문서에도 있는 macOS의 조건입니다. CoreGraphics를 링크하거나 `MTLCopyAllDevices`로 장치를 고릅니다. 일반 GUI 앱은 영향이 없습니다 (WI-28.010, MA-125·140) |
| 14의 창 크기 자동 전환 | WindowServer가 바꾼 1:1 모드를 저장된 모드로 되돌릴 때가 있습니다. 에이전트는 30초 안에 되돌려진 크기를 다시 바꾸지 않고, 다른 크기가 알려지면 다시 따라갑니다 (WI-28.006, MA-121) |
| 디스플레이 잠자기 | 지원. 잠자기 동안 호스트 창에 "Display output is not active."가 보이고 키 입력으로 돌아옵니다 (WI-4.002) |
| Metal·투명 효과 | 없습니다. 기본 상태에서는 2D 프레임버퍼만 쓰고 Metal 장치가 생기지 않습니다. Sequoia 같은 Metal 배경은 단색으로 대체되고 메뉴 막대·Dock은 불투명합니다 (Q-12, WI-5.007). 개발 중인 Metal 드라이버는 시험용 VM에서 허용한 프로세스에만 장치를 보이고, 시험 기능인 WindowServer 합성을 켜도 투명 효과는 나오지 않습니다(§10, [METAL.md](METAL.md) §8) |
| 녹화 | 게스트 `screencapture -V`가 실패합니다. 화면 녹화는 호스트에서 합니다 |
| 부팅 중 깜박임 | 진행 막대가 어느 정도 찼을 때 약 0.8초 동안 로고와 진행 막대가 사라졌다 다시 나타납니다. 드라이버가 화면을 넘겨받는 첫 SET_SCANOUT 직후 호스트(QEMU `virtio-vga-gl`, GTK GL 표시)가 화면을 잠깐 다르게 보여 주는 결함이 있어, 드라이버는 그 순간을 검게 보이게 합니다. 0.13.0은 이 순간을 로그인 직전 해상도 전환으로 옮겼지만, WindowServer가 부팅 때와 같은 해상도를 쓰면 화면 일부가 검게 남고 로그인 화면 색이 틀어지는 결함이 있었습니다. 0.14.0부터는 WindowServer의 첫 모드 설정(해상도가 같아도)에서 바로 넘겨받습니다. 0.13.0에서 그 결함이 보이면 boot-arg `vvideo_boot_hold=0`으로 피할 수 있습니다. 부팅·동작에는 영향이 없습니다 (REQ-035 v4.17, WI-26.002, WI-27.006, WI-28.001, METAL-ANALYSIS MA-99·100·108·116·117) |
| 1:1 해상도가 목록에 없음 | macOS의 HiDPI 설정(`DisplayResolutionEnabled`)이 켜져 있으면, EDID 기본 해상도(QEMU 창 크기, 처음 1280×800)보다 넓은 모드가 HiDPI로만 보입니다. `sudo "/Library/Application Support/VirtioVGA/display-modes.sh" on` 뒤 재부팅하면 1:1과 HiDPI가 모두 보입니다(0.15.0, MA-139). 되돌리기는 `off`입니다 |
| 창 최소화 애니메이션 | 2560×1600 HiDPI에서 최소화(Genie)가 3~10초 걸리고 끊겨 보입니다. Metal이 없어 WindowServer가 CPU로 그리기 때문입니다. 1280×800 1:1에서는 IONDRV와 비슷한 1~3초. 우회: 1:1 모드 또는 Dock 최소화 효과 "크기 조절" |

## 9. config.plist 백업 목록

| 파일 (EFI/OC/)                        | 만든 시점                         | 내용                                       |
| ------------------------------------- | --------------------------------- | ------------------------------------------ |
| `config.plist.bak-20261123-wi0002`    | WI-0.002 첫 설치 전               | VirtioVGA 항목이 없는 원래 설정          |
| `config.plist.bak-20261123-wi0005`    | WI-0.005 boot-args 변경 전        | VirtioVGA 항목 있음, boot-args `keepsyms=1` |
| `config.plist.bak-20261123-wi0003`    | WI-0.003 시험 전                  | VirtioVGA 항목 있음(Enabled=true), boot-args `keepsyms=1 vvideo_log=0` |
| `config.plist.bak-20261123-wi0004`    | WI-0.004 kext 재활성화 전         | VirtioVGA 항목 있음(Enabled=false), boot-args `keepsyms=1` |
| `config.plist.bak-20261124-wi1001`    | WI-1.001 시험 전                  | Enabled=true, boot-args `keepsyms=1` |
| `config.plist.bak-20261124-wi1007`    | WI-1.007 Poll 시험 전             | Enabled=true, boot-args `keepsyms=1` |
| `config.plist.bak-20261124-wi1006`    | WI-1.006 복구 시험 전             | Enabled=true, boot-args `keepsyms=1 vvideo_irq=2` |
| `config.plist.bak-20261124-wi2004`    | WI-2.004 패턴 시험 전             | Enabled=true, boot-args `keepsyms=1` |
| `config.plist.bak-20261124-wi2005-t04` | T-04 스텁(0.0.21) OC 주입 시험 전 | Enabled=true, boot-args `keepsyms=1` |
| `config.plist.bak-20261124-auxkc-sip` | SIP 0x201·OC 주입 끄기 전 | Enabled=true, csr `00000000` |
| `config.plist.bak-20261124-wi2004-redo` | 스냅샷 복구 후 WI-2.004 재설치 전 | VirtioVGA 항목이 없는 원래 설정 (복구로 위 백업들은 EFI에서 사라짐) |
| `config.plist.bak-20261125-wi4001`    | WI-4.001 소프트웨어 커서 시험 전  | boot-args `keepsyms=1` |
| `config.plist.bak-20261125-minimize` | 최소화 IONDRV 비교 전             | boot-args `keepsyms=1` |
| `config.plist.bak-20261125-wi5010`   | WI-5.010 AC-05·06 재부팅 시험 전  | boot-args `keepsyms=1` |
| `config.plist.bak-20261125-wi6001`   | WI-6.001 자동 전환 끄기 시험 전   | boot-args `keepsyms=1` |
| `config.plist.bak-20261125-200809-virtiovga` | 0.9.0 이름 변경, `opencore-setup.sh` 첫 실행 전 | 예전 VirtioVideo·VirtioVideoNdrvBlocker 항목 있음 |
| `config.plist.bak-20261125-201204-virtiovga` | `opencore-setup.sh` 재실행(업그레이드 시험) 전 | VirtioVGANdrvBlocker 항목 있음 |

위 표에서 `wi2004-redo`를 뺀 백업은 2026-11-24 호스트 스냅샷 "WI-001" 복구로 EFI에서 사라졌습니다.

## 10. Metal 번들 (시험용 VM 전용)

무엇이 되는지, 쓰는 법, 한계는 [METAL.md](METAL.md)에 있습니다. 이 절은 빌드·설치·제거 절차만 다룹니다.

Metal 드라이버는 커널 서비스(`VirtioVGA.kext`의 `VVMetalAccelerator`)와 사용자 공간 번들 `VirtioMetal.bundle` 두 부분입니다(METAL-DESIGN §1). 번들은 개발 중이라 **시험용 VM(qcow2 overlay)에만** 설치합니다. 원본 VM에는 설치하지 않습니다(CLAUDE.md 시험 장소).

| 조건 | 값 | 이유 |
| ---- | -- | ---- |
| SIP | `csr-active-config` 0x203(`03020000`, 파일 시스템 보호 해제) | `/Library/GPUBundles`는 SIP가 막고, Metal은 이 폴더와 `/System/Library/Extensions`에서만 번들을 찾습니다(METAL-ANALYSIS MA-10, Q-18 최종) |
| boot-args | `vvideo_3d=1 vvideo_metal=1` | 두 값이 모두 있어야 커널이 Metal 서비스를 공개하고 Metal이 번들을 찾습니다(REQ-090: 3D가 협상돼야 함). 하나라도 없으면 `VVMetal = render-unavailable` 등으로 공개하지 않고, 번들은 설치돼 있어도 로드되지 않습니다 |
| kext | 번들과 같은 버전 | 번들 버전은 빌드 때 `kext/Info.plist`에서 가져옵니다 |

### 10.1 빌드

```bash
scripts/build-bundle.sh release
```

- 산출물: `build/VirtioMetal.bundle`(ad-hoc 서명), `build/VirtioMetal.bundle.dSYM`(번들 밖).
- 먼저 Mesa Venus를 빌드해 둡니다([VULKAN.md](VULKAN.md) §3: `mesa/build.sh release`, `mesa/build-tools.sh`). 스크립트가 작업 폴더(`VV_MESA_WORK`, 기본 저장소 옆 `mesa-venus`)의 release ICD와 Mesa 라이선스를 번들에 넣고, Vulkan 헤더로 컴파일합니다. 없으면 실패합니다.
- 셰이더 변환기와 LLVM을 번들에 정적으로 링크합니다(WI-11.007). 먼저 `converter/llvm/build-llvm.sh`로 LLVM을 빌드해 둡니다(작업 폴더 `VV_LLVM_WORK`, 기본 저장소 옆 `llvm-air`). 스크립트가 `converter/build.sh --bundle-lib`로 변환기 라이브러리를 만들고 LLVM 라이선스를 `Contents/Resources/LLVM-LICENSE.TXT`로 넣습니다.
- 설치 없이 Vulkan 백엔드만 시험: `tests/metal/build-tools.sh && build/metal-tools/vkbackend build/VirtioMetal.bundle 20`.
- 종료 코드 0이 성공입니다. 스크립트는 번들 이름·진입 클래스가 커널 서비스의 `MetalPluginName`·`MetalPluginClassName`과 같은지, 서명이 맞는지, 산출물에 사용자 이름·홈 경로·호스트 이름이 없는지 확인하고 하나라도 어긋나면 실패합니다.

### 10.2 설치·갱신

사용자가 터미널에서 비밀번호를 입력합니다.

```bash
sudo scripts/metal-bundle.sh install
```

- 시험용 VM(`VVDeviceFeatures` 값, 드라이버를 끈 부팅이면 virtio-gpu PCI BAR4의 공유 메모리 크기)과 SIP 파일 시스템 보호 해제를 확인한 뒤에만 설치합니다. 원본 VM에서는 멈춥니다. 배포 묶음(§11) 안의 `metal-bundle.sh`는 옆의 번들을 설치하고, 개발용 feature 값 대신 [지원 빌드](#지원-macos-빌드), 이 드라이버가 붙어 있음, SIP 파일 시스템 보호 해제를 확인합니다.
- 이미 설치된 번들이 있으면 `/Library/Application Support/VirtioMetal/previous`에 이전 판으로 보관합니다.
- 실행 중인 프로세스는 옛 번들을 계속 쓰고 새로 시작하는 프로세스부터 적용됩니다. WindowServer를 포함한 모든 프로세스에 적용하려면 재부팅합니다.
- 번들은 Metal을 쓰는 거의 모든 GUI 프로세스에 로드됩니다(MA-16). 허용되지 않은 프로세스에서는 진입 클래스가 `+allocWithZone:`에서 바로 `nil`을 돌려주므로 장치가 생기지 않습니다(MA-18, REQ-094). 이 조건을 바꾼 번들은 재부팅 전에 `VVMETAL_ENABLE` 없이 실행한 시험 프로세스에서 장치 0개인지 먼저 확인합니다.

### 10.3 확인

```bash
scripts/metal-bundle.sh status
tests/metal/build-tools.sh && tests/metal/p11-bundle-state.sh
```

- `status`: 설치된 번들과 이전 판의 버전, 서명, 커널 Metal 서비스 속성(`MetalPluginName = VirtioMetal`), SIP 상태.
- `scripts/metal-stats.sh [기간]`(기본 1h): Metal 상태(REQ-103). 커널의 서비스 상태·거절 수·Venus 렌더 통계와, 기간 안에 장치를 만든 허용 프로세스마다 마지막 요약(장치·버퍼·파이프라인·제출·완료·오류)과 합계를 보여 줍니다.
- `p11-bundle-state.sh`: 위 내용과 함께 `mtlcount`로 허용 안 함·허용 프로세스의 장치 수와 번들 로드 여부, WindowServer·loginwindow 실행 여부, 최근 충돌 보고서를 출력합니다. 설치 전·후·제거 뒤에 저장해 비교합니다.

### 10.4 롤백과 제거

```bash
sudo scripts/metal-bundle.sh rollback
```

```bash
sudo scripts/metal-bundle.sh remove
```

```bash
sudo scripts/metal-bundle.sh purge
```

- `rollback`: 보관한 이전 판으로 되돌립니다. 이전 판이 없으면 제거만 합니다.
- `remove`: `/Library/GPUBundles/VirtioMetal.bundle`을 지웁니다. 이전 판 보관본은 남깁니다.
- `purge`: 번들과 보관 폴더(`/Library/Application Support/VirtioMetal`)를 모두 지워 설치 전 상태로 되돌립니다.
- `remove`·`purge`는 sudo만 확인합니다(WI-26.010). 드라이버를 끈 부팅(`-vvideooff`)에서도 지울 수 있습니다.
- 어느 쪽이든 새로 시작하는 프로세스부터 적용되고, 모든 프로세스에 적용하려면 재부팅합니다.
- 시험 기록(2026-12-04 overlay, 0.10.0, `vvideo_3d=1 vvideo_metal=1`): 설치 직후 새 프로세스에 번들 로드·장치 0개, 설치한 채 재부팅해도 로그인·WindowServer 정상·새 충돌 보고서 없음, 재설치(이전 판 보관) → `rollback` → `remove` → `purge` 뒤 재부팅하면 `tests/metal/p11-bundle-state.sh` 출력이 설치 전과 같음(폴더 수정 시각만 다름).
- Metal 서비스까지 끄려면 boot-args에서 `vvideo_metal=1`을 빼고 재부팅합니다(§5.1). 그러면 번들이 남아 있어도 로드되지 않고 0.9.3과 같이 동작합니다(NFR-018, 2026-12-05 번들을 설치한 채·제거한 채 확인, METAL-ANALYSIS MA-48).

### 10.5 번들 때문에 로그인이 안 될 때

번들이 허용되지 않은 프로세스에서 장치를 만들려다 실패하면 로그인 화면이 반복해서 사라질 수 있습니다(MA-17, WI-9.003에서 겪음).

1. **SSH**(먼저 쓸 경로): 호스트 터미널에서 접속해 번들을 지우고 재부팅합니다. WindowServer가 망가져도 sshd는 동작합니다. WindowServer 켬 조건(`vvideo_metal_ws=1`)만 빼려면 `metal-bundle.sh remove` 대신 호스트에서 `scripts/host/vv-recover-m7.sh <사용자>@<게스트 IP>`를 씁니다(0.11.0, [METAL.md](METAL.md) §8.2).

   ```bash
   ssh -t <사용자>@<게스트 IP> 'cd ~/Projects/OSX-VirtioMETAL && sudo scripts/metal-bundle.sh remove && sudo reboot'
   ```

2. **호스트 사본**(어떤 상황에서도): 위험한 시험 직전에 VM을 끄고 호스트에서 overlay를 복사해 두었다가, 문제가 생기면 VM을 끈 채 사본으로 덮어씁니다. 사본 뒤의 변경은 모두 사라지므로 결과 파일은 먼저 호스트로 옮깁니다.

   ```bash
   cd ~/OSX-KVM && cp --sparse=always macOS-venus.qcow2 macOS-venus.qcow2.pre-test
   ```

   ```bash
   cd ~/OSX-KVM && cp --sparse=always macOS-venus.qcow2.pre-test macOS-venus.qcow2
   ```

3. 그래도 안 되면 overlay를 버리고 원본 디스크에서 다시 만듭니다. 원본 VM은 번들이 없어 영향을 받지 않습니다.

- 2026-12-05 시험(WI-14.001): 1·2 모두 성공(1: 재부팅 뒤 번들 없음·장치 0개, 2: 사본 뒤 만든 파일이 사라지고 사본 전 상태 유지).
- **Recovery는 이 시험 환경에서 쓰지 않습니다**(2026-12-05 사용자 결정 "Recovery 제외"). OpenCore 부팅 화면에서 Recovery를 고르면 Apple 로고와 진행 막대에서 멈췄습니다. Recovery에도 NdrvBlocker가 주입되고 VirtioVGA(보조 kernel collection)는 로드되지 않아 화면 드라이버가 없기 때문으로 추정합니다(확인하지 않음).
- OpenCore 부팅 화면에서는 boot-args를 바꿀 수 없습니다. boot-args와 SIP는 부팅 때마다 `config.plist`의 값으로 NVRAM에 다시 쓰이고(NVRAM > Delete), `Misc > Tools`가 비어 있어 OpenShell도 고를 수 없습니다.
- macOS에서 `sudo nvram boot-args=…`는 NVRAM 보호 때문에 `(iokit/common) not permitted`로 실패합니다(2026-12-06, SIP 0x203). SSH로 바꿀 때도 `config.plist`를 고칩니다(위 `p10-overlay.sh args` 또는 §5.1).

## 11. 배포 묶음 (WI-26.010)

```bash
packaging/make-dist.sh
```

- 결과: `build/dist/OSX-VirtioMETAL-<버전>/`와 같은 이름의 `.zip`, `.zip.sha256`. 묶음에는 패키지(`VirtioVGA-<버전>.pkg`), `VirtioMetal.bundle`, `metal-bundle.sh`(배포 모드), 설치 안내 `README-INSTALL.md`·`.en.md`(`packaging/dist/`, 버전을 넣음), `LICENSE`, `THIRD-PARTY-NOTICES.txt`, 파일별 `SHA256SUMS`가 들어갑니다.
- 번들 release 빌드와 패키지 빌드(커널 빌드·단위 테스트 포함)를 새로 합니다. `--no-build`는 이미 만든 결과를 씁니다.
- 검사: 번들 서명, Apple 셰이더·비트코드·디버그 기호 파일(`.metallib` `.air` `.bc` `.dSYM`) 없음, 묶음과 펼친 패키지 안 모든 파일에 이 머신의 사용자 이름·홈 경로·호스트 이름 없음. 하나라도 걸리면 종료 코드 1로 묶음을 만들지 않습니다.
- 공개 릴리스에 첨부하지 않습니다(WI-26.009 결정 "소스만 유지", REQUIREMENT v4.10). 묶음은 만들어 시험만 합니다.
- 2026-12-09 시험: 시험 VM 사본에서 개발판을 지운 뒤 묶음과 안내만으로 드라이버(패키지, `opencore-setup.sh`)와 Metal 번들(SIP 0x203, boot-args, `metal-bundle.sh install`)을 설치해 전체 회귀 실패 0, 안내대로 제거해 kext·번들·지원 폴더·설정 패널·에이전트·패키지 기록이 모두 지워짐. 끝나고 사본으로 되돌림.
