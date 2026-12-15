// VirtioGpuDevice의 명령 계층 (WI-1.007, WI-2.001, REQ-023, REQ-024).
// controlq에 명령을 하나씩 보내고(직렬화), 응답 길이·type을 검사해 명령 이름과 함께 결과를 남긴다.
#include "VirtioGpuDevice.hpp"
#include "VirtioGpuDevicePrivate.hpp"

#include <IOKit/IOCommandGate.h>
#include <IOKit/IOWorkLoop.h>

#include "VVDmaBuffer.hpp"
#include "VVLog.hpp"
#include "VirtioPciTransport.hpp"
#include "VirtioQueue.hpp"
#include "vv/GpuCommand.hpp"
#include "vv/Edid.hpp"
#include "vv/MemEntries.hpp"

namespace {
namespace v = vv::virtio;
using namespace vv::gpudevice;

#if VV_DEBUG
// 자체 시험(디버그 빌드)에서 일부러 쓰는 존재하지 않는 resource id. 우리가 만드는 id는 1부터 올라간다.
// 릴리스 빌드에서는 쓰지 않으므로 정의도 디버그 빌드에만 둔다 (-Wunused-const-variable).
constexpr uint32_t kSelfTestInvalidResourceId = 0xFFFFFFF0;
#endif

IOReturn toIOReturn(v::gpu::CommandResult result, IOReturn transportError)
{
    using R = v::gpu::CommandResult;
    switch (result) {
    case R::Ok: return kIOReturnSuccess;
    case R::Transport: return transportError;
    case R::ErrOutOfMemory: return kIOReturnNoMemory;
    case R::ErrInvalidScanoutId:
    case R::ErrInvalidResourceId:
    case R::ErrInvalidContextId:
    case R::ErrInvalidParameter: return kIOReturnBadArgument;
    case R::TooShort:
    case R::UnexpectedType:
    case R::ErrUnspec:
    case R::ErrUnknown: return kIOReturnIOError;
    }
    return kIOReturnIOError;
}
} // namespace

IOReturn VirtioGpuDevice::submitCommand(const void *request, uint32_t requestBytes, void *response,
                                       uint32_t responseBytes, uint32_t *written, v::SlotClass slotClass,
                                       uint32_t timeoutMs)
{
    if (mGate == nullptr || request == nullptr || response == nullptr || requestBytes == 0 ||
        requestBytes > kMaxRequestBytes || responseBytes > kCommandBufferBytes - kResponseOffset) {
        return kIOReturnBadArgument;
    }
    uint32_t lengths[4] = {requestBytes, responseBytes, static_cast<uint32_t>(slotClass),
                           timeoutMs != 0 ? timeoutMs : kCommandTimeoutMs};
    return mGate->runAction(&VirtioGpuDevice::gatedSubmit, const_cast<void *>(request), response, lengths, written);
}

