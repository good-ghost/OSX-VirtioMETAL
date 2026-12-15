// VirtioGpuDevice의 3D(Venus) 부분. boot-arg `vvideo_3d=1`일 때만 쓴다.
// WI-7.004: feature 협상 결과와 capset (REQ-080, REQ-081).
// WI-7.005: 컨텍스트, 명령 제출, fence timeline (REQ-082, REQ-084). blob은 VirtioGpuDeviceBlob.cpp에 있다.
//
// 제출은 fence를 달아 보내고 응답을 기다리지 않는다. 장치는 GPU 작업이 끝나야 응답하므로 시간 제한으로 장치를
// reset하지 않는다 (REQ-024 v1.5). QEMU 10.0.13은 fence를 만들지 못해도 오류를 알리지 않으므로 응답이 영영 오지
// 않을 수 있다. 그때는 컨텍스트가 Zombie로 남아 그 슬롯만 못 쓰게 되고, 화면 몫은 영향을 받지 않는다.
#include "VirtioGpuDevice.hpp"
#include "VirtioGpuDevicePrivate.hpp"

#include "VirtioGpuDeviceGate.hpp"

#include "VVDmaBuffer.hpp"
#include "VVLog.hpp"
#include "VVMetalAccelerator.hpp"
#include "VirtioGpuUserClient.hpp"
#include "VirtioPciTransport.hpp"
#include "VirtioQueue.hpp"
#include "vv/MetalPolicy.hpp"

namespace {
namespace v = vv::virtio;
using namespace vv::gpudevice;

// capset 응답: 헤더 뒤에 capset 바이트가 이어진다.
struct VenusCapsetResponse {
    v::gpu::CtrlHdr hdr;
    uint8_t data[v::gpu::kMaxVenusCapsetBytes];
};
static_assert(sizeof(VenusCapsetResponse) <= kCommandBufferBytes - kResponseOffset, "capset 응답이 명령 버퍼보다 크다");

// 호스트 로그에 보이는 컨텍스트 이름.
constexpr char kContextName[] = "VirtioVGA";
static_assert(sizeof(kContextName) <= v::gpu::kContextNameBytes, "context name");
// SUBMIT_3D의 명령은 32비트 단위다 (QEMU는 size / 4개만 읽는다).
constexpr uint32_t kSubmitUnitBytes = sizeof(uint32_t);
// 슬롯이나 컨텍스트 몫이 빌 때까지, 그리고 fence 한 번을 기다리는 최대 시간.
constexpr uint32_t kRenderWaitMs = 1000;
// 컨텍스트를 없애기 전에 남은 제출을 기다리는 시간.
constexpr uint32_t kRenderDrainMs = 3000;
constexpr uint32_t kRenderDrainPollMs = 5;
// 자체 시험
constexpr uint32_t kMaxRenderTestCount = 10000;
constexpr uint32_t kRenderTestSubmits = 4;
constexpr uint32_t kRenderTestParallel = 4;
} // namespace

void VirtioGpuDevice::queryCapsets()
{
    using Gpu = v::gpu::Config;
    if (mRenderDecision != v::RenderDecision::Enabled || mTransport == nullptr) {
        return;
    }
    mCapsetStatus = v::gpu::CapsetStatus::Missing;
    const uint32_t reported = mTransport->deviceRead32(offsetof(Gpu, numCapsets));
    const uint32_t count = v::gpu::capsetsToQuery(reported);
    char summary[kSummaryBytes] = {};
    size_t used = 0;
    uint32_t venusBytes = 0;
    bool venusFound = false;
    for (uint32_t index = 0; index < count; ++index) {
        v::gpu::GetCapsetInfo request{};
        request.hdr.type = static_cast<uint32_t>(v::gpu::CtrlType::CmdGetCapsetInfo);
        request.capsetIndex = index;
        v::gpu::RespCapsetInfo info{};
        if (sendCommand(&request, sizeof(request), &info, sizeof(info), v::gpu::CtrlType::RespOkCapsetInfo, index) !=
            kIOReturnSuccess) {
            mCapsetStatus = v::gpu::CapsetStatus::QueryFailed;
            break;
        }
        const int written = snprintf(summary + used, sizeof(summary) - used, "%s%u:v%u/%u", used == 0 ? "" : " ",
                                     info.capsetId, info.capsetMaxVersion, info.capsetMaxSize);
        if (written > 0 && used + static_cast<size_t>(written) < sizeof(summary)) {
            used += static_cast<size_t>(written);
        }
        if (info.capsetId == v::gpu::kCapsetIdVenus && !venusFound) {
            venusFound = true;
            venusBytes = info.capsetMaxSize;
        }
    }
    setProperty("VVCapsets", summary);
    VV_LOG_INFO("gpu: capsets reported=%u %s", reported, summary);
    if (venusFound) {
        mCapsetStatus = v::gpu::isUsableVenusSize(venusBytes) ? fetchVenusCapset(venusBytes)
                                                              : v::gpu::CapsetStatus::BadSize;
        if (mCapsetStatus == v::gpu::CapsetStatus::BadSize) {
            VV_LOG_ERR("gpu: venus capset size %u not usable", venusBytes);
        }
    }
    publishRender();
    vv::publishLog(this);
}

