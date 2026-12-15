#!/bin/zsh
# WindowServer Metal 합성(시험 기능) 켬 조건 전환 (WI-25.001, REQ-116·121·122).
# pkg가 /Library/Application Support/VirtioVGA에 설치합니다. 설정 패널(VirtioVGA.prefPane)과 호스트 복구 스크립트
# (scripts/host/vv-recover-m7.sh)가 이 스크립트를 부릅니다.
#
# 켬 조건은 boot-args의 두 인자입니다: vvideo_metal_ws=1(WindowServer에 Metal 장치를 보임)과
# amfi_get_out_of_my_way=1(WindowServer가 서명 없는 번들을 불러오게 AMFI를 끔, 시스템 전체 코드 서명 검사가 꺼짐).
# 이 스크립트는 OpenCore config.plist의 NVRAM > Add > boot-args에서 이 두 인자만 넣거나 빼고, 다른 인자는 그대로 둡니다.
# 바꾼 설정은 재부팅 뒤에 적용됩니다.
#
# 사용법:
#   metal-ws.sh status [--keys]           지금(이번 부팅)과 다음 부팅의 상태, 사전 조건. --keys면 "키=값" 줄로 냅니다.
#   sudo metal-ws.sh on  [--yes] [--efi diskXsY] [--dry-run]   켭니다. 사전 조건이 맞지 않으면 이유를 말하고 멈춥니다.
#   sudo metal-ws.sh on --test [...]      허용 빌드 밖에서 켬 조건을 시험합니다(WI-29.001). 디버그 번들일 때만 되고,
#                                         시험 표시 파일을 만듭니다. 설정 패널은 쓰지 않습니다. off가 표시를 지웁니다.
#   sudo metal-ws.sh off [--yes] [--efi diskXsY] [--dry-run]   끕니다(M7). 사전 조건과 관계없이 동작합니다.
# 고치기 전에 config.plist를 백업합니다(config.plist.bak-<시각>-metal-ws). 되돌리기: 백업을 config.plist로 복사합니다.
# 종료 코드: 0 = 성공(바꿀 것이 없었던 경우 포함), 1 = 실패·사전 조건 미충족, 2 = 사용법 오류.
set -eu

readonly SCRIPT=${0:A}  # 함수 안에서 $0은 함수 이름이 되므로(zsh) 먼저 잡아 둡니다
readonly NVRAM_GUID=7C436110-AB2A-4BBB-A880-FE41995C9F82
readonly BUNDLE_PATH=/Library/GPUBundles/VirtioMetal.bundle
# 켬 조건 인자(REQ-116, METAL-ANALYSIS MA-53)
readonly WS_ARGS=(vvideo_metal_ws=1 amfi_get_out_of_my_way=1)
# 켬 조건을 허용하는 macOS 빌드(Q-30 결정 C: 빌드별 켬 조건 시험을 통과한 빌드만, WI-28.007). 번들도 같은 목록으로
# 다른 빌드의 WindowServer를 거절한다(bundle/src/VVMetalBuilds.h). scripts/macos-target.sh의 VV_METAL_WS_BUILDS와 같아야 한다.
readonly WS_BUILDS=(22H730 23J631 24H241 24H326)
# 켬 조건이 동작하려면 있어야 하는 인자(M7: Venus와 Metal 장치)
readonly REQUIRED_ARGS=(vvideo_3d=1 vvideo_metal=1)
# 번들 설치에 필요한 SIP 값 0x203(파일 시스템 보호 해제, R-17). NVRAM의 csr-active-config 앞 두 바이트
readonly SIP_0X203_NVRAM='%03%02%00%00'
# 켬 조건 시험 표시(WI-29.001, REQ-130). 디버그 번들은 이 파일(root 소유)이 있으면 허용 빌드 밖에서도 WindowServer를
# 허용한다. bundle/src/VVMetalBuilds.h의 VV_METAL_WS_TEST_MARKER_PATH와 같아야 한다.
readonly TEST_MARKER=/private/var/tmp/vvmetal-ws-test
# 다음 부팅 상태를 root 없이 읽게 남기는 파일(설정 패널이 읽음). config.plist는 EFI를 마운트해야 읽을 수 있습니다.
readonly STATE_FILE="/Library/Application Support/VirtioVGA/metal-ws.state"

usage() {
    print -u2 "usage: metal-ws.sh status [--keys] | on [--test] | off [--yes] [--efi diskXsY] [--dry-run]"
    exit 2
}

command=${1:-}
[[ -n $command ]] || usage
shift
keys=0
test_mode=0
assume_yes=0
dry_run=0
efi_device=""
while (( $# > 0 )); do
    case $1 in
        --keys) keys=1; shift ;;
        --test) test_mode=1; shift ;;
        --yes) assume_yes=1; shift ;;
        --dry-run) dry_run=1; shift ;;
        --efi) efi_device=${2:?--efi needs a device, e.g. disk0s1}; shift 2 ;;
        *) usage ;;
    esac
done

