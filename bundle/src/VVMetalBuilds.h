// 번들이 장치를 만드는 macOS 빌드 목록 (WI-28.007, REQ-128, NFR-022, Q-30).
// 판단에 쓰는 순수 함수만 둔다. 번들(VVMetalPolicy.m)과 단위 시험(tests/MetalBuildsTests.cpp)이 같은 코드를 쓴다.
// 목록 값은 scripts/macos-target.sh의 VV_METAL_BUILDS·VV_METAL_WS_BUILDS와 같아야 한다(scripts/build-bundle.sh가 확인).
#ifndef VV_METAL_BUILDS_H
#define VV_METAL_BUILDS_H

#include <stdbool.h>
#include <string.h>

// 비공개 인터페이스를 확인한 빌드(MA-114·120·121): macOS 13.7.8, 14.8.9, 15.8.3, 26.7.3 (x86_64). 공백으로 나눈다.
#define VV_METAL_SUPPORTED_BUILDS "22H730 23J631 24H241 24H326 25G342 25G429"
// WindowServer 합성(켬 조건)을 허용하는 빌드(Q-30 결정 C: 빌드별 켬 조건 시험을 통과한 빌드만). 시험을 통과하면 늘린다.
#define VV_METAL_WINDOWSERVER_BUILDS "22H730 23J631 24H241 24H326"

// 켬 조건 시험 표시 파일(WI-29.001, REQ-130). 디버그 번들에서만 뜻이 있고, root 소유 일반 파일이어야 한다.
// packaging/metal-ws.sh의 TEST_MARKER와 같아야 한다(`on --test`가 만들고 `off`가 지움).
#define VV_METAL_WS_TEST_MARKER_PATH "/private/var/tmp/vvmetal-ws-test"

// 공백으로 나눈 목록 list에 build가 낱말로 있는지(부분 일치는 아님). 빈 build는 없음으로 본다.
static inline bool VVMetalBuildInList(const char *list, const char *build)
{
    const size_t length = strlen(build);
    if (length == 0) {
        return false;
    }
    const char *p = list;
    while (*p != '\0') {
        while (*p == ' ') {
            p++;
        }
        const char *end = p;
        while (*end != '\0' && *end != ' ') {
            end++;
        }
        if ((size_t)(end - p) == length && strncmp(p, build, length) == 0) {
            return true;
        }
        p = end;
    }
    return false;
}

// 이 빌드의 WindowServer에 합성을 허용하는지(Q-30 C, WI-29.001). 목록에 있거나, 디버그 번들이고 시험 표시가 있을 때.
// release 번들은 시험 표시를 보지 않는다(목록 밖 빌드의 켬 조건 시험은 디버그 번들로만, R-29).
static inline bool VVMetalWindowServerBuildAllowed(const char *build, bool debugBundle, bool testMarkerPresent)
{
    return VVMetalBuildInList(VV_METAL_WINDOWSERVER_BUILDS, build) || (debugBundle && testMarkerPresent);
}

#endif
