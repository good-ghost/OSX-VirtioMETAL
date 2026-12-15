#!/bin/bash
# Metal 번들 설치·제거·롤백 (WI-11.001, METAL-DESIGN §3.1, INSTALL.md §10).
#   sudo scripts/metal-bundle.sh install    build/VirtioMetal.bundle을 /Library/GPUBundles에 설치. 있던 번들은 이전 판으로 보관
#   sudo scripts/metal-bundle.sh remove     설치한 번들 제거(보관한 이전 판은 그대로 둠)
#   sudo scripts/metal-bundle.sh rollback   보관한 이전 판으로 되돌림. 이전 판이 없으면 제거만 함
#   sudo scripts/metal-bundle.sh purge      번들과 이전 판 보관 폴더를 모두 지워 설치 전 상태로 되돌림
#        scripts/metal-bundle.sh status     설치 상태, 버전, 서명, 커널 서비스 속성 출력(sudo 불필요)
#
# 배포 묶음(WI-26.010, packaging/make-dist.sh)에서는 이 스크립트 옆의 VirtioMetal.bundle을 설치한다. 그때는 개발용 overlay의
# 장치 feature 값 대신 대상 빌드(TARGET_BUILDS), 이 드라이버가 붙어 있음, SIP 파일 시스템 보호 해제를 확인한다.
# remove·purge는 어느 VM에서 해도 안전하므로 sudo만 확인한다(드라이버를 끈 부팅에서도 지울 수 있게).
#
# 시험용 VM(overlay)에서만 씁니다. /Library/GPUBundles는 SIP 파일 시스템 보호로 막혀 있어 SIP 0x203이 필요하고(MA-10, Q-18 최종),
# 원본 VM은 0x201을 유지합니다(CLAUDE.md 시험 장소). 번들은 Metal을 쓰는 거의 모든 GUI 프로세스에 로드되므로(MA-16),
# 이미 실행 중인 프로세스는 옛 번들을 계속 쓰고 새로 시작하는 프로세스부터 바뀝니다. 모든 프로세스에 적용하려면 재부팅합니다.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# overlay(Venus 켬)와 원본 VM을 구별하는 장치 feature 값 (VirtioVGA DEVELOP_PROCESS §3.2, tests/metal/p10-overlay.sh와 같음)
readonly OVERLAY_FEATURES="1104611901467"
# 드라이버를 끈 부팅(-vvideooff)에는 VVDeviceFeatures가 없어, PCI BAR4 크기로 대신 판단한다(WI-27.005, REQ-126, tests/metal/p10-overlay.sh와 같음).
# 시험용 VM은 hostmem=256M이라 BAR4가 256 MiB 공유 메모리이고, 원본 VM(hostmem 없음)의 BAR4는 4 KiB MSI-X다
# (QEMU 10.0.13 `info pci`로 두 장치 구성을 비교해 확인, METAL-ANALYSIS MA-107).
readonly OVERLAY_HOSTMEM_MIN_BYTES=$((64 * 1024 * 1024))
readonly NAME="VirtioMetal"
# 배포 묶음이면 스크립트 옆의 번들, 아니면 개발 저장소의 빌드 결과
if [ -d "$SCRIPT_DIR/$NAME.bundle" ]; then
    readonly DIST_MODE=1
    readonly BUNDLE_SRC="$SCRIPT_DIR/$NAME.bundle"
else
    readonly DIST_MODE=0
    readonly BUNDLE_SRC="$ROOT/build/$NAME.bundle"
fi
# 번들이 장치를 만드는 macOS 빌드(NFR-022, REQ-128). 다른 빌드에서는 설치해도 장치가 생기지 않는다.
# 배포 묶음에 이 스크립트만 들어가므로 값을 직접 둔다. scripts/macos-target.sh의 VV_METAL_BUILDS와 같아야 한다(make-dist.sh 확인)
readonly TARGET_BUILDS="22H730 23J631 24H241 24H326 25G342 25G429"
readonly GPU_BUNDLES="/Library/GPUBundles"
readonly BUNDLE_DST="$GPU_BUNDLES/$NAME.bundle"
# 이전 판은 /Library/GPUBundles 밖에 둔다. Metal은 MetalPluginName으로 번들 이름을 찾으므로(MA-10) 이름만 달라도 되지만,
# 시스템 폴더에 사본을 늘리지 않기 위해 따로 보관한다.
readonly BACKUP_DIR="/Library/Application Support/VirtioMetal/previous"
readonly BACKUP="$BACKUP_DIR/$NAME.bundle"
# install이 만드는 폴더. purge가 통째로 지운다.
readonly SUPPORT_DIR="/Library/Application Support/VirtioMetal"

die() { echo "중단: $*" >&2; exit 1; }

