# Installation, Settings and Rollback Procedures

English | [한국어](INSTALL.md)

Target environment: OSX-KVM guest macOS 13, 14, 15 and 26 (supported builds in the table below), OpenCore 1.0.6 or 1.0.8, EFI partition `disk0s1`, QEMU `-device virtio-vga`.
Rewritten as of 2026-11-25 (WI-5.009). When the configuration changes, this document is updated as well.

The kext runs in the kernel. Do the preparation in §1 first every time you install or update.

**When installing on a new VM, follow [NEW-VM-INSTALL.en.md](NEW-VM-INSTALL.en.md) (pkg).** This document covers the development procedure of building from source and installing/replacing individual files by hand, along with details of settings and rollback. The names changed in 0.9.0 (`VirtioVideo` → `VirtioVGA`, bundle id `local.virtiovideo.*` → `local.virtiovga.*`).

## Supported macOS builds

| macOS | Build | 2D driver | Interrupts | Metal in allowed apps | WindowServer compositing (experimental) |
| ----- | ----- | --------- | ---------- | --------------------- | --------------------------------------- |
| 13.7.8 Ventura | `22H730` | Yes | polling | Yes | Allowed (from 0.15.0) |
| 14.8.9 Sonoma | `23J631` | Yes | polling | Yes | Allowed (from 0.15.0) |
| 15.8.3 Sequoia | `24H241` | Yes | MSI-X | Yes | Allowed |
| 15.8.4 Sequoia | `24H326` | Yes | MSI-X | Yes (from 0.16.0) | Allowed (from 0.16.0) |
| 26.7.3 Tahoe | `25G342` | Yes | MSI-X | Yes | Not allowed (WindowServer crashes when on) |
| 26.7.4 Tahoe | `25G429` | Yes | MSI-X | Yes (from 0.16.0) | Not allowed (WindowServer crashes when on) |

- All are x86_64. On other builds the 2D driver loads but no Metal device is created (the private interfaces are checked per build). A different build of the same macOS version is not supported.
- On 13 and 14 the PCI layer does not configure MSI-X, so the driver runs with polling (1 ms while there is work, 10 ms when idle). Screen speed is the same and idle CPU use is about the same as with MSI-X.
- WindowServer compositing can be turned on only on builds that passed the per-build switch-on test (only 15.8.3 `24H241` in 0.14.0; also 13.7.8 `22H730` and 14.8.9 `23J631` from 0.15.0, and 15.8.4 `24H326` from 0.16.0). On other builds `metal-ws.sh on` and the settings pane do not turn it on. 26.7.3 and 26.7.4 are not allowed because with compositing on WindowServer crashes almost every time at login (7–8 s after login, when menu bar items attach), which ends the login session and returns to the login window. The crash is inside the transient surface tracking of macOS Core Animation; the requests our bundle gets are the same as on 15, and changing the driver-side answers did not prevent it (MA-142, MA-158, MA-161, Q-40 C 2026-12-16).
- The order for checking a new macOS build and adding it to the list is in [DEBUGGING.en.md](DEBUGGING.en.md) §4.1.
- 10-bit video does not appear on screen (its area is empty). This also happens without the Metal bundle and looks like a limit of software screen compositing in macOS. The default wallpaper of 14 is a 10-bit video, so if the wallpaper disappears after login, choose a still image.

## Components at a glance

| Component | Location | Loading method | Role |
| --------- | ---- | --------- | ---- |
| `VirtioVGA.kext` (main driver) | `/Library/Extensions` | Auxiliary kernel collection (`kmutil load -z -p`, then reboot) | virtio-gpu device initialization, `IOFramebuffer`, screen transfer, cursor, EDID |
| `VirtioVGANdrvBlocker.kext` (helper) | `EFI/OC/Kexts` | OpenCore injection (Boot KC) | Adds `AAPL,iokit-ignore-ndrv` to the GPU PCI device early in boot so that IONDRV does not attach |
| `vvresize` (Login Items name "VirtioVGA Dynamic Resize", app bundle `VirtioVGA Dynamic Resize.app` from 0.11.0) | pkg: `/Library/Application Support/VirtioVGA` + `/Library/LaunchAgents`, development: `~/Library/Application Support/VirtioVGA` (`scripts/vvresize-agent.sh install`) | Starts at login | Completes the automatic host window-size switching (§5.4). Keep only one of the two |
| Tools (pkg) | `/Library/Application Support/VirtioVGA` | — | `opencore-setup.sh` (OpenCore setup), `uninstall.sh` (removal), `vvstat` (status query), `metal-ws.sh` (WindowServer compositing switch, 0.11.0), `metal-apps.sh` (Metal allow list for apps opened from Finder, 0.13.0), `display-modes.sh` (shows both HiDPI and 1:1 resolutions, 0.15.0) |
| Settings pane (pkg, 0.11.0) | `/Library/PreferencePanes/VirtioVGA.prefPane` | **VirtioVGA** at the bottom of System Settings | Turns WindowServer Metal compositing (experimental) on and off and shows state, explanation and how to revert ([METAL.en.md](METAL.en.md) §8). Development install: `prefpane/build.sh && sudo scripts/prefpane.sh install` |

