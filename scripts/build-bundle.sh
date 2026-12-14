#!/usr/bin/env bash
# Metal 번들을 빌드한다 (WI-11.001, METAL-DESIGN §3.1).
#   build/VirtioMetal.bundle         /Library/GPUBundles에 설치할 번들 (ad-hoc 서명)
#   build/VirtioMetal.bundle.dSYM    디버그 심볼 (번들 밖에 둔다. 설치할 때는 번들만 복사한다)
#
# 셰이더 변환기(libvvair2spv와 LLVM 정적 라이브러리, METAL-DESIGN §5)를 번들 바이너리에 정적으로 링크한다(WI-11.007).
# converter/build.sh --bundle-lib로 만든다(macOS는 converter/llvm/build-llvm.sh의 LLVM이 먼저 있어야 함).
# 번들에는 Mesa Venus ICD를 Contents/Frameworks/libvulkan_virtio.dylib로 넣는다(METAL-DESIGN §3.4, WI-11.003).
# ICD와 Vulkan 헤더는 mesa/build.sh·mesa/build-tools.sh가 만든 작업 폴더(VV_MESA_WORK, 기본: 저장소 옆 mesa-venus)에서
# 가져온다. ICD는 번들 설정과 무관하게 release를 쓴다(debug ICD에는 빌드 경로가 남는다).
#
# 버전은 kext/Info.plist의 값을 그대로 쓴다. kext와 번들은 함께 바뀌므로 출처를 하나로 둔다.
# 이름(VirtioMetal)과 진입 클래스(VVMetalDevice)는 커널 서비스가 공개하는 MetalPluginName·MetalPluginClassName
# (kext/include/vv/MetalPolicy.hpp)과 같아야 한다. 다르면 Metal이 번들을 찾지 못하므로 빌드에서 확인한다.
#
# 사용법: scripts/build-bundle.sh [debug|release]   (기본 debug)
# 종료 코드: 0 = 성공, 그 외 = 컴파일·서명 실패 또는 산출물 검사 실패.
set -euo pipefail

readonly ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly CONFIG="${1:-debug}"
readonly ARCH="x86_64"
# 배포 대상은 scripts/macos-target.sh 한 곳에 둔다(WI-28.005).
. "$ROOT/scripts/macos-target.sh"
readonly DEPLOYMENT_TARGET="$VV_MACOS_MIN"   # NFR-008, REQ-128
readonly NAME="VirtioMetal"
readonly PRINCIPAL_CLASS="VVMetalDevice"
readonly SRC_DIR="$ROOT/bundle/src"
readonly INFO_TEMPLATE="$ROOT/bundle/Info.plist"
readonly POLICY_HEADER="$ROOT/kext/include/vv/MetalPolicy.hpp"
readonly BUILD_DIR="$ROOT/build"
readonly BUNDLE="$BUILD_DIR/$NAME.bundle"
readonly DSYM="$BUILD_DIR/$NAME.bundle.dSYM"
readonly OBJ_DIR="$BUILD_DIR/obj/$CONFIG/$NAME"
readonly MESA_WORK="${VV_MESA_WORK:-$(dirname "$ROOT")/mesa-venus}"
readonly ICD_SRC="$MESA_WORK/out/release/libvulkan_virtio.dylib"
readonly VULKAN_INCLUDE="$MESA_WORK/vk/include"
# Mesa 라이선스(MIT, NFR-021). 번들에 고지로 넣는다.
readonly MESA_LICENSE="$MESA_WORK/src/vvideo/docs/license.rst"
readonly CONVERTER_LIB_DIR="$BUILD_DIR/converter-lib"
# LLVM 라이선스(Apache-2.0 WITH LLVM-exception, NFR-021, METAL-DESIGN §7.1). converter/llvm/build-llvm.sh가 out에 둔다.
readonly LLVM_LICENSE="${VV_LLVM_WORK:-$(dirname "$ROOT")/llvm-air}/out/LICENSE.TXT"

die() { echo "build-bundle: $*" >&2; exit 1; }