require_root() { [ "$(id -u)" -eq 0 ] || die "sudo로 실행해야 합니다"; }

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

require_test_vm() {
    if [ "$DIST_MODE" = 1 ]; then
        local build
        build="$(sw_vers -buildVersion)"
        [[ " $TARGET_BUILDS " == *" $build "* ]] || die "대상 macOS 빌드가 아닙니다($build, 대상 $TARGET_BUILDS)"
        ioreg -rw0 -c VirtioGpuDevice -l | grep -q '"VVDeviceFeatures"' \
            || die "VirtioVGA 드라이버가 붙어 있지 않습니다. VirtioVGA 패키지를 먼저 설치하고 재부팅합니다"
    else
        local reason
        reason="$(check_overlay)" || die "시험용 VM(overlay)이 아닙니다($reason). 원본 VM에는 설치하지 않습니다"
    fi
    csrutil status | grep -q "Filesystem Protections: disabled" \
        || die "SIP 파일 시스템 보호가 켜져 있습니다. 시험용 VM의 csr-active-config가 0x203인지 확인합니다(Q-18)"
}

bundle_version() {
    /usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$1/Contents/Info.plist" 2>/dev/null || echo "?"
}

copy_bundle() {
    local src="$1" dst="$2"
    rm -rf "$dst"
    ditto --norsrc --noextattr "$src" "$dst"
    chown -R root:wheel "$dst"
    chmod -R go-w "$dst"
    codesign --verify --strict "$dst" || die "$dst 서명 확인 실패"
}

install_bundle() {
    [ -d "$BUNDLE_SRC" ] || die "$BUNDLE_SRC 가 없습니다. scripts/build-bundle.sh를 먼저 실행합니다"
    codesign --verify --strict "$BUNDLE_SRC" || die "$BUNDLE_SRC 서명 확인 실패. scripts/build-bundle.sh로 다시 빌드합니다"
    mkdir -p "$GPU_BUNDLES"
    if [ -d "$BUNDLE_DST" ]; then
        mkdir -p "$BACKUP_DIR"
        copy_bundle "$BUNDLE_DST" "$BACKUP"
        echo "이전 판 보관: $(bundle_version "$BACKUP") -> $BACKUP"
    fi
    copy_bundle "$BUNDLE_SRC" "$BUNDLE_DST"
    echo "설치: $(bundle_version "$BUNDLE_DST") -> $BUNDLE_DST"
    echo "새로 시작하는 프로세스부터 적용됩니다. 모든 프로세스에 적용하려면 재부팅합니다"
}

remove_bundle() {
    if [ -d "$BUNDLE_DST" ]; then
        rm -rf "$BUNDLE_DST"
        echo "제거: $BUNDLE_DST"
    else
        echo "설치된 번들이 없습니다: $BUNDLE_DST"
    fi
}

rollback_bundle() {
    if [ -d "$BACKUP" ]; then
        copy_bundle "$BACKUP" "$BUNDLE_DST"
        echo "롤백: $(bundle_version "$BUNDLE_DST") <- $BACKUP"
    else
        echo "보관한 이전 판이 없어 제거만 합니다"
        remove_bundle
    fi
}

purge_bundle() {
    remove_bundle
    if [ -d "$SUPPORT_DIR" ]; then
        rm -rf "$SUPPORT_DIR"
        echo "제거: $SUPPORT_DIR"
    fi
}

show_status() {
    echo "== $GPU_BUNDLES"
    ls -la "$GPU_BUNDLES" 2>/dev/null || echo "(없음)"
    if [ -d "$BUNDLE_DST" ]; then
        echo "== 설치된 번들: $(bundle_version "$BUNDLE_DST")"
        codesign -dv "$BUNDLE_DST" 2>&1 | grep -E '^(Identifier|Signature)='
    fi
    if [ -d "$BACKUP" ]; then
        echo "== 이전 판: $(bundle_version "$BACKUP")"
    fi
    echo "== 커널 Metal 서비스 (vvideo_metal=1일 때만 있음, REQ-090)"
    ioreg -rw0 -c VVMetalAccelerator -l | grep -E '"(MetalPluginName|MetalPluginClassName|VVMetalStats)"' || echo "(없음)"
    ioreg -rw0 -c VirtioGpuDevice -l | grep -oE '"VVMetal" = "[^"]*"' || true
    csrutil status | grep -E "Filesystem Protections" || true
}

case "${1:-}" in
    install) require_root; require_test_vm; install_bundle ;;
    remove) require_root; remove_bundle ;;
    rollback) require_root; require_test_vm; rollback_bundle ;;
    purge) require_root; purge_bundle ;;
    status) show_status ;;
    *) die "사용: $0 install | remove | rollback | purge | status" ;;
esac
