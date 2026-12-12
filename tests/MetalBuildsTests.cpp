// 번들의 macOS 빌드 목록 판단 (WI-28.007, REQ-128, Q-30). 번들의 VVMetalBuilds.h를 그대로 시험한다.
#include "TestMain.hpp"

#include "../bundle/src/VVMetalBuilds.h"

VV_TEST(metalBuilds_supportedListHasFourBuilds)
{
    for (const char *build : {"22H730", "23J631", "24H241", "25G342"}) {
        VV_EXPECT(VVMetalBuildInList(VV_METAL_SUPPORTED_BUILDS, build));
    }
    VV_EXPECT(!VVMetalBuildInList(VV_METAL_SUPPORTED_BUILDS, "24H999"));
    VV_EXPECT(!VVMetalBuildInList(VV_METAL_SUPPORTED_BUILDS, "24G90"));
}

VV_TEST(metalBuilds_windowServerOnlyTestedBuilds)
{
    // Q-30 결정 C: 켬 조건 시험을 통과한 빌드만. 지금은 24H241.
    VV_EXPECT(VVMetalBuildInList(VV_METAL_WINDOWSERVER_BUILDS, "24H241"));
    VV_EXPECT(!VVMetalBuildInList(VV_METAL_WINDOWSERVER_BUILDS, "25G342"));
    VV_EXPECT(!VVMetalBuildInList(VV_METAL_WINDOWSERVER_BUILDS, "22H730"));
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