- Why the main driver is not injected through OpenCore: a kext that uses IOGraphicsFamily symbols does not load through OpenCore injection (T-04).
- SIP: `csr-active-config` = `01020000` (0x201, only Kext Signing disabled). Do not relax it further than this.
- Replace the kext **by rebooting**. Running `kmutil unload` while the driver is in charge of the screen leaves the VM stopped in a panic state (NFR-003 v1.3, WI-5.003).

## 1. Preparation (every time you install or update)

1. Create a **host disk snapshot**. Run it with the VM shut down (running `qemu-img snapshot` on a qcow2 while the VM is running can corrupt the image).

   ```bash
   qemu-img snapshot -c before-virtiovga-<date> <guest disk image path>.qcow2
   ```

   Listing and restoring:

   ```bash
   qemu-img snapshot -l <guest disk image path>.qcow2
   ```

   ```bash
   qemu-img snapshot -a before-virtiovga-<date> <guest disk image path>.qcow2
   ```

   If the guest disk is not qcow2, make a copy of the image file.

2. Build and test: `scripts/build.sh`, `scripts/test.sh` (both exit code 0), `kmutil libraries -p build/VirtioVGA.kext` (exit code 0).
3. Check that the dSYM of the build to be installed is in `build/dsym-archive/<UUID>.dSYM` (needed for panic analysis, [DEBUGGING.en.md §2.3](DEBUGGING.en.md)). UUID: `dwarfdump --uuid build/VirtioVGA.kext/Contents/MacOS/VirtioVGA`

## 2. One-time setup (OpenCore)

Mount the EFI (administrator password, entered by the user). The mount point is `/Volumes/EFI`; it is unmounted on reboot.

```bash
sudo diskutil mount disk0s1
```

Back up before making changes (record it in the §9 list).

```bash
sudo cp -p /Volumes/EFI/EFI/OC/config.plist /Volumes/EFI/EFI/OC/config.plist.bak-<date>-<reason>
```

`packaging/opencore-setup.sh` (in the pkg, `/Library/Application Support/VirtioVGA/opencore-setup.sh`) makes the settings below and copies the helper kext in one go after a backup. When the pkg is installed on a new VM with SIP on, the pkg postpones registering the main kext ("registration pending"), and on its first run this script only lowers SIP, leaves the helper kext off and ends with "완료했습니다(1/2)" (done, 1 of 2). Run it once more after a restart to register the main kext and turn the helper kext on (WI-28.002; blocking IONDRV without the main kext leaves the boot screen stuck). When doing it by hand, `config.plist` must contain the following.

| Location | Value |
| ---- | -- |
| `NVRAM > Add > 7C436110-AB2A-4BBB-A880-FE41995C9F82 > csr-active-config` | `01020000` (data) |
| `NVRAM > Delete > 7C436110-…` | includes `csr-active-config`, `boot-args` |
| `NVRAM > Add > 7C436110-… > boot-args` | `keepsyms=1` (default) |
| `Kernel > Add` VirtioVGANdrvBlocker | `Arch x86_64`, `BundlePath VirtioVGANdrvBlocker.kext`, `ExecutablePath Contents/MacOS/VirtioVGANdrvBlocker`, `PlistPath Contents/Info.plist`, `MinKernel 24.0.0`, `Enabled true`. After Lilu and WhateverGreen |
| `Kernel > Add` VirtioVGA (old OpenCore injection entry) | If present, `Enabled false` (since 2026-11-24) |

- If a data value is entered with PlistBuddy, it is stored as an ASCII string. Use `plutil -replace … -data AQIAAA==` (= `01020000`).
- To add an item to an array, use `plutil -insert Kernel.Add -json '{…}' -append` instead of PlistBuddy (adding with PlistBuddy put it in the wrong position).
- After editing, `plutil -lint /Volumes/EFI/EFI/OC/config.plist` must print `OK`.

Copy the helper kext (the first time, and whenever the helper kext changes):

```bash
sudo rm -rf /Volumes/EFI/EFI/OC/Kexts/VirtioVGANdrvBlocker.kext && sudo ditto --norsrc --noextattr build/VirtioVGANdrvBlocker.kext /Volumes/EFI/EFI/OC/Kexts/VirtioVGANdrvBlocker.kext && sudo dot_clean -m /Volumes/EFI/EFI/OC
```

After rebooting, check that `csrutil status` is Custom Configuration (Kext Signing: disabled).

### 2.1 Remove `isa-applesmc` from QEMU (recommended)

If OpenCore injects `VirtualSMC.kext`, remove the `-device isa-applesmc,…` line from the QEMU script. With both, shutting down or restarting sometimes hangs on 26 and 14 (9 of 60 on 26). With only one of them all 60 restarts were normal (MA-146).

- Before removing it, check that `VirtualSMC` is loaded: `kmutil showloaded --list-only | grep VirtualSMC`. If nothing is printed, keep `isa-applesmc`. Without both, macOS may not boot (not tested).
- To undo, put the line back.

