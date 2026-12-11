#!/bin/zsh
# Finder로 연 앱에 Metal 장치를 허용하는 목록 관리 (WI-27.004, REQ-125, Q-28 결정 "root 소유 허용 목록 파일").
# pkg가 /Library/Application Support/VirtioVGA에 설치합니다. 번들(VirtioMetal.bundle)은 목록에 번들 ID가 있는 앱에
# VVMETAL_ENABLE=1 없이도 Metal 장치를 보여 줍니다. WindowServer, /System 아래 실행 파일, Apple 번들 ID(com.apple.*)는
# 목록에 있어도 허용하지 않습니다. 목록은 그 앱을 새로 실행할 때부터 적용됩니다(이미 실행 중인 앱은 다시 실행).
#
# 사용법:
#   metal-apps.sh list                      목록과 파일 상태
#   sudo metal-apps.sh add <번들 ID | 앱 경로>    목록에 더합니다(앱 경로면 그 앱의 CFBundleIdentifier)
#   sudo metal-apps.sh remove <번들 ID | 앱 경로> 목록에서 뺍니다
#   sudo metal-apps.sh clear                목록 파일을 지웁니다(모든 앱이 VVMETAL_ENABLE=1 없이는 장치를 보지 않음)
# 종료 코드: 0 = 성공(바꿀 것이 없었던 경우 포함), 1 = 실패, 2 = 사용법 오류.
set -eu

# 번들의 VVMetalAllowList.h VV_METAL_ALLOW_LIST_PATH와 같아야 합니다.
readonly LIST_FILE="/Library/Application Support/VirtioVGA/metal-apps.txt"
readonly LIST_DIR=${LIST_FILE:h}
# 번들 ID로 받는 글자(CFBundleIdentifier 규칙: 영문자, 숫자, 하이픈, 마침표)
readonly ID_PATTERN='^[A-Za-z0-9][A-Za-z0-9.-]*$'
readonly ID_MAX_LENGTH=255

usage() {
    print -u2 "usage: metal-apps.sh list | add <bundle id | app path> | remove <bundle id | app path> | clear"
    exit 2
}

die() {
    print -u2 "metal-apps.sh: $*"
    exit 1
}

require_root() {
    [[ $EUID -eq 0 ]] || die "sudo로 실행해야 합니다"
}

# 인자가 앱 경로면 그 번들 ID, 아니면 인자 그대로. 형식이 맞지 않으면 멈춥니다.
bundle_id_of() {
    local argument=$1 id
    if [[ -d $argument ]]; then
        id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$argument/Contents/Info.plist" 2>/dev/null) ||
            die "$argument 에서 CFBundleIdentifier를 읽지 못했습니다"
    else
        id=$argument
    fi
    [[ $id =~ $ID_PATTERN && ${#id} -le $ID_MAX_LENGTH ]] || die "번들 ID 형식이 아닙니다: $id"
    print -r -- "$id"
}

# 목록의 번들 ID 줄(빈 줄·주석 제외)
current_ids() {
    [[ -f $LIST_FILE ]] || return 0
    local line
    while IFS= read -r line || [[ -n $line ]]; do
        line=${line//[[:space:]]/}
        [[ -z $line || $line == \#* ]] && continue
        print -r -- "$line"
    done < "$LIST_FILE"
}

# 목록을 새로 씁니다(root:wheel 0644, 임시 파일을 옮겨 바꿈).
write_ids() {
    local temporary
    temporary=$(mktemp "$LIST_DIR/.metal-apps.XXXXXX")
    {
        print "# VVMETAL_ENABLE=1 없이 Metal 장치를 보여 줄 앱의 번들 ID (metal-apps.sh가 관리)"
        print -l -- "$@"
    } > "$temporary"
    chown root:wheel "$temporary"
    chmod 644 "$temporary"
    mv -f "$temporary" "$LIST_FILE"
}

list() {
    if [[ ! -e $LIST_FILE ]]; then
        print "목록 없음: $LIST_FILE (VVMETAL_ENABLE=1로 실행한 프로세스만 장치를 봅니다)"
        return 0
    fi
    local owner mode
    owner=$(stat -f %Su "$LIST_FILE")
    mode=$(stat -f %Lp "$LIST_FILE")
    print "파일: $LIST_FILE (소유자 $owner, 권한 $mode)"
    if [[ $owner != root || $mode == *[2367]? || $mode == *[2367] ]]; then
        print "경고: root 소유가 아니거나 그룹·다른 사용자가 쓸 수 있어 번들이 목록을 무시합니다"
    fi
    local ids=("${(@f)$(current_ids)}")
    ids=(${ids:#})
    if (( ${#ids} == 0 )); then
        print "허용한 앱 없음"
    else
        print -l -- "허용한 앱:" "${ids[@]/#/  }"
    fi
}

add() {
    require_root
    local id
    id=$(bundle_id_of "$1")
    [[ $id == com.apple.* ]] && die "Apple 앱($id)은 허용할 수 없습니다(번들이 무시함)"
    [[ -d $LIST_DIR ]] || die "$LIST_DIR 가 없습니다. VirtioVGA 패키지를 먼저 설치합니다"
    local ids=("${(@f)$(current_ids)}")
    ids=(${ids:#})
    if (( ${ids[(Ie)$id]} )); then
        print "이미 목록에 있습니다: $id"
        return 0
    fi
    write_ids "${ids[@]}" "$id"
    print "더했습니다: $id (그 앱을 새로 실행하면 적용됩니다)"
}

remove() {
    require_root
    local id
    id=$(bundle_id_of "$1")
    local ids=("${(@f)$(current_ids)}")
    ids=(${ids:#})
    if (( ! ${ids[(Ie)$id]} )); then
        print "목록에 없습니다: $id"
        return 0
    fi
    write_ids "${(@)ids:#$id}"
    print "뺐습니다: $id (실행 중이면 그 앱을 다시 실행하면 적용됩니다)"
}

clear_list() {
    require_root
    rm -f "$LIST_FILE"
    print "목록을 지웠습니다"
}

(( $# >= 1 )) || usage
case $1 in
    list) (( $# == 1 )) || usage; list ;;
    add) (( $# == 2 )) || usage; add "$2" ;;
    remove) (( $# == 2 )) || usage; remove "$2" ;;
    clear) (( $# == 1 )) || usage; clear_list ;;
    *) usage ;;
esac