IOReturn VirtioGpuDevice::gatedSubmit(OSObject *owner, void *request, void *response, void *lengths, void *written)
{
    auto *self = OSDynamicCast(VirtioGpuDevice, owner);
    if (self == nullptr || self->mTransport == nullptr || self->mQueues[v::gpu::kControlQueue] == nullptr) {
        return kIOReturnNotReady;
    }
    const auto slotClass = static_cast<v::SlotClass>(static_cast<uint32_t *>(lengths)[2]);
    const uint32_t timeoutMs = static_cast<uint32_t *>(lengths)[3];
    const bool blocking = timeoutMs > kCommandTimeoutMs;
    // QEMU는 blob unmap이 끝날 때까지 명령 처리를 멈춘다. 그 뒤에 줄 선 명령이 늦는 것은 고장이 아니므로, 그런 명령이
    // 걸려 있거나 방금 끝났으면 기한을 다시 준다. 걸린 명령에는 자기 기한이 있어 끝없이 늘어나지 않는다.
    uint32_t blockingSeen = self->mBlockingFinished;
    auto mayExtend = [self, blocking, &blockingSeen]() {
        const bool extend = !blocking && (self->mBlockingCommands != 0 || self->mBlockingFinished != blockingSeen);
        blockingSeen = self->mBlockingFinished;
        return extend;
    };
    uint32_t slot = self->mSlots.acquire(slotClass);
    if (slot == v::kNoSlot) {
        // 다른 스레드의 명령이 응답을 기다리는 중이다 (commandSleep 동안 게이트가 풀리므로 들어올 수 있다).
        // 주기 전송(WI-2.005)과 다른 명령이 겹치므로 끝날 때까지 기다린다. 시간 초과된 명령도 주인이 슬롯을 놓으므로
        // 여기서 영원히 기다리지 않는다. 그래도 기한을 넘기면 Busy로 돌려준다.
        AbsoluteTime waitDeadline = 0;
        clock_interval_to_deadline(kSlotWaitMs, kMillisecondScale, &waitDeadline);
        while ((slot = self->mSlots.acquire(slotClass)) == v::kNoSlot) {
            if (self->mGate == nullptr) {
                return kIOReturnNotReady;
            }
            if (self->mGate->commandSleep(&self->mSlotFreed, waitDeadline, THREAD_UNINT) == THREAD_TIMED_OUT) {
                if (mayExtend()) {
                    clock_interval_to_deadline(kSlotWaitMs, kMillisecondScale, &waitDeadline);
                    continue;
                }
                // 기한이 지난 순간에 비었을 수 있으니 한 번 더 본다.
                slot = self->mSlots.acquire(slotClass);
                break;
            }
        }
        if (slot == v::kNoSlot) {
            return kIOReturnBusy;
        }
    }
    // 어느 길로 나가든 슬롯을 놓고 기다리는 명령을 깨운다.
    auto releaseSlot = [self, slot]() {
        self->mSlots.release(slot);
        if (self->mGate != nullptr) {  // 기다리는 사이 releaseDevice가 게이트를 놓았을 수 있다
            self->mGate->commandWakeup(&self->mSlotFreed, false);
        }
    };
    if (self->mTransport == nullptr || self->mQueues[v::gpu::kControlQueue] == nullptr) {
        releaseSlot();
        return kIOReturnNotReady;
    }
    const uint32_t requestBytes = static_cast<uint32_t *>(lengths)[0];
    const uint32_t responseBytes = static_cast<uint32_t *>(lengths)[1];
    uint64_t base = 0;
    uint8_t *buffer = self->slotMemory(slot, base);
    bcopy(request, buffer, requestBytes);
    bzero(buffer + kResponseOffset, responseBytes);

    const v::RingSegment segments[] = {
        {base, requestBytes, false},
        {base + kResponseOffset, responseBytes, true},
    };
    VirtioQueue *queue = self->mQueues[v::gpu::kControlQueue];
    uint16_t head = 0;
    if (!queue->ring().add(segments, 2, head)) {
        releaseSlot();
        return kIOReturnNoResources;
    }
    if (!self->mSlots.submitted(slot, head)) {
        // 링이 준 head가 이미 쓰이는 중이다. 링과 슬롯이 어긋났으므로 장치를 되돌린다.
        VV_LOG_ERR("gpu: descriptor head %u already in flight", head);
        self->recoverDevice("slot-head-conflict");
        releaseSlot();
        return kIOReturnInternalError;
    }
    ++self->mCommandsSent;
    if (!self->mTestMuteControl) {
        self->mTransport->notifyQueue(queue);
    }
    self->pollSoon();

    AbsoluteTime deadline = 0;
    clock_interval_to_deadline(timeoutMs, kMillisecondScale, &deadline);
    self->mBlockingCommands += blocking ? 1 : 0;
    bool graceUsed = false;
    while (self->mSlots.state(slot) == v::SlotState::InFlight) {
        // commandSleep은 IOReturn이 아니라 THREAD_AWAKENED·THREAD_TIMED_OUT 등을 돌려준다 (IOCommandGate.h).
        // 0.9.12까지 kIOReturnTimeout과 비교해, 기한이 지나도 알지 못하고 CPU를 쓰며 돌았다 (T-13).
        if (self->mGate == nullptr) {
            break;
        }
        if (self->mGate->commandSleep(&self->mSlotEvents[slot], deadline, THREAD_UNINT) != THREAD_TIMED_OUT) {
            continue;
        }
        if (self->mGate == nullptr || self->mTransport == nullptr) {
            break;  // 기다리는 사이 releaseDevice가 지나갔다
        }
        // 인터럽트를 놓쳤을 수 있으니 장치를 되돌리기 전에 직접 확인한다. 여기서 복구가 일어나면 상태가 바뀌어 끝난다.
        self->handleSharedEvent();
        if (self->mSlots.state(slot) != v::SlotState::InFlight) {
            break;
        }
        // VM이 멈췄다 깨어나면 시계만 지나 있을 수 있다. 한 번은 기한을 다시 준다.
        if (!graceUsed || mayExtend()) {
            graceUsed = true;
            clock_interval_to_deadline(timeoutMs, kMillisecondScale, &deadline);
            continue;
        }
        break;
    }
    if (blocking) {
        --self->mBlockingCommands;
        ++self->mBlockingFinished;
    }
    if (self->mSlots.state(slot) == v::SlotState::InFlight) {
        ++self->mCommandTimeouts;
        VV_LOG_ERR("gpu: command timed out after %u ms twice (head %u)", timeoutMs, head);
        // 장치가 명령을 쥐고 있어 링을 더 쓸 수 없다. reset으로 되찾는다 (게이트 안이라 확인 명령은 미뤄진다).
        self->recoverDevice("command-timeout");
        releaseSlot();
        return kIOReturnTimeout;
    }
    if (self->mSlots.state(slot) != v::SlotState::Done) {
        // 기다리는 사이 복구가 일어나 명령이 버려졌다.
        releaseSlot();
        return kIOReturnAborted;
    }
    bcopy(buffer + kResponseOffset, response, responseBytes);
    *static_cast<uint32_t *>(written) = self->mSlots.written(slot);
    releaseSlot();
    return kIOReturnSuccess;
}

