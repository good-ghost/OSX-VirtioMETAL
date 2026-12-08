// hostmem 창의 범위 할당기 (WI-7.003, REQ-083, VENUS-DESIGN §4.4).
// 쓰는 범위를 시작 순서로 늘어놓고 첫 빈틈(first-fit)을 준다. 메모리는 호출자가 준다(커널: IOMalloc, 테스트: 배열).
// 동시성 전제: 같은 직렬화 문맥에서만 부른다.
#pragma once

#include <stddef.h>
#include <stdint.h>

namespace vv {

class RangeAllocator {
public:
    struct Range {
        uint64_t offset;
        uint64_t length;
    };

    // storage[capacity]에 범위를 적는다. size와 granule은 바이트, granule은 2의 거듭제곱이고 size는 그 배수여야 한다.
    bool init(Range *storage, size_t capacity, uint64_t size, uint64_t granule)
    {
        if (storage == nullptr || capacity == 0 || granule == 0 || (granule & (granule - 1)) != 0 || size == 0 ||
            size % granule != 0) {
            return false;
        }
        mRanges = storage;
        mCapacity = capacity;
        mCount = 0;
        mSize = size;
        mGranule = granule;
        mUsed = 0;
        return true;
    }

    // bytes를 granule로 올려 잡는다. 성공하면 시작 위치와 실제 길이를 남긴다.
    bool allocate(uint64_t bytes, Range &out)
    {
        if (mRanges == nullptr || bytes == 0 || bytes > mSize || mCount >= mCapacity) {
            return false;
        }
        // bytes <= mSize이고 mSize가 granule의 배수라 올림 결과도 mSize를 넘지 않는다(넘침 없음).
        const uint64_t remainder = bytes % mGranule;
        const uint64_t length = remainder == 0 ? bytes : bytes + (mGranule - remainder);
        uint64_t start = 0;
        size_t index = 0;
        for (; index < mCount; ++index) {
            if (mRanges[index].offset - start >= length) {
                break;
            }
            start = mRanges[index].offset + mRanges[index].length;
        }
        if (mSize - start < length) {
            return false;
        }
        for (size_t i = mCount; i > index; --i) {
            mRanges[i] = mRanges[i - 1];
        }
        mRanges[index] = Range{start, length};
        ++mCount;
        mUsed += length;
        out = mRanges[index];
        return true;
    }

    // allocate가 준 시작 위치로 돌려준다. 잡혀 있지 않은 위치(두 번 돌려주기 포함)면 false.
    bool free(uint64_t offset)
    {
        size_t low = 0;
        size_t high = mCount;
        while (low < high) {
            const size_t middle = low + (high - low) / 2;
            if (mRanges[middle].offset < offset) {
                low = middle + 1;
            } else {
                high = middle;
            }
        }
        if (low == mCount || mRanges[low].offset != offset) {
            return false;
        }
        mUsed -= mRanges[low].length;
        for (size_t i = low + 1; i < mCount; ++i) {
            mRanges[i - 1] = mRanges[i];
        }
        --mCount;
        return true;
    }

    uint64_t size() const { return mSize; }
    uint64_t usedBytes() const { return mUsed; }
    size_t count() const { return mCount; }

private:
    Range *mRanges = nullptr;
    size_t mCapacity = 0;
    size_t mCount = 0;
    uint64_t mSize = 0;
    uint64_t mGranule = 0;
    uint64_t mUsed = 0;
};

} // namespace vv