case "$CONFIG" in
  debug)   OPT_FLAGS=(-O0 -g -DVV_DEBUG=1) ;;
  release) OPT_FLAGS=(-Os -g) ;;
  *) die "unknown config: $CONFIG (debug|release)" ;;
esac

# 빌드 목록이 scripts/macos-target.sh와 같은지 확인한다(WI-28.007).
readonly BUILDS_HEADER="$SRC_DIR/VVMetalBuilds.h"
grep -q "^#define VV_METAL_SUPPORTED_BUILDS \"$VV_METAL_BUILDS\"$" "$BUILDS_HEADER" || die "$BUILDS_HEADER 의 VV_METAL_SUPPORTED_BUILDS가 VV_METAL_BUILDS($VV_METAL_BUILDS)와 다릅니다"
grep -q "^#define VV_METAL_WINDOWSERVER_BUILDS \"$VV_METAL_WS_BUILDS\"$" "$BUILDS_HEADER" || die "$BUILDS_HEADER 의 VV_METAL_WINDOWSERVER_BUILDS가 VV_METAL_WS_BUILDS($VV_METAL_WS_BUILDS)와 다릅니다"

# 커널 서비스가 공개하는 이름과 번들 이름·진입 클래스가 같은지 확인한다(REQ-091).
grep -q "kMetalPluginName = \"$NAME\"" "$POLICY_HEADER" || die "$POLICY_HEADER 의 kMetalPluginName이 $NAME 가 아닙니다"
grep -q "kMetalPluginClassName = \"$PRINCIPAL_CLASS\"" "$POLICY_HEADER" || die "$POLICY_HEADER 의 kMetalPluginClassName이 $PRINCIPAL_CLASS 가 아닙니다"

[ -f "$ICD_SRC" ] || die "$ICD_SRC 가 없습니다. mesa/build.sh release를 먼저 실행합니다(docs/VULKAN.md §3)"
[ -f "$VULKAN_INCLUDE/vulkan/vulkan.h" ] || die "$VULKAN_INCLUDE 에 Vulkan 헤더가 없습니다. mesa/build-tools.sh를 먼저 실행합니다"
[ -f "$MESA_LICENSE" ] || die "$MESA_LICENSE 가 없습니다. mesa/build.sh release를 먼저 실행합니다"
[ -f "$LLVM_LICENSE" ] || die "$LLVM_LICENSE 가 없습니다. converter/llvm/build-llvm.sh를 먼저 실행합니다"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$ROOT/kext/Info.plist")"
readonly VERSION
SDK="$(xcrun --sdk macosx --show-sdk-path)"
CLANG="$(xcrun --find clang)"
readonly SDK CLANG

"$ROOT/converter/build.sh" --bundle-lib
[ -f "$CONVERTER_LIB_DIR/libvvair2spv.a" ] || die "converter/build.sh --bundle-lib 가 라이브러리를 만들지 않았습니다"
converter_libs=()
while IFS= read -r line; do
  [ -n "$line" ] && converter_libs+=("$line")
done < "$CONVERTER_LIB_DIR/link-libs.txt"

rm -rf "$BUNDLE" "$DSYM" "$OBJ_DIR"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Frameworks" "$BUNDLE/Contents/Resources" "$OBJ_DIR"

