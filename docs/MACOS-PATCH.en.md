# Attaching a virtiofs shared folder to a macOS guest

English | [한국어](MACOS-PATCH.md)

This document explains how to share a host folder with a macOS guest through virtiofs on a Linux host running QEMU/libvirt (virt-manager), and records the problems found and their causes while setting it up on 2026-11-26. The `<filesystem>` block in the example domain XML [OSX-KVM/macOS-libvirt-Sequoia.xml](OSX-KVM/macOS-libvirt-Sequoia.xml) reflects the conclusions of this document.

Section 7 records how the ROM value in the OpenCore `config.plist` was matched to the VM's new MAC address (2026-11-27).

## 1. Summary

- A macOS 15 guest already ships a virtiofs driver (`AppleVirtIOFS` in `AppleVirtIO.kext`) and a mount tool (`mount_virtiofs`). No extra driver is needed.
- When libvirt places the virtiofs device at its default location (behind a PCIe root port, `bus='0x01'`), macOS does not see the device and `mount_virtiofs` reports `fs_tag ... not found`.
- Moving the device to **a free slot on the root bus (`bus='0x00'`)** makes it visible, and mounting works.
- The share does not support extended attributes (xattr), so use `cp -X` when copying in the guest.

## 2. Environment checked

| Item | Value |
| ---- | ----- |
| Guest | macOS 15.8.3 `24H241`, model `iMac19,1`, CPU `Skylake` (OSX-KVM, OpenCore) |
| Machine type | `pc-q35-10.0` (QEMU 10.0) |
| Host virtiofsd | `/usr/libexec/virtiofsd` (Rust implementation) |
| Guest memory backend | `memory-backend-memfd`, `share=true` |
| Shared folder | host `/home/<user>/Temp` → tag `Temp` |

## 3. How it works

### 3.1 Guest driver

The matching rules in `/System/Library/Extensions/AppleVirtIO.kext/Contents/Info.plist` are:

| Class | Provider | Match value |
| ----- | -------- | ----------- |
| `AppleVirtIOPCITransport` | `IOPCIDevice` | `IOPCIPrimaryMatch` = `0x00001af4&0x0000FFFF` (any PCI device with vendor `1af4`) |
| `AppleVirtIOFS` | `AppleVirtIOTransport` | `IOVirtIOPrimaryMatch` = `0x001a1af4` (virtio device type 26, virtio-fs) |

QEMU's `vhost-user-fs-pci` appears as PCI ID `1af4:105a` (modern virtio, type 26), so it matches both rules. As soon as the device shows up on the guest PCI bus, the macOS driver attaches to it.

The mount tool is `/System/Library/Filesystems/virtiofs.fs/Contents/Resources/mount_virtiofs`, and `/sbin/mount_virtiofs` is a link to it.

### 3.2 Host components

- `virtiofsd`: the daemon that exports a host folder over the vhost-user protocol. libvirt starts one per `<filesystem>` device.
- `vhost-user-fs-pci`: the PCI device QEMU presents to the guest. Its `tag` is the name used when mounting in the guest.
- Shared memory: vhost-user devices need virtiofsd to access guest memory directly, so guest memory must be shared memory (`memfd`, `share=on`).

## 4. Host setup

### 4.1 Install virtiofsd

```bash
sudo apt install virtiofsd
```

On Fedora use `dnf install virtiofsd`, on Arch `pacman -S virtiofsd`. Note the installed path (`/usr/libexec/virtiofsd` or `/usr/lib/qemu/virtiofsd`).

### 4.2 Shared memory

Put this directly under `<domain>` in the domain XML. In virt-manager it is "Memory → Enable shared memory".

```xml
<memoryBacking>
  <source type='memfd'/>
  <access mode='shared'/>
</memoryBacking>
```

### 4.3 Filesystem device

Put this inside `<devices>`. **The `<address>` line is the key part.**

```xml
<filesystem type='mount' accessmode='passthrough'>
  <driver type='virtiofs'/>
  <binary path='/usr/libexec/virtiofsd'/>
  <source dir='/home/<user>/Temp'/>
  <target dir='Temp'/>
  <address type='pci' domain='0x0000' bus='0x00' slot='0x05' function='0x0'/>
</filesystem>
```

