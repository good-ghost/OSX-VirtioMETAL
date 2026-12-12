#!/bin/zsh
# 창 크기 자동 전환 에이전트(tools/vvresize.swift)를 앱 번들로 만든다 (WI-25.004, REQ-123).
# 실행 파일만 LaunchAgent로 띄우면 시스템 설정 > 일반 > 로그인 항목 및 확장 프로그램에 실행 파일 이름("vvresize")으로
# 보인다. AssociatedBundleIdentifiers로 앱 번들과 이으면 번들 이름이 보이지만, 그 연결은 에이전트와 앱이 같은 Team ID로
# 서명됐을 때만 쓰인다(서명 없는 이 번들에서는 그대로 "vvresize"였다, WI-25.004). 그래서 실행 파일 이름 자체를
# "VirtioVGA Dynamic Resize"로 둔다. 연결 설정은 나중에 서명할 때를 위해 LaunchAgent에 남긴다.
# 동작은 바뀌지 않는다(Dock·메뉴 막대에 나오지 않는 백그라운드 앱).
# 사용법: packaging/build-vvresize-app.sh <넣을 폴더>   결과: <넣을 폴더>/VirtioVGA Dynamic Resize.app
set -eu
readonly ROOT=${0:A:h:h}
readonly DEST=${1:?usage: build-vvresize-app.sh <output-dir>}
readonly APP="$DEST/VirtioVGA Dynamic Resize.app"
# 배포 대상은 scripts/macos-target.sh 한 곳에 둔다(WI-28.005).
. "$ROOT/scripts/macos-target.sh"
readonly MIN_MACOS=$VV_MACOS_MIN
readonly EXECUTABLE="VirtioVGA Dynamic Resize"  # 로그인 항목에 보이는 이름(vvresize-Info.plist의 CFBundleExecutable)
version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$ROOT/kext/Info.plist")

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -target x86_64-apple-macos$MIN_MACOS -o "$APP/Contents/MacOS/$EXECUTABLE" "$ROOT/tools/vvresize.swift"
sed -e "s/@VERSION@/$version/g" -e "s/@MIN_MACOS@/$MIN_MACOS/g" "$ROOT/packaging/resources/vvresize-Info.plist" > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null
print "built $APP ($version)"
