# 지원하는 가장 낮은 macOS(배포 대상)와 커널. 빌드 스크립트가 모두 이 파일을 읽는다(WI-28.005, REQ-128, NFR-008).
# sh·bash·zsh에서 `. scripts/macos-target.sh`로 읽는다. 값을 바꾸면 아래 두 곳도 맞춰야 하며, 빌드가 검사한다.
#   kext/Info.plist·kext-helper/Info.plist의 OSBundleLibraries com.apple.kpi.* 버전(커널 주 버전, scripts/build.sh)
#   packaging/opencore-setup.sh의 MIN_KERNEL(pkg 없이 저장소에서도 그대로 실행되므로 값을 직접 둠, packaging/build-pkg.sh)
# Metal 번들이 장치를 만드는 빌드와 WindowServer 합성을 허용하는 빌드(WI-28.007). 아래 세 곳도 같은 값이어야 하며 빌드가 검사한다.
#   bundle/src/VVMetalBuilds.h의 VV_METAL_SUPPORTED_BUILDS·VV_METAL_WINDOWSERVER_BUILDS(scripts/build-bundle.sh)
#   scripts/metal-bundle.sh의 TARGET_BUILDS(배포 묶음에 혼자 들어감, packaging/make-dist.sh)
#   packaging/metal-ws.sh의 WS_BUILDS(pkg가 그대로 설치, packaging/build-pkg.sh)
VV_MACOS_MIN=13.0      # macOS 13 Ventura(13.7.8 22H730)부터. REQUIREMENT REQ-128, Q-05 v4.15
VV_KERNEL_MIN=22.0.0   # Darwin 22 = macOS 13
VV_METAL_BUILDS="22H730 23J631 24H241 24H326 25G342 25G429"  # 13.7.8, 14.8.9, 15.8.3, 15.8.4, 26.7.3, 26.7.4 (REQ-128, MA-114·120·121, WI-30.012)
VV_METAL_WS_BUILDS="22H730 23J631 24H241 24H326"  # Q-30 결정 C: 켬 조건 시험을 통과한 빌드만(13·14는 WI-29.004, MA-130, 15.8.4는 WI-30.012)
