// VirtioGpuDevice의 blob resource (WI-7.006, REQ-083, REQ-086). 호스트 메모리를 hostmem 창을 거쳐 task에 매핑한다.
//
// 순서 규칙 (VENUS-DESIGN §4.5): task의 매핑을 먼저 없애고, 그다음 호스트 매핑을 해제하고, 그다음 창 범위를 돌려준다.
// 매핑이 남은 채 창이 비면 게스트가 빈 주소를 읽는다. 장치를 reset할 때도 매핑부터 없앤다(revokeBlobMappings).
// 호스트 매핑을 해제하지 못하면 그 범위는 다시 쓰지 않는다(Stuck).
//
// 장치에 명령을 보내는 동안에는 게이트를 놓으므로, 그 사이 장치가 reset됐는지 복구 횟수(epoch)로 확인한다.
#include "VirtioGpuDevice.hpp"
#include "VirtioGpuDeviceGate.hpp"
#include "VirtioGpuDevicePrivate.hpp"

#include <IOKit/IODeviceMemory.h>
#include <IOKit/IOLib.h>

#include "VVLog.hpp"
#include "VirtioPciTransport.hpp"

namespace {
namespace v = vv::virtio;
namespace r = vv::render;
using namespace vv::gpudevice;

constexpr uint32_t kAllowedBlobFlags = v::gpu::kBlobFlagMappable | v::gpu::kBlobFlagShareable;
// 매핑하지 않는 GPU 메모리까지 생각한 한도. 매핑할 수 있는 크기는 창의 절반(windowQuota)이 따로 막는다.
constexpr uint64_t kMaxBlobBytes = uint64_t{1} << 36;
// 다른 작업(매핑 중 등)이 끝나기를 기다리는 한도와 간격.
constexpr uint32_t kBlobReleaseWaitMs = kBlobMapTimeoutMs + 1000;
constexpr uint32_t kBlobReleasePollMs = 5;
// 자체 시험
constexpr uint32_t kMaxBlobTestCount = 10000;
constexpr uint64_t kBlobTestBytes = 1024 * 1024;
constexpr uint32_t kBlobTestMultiplier = 2654435761u;  // 위치마다 다른 값을 만드는 홀수

// 장치가 알려 준 캐시 속성으로 매핑 방법과 실제 속성을 정한다.
// x86 XNU는 관리 대상이 아닌 물리 주소(장치 메모리)의 페이지 표 항목에 항상 캐시 금지를 켠다
// (pmap_get_cache_attributes, xnu-11417.140.69). 그래서 cached를 요청해도 UC-가 되어 쓰기가 4바이트당 100 ns쯤
// 걸린다(T-11 실측). write-combine은 그 위에 PAT를 더해 적용되므로 쓰기가 빠르다(0.35 ns). cached 대신 이것을 쓴다.
// 대가: 읽기는 캐시되지 않고, 쓰기 순서가 보장되지 않아 쓰는 쪽이 sfence로 순서를 맞춰야 한다.
bool cacheOptions(uint32_t mapInfo, IOOptionBits *options, uint32_t *actual)
{
    switch (mapInfo & v::gpu::kMapCacheMask) {
    case v::gpu::kMapCacheCached:
    case v::gpu::kMapCacheWriteCombine:
        *options = kIOMapWriteCombineCache;
        *actual = v::gpu::kMapCacheWriteCombine;
        return true;
    case v::gpu::kMapCacheUncached:
        *options = kIOMapInhibitCache;
        *actual = v::gpu::kMapCacheUncached;
        return true;
    default: return false;
    }
}

// write-combine 버퍼에 남은 쓰기를 내보낸다.
void flushWrites()
{
    __asm__ volatile("mfence" ::: "memory");
}

template <typename Request>
Request makeRequest(v::gpu::CtrlType type, uint32_t contextId)
{
    Request request{};
    request.hdr.type = static_cast<uint32_t>(type);
    request.hdr.ctxId = contextId;
    return request;
}
} // namespace