uint8_t *VirtioGpuDevice::slotMemory(uint32_t slot, uint64_t &deviceAddress) const
{
    if (slot < kDisplaySlotCount) {
        const size_t offset = size_t{slot} * kCommandBufferBytes;
        deviceAddress = mCommandBuffer->deviceAddress() + offset;
        return static_cast<uint8_t *>(mCommandBuffer->cpuAddress()) + offset;
    }
    const size_t offset = size_t{slot - kDisplaySlotCount} * kRenderSlotBytes;
    deviceAddress = mRenderBuffer->deviceAddress() + offset;
    return static_cast<uint8_t *>(mRenderBuffer->cpuAddress()) + offset;
}

void VirtioGpuDevice::abortCommands()
{
    if (mGate == nullptr) {
        return;
    }
    // 장치가 컨텍스트를 모두 잃었다. 기다리던 fence는 오류로 끝난다.
    mContexts.loseAll();
    // 버려진 슬롯은 주인이 깨어나 놓는다 (CommandSlots::abortAll). 비동기 제출은 주인이 없어 여기서 놓는다.
    mSlots.abortAll([this](uint32_t slot) {
        if (mRenderSubmits[slot].active) {
            finishRenderSlot(slot);
        } else {
            mGate->commandWakeup(&mSlotEvents[slot]);
        }
    });
    for (uint8_t &event : mContextEvents) {
        mGate->commandWakeup(&event);
    }
}

