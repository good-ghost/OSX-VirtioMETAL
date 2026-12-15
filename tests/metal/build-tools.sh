#!/bin/bash
# Metal 시험 도구 빌드 (P10·P11). 산출물: build/metal-tools/
set -euo pipefail

SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SRC_DIR/../.." && pwd)"
OUT_DIR="$ROOT/build/metal-tools"
# 배포 대상은 scripts/macos-target.sh 한 곳에 둔다(WI-28.005).
. "$ROOT/scripts/macos-target.sh"
DEPLOYMENT_TARGET="$VV_MACOS_MIN"

mkdir -p "$OUT_DIR"
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -std=c11 -Wall -Wextra -Werror -O1 -g \
    -framework IOKit \
    "$SRC_DIR/uc-fuzz.c" -o "$OUT_DIR/uc-fuzz"
echo "built $OUT_DIR/uc-fuzz"

# WI-11.001: Metal 장치 수와 번들 로드 여부 (AC-15 준비)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal \
    "$SRC_DIR/mtlcount.m" -o "$OUT_DIR/mtlcount"
echo "built $OUT_DIR/mtlcount"

# WI-11.002: 프로토콜 필수 메서드 중 _MTLDevice가 구현하지 않는 것 (런타임 메타데이터, NFR-020 v2.5)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal \
    "$SRC_DIR/protocol-gap.m" -o "$OUT_DIR/protocol-gap"
echo "built $OUT_DIR/protocol-gap"

# WI-11.002b: 라이브러리 생성 경로(소스·metallib)와 함수 비트코드 형식 (MU-09)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal \
    "$SRC_DIR/srclib.m" -o "$OUT_DIR/srclib"
echo "built $OUT_DIR/srclib"

# WI-11.003: 번들의 Vulkan 백엔드 생성·해제 반복 (설치 없이 build/VirtioMetal.bundle로 시험)
MESA_WORK="${VV_MESA_WORK:-$(dirname "$ROOT")/mesa-venus}"
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -isystem "$MESA_WORK/vk/include" \
    -framework Foundation \
    "$SRC_DIR/vkbackend.m" -o "$OUT_DIR/vkbackend"
echo "built $OUT_DIR/vkbackend"

# WI-27.001: Venus 장치의 원자 연산·subgroup 기능 조회(읽기만). mesa-venus의 Vulkan 로더에 링크한다.
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -std=c11 -Wall -Wextra -Werror -O1 -g \
    -isystem "$MESA_WORK/vk/include" -L "$MESA_WORK/vk/lib" -lvulkan -Wl,-rpath,"$MESA_WORK/vk/lib" \
    "$SRC_DIR/vkcaps.c" -o "$OUT_DIR/vkcaps"
echo "built $OUT_DIR/vkcaps"

# WI-11.004: MTLBuffer 저장 방식·거절·생성·해제 반복 뒤 자원 (설치한 번들로 시험)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal -framework IOKit -framework IOSurface \
    "$SRC_DIR/mtlbuffer.m" -o "$OUT_DIR/mtlbuffer"
echo "built $OUT_DIR/mtlbuffer"

# WI-11.005: 명령 큐·명령 버퍼 생명주기, 순서, 최대 수, 장치 손실 (설치한 번들로 시험)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal \
    "$SRC_DIR/mtlqueue.m" -o "$OUT_DIR/mtlqueue"
echo "built $OUT_DIR/mtlqueue"

# WI-11.006: blit 인코더 버퍼 복사·채우기를 CPU 기준과 비교 (설치한 번들로 시험)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal \
    "$SRC_DIR/mtlblit.m" -o "$OUT_DIR/mtlblit"
echo "built $OUT_DIR/mtlblit"

# WI-29.004: 자동 배치 MTLHeap(크기 계산, 할당 한도, 해제, 힙 자원의 렌더·복사)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal \
    "$SRC_DIR/mtlheap.m" -o "$OUT_DIR/mtlheap"
echo "built $OUT_DIR/mtlheap"

