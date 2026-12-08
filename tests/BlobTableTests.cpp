#include "TestMain.hpp"

#include <set>
#include <vector>

#include "vv/BlobTable.hpp"

using namespace vv::render;

namespace {
struct Fixture {
    std::vector<Blob> storage;
    BlobTable table;
    explicit Fixture(uint32_t capacity) : storage(capacity) { VV_EXPECT(table.init(storage.data(), capacity)); }
};

uint32_t makeReady(BlobTable &table, uint32_t context, uint64_t size = 4096)
{
    const uint32_t index = table.reserve(context, size, 0, 7);
    VV_EXPECT(table.move(index, BlobState::Creating, BlobState::Ready));
    return index;
}
} // namespace

VV_TEST(blob_init_rejectsBadArguments)
{
    Blob one{};
    BlobTable table;
    VV_EXPECT(!table.init(nullptr, 1) && !table.init(&one, 0) && !table.init(&one, kMaxBlobs + 1));
    VV_EXPECT(table.reserve(0, 1, 0, 1) == kNoBlob && table.find(1, 0) == kNoBlob);
}

VV_TEST(blob_handle_checksOwnerAndGeneration)
{
    Fixture f(4);
    const uint32_t index = makeReady(f.table, 1);
    const uint32_t handle = f.table.handle(index);
    VV_EXPECT(handle != 0 && f.table.find(handle, 1) == index);
    VV_EXPECT(f.table.find(handle, 2) == kNoBlob);  // 다른 컨텍스트
    f.table.release(index);
    VV_EXPECT(f.table.find(handle, 1) == kNoBlob);
    const uint32_t again = makeReady(f.table, 1);
    VV_EXPECT(again == index && f.table.handle(again) != handle);
    VV_EXPECT(f.table.find(handle, 1) == kNoBlob);  // 같은 자리를 다시 써도 옛 핸들은 통하지 않는다
}

VV_TEST(blob_handle_garbageRejected)
{
    Fixture f(4);
    makeReady(f.table, 0);
    for (uint32_t bad : {0u, 5u, 0xFFFFu, 0xFFFFFFFFu, 0x00010000u}) {
        VV_EXPECT(f.table.find(bad, 0) == kNoBlob);
    }
}

VV_TEST(blob_generation_wrapsWithinBits)
{
    Fixture f(1);
    for (uint32_t i = 0; i < BlobTable::kGenerationMask + 3; ++i) {
        const uint32_t index = makeReady(f.table, 0);
        VV_EXPECT(f.table.find(f.table.handle(index), 0) == index);
        f.table.release(index);
    }
}

VV_TEST(blob_capacity_andPerContextLimit)
{
    Fixture f(kMaxBlobsPerContext + 8);
    for (uint32_t i = 0; i < kMaxBlobsPerContext; ++i) {
        VV_EXPECT(f.table.reserve(1, 4096, 0, i + 1) != kNoBlob);
    }
    VV_EXPECT(f.table.reserve(1, 4096, 0, 1) == kNoBlob);
    for (uint32_t i = 0; i < 8; ++i) {
        VV_EXPECT(f.table.reserve(2, 4096, 0, 1) != kNoBlob);
    }
    VV_EXPECT(f.table.reserve(2, 4096, 0, 1) == kNoBlob);  // 표가 찼다
}

VV_TEST(blob_move_refusesWrongState)
{
    Fixture f(2);
    const uint32_t index = makeReady(f.table, 0);
    VV_EXPECT(!f.table.move(index, BlobState::Mapped, BlobState::Unmapping));
    VV_EXPECT(f.table.move(index, BlobState::Ready, BlobState::Mapping));
    VV_EXPECT(!f.table.move(index, BlobState::Ready, BlobState::Mapping));     // 두 번 매핑
    VV_EXPECT(!f.table.move(index, BlobState::Ready, BlobState::Destroying));  // 매핑 중 해제
    VV_EXPECT(!f.table.move(kNoBlob, BlobState::Free, BlobState::Ready));
}

VV_TEST(blob_windowBytes_countsOnlyHolders)
{
    Fixture f(6);
    const uint32_t a = makeReady(f.table, 1, 4096);
    const uint32_t b = makeReady(f.table, 1, 8192);
    const uint32_t c = makeReady(f.table, 2, 16384);
    VV_EXPECT(f.table.windowBytes(1) == 0);
    f.table.move(a, BlobState::Ready, BlobState::Mapping);
    f.table.move(b, BlobState::Ready, BlobState::Mapped);
    f.table.move(c, BlobState::Ready, BlobState::Mapped);
    VV_EXPECT(f.table.windowBytes(1) == 12288 && f.table.windowBytes(2) == 16384);
    f.table.move(b, BlobState::Mapped, BlobState::Stuck);
    f.table.move(a, BlobState::Mapping, BlobState::Ready);
    VV_EXPECT(f.table.windowBytes(1) == 8192);
}

VV_TEST(blob_nextOf_visitsOnlyOwner)
{
    Fixture f(6);
    makeReady(f.table, 1);
    makeReady(f.table, 2);
    makeReady(f.table, 1);
    std::set<uint32_t> seen;
    for (uint32_t i = f.table.nextOf(1, 0); i != kNoBlob; i = f.table.nextOf(1, i + 1)) {
        seen.insert(i);
    }
    VV_EXPECT(seen.size() == 2 && f.table.at(*seen.begin())->context == 1);
    VV_EXPECT(f.table.nextOf(3, 0) == kNoBlob && f.table.nextOf(1, 100) == kNoBlob);
}

VV_TEST(blobId_distinctAcrossBoots)
{
    const uint64_t bootA = 1796000000;
    const uint64_t bootB = bootA + 30;  // 30초 뒤 재부팅
    std::set<uint32_t> used;
    for (uint32_t i = 0; i < 30 * kBlobIdsPerSecond; ++i) {
        used.insert(blobIdFor(blobIdSeed(bootA), i));
    }
    for (uint32_t i = 0; i < 1000; ++i) {
        VV_EXPECT(used.count(blobIdFor(blobIdSeed(bootB), i)) == 0);
    }
}

VV_TEST(blobId_staysInRange)
{
    for (uint64_t seconds : {uint64_t{0}, uint64_t{1796000000}, UINT64_MAX / 1024}) {
        for (uint32_t counter : {0u, 1u, kBlobIdSpan - 1, UINT32_MAX}) {
            const uint32_t id = blobIdFor(blobIdSeed(seconds), counter);
            VV_EXPECT(id >= kBlobIdBase && id - kBlobIdBase < kBlobIdSpan);
        }
    }
}