# 디버그 정보와 __FILE__에 들어가는 절대 경로를 저장소 기준 상대 경로로 바꾼다. 산출물에 개인 경로를 남기지 않기 위해서다.
PREFIX_FLAGS=(-ffile-prefix-map="$ROOT"=. -ffile-prefix-map="$MESA_WORK"=mesa-venus -fdebug-compilation-dir=.)
objects=()
for src in "$SRC_DIR"/*.m; do
  obj="$OBJ_DIR/$(basename "$src").o"
  "$CLANG" -arch "$ARCH" -mmacosx-version-min="$DEPLOYMENT_TARGET" -isysroot "$SDK" \
    -fobjc-arc -Wall -Wextra -Werror "${OPT_FLAGS[@]}" "${PREFIX_FLAGS[@]}" \
    -isystem "$VULKAN_INCLUDE" -I "$ROOT/converter/include" \
    -c "$src" -o "$obj"
  objects+=("$obj")
done

# 링크 디버그 맵(N_OSO)은 오브젝트 파일 경로를 담는다. dSYM을 만든 뒤 strip -S로 바이너리에서 지운다.
"$CLANG" -arch "$ARCH" -mmacosx-version-min="$DEPLOYMENT_TARGET" -isysroot "$SDK" \
  -bundle -fobjc-arc -framework Foundation -framework Metal -framework IOKit -framework IOSurface \
  "${objects[@]}" "$CONVERTER_LIB_DIR/libvvair2spv.a" "${converter_libs[@]}" -lc++ -o "$BUNDLE/Contents/MacOS/$NAME"
"$(xcrun --find dsymutil)" "$BUNDLE/Contents/MacOS/$NAME" -o "$DSYM"
"$(xcrun --find strip)" -S "$BUNDLE/Contents/MacOS/$NAME"

# VVBuildConfiguration(debug|release)은 metal-ws.sh의 시험용 켜기가 디버그 번들인지 볼 때 쓴다(WI-29.001).
sed -e "s/@VERSION@/$VERSION/g" -e "s/@MIN_MACOS@/$DEPLOYMENT_TARGET/g" -e "s/@CONFIG@/$CONFIG/g" "$INFO_TEMPLATE" > "$BUNDLE/Contents/Info.plist"
cp "$ICD_SRC" "$BUNDLE/Contents/Frameworks/libvulkan_virtio.dylib"
cp "$MESA_LICENSE" "$BUNDLE/Contents/Resources/MESA-LICENSE.rst"
cp "$LLVM_LICENSE" "$BUNDLE/Contents/Resources/LLVM-LICENSE.TXT"
# 바이너리 배포에 필요한 고지 전문(Mesa·LLVM과 그 안 제3자 코드, 이 프로젝트의 MIT). scripts/make-notices.sh
"$ROOT/scripts/make-notices.sh"
cp "$BUILD_DIR/THIRD-PARTY-NOTICES.txt" "$BUNDLE/Contents/Resources/THIRD-PARTY-NOTICES.txt"
plutil -lint -s "$BUNDLE/Contents/Info.plist"

# 안쪽 코드부터 서명한다(번들 서명은 Contents/Frameworks의 서명을 확인한다).
codesign --force --sign - --timestamp=none "$BUNDLE/Contents/Frameworks/libvulkan_virtio.dylib"
codesign --force --sign - --timestamp=none "$BUNDLE"
codesign --verify --strict "$BUNDLE"

# 산출물 검사: 진입 클래스가 들어 있고, 사용자 이름·홈 경로·호스트 이름이 없어야 한다.
# nm 출력을 먼저 받아 둔다. "nm | grep -q"는 grep이 먼저 끝나면 nm이 SIGPIPE로 끝나 pipefail에서 실패로 판정된다.
bundle_symbols="$(nm -U "$BUNDLE/Contents/MacOS/$NAME")"
grep -q "_OBJC_CLASS_\$_$PRINCIPAL_CLASS" <<<"$bundle_symbols" || die "진입 클래스 $PRINCIPAL_CLASS 가 바이너리에 없습니다"
icd_symbols="$(nm -gU "$BUNDLE/Contents/Frameworks/libvulkan_virtio.dylib")"
grep -q "_vk_icdGetInstanceProcAddr" <<<"$icd_symbols" || die "ICD 진입점이 없습니다"
personal_pattern="$(id -un)|/Users/[A-Za-z]|/home/[A-Za-z]|$(scutil --get LocalHostName 2>/dev/null || hostname -s)"
if grep -rlaE "$personal_pattern" "$BUNDLE" >/dev/null; then
  grep -rlaE "$personal_pattern" "$BUNDLE" >&2
  die "산출물에 개인 경로·이름이 남아 있습니다"
fi

echo "built $BUNDLE (local.virtiovga.$NAME $VERSION, $CONFIG)"