v::gpu::CapsetStatus VirtioGpuDevice::fetchVenusCapset(uint32_t bytes)
{
    mVenusCapsetBytes = 0;
    v::gpu::GetCapset request{};
    request.hdr.type = static_cast<uint32_t>(v::gpu::CtrlType::CmdGetCapset);
    request.capsetId = v::gpu::kCapsetIdVenus;
    request.capsetVersion = v::gpu::kVenusCapsetVersion;
    VenusCapsetResponse response{};
    const auto responseBytes = static_cast<uint32_t>(sizeof(response.hdr) + bytes);
    if (sendCommand(&request, sizeof(request), &response, responseBytes, v::gpu::CtrlType::RespOkCapset,
                    v::gpu::kCapsetIdVenus) != kIOReturnSuccess) {
        return v::gpu::CapsetStatus::QueryFailed;
    }
    mVenusWireVersion = v::gpu::venusWireVersion(response.data, bytes);
    if (mVenusWireVersion == 0) {
        return v::gpu::CapsetStatus::NoWireVersion;
    }
    bcopy(response.data, mVenusCapset, bytes);
    mVenusCapsetBytes = bytes;
    return v::gpu::CapsetStatus::Ready;
}

void VirtioGpuDevice::publishRender()
{
    char summary[kSummaryBytes];
    if (mRenderDecision == v::RenderDecision::Enabled) {
        snprintf(summary, sizeof(summary), "%s capset=%s bytes=%u wire=%u", v::renderDecisionName(mRenderDecision),
                 v::gpu::capsetStatusName(mCapsetStatus), mVenusCapsetBytes, mVenusWireVersion);
    } else {
        snprintf(summary, sizeof(summary), "%s", v::renderDecisionName(mRenderDecision));
    }
    setProperty("VVRender", summary);
    VV_LOG_INFO("gpu: render %s", summary);
}

void VirtioGpuDevice::prepareRender()
{
    if (mRenderDecision != v::RenderDecision::Enabled || mCapsetStatus != v::gpu::CapsetStatus::Ready) {
        return;
    }
    VirtioQueue *queue = mQueues[v::gpu::kControlQueue];
    const uint16_t queueSize = queue != nullptr ? queue->size() : 0;
    const char *failure = nullptr;
    if (v::renderSlotLimit(queueSize, kDisplaySlotCount, kRenderSlotCount) < kRenderSlotCount) {
        failure = "queue-too-small";
    } else if (mRenderBuffer = VVDmaBuffer::withLength(size_t{kRenderSlotBytes} * kRenderSlotCount);
               mRenderBuffer == nullptr) {
        failure = "buffer";
    } else if (!allocateBlobState()) {
        failure = "blob-state";
    } else if (inGate([this]() {
                   return mSlots.configure(kDisplaySlotCount, kRenderSlotCount) ? kIOReturnSuccess : kIOReturnBusy;
               }) != kIOReturnSuccess) {
        failure = "slots";
    }
    VV_LOG_INFO("gpu: render slots %s (queue %u, %u slots)", failure == nullptr ? "ready" : failure, queueSize,
                mSlots.renderSlots());
    if (failure == nullptr) {
        mRenderService = VirtioGpuRender::publish(this);
        failure = mRenderService == nullptr ? "service" : nullptr;
    }
    setProperty("VVRenderSlots", failure == nullptr ? "ready" : failure);
    vv::publishLog(this);
}