bool VirtioGpuDevice::allocateBlobState()
{
    mBlobStorage = static_cast<r::Blob *>(IOMallocZero(sizeof(r::Blob) * r::kMaxBlobs));
    mWindowRanges = static_cast<vv::RangeAllocator::Range *>(IOMallocZero(sizeof(vv::RangeAllocator::Range) * r::kMaxBlobs));
    mBlobMaps = static_cast<IOMemoryMap **>(IOMallocZero(sizeof(IOMemoryMap *) * r::kMaxBlobs));
    if (mBlobStorage == nullptr || mWindowRanges == nullptr || mBlobMaps == nullptr ||
        !mBlobs.init(mBlobStorage, r::kMaxBlobs) ||
        !mWindow.init(mWindowRanges, r::kMaxBlobs, mHostWindow.length, v::pci::kSharedRegionAlign)) {
        freeBlobState();
        return false;
    }
    return true;
}

void VirtioGpuDevice::freeBlobState()
{
    mBlobs = r::BlobTable{};
    mWindow = vv::RangeAllocator{};
    if (mBlobStorage != nullptr) {
        IOFree(mBlobStorage, sizeof(r::Blob) * r::kMaxBlobs);
        mBlobStorage = nullptr;
    }
    if (mWindowRanges != nullptr) {
        IOFree(mWindowRanges, sizeof(vv::RangeAllocator::Range) * r::kMaxBlobs);
        mWindowRanges = nullptr;
    }
    if (mBlobMaps != nullptr) {
        IOFree(mBlobMaps, sizeof(IOMemoryMap *) * r::kMaxBlobs);
        mBlobMaps = nullptr;
    }
}

uint32_t VirtioGpuDevice::allocateBlobId()
{
    // 게이트 안에서 부른다. 부팅 직후에는 시계가 맞지 않을 수 있어 처음 쓸 때 정한다 (BlobTable.hpp blobIdSeed 설명).
    if (!mBlobIdSeeded) {
        clock_sec_t seconds = 0;
        clock_usec_t microseconds = 0;
        clock_get_calendar_microtime(&seconds, &microseconds);
        mBlobIdSeed = r::blobIdSeed(static_cast<uint64_t>(seconds));
        mBlobIdSeeded = true;
        VV_LOG_INFO("gpu: blob ids start at 0x%08x", r::blobIdFor(mBlobIdSeed, 0));
    }
    return r::blobIdFor(mBlobIdSeed, static_cast<uint32_t>(OSIncrementAtomic(&mBlobIdCounter)));
}

IOReturn VirtioGpuDevice::sendContextResource(v::gpu::CtrlType type, uint32_t context, uint32_t resourceId)
{
    auto request = makeRequest<v::gpu::CtxResource>(type, RenderContexts::deviceId(context));
    request.resourceId = resourceId;
    v::gpu::CtrlHdr response{};
    return sendCommand(&request, sizeof(request), &response, sizeof(response), v::gpu::CtrlType::RespOkNodata,
                       resourceId, nullptr, v::SlotClass::Render);
}

IOReturn VirtioGpuDevice::hostMapBlob(uint32_t context, uint32_t resourceId, uint64_t offset, uint32_t *cacheOut)
{
    auto request =
        makeRequest<v::gpu::ResourceMapBlob>(v::gpu::CtrlType::CmdResourceMapBlob, RenderContexts::deviceId(context));
    request.resourceId = resourceId;
    request.offset = offset;
    v::gpu::RespMapInfo response{};
    const IOReturn ret = sendCommand(&request, sizeof(request), &response, sizeof(response),
                                     v::gpu::CtrlType::RespOkMapInfo, resourceId, nullptr, v::SlotClass::Render,
                                     kBlobMapTimeoutMs);
    *cacheOut = response.mapInfo;
    return ret;
}

