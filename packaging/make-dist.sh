#!/bin/zsh
# 배포 묶음을 만듭니다 (WI-26.010, REQ-124). 결과: build/dist/OSX-VirtioMETAL-<버전>/ 와 같은 이름의 .zip, .zip.sha256
#
# 묶음에 넣는 것:
#   VirtioVGA-<버전>.pkg       packaging/build-pkg.sh 결과(kext, 보조 kext, 설정 스크립트, 설정 패널, 에이전트, 제거 스크립트)
#   VirtioMetal.bundle         scripts/build-bundle.sh release 결과
#   metal-bundle.sh            번들 설치·제거(옆의 번들을 쓰는 배포 모드)
#   README-INSTALL.md·.en.md   설치 안내(packaging/dist/, @VERSION@을 버전으로 바꿈)
#   LICENSE, THIRD-PARTY-NOTICES.txt
#   SHA256SUMS                 묶음 안 모든 파일의 SHA-256
#
# 검사(하나라도 걸리면 실패): 번들 서명, Apple 셰이더·비트코드·디버그 기호 파일(.metallib .air .bc .dSYM) 없음,
# 묶음과 패키지 안의 모든 파일에 이 머신의 사용자 이름·홈 경로·호스트 이름 문자열 없음.
# 릴리스에 첨부할지는 WI-26.009 결정(지금은 첨부하지 않음)을 따릅니다. 이 스크립트는 만들고 검사만 합니다.
#
# 사용: packaging/make-dist.sh [--no-build]   (--no-build: 이미 만든 build/ 결과를 씀)
# 종료 코드: 0 = 묶음과 검사 통과, 1 = 빌드·검사 실패, 2 = 사용법 오류.
set -euo pipefail

readonly ROOT=${0:A:h:h}
readonly OUT_DIR="$ROOT/build/dist"
readonly NAME_PREFIX="OSX-VirtioMETAL"
readonly BUNDLE_NAME="VirtioMetal.bundle"
# 묶음에 들어가면 안 되는 파일 확장자: Apple 셰이더(metallib, air, 비트코드)와 빌드 경로가 든 디버그 기호
readonly -a FORBIDDEN_PATTERNS=('*.metallib' '*.air' '*.bc' '*.dSYM')

die() { print "make-dist: $*" >&2; exit 1; }

build=1
case "${1:-}" in
    "") ;;
    --no-build) build=0 ;;
    *) print "사용: packaging/make-dist.sh [--no-build]" >&2; exit 2 ;;
esac

readonly VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$ROOT/kext/Info.plist")
readonly NAME="$NAME_PREFIX-$VERSION"
readonly DIST="$OUT_DIR/$NAME"
readonly PKG="$ROOT/build/pkg/VirtioVGA-$VERSION.pkg"
readonly BUNDLE="$ROOT/build/$BUNDLE_NAME"
readonly NOTICES="$ROOT/build/THIRD-PARTY-NOTICES.txt"

if (( build )); then
    "$ROOT/scripts/build-bundle.sh" release || die "번들 빌드 실패"
    "$ROOT/packaging/build-pkg.sh" || die "패키지 빌드 실패"
fi
for f in $PKG $BUNDLE $NOTICES; do
    [[ -e $f ]] || die "$f 가 없습니다(--no-build 없이 실행하거나 빌드를 먼저 합니다)"
done

rm -rf "$DIST" "$OUT_DIR/$NAME.zip" "$OUT_DIR/$NAME.zip.sha256"
mkdir -p "$DIST"
ditto --norsrc --noextattr "$PKG" "$DIST/${PKG:t}"
ditto --norsrc --noextattr "$BUNDLE" "$DIST/$BUNDLE_NAME"
# metal-bundle.sh는 묶음에 혼자 들어가 빌드 목록을 직접 둔다. 공용 값과 같은지 확인한다(WI-28.007).
. "$ROOT/scripts/macos-target.sh"
grep -q "^readonly TARGET_BUILDS=\"$VV_METAL_BUILDS\"$" "$ROOT/scripts/metal-bundle.sh" \
    || die "scripts/metal-bundle.sh의 TARGET_BUILDS가 scripts/macos-target.sh의 VV_METAL_BUILDS($VV_METAL_BUILDS)와 다릅니다"
ditto --norsrc --noextattr "$ROOT/scripts/metal-bundle.sh" "$DIST/metal-bundle.sh"
chmod 755 "$DIST/metal-bundle.sh"
ditto --norsrc --noextattr "$ROOT/LICENSE" "$DIST/LICENSE"
ditto --norsrc --noextattr "$NOTICES" "$DIST/THIRD-PARTY-NOTICES.txt"
for guide in README-INSTALL.md README-INSTALL.en.md; do
    sed "s/@VERSION@/$VERSION/g" "$ROOT/packaging/dist/$guide" > "$DIST/$guide"
done

# --- 검사 ---
codesign --verify --strict "$DIST/$BUNDLE_NAME" || die "번들 서명 확인 실패"
for pattern in $FORBIDDEN_PATTERNS; do
    found=$(find "$DIST" -name "$pattern" | head -1)
    [[ -z $found ]] || die "들어가면 안 되는 파일: ${found#$DIST/}"
done
# 패키지는 펼쳐서 안의 파일까지 본다
readonly EXPANDED=$(mktemp -d)
trap 'rm -rf "$EXPANDED"' EXIT
pkgutil --expand-full "$DIST/${PKG:t}" "$EXPANDED/pkg" >/dev/null || die "패키지를 펼치지 못했습니다"
for pattern in $FORBIDDEN_PATTERNS; do
    found=$(find "$EXPANDED/pkg" -name "$pattern" | head -1)
    [[ -z $found ]] || die "패키지에 들어가면 안 되는 파일: ${found#$EXPANDED/pkg/}"
done
# 이 머신의 사용자 이름·홈 경로·호스트 이름(값을 저장소에 적지 않으려고 실행할 때 읽는다)
readonly -a PRIVATE=("$HOME" "$USER" "$(scutil --get LocalHostName 2>/dev/null || hostname -s)")
leaks=0
while IFS= read -r -d '' file; do
    for word in $PRIVATE; do
        [[ -n $word ]] || continue
        if LC_ALL=C grep -a -q -F -- "$word" "$file"; then
            print "개인 정보 문자열 발견: ${file#$EXPANDED/} (${#word}글자 값)" >&2
            leaks=1
        fi
    done
done < <(find "$DIST" "$EXPANDED/pkg" -type f -print0)
(( leaks == 0 )) || die "개인 정보 문자열이 있어 묶음을 만들지 않습니다"

# --- 해시와 zip ---
(cd "$DIST" && find . -type f ! -name SHA256SUMS | sed 's|^\./||' | LC_ALL=C sort | while IFS= read -r f; do shasum -a 256 "$f"; done > SHA256SUMS)
(cd "$OUT_DIR" && ditto -c -k --norsrc --keepParent "$NAME" "$NAME.zip" && shasum -a 256 "$NAME.zip" > "$NAME.zip.sha256")

print "묶음: $DIST ($(find "$DIST" -type f | wc -l | tr -d ' ')개 파일)"
print "zip: $OUT_DIR/$NAME.zip ($(stat -f %z "$OUT_DIR/$NAME.zip") bytes)"
cat "$OUT_DIR/$NAME.zip.sha256"