void VirtioGpuDevice::prepareMetal()
{
    namespace m = vv::metal;
    // Venus 서비스가 공개됐어야 번들이 GPU 작업을 보낼 수 있다(K2, METAL-DESIGN §2).
    const m::MetalDecision decision = m::decideMetal(mMetalRequested, mRenderService != nullptr);
    const char *state = m::metalDecisionName(decision);
    const bool allowWindowServer = m::allowWindowServer(decision, mMetalWindowServerRequested);
    if (decision == m::MetalDecision::Publish) {
        mMetalService = VVMetalAccelerator::publish(this, allowWindowServer);
        if (mMetalService == nullptr) {
            state = "service-failed";
        }
        mMetalWindowServerAllowed = mMetalService != nullptr && allowWindowServer;
    }
    setProperty(m::kMetalStateProperty, state);
    VV_LOG_INFO("gpu: metal %s%s", state, allowWindowServer ? " (windowserver allowed)" : "");
}

void VirtioGpuDevice::reviewMetalService()
{
    namespace m = vv::metal;
    const m::MetalReview review =
        m::reviewMetal(mMetalService != nullptr, mGivenUp, mRenderDecision == v::RenderDecision::Enabled);
    if (review == m::MetalReview::Keep) {
        return;
    }
    VVMetalAccelerator *service = mMetalService;
    mMetalService = nullptr;
    mMetalWindowServerAllowed = false;
    // 워크루프 문맥이라 종료를 기다릴 수 없다. 비동기로 요청하고 우리 참조만 놓는다(종료 중에는 IOKit이 따로 보유한다).
    service->terminate();
    service->release();
    const char *state = m::metalReviewName(review);
    setProperty(m::kMetalStateProperty, state);
    VV_LOG_ERR("gpu: metal service %s", state);
}

VVMetalAccelerator *VirtioGpuDevice::takeMetalService()
{
    VVMetalAccelerator *service = nullptr;
    mMetalWindowServerAllowed = false;
    const IOReturn result = inGate([this, &service]() {
        service = mMetalService;
        mMetalService = nullptr;
        return kIOReturnSuccess;
    });
    if (result != kIOReturnSuccess) {
        // 게이트가 없으면(시작 실패 등) 워크루프 이벤트도 없으므로 바로 넘겨받는다.
        service = mMetalService;
        mMetalService = nullptr;
    }
    return service;
}

void VirtioGpuDevice::describeRender(VVRenderDeviceInfo *info, bool windowServer)
{
    info->apiVersion = kVVRenderApiVersion;
    info->capsetId = v::gpu::kCapsetIdVenus;
    info->capsetVersion = v::gpu::kVenusCapsetVersion;
    info->capsetBytes = mVenusCapsetBytes;
    info->ringCount = vv::render::kRingsPerContext;
    info->maxSubmitBytes = kMaxRenderSubmitBytes;
    info->maxBlobs = vv::render::kMaxBlobsPerContext;
    info->maxPending = kMaxSubmitsPerContext;
    info->maxWaitMs = kRenderWaitMs;
    info->pageBytes = static_cast<uint32_t>(v::pci::kSharedRegionAlign);
    info->windowBytes = mHostWindow.length;
    info->maxMappedBytes = vv::render::windowQuota(mHostWindow.length, windowServer);
}

IOReturn VirtioGpuDevice::readVenusCapset(uint32_t id, uint32_t version, void *out, uint32_t *bytes)
{
    if (id != v::gpu::kCapsetIdVenus || version != v::gpu::kVenusCapsetVersion) {
        return kIOReturnBadArgument;
    }
    if (mVenusCapsetBytes == 0) {
        return kIOReturnNotReady;
    }
    if (*bytes < mVenusCapsetBytes) {
        return kIOReturnNoSpace;
    }
    bcopy(mVenusCapset, out, mVenusCapsetBytes);
    *bytes = mVenusCapsetBytes;
    return kIOReturnSuccess;
}