IOReturn VirtioGpuDevice::hostUnmapBlob(uint32_t context, uint32_t resourceId)
{
    auto request = makeRequest<v::gpu::ResourceUnmapBlob>(v::gpu::CtrlType::CmdResourceUnmapBlob,
                                                          RenderContexts::deviceId(context));
    request.resourceId = resourceId;
    v::gpu::CtrlHdr response{};
    return sendCommand(&request, sizeof(request), &response, sizeof(response), v::gpu::CtrlType::RespOkNodata,
                       resourceId, nullptr, v::SlotClass::Render, kBlobMapTimeoutMs);
}

IOReturn VirtioGpuDevice::createBlob(uint32_t context, uint32_t flags, uint64_t size, uint64_t blobId,
                                     uint32_t *handleOut, uint32_t *resourceIdOut)
{
    if (!isRenderReady()) {
        return kIOReturnNotReady;
    }
    if ((flags & ~kAllowedBlobFlags) != 0 || size == 0 || size > kMaxBlobBytes ||
        size % v::pci::kSharedRegionAlign != 0) {
        return kIOReturnBadArgument;
    }
    uint32_t index = r::kNoBlob;
    uint32_t resourceId = 0;
    uint32_t epoch = 0;
    IOReturn ret = inGate([&, this]() -> IOReturn {
        if (!mContexts.isActive(context)) {
            return mContexts.isLost(context) ? kIOReturnAborted : kIOReturnBadArgument;
        }
        resourceId = allocateBlobId();
        epoch = mRecoveries;
        index = mBlobs.reserve(context, size, epoch, resourceId);
        return index != r::kNoBlob ? kIOReturnSuccess : kIOReturnNoResources;
    });
    if (ret != kIOReturnSuccess) {
        return ret;
    }
    auto request = makeRequest<v::gpu::ResourceCreateBlob>(v::gpu::CtrlType::CmdResourceCreateBlob,
                                                           RenderContexts::deviceId(context));
    request.resourceId = resourceId;
    request.blobMem = v::gpu::kBlobMemHost3d;
    request.blobFlags = flags;
    request.blobId = blobId;
    request.size = size;
    v::gpu::CtrlHdr response{};
    ret = sendCommand(&request, sizeof(request), &response, sizeof(response), v::gpu::CtrlType::RespOkNodata,
                      resourceId, nullptr, v::SlotClass::Render);
    if (ret == kIOReturnSuccess) {
        ret = sendContextResource(v::gpu::CtrlType::CmdCtxAttachResource, context, resourceId);
        if (ret != kIOReturnSuccess) {
            unrefResource(resourceId);
        }
    }
    return inGate([&, this]() -> IOReturn {
        if (ret == kIOReturnSuccess && (epoch != mRecoveries || mGivenUp)) {
            ret = kIOReturnAborted;  // 만드는 사이 장치가 reset됐다. 장치에는 이미 없다
        }
        if (ret != kIOReturnSuccess) {
            mBlobs.release(index);
            return ret;
        }
        mBlobs.move(index, r::BlobState::Creating, r::BlobState::Ready);
        *handleOut = mBlobs.handle(index);
        *resourceIdOut = resourceId;
        return kIOReturnSuccess;
    });
}

