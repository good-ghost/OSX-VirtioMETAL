# 새 VM에 설치하기 (pkg)

[English](NEW-VM-INSTALL.en.md) | 한국어

VirtioVGA 0.9.0부터는 설치 패키지(`VirtioVGA-<버전>.pkg`)로 설치합니다. 이 문서는 드라이버를 처음 넣는 VM을 기준으로 설명합니다. 소스에서 직접 빌드하거나 개별 파일을 손으로 바꾸는 방법은 [INSTALL.md](INSTALL.md)에 있습니다.

## 1. 준비물과 조건

| 항목 | 조건 |
| ---- | ---- |
| 게스트 | Intel(x86_64) macOS 13.7.8 `22H730`, 14.8.9 `23J631`, 15.8.3 `24H241`, 15.8.4 `24H326`, 26.7.3 `25G342`, 26.7.4 `25G429`(빌드별 차이는 [INSTALL.md](INSTALL.md#지원-macos-빌드)) |
| 호스트 | QEMU/KVM(OSX-KVM). 디스플레이 장치가 `-device virtio-vga`(또는 `virtio-vga-gl`)여야 합니다 |
| 부트로더 | OpenCore. 확인한 버전: 1.0.6. `Misc > Security > SecureBootModel`은 `Disabled`를 권합니다 |
| 권한 | 게스트의 관리자 계정(sudo) |
| 되돌릴 방법 | 호스트에서 만든 디스크 스냅샷 (아래 2단계) |

- 디스플레이 장치가 `virtio-vga` 계열이 아니면(예: `vmware-svga`, `VGA`) 드라이버가 붙지 않습니다. 호스트 QEMU 설정을 먼저 바꿔 주세요.
- 패키지는 서명되지 않았습니다. 설치 중 macOS가 "확인되지 않은 개발자" 경고를 보일 수 있습니다.
- 다중 모니터(`max_outputs` 2 이상)는 지원하지 않습니다. 장치가 출력을 여러 개 알려도 첫 번째 출력만 씁니다.

### 1.1 호스트 VM 구성 예시 (OSX-KVM)

[OSX-KVM](https://github.com/kholia/OSX-KVM)으로 VM을 만든다면 [OSX-KVM/](OSX-KVM/) 폴더의 예시를 쓸 수 있습니다. 둘 다 2026-11-26에 이 드라이버로 정상 부팅을 확인한 구성입니다.

| 파일 | 쓰는 곳 | 내용 |
| ---- | ------- | ---- |
| [mac.sh](OSX-KVM/mac.sh) | 명령줄에서 QEMU 직접 실행 | `-device virtio-vga-gl`, `-display gtk,gl=on`, Sequoia·Tahoe용 CPU 모델(`Skylake-Client-v4`), SSH 포트 포워딩(호스트 2222 → 게스트 22) |
| [macOS-libvirt-Sequoia.xml](OSX-KVM/macOS-libvirt-Sequoia.xml) | libvirt(virt-manager) | `mac.sh`와 같은 구성을 libvirt 도메인으로 옮긴 것. 화면은 SPICE GL(virtio, 3D 가속 켬)로 봅니다 |

**명령줄 실행 (`mac.sh`)**

1. `mac.sh`를 OSX-KVM 저장소 폴더에 복사합니다. 스크립트는 같은 폴더의 `OVMF_CODE_4M.fd`, `OVMF_VARS-1920x1080.fd`, `macOS.img`를 씁니다(`REPO_PATH`, `OVMF_DIR`).
2. 메모리(`ALLOCATED_RAM`, 기본 32768 MiB)와 CPU 수(`CPU_CORES`, `CPU_THREADS`)를 호스트에 맞게 고칩니다.
3. 호스트에서 한 번 실행해 둡니다(재부팅하면 다시 해야 합니다).

   ```bash
   echo 1 | sudo tee /sys/module/kvm/parameters/ignore_msrs
   ```

4. 실행합니다.

   ```bash
   ./mac.sh
   ```

- `-gdb tcp:127.0.0.1:1234`는 커널 디버깅용입니다([DEBUGGING.md](DEBUGGING.md)). 쓰지 않으면 지워도 됩니다.
- `-monitor stdio`라서 실행한 터미널이 QEMU 모니터가 됩니다.

**virt-manager 사용 (`macOS-libvirt-Sequoia.xml`)**

1. XML의 `$HOME/OSX-KVM/...` 경로 세 곳(`loader`, `nvram`, 디스크 `source`)을 실제 절대 경로로 바꿉니다. libvirt는 `$HOME` 같은 환경 변수를 풀어 주지 않습니다.
2. `<filesystem>` 블록은 호스트 폴더(예시 `/home/<user>/Temp`)를 virtiofs로 게스트에 공유하는 예시입니다. 쓰지 않으면 블록을 지우고, 쓰면 `source dir`를 자기 폴더로 바꿉니다. 여러 폴더를 붙이려면 `<address>`의 `slot`을 1씩 늘려 더합니다. `<uuid>`와 `<mac address>`는 예시 VM의 값이므로 지우거나 바꿉니다(지우면 libvirt가 새로 만듭니다).
3. `<gl rendernode="/dev/dri/renderD128"/>`가 호스트의 GPU 렌더 노드와 맞는지 확인합니다(`ls /dev/dri`).
4. 3D·Metal(Venus)을 쓰려면 §1.2의 호스트 설정(`qemu.conf`)을 먼저 합니다. XML 쪽 설정은 예시에 들어 있습니다.
5. 도메인을 등록합니다.

   ```bash
   virsh -c qemu:///system define macOS-libvirt-Sequoia.xml
   ```

6. virt-manager(또는 virt-viewer)에서 `macOS` VM을 엽니다.

- 비디오, USB(xhci), 네트워크(virtio-net) 장치는 루트 버스(`pcie.0`)에 직접 둡니다. `pcie-root-port` 뒤에 두면 각각 "Display output is not active." 화면, 키보드·마우스 불능, Ethernet 연결 실패가 생겼습니다(XML 주석 참고).
- 네트워크는 libvirt `default` 네트워크(NAT)에 붙습니다. 게스트 SSH는 게스트 IP(`virsh -c qemu:///system domifaddr macOS`)로 접속합니다. `mac.sh`처럼 호스트 2222 → 게스트 22 포트 포워딩이 필요하면 `<interface type="user">`와 `passt` 백엔드를 씁니다(libvirt에서 user 네트워크의 포트 포워딩은 `passt`로만 됩니다).

### 1.2 libvirt에서 3D·Metal(Venus) 쓰기

게스트 Vulkan(`vvideo_3d`)과 Metal 번들은 호스트 `virtio-vga-gl`의 `blob`·`venus`·`hostmem`이 켜져 있어야 동작합니다. libvirt로 실행할 때는 XML만으로는 되지 않고 호스트 설정이 함께 필요합니다. 예시 [macOS-libvirt-Sequoia.xml](OSX-KVM/macOS-libvirt-Sequoia.xml)에는 아래 2~6이 들어 있습니다.

1. **호스트 `qemu.conf`**: `/etc/libvirt/qemu.conf`에 다음 줄을 넣고 libvirt 데몬을 다시 시작합니다. 이 설정은 그 호스트의 모든 libvirt QEMU VM에 적용됩니다.

   ```ini
   seccomp_sandbox = 0
   ```

   ```bash
   sudo systemctl restart libvirtd
   ```

   모듈형 데몬을 쓰는 배포판에서는 `virtqemud`를 다시 시작합니다.

   ```bash
   sudo systemctl restart virtqemud
   ```

2. **AppArmor 라벨**: `</devices>` 뒤, `<qemu:commandline>`과 `<qemu:override>` 앞에 둡니다. 기존 apparmor `seclabel`이 있으면 이것으로 바꿉니다. 이 VM에 대한 AppArmor 제한이 꺼집니다.

   ```xml
   <seclabel type='none' model='apparmor'/>
   ```

3. **공유 메모리** (`<domain>` 아래). `<filesystem>`의 virtiofs 공유 폴더도 이 설정을 씁니다.

   ```xml
     <memoryBacking>
       <source type="memfd"/>
       <access mode="shared"/>
     </memoryBacking>
   ```

4. **화면과 비디오 장치** (`<devices>` 안). 화면은 SPICE GL(로컬 전용)이고 virt-manager·virt-viewer로 봅니다. `rendernode`는 호스트 GPU 렌더 노드(`ls /dev/dri`)와 맞추고, 비디오 장치는 루트 버스(`pcie.0`) slot 1에 둡니다(§1.1).

   ```xml
       <graphics type="spice">
         <listen type="none"/>
         <gl enable="yes" rendernode="/dev/dri/renderD128"/>
       </graphics>
       <video>
         <model type="virtio" heads="1" primary="yes">
           <acceleration accel3d="yes"/>
         </model>
         <address type="pci" domain="0x0000" bus="0x00" slot="0x01" function="0x0"/>
       </video>
   ```

5. **`isa-applesmc` 빼기** (`<qemu:commandline>` 안). VirtualSMC와 함께 쓰면 종료·재시작이 가끔 멈춥니다(METAL-ANALYSIS MA-146). 예시는 주석으로 막아 두었습니다.

   ```xml
       <!--qemu:arg value="-device"/>
       <qemu:arg value="isa-applesmc,osk=…"/-->
   ```

6. **`virtio-vga-gl` 속성** (`<qemu:override>`, 맨 끝). libvirt의 `<video>`에는 이 속성들이 없어 덮어쓰기로 넣습니다. `alias="video0"`는 위 `<video>` 장치의 libvirt 이름입니다. 예전 예시의 `<qemu:commandline>` `-set device.video0.…` 방식은 이것으로 바꿨습니다.

   ```xml
     <qemu:override>
       <qemu:device alias="video0">
         <qemu:frontend>
           <qemu:property name="blob" type="bool" value="true"/>
           <qemu:property name="hostmem" type="unsigned" value="536870912"/>
           <qemu:property name="venus" type="bool" value="true"/>
         </qemu:frontend>
       </qemu:device>
     </qemu:override>
   ```

   `hostmem`은 바이트 단위이고 536870912는 512 MiB입니다. README의 시험 환경은 256 MiB(`hostmem=256M`)입니다.

설정한 뒤 `virsh -c qemu:///system define`으로 다시 등록하고 VM을 켭니다. 게스트 쪽 boot-arg와 확인 방법은 [INSTALL.md](INSTALL.md) §5.1(`vvideo_3d`)과 [METAL.md](METAL.md) §2에 있습니다.

## 2. 호스트에서 디스크 스냅샷 만들기

드라이버는 커널에서 동작합니다. 문제가 생기면 부팅이 되지 않을 수 있으므로, **VM을 끈 상태에서** 스냅샷을 먼저 만들어 주세요. 켜진 상태의 qcow2에 `qemu-img snapshot`을 쓰면 이미지가 손상될 수 있습니다.

```bash
qemu-img snapshot -c before-virtiovga <게스트 디스크 이미지>.qcow2
```

OpenCore가 별도 이미지(예: `OpenCore.qcow2`)에 있다면 그 이미지도 함께 스냅샷을 만들어 주세요. 디스크가 qcow2가 아니면 이미지 파일을 복사해 둡니다.

## 3. 패키지 내려받기

GitHub 저장소 [good-ghost/OSX-VirtioVGA](https://github.com/good-ghost/OSX-VirtioVGA)의 Releases에서 `VirtioVGA-0.9.4.pkg`와 `VirtioVGA-0.9.4.pkg.sha256`을 내려받습니다. 내려받은 파일이 맞는지 확인합니다.

```bash
shasum -a 256 -c VirtioVGA-0.9.4.pkg.sha256
```

`OK`가 나와야 합니다. 두 파일이 같은 폴더에 있어야 합니다.

## 4. 패키지 설치

터미널에서 설치하는 방법을 권합니다(서명 경고를 거치지 않습니다).

```bash
sudo installer -pkg VirtioVGA-0.9.4.pkg -target /
```

Finder에서 설치하려면 파일을 오른쪽 클릭한 뒤 **열기**를 고릅니다. 패키지가 설치하는 것은 다음과 같습니다.

| 위치 | 내용 |
| ---- | ---- |
| `/Library/Extensions/VirtioVGA.kext` | 본 드라이버. 설치 뒤 `kmutil load -z -p`로 보조 kernel collection에 등록됩니다 |
| `/Library/Application Support/VirtioVGA/` | 보조 kext(`VirtioVGANdrvBlocker.kext`), `opencore-setup.sh`, `uninstall.sh`, `vvstat`, 창 크기 자동 전환 에이전트 앱 `VirtioVGA Dynamic Resize.app`, 라이선스 |
| `/Library/LaunchAgents/local.virtiovga.vvresize.plist` | 창 크기 자동 전환 에이전트 (로그인할 때 시작, 로그인 항목에 "VirtioVGA Dynamic Resize"로 보임) |
| `/Library/PreferencePanes/VirtioVGA.prefPane` | 설정 패널(시스템 설정 맨 아래 **VirtioVGA**) |

이 저장소에서 빌드한 패키지(`packaging/build-pkg.sh`)에는 `metal-ws.sh`, `metal-apps.sh`, `display-modes.sh`와 제3자 고지가 더 들어 있습니다.

"The install requires restarting now"라는 안내가 나와도 **아직 재부팅하지 마세요.** 다음 단계의 OpenCore 설정을 먼저 해야 합니다.

## 5. OpenCore 설정 (처음 한 번)

```bash
sudo "/Library/Application Support/VirtioVGA/opencore-setup.sh"
```

스크립트가 하는 일은 다음과 같습니다.

1. `EFI/OC/config.plist`가 있는 EFI 파티션을 찾아 마운트하고, 찾은 경로를 보여 준 뒤 계속할지 묻습니다. 찾지 못하면 `--efi disk0s1`처럼 장치를 지정해 주세요.
2. `config.plist`를 `config.plist.bak-<시각>-virtiovga`로 백업합니다.
3. 보조 kext `VirtioVGANdrvBlocker.kext`를 `EFI/OC/Kexts`에 복사하고 `Kernel > Add`에 항목을 넣습니다. 이 kext는 부팅 초기에 기존 화면 드라이버(IONDRV)가 virtio GPU에 붙지 않게 합니다.
4. `csr-active-config`를 `0x201`(`01020000`, Kext Signing만 해제)로 설정합니다. 서명 없는 본 드라이버를 보조 kernel collection에서 로드하려면 필요합니다. VirtioVGA 0.9.4 패키지의 스크립트는 항상 0x201로 바꿉니다. 이 저장소에서 빌드한 패키지의 스크립트는 이미 0x203(Metal 번들을 쓰는 시험용 VM)이면 그대로 둡니다. Metal 번들을 쓸 시험용 VM에는 이 저장소에서 빌드한 패키지를 설치해 주세요.

패키지를 설치할 때 SIP가 서명 없는 kext를 막고 있었다면 드라이버 등록이 대기 상태로 남습니다. 이때는 스크립트가 "(1/2)"로 알려 주며, 재부팅한 뒤 스크립트를 한 번 더 실행하고 다시 재부팅합니다.

바꿀 내용만 보려면 `--dry-run`을 붙여 실행합니다. 끝나면 출력 마지막 줄에 되돌리는 명령이 나옵니다. 백업 파일 이름을 적어 두세요.

## 6. 재부팅과 확인

```bash
sudo shutdown -r now
```

부팅 뒤 상태를 확인합니다.

```bash
"/Library/Application Support/VirtioVGA/vvstat"
```

- 종료 코드가 0이고 `init driver-ok`, `framebuffer: attached`가 보이면 정상입니다.
- `system_profiler SPDisplaysDataType`에서 GPU 이름이 **Virtio GPU**, VRAM이 **128 MB**로 보입니다.
- 시스템 설정 > 디스플레이에서 해상도를 고를 수 있습니다(1024×768 ~ 2560×1600, HiDPI 포함).
- `csrutil status`가 Custom Configuration(Kext Signing: disabled)이어야 합니다.

## 7. 사용과 설정

- **창 크기 자동 전환**: 호스트에서 QEMU 창 크기를 바꾸면 게스트 해상도가 따라 바뀝니다. 끄려면 boot-arg `vvideo_autoresize=0`을 넣습니다([INSTALL.md §5.1](INSTALL.md)).
- **설정값**: boot-arg 목록과 kext 기본값은 [INSTALL.md §5](INSTALL.md)에 있습니다.
- **알려진 제약**: Metal(GPU 가속)과 투명 효과는 없습니다. 그 밖의 제약은 [INSTALL.md §8](INSTALL.md)에 있습니다.

## 8. 부팅이 되지 않거나 화면이 이상할 때

가벼운 방법부터 써 주세요.

1. **드라이버만 끄기**: OpenCore 부팅 선택 화면 또는 Recovery 터미널에서 boot-args에 `-vvideooff`를 넣으면 드라이버가 장치에 붙지 않고 기존 화면으로 부팅됩니다. 방법은 [INSTALL.md §7](INSTALL.md)에 있습니다.
2. **config.plist 되돌리기**: Recovery 터미널에서 5단계의 백업 파일을 `config.plist`로 복사합니다.

   ```bash
   diskutil mount disk0s1
   ```

   ```bash
   cp /Volumes/EFI/EFI/OC/config.plist.bak-<시각>-virtiovga /Volumes/EFI/EFI/OC/config.plist
   ```

3. **스냅샷 복원**: 호스트에서 VM을 끄고 2단계의 스냅샷으로 되돌립니다.

   ```bash
   qemu-img snapshot -a before-virtiovga <게스트 디스크 이미지>.qcow2
   ```

문제를 알려 주실 때는 `vvstat --log 40` 출력과 `/Library/Logs/DiagnosticReports`의 패닉 보고서를 함께 보내 주세요([DEBUGGING.md](DEBUGGING.md)).

## 9. 제거

```bash
sudo "/Library/Application Support/VirtioVGA/uninstall.sh"
```

순서대로 OpenCore의 보조 kext를 끄고(백업 후 `Enabled false`), 에이전트와 본 드라이버를 지운 뒤 보조 kernel collection을 다시 만듭니다. 끝나면 재부팅합니다. 보조 kext만 남고 본 드라이버가 없으면 기존 화면 드라이버도 막혀 화면이 나오지 않으므로, 손으로 지우지 말고 이 스크립트를 써 주세요. 13·14·15·26에서 이 절차를 실행해 정상 부팅을 확인했습니다(WI-30.011).

제거한 뒤에도 남는 것은 다음과 같습니다. 그대로 두어도 부팅에 영향이 없었습니다.

| 남는 것 | 설명 |
| ------- | ---- |
| EFI의 `OC/Kexts/VirtioVGANdrvBlocker.kext`와 `config.plist`의 항목 | `Enabled false`라 올라오지 않습니다. 다시 설치하면 이 항목을 켭니다 |
| EFI의 `config.plist` 백업 | 설정을 바꿀 때마다 만든 사본입니다 |
| boot-args의 `vvideo_3d=1 vvideo_metal=1` | Metal 장치를 쓰려고 넣은 경우입니다. 드라이버가 없으면 읽는 곳이 없습니다 |
| `/Library/GPUBundles/VirtioMetal.bundle`, `/Library/Application Support/VirtioMetal` | Metal 번들을 따로 설치한 경우입니다. 지우는 방법은 [METAL.md](METAL.md)에 있습니다 |

14에서는 제거하고 처음 부팅한 직후에 `pkgutil`을 실행하면 macOS 커널이 패닉으로 재시작할 때가 있습니다. 재시작한 뒤에는 정상입니다([INSTALL.md §8](INSTALL.md)).

## 10. 0.9.0 이전 버전에서 올리기

0.9.0에서 이름이 바뀌었습니다(`VirtioVideo.kext` → `VirtioVGA.kext`, `VirtioVideoNdrvBlocker.kext` → `VirtioVGANdrvBlocker.kext`, bundle id `local.virtiovideo.*` → `local.virtiovga.*`). 새 VM과 같은 순서(4~6단계)로 설치하면 됩니다.

- 패키지가 예전 `/Library/Extensions/VirtioVideo.kext`와 예전 에이전트(`local.virtiovideo.vvresize`)를 지웁니다.
- `opencore-setup.sh`가 `Kernel > Add`의 예전 `VirtioVideo*` 항목과 EFI의 예전 kext 폴더를 지우고 새 항목을 넣습니다.
- 개발 중에 `scripts/vvresize-agent.sh install`로 사용자 에이전트를 설치했다면, 패키지가 그것도 지우고 전역 에이전트로 바꿉니다.

이 순서는 0.0.51을 쓰던 VM에서 2026-11-25에 확인했습니다.
