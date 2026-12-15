// 번들의 macOS 빌드 목록 판단 (WI-28.007, REQ-128, Q-30). 번들의 VVMetalBuilds.h를 그대로 시험한다.
#include "TestMain.hpp"

#include "../bundle/src/VVMetalBuilds.h"

VV_TEST(metalBuilds_supportedListHasTestedBuilds)
{
    for (const char *build : {"22H730", "23J631", "24H241", "24H326", "25G342", "25G429"}) {
        VV_EXPECT(VVMetalBuildInList(VV_METAL_SUPPORTED_BUILDS, build));
    }
    VV_EXPECT(!VVMetalBuildInList(VV_METAL_SUPPORTED_BUILDS, "24H999"));
    VV_EXPECT(!VVMetalBuildInList(VV_METAL_SUPPORTED_BUILDS, "24G90"));
}

VV_TEST(metalBuilds_windowServerOnlyTestedBuilds)
{
    // Q-30 결정 C: 켬 조건 시험을 통과한 빌드만. 26(25G342·25G429)은 WindowServer 충돌이 남아 넣지 않는다(WI-29.004, MA-130, WI-30.012).
    for (const char *build : {"22H730", "23J631", "24H241", "24H326"}) {
        VV_EXPECT(VVMetalBuildInList(VV_METAL_WINDOWSERVER_BUILDS, build));
        VV_EXPECT(VVMetalWindowServerBuildAllowed(build, false, false));
    }
    VV_EXPECT(!VVMetalBuildInList(VV_METAL_WINDOWSERVER_BUILDS, "25G342"));
    VV_EXPECT(!VVMetalBuildInList(VV_METAL_WINDOWSERVER_BUILDS, "25G429"));
}

VV_TEST(metalBuilds_windowServerTestMarkerOnlyInDebug)
{
    // WI-29.001: 목록 밖 빌드는 디버그 번들 + 시험 표시일 때만. 목록 안 빌드는 표시와 관계없이 허용.
    VV_EXPECT(!VVMetalWindowServerBuildAllowed("25G342", false, false));
    VV_EXPECT(!VVMetalWindowServerBuildAllowed("25G342", false, true));
    VV_EXPECT(!VVMetalWindowServerBuildAllowed("25G342", true, false));
    VV_EXPECT(VVMetalWindowServerBuildAllowed("25G342", true, true));
    VV_EXPECT(VVMetalWindowServerBuildAllowed("24H241", false, false));
    VV_EXPECT(VVMetalWindowServerBuildAllowed("24H241", true, false));
}

VV_TEST(metalBuilds_wholeWordsOnly)
{
    VV_EXPECT(!VVMetalBuildInList("24H241 25G342", "24H24"));
    VV_EXPECT(!VVMetalBuildInList("24H241 25G342", "4H241"));
    VV_EXPECT(!VVMetalBuildInList("24H241 25G342", "24H241 "));
    VV_EXPECT(!VVMetalBuildInList("24H241", ""));
    VV_EXPECT(VVMetalBuildInList("  24H241  25G342 ", "25G342"));
    VV_EXPECT(!VVMetalBuildInList("", "24H241"));
}
