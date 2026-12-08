# macOS 게스트에 virtiofs 공유 폴더 붙이기

[English](MACOS-PATCH.en.md) | 한국어

Linux 호스트의 QEMU/libvirt(virt-manager)에서 호스트 폴더를 virtiofs로 macOS 게스트에 공유하는 방법과, 2026-11-26에 실제로 붙이면서 겪은 문제와 원인을 정리합니다. 예시 도메인 XML [OSX-KVM/macOS-libvirt-Sequoia.xml](OSX-KVM/macOS-libvirt-Sequoia.xml)의 `<filesystem>` 블록이 이 문서의 결론을 반영한 것입니다.

7절에는 VM의 MAC 주소를 바꾼 뒤 OpenCore `config.plist`의 ROM 값을 맞춘 기록(2026-11-27)을 정리했습니다.

## 1. 요약

- macOS 15 게스트에는 virtiofs 드라이버(`AppleVirtIO.kext`의 `AppleVirtIOFS`)와 마운트 도구(`mount_virtiofs`)가 기본으로 들어 있습니다. 별도 드라이버를 설치할 필요가 없습니다.
- libvirt가 virtiofs 장치를 기본 위치(PCIe 루트 포트 뒤, `bus='0x01'`)에 두면 macOS가 장치를 보지 못하고, `mount_virtiofs`가 `fs_tag ... not found`를 냅니다.
- 장치를 **루트 버스(`bus='0x00'`)의 빈 슬롯**으로 옮기면 인식되고 마운트됩니다.
- 공유 폴더는 확장 속성(xattr)을 지원하지 않으므로, 게스트에서 복사할 때는 `cp -X`를 씁니다.

## 2. 확인한 환경

| 항목 | 값 |
| ---- | -- |
| 게스트 | macOS 15.8.3 `24H241`, 모델 `iMac19,1`, CPU `Skylake` (OSX-KVM, OpenCore) |
| 머신 타입 | `pc-q35-10.0` (QEMU 10.0) |
| 호스트 virtiofsd | `/usr/libexec/virtiofsd` (Rust 구현) |
| 게스트 메모리 백엔드 | `memory-backend-memfd`, `share=true` |
| 공유한 폴더 | 호스트 `/home/<user>/Temp` → 태그 `Temp` |

## 3. 동작 원리

### 3.1 게스트 드라이버

`/System/Library/Extensions/AppleVirtIO.kext/Contents/Info.plist`의 매칭 규칙은 다음과 같습니다.

| 클래스 | 붙는 대상 | 매칭 값 |
| ------ | --------- | ------- |
| `AppleVirtIOPCITransport` | `IOPCIDevice` | `IOPCIPrimaryMatch` = `0x00001af4&0x0000FFFF` (vendor `1af4`인 모든 PCI 장치) |
| `AppleVirtIOFS` | `AppleVirtIOTransport` | `IOVirtIOPrimaryMatch` = `0x001a1af4` (virtio 장치 타입 26, virtio-fs) |

QEMU의 `vhost-user-fs-pci`는 PCI ID `1af4:105a`(modern virtio, 타입 26)로 보이므로 위 두 규칙에 모두 맞습니다. 즉 장치가 게스트 PCI 버스에 나타나기만 하면 macOS 드라이버가 붙습니다.

마운트 도구는 `/System/Library/Filesystems/virtiofs.fs/Contents/Resources/mount_virtiofs`에 있고, `/sbin/mount_virtiofs`가 이를 가리키는 링크입니다.

### 3.2 호스트 구성 요소

- `virtiofsd`: 호스트 폴더를 vhost-user 프로토콜로 내보내는 데몬입니다. libvirt가 `<filesystem>` 장치마다 하나씩 띄웁니다.
- `vhost-user-fs-pci`: QEMU가 게스트에 보여 주는 PCI 장치입니다. `tag` 값이 게스트에서 마운트할 때 쓰는 이름입니다.
- 공유 메모리: vhost-user 장치는 virtiofsd가 게스트 메모리에 직접 접근해야 하므로 게스트 메모리를 공유 메모리(`memfd`, `share=on`)로 잡아야 합니다.

## 4. 호스트 설정

### 4.1 virtiofsd 설치

```bash
sudo apt install virtiofsd
```

Fedora는 `dnf install virtiofsd`, Arch는 `pacman -S virtiofsd`입니다. 설치 경로(`/usr/libexec/virtiofsd` 또는 `/usr/lib/qemu/virtiofsd`)를 확인해 두세요.

### 4.2 공유 메모리