IOReturn VirtioGpuDevice::sendCommand(const void *request, uint32_t requestBytes, void *response,
                                     uint32_t responseBytes, v::gpu::CtrlType expected, uint32_t logArg,
                                     v::gpu::CommandResult *resultOut, v::SlotClass slotClass,
                                     uint32_t timeoutMs)
{
    const uint32_t commandType = static_cast<const v::gpu::CtrlHdr *>(request)->type;
    const char *commandName = v::gpu::ctrlTypeName(commandType);
    auto finish = [resultOut](v::gpu::CommandResult result) {
        if (resultOut != nullptr) {
            *resultOut = result;
        }
    };
    if (mWorkLoop != nullptr && mWorkLoop->onThread()) {
        // 워크루프 스레드에서 기다리면 완료를 처리할 스레드가 없어 교착된다.
        VV_LOG_ERR("gpu: %s called on workloop thread, refused", commandName);
        finish(v::gpu::CommandResult::Transport);
        return kIOReturnNotPermitted;
    }
    uint32_t written = 0;
    const IOReturn submitted = submitCommand(request, requestBytes, response, responseBytes, &written, slotClass, timeoutMs);
    if (submitted != kIOReturnSuccess) {
        ++mCommandErrors;
        VV_LOG_ERR("gpu: %s arg=0x%x not completed: 0x%x", commandName, logArg, submitted);
        finish(v::gpu::CommandResult::Transport);
        return submitted;
    }
    const uint32_t responseType = static_cast<const v::gpu::CtrlHdr *>(response)->type;
    const auto check = v::gpu::checkResponse(written, responseBytes, responseType, expected);
    const auto result = v::gpu::commandResultFor(check, responseType);
    finish(result);
    if (result != v::gpu::CommandResult::Ok) {
        ++mCommandErrors;
        VV_LOG_ERR("gpu: %s arg=0x%x -> %s (%s, written %u)", commandName, logArg,
                   v::gpu::ctrlTypeName(responseType), v::gpu::commandResultName(result), written);
        return toIOReturn(result, submitted);
    }
    VV_LOG_DBG("gpu: %s arg=0x%x ok", commandName, logArg);
    return kIOReturnSuccess;
}

IOReturn VirtioGpuDevice::sendNodataCommand(const void *request, uint32_t requestBytes, uint32_t logArg,
                                           v::gpu::CommandResult *resultOut)
{
    v::gpu::CtrlHdr response{};
    return sendCommand(request, requestBytes, &response, sizeof(response), v::gpu::CtrlType::RespOkNodata, logArg,
                       resultOut);
}

void VirtioGpuDevice::queryDisplayInfo()
{
    using Gpu = v::gpu::Config;
    v::gpu::CtrlHdr request{};
    request.type = static_cast<uint32_t>(v::gpu::CtrlType::CmdGetDisplayInfo);
    v::gpu::RespDisplayInfo response{};
    v::gpu::CommandResult result = v::gpu::CommandResult::Ok;
    sendCommand(&request, sizeof(request), &response, sizeof(response), v::gpu::CtrlType::RespOkDisplayInfo, 0,
                &result);
    publishCounters();
    if (result != v::gpu::CommandResult::Ok) {
        setProperty("VVDisplayInfo", v::gpu::commandResultName(result));
        vv::publishLog(this);
        return;
    }
    const uint32_t scanouts = v::gpu::usableScanouts(mTransport->deviceRead32(offsetof(Gpu, numScanouts)));
    char summary[kSummaryBytes] = {};
    size_t used = 0;
    for (uint32_t i = 0; i < scanouts && used < sizeof(summary); ++i) {
        const auto &mode = response.pmodes[i];
        VV_LOG_INFO("gpu: scanout %u enabled=%u %ux%u+%u+%u flags=0x%x", i, mode.enabled, mode.r.width,
                    mode.r.height, mode.r.x, mode.r.y, mode.flags);
        const int n = snprintf(summary + used, sizeof(summary) - used, "%s%u:%ux%u%s", used == 0 ? "" : " ", i,
                               mode.r.width, mode.r.height, mode.enabled != 0 ? "" : "(off)");
        if (n <= 0) {
            break;
        }
        used += static_cast<size_t>(n);
    }
    setProperty("VVDisplayInfo", summary);

    // WI-2.002: scanout 0의 선호 해상도. 꺼져 있거나 0이거나 상한(2560×1600)을 넘으면 1280×800을 쓴다.
    if (scanouts > 0) {
        const auto preferred = vv::display::preferredModeFrom(response.pmodes[0]);
        mPreferredMode = preferred.mode;
        char modeSummary[kSummaryBytes];
        snprintf(modeSummary, sizeof(modeSummary), "%ux%u%s", preferred.mode.width, preferred.mode.height,
                 preferred.fallbackUsed ? " (fallback)" : "");
        setProperty("VVPreferredMode", modeSummary);
        if (preferred.fallbackUsed) {
            VV_LOG_INFO("gpu: scanout 0 preferred %ux%u unusable, using fallback %ux%u", response.pmodes[0].r.width,
                        response.pmodes[0].r.height, preferred.mode.width, preferred.mode.height);
        }
    }
    vv::publishLog(this);
}

