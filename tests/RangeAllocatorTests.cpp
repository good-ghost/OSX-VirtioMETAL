#include "TestMain.hpp"

#include <vector>

#include "vv/RangeAllocator.hpp"

using vv::RangeAllocator;
using Range = RangeAllocator::Range;

namespace {
constexpr uint64_t kPage = 4096;

struct Fixture {
    std::vector<Range> storage;
    RangeAllocator allocator;
    Fixture(size_t capacity, uint64_t size) : storage(capacity)
    {
        VV_EXPECT(allocator.init(storage.data(), capacity, size, kPage));
    }
};
} // namespace

VV_TEST(range_init_rejectsBadArguments)
{
    Range storage[2];
    RangeAllocator a;
    VV_EXPECT(!a.init(nullptr, 2, kPage, kPage));
    VV_EXPECT(!a.init(storage, 0, kPage, kPage));
    VV_EXPECT(!a.init(storage, 2, 0, kPage));
    VV_EXPECT(!a.init(storage, 2, kPage, 0));
    VV_EXPECT(!a.init(storage, 2, kPage * 3, 3000));  // 2의 거듭제곱이 아님
    VV_EXPECT(!a.init(storage, 2, kPage + 1, kPage)); // 배수가 아님
    Range out{};
    VV_EXPECT(!a.allocate(1, out) && !a.free(0));     // 초기화 전
}

VV_TEST(range_allocate_roundsUpAndPacks)
{
    Fixture f(8, kPage * 8);
    Range a{}, b{};
    VV_EXPECT(f.allocator.allocate(1, a) && a.offset == 0 && a.length == kPage);
    VV_EXPECT(f.allocator.allocate(kPage + 1, b) && b.offset == kPage && b.length == kPage * 2);
    VV_EXPECT(f.allocator.usedBytes() == kPage * 3 && f.allocator.count() == 2);
}

VV_TEST(range_allocate_wholeWindow)
{
    Fixture f(4, kPage * 4);
    Range a{}, b{};
    VV_EXPECT(f.allocator.allocate(kPage * 4, a) && a.offset == 0);
    VV_EXPECT(!f.allocator.allocate(1, b));
    VV_EXPECT(f.allocator.free(0));
    VV_EXPECT(f.allocator.allocate(kPage * 4 - 1, b) && b.length == kPage * 4);
}

VV_TEST(range_allocate_rejectsZeroTooLargeAndOverflow)
{
    Fixture f(4, kPage * 4);
    Range out{};
    VV_EXPECT(!f.allocator.allocate(0, out));
    VV_EXPECT(!f.allocator.allocate(kPage * 4 + 1, out));
    VV_EXPECT(!f.allocator.allocate(UINT64_MAX, out));
    VV_EXPECT(!f.allocator.allocate(UINT64_MAX - kPage + 2, out));
    VV_EXPECT(f.allocator.usedBytes() == 0);
}

VV_TEST(range_hugeWindow_doesNotOverflow)
{
    const uint64_t size = UINT64_MAX - (kPage - 1);  // page 배수 중 가장 큰 값
    Fixture f(4, size);
    Range a{}, b{};
    VV_EXPECT(f.allocator.allocate(size - kPage, a));
    VV_EXPECT(f.allocator.allocate(kPage, b) && b.offset == size - kPage);
    VV_EXPECT(!f.allocator.allocate(1, b));
}

VV_TEST(range_free_rejectsUnknownAndDouble)
{
    Fixture f(4, kPage * 4);
    Range a{};
    VV_EXPECT(f.allocator.allocate(kPage * 2, a));
    VV_EXPECT(!f.allocator.free(kPage));       // 범위 가운데
    VV_EXPECT(!f.allocator.free(kPage * 4));
    VV_EXPECT(f.allocator.free(a.offset));
    VV_EXPECT(!f.allocator.free(a.offset));
    VV_EXPECT(f.allocator.usedBytes() == 0 && f.allocator.count() == 0);
}

VV_TEST(range_fragmentation_reusesGapsFirstFit)
{
    Fixture f(8, kPage * 6);
    Range r[6] = {};
    for (auto &x : r) {
        VV_EXPECT(f.allocator.allocate(kPage, x));
    }
    VV_EXPECT(f.allocator.free(r[1].offset) && f.allocator.free(r[3].offset) && f.allocator.free(r[4].offset));
    Range big{}, small{}, none{};
    VV_EXPECT(!f.allocator.allocate(kPage * 3, none));  // 모두 합치면 3 page지만 이어져 있지 않다
    VV_EXPECT(f.allocator.allocate(kPage * 2, big) && big.offset == kPage * 3);
    VV_EXPECT(f.allocator.allocate(kPage, small) && small.offset == kPage);
    VV_EXPECT(f.allocator.usedBytes() == f.allocator.size());
}

VV_TEST(range_recordsExhausted_failsCleanly)
{
    Fixture f(2, kPage * 8);
    Range a{}, b{}, c{};
    VV_EXPECT(f.allocator.allocate(kPage, a) && f.allocator.allocate(kPage, b));
    VV_EXPECT(!f.allocator.allocate(kPage, c));  // 자리는 있지만 기록 칸이 없다
    VV_EXPECT(f.allocator.free(a.offset));
    VV_EXPECT(f.allocator.allocate(kPage, c) && c.offset == a.offset);
}

VV_TEST(range_randomized_neverOverlaps)
{
    constexpr size_t kPages = 64;
    Fixture f(kPages, kPage * kPages);
    std::vector<Range> live;
    std::vector<int> owner(kPages, 0);
    uint32_t seed = 12345;
    auto next = [&seed]() { return seed = seed * 1103515245u + 12345u; };
    for (int step = 0; step < 20000; ++step) {
        if ((next() >> 16) % 2 == 0 || live.empty()) {
            Range out{};
            const uint64_t bytes = 1 + (next() >> 8) % (kPage * 8);
            if (f.allocator.allocate(bytes, out)) {
                VV_EXPECT(out.length >= bytes && out.offset + out.length <= f.allocator.size());
                for (uint64_t p = out.offset / kPage; p < (out.offset + out.length) / kPage; ++p) {
                    VV_EXPECT(owner[p] == 0);
                    owner[p] = 1;
                }
                live.push_back(out);
            }
        } else {
            const size_t i = (next() >> 16) % live.size();
            VV_EXPECT(f.allocator.free(live[i].offset));
            for (uint64_t p = live[i].offset / kPage; p < (live[i].offset + live[i].length) / kPage; ++p) {
                owner[p] = 0;
            }
            live.erase(live.begin() + static_cast<long>(i));
        }
        uint64_t used = 0;
        for (const Range &r : live) {
            used += r.length;
        }
        VV_EXPECT(used == f.allocator.usedBytes() && live.size() == f.allocator.count());
    }
    for (const Range &r : live) {
        VV_EXPECT(f.allocator.free(r.offset));
    }
    VV_EXPECT(f.allocator.usedBytes() == 0);
}