### 2.2 Updating OpenCore from 1.0.6 to 1.0.8 (optional)

This does not fix the hang. The test VMs with 13, 14, 15 and 26 were updated with these steps and the regressions stayed the same (MA-146). **Shut down the VM and copy the disk image first.** Download `OpenCore-1.0.8-RELEASE.zip` from the releases of the official repository (`acidanthera`), extract it to `~/Downloads/OpenCore-1.0.8-RELEASE`, mount the EFI partition and run:

```bash
cd ~/Downloads/OpenCore-1.0.8-RELEASE/X64/EFI && sudo cp BOOT/BOOTx64.efi /Volumes/EFI/EFI/BOOT/ && sudo cp OC/OpenCore.efi /Volumes/EFI/EFI/OC/ && for f in $(ls /Volumes/EFI/EFI/OC/Drivers); do [ -f OC/Drivers/$f ] && sudo cp OC/Drivers/$f /Volumes/EFI/EFI/OC/Drivers/; done
```

```bash
i=0; while sudo /usr/libexec/PlistBuddy -c "Print :UEFI:Drivers:$i" /Volumes/EFI/EFI/OC/config.plist >/dev/null 2>&1; do sudo /usr/libexec/PlistBuddy -c "Add :UEFI:Drivers:$i:HideVerbose bool false" /Volumes/EFI/EFI/OC/config.plist; i=$((i+1)); done
```

```bash
sudo ~/Downloads/OpenCore-1.0.8-RELEASE/Utilities/ocvalidate/ocvalidate /Volumes/EFI/EFI/OC/config.plist
```

Restart after it prints `No issues found`, and check that `nvram 4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:opencore-version` starts with `REL-108`. Do not overwrite `config.plist`, `Kexts` or `ACPI`. For `Lilu` (1.7.2) and `VirtualSMC` (1.3.8), replace the folders with the same names in `EFI/OC/Kexts`. If your setup uses `WhateverGreen`, it can be replaced with 1.7.1 in the same way (regressions and 40 restarts on the four builds of the test VMs were unchanged). From a version other than 1.0.6 more settings may have changed; follow the messages of `ocvalidate`.

## 3. Installing and updating the main driver

The user enters the password in the terminal.

```bash
sudo rm -rf /Library/Extensions/VirtioVGA.kext && sudo ditto --norsrc --noextattr build/VirtioVGA.kext /Library/Extensions/VirtioVGA.kext && sudo chown -R root:wheel /Library/Extensions/VirtioVGA.kext && sudo kmutil load -z -p /Library/Extensions/VirtioVGA.kext
```

- The normal result is Code 28 "requires a reboot". Then reboot.
- Without `-z` (skip the approval check) it fails with Code 27 (not approved). The unsigned kext could not be approved with the Allow button in System Settings.
- Check before rebooting (optional): `kmutil inspect -B /Library/KernelCollections/AuxiliaryKernelExtensions.kc | grep virtiovga`

## 4. Verifying the installation

```bash
scripts/vvstat.sh
```

- Exit code 0 means the driver initialized the device (`init driver-ok`) and the framebuffer is attached.
- The first line shows the kext version; `--log 20` shows recent logs. For a detailed interpretation see [DEBUGGING.en.md §1](DEBUGGING.en.md).
- Load location: `kmutil showloaded --collection aux | grep -i virtiovga` (main driver), `kmutil showloaded --collection boot | grep -i virtiovga` (helper kext)
- IONDRV blocking: `ioreg -r -c IOPCIDevice -l -w0 | grep VVNdrvBlocked` → `"set"`

## 5. Settings

### 5.1 boot-args

OpenCore **rewrites boot-args from the config.plist value on every boot** (`boot-args` is in `NVRAM > Delete`). Changing them with `nvram boot-args=...` in macOS or Recovery is overwritten on the next boot, so edit config.plist.

```bash
sudo /usr/libexec/PlistBuddy -c "Set :NVRAM:Add:7C436110-AB2A-4BBB-A880-FE41995C9F82:boot-args keepsyms=1 <value to add>" /Volumes/EFI/EFI/OC/config.plist
```