- `<target dir>`: the tag used in the guest. It is case-sensitive.
- `<address>`: a free slot on the root bus (`bus='0x00'`). If you leave this line out, or add the device only through virt-manager's "Add Hardware → Filesystem", libvirt places it at `bus='0x01'` (behind a PCIe root port), and macOS does not see it (section 6.2).
- On the VM checked, the slots in use on the root bus were 0x01 (GPU), 0x02 (eight PCIe root ports), 0x03 (xHCI), 0x04 (network), 0x1b (audio) and 0x1f (LPC, SATA, SMBus), so 0x05 was used. For another VM, find free slots with `virsh dumpxml <domain> | grep "bus='0x00'"`.

### 4.4 Sharing several folders

Add one `<filesystem>` block per folder, each with a different `<source dir>`, `<target dir>` and `slot`. Use free slots between 0x06 and 0x1a in order.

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

Each device gets its own virtiofsd process.

### 4.5 Applying the change

XML changes take effect only when a new QEMU process starts. **Rebooting from inside the guest does not apply them.**

```bash
virsh shutdown macOS
```

```bash
virsh list --all
```

Once the VM is `shut off`, edit it, check the saved persistent configuration, then start it.

```bash
virsh edit macOS
```

```bash
virsh dumpxml --inactive macOS | grep -A8 '<filesystem'
```

```bash
virsh start macOS
```

### 4.6 Checking on the host

```bash
ps -ef | grep qemu | tr ' ' '\n' | grep -iE 'vhost-user-fs|memory-backend'
```

When it is correct you see these two lines:

```text
{"qom-type":"memory-backend-memfd","id":"pc.ram","share":true,...}
{"driver":"vhost-user-fs-pci","id":"fs0","chardev":"chr-vu-fs0","tag":"Temp","bus":"pcie.0","addr":"0x5"}
```

If it says `"bus":"pci.1"`, the address change has not been applied (section 6.3).

```bash
ps -ef | grep virtiofsd | grep -v grep
```

A `/usr/libexec/virtiofsd --fd=.. --shared-dir /home/<user>/Temp` process must be running.

## 5. Mounting in the guest

### 5.1 Checking the device

```bash
ioreg -lw0 -p IODeviceTree | grep -c '"device-id" = <5a100000>'
```

A result of 1 or more means the virtio-fs device is on the guest PCI bus. ioreg shows IDs as little-endian bytes, so search for `<5a100000>`, not `105a`.

### 5.2 Mounting

```bash
mkdir -p ~/Temp && mount_virtiofs Temp ~/Temp
```

For several shares, run it once per tag. Choose mount point names that do not collide with existing folders (such as `~/Downloads`).

```bash
mkdir -p ~/Projects ~/Downloads-host && mount_virtiofs Projects ~/Projects && mount_virtiofs Downloads ~/Downloads-host
```

Check mounts with `mount | grep virtiofs`. Files in the share show the host UID/GID (for example `1000`) as owner.

## 6. Troubleshooting record

### 6.1 `mount_virtiofs: fs_tag Temp not found`

This means the guest has no virtio-fs device with the tag `Temp`. Check in this order:

1. Whether the host QEMU command line has `vhost-user-fs-pci,...,tag=Temp` (section 4.6)
2. Whether the guest PCI bus has a `1af4:105a` device (section 5.1)
3. Whether `AppleVirtIOPCITransport` and `AppleVirtIOFS` attached to the device

```bash
ioreg -w0 | grep -E 'AppleVirtIOPCITransport|AppleVirtIOFS'
```

On 2026-11-26, step 1 was fine and the chain broke at step 2.

### 6.2 Cause: the device was behind a PCIe root port

On the host command line the device was `"bus":"pci.1","addr":"0x0"`. `pci.1` is a PCIe root port created by libvirt.

The guest PCI device list looked like this:

```bash
ioreg -w0 -p IODeviceTree -r -c IOPCIDevice -l | grep -E '"pcidebug"|"compatible"' | paste - -
```

- Eight QEMU PCIe root ports (`1b36:000c`) were at `00:02.0`–`00:02.7`, but **no IOPCIDevice existed under any of them**. The `S00@0` under each port is only an ACPI placeholder node (`IORegistryEntry`).
- The working virtio devices (GPU `00:01.0`, network `00:04.0`) and xHCI (`00:03.0`) were all attached directly to the root bus.