IOReturn VirtioGpuDevice::mapBlob(uint32_t context, uint32_t handle, task_t task, mach_vm_address_t *addressOut,
                                  uint64_t *sizeOut, uint32_t *cacheOut)
{
    if (!isRenderReady()) {
        return kIOReturnNotReady;
    }
    uint32_t index = r::kNoBlob;
    r::Blob blob{};
    vv::RangeAllocator::Range range{};
    IOReturn ret = inGate([&, this]() -> IOReturn {
        index = mBlobs.find(handle, context);
        if (index == r::kNoBlob || !mContexts.isActive(context)) {
            return mContexts.isLost(context) ? kIOReturnAborted : kIOReturnBadArgument;
        }
        blob = *mBlobs.at(index);
        if (blob.epoch != mRecoveries) {
            return kIOReturnAborted;
        }
        const uint64_t quota = r::windowQuota(mWindow.size(), mContexts.isWindowServer(context));
        if (blob.size > quota || mBlobs.windowBytes(context) > quota - blob.size) {
            return kIOReturnNoSpace;
        }
        if (blob.state != r::BlobState::Ready) {
            return kIOReturnBusy;
        }
        if (!mWindow.allocate(blob.size, range)) {
            return kIOReturnNoSpace;
        }
        mBlobs.move(index, r::BlobState::Ready, r::BlobState::Mapping);
        mBlobs.setWindowOffset(index, range.offset);
        return kIOReturnSuccess;
    });
    if (ret != kIOReturnSuccess) {
        return ret;
    }
    // 장치가 명령을 거절했으면 창에 놓인 것이 없다. 응답을 받지 못했으면 놓였는지 알 수 없지만, 그때는 시간 초과로
    // 장치가 reset된다.
    uint32_t cache = 0;
    uint32_t actualCache = 0;
    ret = hostMapBlob(context, blob.resourceId, range.offset, &cache);
    const bool hostMapped = ret == kIOReturnSuccess;
    IOMemoryMap *map = nullptr;
    if (hostMapped) {
        IOOptionBits options = 0;
        IODeviceMemory *memory =
            cacheOptions(cache, &options, &actualCache)
                ? mTransport->copySharedMemory(mHostWindow, range.offset, blob.size)
                : nullptr;
        if (memory != nullptr) {
            map = memory->createMappingInTask(task, 0, kIOMapAnywhere | options);
            memory->release();
        }
        ret = map != nullptr ? kIOReturnSuccess : kIOReturnNoMemory;
        if (map == nullptr) {
            VV_LOG_ERR("gpu: blob %u map failed (cache 0x%x)", blob.resourceId, cache);
        }
    }
    bool live = false;
    inGate([&, this]() -> IOReturn {
        live = blob.epoch == mRecoveries && !mGivenUp && !mStopping;
        if (ret == kIOReturnSuccess && live) {
            mBlobMaps[index] = map;
            mBlobs.move(index, r::BlobState::Mapping, r::BlobState::Mapped);
        }
        return kIOReturnSuccess;
    });
    if (ret == kIOReturnSuccess && live) {
        *addressOut = map->getAddress();
        *sizeOut = blob.size;
        *cacheOut = actualCache;
        return kIOReturnSuccess;
    }
    // 되돌린다: task 매핑 → 호스트 매핑 → 창 범위.
    if (map != nullptr) {
        map->unmap();
        map->release();
    }
    const bool hostCleared =
        !hostMapped || !live || hostUnmapBlob(context, blob.resourceId) == kIOReturnSuccess;
    inGate([&, this]() -> IOReturn {
        if (hostCleared || blob.epoch != mRecoveries) {
            mWindow.free(range.offset);
            mBlobs.move(index, r::BlobState::Mapping, r::BlobState::Ready);
        } else {
            mBlobs.move(index, r::BlobState::Mapping, r::BlobState::Stuck);
        }
        return kIOReturnSuccess;
    });
    return ret != kIOReturnSuccess ? ret : kIOReturnAborted;
}

IOReturn VirtioGpuDevice::unmapBlob(uint32_t context, uint32_t handle)
{
    uint32_t index = r::kNoBlob;
    r::Blob blob{};
    IOMemoryMap *map = nullptr;
    bool live = false;
    IOReturn ret = inGate([&, this]() -> IOReturn {
        index = mBlobs.find(handle, context);
        if (index == r::kNoBlob) {
            return kIOReturnBadArgument;
        }
        blob = *mBlobs.at(index);
        if (!mBlobs.move(index, r::BlobState::Mapped, r::BlobState::Unmapping)) {
            return blob.state == r::BlobState::Ready ? kIOReturnNotOpen : kIOReturnBusy;
        }
        map = mBlobMaps[index];
        mBlobMaps[index] = nullptr;
        live = blob.epoch == mRecoveries && !mGivenUp;
        return kIOReturnSuccess;
    });
    if (ret != kIOReturnSuccess) {
        return ret;
    }
    if (map != nullptr) {
        map->unmap();
        map->release();
    }
    const IOReturn cleared = live ? hostUnmapBlob(context, blob.resourceId) : kIOReturnSuccess;
    return inGate([&, this]() -> IOReturn {
        if (cleared == kIOReturnSuccess || blob.epoch != mRecoveries) {
            mWindow.free(blob.windowOffset);
            mBlobs.move(index, r::BlobState::Unmapping, r::BlobState::Ready);
            return kIOReturnSuccess;
        }
        VV_LOG_ERR("gpu: blob %u host unmap failed 0x%x, window range kept", blob.resourceId, cleared);
        ++mRenderErrors;
        mBlobs.move(index, r::BlobState::Unmapping, r::BlobState::Stuck);
        return cleared;
    });
}