| boot-arg | Value | Default | Purpose |
| -------- | -- | ---- | ---- |
| `-vvideooff` | flag | none | Disables the driver. The helper kext does not add the property and the main kext also refuses matching, so IONDRV takes the screen (§6) |
| `-vvideoswcursor` | flag | none | Turns off the hardware cursor and uses a software cursor (REQ-051) |
| `vvideo_cursor_scale` | 50 / 100 | Info.plist value | Cursor size ratio (§5.2) |
| `vvideo_flush_ms` | 4–1000 | 16 | Screen transfer period (ms). Out-of-range values fall back to the default |
| `vvideo_dirty` | 0 / 1 | Info.plist value | Transfer only changed regions (§5.2) |
| `vvideo_dirty_tile` | power of 2 from 16 to 256 | Info.plist value | Change detection tile size |
| `vvideo_autoresize` | 0 / 1 | Info.plist value | Automatic host window-size switching (§5.4) |
| `vvideo_log` | 0 / 1 / 2 | 1 | Log level (0 error, 1 info, 2 debug) |
| `vvideo_irq` | 0 / 1 / 2 | 0 | Interrupt mode (MSI-X / INTx / Poll). On this device, 1 falls back to Poll |
| `vvideo_3d` | 0 / 1 | 0 | Experimental (0.9.3 and later): turns on guest Vulkan (Venus). The host needs `venus=on,blob=on,hostmem=`; if the conditions are not met it works in 2D. See [VULKAN.en.md](VULKAN.en.md) for how to use it |
| `vvideo_fail` | 1 / 2 / 3 | none | For testing: injects a failure at the transport layer, device initialization, or framebuffer stage (to check that it falls back to IONDRV) |
| `vvideo_test_reset` | 1, 2 | none | For testing: after 30 seconds, 1 simulates a device reset and 2 leaves commands unnotified until recovery to check the timeout and recovery (0.9.2 and later; while running, `vvctl reset 3`, 0.9.3 and later) |
| `vvideo_test_pattern` | 1 | none | For testing: color bands for 15 seconds after 90 seconds |
| `vvideo_takeover` | 1 | none | For testing: takes over from IONDRV while running. **May cause a panic** |

### 5.2 kext Info.plist defaults

These are defaults set by installing the kext alone, without editing the EFI. They are in `IOKitPersonalities > VirtioGpuDevice` in `kext/Info.plist`. If you change them, rebuild and reinstall. If a boot-arg with the same name exists, the boot-arg wins.

| Key | Default | Meaning |
| -- | ---- | ---- |
| `VVCursorScale` | 100 | Hardware cursor size (%). QEMU GTK draws the cursor without the window scale factor. When a HiDPI guest (2560×1600) is shown at half size, such as in a 1280×800 host window, set 50 (boot-arg `vvideo_cursor_scale=50`). Default 100 since 0.9.1 (WI-4.001) |
| `VVDirtyFlush` | 0 | Transfer only changed regions. Measurements showed no gain on the host and only increased guest CPU, so it is off |
| `VVDirtyTile` | 64 | Change detection tile size |
| `VVAutoResize` | 1 | Automatic host window-size switching (§5.4). With 0, the mode list is not changed even when the window size changes |

### 5.3 Changing at runtime (for measurement)

Only `VVDirtyFlush` and `VVDirtyTile` can be changed without a reboot. Root is required.

```bash
scripts/vvctl.sh dirty 1
```

### 5.4 Automatic host window-size switching (WI-6.001)

When you resize the QEMU window on the host, the guest resolution changes to that size. It consists of two parts: the driver and the agent.

1. Driver: when it receives a window-size event, it adds that size as a dynamic mode (ID 100), and when events stop for 600 ms it notifies IOGraphics of a connection change. WindowServer rereads the mode list and switches to ID 100, the EDID preferred resolution (= the window size).
2. Agent (`vvresize`): WindowServer then returns to the mode saved in the display settings. If the saved mode is a standard mode (for example 1920×1080 chosen in System Settings), the agent switches back to ID 100 and saves it in the settings. Once saved, subsequent changes are made by WindowServer alone.

Install, check, remove (no sudo needed, log `~/Library/Logs/vvresize.log`):

```bash
scripts/vvresize-agent.sh install
```

```bash
scripts/vvresize-agent.sh status
```

```bash
scripts/vvresize-agent.sh uninstall
```

- Turning it off: boot-arg `vvideo_autoresize=0` or Info.plist `VVAutoResize` 0. The agent follows the driver setting and does nothing.
- The screen flickers once when the window is resized. It takes about 1 second for the resolution to change (about 3 seconds and two flickers if the saved mode is a standard mode).
- The agent saves the mode it switched to in the display settings. If you choose a resolution in System Settings, that value is saved again.
- Status: the `auto resize` line of `scripts/vvstat.sh` (`on handler=enabled connect-changes=N last=WxH`).

## 6. How to disable or remove the driver

Use the lightest method first. If you installed with the pkg, complete removal is done with `sudo "/Library/Application Support/VirtioVGA/uninstall.sh"` (it disables the helper kext first, then deletes the main kext). If only the helper kext remains and the main kext is gone, IONDRV is also blocked and no screen appears.

1. **boot-arg `-vvideooff`** (§5.1): the kext loads but does not attach to the device. Check: `scripts/vvstat.sh` shows the framebuffer as `not attached` or `VirtioGpuDevice: not found`.
2. **Disable the helper kext**: set `Enabled false` for VirtioVGANdrvBlocker in `Kernel > Add`. The main kext does not match as a framebuffer if IONDRV has attached first.
3. **Remove the main kext**: `sudo rm -rf /Library/Extensions/VirtioVGA.kext`, then `sudo kmutil rebuild`, then reboot. (This procedure has not been run yet.)

## 7. When the system does not boot

If it boots but the screen looks wrong, see §7.3; if it does not boot at all, start from §7.1.

### 7.1 Booting into Recovery from the OpenCore boot picker

