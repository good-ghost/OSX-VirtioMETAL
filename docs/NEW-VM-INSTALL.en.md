# Installing on a New VM (pkg)

English | [한국어](NEW-VM-INSTALL.md)

Starting with VirtioVGA 0.9.0, installation is done with an installer package (`VirtioVGA-<version>.pkg`). This document describes a VM on which the driver is being installed for the first time. How to build from source or replace individual files by hand is in [INSTALL.en.md](INSTALL.en.md).

## 1. Requirements and conditions

| Item | Condition |
| ---- | ---- |
| Guest | Intel (x86_64) macOS 13.7.8 `22H730`, 14.8.9 `23J631`, 15.8.3 `24H241`, 15.8.4 `24H326`, 26.7.3 `25G342` or 26.7.4 `25G429` (per-build differences in [INSTALL.en.md](INSTALL.en.md#supported-macos-builds)) |
| Host | QEMU/KVM (OSX-KVM). The display device must be `-device virtio-vga` (or `virtio-vga-gl`) |
| Boot loader | OpenCore. Verified version: 1.0.6. `Disabled` is recommended for `Misc > Security > SecureBootModel` |
| Privileges | An administrator account (sudo) on the guest |
| Way to roll back | A disk snapshot made on the host (step 2 below) |

- If the display device is not in the `virtio-vga` family (for example `vmware-svga`, `VGA`), the driver does not attach. Change the host QEMU configuration first.
- The package is not signed. macOS may show an "unidentified developer" warning during installation.
- Multiple monitors (`max_outputs` 2 or more) are not supported. Even if the device reports several outputs, only the first output is used.

### 1.1 Example host VM configuration (OSX-KVM)

If you build the VM with [OSX-KVM](https://github.com/kholia/OSX-KVM), you can use the examples in the [OSX-KVM/](OSX-KVM/) folder. Both configurations were confirmed to boot normally with this driver on 2026-11-26.

| File | Used for | Contents |
| ---- | -------- | -------- |
| [mac.sh](OSX-KVM/mac.sh) | Running QEMU directly from the command line | `-device virtio-vga-gl`, `-display gtk,gl=on`, CPU model for Sequoia/Tahoe (`Skylake-Client-v4`), SSH port forwarding (host 2222 → guest 22) |
| [macOS-libvirt-Sequoia.xml](OSX-KVM/macOS-libvirt-Sequoia.xml) | libvirt (virt-manager) | The same configuration as `mac.sh`, converted to a libvirt domain. The screen is shown through SPICE GL (virtio, 3D acceleration on) |

**Command line (`mac.sh`)**

1. Copy `mac.sh` into your OSX-KVM repository folder. The script uses `OVMF_CODE_4M.fd`, `OVMF_VARS-1920x1080.fd` and `macOS.img` in the same folder (`REPO_PATH`, `OVMF_DIR`).
2. Adjust the memory (`ALLOCATED_RAM`, default 32768 MiB) and the CPU counts (`CPU_CORES`, `CPU_THREADS`) for your host.
3. Run this once on the host (repeat after every host reboot):

   ```bash
   echo 1 | sudo tee /sys/module/kvm/parameters/ignore_msrs
   ```

4. Start the VM:

   ```bash
   ./mac.sh
   ```

- `-gdb tcp:127.0.0.1:1234` is for kernel debugging ([DEBUGGING.en.md](DEBUGGING.en.md)). You can remove it if you do not need it.
- Because of `-monitor stdio`, the terminal you start it from becomes the QEMU monitor.

**virt-manager (`macOS-libvirt-Sequoia.xml`)**

1. Replace the three `$HOME/OSX-KVM/...` paths in the XML (`loader`, `nvram`, and the disk `source`) with real absolute paths. libvirt does not expand environment variables such as `$HOME`.
2. The `<filesystem>` block is an example that shares a host folder (example `/home/<user>/Temp`) with the guest through virtiofs. Remove the block if you do not need it, or change `source dir` to your own folder. To attach several folders, add each one with the `<address>` `slot` increased by 1. `<uuid>` and `<mac address>` are values of the example VM, so remove or change them (libvirt generates new ones when they are removed).
3. Check that `<gl rendernode="/dev/dri/renderD128"/>` matches your host GPU render node (`ls /dev/dri`).
4. To use 3D and Metal (Venus), first make the host setting (`qemu.conf`) in §1.2. The XML-side settings are already in the example.
5. Register the domain:

   ```bash
   virsh -c qemu:///system define macOS-libvirt-Sequoia.xml
   ```

6. Open the `macOS` VM in virt-manager (or virt-viewer).

- The video, USB (xhci) and network (virtio-net) devices sit directly on the root bus (`pcie.0`). Behind a `pcie-root-port` they caused, respectively, a "Display output is not active." screen, a non-working keyboard and mouse, and no Ethernet connection (see the XML comments).
- The network attaches to the libvirt `default` network (NAT). Connect to guest SSH by the guest IP (`virsh -c qemu:///system domifaddr macOS`). If you need host 2222 → guest 22 port forwarding as in `mac.sh`, use `<interface type="user">` with the `passt` backend (in libvirt, port forwarding on a user network works only with `passt`).

### 1.2 Using 3D and Metal (Venus) with libvirt

Guest Vulkan (`vvideo_3d`) and the Metal bundle work only when `blob`, `venus` and `hostmem` are enabled on the host `virtio-vga-gl`. When running under libvirt, the XML alone is not enough; host settings are also needed. The example [macOS-libvirt-Sequoia.xml](OSX-KVM/macOS-libvirt-Sequoia.xml) contains items 2 to 6 below.

1. **Host `qemu.conf`**: add the following line to `/etc/libvirt/qemu.conf` and restart the libvirt daemon. This setting applies to every libvirt QEMU VM on that host.

   ```ini
   seccomp_sandbox = 0
   ```

   ```bash
   sudo systemctl restart libvirtd
   ```

   On distributions that use the modular daemons, restart `virtqemud`.

   ```bash
   sudo systemctl restart virtqemud
   ```

2. **AppArmor label**: place it after `</devices>` and before `<qemu:commandline>` and `<qemu:override>`. If an apparmor `seclabel` already exists, replace it with this one. AppArmor confinement is turned off for this VM.

   ```xml
   <seclabel type='none' model='apparmor'/>
   ```

3. **Shared memory** (under `<domain>`). The virtiofs shared folder in `<filesystem>` also uses this setting.

   ```xml
     <memoryBacking>
       <source type="memfd"/>
       <access mode="shared"/>
     </memoryBacking>
   ```

4. **Display and video device** (inside `<devices>`). The display is SPICE GL (local only), viewed with virt-manager or virt-viewer. Match `rendernode` to the host GPU render node (`ls /dev/dri`), and put the video device on the root bus (`pcie.0`) at slot 1 (§1.1).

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

5. **Leave out `isa-applesmc`** (inside `<qemu:commandline>`). Used together with VirtualSMC, shutdown and restart sometimes hang (METAL-ANALYSIS MA-146). The example has it commented out.

   ```xml
       <!--qemu:arg value="-device"/>
       <qemu:arg value="isa-applesmc,osk=…"/-->
   ```

6. **`virtio-vga-gl` properties** (`<qemu:override>`, at the end). libvirt's `<video>` has no such properties, so they are added through an override. `alias="video0"` is the libvirt name of the `<video>` device above. This replaces the `<qemu:commandline>` `-set device.video0.…` method of the earlier example.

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

   `hostmem` is in bytes; 536870912 is 512 MiB. The test environment in the README uses 256 MiB (`hostmem=256M`).

After these settings, register the domain again with `virsh -c qemu:///system define` and start the VM. Guest boot-args and how to check are in [INSTALL.en.md](INSTALL.en.md) §5.1 (`vvideo_3d`) and [METAL.en.md](METAL.en.md) §2.

## 2. Create a disk snapshot on the host

The driver runs in the kernel. If something goes wrong the system may not boot, so create a snapshot first **with the VM shut down**. Running `qemu-img snapshot` on a qcow2 while the VM is running can corrupt the image.

```bash
qemu-img snapshot -c before-virtiovga <guest disk image>.qcow2
```

If OpenCore is in a separate image (for example `OpenCore.qcow2`), create a snapshot of that image as well. If the disk is not qcow2, make a copy of the image file.

## 3. Download the package

Download `VirtioVGA-0.9.4.pkg` and `VirtioVGA-0.9.4.pkg.sha256` from Releases of the GitHub repository [good-ghost/OSX-VirtioVGA](https://github.com/good-ghost/OSX-VirtioVGA). Verify the downloaded file.

```bash
shasum -a 256 -c VirtioVGA-0.9.4.pkg.sha256
```

It must print `OK`. Both files must be in the same folder.

## 4. Install the package

Installing from the terminal is recommended (it does not go through the signing warning).

```bash
sudo installer -pkg VirtioVGA-0.9.4.pkg -target /
```

To install from Finder, right-click the file and choose **Open**. The package installs the following.

| Location | Contents |
| ---- | ---- |
| `/Library/Extensions/VirtioVGA.kext` | Main driver. After installation it is registered in the auxiliary kernel collection with `kmutil load -z -p` |
| `/Library/Application Support/VirtioVGA/` | Helper kext (`VirtioVGANdrvBlocker.kext`), `opencore-setup.sh`, `uninstall.sh`, `vvstat`, the window-size switching agent app `VirtioVGA Dynamic Resize.app`, license |
| `/Library/LaunchAgents/local.virtiovga.vvresize.plist` | Automatic window-size switching agent (starts at login, shown as "VirtioVGA Dynamic Resize" in Login Items) |
| `/Library/PreferencePanes/VirtioVGA.prefPane` | Settings pane (**VirtioVGA** at the bottom of System Settings) |

The package built from this repository (`packaging/build-pkg.sh`) also contains `metal-ws.sh`, `metal-apps.sh`, `display-modes.sh` and the third-party notices.

Even if the message "The install requires restarting now" appears, **do not reboot yet.** The OpenCore setup in the next step must be done first.

## 5. OpenCore setup (first time only)

```bash
sudo "/Library/Application Support/VirtioVGA/opencore-setup.sh"
```

The script does the following.

1. Finds and mounts the EFI partition that contains `EFI/OC/config.plist`, shows the path it found, and asks whether to continue. If it cannot find it, specify the device, for example `--efi disk0s1`.
2. Backs up `config.plist` to `config.plist.bak-<time>-virtiovga`.
3. Copies the helper kext `VirtioVGANdrvBlocker.kext` to `EFI/OC/Kexts` and adds an entry to `Kernel > Add`. This kext keeps the existing display driver (IONDRV) from attaching to the virtio GPU early in boot.
4. Sets `csr-active-config` to `0x201` (`01020000`, only Kext Signing disabled). This is needed to load the unsigned main driver from the auxiliary kernel collection. The script in the VirtioVGA 0.9.4 package always sets 0x201. The script in the package built from this repository leaves it as is if it is already 0x203 (a test VM using the Metal bundle). On test VMs that will use the Metal bundle, install the package built from this repository.

If SIP was blocking unsigned kexts when the package was installed, driver registration is left pending. The script then says "(1/2)"; reboot, run the script once more and reboot again.

To see only what would change, run it with `--dry-run`. When it finishes, the last line of the output shows the command to revert. Write down the backup file name.

## 6. Reboot and verify

```bash
sudo shutdown -r now
```

After booting, check the status.

```bash
"/Library/Application Support/VirtioVGA/vvstat"
```

- If the exit code is 0 and `init driver-ok` and `framebuffer: attached` are shown, everything is working.
- In `system_profiler SPDisplaysDataType` the GPU name shows as **Virtio GPU** and VRAM as **128 MB**.
- You can choose a resolution in System Settings > Displays (1024×768 to 2560×1600, including HiDPI).
- `csrutil status` must be Custom Configuration (Kext Signing: disabled).

## 7. Usage and settings

- **Automatic window-size switching**: when you resize the QEMU window on the host, the guest resolution follows. To turn it off, add the boot-arg `vvideo_autoresize=0` ([INSTALL.en.md §5.1](INSTALL.en.md)).
- **Settings**: the list of boot-args and the kext defaults are in [INSTALL.en.md §5](INSTALL.en.md).
- **Known limitations**: there is no Metal (GPU acceleration) and no transparency effects. Other limitations are in [INSTALL.en.md §8](INSTALL.en.md).

## 8. When the system does not boot or the screen looks wrong

Try the lightest method first.

1. **Disable only the driver**: add `-vvideooff` to boot-args from the OpenCore boot picker or the Recovery terminal; the driver then does not attach to the device and the system boots with the existing screen. How to do this is in [INSTALL.en.md §7](INSTALL.en.md).
2. **Revert config.plist**: in the Recovery terminal, copy the backup file from step 5 to `config.plist`.

   ```bash
   diskutil mount disk0s1
   ```

   ```bash
   cp /Volumes/EFI/EFI/OC/config.plist.bak-<time>-virtiovga /Volumes/EFI/EFI/OC/config.plist
   ```

3. **Restore the snapshot**: shut down the VM on the host and revert to the snapshot from step 2.

   ```bash
   qemu-img snapshot -a before-virtiovga <guest disk image>.qcow2
   ```

When reporting a problem, please send the `vvstat --log 40` output together with the panic reports in `/Library/Logs/DiagnosticReports` ([DEBUGGING.en.md](DEBUGGING.en.md)).

## 9. Removal

```bash
sudo "/Library/Application Support/VirtioVGA/uninstall.sh"
```

In order, it disables the helper kext in OpenCore (`Enabled false` after a backup), deletes the agent and the main driver, and then rebuilds the auxiliary kernel collection. Reboot when it finishes. If only the helper kext remains and the main driver is gone, the existing display driver is also blocked and no screen appears, so do not delete things by hand; use this script. This procedure was run on 13, 14, 15 and 26, and each booted normally afterwards (WI-30.011).

The following stays after removal. Leaving it did not affect booting.

| What stays | Description |
| ---------- | ----------- |
| `OC/Kexts/VirtioVGANdrvBlocker.kext` on the EFI and its entry in `config.plist` | It is `Enabled false`, so it is not loaded. Installing again turns the entry on |
| `config.plist` backups on the EFI | Copies made each time the settings were changed |
| `vvideo_3d=1 vvideo_metal=1` in boot-args | If you added them to use the Metal device. Nothing reads them without the driver |
| `/Library/GPUBundles/VirtioMetal.bundle`, `/Library/Application Support/VirtioMetal` | If you installed the Metal bundle separately. See [METAL.en.md](METAL.en.md) for how to remove it |

On 14, running `pkgutil` right after the first boot following removal sometimes makes the macOS kernel panic and restart. It is normal after that restart ([INSTALL.en.md §8](INSTALL.en.md)).

## 10. Upgrading from versions before 0.9.0

The names changed in 0.9.0 (`VirtioVideo.kext` → `VirtioVGA.kext`, `VirtioVideoNdrvBlocker.kext` → `VirtioVGANdrvBlocker.kext`, bundle id `local.virtiovideo.*` → `local.virtiovga.*`). Install in the same order as for a new VM (steps 4 to 6).

- The package deletes the old `/Library/Extensions/VirtioVideo.kext` and the old agent (`local.virtiovideo.vvresize`).
- `opencore-setup.sh` deletes the old `VirtioVideo*` entries in `Kernel > Add` and the old kext folders on the EFI, and adds the new entries.
- If you installed a per-user agent with `scripts/vvresize-agent.sh install` during development, the package deletes that too and replaces it with the global agent.

This procedure was verified on 2026-11-25 on a VM that was running 0.0.51.