# 인자 목록에 word가 있는지(정확히 같은 낱말)
has_arg() {  # has_arg <boot-args 문자열> <인자>
    local word
    for word in ${(z)1}; do
        [[ $word == "$2" ]] && return 0
    done
    return 1
}

ws_on_in() {  # ws_on_in <boot-args 문자열> → 두 켬 조건 인자가 모두 있으면 참
    local arg
    for arg in $WS_ARGS; do
        has_arg "$1" "$arg" || return 1
    done
    return 0
}

current_boot_args() {
    nvram boot-args 2>/dev/null | sed -E 's/^boot-args[[:space:]]*//' || true
}

os_build() {
    sw_vers -buildVersion 2>/dev/null || true
}

build_allows_ws() {  # build_allows_ws <빌드> → 켬 조건을 허용하는 빌드면 참
    (( ${WS_BUILDS[(Ie)$1]} ))
}

bundle_config() {  # 설치한 번들의 빌드 구성(debug|release). 0.14.0까지의 번들처럼 키가 없으면 unknown
    /usr/libexec/PlistBuddy -c "Print :VVBuildConfiguration" "$BUNDLE_PATH/Contents/Info.plist" 2>/dev/null || print unknown
}

set_test_marker() {  # set_test_marker on|off → 시험 표시 파일을 만들거나 지움
    if [[ $1 == on ]]; then
        : > "$TEST_MARKER"
        chown root:wheel "$TEST_MARKER"
        chmod 644 "$TEST_MARKER"
    else
        rm -f "$TEST_MARKER"
    fi
}

sip_is_0x203() {
    [[ "$(nvram csr-active-config 2>/dev/null | awk '{print $2}')" == ${SIP_0X203_NVRAM}* ]]
}

mount_point_of() {  # mount_point_of <device> → 마운트 위치(없으면 빈 문자열)
    diskutil info "$1" 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}'
}

# OpenCore config.plist 찾기(opencore-setup.sh와 같은 방식). root가 아니면 이미 마운트된 EFI만 봅니다.
find_config() {
    local candidates device mount_point
    if [[ -n $efi_device ]]; then
        candidates=("$efi_device")
    else
        candidates=(${(f)"$(diskutil list | awk '$2 == "EFI" {print $NF}')"})
    fi
    for device in $candidates; do
        mount_point=$(mount_point_of "$device")
        if [[ -z $mount_point ]] && (( EUID == 0 )); then
            diskutil mount "$device" >/dev/null 2>&1 || continue
            mount_point=$(mount_point_of "$device")
        fi
        if [[ -n $mount_point && -f "$mount_point/EFI/OC/config.plist" ]]; then
            print -r -- "$mount_point/EFI/OC/config.plist"
            return 0
        fi
    done
    return 1
}

config_boot_args() {  # config_boot_args <config.plist>
    /usr/libexec/PlistBuddy -c "Print :NVRAM:Add:${NVRAM_GUID}:boot-args" "$1" 2>/dev/null
}

# 다음 부팅 상태: config.plist를 읽을 수 있으면 그것, 아니면 이 스크립트가 남긴 상태 파일, 둘 다 없으면 unknown.
next_state() {
    local config
    if config=$(find_config 2>/dev/null) && [[ -r $config ]]; then
        if ws_on_in "$(config_boot_args "$config")"; then print on; else print off; fi
    elif [[ -r $STATE_FILE ]]; then
        sed -nE 's/^next=(on|off)$/\1/p' "$STATE_FILE" | head -1
    else
        print unknown
    fi
}

do_status() {
    local now_args now next bundle sip required arg build build_ok config marker
    now_args=$(current_boot_args)
    if ws_on_in "$now_args"; then now=on; else now=off; fi
    next=$(next_state)
    [[ -n $next ]] || next=unknown
    [[ -d $BUNDLE_PATH ]] && bundle=yes || bundle=no
    sip_is_0x203 && sip=0x203 || sip=other
    required=yes
    for arg in $REQUIRED_ARGS; do
        has_arg "$now_args" "$arg" || required=no
    done
    build=$(os_build)
    build_allows_ws "$build" && build_ok=yes || build_ok=no
    config=$(bundle_config)
    [[ -f $TEST_MARKER ]] && marker=yes || marker=no
    if (( keys )); then
        print "current=$now"
        print "next=$next"
        print "bundle=$bundle"
        print "sip=$sip"
        print "required_args=$required"
        print "build=$build"
        print "build_allowed=$build_ok"
        print "bundle_config=$config"
        print "test_marker=$marker"
        print "boot_args=$now_args"
    else
        print "WindowServer Metal 합성(시험 기능)"
        print "  이번 부팅:  $now"
        print "  다음 부팅:  $next"
        print "  번들 설치:  $bundle ($BUNDLE_PATH)"
        print "  SIP 0x203:  $sip"
        print "  필요 인자:  $required (${REQUIRED_ARGS[*]})"
        print "  macOS 빌드: $build_ok ($build, 허용 ${WS_BUILDS[*]})"
        print "  번들 구성:  $config, 시험 표시: $marker ($TEST_MARKER)"
        print "  boot-args:  $now_args"
    fi
}

