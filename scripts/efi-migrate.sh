#!/bin/bash
# 시험 VM 준비(WI-27.009, docs/DEBUGGING.md §4): OpenCore 디스크의 EFI 폴더를 지금 부팅한 macOS 디스크의 EFI 파티션으로 복사한다.
# 복사 뒤 QEMU 스크립트에서 OpenCore 디스크를 빼고 macOS 디스크만으로 부팅한다(개발 VM과 같은 구성).
#   sudo ./efi-migrate.sh <OpenCore EFI 장치> <macOS 디스크 EFI 장치>     예: sudo ./efi-migrate.sh disk0s1 disk1s1
# 대상 EFI에 EFI 폴더가 있으면 /Users/Shared/efi-backup-<시각>.tar 로 보관한다. config.plist는 바꾸지 않는다.
set -euo pipefail

readonly SRC_MNT="/tmp/vv-efi-src"
readonly DST_MNT="/tmp/vv-efi-dst"

die() { echo "중단: $*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "sudo로 실행해야 합니다"
src_dev="${1:?OpenCore EFI 장치(예: disk0s1)}"
dst_dev="${2:?macOS 디스크 EFI 장치(예: disk1s1)}"
[ "$src_dev" != "$dst_dev" ] || die "원본과 대상이 같습니다"

# 대상은 지금 부팅한 APFS 컨테이너가 있는 물리 디스크의 EFI여야 한다.
store="$(diskutil info / | awk -F': *' '/APFS Physical Store/ {print $2}' | head -1)"
[ -n "$store" ] || die "부팅 볼륨의 APFS 물리 저장소를 찾지 못했습니다"
boot_whole="${store%s*}"
[ "${dst_dev%s*}" = "$boot_whole" ] || die "$dst_dev 는 부팅 디스크($boot_whole)의 파티션이 아닙니다"
[ "${src_dev%s*}" != "$boot_whole" ] || die "$src_dev 가 부팅 디스크에 있습니다(OpenCore 디스크가 아님)"
for dev in "$src_dev" "$dst_dev"; do
    diskutil info "$dev" | grep -qE "Partition Type: +EFI" || die "$dev 는 EFI 파티션이 아닙니다"
done

mkdir -p "$SRC_MNT" "$DST_MNT"
diskutil unmount "$src_dev" >/dev/null 2>&1 || true
diskutil unmount "$dst_dev" >/dev/null 2>&1 || true
diskutil mount -mountPoint "$SRC_MNT" "$src_dev" >/dev/null
diskutil mount -mountPoint "$DST_MNT" "$dst_dev" >/dev/null
trap 'diskutil unmount "$SRC_MNT" >/dev/null 2>&1 || true; diskutil unmount "$DST_MNT" >/dev/null 2>&1 || true' EXIT

[ -f "$SRC_MNT/EFI/OC/config.plist" ] || die "$src_dev 에 EFI/OC/config.plist가 없습니다"
[ -f "$SRC_MNT/EFI/BOOT/BOOTx64.efi" ] || die "$src_dev 에 EFI/BOOT/BOOTx64.efi가 없습니다"

echo "대상($dst_dev)의 기존 내용:"
ls -la "$DST_MNT"
# macOS가 만드는 .Spotlight-V100·.Trashes는 건드리지 않는다(TCC로 읽을 수 없고 부팅과 무관). 기존 EFI 폴더만 보관한다.
if [ -d "$DST_MNT/EFI" ]; then
    backup="/Users/Shared/efi-backup-$(date +%Y%m%d-%H%M%S).tar"
    tar -C "$DST_MNT" -cf "$backup" EFI
    echo "백업: $backup"
else
    echo "대상에 EFI 폴더가 없어 백업할 것이 없습니다"
fi

ditto --norsrc --noextattr "$SRC_MNT/EFI" "$DST_MNT/EFI"
dot_clean -m "$DST_MNT" 2>/dev/null || true
plutil -lint "$DST_MNT/EFI/OC/config.plist"
diff -rq "$SRC_MNT/EFI" "$DST_MNT/EFI" && echo "복사 확인: 원본과 같음"
echo "완료. VM을 끈 뒤 QEMU 스크립트에서 OpenCore 디스크를 빼고 다시 부팅합니다."
