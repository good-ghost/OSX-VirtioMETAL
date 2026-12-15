#include "TestMain.hpp"

#include <vector>

#include "vv/CommandSlots.hpp"
#include "vv/SplitRing.hpp"

namespace v = vv::virtio;
using v::SlotClass;
using v::SlotState;

namespace {
using Slots = v::CommandSlots<8>;

Slots makeSlots(uint32_t display, uint32_t render)
{
    Slots slots;
    VV_EXPECT(slots.configure(display, render));
    return slots;
}
} // namespace

VV_TEST(slots_unconfigured_givesNothing)
{
    Slots slots;
    VV_EXPECT(slots.acquire(SlotClass::Display) == v::kNoSlot);
    VV_EXPECT(slots.acquire(SlotClass::Render) == v::kNoSlot);
}

VV_TEST(slots_configure_rejectsBadLimits)
{
    Slots slots;
    VV_EXPECT(!slots.configure(0, 1));
    VV_EXPECT(!slots.configure(9, 0));
    VV_EXPECT(!slots.configure(1, 8));
    VV_EXPECT(!slots.configure(1, UINT32_MAX));  // 더하면 넘치는 값
    VV_EXPECT(slots.configure(1, 7));
}

VV_TEST(slots_configure_refusedWhileBusy)
{
    Slots slots = makeSlots(1, 2);
    const uint32_t slot = slots.acquire(SlotClass::Display);
    VV_EXPECT(!slots.configure(1, 3));
    slots.release(slot);
    VV_EXPECT(slots.configure(1, 3));
}

VV_TEST(slots_display_isSerialized)
{
    Slots slots = makeSlots(1, 0);
    const uint32_t first = slots.acquire(SlotClass::Display);
    VV_EXPECT(first == 0);
    VV_EXPECT(slots.acquire(SlotClass::Display) == v::kNoSlot);
    VV_EXPECT(slots.submitted(first, 5));
    VV_EXPECT(slots.acquire(SlotClass::Display) == v::kNoSlot);
    VV_EXPECT(slots.complete(5, 24) == first);
    VV_EXPECT(slots.acquire(SlotClass::Display) == v::kNoSlot);  // 주인이 놓기 전에는 쓸 수 없다
    slots.release(first);
    VV_EXPECT(slots.acquire(SlotClass::Display) == first);
}

VV_TEST(slots_renderFull_doesNotBlockDisplay)
{
    Slots slots = makeSlots(1, 3);
    for (uint16_t i = 0; i < 3; ++i) {
        const uint32_t slot = slots.acquire(SlotClass::Render);
        VV_EXPECT(slot == 1u + i);
        VV_EXPECT(slots.submitted(slot, i));
    }
    VV_EXPECT(slots.acquire(SlotClass::Render) == v::kNoSlot);
    VV_EXPECT(slots.acquire(SlotClass::Display) == 0);
}

VV_TEST(slots_displayBusy_doesNotTakeRenderSlots)
{
    Slots slots = makeSlots(1, 1);
    VV_EXPECT(slots.acquire(SlotClass::Display) == 0);
    VV_EXPECT(slots.acquire(SlotClass::Display) == v::kNoSlot);
    VV_EXPECT(slots.acquire(SlotClass::Render) == 1);
}

VV_TEST(slots_outOfOrderCompletion_findsOwner)
{
    Slots slots = makeSlots(1, 3);
    const uint32_t a = slots.acquire(SlotClass::Render);
    const uint32_t b = slots.acquire(SlotClass::Render);
    const uint32_t d = slots.acquire(SlotClass::Display);
    VV_EXPECT(slots.submitted(a, 10) && slots.submitted(b, 20) && slots.submitted(d, 30));
    VV_EXPECT(slots.complete(30, 3) == d);
    VV_EXPECT(slots.complete(20, 2) == b);
    VV_EXPECT(slots.state(a) == SlotState::InFlight);
    VV_EXPECT(slots.complete(10, 1) == a);
    VV_EXPECT(slots.written(a) == 1 && slots.written(b) == 2 && slots.written(d) == 3);
}