# WI-29.007: Shared 버퍼(write-combine 매핑)의 CPU 읽기 속도와 스트리밍 복사의 내용 확인 (설치한 번들로 시험)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O2 -g \
    -framework Foundation -framework Metal \
    "$SRC_DIR/mtlreadback.m" -o "$OUT_DIR/mtlreadback"
echo "built $OUT_DIR/mtlreadback"

# WI-29.007: 창을 계속 움직이는 부하(켬 조건의 창 이동 측정)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Cocoa \
    "$SRC_DIR/winmove.m" -o "$OUT_DIR/winmove"
echo "built $OUT_DIR/winmove"

# WI-29.008: 일반 앱이 쓰는 기능의 호환성 조사(기능마다 프로세스 하나)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal -framework MetalKit -framework CoreImage -framework CoreGraphics \
    -framework MetalPerformanceShaders -framework MetalPerformanceShadersGraph \
    "$SRC_DIR/mtlcompat.m" -o "$OUT_DIR/mtlcompat"
echo "built $OUT_DIR/mtlcompat"

# WI-29.009: 이벤트·fence·간접 명령·깊이 바이어스와 오류 알림
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal \
    "$SRC_DIR/mtlevent.m" -o "$OUT_DIR/mtlevent"
echo "built $OUT_DIR/mtlevent"

# WI-11.008: 번들 상태 카운터(REQ-103)가 작업 수와 맞는지 (설치한 번들로 시험, scripts/metal-stats.sh와 함께)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal \
    "$SRC_DIR/mtlstats.m" -o "$OUT_DIR/mtlstats"
echo "built $OUT_DIR/mtlstats"

# WI-11.007: compute 파이프라인·인코더로 기준 커널을 CPU 기준과 비교, 지원 밖 함수·사용 오류, T-15 (설치한 번들로 시험)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal \
    "$SRC_DIR/mtlcompute.m" -o "$OUT_DIR/mtlcompute"
echo "built $OUT_DIR/mtlcompute"

# WI-13.002: 망가뜨린 metallib에서 라이브러리·파이프라인 생성 (AC-17, 설치한 번들로 시험)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal \
    "$SRC_DIR/mtlfuzzlib.m" -o "$OUT_DIR/mtlfuzzlib"
echo "built $OUT_DIR/mtlfuzzlib"

# WI-13.002b: 번들의 metallib 사전 검사를 설치 없이 시험 (번들 소스를 같이 컴파일)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -I "$ROOT/bundle/src" \
    -framework Foundation -framework Metal \
    "$SRC_DIR/mtllibcheck.m" "$ROOT/bundle/src/VVMetalLibraryCheck.m" -o "$OUT_DIR/mtllibcheck"
echo "built $OUT_DIR/mtllibcheck"

# WI-13.003: 기준 커널 실행 시간(NFR-023). CPU 계산도 재므로 -O2로 빌드한다.
#   mtlbench: CPU와 Metal 번들(설치한 번들로), vkbench: 같은 SPIR-V를 Vulkan 로더 + Venus로 직접
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O2 -g \
    -framework Foundation -framework Metal \
    "$SRC_DIR/mtlbench.m" -o "$OUT_DIR/mtlbench"
echo "built $OUT_DIR/mtlbench"
xcrun -sdk macosx clang++ -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -std=c++17 -Wall -Wextra -Wno-missing-field-initializers -Werror -O2 -g \
    -isystem "$MESA_WORK/vk/include" -L "$MESA_WORK/vk/lib" -lvulkan \
    "$SRC_DIR/vkbench.cpp" -o "$OUT_DIR/vkbench"
echo "built $OUT_DIR/vkbench"

# WI-30.004: 거의 일이 없는 명령 버퍼의 왕복 시간(완료를 알아채는 지연)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal -framework CoreGraphics \
    "$SRC_DIR/mtllatency.m" -o "$OUT_DIR/mtllatency"
echo "built $OUT_DIR/mtllatency"

# WI-15.002: 샘플러·깊이 스텐실 상태 객체의 조합·거절·SPI 값, 샘플러 한도보다 많은 생성·해제 (설치한 번들로 시험)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal \
    "$SRC_DIR/mtlstate.m" -o "$OUT_DIR/mtlstate"