After moving the device to `bus='0x00' slot='0x05'`, the guest recognized it and `mount_virtiofs` succeeded.

Why macOS does not enumerate devices behind the QEMU root ports on this VM was not determined. What was confirmed is that no device behind a root port was recognized on this VM. It is therefore safer to place not only virtiofs but any added PCI device on the root bus.

### 6.3 The address was changed but not applied

`virsh dumpxml macOS` still showed `bus='0x01'`, and the QEMU command line still had `pci.1`. The cause is one of these:

- The XML was edited while the VM was running, so the change went into the persistent configuration rather than the live one. `virsh dumpxml` shows the live configuration, so check with `--inactive`.
- Only a reboot from inside the guest was done, so the QEMU process stayed the same.
- The edit was not saved, or libvirt reassigned the address.

Shut the VM down completely (`virsh shutdown`, confirm `shut off`), edit with `virsh edit`, confirm with `--inactive`, then start it (section 4.5).

### 6.4 `cp: could not copy extended attributes ... Function not implemented`

```text
cp: ./Temp/mac.sh: could not copy extended attributes to .../mac.sh: Function not implemented
```

- The file contents are copied correctly. Comparing the source and the copy with `cmp` showed they are identical.
- Running `xattr -l <file>` on the share also gives `[Errno 78] Function not implemented`, because virtiofsd has xattr support turned off (the Rust virtiofsd default).
- macOS `cp` tries to copy xattrs by default, so it reports the error.

**Recommended: exclude xattrs when copying.**

```bash
cp -X ./Temp/mac.sh ~/Projects/Virtio-Video/docs/
```

Use `cp -RX` for folders. With `rsync`, leave out the `-X` and `-E` options.

**Alternative: turn on xattr in virtiofsd (not tested).**

```xml
<binary path='/usr/libexec/virtiofsd' xattr='on'/>
```

macOS writes xattrs with names such as `com.apple.quarantine` and `com.apple.provenance`. Linux filesystems accept only names with a `user.`, `trusted.`, `security.` or `system.` prefix, so writes are still likely to fail with this alone. Names need to be remapped with virtiofsd's `--xattrmap`, and how to pass that option from libvirt XML was not confirmed. If needed, try pointing `<binary path>` at a wrapper script around virtiofsd.

## 7. Changing the MAC address and matching the OpenCore ROM

This records how the OpenCore `config.plist` `ROM` value was changed to the new MAC address after the VM's MAC address was changed on 2026-11-27. The change was confirmed after a reboot on 2026-12-03. The MAC addresses and ROM values below are example values that show the format, not the real ones (ROM is used by Apple services to identify the machine, so real values are not written down).

### 7.1 Why match them

OpenCore passes `PlatformInfo > Generic > ROM` to macOS as the NVRAM variable `4D1EDE05-38C7-4A6A-9CC6-4BCCA8B38C14:ROM`. On a real Mac this value equals the MAC address of the built-in network card (en0). Apple services such as iMessage and FaceTime identify the machine by this value and the serial number, so the common recommendation for OSX-KVM is to keep it equal to the en0 MAC address. No actual problem caused by the mismatch was confirmed on this VM.

### 7.2 Values before and after

| Item | Before | After |
| ---- | ------ | ----- |
| en0 MAC address (guest `ifconfig en0`) | (not recorded) | `00:16:cb:00:00:01` |
| `config.plist` ROM (hex) | `90c1c6000002` | `0016cb000001` |
| `config.plist` ROM (plist `<data>`, base64) | `kMHGAAAC` | `ABbLAAAB` |
| NVRAM ROM (`nvram` output) | `%90%c1%c6%00%00%02` | `%00%16%cb%00%00%01` |

In the NVRAM output, `X` is byte `0x58` shown as an ASCII character. The previous en0 MAC address was not recorded because checking started after the MAC had been changed.

- OpenCore version: `REL-106-2025-11-03`
- The `<mac address>` in the example domain XML [OSX-KVM/macOS-libvirt-Sequoia.xml](OSX-KVM/macOS-libvirt-Sequoia.xml) is `52:54:00:00:00:01`, which differs from this VM's actual MAC. A new VM created from the example XML needs its ROM changed to match that MAC address. The example XML was not changed in this work.

### 7.3 Location of config.plist

On this VM, OpenCore lives on the EFI partition of the system disk, not on a separate disk image.