IOReturn VirtioGpuDevice::freeBlob(uint32_t context, uint32_t handle)
{
    const IOReturn unmapped = unmapBlob(context, handle);
    if (unmapped != kIOReturnSuccess && unmapped != kIOReturnNotOpen && unmapped != kIOReturnBusy) {
        return unmapped;
    }
    uint32_t index = r::kNoBlob;
    r::Blob blob{};
    bool live = false;
    const IOReturn ret = inGate([&, this]() -> IOReturn {
        index = mBlobs.find(handle, context);
        if (index == r::kNoBlob) {
            return kIOReturnBadArgument;
        }
        blob = *mBlobs.at(index);
        live = blob.epoch == mRecoveries && !mGivenUp;
        if (mBlobs.move(index, r::BlobState::Ready, r::BlobState::Destroying)) {
            return kIOReturnSuccess;
        }
        if (blob.state == r::BlobState::Stuck && !live) {
            // 장치가 reset되어 호스트 매핑도 없어졌다.
            mWindow.free(blob.windowOffset);
            mBlobs.move(index, r::BlobState::Stuck, r::BlobState::Destroying);
            return kIOReturnSuccess;
        }
        return kIOReturnBusy;
    });
    if (ret != kIOReturnSuccess) {
        return ret;
    }
    if (live && isRenderReady()) {
        sendContextResource(v::gpu::CtrlType::CmdCtxDetachResource, context, blob.resourceId);
        unrefResource(blob.resourceId);
    }
    return inGate([&, this]() -> IOReturn {
        mBlobs.release(index);
        return kIOReturnSuccess;
    });
}

void VirtioGpuDevice::releaseBlobs(uint32_t context)
{
    uint32_t cursor = 0;
    uint32_t waited = 0;
    for (;;) {
        uint32_t index = r::kNoBlob;
        uint32_t handle = 0;
        inGate([&, this]() -> IOReturn {
            index = mBlobs.nextOf(context, cursor);
            handle = index != r::kNoBlob ? mBlobs.handle(index) : 0;
            return kIOReturnSuccess;
        });
        if (index == r::kNoBlob) {
            return;
        }
        if (freeBlob(context, handle) == kIOReturnSuccess) {
            cursor = index + 1;
            continue;
        }
        // 매핑 중이거나 해제 중이면 끝나기를 기다린다. Stuck이거나 한도를 넘으면 남기고 주인만 지운다.
        bool stuck = false;
        inGate([&, this]() -> IOReturn {
            const r::Blob *blob = mBlobs.at(index);
            stuck = blob != nullptr && blob->state == r::BlobState::Stuck;
            return kIOReturnSuccess;
        });
        if (!stuck && waited < kBlobReleaseWaitMs) {
            IOSleep(kBlobReleasePollMs);
            waited += kBlobReleasePollMs;
            continue;
        }
        VV_LOG_ERR("gpu: blob %u of context %u left behind", index, RenderContexts::deviceId(context));
        inGate([&, this]() -> IOReturn {
            mBlobs.disown(index);
            return kIOReturnSuccess;
        });
        cursor = index + 1;
    }
}