bool VirtioGpuDevice::isRenderReady() const
{
    return !mStopping && !mGivenUp && mTransport != nullptr && mGate != nullptr && mRenderBuffer != nullptr &&
           mRenderDecision == v::RenderDecision::Enabled && mCapsetStatus == v::gpu::CapsetStatus::Ready &&
           mBlobStorage != nullptr && mSlots.renderSlots() != 0;
}

IOReturn VirtioGpuDevice::createRenderContext(uint32_t *indexOut, bool windowServer)
{
    if (!isRenderReady()) {
        return kIOReturnNotReady;
    }
    uint32_t index = vv::render::kNoContext;
    inGate([this, &index, windowServer]() {
        index = mContexts.reserve(windowServer);
        return kIOReturnSuccess;
    });
    if (index == vv::render::kNoContext) {
        return kIOReturnNoResources;
    }
    v::gpu::CtxCreate request{};
    request.hdr.type = static_cast<uint32_t>(v::gpu::CtrlType::CmdCtxCreate);
    request.hdr.ctxId = RenderContexts::deviceId(index);
    request.nameLength = sizeof(kContextName) - 1;
    request.contextInit = v::gpu::kCapsetIdVenus;
    bcopy(kContextName, request.name, sizeof(kContextName));
    v::gpu::CtrlHdr response{};
    const IOReturn created = sendCommand(&request, sizeof(request), &response, sizeof(response),
                                         v::gpu::CtrlType::RespOkNodata, request.hdr.ctxId, nullptr,
                                         v::SlotClass::Render);
    const IOReturn activated = inGate([this, index, created]() {
        if (created != kIOReturnSuccess) {
            mContexts.abandon(index);
            return created;
        }
        return mContexts.activate(index) ? kIOReturnSuccess : kIOReturnAborted;
    });
    if (activated == kIOReturnSuccess) {
        *indexOut = index;
    }
    return activated;
}

void VirtioGpuDevice::destroyRenderContext(uint32_t index)
{
    if (inGate([this, index]() { return mContexts.beginClose(index) ? kIOReturnSuccess : kIOReturnNotFound; }) !=
        kIOReturnSuccess) {
        return;
    }
    // 끝나지 않은 제출을 두고 없애면 그 fence의 응답이 오지 않을 수 있다. 잠시 기다린다.
    auto pending = [this, index]() {
        uint32_t count = 0;
        inGate([this, index, &count]() {
            count = mContexts.inFlight(index);
            return kIOReturnSuccess;
        });
        return count;
    };
    uint32_t remaining = pending();
    for (uint32_t waited = 0; remaining != 0 && waited < kRenderDrainMs && !mStopping; waited += kRenderDrainPollMs) {
        IOSleep(kRenderDrainPollMs);
        remaining = pending();
    }
    if (remaining != 0) {
        ++mRenderErrors;
        VV_LOG_ERR("gpu: context %u destroyed with %u pending submits", RenderContexts::deviceId(index), remaining);
    }
    // 매핑을 먼저 없앤 뒤 컨텍스트를 없앤다 (VENUS-DESIGN §4.5).
    releaseBlobs(index);
    if (isRenderReady()) {
        // reset으로 이미 없어진 컨텍스트여도 해롭지 않다: 이 번호는 finishClose 전까지 다시 쓰지 않는다.
        v::gpu::CtrlHdr request{};
        request.type = static_cast<uint32_t>(v::gpu::CtrlType::CmdCtxDestroy);
        request.ctxId = RenderContexts::deviceId(index);
        v::gpu::CtrlHdr response{};
        sendCommand(&request, sizeof(request), &response, sizeof(response), v::gpu::CtrlType::RespOkNodata,
                    request.ctxId, nullptr, v::SlotClass::Render);
    }
    inGate([this, index]() {
        mContexts.finishClose(index);
        return kIOReturnSuccess;
    });
}

