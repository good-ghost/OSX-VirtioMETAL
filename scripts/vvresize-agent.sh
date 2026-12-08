#!/bin/zsh
# 창 크기 자동 전환 에이전트(tools/vvresize.swift)를 로그인한 사용자의 LaunchAgent로 설치·제거한다 (WI-6.001).
# 사용법: scripts/vvresize-agent.sh install | uninstall | status
# 사용자 영역에만 쓰므로 sudo가 필요 없다. 로그: ~/Library/Logs/vvresize.log
set -eu
readonly ROOT=${0:A:h:h}
readonly LABEL=local.virtiovga.vvresize
readonly INSTALL_DIR="$HOME/Library/Application Support/VirtioVGA"
readonly APP="$INSTALL_DIR/VirtioVGA Dynamic Resize.app"
readonly BIN="$APP/Contents/MacOS/VirtioVGA Dynamic Resize"
readonly BUNDLE_ID=local.virtiovga.vvresize  # packaging/resources/vvresize-Info.plist와 같음
readonly PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
readonly LOG="$HOME/Library/Logs/vvresize.log"
readonly DOMAIN="gui/$(id -u)"

unload() {
    launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
}

install_agent() {
    mkdir -p "$INSTALL_DIR" "${PLIST:h}" "${LOG:h}"
    # 로그인 항목에 "VirtioVGA Dynamic Resize"로 보이게 앱 번들로 만든다(WI-25.004)
    "$ROOT/packaging/build-vvresize-app.sh" "$INSTALL_DIR"
    rm -f "$INSTALL_DIR/vvresize"  # 0.10.0까지의 실행 파일
    cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>$BIN</string>
	</array>
	<key>AssociatedBundleIdentifiers</key>
	<array>
		<string>$BUNDLE_ID</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<true/>
	<key>ProcessType</key>
	<string>Background</string>
	<key>StandardOutPath</key>
	<string>$LOG</string>
	<key>StandardErrorPath</key>
	<string>$LOG</string>
</dict>
</plist>
EOF
    plutil -lint "$PLIST"
    unload
    launchctl bootstrap "$DOMAIN" "$PLIST"
    print "installed: $BIN, $PLIST"
}

case ${1:-} in
    install) install_agent ;;
    uninstall)
        unload
        rm -f "$PLIST" "$INSTALL_DIR/vvresize"
        rm -rf "$APP"
        print "removed $LABEL (log kept: $LOG)"
        ;;
    status)
        launchctl print "$DOMAIN/$LABEL" 2>/dev/null | grep -E "state =|pid =|last exit" || print "$LABEL not loaded"
        [[ -f "$LOG" ]] && tail -5 "$LOG"
        ;;
    *)
        print -u2 "usage: vvresize-agent.sh install | uninstall | status"
        exit 2
        ;;
esac