void VirtioGpuDevice::revokeBlobMappings()
{
    if (mBlobStorage == nullptr) {
        return;
    }
    uint32_t revoked = 0;
    for (uint32_t i = 0; i < mBlobs.capacity(); ++i) {
        const r::Blob blob = *mBlobs.at(i);
        // 커널 task의 매핑(자체 시험)은 남긴다. 쓰는 중에 없애면 커널이 패닉한다. 주인이 unmapBlob에서 정리한다.
        if (mBlobMaps[i] != nullptr && mBlobMaps[i]->getAddressTask() == kernel_task) {
            continue;
        }
        // Mapping·Unmapping은 그 작업을 하는 스레드가 복구 횟수를 보고 정리한다.
        if (!mBlobs.move(i, r::BlobState::Mapped, r::BlobState::Ready)) {
            continue;
        }
        if (mBlobMaps[i] != nullptr) {
            mBlobMaps[i]->unmap();
            mBlobMaps[i]->release();
            mBlobMaps[i] = nullptr;
        }
        mWindow.free(blob.windowOffset);
        ++revoked;
    }
    if (revoked != 0) {
        VV_LOG_INFO("gpu: %u blob mappings revoked before device reset", revoked);
    }
}

void VirtioGpuDevice::inGateRevokeBlobs()
{
    inGate([this]() -> IOReturn {
        revokeBlobMappings();
        return kIOReturnSuccess;
    });
}