void VirtioGpuDevice::runSelfTest()
{
#if VV_DEBUG
    // 오류 응답 경로를 실제 장치로 확인한다 (WI-2.001): 없는 resource를 해제하면 ERR_INVALID_RESOURCE_ID가 와야 한다.
    // 장치 상태를 바꾸지 않는 명령이라 매 부팅 해도 된다. 릴리스 빌드에서는 하지 않는다.
    v::gpu::ResourceUnref request{};
    request.hdr.type = static_cast<uint32_t>(v::gpu::CtrlType::CmdResourceUnref);
    request.resourceId = kSelfTestInvalidResourceId;
    v::gpu::CommandResult result = v::gpu::CommandResult::Ok;
    const IOReturn ret = sendNodataCommand(&request, sizeof(request), request.resourceId, &result);
    const bool passed = result == v::gpu::CommandResult::ErrInvalidResourceId && ret == kIOReturnBadArgument;
    char summary[kSummaryBytes];
    snprintf(summary, sizeof(summary), "invalid-unref=%s ioreturn=0x%x %s", v::gpu::commandResultName(result), ret,
             passed ? "pass" : "FAIL");
    setProperty("VVSelfTest", summary);
    VV_LOG_INFO("gpu: self-test %s", summary);
    publishCounters();
    vv::publishLog(this);
#endif
}

uint32_t VirtioGpuDevice::allocateResourceId()
{
    // 주기 전송 스레드와 커서(프레임버퍼 스레드)가 함께 부른다. 이전 값을 돌려준다.
    return static_cast<uint32_t>(OSIncrementAtomic(&mNextResourceId));
}

namespace {

template <typename Request>
Request makeRequest(v::gpu::CtrlType type)
{
    Request request{};
    request.hdr.type = static_cast<uint32_t>(type);
    return request;
}

v::gpu::Rect fullRect(const vv::display::Mode &mode)
{
    return v::gpu::Rect{0, 0, mode.width, mode.height};
}

} // namespace

IOReturn VirtioGpuDevice::createResource2d(uint32_t resourceId, v::gpu::Format format, const vv::display::Mode &mode)
{
    auto request = makeRequest<v::gpu::ResourceCreate2d>(v::gpu::CtrlType::CmdResourceCreate2d);
    request.resourceId = resourceId;
    request.format = static_cast<uint32_t>(format);
    request.width = mode.width;
    request.height = mode.height;
    return sendNodataCommand(&request, sizeof(request), resourceId);
}

IOReturn VirtioGpuDevice::attachBacking(uint32_t resourceId, uint64_t address, uint32_t length)
{
    // 프레임버퍼는 물리 연속이라 항목 하나다 (T-01). 여러 조각이 필요해지면 vv/MemEntries.hpp로 목록을 만든다.
    struct {
        v::gpu::ResourceAttachBacking header;
        v::gpu::MemEntry entries[1];
    } request{};
    request.header.hdr.type = static_cast<uint32_t>(v::gpu::CtrlType::CmdResourceAttachBacking);
    request.header.resourceId = resourceId;
    request.header.nrEntries = 1;
    const v::gpu::DmaSegment segment{address, length};
    if (v::gpu::buildMemEntries(&segment, 1, request.entries, 1) != 1) {
        return kIOReturnBadArgument;
    }
    return sendNodataCommand(&request, sizeof(request), resourceId);
}