도메인 XML의 `<domain>` 바로 아래에 넣습니다. virt-manager에서는 "메모리 → 공유 메모리 활성화"와 같습니다.

```xml
<memoryBacking>
  <source type='memfd'/>
  <access mode='shared'/>
</memoryBacking>
```

### 4.3 filesystem 장치

`<devices>` 안에 넣습니다. **`<address>` 줄이 핵심입니다.**

```xml
<filesystem type='mount' accessmode='passthrough'>
  <driver type='virtiofs'/>
  <binary path='/usr/libexec/virtiofsd'/>
  <source dir='/home/<user>/Temp'/>
  <target dir='Temp'/>
  <address type='pci' domain='0x0000' bus='0x00' slot='0x05' function='0x0'/>
</filesystem>
```

- `<target dir>`: 게스트에서 쓰는 태그입니다. 대소문자를 구분합니다.
- `<address>`: 루트 버스(`bus='0x00'`)의 비어 있는 슬롯을 지정합니다. 이 줄을 빼거나 virt-manager의 "하드웨어 추가 → 파일시스템"으로만 추가하면 libvirt가 `bus='0x01'`(PCIe 루트 포트 뒤)에 배치하고, macOS는 장치를 보지 못합니다(6.2절).
- 확인한 VM에서 루트 버스의 사용 중인 슬롯은 0x01(GPU), 0x02(PCIe 루트 포트 8개), 0x03(xHCI), 0x04(네트워크), 0x1b(오디오), 0x1f(LPC·SATA·SMBus)였습니다. 그래서 0x05를 썼습니다. 다른 VM은 `virsh dumpxml <도메인> | grep "bus='0x00'"`으로 빈 슬롯을 확인하세요.

### 4.4 여러 폴더 공유

`<filesystem>` 블록을 폴더 수만큼 넣고, 블록마다 `<source dir>`, `<target dir>`, `slot`을 다르게 줍니다. 슬롯은 0x06부터 0x1a 사이의 빈 값을 차례로 씁니다.

```xml
<filesystem type='mount' accessmode='passthrough'>
  <driver type='virtiofs'/>
  <binary path='/usr/libexec/virtiofsd'/>
  <source dir='/home/<user>/Temp'/>
  <target dir='Temp'/>
  <address type='pci' domain='0x0000' bus='0x00' slot='0x05' function='0x0'/>
</filesystem>
<filesystem type='mount' accessmode='passthrough'>
  <driver type='virtiofs'/>
  <binary path='/usr/libexec/virtiofsd'/>
  <source dir='/home/<user>/Projects'/>
  <target dir='Projects'/>
  <address type='pci' domain='0x0000' bus='0x00' slot='0x06' function='0x0'/>
</filesystem>
```

virtiofsd는 장치마다 별도 프로세스로 뜹니다.

### 4.5 적용

XML 변경은 QEMU 프로세스를 새로 띄워야 반영됩니다. **게스트 안에서 재부팅하는 것으로는 적용되지 않습니다.**

```bash
virsh shutdown macOS
```

```bash
virsh list --all
```

`shut off`가 된 뒤 편집하고, 저장된 영구 설정을 확인한 다음 시작합니다.

```bash
virsh edit macOS
```

```bash
virsh dumpxml --inactive macOS | grep -A8 '<filesystem'
```

```bash
virsh start macOS
```

### 4.6 호스트에서 반영 확인

```bash
ps -ef | grep qemu | tr ' ' '\n' | grep -iE 'vhost-user-fs|memory-backend'
```

정상이면 다음 두 줄이 보입니다.

```text
{"qom-type":"memory-backend-memfd","id":"pc.ram","share":true,...}
{"driver":"vhost-user-fs-pci","id":"fs0","chardev":"chr-vu-fs0","tag":"Temp","bus":"pcie.0","addr":"0x5"}
```

`"bus":"pci.1"`이면 주소 변경이 반영되지 않은 것입니다(6.3절).

```bash
ps -ef | grep virtiofsd | grep -v grep
```

`/usr/libexec/virtiofsd --fd=.. --shared-dir /home/<user>/Temp` 프로세스가 떠 있어야 합니다.

## 5. 게스트에서 마운트

### 5.1 장치 확인

```bash
ioreg -lw0 -p IODeviceTree | grep -c '"device-id" = <5a100000>'
```

1 이상이면 virtio-fs 장치가 게스트 PCI 버스에 있습니다. ioreg는 ID를 리틀엔디언 바이트로 보여 주므로 `105a`가 아니라 `<5a100000>`으로 찾아야 합니다.

### 5.2 마운트

```bash
mkdir -p ~/Temp && mount_virtiofs Temp ~/Temp
```