IOReturn VirtioGpuDevice::runBlobTest(uint32_t count)
{
    if (count == 0 || count > kMaxBlobTestCount) {
        return kIOReturnBadArgument;
    }
    if (!isRenderReady()) {
        return kIOReturnNotReady;
    }
    if (!OSCompareAndSwap(0, 1, reinterpret_cast<volatile UInt32 *>(&mRenderTestActive))) {
        return kIOReturnBusy;
    }
    auto now = []() {
        uint64_t ticks = 0;
        uint64_t nanoseconds = 0;
        clock_get_uptime(&ticks);
        absolutetime_to_nanoseconds(ticks, &nanoseconds);
        return nanoseconds / 1000;
    };
    const uint32_t words = static_cast<uint32_t>(kBlobTestBytes / sizeof(uint32_t));
    const char *failure = "none";
    IOReturn result = kIOReturnSuccess;
    uint32_t passed = 0;
    uint32_t cache = 0;
    uint32_t mismatches = 0;
    uint64_t writeUs = 0;
    uint64_t readUs = 0;
    uint64_t mapUs = 0;
    uint64_t unmapUs = 0;
    uint32_t context = r::kNoContext;
    result = createRenderContext(&context);
    if (result != kIOReturnSuccess) {
        failure = "context";
    }
    for (uint32_t loop = 0; loop < count && result == kIOReturnSuccess && !mStopping; ++loop) {
        uint32_t handle = 0;
        uint32_t spacer = 0;
        uint32_t resourceId = 0;
        uint32_t ignoredId = 0;
        mach_vm_address_t address = 0;
        mach_vm_address_t spacerAddress = 0;
        uint64_t size = 0;
        auto step = [&](const char *name, IOReturn ret) {
            if (result == kIOReturnSuccess && ret != kIOReturnSuccess) {
                result = ret;
                failure = name;
            }
            return result == kIOReturnSuccess;
        };
        // blob id 0 + MAPPABLE은 호스트 공유 메모리다 (Venus가 명령 링에 쓰는 것과 같은 종류).
        step("create", createBlob(context, v::gpu::kBlobFlagMappable, kBlobTestBytes, 0, &handle, &resourceId));
        uint64_t started = now();
        if (step("map", result == kIOReturnSuccess
                            ? mapBlob(context, handle, kernel_task, &address, &size, &cache)
                            : result)) {
            mapUs += now() - started;
            auto *memory = reinterpret_cast<volatile uint32_t *>(address);
            started = now();
            for (uint32_t i = 0; i < words; ++i) {
                memory[i] = (i + loop) * kBlobTestMultiplier;
            }
            flushWrites();
            writeUs += now() - started;
            started = now();
            for (uint32_t i = 0; i < words; ++i) {
                mismatches += memory[i] != (i + loop) * kBlobTestMultiplier ? 1 : 0;
            }
            readUs += now() - started;
            started = now();
            step("unmap", unmapBlob(context, handle));
            unmapUs += now() - started;
        }
        // 다른 blob이 앞자리를 차지하게 한 뒤 다시 매핑해, 창의 다른 위치에서도 같은 호스트 메모리가 보이는지 본다.
        if (result == kIOReturnSuccess &&
            step("create-2", createBlob(context, v::gpu::kBlobFlagMappable, kBlobTestBytes, 0, &spacer, &ignoredId)) &&
            step("map-2", mapBlob(context, spacer, kernel_task, &spacerAddress, &size, &cache)) &&
            step("remap", mapBlob(context, handle, kernel_task, &address, &size, &cache))) {
            auto *memory = reinterpret_cast<volatile uint32_t *>(address);
            for (uint32_t i = 0; i < words; ++i) {
                mismatches += memory[i] != (i + loop) * kBlobTestMultiplier ? 1 : 0;
            }
            // 잘못된 요청은 장치에 닿기 전에 거절돼야 한다.
            uint32_t badHandle = 0;
            uint32_t badId = 0;
            if (mapBlob(context, handle, kernel_task, &spacerAddress, &size, &cache) != kIOReturnBusy ||
                mapBlob(context, 0, kernel_task, &spacerAddress, &size, &cache) != kIOReturnBadArgument ||
                unmapBlob(r::kNoContext, handle) != kIOReturnBadArgument ||
                createBlob(context, 0x80, kBlobTestBytes, 0, &badHandle, &badId) != kIOReturnBadArgument ||
                createBlob(context, v::gpu::kBlobFlagMappable, 1, 0, &badHandle, &badId) != kIOReturnBadArgument ||
                createBlob(context, v::gpu::kBlobFlagMappable, 0, 0, &badHandle, &badId) != kIOReturnBadArgument ||
                createBlob(context, v::gpu::kBlobFlagMappable, UINT64_MAX & ~uint64_t{0xFFF}, 0, &badHandle, &badId) !=
                    kIOReturnBadArgument) {
                step("bad-argument", kIOReturnInvalid);
            }
        }
        if (mismatches != 0) {
            step("mismatch", kIOReturnIOError);
        }
        // 매핑한 채로 놓는다: freeBlob이 매핑을 먼저 없애야 한다. 마지막 회차는 컨텍스트를 없앨 때 회수되는지 본다.
        if (loop + 1 != count) {
            if (handle != 0) {
                step("free", freeBlob(context, handle));
            }
            if (spacer != 0) {
                step("free-2", freeBlob(context, spacer));
            }
        }
        passed += result == kIOReturnSuccess ? 1 : 0;
    }
    if (context != r::kNoContext) {
        destroyRenderContext(context);
    }
    uint64_t leftover = 0;
    uint32_t blobsLeft = 0;
    inGate([&, this]() -> IOReturn {
        leftover = mWindow.usedBytes();
        blobsLeft = mBlobs.capacity() - mBlobs.count(r::BlobState::Free);
        return kIOReturnSuccess;
    });
    if (result == kIOReturnSuccess && (leftover != 0 || blobsLeft != 0)) {
        result = kIOReturnNoResources;
        failure = "leftover";
    }
    const uint32_t divisor = passed != 0 ? passed : 1;
    char summary[kSummaryBytes * 2];
    snprintf(summary, sizeof(summary),
             "loops=%u/%u failure=%s ret=0x%x cache=%u mismatch=%u us-per-MiB write=%llu read=%llu map=%llu unmap=%llu "
             "left=%u/%llu",
             passed, count, failure, result, cache & v::gpu::kMapCacheMask, mismatches, writeUs / divisor,
             readUs / divisor, mapUs / divisor, unmapUs / divisor, blobsLeft, leftover);
    setProperty("VVBlobTest", summary);
    VV_LOG_INFO("gpu: blob test %s", summary);
    publishRenderStats();
    vv::publishLog(this);
    mRenderTestActive = 0;
    return result;
}
