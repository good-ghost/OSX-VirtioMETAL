// virtio-gpu feature 협상 규칙 (WI-1.003, WI-7.004, REQ-012, REQ-027, REQ-080).
// 커널 비의존 순수 로직이라 사용자 공간 단위 테스트로 검증한다.
#pragma once

#include <stdint.h>

#include "vv/VirtioGpuSpec.hpp"
#include "vv/VirtioSpec.hpp"

namespace vv::virtio {

// 반드시 있어야 하는 feature. 없으면 장치를 쓰지 않는다.
inline constexpr uint64_t kRequiredFeatures = feature::bit(feature::kVersion1);

// 장치가 제공하면 받아들이는 feature.
// - ACCESS_PLATFORM: 제공됐는데 받지 않으면 장치가 FEATURES_OK를 거절할 수 있다(§6). 우리는 DMA 주소를
//   IODMACommand로 얻으므로 IOMMU가 있어도 맞는 주소를 준다.
// - GPU EDID: REQ-025.
// INDIRECT_DESC·EVENT_IDX는 성능 측정 뒤에 정한다(REQ-016, WI-4.005). 지금은 받지 않는다.
inline constexpr uint64_t kOptionalFeatures =
    feature::bit(feature::kAccessPlatform) | feature::bit(gpu::feature::kEdid);

// Venus에 필요한 feature. 셋을 함께 받거나 하나도 받지 않는다 (REQ-080). vvideo_3d=1일 때만 받는다 (REQ-027 v1.5).
inline constexpr uint64_t kRenderFeatures = feature::bit(gpu::feature::kVirgl) |
                                            feature::bit(gpu::feature::kResourceBlob) |
                                            feature::bit(gpu::feature::kContextInit);

// 절대 받지 않는 feature. 실수로 kOptionalFeatures에 들어가지 않게 따로 둔다.
inline constexpr uint64_t kForbiddenFeatures = feature::bit(gpu::feature::kResourceUuid);

static_assert((kRequiredFeatures & kForbiddenFeatures) == 0, "필수와 금지가 겹친다");
static_assert((kOptionalFeatures & kForbiddenFeatures) == 0, "선택과 금지가 겹친다");
static_assert(((kRequiredFeatures | kOptionalFeatures) & kRenderFeatures) == 0, "2D 묶음에 3D feature가 섞였다");
static_assert((kRenderFeatures & kForbiddenFeatures) == 0, "3D 묶음과 금지가 겹친다");

// 3D를 쓸지 정한 결과와 쓰지 않는 이유.
enum class RenderDecision {
    Enabled,
    NotRequested,     // vvideo_3d를 켜지 않았다 (기본값)
    NoHostWindow,     // hostmem 창이 없거나 쓸 수 없다
    MissingFeatures,  // 장치가 셋 중 하나라도 주지 않는다
    Rejected,         // 장치가 3D 조합을 거절해 2D로 다시 협상했다
};

constexpr const char *renderDecisionName(RenderDecision decision)
{
    switch (decision) {
    case RenderDecision::Enabled: return "enabled";
    case RenderDecision::NotRequested: return "off";
    case RenderDecision::NoHostWindow: return "no-host-window";
    case RenderDecision::MissingFeatures: return "missing-features";
    case RenderDecision::Rejected: return "rejected";
    }
    return "unknown";
}

constexpr RenderDecision decideRender(bool requested, bool hostWindowUsable, uint64_t deviceFeatures)
{
    if (!requested) {
        return RenderDecision::NotRequested;
    }
    if (!hostWindowUsable) {
        return RenderDecision::NoHostWindow;
    }
    return (deviceFeatures & kRenderFeatures) == kRenderFeatures ? RenderDecision::Enabled
                                                                 : RenderDecision::MissingFeatures;
}

enum class NegotiationError {
    None,
    MissingVersion1,
};

struct NegotiationResult {
    NegotiationError error = NegotiationError::None;
    uint64_t driverFeatures = 0;
};

// render가 Enabled일 때만 3D 묶음을 더한다. 장치가 주지 않은 비트는 받지 않는다.
constexpr NegotiationResult negotiateFeatures(uint64_t deviceFeatures,
                                              RenderDecision render = RenderDecision::NotRequested)
{
    NegotiationResult result;
    if ((deviceFeatures & kRequiredFeatures) != kRequiredFeatures) {
        result.error = NegotiationError::MissingVersion1;
        return result;
    }
    uint64_t accepted = kRequiredFeatures | kOptionalFeatures;
    if (render == RenderDecision::Enabled && (deviceFeatures & kRenderFeatures) == kRenderFeatures) {
        accepted |= kRenderFeatures;
    }
    result.driverFeatures = deviceFeatures & accepted & ~kForbiddenFeatures;
    return result;
}

constexpr const char *negotiationErrorName(NegotiationError error)
{
    switch (error) {
    case NegotiationError::None: return "none";
    case NegotiationError::MissingVersion1: return "missing-version-1";
    }
    return "unknown";
}

} // namespace vv::virtio
