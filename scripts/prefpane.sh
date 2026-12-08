#!/bin/zsh
# 설정 패널과 전환 스크립트를 개발용으로 설치·제거한다 (WI-25.002). 패키지 설치(build-pkg.sh)와 같은 위치에 둔다.
# 사용법: sudo scripts/prefpane.sh install | uninstall   (install 전에 prefpane/build.sh)
set -eu
readonly ROOT=${0:A:h:h}
readonly PANE_SRC="$ROOT/build/VirtioVGA.prefPane"
readonly PANE_DST=/Library/PreferencePanes/VirtioVGA.prefPane
readonly SUPPORT="/Library/Application Support/VirtioVGA"

(( EUID == 0 )) || { print -u2 "root 권한이 필요합니다: sudo $0 ${1:-}"; exit 1; }
case ${1:-} in
    install)
        [[ -d $PANE_SRC ]] || { print -u2 "$PANE_SRC 가 없습니다. prefpane/build.sh를 먼저 실행합니다"; exit 1; }
        rm -rf "$PANE_DST"
        ditto --norsrc --noextattr "$PANE_SRC" "$PANE_DST"
        chown -R root:wheel "$PANE_DST"
        mkdir -p "$SUPPORT"
        install -m 755 -o root -g wheel "$ROOT/packaging/metal-ws.sh" "$SUPPORT/metal-ws.sh"
        print "설치했습니다: $PANE_DST, $SUPPORT/metal-ws.sh. 시스템 설정을 다시 열면 아래쪽에 VirtioVGA가 보입니다."
        ;;
    uninstall)
        rm -rf "$PANE_DST"
        print "지웠습니다: $PANE_DST (전환 스크립트는 패키지 제거 때 지웁니다)"
        ;;
    *)
        print -u2 "사용법: sudo $0 install | uninstall"
        exit 2
        ;;
esac