여러 개면 태그마다 실행합니다. 이미 있는 폴더(예: `~/Downloads`)와 겹치지 않게 마운트 지점 이름을 정하세요.

```bash
mkdir -p ~/Projects ~/Downloads-host && mount_virtiofs Projects ~/Projects && mount_virtiofs Downloads ~/Downloads-host
```

마운트 상태는 `mount | grep virtiofs`로 확인합니다. 공유 폴더의 파일 소유자는 호스트의 UID/GID(예: `1000`)로 보입니다.

## 6. 문제 해결 기록

### 6.1 `mount_virtiofs: fs_tag Temp not found`

게스트에 태그 `Temp`를 가진 virtio-fs 장치가 없다는 뜻입니다. 확인 순서는 다음과 같습니다.

1. 호스트 QEMU 명령줄에 `vhost-user-fs-pci,...,tag=Temp`가 있는지 (4.6절)
2. 게스트 PCI 버스에 `1af4:105a` 장치가 있는지 (5.1절)
3. 장치에 `AppleVirtIOPCITransport`와 `AppleVirtIOFS`가 붙었는지

```bash
ioreg -w0 | grep -E 'AppleVirtIOPCITransport|AppleVirtIOFS'
```

2026-11-26에는 1번은 정상이었고 2번에서 끊겼습니다.

### 6.2 원인: 장치가 PCIe 루트 포트 뒤에 있음

호스트 명령줄의 장치는 `"bus":"pci.1","addr":"0x0"`이었습니다. `pci.1`은 libvirt가 만든 PCIe 루트 포트입니다.

게스트에서 PCI 장치 목록을 보면 다음과 같았습니다.

```bash
ioreg -w0 -p IODeviceTree -r -c IOPCIDevice -l | grep -E '"pcidebug"|"compatible"' | paste - -
```

- QEMU PCIe 루트 포트(`1b36:000c`) 8개가 `00:02.0`~`00:02.7`에 있었지만, **어느 포트 아래에도 IOPCIDevice가 없었습니다.** 각 포트 밑의 `S00@0`은 ACPI 자리표시 노드(`IORegistryEntry`)일 뿐입니다.
- 정상 동작하는 virtio 장치(GPU `00:01.0`, 네트워크 `00:04.0`)와 xHCI(`00:03.0`)는 모두 루트 버스에 직접 붙어 있었습니다.

장치를 `bus='0x00' slot='0x05'`로 옮기자 게스트가 인식했고 `mount_virtiofs`가 성공했습니다.

macOS가 왜 이 VM의 QEMU 루트 포트 뒤 장치를 열거하지 않는지는 확인하지 못했습니다. 이 VM에서는 루트 포트 뒤에 있는 장치가 하나도 인식되지 않았다는 사실만 확인했습니다. 따라서 virtiofs뿐 아니라 다른 PCI 장치를 추가할 때도 루트 버스에 두는 것이 안전합니다.

### 6.3 주소를 고쳤는데 반영되지 않음

`virsh dumpxml macOS`가 여전히 `bus='0x01'`을 보여 주고 QEMU 명령줄도 `pci.1`이었습니다. 원인은 다음 중 하나입니다.

- VM이 켜진 상태에서 고쳐서, 변경이 실행 중 설정이 아니라 영구 설정에만 들어감. `virsh dumpxml`은 실행 중 설정을 보여 주므로 `--inactive`로 확인해야 합니다.
- 게스트 안에서 재부팅만 해서 QEMU 프로세스가 그대로 남음.
- 편집 내용이 저장되지 않았거나 libvirt가 주소를 다시 배정함.

VM을 완전히 끄고(`virsh shutdown`, `shut off` 확인) `virsh edit`로 고친 다음 `--inactive`로 확인하고 시작하면 됩니다(4.5절).

### 6.4 `cp: could not copy extended attributes ... Function not implemented`

```text
cp: ./Temp/mac.sh: could not copy extended attributes to .../mac.sh: Function not implemented
```

- 파일 내용은 정상으로 복사됩니다. 원본과 복사본을 `cmp`로 비교해 같음을 확인했습니다.
- 공유 폴더에서 `xattr -l <파일>`을 실행해도 `[Errno 78] Function not implemented`가 납니다. virtiofsd가 xattr 기능을 끈 상태(Rust virtiofsd의 기본값)이기 때문입니다.
- macOS `cp`는 기본으로 xattr을 함께 복사하려 해서 오류를 냅니다.

**권장: 복사할 때 xattr을 제외합니다.**

```bash
cp -X ./Temp/mac.sh ~/Projects/Virtio-Video/docs/
```

