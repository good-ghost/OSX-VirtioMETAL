#!/bin/bash
# P10(커널 Metal 지원) overlay 실기 시험 설정. 사용자가 overlay에서 sudo로 실행한다. 원본 VM에서는 멈춘다.
#   sudo tests/metal/p10-overlay.sh install          build/VirtioVGA.kext 설치(kmutil load -z, Code 28은 정상)
#   sudo tests/metal/p10-overlay.sh args "<boot-args>" OpenCore config.plist의 boot-args 변경(백업 .p10.bak)
#   sudo tests/metal/p10-overlay.sh sip 0x203|0x201   csr-active-config 변경(백업 .p10.bak). Metal 번들 시험은 0x203(Q-18)
# P10은 Metal 번들을 설치하지 않아 SIP 0x201을 썼다(PHASE-PLAN-10 §3). 번들을 설치하는 시험(P11~)은 sip 0x203을 쓴다.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# overlay(Venus 켬)와 원본 VM을 구별하는 장치 feature 값 (VirtioVGA DEVELOP_PROCESS §3.2)
readonly OVERLAY_FEATURES="1104611901467"
# 드라이버를 끈 부팅(-vvideooff)에는 VVDeviceFeatures가 없어, PCI BAR4 크기로 대신 판단한다(WI-27.005, REQ-126).
# 시험용 VM은 hostmem=256M이라 BAR4가 256 MiB 공유 메모리이고, 원본 VM(hostmem 없음)의 BAR4는 4 KiB MSI-X다
# (QEMU 10.0.13 `info pci`로 두 장치 구성을 비교해 확인, METAL-ANALYSIS MA-107).
readonly OVERLAY_HOSTMEM_MIN_BYTES=$((64 * 1024 * 1024))
readonly EFI_DISK="disk0s1"
readonly OC_CONFIG="/Volumes/EFI/EFI/OC/config.plist"
readonly NVRAM_GUID="7C436110-AB2A-4BBB-A880-FE41995C9F82"
readonly KEXT_SRC="$ROOT/build/VirtioVGA.kext"
readonly KEXT_DST="/Library/Extensions/VirtioVGA.kext"
# csr-active-config 값(리틀 엔디언 4바이트의 base64). PlistBuddy로 data를 넣으면 ASCII 문자열이 되므로 plutil을 쓴다
# (packaging/opencore-setup.sh와 같은 방식). 0x201 = 01020000, 0x203 = 03020000(파일 시스템 보호까지 해제).
readonly CSR_0X201_BASE64="AQIAAA=="
readonly CSR_0X203_BASE64="AwIAAA=="

die() { echo "중단: $*" >&2; exit 1; }