Current settings: `ShowPicker=true`, `Timeout=2` (seconds), `HideAuxiliary=true`, `PickerMode=External`.

1. Start the VM and, within 2 seconds, press an arrow key in the boot picker to stop the automatic boot.
2. Because `HideAuxiliary=true`, Recovery is hidden. Press **Space** to show the auxiliary entries and choose macOS Recovery.
3. In Recovery, Utilities > Terminal (the Recovery terminal runs as root, so no password is needed):

   ```bash
   diskutil mount disk0s1
   ```

   ```bash
   ls /Volumes/EFI/EFI/OC/config.plist.bak-*
   ```

   ```bash
   cp /Volumes/EFI/EFI/OC/config.plist.bak-<most recent good backup> /Volumes/EFI/EFI/OC/config.plist
   ```

4. Reboot.

Instead of reverting to a backup, you can also add `-vvideooff` to boot-args in the same terminal (the PlistBuddy command in §5.1, without `sudo` in Recovery).

If the main kext itself has to be removed: enter Safe Mode (boot-arg `-x` or Shift at boot) and run `sudo rm -rf /Library/Extensions/VirtioVGA.kext`, then `sudo kmutil rebuild`; if that still does not work, run `kmutil trigger-panic-medic --volume-root /Volumes/<volume>` in Recovery. (Neither has been run yet.)

OpenCore injects the helper kext (NdrvBlocker) in Recovery as well. If even Recovery does not boot, go to §7.2. On 2026-12-05, on the Metal test overlay (kext 0.10.0), Recovery stopped at the Apple logo and progress bar (§10.5).

### 7.2 Restoring the host snapshot

Shut down the VM and revert with `qemu-img snapshot -a` from §1. The EFI partition is on the same disk (`disk0s1`), so it is reverted as well.

### 7.3 When it boots but the screen looks wrong (recovery over SSH from the host)

macOS keeps running, so add `-vvideooff` through Remote Login (SSH). Remote Login must be enabled on the guest (enabled as of 2026-11-24, guest IP `192.168.122.75`).

```bash
ssh <user>@192.168.122.75
```

In the guest shell (the user enters the password):

```bash
sudo diskutil mount disk0s1
```

```bash
sudo /usr/libexec/PlistBuddy -c "Set :NVRAM:Add:7C436110-AB2A-4BBB-A880-FE41995C9F82:boot-args keepsyms=1 -vvideooff" /Volumes/EFI/EFI/OC/config.plist && plutil -lint /Volumes/EFI/EFI/OC/config.plist
```

```bash
sudo shutdown -r now
```

Even if the screen freezes, the Claude desktop session keeps running inside the guest. You can continue diagnosis from another device with Remote Control.

## 8. Known limitations

