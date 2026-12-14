#!/bin/zsh
# VirtioVGA 설치 패키지를 만듭니다. 결과: build/pkg/VirtioVGA-<버전>.pkg (서명 없음)
#
# 패키지에 들어가는 것:
#   /Library/Extensions/VirtioVGA.kext                         본 드라이버 (postinstall이 kmutil load -z -p로 등록)
#   /Library/Application Support/VirtioVGA/
#       VirtioVGANdrvBlocker.kext   OpenCore에 넣을 보조 kext (opencore-setup.sh가 EFI로 복사)
#       opencore-setup.sh           OpenCore config.plist 설정 (사용자가 sudo로 직접 실행)
#       uninstall.sh                제거
#       metal-ws.sh                 WindowServer Metal 합성(시험 기능) 켬 조건 전환(WI-25.001)
#       metal-apps.sh               Finder로 연 앱의 Metal 허용 목록 관리(WI-27.004)
#       display-modes.sh            HiDPI 설정이 켜져 있어도 1:1 해상도를 모두 보이기(WI-29.012)
#       LICENSE, THIRD-PARTY-NOTICES.txt  이 프로젝트의 MIT 라이선스와 제3자 고지 모음(scripts/make-notices.sh)
#       vvstat                      상태 조회 도구
#       VirtioVGA Dynamic Resize.app 창 크기 자동 전환 에이전트(로그인 항목에 이 이름으로 보임, WI-25.004)
#   /Library/LaunchAgents/local.virtiovga.vvresize.plist        에이전트 자동 시작
#   /Library/PreferencePanes/VirtioVGA.prefPane                  설정 패널(시스템 설정, WI-25.002)
#
# 사용법: packaging/build-pkg.sh   (release 빌드를 새로 만듭니다)
set -eu
readonly ROOT=${0:A:h:h}
readonly PKG_DIR="$ROOT/build/pkg"
readonly STAGE="$PKG_DIR/root"
readonly SUPPORT="$STAGE/Library/Application Support/VirtioVGA"
readonly IDENTIFIER=local.virtiovga.pkg
# 배포 대상은 scripts/macos-target.sh 한 곳에 둔다(WI-28.005).
. "$ROOT/scripts/macos-target.sh"
readonly MIN_MACOS=$VV_MACOS_MIN
# opencore-setup.sh는 저장소에서도 그대로 실행되어 최소 커널을 직접 둔다. 공용 값과 같은지 확인한다.
grep -q "^readonly MIN_KERNEL=$VV_KERNEL_MIN " "$ROOT/packaging/opencore-setup.sh" || {
    print -u2 "packaging/opencore-setup.sh의 MIN_KERNEL이 scripts/macos-target.sh의 VV_KERNEL_MIN($VV_KERNEL_MIN)과 다릅니다"
    exit 1
}

# metal-ws.sh도 pkg가 그대로 설치하므로 켬 조건 허용 빌드를 직접 둔다(WI-28.007, Q-30).
grep -q "^readonly WS_BUILDS=(${VV_METAL_WS_BUILDS})$" "$ROOT/packaging/metal-ws.sh" || {
    print -u2 "packaging/metal-ws.sh의 WS_BUILDS가 scripts/macos-target.sh의 VV_METAL_WS_BUILDS($VV_METAL_WS_BUILDS)와 다릅니다"
    exit 1
}

# 켬 조건 시험 표시 경로도 번들 헤더와 같아야 한다(WI-29.001).
marker=$(sed -nE 's/^#define VV_METAL_WS_TEST_MARKER_PATH "(.*)"$/\1/p' "$ROOT/bundle/src/VVMetalBuilds.h")
grep -q "^readonly TEST_MARKER=$marker\$" "$ROOT/packaging/metal-ws.sh" || {
    print -u2 "packaging/metal-ws.sh의 TEST_MARKER가 bundle/src/VVMetalBuilds.h의 VV_METAL_WS_TEST_MARKER_PATH($marker)와 다릅니다"
    exit 1
}

version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$ROOT/kext/Info.plist")
readonly VERSION=$version
readonly COMPONENT="$PKG_DIR/VirtioVGA-component.pkg"
readonly PRODUCT="$PKG_DIR/VirtioVGA-$VERSION.pkg"

"$ROOT/scripts/build.sh" release
"$ROOT/scripts/test.sh"

rm -rf "$PKG_DIR"
mkdir -p "$STAGE/Library/Extensions" "$SUPPORT" "$STAGE/Library/LaunchAgents" "$STAGE/Library/PreferencePanes"
ditto --norsrc --noextattr "$ROOT/build/VirtioVGA.kext" "$STAGE/Library/Extensions/VirtioVGA.kext"
ditto --norsrc --noextattr "$ROOT/build/VirtioVGANdrvBlocker.kext" "$SUPPORT/VirtioVGANdrvBlocker.kext"
# 디버그 심볼 표에 빌드한 사람의 폴더 경로가 남는다(0.9.1 pkg에서 확인). 코드와 UUID는 바뀌지 않고, 분석용 dSYM은 build/에 있다.
strip -S "$STAGE/Library/Extensions/VirtioVGA.kext/Contents/MacOS/VirtioVGA" \
    "$SUPPORT/VirtioVGANdrvBlocker.kext/Contents/MacOS/VirtioVGANdrvBlocker"