| Item | Value |
| ---- | ----- |
| Partition | `disk0s1` (EFI, FAT32, 209.7 MB) |
| Mount point | `/Volumes/EFI` |
| Config file | `/Volumes/EFI/EFI/OC/config.plist` |
| Key changed | `PlatformInfo > Generic > ROM` |

The EFI partition is not mounted normally, and mounting it requires administrator rights. Running `diskutil mount disk0s1` without them prints `Volume on disk0s1 failed to mount`.

### 7.4 Procedure

1. Check the new MAC address in the guest.

   ```bash
   ifconfig en0 | grep ether
   ```

2. Convert the MAC address to base64, because plist `<data>` values are stored in base64.

   ```bash
   printf '\x00\x16\xcb\x00\x00\x01' | base64
   ```

   The output is `ABbLAAAB`.

3. Mount the EFI partition. It asks for a password.

   ```bash
   sudo diskutil mount disk0s1
   ```

4. Check the current ROM value.

   ```bash
   plutil -extract PlatformInfo.Generic.ROM raw /Volumes/EFI/EFI/OC/config.plist
   ```

5. Back up the file and change the value. This time the backup was `config.plist.bak-20261127-rom-mac`.

   ```bash
   cd /Volumes/EFI/EFI/OC && cp config.plist config.plist.bak-20261127-rom-mac
   ```

   ```bash
   sed -i '' 's#kMHGAAAC#ABbLAAAB#' /Volumes/EFI/EFI/OC/config.plist
   ```

   Before running `sed`, `grep -c kMHGAAAC config.plist` confirmed that the string occurs only once in the file. If it occurs more than once, other values would change too, so use `PlistBuddy` instead.

   ```bash
   /usr/libexec/PlistBuddy -c "Set :PlatformInfo:Generic:ROM 0016cb000001" /Volumes/EFI/EFI/OC/config.plist
   ```

   Whether `PlistBuddy`'s `Set` stores a hex string as `<data>` was not checked this time. If you use it, verify the result with the checks in step 6.

6. Check the format and the changed value.

   ```bash
   plutil -lint /Volumes/EFI/EFI/OC/config.plist
   ```

   ```bash
   diff <(plutil -p /Volumes/EFI/EFI/OC/config.plist.bak-20261127-rom-mac) <(plutil -p /Volumes/EFI/EFI/OC/config.plist)
   ```

   This time the result was `config.plist: OK`, and the only difference was the ROM line (`0x90c1c6000002` → `0x0016cb000001`).

7. Unmount and reboot.

   ```bash
   diskutil unmount disk0s1
   ```

### 7.5 Checking after reboot

```bash
nvram 4D1EDE05-38C7-4A6A-9CC6-4BCCA8B38C14:ROM
```

After the reboot on 2026-12-03 the result was `%00%16%cb%00%00%01`, matching the en0 MAC address. Reset NVRAM was not run.

If the value did not change, check the following.

- Run Reset NVRAM from the OpenCore boot picker. The old value may remain in NVRAM.
- Make sure the edited `config.plist` is the one actually used to boot. On a VM that boots OpenCore from a separate disk image (for example `OpenCore.qcow2`), edit the file inside that image.

## 8. Not confirmed

| Item | Status |
| ---- | ------ |
| Why macOS does not enumerate devices behind QEMU PCIe root ports | Cause unknown. Worked around by placing devices on the root bus |
| Behavior of `xattr='on'` combined with `--xattrmap` | Not tested |
| Automatic mount at boot (LaunchDaemon) | Not created |
| Performance (throughput, latency), copying large or many files | Not measured |
| macOS versions other than 15 (14 and earlier, 26) | Not checked |
| en0 MAC address before the change | Not recorded |
| Actual problems on this VM when ROM and MAC differ (iMessage, etc.) | Not checked |
| Changing the ROM `<data>` value with `PlistBuddy Set` | Not tested (changed with `sed`) |

## 9. References

- [libvirt — Sharing files with Virtiofs](https://libvirt.org/kbase/virtiofs)
- [Apple — VZVirtioFileSystemDeviceConfiguration](https://developer.apple.com/documentation/virtualization/vzvirtiofilesystemdeviceconfiguration) (using `mount_virtiofs` in macOS guests)
- [Apple Developer Forums — mount virtiofs on virtual macOS](https://developer.apple.com/forums/thread/707773)