IOReturn VirtioGpuDevice::setScanout(uint32_t scanoutId, uint32_t resourceId, const vv::display::Mode &mode)
{
    auto request = makeRequest<v::gpu::SetScanout>(v::gpu::CtrlType::CmdSetScanout);
    request.scanoutId = scanoutId;
    request.resourceId = resourceId;  // 0이면 scanout을 끈다
    request.r = resourceId == 0 ? v::gpu::Rect{} : fullRect(mode);
    return sendNodataCommand(&request, sizeof(request), resourceId);
}

IOReturn VirtioGpuDevice::transferToHost(uint32_t resourceId, const vv::display::Mode &mode)
{
    auto request = makeRequest<v::gpu::TransferToHost2d>(v::gpu::CtrlType::CmdTransferToHost2d);
    request.r = fullRect(mode);
    request.offset = 0;  // backing 시작부터 (전체 화면)
    request.resourceId = resourceId;
    return sendNodataCommand(&request, sizeof(request), resourceId);
}

IOReturn VirtioGpuDevice::flushResource(uint32_t resourceId, const vv::display::Mode &mode)
{
    auto request = makeRequest<v::gpu::ResourceFlush>(v::gpu::CtrlType::CmdResourceFlush);
    request.r = fullRect(mode);
    request.resourceId = resourceId;
    return sendNodataCommand(&request, sizeof(request), resourceId);
}

IOReturn VirtioGpuDevice::detachBacking(uint32_t resourceId)
{
    auto request = makeRequest<v::gpu::ResourceDetachBacking>(v::gpu::CtrlType::CmdResourceDetachBacking);
    request.resourceId = resourceId;
    return sendNodataCommand(&request, sizeof(request), resourceId);
}

IOReturn VirtioGpuDevice::unrefResource(uint32_t resourceId)
{
    auto request = makeRequest<v::gpu::ResourceUnref>(v::gpu::CtrlType::CmdResourceUnref);
    request.resourceId = resourceId;
    return sendNodataCommand(&request, sizeof(request), resourceId);
}


void VirtioGpuDevice::queryEdid()
{
    v::gpu::GetEdid request{};
    request.hdr.type = static_cast<uint32_t>(v::gpu::CtrlType::CmdGetEdid);
    request.scanout = 0;
    // 응답(1056바이트)은 스택에 두기에 크므로 정적 버퍼를 쓴다. 명령은 게이트로 직렬화되고 이 함수는
    // start와 확인 thread_call에서만 불리므로 동시에 쓰이지 않는다.
    static v::gpu::RespEdid response;
    bzero(&response, sizeof(response));
    v::gpu::CommandResult result = v::gpu::CommandResult::Ok;
    sendCommand(&request, sizeof(request), &response, sizeof(response), v::gpu::CtrlType::RespOkEdid, 0, &result);
    char summary[kSummaryBytes];
    if (result != v::gpu::CommandResult::Ok) {
        snprintf(summary, sizeof(summary), "command:%s", v::gpu::commandResultName(result));
        setProperty("VVEdid", summary);
        mEdidBytes = 0;
        return;
    }
    const auto check = vv::edid::validate(response.edid, response.size, sizeof(response.edid));
    if (check != vv::edid::Check::Ok) {
        snprintf(summary, sizeof(summary), "invalid:%s size=%u", vv::edid::checkName(check), response.size);
        setProperty("VVEdid", summary);
        VV_LOG_ERR("gpu: EDID rejected (%s, size %u)", vv::edid::checkName(check), response.size);
        mEdidBytes = 0;
        return;
    }
    bcopy(response.edid, mEdid, response.size);
    mEdidBytes = response.size;
    snprintf(summary, sizeof(summary), "ok size=%u", response.size);
    setProperty("VVEdid", summary);
    setProperty("VVEdidData", mEdid, static_cast<unsigned int>(mEdidBytes));
    VV_LOG_INFO("gpu: EDID %s", summary);
}

size_t VirtioGpuDevice::copyEdid(uint8_t *out, size_t capacity) const
{
    if (out == nullptr || mEdidBytes == 0 || mEdidBytes > capacity) {
        return 0;
    }
    bcopy(mEdid, out, mEdidBytes);
    return mEdidBytes;
}
