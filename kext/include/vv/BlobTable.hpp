// blob resource의 표와 수명 (WI-7.006, REQ-083, REQ-086, VENUS-DESIGN §4.5).
// 핸들은 (세대 << 16 | 번호 + 1)이다. 놓은 핸들이나 다른 컨텍스트의 핸들은 받지 않는다 (NFR-014).
// 장치에 명령을 보내는 동안에는 중간 상태에 두어, 같은 blob에 다른 작업이 겹치지 않게 한다.
//
// 동시성 전제: 같은 직렬화 문맥(명령 게이트)에서만 부른다.
#pragma once

#include <stddef.h>
#include <stdint.h>

namespace vv::render {

enum class BlobState : uint32_t {
    Free,
    Creating,
    Ready,      // 장치에 있다. 매핑 안 됨
    Mapping,
    Mapped,
    Unmapping,
    Destroying,
    Stuck,      // 호스트 매핑을 해제하지 못했다. 창 범위를 다시 쓰면 위험하므로 장치 reset까지 남긴다
};

inline constexpr uint32_t kNoBlob = UINT32_MAX;
inline constexpr uint32_t kMaxBlobs = 4096;
inline constexpr uint32_t kMaxBlobsPerContext = 1024;

struct Blob {
    BlobState state;
    uint32_t generation;
    uint32_t context;
    uint32_t resourceId;
    uint32_t epoch;         // 만든 때의 장치 복구 횟수. 다르면 장치에는 이미 없다
    uint64_t size;          // page 단위로 올린 크기
    uint64_t windowOffset;  // Mapping·Mapped·Unmapping·Stuck일 때만
};

class BlobTable {
public:
    static constexpr uint32_t kIndexBits = 16;
    static constexpr uint32_t kIndexMask = (1u << kIndexBits) - 1;
    static constexpr uint32_t kGenerationMask = (1u << (32 - kIndexBits)) - 1;

    // storage는 0으로 채워져 있어야 한다.
    bool init(Blob *storage, uint32_t capacity)
    {
        if (storage == nullptr || capacity == 0 || capacity > kMaxBlobs) {
            return false;
        }
        mBlobs = storage;
        mCapacity = capacity;
        return true;
    }

    uint32_t capacity() const { return mCapacity; }

    // 자리를 잡아 Creating으로 둔다. 가득 찼거나 컨텍스트 몫을 넘으면 kNoBlob.
    uint32_t reserve(uint32_t context, uint64_t size, uint32_t epoch, uint32_t resourceId)
    {
        uint32_t freeIndex = kNoBlob;
        uint32_t owned = 0;
        for (uint32_t i = 0; i < mCapacity; ++i) {
            if (mBlobs[i].state == BlobState::Free) {
                freeIndex = freeIndex == kNoBlob ? i : freeIndex;
            } else if (mBlobs[i].context == context) {
                ++owned;
            }
        }
        if (freeIndex == kNoBlob || owned >= kMaxBlobsPerContext) {
            return kNoBlob;
        }
        const uint32_t generation = (mBlobs[freeIndex].generation + 1) & kGenerationMask;
        mBlobs[freeIndex] = Blob{BlobState::Creating, generation, context, resourceId, epoch, size, 0};
        return freeIndex;
    }

    uint32_t handle(uint32_t index) const { return (mBlobs[index].generation << kIndexBits) | (index + 1); }

    // 핸들이 가리키는 자리. 없거나, 세대가 다르거나, 주인이 다르면 kNoBlob.
    uint32_t find(uint32_t handleValue, uint32_t context) const
    {
        const uint32_t number = handleValue & kIndexMask;
        if (number == 0 || number > mCapacity) {
            return kNoBlob;
        }
        const Blob &blob = mBlobs[number - 1];
        if (blob.state == BlobState::Free || blob.generation != handleValue >> kIndexBits || blob.context != context) {
            return kNoBlob;
        }
        return number - 1;
    }

    const Blob *at(uint32_t index) const { return index < mCapacity ? &mBlobs[index] : nullptr; }

    bool move(uint32_t index, BlobState from, BlobState to)
    {
        if (index >= mCapacity || mBlobs[index].state != from) {
            return false;
        }
        mBlobs[index].state = to;
        return true;
    }

    void setWindowOffset(uint32_t index, uint64_t offset)
    {
        if (index < mCapacity) {
            mBlobs[index].windowOffset = offset;
        }
    }

    // 컨텍스트가 없어졌지만 놓을 수 없는(Stuck) blob의 주인을 지운다. 같은 번호의 새 컨텍스트 몫으로 세지 않게 한다.
    void disown(uint32_t index)
    {
        if (index < mCapacity && mBlobs[index].state != BlobState::Free) {
            mBlobs[index].context = kNoBlob;
        }
    }

    // 세대는 남겨 두어 놓은 핸들이 새 blob을 가리키지 않게 한다.
    void release(uint32_t index)
    {
        if (index < mCapacity && mBlobs[index].state != BlobState::Free) {
            const uint32_t generation = mBlobs[index].generation;
            mBlobs[index] = Blob{};
            mBlobs[index].generation = generation;
        }
    }

    // 컨텍스트가 가진 blob을 start부터 찾는다. 없으면 kNoBlob.
    uint32_t nextOf(uint32_t context, uint32_t start) const
    {
        for (uint32_t i = start; i < mCapacity; ++i) {
            if (mBlobs[i].state != BlobState::Free && mBlobs[i].context == context) {
                return i;
            }
        }
        return kNoBlob;
    }

    // 컨텍스트가 창에서 차지한 바이트. Stuck도 센다(범위가 아직 묶여 있다).
    uint64_t windowBytes(uint32_t context) const
    {
        uint64_t total = 0;
        for (uint32_t i = 0; i < mCapacity; ++i) {
            const Blob &blob = mBlobs[i];
            const bool holdsWindow = blob.state == BlobState::Mapping || blob.state == BlobState::Mapped ||
                                     blob.state == BlobState::Unmapping || blob.state == BlobState::Stuck;
            if (holdsWindow && blob.context == context) {
                total += blob.size;
            }
        }
        return total;
    }

    uint32_t count(BlobState state) const
    {
        uint32_t found = 0;
        for (uint32_t i = 0; i < mCapacity; ++i) {
            found += mBlobs[i].state == state ? 1 : 0;
        }
        return found;
    }

private:
    Blob *mBlobs = nullptr;
    uint32_t mCapacity = 0;
};

// QEMU는 매핑한 blob마다 resource 번호로 이름 붙인 객체를 만들고, 장치 reset이나 게스트 재부팅 때 지우지 않는다.
// 같은 번호를 다시 매핑하면 QEMU가 abort하므로(10.0.13 소스 확인) 번호가 부팅을 넘어서도 겹치지 않아야 한다.
// 시각(초)마다 256개씩 건너뛴 곳에서 시작한다. 2D resource 번호(1부터)와도 겹치지 않는다.
inline constexpr uint32_t kBlobIdBase = 0x40000000u;
inline constexpr uint32_t kBlobIdSpan = 0x40000000u;
inline constexpr uint32_t kBlobIdsPerSecond = 256;

constexpr uint32_t blobIdSeed(uint64_t calendarSeconds)
{
    return static_cast<uint32_t>((calendarSeconds * kBlobIdsPerSecond) % kBlobIdSpan);
}

constexpr uint32_t blobIdFor(uint32_t seed, uint32_t counter)
{
    return kBlobIdBase + static_cast<uint32_t>((uint64_t{seed} + counter) % kBlobIdSpan);
}

} // namespace vv::render