VV_TEST(slots_unknownOrRepeatedHead_isRejected)
{
    Slots slots = makeSlots(1, 1);
    VV_EXPECT(slots.complete(0, 24) == v::kNoSlot);  // 아무것도 보내지 않았다
    const uint32_t slot = slots.acquire(SlotClass::Display);
    VV_EXPECT(slots.complete(0, 24) == v::kNoSlot);  // 잡았지만 올리지 않았다 (head 기본값 0과 헷갈리지 않는다)
    VV_EXPECT(slots.submitted(slot, 7));
    VV_EXPECT(slots.complete(8, 24) == v::kNoSlot);
    VV_EXPECT(slots.complete(7, 24) == slot);
    VV_EXPECT(slots.complete(7, 99) == v::kNoSlot);  // 장치가 같은 것을 두 번 끝냈다
    VV_EXPECT(slots.written(slot) == 24);
}

VV_TEST(slots_submitted_rejectsWrongState)
{
    Slots slots = makeSlots(1, 2);
    VV_EXPECT(!slots.submitted(0, 1));            // 잡지 않은 슬롯
    VV_EXPECT(!slots.submitted(v::kNoSlot, 1));
    const uint32_t a = slots.acquire(SlotClass::Render);
    const uint32_t b = slots.acquire(SlotClass::Render);
    VV_EXPECT(slots.submitted(a, 4));
    VV_EXPECT(!slots.submitted(a, 5));            // 두 번 올림
    VV_EXPECT(!slots.submitted(b, 4));            // 장치가 쥔 head와 겹침
    VV_EXPECT(slots.state(b) == SlotState::Reserved);
}

VV_TEST(slots_abort_keepsSlotUntilOwnerReleases)
{
    // 예전 구조의 문제: 버려진 명령의 주인이 깨기 전에 다음 명령이 들어오면 버려졌다는 표시가 지워졌다.
    Slots slots = makeSlots(1, 0);
    const uint32_t slot = slots.acquire(SlotClass::Display);
    VV_EXPECT(slots.submitted(slot, 3));
    VV_EXPECT(slots.abortAll([](uint32_t) {}) == 1);
    VV_EXPECT(slots.acquire(SlotClass::Display) == v::kNoSlot);
    VV_EXPECT(slots.state(slot) == SlotState::Aborted);
    VV_EXPECT(slots.complete(3, 24) == v::kNoSlot);  // reset 전의 완료가 뒤늦게 와도 받지 않는다
    slots.release(slot);
    VV_EXPECT(slots.acquire(SlotClass::Display) == slot);
}

VV_TEST(slots_abort_wakesOnlyPending_andKeepsDone)
{
    Slots slots = makeSlots(1, 3);
    const uint32_t done = slots.acquire(SlotClass::Display);
    const uint32_t flying = slots.acquire(SlotClass::Render);
    const uint32_t reserved = slots.acquire(SlotClass::Render);
    VV_EXPECT(slots.submitted(done, 1) && slots.submitted(flying, 2));
    VV_EXPECT(slots.complete(1, 24) == done);
    std::vector<uint32_t> woken;
    VV_EXPECT(slots.abortAll([&](uint32_t slot) { woken.push_back(slot); }) == 2);
    VV_EXPECT(woken.size() == 2 && woken[0] == flying && woken[1] == reserved);
    VV_EXPECT(slots.state(done) == SlotState::Done && slots.written(done) == 24);
    VV_EXPECT(!slots.submitted(reserved, 9));  // 버려진 뒤에는 올릴 수 없다
    VV_EXPECT(slots.abortAll([](uint32_t) {}) == 0);
}

VV_TEST(slots_release_outOfRange_isIgnored)
{
    Slots slots = makeSlots(1, 0);
    slots.release(v::kNoSlot);
    slots.release(8);
    VV_EXPECT(slots.isIdle());
    VV_EXPECT(slots.state(8) == SlotState::Free && slots.written(8) == 0);
}

