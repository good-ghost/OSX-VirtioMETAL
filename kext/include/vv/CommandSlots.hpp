// controlq 명령 슬롯 (WI-7.002, REQ-082, REQ-024 v1.5, VENUS-DESIGN §4.2).
// 명령마다 슬롯 하나를 쓰고 완료는 디스크립터 체인 머리(head)로 찾는다. 응답 순서가 바뀌어도 된다.
// 화면(Display)과 렌더(Render)의 슬롯 범위를 나눠, 렌더가 가득 차도 화면 전송이 막히지 않게 한다.
// Display는 하나만 두어 2D 명령이 지금까지처럼 하나씩 차례로 나간다.
//
// 동시성 전제: SplitRing과 같다. 같은 직렬화 문맥(워크루프·명령 게이트)에서만 부른다.
#pragma once

#include <stddef.h>
#include <stdint.h>

namespace vv::virtio {

enum class SlotClass {
    Display,
    Render,
};

enum class SlotState {
    Free,
    Reserved,   // 잡았지만 아직 링에 올리지 않았다
    InFlight,   // 장치가 쥐고 있다
    Done,       // 장치가 끝냈다. 주인이 응답을 읽고 놓는다
    Aborted,    // 장치 reset으로 버려졌다. 주인이 확인하고 놓는다
};

inline constexpr uint32_t kNoSlot = UINT32_MAX;

// 요청·응답 두 조각. 렌더 제출은 헤더·명령 본문·응답 세 조각이다.
inline constexpr uint16_t kDescriptorsPerDisplaySlot = 2;
inline constexpr uint16_t kDescriptorsPerRenderSlot = 3;

// 큐 크기에서 화면 몫을 먼저 떼고 남는 디스크립터로 정한 렌더 슬롯 수. wanted를 넘지 않는다.
constexpr uint32_t renderSlotLimit(uint16_t queueSize, uint32_t displaySlots, uint32_t wanted)
{
    const uint32_t reserved = displaySlots * kDescriptorsPerDisplaySlot;
    if (queueSize <= reserved) {
        return 0;
    }
    const uint32_t available = (queueSize - reserved) / kDescriptorsPerRenderSlot;
    return available < wanted ? available : wanted;
}

template <uint32_t Capacity>
class CommandSlots {
public:
    // 슬롯 번호는 [0, display)가 화면, [display, display + render)가 렌더다. 버퍼 위치를 번호로 정할 수 있다.
    // 사용 중인 슬롯이 있으면 바꾸지 않는다.
    bool configure(uint32_t displaySlots, uint32_t renderSlots)
    {
        if (displaySlots == 0 || displaySlots > Capacity || renderSlots > Capacity - displaySlots || !isIdle()) {
            return false;
        }
        mDisplaySlots = displaySlots;
        mRenderSlots = renderSlots;
        return true;
    }

    uint32_t displaySlots() const { return mDisplaySlots; }
    uint32_t renderSlots() const { return mRenderSlots; }

    // 빈 슬롯을 잡는다. 그 종류가 가득 찼으면 kNoSlot.
    uint32_t acquire(SlotClass slotClass)
    {
        const uint32_t first = slotClass == SlotClass::Display ? 0 : mDisplaySlots;
        const uint32_t count = slotClass == SlotClass::Display ? mDisplaySlots : mRenderSlots;
        for (uint32_t i = first; i < first + count; ++i) {
            if (mSlots[i].state == SlotState::Free) {
                mSlots[i] = Slot{SlotState::Reserved, 0, 0};
                return i;
            }
        }
        return kNoSlot;
    }

    // 링에 올렸다. head는 장치가 쥐고 있는 다른 슬롯과 겹칠 수 없다.
    bool submitted(uint32_t slot, uint16_t head)
    {
        if (slot >= Capacity || mSlots[slot].state != SlotState::Reserved || findInFlight(head) != kNoSlot) {
            return false;
        }
        mSlots[slot].state = SlotState::InFlight;
        mSlots[slot].head = head;
        return true;
    }

    // 장치가 head를 끝냈다. 그 슬롯 번호를 돌려준다. 쥐고 있지 않은 head면 kNoSlot(장치 오류, NFR-006).
    uint32_t complete(uint16_t head, uint32_t written)
    {
        const uint32_t slot = findInFlight(head);
        if (slot != kNoSlot) {
            mSlots[slot].state = SlotState::Done;
            mSlots[slot].written = written;
        }
        return slot;
    }

    // 장치 reset 뒤에 부른다. 잡혀 있던 슬롯을 모두 버려진 것으로 바꾸고 wake(slot)를 부른다. 비우는 것은 주인이 한다
    // (주인이 아직 깨지 않았는데 다른 명령이 같은 슬롯을 쓰면 버려졌다는 사실을 잃기 때문).
    // 이미 끝난(Done) 슬롯은 응답이 온전하므로 그대로 둔다.
    template <typename Wake>
    uint32_t abortAll(Wake &&wake)
    {
        uint32_t aborted = 0;
        for (uint32_t i = 0; i < Capacity; ++i) {
            if (mSlots[i].state == SlotState::Reserved || mSlots[i].state == SlotState::InFlight) {
                mSlots[i].state = SlotState::Aborted;
                ++aborted;
                wake(i);
            }
        }
        return aborted;
    }

    void release(uint32_t slot)
    {
        if (slot < Capacity) {
            mSlots[slot] = Slot{};
        }
    }

    SlotState state(uint32_t slot) const { return slot < Capacity ? mSlots[slot].state : SlotState::Free; }
    uint32_t written(uint32_t slot) const { return slot < Capacity ? mSlots[slot].written : 0; }

    bool isIdle() const
    {
        for (uint32_t i = 0; i < Capacity; ++i) {
            if (mSlots[i].state != SlotState::Free) {
                return false;
            }
        }
        return true;
    }

    // 장치가 쥐고 있는 명령이 있는지. Poll 방식이 확인 주기를 고를 때 쓴다(WI-30.004).
    bool hasInFlight() const
    {
        for (uint32_t i = 0; i < Capacity; ++i) {
            if (mSlots[i].state == SlotState::InFlight) {
                return true;
            }
        }
        return false;
    }

private:
    struct Slot {
        SlotState state = SlotState::Free;
        uint16_t head = 0;
        uint32_t written = 0;
    };

    uint32_t findInFlight(uint16_t head) const
    {
        for (uint32_t i = 0; i < Capacity; ++i) {
            if (mSlots[i].state == SlotState::InFlight && mSlots[i].head == head) {
                return i;
            }
        }
        return kNoSlot;
    }

    Slot mSlots[Capacity] = {};
    uint32_t mDisplaySlots = 0;
    uint32_t mRenderSlots = 0;
};

} // namespace vv::virtio
