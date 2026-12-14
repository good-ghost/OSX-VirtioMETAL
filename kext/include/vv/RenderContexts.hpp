// 렌더 컨텍스트와 fence timeline (WI-7.005, REQ-082, REQ-084, VENUS-DESIGN §4.5·4.6).
// 컨텍스트마다 ring 0~63이 있고, ring마다 1부터 하나씩 늘어나는 순번을 쓴다. 장치가 순번 N의 완료를 알리면 그 ring의
// N 이하가 모두 끝난 것이다 (VIRTIO §5.7.6 fence_id). 응답 헤더의 값은 믿지 않고 제출할 때 적어 둔 값을 쓴다.
//
// 동시성 전제: 같은 직렬화 문맥(명령 게이트)에서만 부른다.
#pragma once

#include <stddef.h>
#include <stdint.h>

namespace vv::render {

// §5.7.6: ring_idx는 0~63
inline constexpr uint32_t kRingsPerContext = 64;
inline constexpr uint32_t kNoContext = UINT32_MAX;

// 컨텍스트 하나가 매핑할 수 있는 호스트 창의 합(바이트). 하나가 창을 독차지해 다른 프로세스가 매핑하지 못하는 것을 막는다.
// 보통은 창의 절반이다. WindowServer는 화면 크기 임시 버퍼와 쉬는 버퍼가 겹쳐 절반으로는 모자라므로(METAL-ANALYSIS MA-131)
// 4분의 3까지 쓴다. 나머지 4분의 1은 허용 앱 몫으로 남는다(Q-33 결정 D, WI-29.006).
constexpr uint64_t windowQuota(uint64_t windowBytes, bool windowServer)
{
    return windowServer ? windowBytes / 4 * 3 : windowBytes / 2;
}

enum class ContextState {
    Free,
    Creating,  // 자리를 잡았다. 장치에 만드는 중
    Active,
    Closing,   // 새 제출을 받지 않는다
    Zombie,    // 주인은 떠났지만 장치가 끝내지 않은 제출이 남았다. 다 끝나면 Free
};

enum class FenceStatus {
    Signaled,
    Pending,
    Lost,     // 장치 reset이나 오류로 끝나지 않는다
    Invalid,  // 없는 컨텍스트·ring이거나 아직 제출하지 않은 순번
};

// Capacity: 동시에 쓸 수 있는 컨텍스트 수. MaxInFlight: 컨텍스트 하나가 장치에 걸어 둘 수 있는 제출 수
// (하나가 명령 슬롯을 독차지하지 못하게 한다).
template <uint32_t Capacity, uint32_t MaxInFlight>
class RenderContexts {
public:
    // 장치에 알리는 번호. 0은 쓰지 않는다.
    static constexpr uint32_t deviceId(uint32_t index) { return index + 1; }

    // windowServer: WindowServer의 컨텍스트면 호스트 창을 더 많이 쓸 수 있다(windowQuota).
    uint32_t reserve(bool windowServer = false)
    {
        for (uint32_t i = 0; i < Capacity; ++i) {
            if (mContexts[i].state == ContextState::Free) {
                mContexts[i] = Context{};
                mContexts[i].state = ContextState::Creating;
                mContexts[i].windowServer = windowServer;
                return i;
            }
        }
        return kNoContext;
    }

    // 장치에 만들었다. 만드는 사이 잃었으면 false이고 자리를 놓는다.
    bool activate(uint32_t index)
    {
        if (!isState(index, ContextState::Creating)) {
            return false;
        }
        if (mContexts[index].lost) {
            mContexts[index] = Context{};
            return false;
        }
        mContexts[index].state = ContextState::Active;
        return true;
    }

    // 장치에 만들지 못했다.
    void abandon(uint32_t index)
    {
        if (isState(index, ContextState::Creating)) {
            mContexts[index] = Context{};
        }
    }

    bool isActive(uint32_t index) const { return isState(index, ContextState::Active) && !mContexts[index].lost; }
    bool isWindowServer(uint32_t index) const { return index < Capacity && mContexts[index].windowServer; }
    bool isLost(uint32_t index) const { return index < Capacity && mContexts[index].lost; }
    bool hasRoom(uint32_t index) const { return isActive(index) && mContexts[index].inFlight < MaxInFlight; }
    uint32_t inFlight(uint32_t index) const { return index < Capacity ? mContexts[index].inFlight : 0; }
    ContextState state(uint32_t index) const { return index < Capacity ? mContexts[index].state : ContextState::Free; }

