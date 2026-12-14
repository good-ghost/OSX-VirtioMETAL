#!/bin/zsh
# 1:1 해상도와 HiDPI 해상도를 모두 목록에 보이게 합니다 (WI-29.012, REQ-133, METAL-ANALYSIS MA-139).
# pkg가 /Library/Application Support/VirtioVGA에 설치합니다.
#
# macOS의 HiDPI 설정(com.apple.windowserver의 DisplayResolutionEnabled)이 켜져 있으면, macOS는 EDID의 첫 상세 타이밍(기본 해상도)보다
# 넓은 모드를 HiDPI로만 보여 줍니다. QEMU는 EDID의 기본 해상도를 창 크기로 만들기 때문에(처음 1280×800), 1600×900 같은 1:1 모드가
# 목록에서 사라집니다. 이 스크립트는 macOS의 디스플레이 재정의 파일로 첫 타이밍을 드라이버의 최대 해상도(2560×1600)로 보이게 합니다.
# 드라이버와 호스트 설정은 바꾸지 않습니다. 재부팅 뒤에 적용됩니다. HiDPI 설정이 꺼져 있으면 쓸 필요가 없습니다.
#
# 사용법:
#   display-modes.sh status       재정의와 HiDPI 설정의 상태
#   sudo display-modes.sh on      1:1과 HiDPI를 모두 보이게 합니다
#   sudo display-modes.sh off     원래대로 되돌립니다(파일을 지움)
# 종료 코드: 0 = 성공(바꿀 것이 없었던 경우 포함), 1 = 실패, 2 = 사용법 오류.
set -eu

# QEMU가 만드는 EDID의 제조사("RHT")와 제품 번호(0x1234). macOS는 이 이름의 파일을 찾습니다.
readonly OVERRIDES=/Library/Displays/Contents/Resources/Overrides
readonly VENDOR_DIR="$OVERRIDES/DisplayVendorID-4914"
readonly OVERRIDE_FILE="$VENDOR_DIR/DisplayProductID-1234"
readonly OWNER_KEY=VirtioVGADisplayModes  # 이 스크립트가 만든 파일이라는 표시
readonly WINDOWSERVER_PREFS=/Library/Preferences/com.apple.windowserver.plist
# QEMU 10.0의 EDID(1280×800 창)에서 첫 상세 타이밍만 2560×1600, 60 Hz(픽셀 클럭 267.64 MHz)로 바꾸고 체크섬을 다시 계산한 것
readonly EDID_BASE64='AP///////wBJFDQSAAAAACoYAQSlIBR4Bu6Ro1RMmSYPUFQhCADhwNHA0QCpQLMAlQCBgIFAjGgAoKBAKGAwIDYAQMgQAAAaAAAA9wAKAECCACggAAAAAAAAAAAA/QAyfR6g/wEKICAgICAgAAAA/ABRRU1VIE1vbml0b3IKATgCAwsARn1lYFkfYQAAABAAAAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAALw=='

usage() {
    print -u2 "usage: display-modes.sh status | on | off"
    exit 2
}

die() {
    print -u2 "display-modes.sh: $*"
    exit 1
}

# 파일이 없으면 none, 우리가 만든 것이면 ours, 다른 도구가 만든 것이면 other
override_state() {
    if [[ ! -e $OVERRIDE_FILE ]]; then
        print none
    elif plutil -extract "$OWNER_KEY" raw -o - "$OVERRIDE_FILE" >/dev/null 2>&1; then
        print ours
    else
        print other
    fi
}

show_status() {
    case $(override_state) in
        none) print "1:1과 HiDPI를 모두 보이기: 꺼짐" ;;
        ours) print "1:1과 HiDPI를 모두 보이기: 켜짐(다음 부팅부터, 이미 재부팅했으면 지금)" ;;
        other) print "1:1과 HiDPI를 모두 보이기: 알 수 없음(다른 도구가 만든 $OVERRIDE_FILE이 있음)" ;;
    esac
    if [[ $(plutil -extract DisplayResolutionEnabled raw -o - "$WINDOWSERVER_PREFS" 2>/dev/null) == (true|1) ]]; then
        print "macOS HiDPI 설정: 켜짐(EDID 기본 해상도보다 넓은 1:1 모드가 숨겨질 수 있음)"
    else
        print "macOS HiDPI 설정: 꺼짐(1:1 모드가 모두 보이므로 켤 필요 없음)"
    fi
}

require_root() {
    (( EUID == 0 )) || die "root 권한이 필요합니다: sudo $1"
}

turn_on() {
    [[ $(override_state) != other ]] || die "다른 도구가 만든 $OVERRIDE_FILE이 있어 바꾸지 않았습니다"
    local temporary=$(mktemp)
    cat > "$temporary" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>DisplayVendorID</key>
	<integer>18708</integer>
	<key>DisplayProductID</key>
	<integer>4660</integer>
	<key>IODisplayEDID</key>
	<data>$EDID_BASE64</data>
	<key>$OWNER_KEY</key>
	<integer>1</integer>
</dict>
</plist>
PLIST
    plutil -lint -s "$temporary" || { rm -f "$temporary"; die "재정의 파일을 만들지 못했습니다"; }
    mkdir -p "$VENDOR_DIR"
    install -m 644 -o root -g wheel "$temporary" "$OVERRIDE_FILE"
    rm -f "$temporary"
    print "켰습니다. 재부팅하면 적용됩니다."
}

turn_off() {
    case $(override_state) in
        none) print "이미 꺼져 있습니다." ;;
        other) die "다른 도구가 만든 $OVERRIDE_FILE이 있어 지우지 않았습니다" ;;
        ours)
            rm -f "$OVERRIDE_FILE"
            rmdir "$VENDOR_DIR" 2>/dev/null || true  # 다른 파일이 있으면 남긴다
            print "껐습니다. 재부팅하면 적용됩니다."
            ;;
    esac
}

(( $# == 1 )) || usage
case $1 in
    status) show_status ;;
    on) require_root "$0 on"; turn_on ;;
    off) require_root "$0 off"; turn_off ;;
    *) usage ;;
esac