IOReturn VirtioGpuDevice::submitRender(uint32_t index, uint32_t ring, const void *data, uint32_t bytes,
                                       uint64_t *sequenceOut)
{
    if (!isRenderReady()) {
        return kIOReturnNotReady;
    }
    if (ring >= vv::render::kRingsPerContext || bytes > kMaxRenderSubmitBytes || bytes % kSubmitUnitBytes != 0 ||
        (bytes != 0 && data == nullptr)) {
        return kIOReturnBadArgument;
    }
    return inGate([this, index, ring, data, bytes, sequenceOut]() -> IOReturn {
        AbsoluteTime deadline = 0;
        clock_interval_to_deadline(kRenderWaitMs, kMillisecondScale, &deadline);
        uint32_t slot = v::kNoSlot;
        for (;;) {
            // 기다리는 사이 게이트가 풀리므로 상태를 매번 다시 본다.
            if (!isRenderReady()) {
                return kIOReturnNotReady;
            }
            if (!mContexts.isActive(index)) {
                return mContexts.isLost(index) ? kIOReturnAborted : kIOReturnBadArgument;
            }
            if (mContexts.hasRoom(index) && (slot = mSlots.acquire(v::SlotClass::Render)) != v::kNoSlot) {
                break;
            }
            // 기한이 지났거나 신호로 끊겼으면 다시 시도하라고 알린다. 프로세스가 끝나는 중이면 호출에서 돌아가 끝난다.
            if (mGate->commandSleep(&mSlotFreed, deadline, THREAD_ABORTSAFE) != THREAD_AWAKENED) {
                return kIOReturnBusy;
            }
        }
        auto giveBack = [this, slot]() {
            mSlots.release(slot);
            mGate->commandWakeup(&mSlotFreed, false);
        };
        uint64_t sequence = 0;
        VirtioQueue *queue = mQueues[v::gpu::kControlQueue];
        if (queue == nullptr || !mContexts.beginSubmit(index, ring, sequence)) {
            giveBack();
            return kIOReturnNotReady;
        }
        uint64_t base = 0;
        uint8_t *memory = slotMemory(slot, base);
        v::gpu::CmdSubmit request{};
        request.hdr.type = static_cast<uint32_t>(v::gpu::CtrlType::CmdSubmit3d);
        request.hdr.flags = v::gpu::kFlagFence | v::gpu::kFlagInfoRingIdx;
        request.hdr.fenceId = sequence;
        request.hdr.ctxId = RenderContexts::deviceId(index);
        request.hdr.ringIdx = static_cast<uint8_t>(ring);
        request.size = bytes;
        bcopy(&request, memory, sizeof(request));
        bzero(memory + kResponseOffset, sizeof(v::gpu::CtrlHdr));
        v::RingSegment segments[v::kDescriptorsPerRenderSlot] = {};
        uint16_t count = 0;
        segments[count++] = {base, sizeof(request), false};
        if (bytes != 0) {
            bcopy(data, memory + kCommandBufferBytes, bytes);
            segments[count++] = {base + kCommandBufferBytes, bytes, false};
        }
        segments[count++] = {base + kResponseOffset, sizeof(v::gpu::CtrlHdr), true};
        uint16_t head = 0;
        if (!queue->ring().add(segments, count, head)) {
            mContexts.cancelSubmit(index, ring, sequence);
            giveBack();
            return kIOReturnNoResources;
        }
        if (!mSlots.submitted(slot, head)) {
            mContexts.cancelSubmit(index, ring, sequence);
            VV_LOG_ERR("gpu: descriptor head %u already in flight", head);
            recoverDevice("slot-head-conflict");
            giveBack();
            return kIOReturnInternalError;
        }
        mRenderSubmits[slot] = RenderSubmit{true, index, ring, sequence};
        ++mRenderSubmitted;
        if (!mTestMuteControl) {
            mTransport->notifyQueue(queue);
        }
        pollSoon();
        *sequenceOut = sequence;
        return kIOReturnSuccess;
    });
}