    // 제출 하나의 순번을 정한다. 링에 올리지 못하면 바로 cancelSubmit을 부른다.
    bool beginSubmit(uint32_t index, uint32_t ring, uint64_t &sequence)
    {
        if (!hasRoom(index) || ring >= kRingsPerContext) {
            return false;
        }
        sequence = ++mContexts[index].rings[ring].issued;
        ++mContexts[index].inFlight;
        return true;
    }

    // 방금 정한 순번을 되돌린다 (그 사이 다른 제출이 없어야 한다).
    bool cancelSubmit(uint32_t index, uint32_t ring, uint64_t sequence)
    {
        if (index >= Capacity || ring >= kRingsPerContext || mContexts[index].inFlight == 0 ||
            mContexts[index].rings[ring].issued != sequence || sequence == 0) {
            return false;
        }
        --mContexts[index].rings[ring].issued;
        --mContexts[index].inFlight;
        return true;
    }

    // 장치가 제출을 끝냈거나(ok) 오류·reset으로 버려졌다(!ok).
    void endSubmit(uint32_t index, uint32_t ring, uint64_t sequence, bool ok)
    {
        if (index >= Capacity || ring >= kRingsPerContext || mContexts[index].inFlight == 0) {
            return;
        }
        Context &context = mContexts[index];
        --context.inFlight;
        if (!ok) {
            context.lost = true;
        } else if (sequence > context.rings[ring].completed) {
            context.rings[ring].completed = sequence;  // 응답 순서가 바뀌어도 뒤로 가지 않는다
        }
        if (context.state == ContextState::Zombie && context.inFlight == 0) {
            context = Context{};
        }
    }

    FenceStatus fence(uint32_t index, uint32_t ring, uint64_t sequence) const
    {
        if (index >= Capacity || ring >= kRingsPerContext || sequence == 0) {
            return FenceStatus::Invalid;
        }
        const Context &context = mContexts[index];
        if (context.state != ContextState::Active && context.state != ContextState::Closing) {
            return FenceStatus::Invalid;
        }
        if (sequence > context.rings[ring].issued) {
            return FenceStatus::Invalid;
        }
        if (sequence <= context.rings[ring].completed) {
            return FenceStatus::Signaled;
        }
        return context.lost ? FenceStatus::Lost : FenceStatus::Pending;
    }

    // 장치 reset: 살아 있는 컨텍스트를 모두 잃은 것으로 표시한다.
    void loseAll()
    {
        for (Context &context : mContexts) {
            if (context.state != ContextState::Free) {
                context.lost = true;
            }
        }
    }

    bool beginClose(uint32_t index)
    {
        if (!isState(index, ContextState::Active)) {
            return false;
        }
        mContexts[index].state = ContextState::Closing;
        return true;
    }

    // 장치에서 없앴다. 끝나지 않은 제출이 남았으면 자리를 다시 쓰지 않도록 Zombie로 둔다.
    void finishClose(uint32_t index)
    {
        if (!isState(index, ContextState::Closing)) {
            return;
        }
        if (mContexts[index].inFlight == 0) {
            mContexts[index] = Context{};
        } else {
            mContexts[index].state = ContextState::Zombie;
        }
    }

    uint32_t count(ContextState wanted) const
    {
        uint32_t found = 0;
        for (const Context &context : mContexts) {
            found += context.state == wanted ? 1 : 0;
        }
        return found;
    }

private:
    struct Timeline {
        uint64_t issued = 0;
        uint64_t completed = 0;
    };

    struct Context {
        ContextState state = ContextState::Free;
        bool lost = false;
        bool windowServer = false;
        uint32_t inFlight = 0;
        Timeline rings[kRingsPerContext] = {};
    };

    bool isState(uint32_t index, ContextState wanted) const
    {
        return index < Capacity && mContexts[index].state == wanted;
    }

    Context mContexts[Capacity] = {};
};

} // namespace vv::render
