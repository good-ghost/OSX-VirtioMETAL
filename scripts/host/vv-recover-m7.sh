#!/usr/bin/env bash
# 호스트(Linux)에서 VM의 WindowServer Metal 합성(시험 기능)을 끄고 M7 상태로 되돌린다 (WI-25.003, REQ-117·122).
#
# 켬 조건에서 로그인할 수 없거나 화면이 나오지 않을 때 쓴다. SSH로 VM에 접속해 VM에 설치된 전환 스크립트
# (/Library/Application Support/VirtioVGA/metal-ws.sh, WI-25.001)로 켬 조건을 끄고 재부팅한다.
# VM의 원격 로그인(시스템 설정 > 일반 > 공유 > 원격 로그인)이 켜져 있어야 한다.
# 암호는 저장하지 않는다: SSH 접속 암호(키가 없으면)와 VM의 sudo 암호를 실행할 때 직접 입력한다.
#
# 사용법: scripts/host/vv-recover-m7.sh [--dry-run] [--no-reboot] [--port N] [-i 키 파일] <사용자>@<VM 주소>
#   --dry-run    VM의 상태만 보여 주고 아무것도 바꾸지 않는다(sudo 필요 없음)
#   --no-reboot  켬 조건만 끄고 재부팅하지 않는다(다음 부팅부터 M7)
# 종료 코드: 0 = 성공, 1 = 실패(접속 실패, 전환 스크립트 없음, 바꾸기 실패), 2 = 사용법 오류.
set -euo pipefail

readonly REMOTE_SCRIPT="/Library/Application Support/VirtioVGA/metal-ws.sh"
readonly CONNECT_TIMEOUT=10

usage() {
    echo "usage: $0 [--dry-run] [--no-reboot] [--port N] [-i identity] <user>@<vm-address>" >&2
    exit 2
}

dry_run=0
reboot=1
ssh_options=(-o "ConnectTimeout=$CONNECT_TIMEOUT")
target=""
while (( $# > 0 )); do
    case $1 in
        --dry-run) dry_run=1; shift ;;
        --no-reboot) reboot=0; shift ;;
        --port) ssh_options+=(-p "${2:?--port needs a number}"); shift 2 ;;
        -i) ssh_options+=(-i "${2:?-i needs a key file}"); shift 2 ;;
        -h|--help) usage ;;
        -*) usage ;;
        *) [[ -z $target ]] || usage; target=$1; shift ;;
    esac
done
[[ $target == *@* ]] || usage

# 원격 명령에 넣을 경로(공백 포함)를 작은따옴표로 감싼다. VM의 셸(zsh)이 한 번 해석한다.
quoted_script="'${REMOTE_SCRIPT//\'/\'\\\'\'}'"

manual_help() {
    cat >&2 <<EOF

전환 스크립트로 되돌리지 못했습니다. 다른 방법:
  1. VM에 SSH로 들어가 OpenCore config.plist의 boot-args에서 vvideo_metal_ws=1과 amfi_get_out_of_my_way=1을 지웁니다.
       ssh $target
       sudo diskutil mount disk0s1      # OpenCore가 있는 EFI 파티션(다르면 diskutil list로 확인)
       sudo /usr/libexec/PlistBuddy -c "Print :NVRAM:Add:7C436110-AB2A-4BBB-A880-FE41995C9F82:boot-args" /Volumes/EFI/EFI/OC/config.plist
       # 나온 값에서 두 인자를 뺀 문자열로 Set 한 뒤 재부팅합니다.
  2. SSH도 되지 않으면 VM을 끄고, 켬 조건을 켜기 전에 만들어 둔 호스트의 VM 디스크 사본으로 되돌립니다.
자세한 내용: docs/METAL.md
EOF
}

echo "VM: $target"
status=0
ssh "${ssh_options[@]}" "$target" "test -x $quoted_script" || status=$?
if (( status != 0 )); then
    if (( status == 255 )); then
        echo "SSH 접속에 실패했습니다. VM이 켜져 있는지, 주소와 원격 로그인 설정을 확인해 주세요." >&2
    else
        echo "VM에 전환 스크립트가 없습니다: $REMOTE_SCRIPT (VirtioVGA 0.11.0 이상 패키지가 필요)" >&2
    fi
    manual_help
    exit 1
fi

echo "지금 상태:"
ssh "${ssh_options[@]}" "$target" "$quoted_script status" || true
if (( dry_run )); then
    echo "(dry-run) 아무것도 바꾸지 않았습니다."
    exit 0
fi

# -t: VM의 sudo가 암호를 물을 수 있게 터미널을 연다. 바꾸기와 재부팅을 한 접속에서 해 암호를 한 번만 묻게 한다.
remote="sudo $quoted_script off --yes"
if (( reboot )); then
    remote+=" && echo '재부팅합니다…' && sudo /sbin/shutdown -r now"
fi
if ! ssh -t "${ssh_options[@]}" "$target" "$remote"; then
    echo "VM에서 켬 조건을 끄지 못했습니다(위 출력을 보세요)." >&2
    manual_help
    exit 1
fi
if (( reboot )); then
    echo "재부팅을 요청했습니다. 잠시 뒤 VM이 M7 상태(켬 조건 없음)로 부팅됩니다."
else
    echo "다음 부팅부터 M7 상태입니다. 재부팅은 하지 않았습니다."
fi
