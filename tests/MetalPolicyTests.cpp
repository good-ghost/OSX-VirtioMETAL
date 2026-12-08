#include "TestMain.hpp"

#include <cstring>

#include "vv/MetalPolicy.hpp"
#include "vv/RenderApi.h"

namespace m = vv::metal;

VV_TEST(metal_decision_offByDefault)
{
    VV_EXPECT(m::decideMetal(false, false) == m::MetalDecision::NotRequested);
    VV_EXPECT(m::decideMetal(false, true) == m::MetalDecision::NotRequested);
}

VV_TEST(metal_decision_needsRender)
{
    VV_EXPECT(m::decideMetal(true, false) == m::MetalDecision::RenderUnavailable);
    VV_EXPECT(m::decideMetal(true, true) == m::MetalDecision::Publish);
}

VV_TEST(metal_decision_names)
{
    VV_EXPECT(std::strcmp(m::metalDecisionName(m::MetalDecision::Publish), "published") == 0);
    VV_EXPECT(std::strcmp(m::metalDecisionName(m::MetalDecision::NotRequested), "not-requested") == 0);
    VV_EXPECT(std::strcmp(m::metalDecisionName(m::MetalDecision::RenderUnavailable), "render-unavailable") == 0);
}

VV_TEST(metal_constants_matchDesign)
{
    // 번들 이름과 진입 클래스는 METAL-DESIGN §2·§3.1과 같아야 한다(번들과 따로 바뀌면 장치를 못 찾는다).
    VV_EXPECT(std::strcmp(m::kMetalPluginName, "VirtioMetal") == 0);
    VV_EXPECT(std::strcmp(m::kMetalPluginClassName, "VVMetalDevice") == 0);
    VV_EXPECT(std::strcmp(m::kMetalBootArg, "vvideo_metal") == 0);
}

VV_TEST(metal_windowServer_needsPublishAndRequest)
{
    VV_EXPECT(m::allowWindowServer(m::MetalDecision::Publish, true));
    VV_EXPECT(!m::allowWindowServer(m::MetalDecision::Publish, false));
    VV_EXPECT(!m::allowWindowServer(m::MetalDecision::NotRequested, true));
    VV_EXPECT(!m::allowWindowServer(m::MetalDecision::RenderUnavailable, true));
    // 번들이 같은 이름을 읽는다(bundle/src/VVMetalPolicy.m). 따로 바뀌면 켬 조건이 동작하지 않는다.
    VV_EXPECT(std::strcmp(m::kWindowServerBootArg, "vvideo_metal_ws") == 0);
    VV_EXPECT(std::strcmp(m::kWindowServerAllowedKey, "VVMetalWindowServer") == 0);
}

VV_TEST(metal_windowServer_renderAccessOnlyForItsAccount)
{
    VV_EXPECT(m::renderAccessForWindowServer(true, m::kWindowServerUid));
    VV_EXPECT(!m::renderAccessForWindowServer(false, m::kWindowServerUid));
    VV_EXPECT(!m::renderAccessForWindowServer(true, 0));
    VV_EXPECT(!m::renderAccessForWindowServer(true, 501));
    VV_EXPECT(m::kWindowServerUid == 88);
}

VV_TEST(metal_acceleratorVenusType_doesNotOverlapObservedTypes)
{
    // WindowServer는 type 0·4, MTLIOAccelDevice는 type 5를 연다(MA-22·23). Venus 연결은 이것들과 겹치면 안 된다.
    VV_EXPECT(kVVRenderAcceleratorConnectionType > 5);
    VV_EXPECT(std::strcmp(kVVRenderAcceleratorServiceClass, "VVMetalAccelerator") == 0);
}

VV_TEST(metal_refusals_countByType)
{
    m::RefusalCounts counts;
    m::countRefusal(counts, 0);
    m::countRefusal(counts, 4);
    m::countRefusal(counts, 4);
    m::countRefusal(counts, 5);
    VV_EXPECT(counts.byType[0] == 1);
    VV_EXPECT(counts.byType[4] == 2);
    VV_EXPECT(counts.byType[5] == 1);
    VV_EXPECT(counts.other == 0);
    VV_EXPECT(counts.total == 4);
}

VV_TEST(metal_refusals_boundaryTypes)
{
    m::RefusalCounts counts;
    m::countRefusal(counts, m::kTrackedUserClientTypes - 1);
    m::countRefusal(counts, m::kTrackedUserClientTypes);
    m::countRefusal(counts, UINT32_MAX);
    VV_EXPECT(counts.byType[m::kTrackedUserClientTypes - 1] == 1);
    VV_EXPECT(counts.other == 2);
    VV_EXPECT(counts.total == 3);
}

VV_TEST(metal_refusals_saturate)
{
    m::RefusalCounts counts;
    counts.byType[0] = UINT32_MAX - 1;
    counts.total = UINT32_MAX - 1;
    m::countRefusal(counts, 0);
    m::countRefusal(counts, 0);
    VV_EXPECT(counts.byType[0] == UINT32_MAX);
    VV_EXPECT(counts.total == UINT32_MAX);
}

VV_TEST(metal_review_keepsWhenHealthy)
{
    VV_EXPECT(m::reviewMetal(false, false, false) == m::MetalReview::Keep);
    VV_EXPECT(m::reviewMetal(false, true, false) == m::MetalReview::Keep);
    VV_EXPECT(m::reviewMetal(true, false, true) == m::MetalReview::Keep);
}

VV_TEST(metal_review_withdraws)
{
    VV_EXPECT(m::reviewMetal(true, true, true) == m::MetalReview::WithdrawGivenUp);
    VV_EXPECT(m::reviewMetal(true, true, false) == m::MetalReview::WithdrawGivenUp);
    VV_EXPECT(m::reviewMetal(true, false, false) == m::MetalReview::WithdrawRenderLost);
}

VV_TEST(metal_review_names)
{
    VV_EXPECT(std::strcmp(m::metalReviewName(m::MetalReview::Keep), "published") == 0);
    VV_EXPECT(std::strcmp(m::metalReviewName(m::MetalReview::WithdrawGivenUp), "withdrawn:given-up") == 0);
    VV_EXPECT(std::strcmp(m::metalReviewName(m::MetalReview::WithdrawRenderLost), "withdrawn:render-lost") == 0);
}