VV_TEST(slots_renderLimit_leavesDisplayDescriptors)
{
    VV_EXPECT(v::renderSlotLimit(256, 1, 48) == 48);
    VV_EXPECT(v::renderSlotLimit(64, 1, 48) == 20);  // (64 - 2) / 3
    VV_EXPECT(v::renderSlotLimit(4, 1, 48) == 0);
    VV_EXPECT(v::renderSlotLimit(2, 1, 48) == 0);
    VV_EXPECT(v::renderSlotLimit(1, 1, 48) == 0);
    VV_EXPECT(v::renderSlotLimit(0, 1, 48) == 0);
    for (uint32_t size = 1; size <= 1024; size *= 2) {
        const uint32_t limit = v::renderSlotLimit(static_cast<uint16_t>(size), 1, 48);
        VV_EXPECT(limit == 0 || limit * v::kDescriptorsPerRenderSlot + v::kDescriptorsPerDisplaySlot <= size);
    }
}

VV_TEST(slots_withRing_fullRenderLeavesRoomForDisplay)
{
    // 실제 링과 함께: 렌더 슬롯을 모두 채워도 화면 명령의 디스크립터가 남고, 역순 완료도 짝이 맞는다.
    constexpr uint16_t kQueue = 16;
    std::vector<uint8_t> memory(v::ringLayout(kQueue).totalBytes);
    v::SplitRing ring;
    VV_EXPECT(ring.init(memory.data(), memory.size(), kQueue));
    Slots slots = makeSlots(1, v::renderSlotLimit(kQueue, 1, 7));
    VV_EXPECT(slots.renderSlots() == 4);

    const v::RingSegment render[] = {{0x1000, 32, false}, {0x2000, 64, false}, {0x3000, 24, true}};
    const v::RingSegment display[] = {{0x4000, 32, false}, {0x5000, 24, true}};
    uint16_t heads[5] = {};
    uint32_t owners[5] = {};
    for (int i = 0; i < 4; ++i) {
        owners[i] = slots.acquire(SlotClass::Render);
        VV_EXPECT(ring.add(render, 3, heads[i]) && slots.submitted(owners[i], heads[i]));
    }
    VV_EXPECT(slots.acquire(SlotClass::Render) == v::kNoSlot);
    owners[4] = slots.acquire(SlotClass::Display);
    VV_EXPECT(ring.add(display, 2, heads[4]) && slots.submitted(owners[4], heads[4]));

    for (int i = 4; i >= 0; --i) {
        ring.usedRing()[4 - i] = {heads[i], static_cast<uint32_t>(24 + i)};
        ring.usedHeader()->idx = static_cast<uint16_t>(5 - i);
        v::RingCompletion completion{};
        VV_EXPECT(ring.collect(completion) == v::SplitRing::CollectResult::Completed);
        VV_EXPECT(slots.complete(completion.head, completion.written) == owners[i]);
        VV_EXPECT(slots.written(owners[i]) == 24u + static_cast<uint32_t>(i));
        slots.release(owners[i]);
    }
    VV_EXPECT(slots.isIdle() && ring.freeCount() == kQueue);
}

VV_TEST(slots_hasInFlight_countsOnlyDeviceOwned)
{
    Slots slots = makeSlots(1, 4);
    VV_EXPECT(!slots.hasInFlight());
    const uint32_t first = slots.acquire(SlotClass::Render);
    const uint32_t second = slots.acquire(SlotClass::Display);
    VV_EXPECT(!slots.hasInFlight());  // 잡기만 한 슬롯은 기다릴 완료가 없다
    VV_EXPECT(slots.submitted(first, 3) && slots.submitted(second, 6));
    VV_EXPECT(slots.hasInFlight());
    VV_EXPECT(slots.complete(3, 24) == first && slots.hasInFlight());
    VV_EXPECT(slots.complete(6, 24) == second && !slots.hasInFlight());  // 끝났지만 아직 놓지 않은 슬롯
    slots.release(first);
    const uint32_t third = slots.acquire(SlotClass::Render);
    VV_EXPECT(slots.submitted(third, 3) && slots.hasInFlight());
    slots.abortAll([](uint32_t) {});
    VV_EXPECT(!slots.hasInFlight());  // reset 뒤에는 짧은 주기에 머물지 않는다
}
