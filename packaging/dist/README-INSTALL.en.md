# OSX-VirtioMETAL @VERSION@ installation guide

English | [한국어](README-INSTALL.md)

An experimental driver for macOS guests on QEMU `virtio-vga-gl` (Venus). **It is in the testing stage.** Install it only on test VMs (VMs with a disk copy made beforehand).

| Item | Requirement |
| ---- | ----------- |
| macOS | x86_64 13.7.8 `22H730`, 14.8.9 `23J631`, 15.8.3 `24H241`, 15.8.4 `24H326`, 26.7.3 `25G342` or 26.7.4 `25G429`. No Metal device is created on other builds. WindowServer compositing (experimental) can be turned on only on `22H730`, `23J631`, `24H241` and `24H326`, and on 13 and 14 the driver runs with polling. Keep system sleep off (INSTALL §8) |
| Host | Tested with QEMU 10.0.13. `-device virtio-vga-gl,venus=on,blob=on,hostmem=256M`, `-display gtk,gl=on` (or an equivalent GL display). If OpenCore loads `VirtualSMC`, remove QEMU's `isa-applesmc` (shutdown and restart sometimes hang, INSTALL §2.1) |
| Boot loader | OpenCore |
| Signing | None. Not signed or notarized by Apple |

Details are in the repository documents: [INSTALL](https://github.com/good-ghost/OSX-VirtioMETAL/blob/v@VERSION@/docs/INSTALL.en.md), [METAL](https://github.com/good-ghost/OSX-VirtioMETAL/blob/v@VERSION@/docs/METAL.en.md), [README "Before you use it"](https://github.com/good-ghost/OSX-VirtioMETAL/blob/v@VERSION@/README.en.md).

## Contents

| File | Contents |
| ---- | -------- |
| `VirtioVGA-@VERSION@.pkg` | 2D driver kext, OpenCore helper kext and setup script, settings pane, window size agent, uninstall script |
| `VirtioMetal.bundle` | Metal bundle (optional, uses the host GPU through Venus and Vulkan) |
| `metal-bundle.sh` | Installs and removes the Metal bundle |
| `LICENSE`, `THIRD-PARTY-NOTICES.txt` | This project's MIT license and third-party notices (Mesa, LLVM) |
| `SHA256SUMS` | SHA-256 for each file |

First check the files.

```bash
shasum -a 256 -c SHA256SUMS
```

## 1. Installing the driver

1. Install the package. It is unsigned and may be blocked when opened in Finder, so install it from the terminal.
   ```bash
   sudo installer -pkg VirtioVGA-@VERSION@.pkg -target /
   ```
   On a new VM where SIP is still on, the installer says that kext registration waits until after the OpenCore setup (the install succeeds).
2. Set up OpenCore once. The script finds the EFI, backs up `config.plist` and adds the helper kext and settings (INSTALL §2).
   ```bash
   sudo "/Library/Application Support/VirtioVGA/opencore-setup.sh"
   ```
   If step 1 postponed the registration, it ends with "완료했습니다(1/2)" (done, 1 of 2). Restart and run the same command once more; this time it registers the kext and turns the helper kext on.
3. Restart and check.
   ```bash
   "/Library/Application Support/VirtioVGA/vvstat"
   ```

## 2. Metal bundle (optional)

The Metal bundle must go into `/Library/GPUBundles`, which SIP protects. So **SIP must be lowered to 0x203 (file system protection off)**. Do this only on test VMs.

1. Mount the EFI and back up `config.plist` (check the OpenCore EFI with `diskutil list` and put it in place of `disk0s1`).
   ```bash
   sudo diskutil mount disk0s1
   ```
   ```bash
   sudo cp -p /Volumes/EFI/EFI/OC/config.plist /Volumes/EFI/EFI/OC/config.plist.bak-metal
   ```
2. Set SIP to 0x203 and put `vvideo_3d=1 vvideo_metal=1` in the boot-args. If boot-args already has values, append these after them.
   ```bash
   sudo plutil -replace NVRAM.Add.7C436110-AB2A-4BBB-A880-FE41995C9F82.csr-active-config -data AwIAAA== /Volumes/EFI/EFI/OC/config.plist
   ```
   ```bash
   sudo /usr/libexec/PlistBuddy -c "Set :NVRAM:Add:7C436110-AB2A-4BBB-A880-FE41995C9F82:boot-args keepsyms=1 vvideo_3d=1 vvideo_metal=1" /Volumes/EFI/EFI/OC/config.plist
   ```
   ```bash
   plutil -lint /Volumes/EFI/EFI/OC/config.plist
   ```
3. Restart, install the bundle, and restart again.
   ```bash
   sudo ./metal-bundle.sh install
   ```
4. Check: `./metal-bundle.sh status`. The device is visible only to allowed processes (started with the environment variable `VVMETAL_ENABLE=1`, or apps allowed with `metal-apps.sh`, METAL §3).

WindowServer compositing (experimental, off by default) is turned on and off in the VirtioVGA pane of System Settings. Turning it on **turns off AMFI (code signature checks for the whole system).** Read METAL §8 and the pane's explanation of the risks and how to revert first.

## 3. Removing

```bash
sudo ./metal-bundle.sh purge
```
```bash
sudo "/Library/Application Support/VirtioVGA/uninstall.sh"
```

Then restart. To return SIP to 0x201, remove the bundle first and then restore `config.plist` from the backup or set `csr-active-config` to `AQIAAA==`.

## 4. If something goes wrong

- If you cannot log in or the screen is wrong: INSTALL §7 (Recovery and host recovery), METAL §8.2 (returning to the default state over SSH from the host).
- Restoring the disk copy is the most reliable.
- Please report security problems as described in [SECURITY.en.md](https://github.com/good-ghost/OSX-VirtioMETAL/blob/main/SECURITY.en.md), not in public issues.
