#include "TestMain.hpp"

#include "vv/RenderContexts.hpp"

using namespace vv::render;
using Contexts = RenderContexts<3, 4>;

namespace {
uint32_t makeActive(Contexts &c)
{
    const uint32_t index = c.reserve();
    VV_EXPECT(c.activate(index));
    return index;
}

uint64_t submit(Contexts &c, uint32_t index, uint32_t ring)
{
    uint64_t sequence = 0;
    VV_EXPECT(c.beginSubmit(index, ring, sequence));
    return sequence;
}
} // namespace

VV_TEST(context_reserve_exhaustsAndReuses)
{
    Contexts c;
    const uint32_t a = makeActive(c);
    const uint32_t b = makeActive(c);
    makeActive(c);
    VV_EXPECT(c.reserve() == kNoContext);
    VV_EXPECT(Contexts::deviceId(a) != 0 && Contexts::deviceId(a) != Contexts::deviceId(b));
    VV_EXPECT(c.beginClose(a));
    c.finishClose(a);
    VV_EXPECT(c.reserve() == a);
}

VV_TEST(context_creating_cannotSubmit_andAbandonFrees)
{
    Contexts c;
    const uint32_t a = c.reserve();
    uint64_t sequence = 0;
    VV_EXPECT(!c.beginSubmit(a, 0, sequence));
    VV_EXPECT(c.fence(a, 0, 1) == FenceStatus::Invalid);
    c.abandon(a);
    VV_EXPECT(c.state(a) == ContextState::Free);
    VV_EXPECT(!c.activate(a));
}

VV_TEST(context_lostWhileCreating_isNotActivated)
{
    Contexts c;
    const uint32_t a = c.reserve();
    c.loseAll();
    VV_EXPECT(!c.activate(a));
    VV_EXPECT(c.state(a) == ContextState::Free);
}

VV_TEST(timeline_perRing_independent)
{
    Contexts c;
    const uint32_t a = makeActive(c);
    VV_EXPECT(submit(c, a, 0) == 1 && submit(c, a, 0) == 2 && submit(c, a, 63) == 1);
    c.endSubmit(a, 63, 1, true);
    VV_EXPECT(c.fence(a, 63, 1) == FenceStatus::Signaled);
    VV_EXPECT(c.fence(a, 0, 1) == FenceStatus::Pending);
}

VV_TEST(timeline_outOfOrder_neverGoesBack)
{
    Contexts c;
    const uint32_t a = makeActive(c);
    submit(c, a, 5);
    submit(c, a, 5);
    submit(c, a, 5);
    c.endSubmit(a, 5, 3, true);
    VV_EXPECT(c.fence(a, 5, 1) == FenceStatus::Signaled && c.fence(a, 5, 2) == FenceStatus::Signaled);
    c.endSubmit(a, 5, 1, true);
    VV_EXPECT(c.fence(a, 5, 3) == FenceStatus::Signaled);
    VV_EXPECT(c.inFlight(a) == 1);
}

VV_TEST(fence_invalidArguments)
{
    Contexts c;
    const uint32_t a = makeActive(c);
    submit(c, a, 0);
    VV_EXPECT(c.fence(a, 0, 0) == FenceStatus::Invalid);
    VV_EXPECT(c.fence(a, 0, 2) == FenceStatus::Invalid);  // 아직 제출하지 않은 순번을 기다리면 영원히 멈춘다
    VV_EXPECT(c.fence(a, 64, 1) == FenceStatus::Invalid);
    VV_EXPECT(c.fence(3, 0, 1) == FenceStatus::Invalid);
    VV_EXPECT(c.fence(kNoContext, 0, 1) == FenceStatus::Invalid);
    uint64_t sequence = 0;
    VV_EXPECT(!c.beginSubmit(a, 64, sequence) && !c.beginSubmit(kNoContext, 0, sequence));
}

VV_TEST(submit_perContextLimit_leavesOthers)
{
    Contexts c;
    const uint32_t a = makeActive(c);
    const uint32_t b = makeActive(c);
    for (int i = 0; i < 4; ++i) {
        submit(c, a, static_cast<uint32_t>(i));
    }
    uint64_t sequence = 0;
    VV_EXPECT(!c.beginSubmit(a, 0, sequence));
    VV_EXPECT(c.beginSubmit(b, 0, sequence));
    c.endSubmit(a, 0, 1, true);
    VV_EXPECT(c.beginSubmit(a, 0, sequence) && sequence == 2);
}

VV_TEST(submit_cancel_restoresSequence)
{
    Contexts c;
    const uint32_t a = makeActive(c);
    const uint64_t first = submit(c, a, 1);
    VV_EXPECT(c.cancelSubmit(a, 1, first));
    VV_EXPECT(c.inFlight(a) == 0 && c.fence(a, 1, first) == FenceStatus::Invalid);
    VV_EXPECT(submit(c, a, 1) == first);
    VV_EXPECT(!c.cancelSubmit(a, 1, first + 1) && !c.cancelSubmit(a, 64, 1) && !c.cancelSubmit(a, 2, 0));
}