echo "built $OUT_DIR/mtlstate"

# WI-15.003: 텍스처 형식별 CPU 왕복, mip·slice·뷰, 텍스처 blit, mipmap 생성, IOSurface 텍스처 왕복 (설치한 번들로 시험)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal -framework IOSurface \
    "$SRC_DIR/mtltexture.m" -o "$OUT_DIR/mtltexture"
echo "built $OUT_DIR/mtltexture"

# WI-15.006: 렌더 파이프라인·렌더 패스·렌더 인코더(지우기, 단색, 보간, 텍스처 사각형, 혼합, 깊이, IOSurface 대상, 사용 오류)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal -framework IOSurface \
    "$SRC_DIR/mtlrender.m" -o "$OUT_DIR/mtlrender"
echo "built $OUT_DIR/mtlrender"

# WI-19.003: 같은 IOSurface 텍스처를 쓰는 명령 버퍼를 잇달아 커밋할 때 앞 결과가 남는지(잔상 조사)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal -framework IOSurface \
    "$SRC_DIR/mtlsurfaceseq.m" -o "$OUT_DIR/mtlsurfaceseq"
echo "built $OUT_DIR/mtlsurfaceseq"

# WI-20.006: Metal Performance Shaders 이미지 커널(WindowServer 창 효과 경로의 빠진 선택자 찾기)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal -framework MetalPerformanceShaders \
    "$SRC_DIR/mtlmps.m" -o "$OUT_DIR/mtlmps"
echo "built $OUT_DIR/mtlmps"

# WI-21.002: Core Animation(CARenderer)이 우리 장치에 그린 결과를 기준과 비교(WindowServer 렌더 결과 결함 재현)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal -framework QuartzCore -framework CoreGraphics -framework IOSurface \
    "$SRC_DIR/mtlcarender.m" -o "$OUT_DIR/mtlcarender"
echo "built $OUT_DIR/mtlcarender"

# WI-26.006: metallib의 함수마다 비트코드 꺼내기(셰이더 기능 조사, 출력은 저장소에 넣지 않음)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal \
    "$SRC_DIR/mtlfuncdump.m" -o "$OUT_DIR/mtlfuncdump"
echo "built $OUT_DIR/mtlfuncdump"

# WI-16.001: 변환 실패 진단(실패한 함수의 비트코드 남기기, debug 번들)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal \
    "$SRC_DIR/mtlfaildump.m" -o "$OUT_DIR/mtlfaildump"
echo "built $OUT_DIR/mtlfaildump"

# WI-18.001: 변환 감시(동시 변환, CPU 시간 한도, debug 번들의 시험 훅)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal \
    "$SRC_DIR/mtlguard.m" -o "$OUT_DIR/mtlguard"
echo "built $OUT_DIR/mtlguard"

# WI-14.003: QuartzCore(CALayer, CAMetalLayer, IOSurface contents) 관찰용 창 앱. 사용자 세션에서 `open`으로 띄우려고
# .app으로 묶고 ad-hoc 서명한다(SSH에서 실행 파일을 바로 띄우면 WindowServer에 연결되지 않을 수 있다).
CALAYER_APP="$OUT_DIR/MtlCALayer.app"
rm -rf "$CALAYER_APP"
mkdir -p "$CALAYER_APP/Contents/MacOS"
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework AppKit -framework Metal -framework QuartzCore -framework IOSurface \
    "$SRC_DIR/mtlcalayer.m" -o "$CALAYER_APP/Contents/MacOS/mtlcalayer"
cat > "$CALAYER_APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>local.virtiovga.mtlcalayer</string>
    <key>CFBundleExecutable</key><string>mtlcalayer</string>
    <key>CFBundleName</key><string>MtlCALayer</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>LSMinimumSystemVersion</key><string>$DEPLOYMENT_TARGET</string>
</dict>
</plist>
PLIST
codesign --force --sign - "$CALAYER_APP" >/dev/null
echo "built $CALAYER_APP"