install -m 755 "$ROOT/packaging/opencore-setup.sh" "$SUPPORT/opencore-setup.sh"
install -m 755 "$ROOT/packaging/uninstall.sh" "$SUPPORT/uninstall.sh"
install -m 755 "$ROOT/packaging/metal-ws.sh" "$SUPPORT/metal-ws.sh"
install -m 755 "$ROOT/packaging/metal-apps.sh" "$SUPPORT/metal-apps.sh"
install -m 755 "$ROOT/packaging/display-modes.sh" "$SUPPORT/display-modes.sh"
"$ROOT/prefpane/build.sh"
ditto --norsrc --noextattr "$ROOT/build/VirtioVGA.prefPane" "$STAGE/Library/PreferencePanes/VirtioVGA.prefPane"
# 라이선스와 고지 모음(prefpane/build.sh가 만든 것)
install -m 644 "$ROOT/LICENSE" "$SUPPORT/LICENSE"
install -m 644 "$ROOT/build/THIRD-PARTY-NOTICES.txt" "$SUPPORT/THIRD-PARTY-NOTICES.txt"
clang -Wall -Wextra -Werror -O2 -mmacosx-version-min=$MIN_MACOS -framework IOKit -framework CoreFoundation \
    -o "$SUPPORT/vvstat" "$ROOT/tools/vvstat.c"
"$ROOT/packaging/build-vvresize-app.sh" "$SUPPORT"
install -m 644 "$ROOT/packaging/resources/local.virtiovga.vvresize.plist" "$STAGE/Library/LaunchAgents/"
plutil -lint "$STAGE/Library/LaunchAgents/local.virtiovga.vvresize.plist"

if grep -rqaF "$HOME" "$STAGE"; then
    print -u2 "패키지에 넣을 파일에 홈 폴더 경로가 남아 있다:"
    grep -rlaF "$HOME" "$STAGE" >&2
    exit 1
fi

# 확장 속성(com.apple.provenance 등)이 남으면 pkg에 ._ 파일(AppleDouble)이 함께 들어간다(0.9.0 첫 빌드에서 확인).
xattr -cr "$STAGE"
export COPYFILE_DISABLE=1

# kext 번들을 "옮길 수 있음"으로 두면 같은 번들이 다른 곳에 있을 때 설치 프로그램이 그곳에 덮어씁니다. 항상 정한 위치에 둡니다.
readonly COMPONENT_PLIST="$PKG_DIR/components.plist"
pkgbuild --analyze --root "$STAGE" "$COMPONENT_PLIST"
count=$(/usr/libexec/PlistBuddy -c "Print" "$COMPONENT_PLIST" | grep -c "RootRelativeBundlePath" || true)
for (( i = 0; i < count; i++ )); do
    /usr/libexec/PlistBuddy -c "Delete :$i:BundleIsRelocatable" "$COMPONENT_PLIST" 2>/dev/null || true
    /usr/libexec/PlistBuddy -c "Add :$i:BundleIsRelocatable bool false" "$COMPONENT_PLIST"
done
pkgbuild --root "$STAGE" --component-plist "$COMPONENT_PLIST" --identifier "$IDENTIFIER" --version "$VERSION" \
    --install-location / --scripts "$ROOT/packaging/scripts" --ownership recommended "$COMPONENT"

# 배포 정의: 제목, macOS 15 이상, Intel(x86_64)만.
readonly DISTRIBUTION="$PKG_DIR/distribution.xml"
cat > "$DISTRIBUTION" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>VirtioVGA $VERSION</title>
    <options customize="never" require-scripts="true" hostArchitectures="x86_64"/>
    <allowed-os-versions><os-version min="$MIN_MACOS"/></allowed-os-versions>
    <welcome file="welcome.txt"/>
    <choices-outline><line choice="default"><line choice="$IDENTIFIER"/></line></choices-outline>
    <choice id="default"/>
    <choice id="$IDENTIFIER" visible="false"><pkg-ref id="$IDENTIFIER"/></choice>
    <pkg-ref id="$IDENTIFIER" version="$VERSION" onConclusion="RequireRestart">VirtioVGA-component.pkg</pkg-ref>
</installer-gui-script>
EOF
productbuild --distribution "$DISTRIBUTION" --resources "$ROOT/packaging/resources" --package-path "$PKG_DIR" "$PRODUCT"
rm -f "$COMPONENT"
# 내려받은 사람이 같은 폴더에서 `shasum -a 256 -c`로 확인할 수 있게 파일 이름만 적는다(절대 경로를 넣지 않는다).
(cd "$PKG_DIR" && shasum -a 256 "${PRODUCT:t}") | tee "$PRODUCT.sha256"
print "built $PRODUCT"
