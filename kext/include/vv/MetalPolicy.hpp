// Metal 서비스 공개 조건과 상수 (WI-10.001, REQ-090·091, METAL-DESIGN §2).
// 커널에 의존하지 않으므로 사용자 공간 단위 테스트로 검증한다(tests/MetalPolicyTests.cpp).
#pragma once

#include <stdint.h>

namespace vv::metal {

// boot-arg. 기본은 꺼짐(NFR-018). 켜도 3D(vvideo_3d, REQ-080)가 준비되지 않으면 공개하지 않는다.
inline constexpr const char *kMetalBootArg = "vvideo_metal";

// Metal.framework가 IOAccelerator 서비스에서 읽는 속성(METAL-ANALYSIS MA-01·10·13).
inline constexpr const char *kMetalPluginNameKey = "MetalPluginName";
inline constexpr const char *kMetalPluginClassNameKey = "MetalPluginClassName";
// /Library/GPUBundles/<이름>.bundle 과 그 진입 클래스 (METAL-DESIGN §3.1)
inline constexpr const char *kMetalPluginName = "VirtioMetal";
inline constexpr const char *kMetalPluginClassName = "VVMetalDevice";

// WindowServer에 장치를 보여 주는 시험용 boot-arg (WI-14.002, REQ-116, Q-22). vvideo_metal로 서비스를 공개했을 때만
// 뜻이 있다. 커널은 서비스 속성으로 알리기만 하고, 허용 판단은 번들이 한다(METAL-DESIGN §4).
inline constexpr const char *kWindowServerBootArg = "vvideo_metal_ws";
// 번들이 읽는 서비스 속성. 있으면(true) 번들이 WindowServer 프로세스에도 장치를 만든다.
inline constexpr const char *kWindowServerAllowedKey = "VVMetalWindowServer";
// 컨텍스트 하나가 매핑할 수 있는 호스트 창(바이트): 앱의 몫과 WindowServer의 몫(vv::render::windowQuota). 번들은 Mesa가 쓸 자리를
// 남기려고 이 값보다 적게 매핑한다(WI-29.006, METAL-ANALYSIS MA-132).
inline constexpr const char *kWindowQuotaKey = "VVMetalWindowQuota";
inline constexpr const char *kWindowServerQuotaKey = "VVMetalWindowServerQuota";

// VirtioGpuDevice가 공개 결과를 남기는 속성
inline constexpr const char *kMetalStateProperty = "VVMetal";
// VVMetalAccelerator가 user client 거절 횟수를 남기는 속성 (WI-10.002, REQ-103)
inline constexpr const char *kMetalStatsProperty = "VVMetalStats";

enum class MetalDecision {
    Publish,            // 서비스를 공개한다
    NotRequested,       // vvideo_metal을 켜지 않았다 (기본값)
    RenderUnavailable,  // vvideo_metal은 켰지만 3D(Venus)가 준비되지 않았다
};

constexpr const char *metalDecisionName(MetalDecision decision)
{
    switch (decision) {
    case MetalDecision::Publish: return "published";
    case MetalDecision::NotRequested: return "not-requested";
    case MetalDecision::RenderUnavailable: return "render-unavailable";
    }
    return "unknown";
}

// requested: boot-arg vvideo_metal, renderReady: Venus 서비스까지 공개됐는지
constexpr MetalDecision decideMetal(bool requested, bool renderReady)
{
    if (!requested) {
        return MetalDecision::NotRequested;
    }
    return renderReady ? MetalDecision::Publish : MetalDecision::RenderUnavailable;
}

// WindowServer 허용 속성을 둘지 (WI-14.002). 서비스를 공개하지 않으면 boot-arg가 있어도 두지 않는다.
constexpr bool allowWindowServer(MetalDecision decision, bool requested)
{
    return decision == MetalDecision::Publish && requested;
}

// WindowServer가 도는 계정(_windowserver, macOS 15.8.3에서 `id -u _windowserver` = 88). 계정 번호는 root만 바꿀 수 있어
// 일반 프로세스가 흉내 낼 수 없다.
inline constexpr uint32_t kWindowServerUid = 88;

// Venus user client(Q-15: root 또는 콘솔 사용자만)를 WindowServer에도 열어 줄지 (WI-14.004 시험, REQ-116).
// WindowServer 켬 조건으로 Metal 서비스를 공개했을 때만, 그리고 _windowserver 계정일 때만 연다. 기본 상태는 Q-15 그대로다.
constexpr bool renderAccessForWindowServer(bool windowServerAllowed, uint32_t uid)
{
    return windowServerAllowed && uid == kWindowServerUid;
}

// 장치 복구·포기 뒤 Metal 서비스를 유지할지 (WI-10.003, REQ-102, METAL-DESIGN §2).
// 복구에 성공하고 3D가 남아 있으면 유지한다(Venus 서비스와 같음, 돌던 작업은 번들이 장치 손실로 알린다).
// 장치를 포기했거나 다시 협상하면서 3D를 잃었으면 내린다. 동작하지 않는 서비스를 새 프로세스가 찾아
// 장치를 만들려다 실패하는 경로(METAL-ANALYSIS MU-16)를 막기 위해서다.
enum class MetalReview {
    Keep,
    WithdrawGivenUp,
    WithdrawRenderLost,
};

constexpr MetalReview reviewMetal(bool servicePublished, bool deviceGivenUp, bool renderEnabled)
{
    if (!servicePublished) {
        return MetalReview::Keep;
    }
    if (deviceGivenUp) {
        return MetalReview::WithdrawGivenUp;
    }
    return renderEnabled ? MetalReview::Keep : MetalReview::WithdrawRenderLost;
}

constexpr const char *metalReviewName(MetalReview review)
{
    switch (review) {
    case MetalReview::Keep: return "published";
    case MetalReview::WithdrawGivenUp: return "withdrawn:given-up";
    case MetalReview::WithdrawRenderLost: return "withdrawn:render-lost";
    }
    return "unknown";
}

// user client 거절 횟수 (WI-10.002, REQ-103). K2에서는 Metal용 user client를 모두 거절한다(REQ-092).
// 관찰된 type은 WindowServer 0·4, MTLIOAccelDevice 5(METAL-ANALYSIS MA-22·23)이므로 0~15를 따로 세고 나머지는 묶는다.
// 프로세스 이름은 기록하지 않는다(개인 정보·성능, PHASE-PLAN-10 WI-10.002).
inline constexpr uint32_t kTrackedUserClientTypes = 16;

struct RefusalCounts {
    uint32_t byType[kTrackedUserClientTypes] = {};
    uint32_t other = 0;  // 16 이상의 type
    uint32_t total = 0;
};

// 넘치지 않게 최댓값에서 멈춘다(오래 켜 둔 시스템에서 0으로 돌아가 보이지 않게).
constexpr void saturatingIncrement(uint32_t &value)
{
    if (value != UINT32_MAX) {
        value++;
    }
}

constexpr void countRefusal(RefusalCounts &counts, uint32_t type)
{
    saturatingIncrement(type < kTrackedUserClientTypes ? counts.byType[type] : counts.other);
    saturatingIncrement(counts.total);
}

} // namespace vv::metal