| Item | Details |
| ---- | ---- |
| Unloading at runtime | Not supported. Running `kmutil unload` while the driver is in charge of the screen leaves the VM stopped in a panic state (WI-5.003) |
| System sleep | Turning it off (`sudo pmset -a sleep 0`) is recommended. Going to sleep works, but after waking with QEMU (`system_wakeup`) the network does not come back and the VM has to be reset. This is the same on macOS 14, 15 and 26, and also with standard VGA without this driver (15, 26), so it is an S3 resume problem of the QEMU VM, not the driver. On 26, the VM once slept at the login window even with `sleep 0`. Display sleep works (WI-4.003, MA-121, 140) |
| Shutdown and restart hang | On 14 and 26 the screen sometimes freezes while shutting down or restarting (9 of 60 restarts on 26, 0 of 30 on 14). `AppleSMC` in macOS repeats its shutdown handling until the kernel stack overflows; the same hang happens with this driver removed and standard VGA (6 of 30). **It happens when `VirtualSMC` and QEMU `isa-applesmc` are used together; with `isa-applesmc` removed as in §2.1 all 60 restarts were normal.** If it hangs, reset or turn off the VM in QEMU. At the next login macOS may say that it restarted because of a problem (WI-30.001, 002, MA-144 to 146) |
| Panic right after removal on 14 | Running `pkgutil` within a minute of the first boot after removing the driver sometimes makes the macOS kernel panic (divide error) and restart (2 of 5). It was 0 of 5 without running a command and 0 of 5 with the driver installed. This driver is not loaded at that point, and the system is normal after the restart. The cause is unknown. After removal, waiting a few minutes after the first boot is recommended (WI-30.011, MA-149) |
| Installer preboot error on 26 | On 26.7.4 `installer` sometimes ends with `The upgrade failed … Failed to update preboot volume.` (2 of 3 tries in the 2026-12-16 test, 0 on 13, 14 and 15). It is an error in the step where the macOS installer updates the recovery booter on the preboot volume (DiskManagement `-69854`); even then the kext and the bundle were installed and worked after rebooting. If this message appears, run the install command once more (WI-31.006, MA-164) |
| Command-line programs on 13 and 14 | In a process where CoreGraphics is not loaded, `MTLCreateSystemDefaultDevice` returns `nil`. This is a macOS condition that Apple also documents. Link CoreGraphics or pick the device from `MTLCopyAllDevices`. Regular GUI apps are not affected (WI-28.010, MA-125, 140) |
| Window size auto resize on 14 | WindowServer sometimes puts the switched 1:1 mode back to the saved mode. The agent does not switch again to a size reverted within 30 s, and follows again when another size is announced (WI-28.006, MA-121) |
| Display sleep | Supported. During sleep the host window shows "Display output is not active." and it returns on key input (WI-4.002) |
| Metal and transparency effects | Not available. By default only the 2D framebuffer is used and no Metal device is created. Metal wallpapers such as Sequoia are replaced with a solid color, and the menu bar and Dock are opaque (Q-12, WI-5.007). The Metal driver under development shows a device only to allowed processes on test VMs, and transparency effects do not appear even with the experimental WindowServer compositing on (§10, [METAL.en.md](METAL.en.md) §8) |
| Recording | Guest `screencapture -V` fails. Record the screen on the host |
| Flicker during boot | When the progress bar is partly filled, the logo and progress bar disappear for about 0.8 seconds and reappear. Right after the first SET_SCANOUT, when the driver takes over the screen, the host (QEMU `virtio-vga-gl`, GTK GL display) briefly shows the screen differently, so the driver makes that moment black. 0.13.0 moved this moment to the resolution change right before login, but when WindowServer uses the same resolution as at boot, parts of the screen stayed black and the login screen colors were shifted. From 0.14.0 the driver takes over at WindowServer's first mode setting (even with the same resolution). If that defect shows on 0.13.0, boot-arg `vvideo_boot_hold=0` avoids it. Booting and operation are not affected (REQ-035 v4.17, WI-26.002, WI-27.006, WI-28.001, METAL-ANALYSIS MA-99, 100, 108, 116, 117) |
| 1:1 resolutions missing from the list | When the macOS HiDPI setting (`DisplayResolutionEnabled`) is on, modes wider than the EDID default resolution (the QEMU window size, 1280×800 at first) appear only as HiDPI. Run `sudo "/Library/Application Support/VirtioVGA/display-modes.sh" on` and reboot to see both 1:1 and HiDPI (0.15.0, MA-139). Use `off` to undo it |
| Window minimize animation | At 2560×1600 HiDPI, minimize (Genie) takes 3–10 seconds and looks choppy. This is because there is no Metal, so WindowServer draws with the CPU. At 1280×800 1:1 it takes 1–3 seconds, similar to IONDRV. Workaround: a 1:1 mode or the Dock minimize effect "Scale" |

## 9. config.plist backup list

| File (EFI/OC/) | When created | Contents |
| ------------------------------------- | --------------------------------- | ------------------------------------------ |
| `config.plist.bak-20261123-wi0002` | Before the first WI-0.002 install | Original settings without a VirtioVGA entry |
| `config.plist.bak-20261123-wi0005` | Before the WI-0.005 boot-args change | VirtioVGA entry present, boot-args `keepsyms=1` |
| `config.plist.bak-20261123-wi0003` | Before the WI-0.003 test | VirtioVGA entry present (Enabled=true), boot-args `keepsyms=1 vvideo_log=0` |
| `config.plist.bak-20261123-wi0004` | Before re-enabling the kext in WI-0.004 | VirtioVGA entry present (Enabled=false), boot-args `keepsyms=1` |
| `config.plist.bak-20261124-wi1001` | Before the WI-1.001 test | Enabled=true, boot-args `keepsyms=1` |
| `config.plist.bak-20261124-wi1007` | Before the WI-1.007 Poll test | Enabled=true, boot-args `keepsyms=1` |
| `config.plist.bak-20261124-wi1006` | Before the WI-1.006 recovery test | Enabled=true, boot-args `keepsyms=1 vvideo_irq=2` |
| `config.plist.bak-20261124-wi2004` | Before the WI-2.004 pattern test | Enabled=true, boot-args `keepsyms=1` |
| `config.plist.bak-20261124-wi2005-t04` | Before the T-04 stub (0.0.21) OC injection test | Enabled=true, boot-args `keepsyms=1` |
| `config.plist.bak-20261124-auxkc-sip` | Before SIP 0x201 and turning off OC injection | Enabled=true, csr `00000000` |
| `config.plist.bak-20261124-wi2004-redo` | Before reinstalling WI-2.004 after the snapshot restore | Original settings without a VirtioVGA entry (the backups above disappeared from the EFI because of the restore) |
| `config.plist.bak-20261125-wi4001` | Before the WI-4.001 software cursor test | boot-args `keepsyms=1` |
| `config.plist.bak-20261125-minimize` | Before the minimize comparison with IONDRV | boot-args `keepsyms=1` |
| `config.plist.bak-20261125-wi5010` | Before the WI-5.010 AC-05/06 reboot tests | boot-args `keepsyms=1` |
| `config.plist.bak-20261125-wi6001` | Before the WI-6.001 test of turning off automatic switching | boot-args `keepsyms=1` |
| `config.plist.bak-20261125-200809-virtiovga` | Before the 0.9.0 rename and the first `opencore-setup.sh` run | Old VirtioVideo and VirtioVideoNdrvBlocker entries present |
| `config.plist.bak-20261125-201204-virtiovga` | Before re-running `opencore-setup.sh` (upgrade test) | VirtioVGANdrvBlocker entry present |