VV_TEST(device_error_losesOnlyThatContext)
{
    Contexts c;
    const uint32_t a = makeActive(c);
    const uint32_t b = makeActive(c);
    submit(c, a, 0);
    submit(c, a, 0);
    submit(c, b, 0);
    c.endSubmit(a, 0, 1, true);
    c.endSubmit(a, 0, 2, false);
    VV_EXPECT(c.fence(a, 0, 1) == FenceStatus::Signaled);  // 오류 전에 끝난 것은 끝난 것이다
    VV_EXPECT(c.fence(a, 0, 2) == FenceStatus::Lost);
    VV_EXPECT(!c.isActive(a) && c.isActive(b) && c.fence(b, 0, 1) == FenceStatus::Pending);
    uint64_t sequence = 0;
    VV_EXPECT(!c.beginSubmit(a, 0, sequence));
}

VV_TEST(device_reset_losesAll_andSlotsDrain)
{
    Contexts c;
    const uint32_t a = makeActive(c);
    submit(c, a, 0);
    submit(c, a, 7);
    c.loseAll();
    VV_EXPECT(c.fence(a, 0, 1) == FenceStatus::Lost);
    c.endSubmit(a, 0, 1, false);
    c.endSubmit(a, 7, 1, false);
    c.endSubmit(a, 7, 1, false);  // 더 부른 것은 무시한다
    VV_EXPECT(c.inFlight(a) == 0);
    VV_EXPECT(c.beginClose(a));
    c.finishClose(a);
    const uint32_t again = makeActive(c);
    VV_EXPECT(again == a && c.isActive(a) && submit(c, a, 0) == 1);  // 새 컨텍스트는 처음부터
}

VV_TEST(close_withPending_becomesZombieUntilDrained)
{
    Contexts c;
    const uint32_t a = makeActive(c);
    submit(c, a, 0);
    submit(c, a, 0);
    VV_EXPECT(c.beginClose(a) && !c.beginClose(a));
    uint64_t sequence = 0;
    VV_EXPECT(!c.beginSubmit(a, 0, sequence));
    VV_EXPECT(c.fence(a, 0, 1) == FenceStatus::Pending);  // 닫는 동안에도 기다릴 수 있다
    c.finishClose(a);
    VV_EXPECT(c.state(a) == ContextState::Zombie && c.fence(a, 0, 1) == FenceStatus::Invalid);
    makeActive(c);
    makeActive(c);
    VV_EXPECT(c.reserve() == kNoContext);  // Zombie 자리는 쓰지 않는다
    c.endSubmit(a, 0, 1, true);
    VV_EXPECT(c.state(a) == ContextState::Zombie);
    c.endSubmit(a, 0, 2, false);
    VV_EXPECT(c.state(a) == ContextState::Free && c.reserve() == a);
}

VV_TEST(close_withoutBegin_isIgnored)
{
    Contexts c;
    const uint32_t a = makeActive(c);
    c.finishClose(a);
    c.finishClose(kNoContext);
    VV_EXPECT(c.isActive(a));
    VV_EXPECT(!c.beginClose(kNoContext));
    VV_EXPECT(c.count(ContextState::Active) == 1 && c.count(ContextState::Free) == 2);
}

VV_TEST(context_windowServerFlag_followsTheSlot)
{
    Contexts c;
    const uint32_t app = makeActive(c);
    const uint32_t server = c.reserve(true);
    VV_EXPECT(c.isWindowServer(server) && !c.isWindowServer(app));  // 만드는 중에도 안다
    VV_EXPECT(c.activate(server));
    VV_EXPECT(c.isWindowServer(server));
    VV_EXPECT(c.beginClose(server));
    c.finishClose(server);
    VV_EXPECT(!c.isWindowServer(server));
    VV_EXPECT(c.reserve() == server && !c.isWindowServer(server));  // 같은 자리를 앱이 쓰면 앱의 몫이다
    VV_EXPECT(!c.isWindowServer(kNoContext));
}

VV_TEST(windowQuota_leavesRoomForOthers)
{
    const uint64_t window = 256ull << 20;
    VV_EXPECT(windowQuota(window, false) == 128ull << 20);
    VV_EXPECT(windowQuota(window, true) == 192ull << 20);
    VV_EXPECT(window - windowQuota(window, true) == 64ull << 20);
    VV_EXPECT(windowQuota(0, false) == 0 && windowQuota(0, true) == 0);
    VV_EXPECT(windowQuota(UINT64_MAX, true) < UINT64_MAX);  // 곱하기가 넘치지 않는다
}