void VirtioGpuDevice::finishRenderSlot(uint32_t slot)
{
    // 게이트(워크루프) 안에서 부른다. 완료(Done)와 reset으로 버려짐(Aborted) 모두 여기로 온다.
    const RenderSubmit submit = mRenderSubmits[slot];
    mRenderSubmits[slot] = RenderSubmit{};
    bool ok = false;
    if (mSlots.state(slot) == v::SlotState::Done) {
        uint64_t base = 0;
        const auto *response = reinterpret_cast<const v::gpu::CtrlHdr *>(slotMemory(slot, base) + kResponseOffset);
        const uint32_t type = response->type;
        const auto check = v::gpu::checkResponse(mSlots.written(slot), sizeof(v::gpu::CtrlHdr), type,
                                                 v::gpu::CtrlType::RespOkNodata);
        ok = check == v::gpu::ResponseError::None;
        if (!ok) {
            VV_LOG_ERR("gpu: SUBMIT_3D ctx %u ring %u seq %llu -> %s", RenderContexts::deviceId(submit.context),
                       submit.ring, submit.sequence, v::gpu::ctrlTypeName(type));
        }
    }
    ++(ok ? mRenderCompleted : mRenderErrors);
    mContexts.endSubmit(submit.context, submit.ring, submit.sequence, ok);
    mSlots.release(slot);
    mGate->commandWakeup(&mSlotFreed, false);
    mGate->commandWakeup(&mContextEvents[submit.context], false);
}

IOReturn VirtioGpuDevice::waitRender(uint32_t index, uint32_t ring, uint64_t sequence, uint32_t timeoutMs)
{
    if (index >= kMaxRenderContexts) {
        return kIOReturnBadArgument;
    }
    const uint32_t bounded = timeoutMs < kRenderWaitMs ? timeoutMs : kRenderWaitMs;
    return inGate([this, index, ring, sequence, bounded]() -> IOReturn {
        AbsoluteTime deadline = 0;
        clock_interval_to_deadline(bounded, kMillisecondScale, &deadline);
        for (bool expired = false;;) {
            switch (mContexts.fence(index, ring, sequence)) {
            case vv::render::FenceStatus::Signaled: return kIOReturnSuccess;
            case vv::render::FenceStatus::Lost: return kIOReturnAborted;
            case vv::render::FenceStatus::Invalid: return kIOReturnBadArgument;
            case vv::render::FenceStatus::Pending: break;
            }
            if (expired || bounded == 0) {
                return kIOReturnTimeout;
            }
            // 기한이 지났거나 신호로 끊겼으면, 그 순간에 끝났을 수 있으니 한 번 더 보고 시간 초과로 돌려준다.
            expired = mGate->commandSleep(&mContextEvents[index], deadline, THREAD_ABORTSAFE) != THREAD_AWAKENED;
        }
    });
}

void VirtioGpuDevice::publishRenderStats()
{
    if (mRenderDecision != v::RenderDecision::Enabled) {
        return;
    }
    char summary[kSummaryBytes * 2];
    snprintf(summary, sizeof(summary),
             "contexts=%u zombies=%u submitted=%u completed=%u errors=%u blobs=%u mapped=%u stuck=%u window=%llu/%llu",
             mContexts.count(vv::render::ContextState::Active), mContexts.count(vv::render::ContextState::Zombie),
             mRenderSubmitted, mRenderCompleted, mRenderErrors,
             mBlobs.capacity() - mBlobs.count(vv::render::BlobState::Free),
             mBlobs.count(vv::render::BlobState::Mapped), mBlobs.count(vv::render::BlobState::Stuck),
             mWindow.usedBytes(), mWindow.size());
    setProperty("VVRenderStats", summary);
}

IOReturn VirtioGpuDevice::runResetTest(uint32_t kind)
{
    constexpr uint32_t kExternalReset = 1;
    constexpr uint32_t kDriverRecovery = 2;
    constexpr uint32_t kMuteControl = 3;
    if (kind < kExternalReset || kind > kMuteControl) {
        return kIOReturnBadArgument;
    }
    return inGate([this, kind]() -> IOReturn {
        if (mTransport == nullptr || mGivenUp || !v::mayRecover(mRecentRecoveries)) {
            return kIOReturnNotReady;  // 한도를 넘으면 화면을 잃으므로 시험하지 않는다
        }
        VV_LOG_INFO("gpu: test: reset requested (%s)",
                    kind == kExternalReset ? "external" : kind == kDriverRecovery ? "recovery" : "mute");
        if (kind == kExternalReset) {
            mTransport->reset();  // 상태 감시가 잃은 것을 알아채고 복구한다
        } else if (kind == kMuteControl) {
            mTestMuteControl = true;  // 화면 전송이 시간 초과되어 복구한다
        } else {
            recoverDevice("test");
        }
        return kIOReturnSuccess;
    });
}

