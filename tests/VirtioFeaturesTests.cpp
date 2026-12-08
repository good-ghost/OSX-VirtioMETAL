#include "TestMain.hpp"

#include "vv/VirtioFeatures.hpp"

namespace v = vv::virtio;
using v::feature::bit;

namespace {
// WI-1.001 실측: 하위 32비트 0x30000002 (EDID, INDIRECT_DESC, EVENT_IDX). 상위는 VERSION_1을 가정.
constexpr uint64_t kObservedLow = 0x30000002;
constexpr uint64_t kObservedWithVersion1 = kObservedLow | bit(v::feature::kVersion1);
} // namespace

VV_TEST(features_observedDevice_acceptsVersion1AndEdidOnly)
{
    const auto result = v::negotiateFeatures(kObservedWithVersion1);
    VV_EXPECT(result.error == v::NegotiationError::None);
    VV_EXPECT(result.driverFeatures == (bit(v::feature::kVersion1) | bit(v::gpu::feature::kEdid)));
}

VV_TEST(features_missingVersion1_rejected)
{
    const auto result = v::negotiateFeatures(kObservedLow);
    VV_EXPECT(result.error == v::NegotiationError::MissingVersion1);
    VV_EXPECT(result.driverFeatures == 0);
}

VV_TEST(features_3dAndBlob_notAcceptedByDefault)
{
    const uint64_t offered = bit(v::feature::kVersion1) | bit(v::gpu::feature::kVirgl) |
                             bit(v::gpu::feature::kResourceBlob) | bit(v::gpu::feature::kContextInit) |
                             bit(v::gpu::feature::kResourceUuid);
    const auto result = v::negotiateFeatures(offered);
    VV_EXPECT(result.error == v::NegotiationError::None);
    VV_EXPECT((result.driverFeatures & (v::kForbiddenFeatures | v::kRenderFeatures)) == 0);
    VV_EXPECT(result.driverFeatures == bit(v::feature::kVersion1));
}

VV_TEST(features_accessPlatform_acceptedWhenOffered)
{
    const auto result = v::negotiateFeatures(bit(v::feature::kVersion1) | bit(v::feature::kAccessPlatform));
    VV_EXPECT((result.driverFeatures & bit(v::feature::kAccessPlatform)) != 0);
}

VV_TEST(features_ringFeatures_notAcceptedYet)
{
    const uint64_t offered = bit(v::feature::kVersion1) | bit(v::feature::kRingIndirectDesc) |
                             bit(v::feature::kRingEventIdx) | bit(v::feature::kRingReset) |
                             bit(v::feature::kRingPacked);
    VV_EXPECT(v::negotiateFeatures(offered).driverFeatures == bit(v::feature::kVersion1));
}

namespace {
// WI-7.001 실측: virtio-vga-gl,venus=on,blob=on,hostmem=256M
constexpr uint64_t kObservedVenus = 1104611901467ull;
// 0.9.1 실측: 같은 장치에서 협상한 값
constexpr uint64_t kObserved2dDriver = 4294967298ull;
} // namespace

VV_TEST(render_off_matches091)
{
    const auto decision = v::decideRender(false, true, kObservedVenus);
    VV_EXPECT(decision == v::RenderDecision::NotRequested);
    VV_EXPECT(v::negotiateFeatures(kObservedVenus, decision).driverFeatures == kObserved2dDriver);
    VV_EXPECT(v::negotiateFeatures(kObservedVenus).driverFeatures == kObserved2dDriver);
}

VV_TEST(render_on_addsExactlyThreeBits)
{
    const auto decision = v::decideRender(true, true, kObservedVenus);
    VV_EXPECT(decision == v::RenderDecision::Enabled);
    const auto result = v::negotiateFeatures(kObservedVenus, decision);
    VV_EXPECT(result.error == v::NegotiationError::None);
    VV_EXPECT(result.driverFeatures == (kObserved2dDriver | v::kRenderFeatures));
}

VV_TEST(render_missingAnyFeature_acceptsNone)
{
    for (unsigned missing : {v::gpu::feature::kVirgl, v::gpu::feature::kResourceBlob, v::gpu::feature::kContextInit}) {
        const uint64_t offered = kObservedVenus & ~bit(missing);
        VV_EXPECT(v::decideRender(true, true, offered) == v::RenderDecision::MissingFeatures);
        // 결정을 잘못 넘겨도 일부만 받지 않는다
        VV_EXPECT((v::negotiateFeatures(offered, v::RenderDecision::Enabled).driverFeatures & v::kRenderFeatures) == 0);
    }
}

VV_TEST(render_noWindow_staysIn2d)
{
    const auto decision = v::decideRender(true, false, kObservedVenus);
    VV_EXPECT(decision == v::RenderDecision::NoHostWindow);
    VV_EXPECT(v::negotiateFeatures(kObservedVenus, decision).driverFeatures == kObserved2dDriver);
}

VV_TEST(render_rejected_staysIn2d_andUuidNeverAccepted)
{
    VV_EXPECT(v::negotiateFeatures(kObservedVenus, v::RenderDecision::Rejected).driverFeatures == kObserved2dDriver);
    const uint64_t offered = kObservedVenus | bit(v::gpu::feature::kResourceUuid);
    VV_EXPECT((v::negotiateFeatures(offered, v::RenderDecision::Enabled).driverFeatures &
               bit(v::gpu::feature::kResourceUuid)) == 0);
}

VV_TEST(render_missingVersion1_stillFails)
{
    const uint64_t offered = kObservedVenus & ~bit(v::feature::kVersion1);
    VV_EXPECT(v::negotiateFeatures(offered, v::RenderDecision::Enabled).error == v::NegotiationError::MissingVersion1);
}