All backups in the table above except `wi2004-redo` disappeared from the EFI when the 2026-11-24 host snapshot "WI-001" was restored.

## 10. Metal bundle (test VMs only)

What works, how to use it and its limitations are in [METAL.en.md](METAL.en.md). This section covers only building, installing and removing.

The Metal driver has two parts: the kernel service (`VVMetalAccelerator` in `VirtioVGA.kext`) and the user-space bundle `VirtioMetal.bundle` (METAL-DESIGN §1). The bundle is under development and is installed **only on test VMs (qcow2 overlays)**. It is not installed on the original VM (CLAUDE.md, where to test).

| Condition | Value | Reason |
| --------- | ----- | ------ |
| SIP | `csr-active-config` 0x203 (`03020000`, file system protection off) | SIP protects `/Library/GPUBundles`, and Metal looks for bundles only there and in `/System/Library/Extensions` (METAL-ANALYSIS MA-10, Q-18 final) |
| boot-args | `vvideo_3d=1 vvideo_metal=1` | Only with both values does the kernel publish the Metal service so that Metal looks for the bundle (REQ-090: 3D must be negotiated). If either is missing, the service is not published (`VVMetal = render-unavailable` and so on) and the bundle is not loaded even if installed |
| kext | Same version as the bundle | The bundle version is taken from `kext/Info.plist` at build time |

### 10.1 Build

```bash
scripts/build-bundle.sh release
```

- Output: `build/VirtioMetal.bundle` (ad-hoc signed) and `build/VirtioMetal.bundle.dSYM` (outside the bundle).
- Build Mesa Venus first ([VULKAN.en.md](VULKAN.en.md) §3: `mesa/build.sh release`, `mesa/build-tools.sh`). The script puts the release ICD and the Mesa license from the work folder (`VV_MESA_WORK`, default `mesa-venus` next to the repository) into the bundle and compiles with the Vulkan headers. It fails if they are missing.
- The shader converter and LLVM are linked into the bundle statically (WI-11.007). Build LLVM first with `converter/llvm/build-llvm.sh` (work folder `VV_LLVM_WORK`, default `llvm-air` next to the repository). The script builds the converter library with `converter/build.sh --bundle-lib` and puts the LLVM license into `Contents/Resources/LLVM-LICENSE.TXT`.
- To test only the Vulkan backend without installing: `tests/metal/build-tools.sh && build/metal-tools/vkbackend build/VirtioMetal.bundle 20`.
- Exit code 0 means success. The script checks that the bundle name and entry class match the kernel service's `MetalPluginName` and `MetalPluginClassName`, that the signature verifies, and that the output contains no user name, home path or host name; it fails if any check fails.

### 10.2 Install and update

The user types the password in the terminal.

```bash
sudo scripts/metal-bundle.sh install
```