IOReturn VirtioGpuDevice::runRenderTest(uint32_t count)
{
    if (count == 0 || count > kMaxRenderTestCount) {
        return kIOReturnBadArgument;
    }
    if (!isRenderReady()) {
        return kIOReturnNotReady;
    }
    if (!OSCompareAndSwap(0, 1, reinterpret_cast<volatile UInt32 *>(&mRenderTestActive))) {
        return kIOReturnBusy;
    }
    uint32_t passed = 0;
    uint64_t totalUs = 0;
    uint64_t worstUs = 0;
    const char *failure = "none";
    IOReturn result = kIOReturnSuccess;
    auto now = []() {
        uint64_t ticks = 0;
        uint64_t nanoseconds = 0;
        clock_get_uptime(&ticks);
        absolutetime_to_nanoseconds(ticks, &nanoseconds);
        return nanoseconds / 1000;
    };
    // 컨텍스트 여러 개를 만들고, 번갈아 빈 제출을 하고, 역순으로 기다린 뒤 없앤다.
    for (uint32_t loop = 0; loop < count && result == kIOReturnSuccess && !mStopping; ++loop) {
        uint32_t contexts[kRenderTestParallel];
        uint64_t sequences[kRenderTestParallel] = {};
        uint32_t created = 0;
        for (; created < kRenderTestParallel; ++created) {
            result = createRenderContext(&contexts[created]);
            if (result != kIOReturnSuccess) {
                failure = "create";
                break;
            }
        }
        const uint64_t started = now();
        for (uint32_t i = 0; i < kRenderTestSubmits * kRenderTestParallel && result == kIOReturnSuccess; ++i) {
            const uint32_t which = i % kRenderTestParallel;
            result = submitRender(contexts[which], 0, nullptr, 0, &sequences[which]);
            if (result != kIOReturnSuccess) {
                failure = "submit";
            }
        }
        for (uint32_t i = kRenderTestParallel; i > 0 && result == kIOReturnSuccess; --i) {
            result = waitRender(contexts[i - 1], 0, sequences[i - 1], kRenderWaitMs);
            if (result != kIOReturnSuccess) {
                failure = "wait";
            }
        }
        const uint64_t elapsed = now() - started;
        // 잘못된 요청은 장치에 닿기 전에 거절돼야 한다.
        uint64_t ignored = 0;
        if (result == kIOReturnSuccess &&
            (waitRender(contexts[0], 0, sequences[0] + 1, 0) != kIOReturnBadArgument ||
             waitRender(contexts[0], vv::render::kRingsPerContext, 1, 0) != kIOReturnBadArgument ||
             submitRender(contexts[0], vv::render::kRingsPerContext, nullptr, 0, &ignored) != kIOReturnBadArgument ||
             submitRender(contexts[0], 0, &ignored, kSubmitUnitBytes - 1, &ignored) != kIOReturnBadArgument ||
             submitRender(vv::render::kNoContext, 0, nullptr, 0, &ignored) != kIOReturnBadArgument)) {
            result = kIOReturnInvalid;
            failure = "bad-argument";
        }
        for (uint32_t i = 0; i < created; ++i) {
            destroyRenderContext(contexts[i]);
        }
        if (result == kIOReturnSuccess) {
            ++passed;
            totalUs += elapsed;
            worstUs = elapsed > worstUs ? elapsed : worstUs;
        }
    }
    char summary[kSummaryBytes];
    snprintf(summary, sizeof(summary), "loops=%u/%u failure=%s ret=0x%x fence-us avg=%llu max=%llu", passed, count,
             failure, result, passed != 0 ? totalUs / passed : 0, worstUs);
    setProperty("VVRenderTest", summary);
    VV_LOG_INFO("gpu: render test %s", summary);
    publishRenderStats();
    vv::publishLog(this);
    mRenderTestActive = 0;
    return result;
}