# virtio-gpu PCI 장치(1af4:1050)의 BAR4 크기(바이트). 장치나 BAR4가 없으면 0.
# IORegistry의 "reg"는 BAR마다 20바이트(phys.hi, phys.mid, phys.lo, size.hi, size.lo, 각각 리틀 엔디언 4바이트)이고,
# phys.hi의 첫 바이트가 구성 공간 오프셋(BAR4 = 0x20)이다.
hostmem_bar_bytes() {
    local reg entry i hi lo
    reg="$(ioreg -rw0 -d1 -c IOPCIDevice -l | awk '
        /^\+-o /{ if (gpu && reg != "") print reg; gpu = 0; reg = "" }
        /"compatible" = .*pci1af4,1050/{ gpu = 1 }
        /"reg" = </{ match($0, /<[0-9a-f]+>/); reg = substr($0, RSTART + 1, RLENGTH - 2) }
        END{ if (gpu && reg != "") print reg }' | head -1)"
    for ((i = 0; i + 40 <= ${#reg}; i += 40)); do
        entry="${reg:i:40}"
        [ "${entry:0:2}" = "20" ] || continue
        hi="${entry:30:2}${entry:28:2}${entry:26:2}${entry:24:2}"
        lo="${entry:38:2}${entry:36:2}${entry:34:2}${entry:32:2}"
        echo $(((16#$hi << 32) | 16#$lo))
        return
    done
    echo 0
}

# 시험용 VM(overlay)이 아니면 이유를 출력하고 1을 돌려준다. 드라이버가 붙어 있으면 장치 feature 값으로, 아니면 BAR4 크기로 판단한다.
check_overlay() {
    local features hostmem
    features="$(ioreg -rw0 -c VirtioGpuDevice -l | sed -nE 's/.*"VVDeviceFeatures" = ([0-9]+).*/\1/p' | head -1)"
    if [ -n "$features" ]; then
        [ "$features" = "$OVERLAY_FEATURES" ] && return 0
        echo "VVDeviceFeatures=$features"
        return 1
    fi
    hostmem="$(hostmem_bar_bytes)"
    [ "$hostmem" -ge "$OVERLAY_HOSTMEM_MIN_BYTES" ] && return 0
    echo "드라이버 없음, BAR4=$hostmem 바이트"
    return 1
}

[ "$(id -u)" -eq 0 ] || die "sudo로 실행해야 합니다"
reason="$(check_overlay)" || die "overlay가 아닙니다($reason). 원본 VM에서는 실행하지 않습니다"

case "${1:-}" in
    install)
        [ -d "$KEXT_SRC" ] || die "$KEXT_SRC 가 없습니다. scripts/build.sh release를 먼저 실행합니다"
        rm -rf "$KEXT_DST"
        ditto --norsrc --noextattr "$KEXT_SRC" "$KEXT_DST"
        chown -R root:wheel "$KEXT_DST"
        kmutil load -z -p "$KEXT_DST" || echo "kmutil 종료 코드 $? (28이면 정상)"
        plutil -p "$KEXT_DST/Contents/Info.plist" | grep -E '"CFBundleVersion"'
        ;;
    args)
        [ -n "${2:-}" ] || die "boot-args 문자열이 필요합니다"
        diskutil mount "$EFI_DISK" >/dev/null
        [ -f "$OC_CONFIG.p10.bak" ] || cp "$OC_CONFIG" "$OC_CONFIG.p10.bak"
        /usr/libexec/PlistBuddy -c "Set :NVRAM:Add:$NVRAM_GUID:boot-args $2" "$OC_CONFIG"
        plutil -lint "$OC_CONFIG"
        plutil -p "$OC_CONFIG" | grep -E '"boot-args"'
        echo "재부팅하면 적용됩니다"
        ;;
    sip)
        case "${2:-}" in
            0x201) csr="$CSR_0X201_BASE64" ;;
            0x203) csr="$CSR_0X203_BASE64" ;;
            *) die "SIP 값은 0x201 또는 0x203입니다" ;;
        esac
        diskutil mount "$EFI_DISK" >/dev/null
        # NVRAM > Delete에 없으면 부팅 때 기존 NVRAM 값이 남아 바뀌지 않는다
        /usr/libexec/PlistBuddy -c "Print :NVRAM:Delete:$NVRAM_GUID" "$OC_CONFIG" | grep -q "csr-active-config" \
            || die "NVRAM > Delete에 csr-active-config가 없습니다(packaging/opencore-setup.sh 설정 확인)"
        [ -f "$OC_CONFIG.p10.bak" ] || cp "$OC_CONFIG" "$OC_CONFIG.p10.bak"
        plutil -replace "NVRAM.Add.$NVRAM_GUID.csr-active-config" -data "$csr" "$OC_CONFIG"
        plutil -lint "$OC_CONFIG"
        plutil -p "$OC_CONFIG" | grep -E '"csr-active-config"'
        echo "재부팅하면 적용됩니다(csrutil status로 확인)"
        ;;
    *)
        die "사용: $0 install | args \"<boot-args>\" | sip 0x203|0x201"
        ;;
esac