write_state() {  # write_state on|off → 설정 패널이 root 없이 읽을 다음 부팅 상태
    mkdir -p "${STATE_FILE:h}"
    print "next=$1" > "$STATE_FILE"
    chmod 644 "$STATE_FILE"
}

# on·off: config.plist의 boot-args에서 켬 조건 인자를 빼고, on이면 끝에 더합니다.
do_switch() {  # do_switch on|off
    local want=$1 config old new word arg
    local -a missing kept
    if (( EUID != 0 )); then
        print -u2 "root 권한이 필요합니다: sudo \"$SCRIPT\" $want"
        exit 1
    fi
    if ! config=$(find_config); then
        print -u2 "OpenCore config.plist가 있는 EFI 파티션을 찾지 못했습니다. --efi diskXsY로 지정해 주세요."
        exit 1
    fi
    if ! old=$(config_boot_args "$config"); then
        print -u2 "config.plist에 NVRAM > Add > ${NVRAM_GUID} > boot-args가 없습니다: $config"
        exit 1
    fi
    # NVRAM > Delete에 boot-args가 없으면 부팅 때 예전 NVRAM 값이 남아 바뀌지 않습니다.
    if ! /usr/libexec/PlistBuddy -c "Print :NVRAM:Delete:${NVRAM_GUID}" "$config" 2>/dev/null | grep -q "boot-args"; then
        print -u2 "config.plist의 NVRAM > Delete에 boot-args가 없어 바꿔도 적용되지 않습니다: $config"
        exit 1
    fi
    if [[ $want == on ]]; then
            [[ -d $BUNDLE_PATH ]] || missing+=("Metal 번들이 설치돼 있지 않습니다($BUNDLE_PATH, scripts/metal-bundle.sh install)")
        sip_is_0x203 || missing+=("SIP가 0x203이 아닙니다(번들에 필요, R-17)")
        if (( test_mode )); then
            # 허용 빌드 밖 시험(WI-29.001): 디버그 번들만. release 번들은 시험 표시를 보지 않아 켜도 장치를 받지 못한다.
            [[ $(bundle_config) == debug ]] || missing+=("시험용 켜기(--test)는 디버그 번들에서만 됩니다(지금 $(bundle_config), scripts/build-bundle.sh debug)")
        else
            build_allows_ws "$(os_build)" || missing+=("이 macOS 빌드($(os_build))는 켬 조건을 허용하지 않습니다(허용 ${WS_BUILDS[*]}, Q-30). 시험은 디버그 번들과 --test로 합니다")
        fi
        for arg in $REQUIRED_ARGS; do
            has_arg "$old" "$arg" || missing+=("boot-args에 $arg 가 없습니다(M7 상태가 아님)")
        done
        if (( ${#missing} > 0 )); then
            print -u2 "켤 수 없습니다:"
            for arg in $missing; do print -u2 "  - $arg"; done
            exit 1
        fi
    fi
    kept=()
    for word in ${(z)old}; do
        [[ $word == vvideo_metal_ws=* || $word == amfi_get_out_of_my_way=* ]] || kept+=("$word")
    done
    [[ $want == on ]] && kept+=($WS_ARGS)
    new=${(j: :)kept}
    print "OpenCore: $config"
    print "지금:   $old"
    print "바꿀 값: $new"
    if [[ $new == "$old" ]]; then
        print "바꿀 것이 없습니다(다음 부팅도 $want)."
        if (( ! dry_run )); then
            write_state "$want"
            if [[ $want == on ]] && (( test_mode )); then set_test_marker on; else set_test_marker off; fi
        fi
        exit 0
    fi
    if (( ! assume_yes )); then
        print -n "이 config.plist를 고칩니다. 계속할까요? [y/N] "
        read -r answer
        [[ $answer == [yY]* ]] || { print "취소했습니다."; exit 0; }
    fi
    if (( dry_run )); then
        print "(dry-run) 바꾸지 않았습니다."
        exit 0
    fi
    local backup="$config.bak-$(date +%Y%m%d-%H%M%S)-metal-ws"
    cp -p "$config" "$backup"
    print "백업: $backup"
    /usr/libexec/PlistBuddy -c "Set :NVRAM:Add:${NVRAM_GUID}:boot-args $new" "$config"
    plutil -lint "$config" >/dev/null || { cp -p "$backup" "$config"; print -u2 "config.plist 검사 실패, 백업으로 되돌렸습니다"; exit 1; }
    write_state "$want"
    # 시험 표시는 --test로 켤 때만 두고, 보통 켜기·끄기에서는 지운다.
    if [[ $want == on ]] && (( test_mode )); then
        set_test_marker on
        print "시험 표시: $TEST_MARKER (허용 빌드 밖 시험, 디버그 번들 전용)"
    else
        set_test_marker off
    fi
    print "완료했습니다. 재부팅하면 적용됩니다(다음 부팅: $want). 되돌리려면: sudo cp \"$backup\" \"$config\""
}

case $command in
    status) do_status ;;
    on|off) do_switch "$command" ;;
    *) usage ;;
esac