# WI-27.004: Finder(LaunchServices)로 연 앱의 허용 목록 시험. `open build/metal-tools/MetalProbe.app`으로 실행한다.
# 일반 GUI 앱처럼 AppKit을 링크한다. macOS 13·14에서는 AppKit·CoreGraphics를 링크하지 않은 프로세스의
# MTLCreateSystemDefaultDevice가 nil이었다(MTLCopyAllDevices에는 장치가 있음, WI-28.010, METAL-ANALYSIS MA-125).
PROBE_APP="$OUT_DIR/MetalProbe.app"
rm -rf "$PROBE_APP"
mkdir -p "$PROBE_APP/Contents/MacOS"
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal -framework AppKit \
    "$SRC_DIR/mtlappprobe.m" -o "$PROBE_APP/Contents/MacOS/mtlappprobe"
cat > "$PROBE_APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>local.virtiovga.metalprobe</string>
    <key>CFBundleExecutable</key><string>mtlappprobe</string>
    <key>CFBundleName</key><string>MetalProbe</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSUIElement</key><true/>
    <key>LSMinimumSystemVersion</key><string>$DEPLOYMENT_TARGET</string>
</dict>
</plist>
PLIST
codesign --force --sign - "$PROBE_APP" >/dev/null
echo "built $PROBE_APP"

# WI-27.008: 깊이 텍스처 비교 표본·표본·읽기와 기울기 표본(converter/tests/fixtures/depth.metal)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal \
    "$SRC_DIR/mtlsample.m" -o "$OUT_DIR/mtlsample"
echo "built $OUT_DIR/mtlsample"

# WI-30.006: 앱이 쓰는 기능(BC 텍스처, 큐브 배열, 깊이 clamp, 선으로 채우기)의 기준값 비교
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal \
    "$SRC_DIR/mtlfeature.m" -o "$OUT_DIR/mtlfeature"
echo "built $OUT_DIR/mtlfeature"

# WI-27.009: Metal 비공개·공개 인터페이스의 런타임 메타데이터(빌드끼리 비교, tests/metal/iface-compare.py)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal \
    "$SRC_DIR/mtlifacedump.m" -o "$OUT_DIR/mtlifacedump"
echo "built $OUT_DIR/mtlifacedump"

# WI-29.002: 선택자를 구현한 클래스·선언한 프로토콜과 형식(새 macOS의 WindowServer가 부르는 선택자 확인)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal -framework QuartzCore \
    "$SRC_DIR/mtlselfind.m" -o "$OUT_DIR/mtlselfind"
echo "built $OUT_DIR/mtlselfind"

# WI-29.010: 나누어떨어지지 않는 격자와 파이프라인 인자 정보(reflection)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal \
    "$SRC_DIR/mtlgrid.m" -o "$OUT_DIR/mtlgrid"
echo "built $OUT_DIR/mtlgrid"

# WI-29.010b: 변환기가 새로 받는 셰이더(포인터, 상수 배열, 배열·큐브 텍스처, 모으기, 깊이 출력)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal \
    "$SRC_DIR/mtlreach.m" -o "$OUT_DIR/mtlreach"
echo "built $OUT_DIR/mtlreach"

# WI-29.010b: MPSGraph·MPS 행렬 연산
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework Foundation -framework Metal -framework MetalPerformanceShaders -framework MetalPerformanceShadersGraph \
    "$SRC_DIR/mtlgraph.m" -o "$OUT_DIR/mtlgraph"
echo "built $OUT_DIR/mtlgraph"

# WI-29.004b: 효과가 있는 창을 하나씩 띄워 WindowServer가 견디는지 보는 도구(자동 회귀에는 넣지 않음)
xcrun -sdk macosx clang -arch x86_64 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
    -fobjc-arc -Wall -Wextra -Werror -O1 -g \
    -framework AppKit -framework CoreImage -framework QuartzCore \
    "$SRC_DIR/wslayers.m" -o "$OUT_DIR/wslayers"
echo "built $OUT_DIR/wslayers"