- It installs only after confirming a test VM (the `VVDeviceFeatures` value, or on a boot with the driver off the shared memory size of the virtio-gpu PCI BAR4) and SIP file system protection off. It stops on the original VM. The `metal-bundle.sh` in the distribution bundle (§11) installs the bundle next to it and, instead of the development feature value, checks for a [supported build](#supported-macos-builds), this driver being attached and SIP file system protection off.
- An already installed bundle is kept as the previous version in `/Library/Application Support/VirtioMetal/previous`.
- Running processes keep the old bundle; processes started afterwards get the new one. To apply it to every process, including WindowServer, reboot.
- The bundle is loaded into almost every GUI process that uses Metal (MA-16). In processes that are not allowed, the entry class returns `nil` from `+allocWithZone:` right away, so no device is created (MA-18, REQ-094). For a bundle that changes this condition, first confirm 0 devices in a test process run without `VVMETAL_ENABLE` before rebooting.

### 10.3 Check

```bash
scripts/metal-bundle.sh status
tests/metal/build-tools.sh && tests/metal/p11-bundle-state.sh
```

- `status`: versions and signatures of the installed bundle and the previous version, the kernel Metal service properties (`MetalPluginName = VirtioMetal`), and the SIP state.
- `scripts/metal-stats.sh [period]` (default 1h): Metal status (REQ-103). Shows the kernel's service state, refusal counts and Venus render statistics, and for each allowed process that created a device within the period, its last summary (devices, buffers, pipelines, submissions, completions, errors) with totals.
- `p11-bundle-state.sh`: in addition, uses `mtlcount` to print the device count and whether the bundle is loaded for a not-allowed and an allowed process, whether WindowServer and loginwindow are running, and recent crash reports. Save it before and after installing and after removing, and compare.

### 10.4 Roll back and remove

```bash
sudo scripts/metal-bundle.sh rollback
```

```bash
sudo scripts/metal-bundle.sh remove
```

```bash
sudo scripts/metal-bundle.sh purge
```

- `rollback`: restores the kept previous version. If there is none, it only removes.
- `remove`: deletes `/Library/GPUBundles/VirtioMetal.bundle`. The kept previous version stays.
- `purge`: deletes both the bundle and the backup folder (`/Library/Application Support/VirtioMetal`), returning to the state before installation.
- `remove` and `purge` check only for sudo (WI-26.010). They can remove the bundle even in a boot with the driver off (`-vvideooff`).
- Either way, processes started afterwards are affected; to apply it to every process, reboot.
- Test record (2026-12-04 overlay, 0.10.0, `vvideo_3d=1 vvideo_metal=1`): right after install, new processes load the bundle with 0 devices; after rebooting with the bundle installed, login and WindowServer are normal with no new crash reports; after reinstall (previous version kept) → `rollback` → `remove` → `purge` and a reboot, the output of `tests/metal/p11-bundle-state.sh` matches the one before install (only the folder modification time differs).
- To turn off the Metal service as well, remove `vvideo_metal=1` from boot-args and reboot (§5.1). The bundle is then not loaded even if it remains, and the system behaves like 0.9.3 (NFR-018, confirmed 2026-12-05 with the bundle installed and removed, METAL-ANALYSIS MA-48).

### 10.5 When the bundle prevents login

If the bundle fails while trying to create a device in a process that is not allowed, the login screen may keep disappearing (MA-17, seen in WI-9.003).

1. **SSH** (the path to use first): connect from a host terminal, delete the bundle and reboot. sshd keeps working even if WindowServer breaks. To remove only the WindowServer enabling condition (`vvideo_metal_ws=1`), use `scripts/host/vv-recover-m7.sh <user>@<guest IP>` on the host instead of `metal-bundle.sh remove` (0.11.0, [METAL.en.md](METAL.en.md) §8.2).

   ```bash
   ssh -t <user>@<guest IP> 'cd ~/Projects/OSX-VirtioMETAL && sudo scripts/metal-bundle.sh remove && sudo reboot'
   ```

2. **Host copy** (works in any situation): right before a risky test, shut the VM down and copy the overlay on the host; if something goes wrong, overwrite the overlay with the copy while the VM is off. All changes after the copy are lost, so move result files to the host first.

   ```bash
   cd ~/OSX-KVM && cp --sparse=always macOS-venus.qcow2 macOS-venus.qcow2.pre-test
   ```

   ```bash
   cd ~/OSX-KVM && cp --sparse=always macOS-venus.qcow2.pre-test macOS-venus.qcow2
   ```

3. If that does not work either, discard the overlay and create it again from the original disk. The original VM has no bundle and is not affected.

- Test on 2026-12-05 (WI-14.001): 1 and 2 both succeeded (1: no bundle and 0 devices after the reboot; 2: a file created after the copy disappeared and the state before the copy remained).
- **Recovery is not used in this test environment** (user decision 2026-12-05 "exclude Recovery" (Recovery 제외)). Choosing Recovery at the OpenCore boot picker stopped at the Apple logo and progress bar. This is presumed to be because NdrvBlocker is injected into Recovery as well while VirtioVGA (auxiliary kernel collection) is not loaded, leaving no display driver (not confirmed).
- boot-args cannot be changed at the OpenCore boot picker. boot-args and SIP are rewritten into NVRAM from `config.plist` at every boot (NVRAM > Delete), and `Misc > Tools` is empty so OpenShell cannot be chosen either.
- On macOS, `sudo nvram boot-args=…` fails with `(iokit/common) not permitted` because of NVRAM protection (2026-12-06, SIP 0x203). When changing it over SSH, edit `config.plist` instead (`p10-overlay.sh args` above or §5.1).

## 11. Distribution bundle (WI-26.010)

```bash
packaging/make-dist.sh
```

- Result: `build/dist/OSX-VirtioMETAL-<version>/` and a `.zip` and `.zip.sha256` of the same name. The bundle holds the package (`VirtioVGA-<version>.pkg`), `VirtioMetal.bundle`, `metal-bundle.sh` (distribution mode), the install guides `README-INSTALL.md` and `.en.md` (`packaging/dist/`, with the version filled in), `LICENSE`, `THIRD-PARTY-NOTICES.txt` and a per-file `SHA256SUMS`.
- It runs a fresh release bundle build and package build (kernel build and unit tests included). `--no-build` uses the existing results.
- Checks: bundle signature; no Apple shader, bitcode or debug symbol files (`.metallib` `.air` `.bc` `.dSYM`); no user name, home path or host name of this machine in any file of the bundle or the expanded package. If any check fails it exits with 1 and makes no bundle.
- It is not attached to public releases (WI-26.009 decision "keep source only", REQUIREMENT v4.10). The bundle is built and tested only.
- Test on 2026-12-09: on a test VM copy, after removing the development install, the driver (package, `opencore-setup.sh`) and the Metal bundle (SIP 0x203, boot-args, `metal-bundle.sh install`) were installed from the bundle and guide alone with 0 failures in all regressions, and removing them as the guide says deleted the kext, bundle, support folders, settings pane, agent and package receipt. The copy was restored afterwards.