폴더는 `cp -RX`를 씁니다. `rsync`는 `-X`, `-E` 옵션 없이 씁니다.

**대안: virtiofsd에서 xattr을 켭니다 (확인하지 않음).**

```xml
<binary path='/usr/libexec/virtiofsd' xattr='on'/>
```

macOS는 `com.apple.quarantine`, `com.apple.provenance` 같은 이름으로 xattr을 씁니다. Linux 파일시스템은 `user.`, `trusted.`, `security.`, `system.` 접두어가 있는 이름만 받으므로 이것만으로는 쓰기가 계속 실패할 가능성이 큽니다. virtiofsd의 `--xattrmap`으로 이름을 바꿔 주어야 하는데, libvirt XML에서 이 옵션을 넘기는 방법은 확인하지 못했습니다. 필요하면 virtiofsd를 감싸는 스크립트를 `<binary path>`에 지정하는 방식을 시험해야 합니다.

## 7. MAC 주소 변경과 OpenCore ROM 맞추기

2026-11-27에 VM의 MAC 주소를 바꾸면서 OpenCore `config.plist`의 `ROM` 값도 새 MAC 주소로 바꾼 기록입니다. 아래의 MAC 주소와 ROM 값은 실제 값이 아니라 형식을 보이는 예시 값입니다(ROM은 Apple 서비스가 기기를 구별하는 데 쓰므로 실제 값을 적지 않습니다). 2026-12-03 재부팅 후 반영된 것을 확인했습니다.

### 7.1 왜 맞추는가

OpenCore는 `PlatformInfo > Generic > ROM` 값을 NVRAM 변수 `4D1EDE05-38C7-4A6A-9CC6-4BCCA8B38C14:ROM`으로 macOS에 넘깁니다. 실제 Mac에서는 이 값이 내장 네트워크 카드(en0)의 MAC 주소와 같습니다. iMessage·FaceTime 같은 Apple 서비스가 이 값과 시리얼 번호로 기기를 식별하므로, OSX-KVM에서도 en0 MAC 주소와 같게 두는 것이 일반적인 권장입니다. 이 VM에서 두 값이 달랐을 때 실제로 생긴 문제는 확인하지 못했습니다.

### 7.2 변경 전후 값

| 항목 | 변경 전 | 변경 후 |
| ---- | ------- | ------- |
| en0 MAC 주소 (게스트 `ifconfig en0`) | (확인하지 못함) | `00:16:cb:00:00:01` |
| `config.plist` ROM (16진수) | `90c1c6000002` | `0016cb000001` |
| `config.plist` ROM (plist `<data>`, base64) | `kMHGAAAC` | `ABbLAAAB` |
| NVRAM ROM (`nvram` 출력) | `%90%c1%c6%00%00%02` | `%00%16%cb%00%00%01` |

NVRAM 출력에서 `X`는 바이트 `0x58`이 ASCII 문자로 보인 것입니다. 변경 전 en0 MAC 주소는 MAC을 바꾼 뒤에 확인을 시작해서 기록하지 못했습니다.

- OpenCore 버전: `REL-106-2025-11-03`
- 예시 도메인 XML [OSX-KVM/macOS-libvirt-Sequoia.xml](OSX-KVM/macOS-libvirt-Sequoia.xml)의 `<mac address>`는 `52:54:00:00:00:01`로, 이 VM의 실제 MAC과 다릅니다. 예시 XML로 새 VM을 만들면 그 MAC 주소에 맞춰 ROM도 다시 바꿔야 합니다. 이번 작업에서 예시 XML은 고치지 않았습니다.

### 7.3 config.plist 위치

이 VM은 OpenCore가 별도 디스크 이미지가 아니라 시스템 디스크의 EFI 파티션에 있습니다.

| 항목 | 값 |
| ---- | -- |
| 파티션 | `disk0s1` (EFI, FAT32, 209.7 MB) |
| 마운트 위치 | `/Volumes/EFI` |
| 설정 파일 | `/Volumes/EFI/EFI/OC/config.plist` |
| 수정 키 | `PlatformInfo > Generic > ROM` |

EFI 파티션은 평소 마운트되어 있지 않고, 마운트하려면 관리자 권한이 필요합니다. 권한 없이 `diskutil mount disk0s1`을 실행하면 `Volume on disk0s1 failed to mount`가 나옵니다.

### 7.4 절차

1. 게스트에서 새 MAC 주소를 확인합니다.

   ```bash
   ifconfig en0 | grep ether
   ```

2. MAC 주소를 base64로 바꿉니다. plist의 `<data>` 값은 base64로 저장되기 때문입니다.

   ```bash
   printf '\x00\x16\xcb\x00\x00\x01' | base64
   ```

   출력은 `ABbLAAAB`입니다.

3. EFI 파티션을 마운트합니다. 비밀번호를 묻습니다.

   ```bash
   sudo diskutil mount disk0s1
   ```

4. 현재 ROM 값을 확인합니다.

   ```bash
   plutil -extract PlatformInfo.Generic.ROM raw /Volumes/EFI/EFI/OC/config.plist
   ```

5. 백업한 뒤 값을 바꿉니다. 이번에는 `config.plist.bak-20261127-rom-mac`으로 백업했습니다.

   ```bash
   cd /Volumes/EFI/EFI/OC && cp config.plist config.plist.bak-20261127-rom-mac
   ```

   ```bash
   sed -i '' 's#kMHGAAAC#ABbLAAAB#' /Volumes/EFI/EFI/OC/config.plist
   ```

   `sed`로 바꾸기 전에 `grep -c kMHGAAAC config.plist`로 이 문자열이 파일에 한 번만 있는지 확인했습니다. 여러 번 나오면 다른 값까지 바뀌므로 `PlistBuddy`를 씁니다.

   ```bash
   /usr/libexec/PlistBuddy -c "Set :PlatformInfo:Generic:ROM 0016cb000001" /Volumes/EFI/EFI/OC/config.plist
   ```

   `PlistBuddy`의 `Set`에 16진수 문자열을 넘기면 `<data>`로 저장되는지는 이번에 확인하지 않았습니다. 사용했다면 6단계의 검사로 결과를 꼭 확인하세요.

6. 형식과 바뀐 값을 검사합니다.

   ```bash
   plutil -lint /Volumes/EFI/EFI/OC/config.plist
   ```

   ```bash
   diff <(plutil -p /Volumes/EFI/EFI/OC/config.plist.bak-20261127-rom-mac) <(plutil -p /Volumes/EFI/EFI/OC/config.plist)
   ```

   이번 결과는 `config.plist: OK`였고, 차이는 ROM 한 줄(`0x90c1c6000002` → `0x0016cb000001`)뿐이었습니다.

7. 마운트를 해제하고 재부팅합니다.

   ```bash
   diskutil unmount disk0s1
   ```

### 7.5 재부팅 후 확인

```bash
nvram 4D1EDE05-38C7-4A6A-9CC6-4BCCA8B38C14:ROM
```

2026-12-03 재부팅 후 결과는 `%00%16%cb%00%00%01`로, en0 MAC 주소와 일치했습니다. Reset NVRAM은 하지 않았습니다.

값이 바뀌지 않았다면 다음을 확인합니다.

- OpenCore 부팅 화면에서 Reset NVRAM을 실행합니다. 이전 값이 NVRAM에 남아 있을 수 있습니다.
- 고친 `config.plist`가 실제로 부팅에 쓰인 파일인지 확인합니다. OpenCore를 별도 디스크 이미지(예: `OpenCore.qcow2`)에서 부팅하는 VM이라면 그 이미지 안의 파일을 고쳐야 합니다.

## 8. 확인하지 못한 것

| 항목 | 상태 |
| ---- | ---- |
| macOS가 QEMU PCIe 루트 포트 뒤 장치를 열거하지 않는 이유 | 원인 미확인. 루트 버스 배치로 우회 |
| `xattr='on'`과 `--xattrmap` 조합의 동작 | 시험하지 않음 |
| 부팅 시 자동 마운트(LaunchDaemon) | 만들지 않음 |
| 성능(처리량·지연), 대용량 파일·많은 파일 복사 | 측정하지 않음 |
| macOS 15 외 버전(14 이하, 26) | 확인하지 않음 |
| 변경 전 en0 MAC 주소 | 기록하지 못함 |
| ROM과 MAC이 다를 때 이 VM에서 생기는 실제 문제(iMessage 등) | 확인하지 않음 |
| `PlistBuddy Set`으로 ROM `<data>` 값을 바꾸는 방법 | 시험하지 않음 (`sed`로 바꿈) |

## 9. 참고

- [libvirt — Sharing files with Virtiofs](https://libvirt.org/kbase/virtiofs)
- [Apple — VZVirtioFileSystemDeviceConfiguration](https://developer.apple.com/documentation/virtualization/vzvirtiofilesystemdeviceconfiguration) (macOS 게스트의 `mount_virtiofs` 사용법)
- [Apple Developer Forums — mount virtiofs on virtual macOS](https://developer.apple.com/forums/thread/707773)
