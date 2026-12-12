// 화면 출력 (WI-2.005, REQ-021, REQ-031, REQ-032).
//
// 프레임버퍼 클래스가 enableController에서 startScanout()을 부르면:
//   RESOURCE_CREATE_2D → ATTACH_BACKING(물리 연속, 항목 1개) → TRANSFER_TO_HOST_2D → SET_SCANOUT → RESOURCE_FLUSH
// 그 뒤 thread_call 하나가 kFlushIntervalMs마다 전체 화면을 TRANSFER + FLUSH 한다. IOFramebuffer에는 변경 영역
// 통지가 없어서 주기 전송을 쓴다 (REQ-032). 변경 감지(REQ-033)는 WI-4.004.
//
// 전송이 실패하면(장치 reset 등으로 resource를 잃은 경우) resource를 버리고 kResourceRetryMs 간격으로 다시 만든다.
// 명령은 워크루프 밖에서만 보낼 수 있어(sendCommand) 전송 루프를 thread_call에서 돌린다.
#include "VirtioGpuDevice.hpp"
#include "VirtioGpuDevicePrivate.hpp"

#include <IOKit/IOMemoryDescriptor.h>
#include <IOKit/IOPlatformExpert.h>
#include <IOKit/pci/IOPCIDevice.h>
#include <libkern/OSAtomic.h>
#include <pexpert/pexpert.h>

#include "VVDmaBuffer.hpp"
#include "vv/BootHold.hpp"
#include "VirtioPciTransport.hpp"
#include "VVLog.hpp"

namespace {
namespace v = vv::virtio;
using namespace vv::gpudevice;

// resource를 잃었을 때 다시 만드는 간격.
constexpr uint32_t kResourceRetryMs = 1000;
// 디스플레이가 꺼져 있을 때 깨어났는지 확인하는 간격. 깨어난 뒤 첫 화면이 늦어도 이 정도다.
constexpr uint32_t kPausedPollMs = 50;
// 속성 갱신 간격. 매 전송마다 setProperty를 부르지 않도록 약 1초에 한 번만 갱신한다.
constexpr uint32_t kPublishIntervalMs = 1000;
constexpr uint32_t kScanoutId = 0;
// stopScanout에서 전송 루프가 끝나기를 기다리는 한도.
constexpr uint32_t kFlushLoopDrainMs = 3000;
constexpr uint32_t kDrainPollMs = 1;
// 첫 SET_SCANOUT을 미루는 제한 시간과 끝내는 방법은 vv/BootHold.hpp(WI-27.006·28.001, REQ-035). 보통은 로그인 창 전
// WindowServer의 첫 모드 설정이 먼저 끝낸다(약 3초).
// VGA 메모리에 비추는 간격. 화면 전체(1280x800이면 4 MB)를 복사하므로 전송 주기마다 하지 않는다. 진행 막대가
// 끊겨 보이지 않을 정도면 된다.
constexpr uint32_t kBootHoldMirrorMs = 50;
// 펌웨어(OVMF GOP) 화면과 우리 프레임버퍼가 같은 형식일 때만 비출 수 있다.
constexpr unsigned long kBootScreenDepth = 32;
// 호스트의 VGA 표시는 픽셀의 4번째 바이트(X)를 파랑으로 읽는다(WI-27.006 녹화: X=0xFF인 검정은 파랑, X를 0으로 지운
// 흰색은 노랑으로 보임). 부팅 화면은 회색뿐이므로 X에 파랑 바이트를 넣어 비추면 검정·회색·흰색이 그대로 보인다.
constexpr uint32_t kBootHoldColorMask = 0x00FFFFFFu;
constexpr uint32_t kBootHoldBlueShift = 24;
constexpr uint32_t kBootHoldBlueMask = 0xFFu;

uint32_t bootHoldPixel(uint32_t pixel)
{
    return (pixel & kBootHoldColorMask) | ((pixel & kBootHoldBlueMask) << kBootHoldBlueShift);
}

uint32_t bootHoldMsFromBootArgs()
{
    int value = 0;
    const bool hasValue = PE_parse_boot_argn(vv::kBootHoldBootArg, &value, sizeof(value));
    return vv::bootHoldMsFromBootArg(hasValue, value);
}
} // namespace

bool VirtioGpuDevice::isReadyForFramebuffer() const
{
    return !mStopping && !mGivenUp && mTransport != nullptr && mFramebuffer != nullptr &&
           mFramebuffer->physicalAddress() != 0 && vv::display::isUsable(mFramebufferMode);
}

VVDmaBuffer *VirtioGpuDevice::copyFramebuffer(vv::display::Mode *modeOut) const
{
    if (!isReadyForFramebuffer()) {
        return nullptr;
    }
    mFramebuffer->retain();
    if (modeOut != nullptr) {
        *modeOut = mFramebufferMode;
    }
    return mFramebuffer;
}

void VirtioGpuDevice::framebufferAttached(IOService *framebuffer, bool attached)
{
    mFramebufferClient = attached ? framebuffer : nullptr;
    setProperty("VVFramebufferClient", attached);
    VV_LOG_INFO("gpu: framebuffer client %s", attached ? "attached" : "detached");
    vv::publishLog(this);
}

void VirtioGpuDevice::publishScanout(const char *state)
{
    char summary[kSummaryBytes];
    snprintf(summary, sizeof(summary), "%s resource=%u setups=%u flushes=%u flush-errors=%u blanks=%u", state,
             mScanoutResourceId, mScanoutSetups, mFlushes, mFlushErrors, mScanoutBlanks);
    setProperty("VVScanout", summary);
}

bool VirtioGpuDevice::setUpScanoutResource()
{
    const vv::display::Mode mode = mFramebufferMode;
    // 만드는 도중 복구가 일어나면 이 값이 뒤처져, 다음 주기에 잃은 것으로 보고 다시 만든다.
    const uint32_t recoveryEpoch = mRecoveries;
    const uint32_t resourceId = allocateResourceId();
    if (createResource2d(resourceId, v::gpu::Format::B8G8R8X8Unorm, mode) != kIOReturnSuccess) {
        return false;
    }
    if (attachBacking(resourceId, mFramebuffer->deviceAddress(), static_cast<uint32_t>(mFramebuffer->length())) !=
            kIOReturnSuccess ||
        transferToHost(resourceId, mode) != kIOReturnSuccess || setScanout(kScanoutId, resourceId, mode) != kIOReturnSuccess ||
        flushResource(resourceId, mode) != kIOReturnSuccess) {
        // 만든 것은 정리한다. 장치가 이미 reset됐으면 이 명령도 실패하지만 무시해도 된다 (장치 쪽 상태가 이미 없다).
        detachBacking(resourceId);
        unrefResource(resourceId);
        return false;
    }
    mScanoutResourceId = resourceId;
    mScanoutRecoveryEpoch = recoveryEpoch;
    mScanoutBlanked = false;  // 방금 SET_SCANOUT으로 연결했다
    mShadowValid = false;     // 새 resource: 변경 감지 기준을 다시 잡는다 (WI-4.004)
    ++mScanoutSetups;
    VV_LOG_INFO("gpu: scanout %u -> resource %u (%ux%u)", kScanoutId, resourceId, mode.width, mode.height);
    return true;
}

bool VirtioGpuDevice::forgetLostScanout()
{
    if (mScanoutResourceId == 0 || mScanoutRecoveryEpoch == mRecoveries) {
        return false;
    }
    VV_LOG_INFO("gpu: scanout resource %u lost by device reset", mScanoutResourceId);
    mScanoutResourceId = 0;
    mScanoutBlanked = false;
    mShadowValid = false;
    return true;
}

void VirtioGpuDevice::tearDownScanoutResource(bool disableScanout)
{
    forgetLostScanout();
    if (mScanoutResourceId == 0) {
        return;
    }
    if (disableScanout) {
        setScanout(kScanoutId, 0, mFramebufferMode);
    }
    detachBacking(mScanoutResourceId);
    unrefResource(mScanoutResourceId);
    mScanoutResourceId = 0;
}

void VirtioGpuDevice::clearFirstScanout()
{
    // 첫 scanout은 검은 화면으로 연다(WI-26.002, REQ-035 v4.9). 예전에는 펌웨어(OVMF GOP) 화면을 복사해 부트 로고를
    // 이어 보였지만, 첫 SET_SCANOUT 직후 호스트(QEMU virtio-vga-gl, GTK GL 표시)가 약 0.7초 동안 그 내용을 다른 색으로
    // 보여 주는 결함이 있어(METAL-ANALYSIS MA-99·100) 로고 뒤 빨간 사각형이 보였다. 검은 화면은 그 동안에도 검게 보인다.
    const vv::display::Mode mode = mFramebufferMode;
    bzero(mFramebuffer->cpuAddress(), static_cast<size_t>(vv::display::framebufferBytes(mode)));
    setProperty("VVBootScreen", "cleared");
    VV_LOG_INFO("gpu: first scanout starts black (%ux%u)", mode.width, mode.height);
}

bool VirtioGpuDevice::beginBootHold()
{
    const uint32_t holdMs = bootHoldMsFromBootArgs();
    if (holdMs == 0) {
        return false;
    }
    const vv::display::Mode mode = mFramebufferMode;
    const uint32_t rowBytes = vv::display::rowBytes(mode);
    PE_Video boot{};
    const char *result = nullptr;
    IOPlatformExpert *platform = getPlatform();
    if (platform == nullptr || platform->getConsoleInfo(&boot) != kIOReturnSuccess || boot.v_baseAddr == 0) {
        result = "skipped:no-console-info";
    } else if (boot.v_width != mode.width || boot.v_height != mode.height || boot.v_depth != kBootScreenDepth ||
               boot.v_rowBytes < rowBytes) {
        result = "skipped:mode-mismatch";
    } else {
        const IOByteCount length = boot.v_rowBytes * boot.v_height;
        IOMemoryDescriptor *source = IOMemoryDescriptor::withPhysicalAddress(
            static_cast<IOPhysicalAddress>(boot.v_baseAddr), length, kIODirectionInOut);
        IOMemoryMap *map = source != nullptr
                               ? source->createMappingInTask(kernel_task, 0, kIOMapAnywhere | kIOMapWriteCombineCache)
                               : nullptr;
        if (source != nullptr) {
            source->release();  // 매핑이 기술자를 붙잡고 있다
        }
        if (map == nullptr) {
            result = "failed:map";
        } else {
            // 커널 콘솔은 이제 우리 프레임버퍼에 진행 막대만 그린다. 로고가 지워지지 않게 펌웨어 화면을 먼저 가져온다.
            const auto *src = reinterpret_cast<const uint8_t *>(map->getVirtualAddress());
            auto *dst = static_cast<uint8_t *>(mFramebuffer->cpuAddress());
            for (uint32_t y = 0; y < mode.height; ++y) {
                bcopy(src + y * boot.v_rowBytes, dst + y * rowBytes, rowBytes);
            }
            mBootHoldMap = map;
            mBootHoldRowBytes = static_cast<uint32_t>(boot.v_rowBytes);
            mBootHoldRemainingMs = holdMs;
            mBootHoldHeldMs = 0;
            mBootHoldSinceMirrorMs = 0;
            mBootHoldMirrors = 0;
        }
    }
    char summary[kSummaryBytes];
    snprintf(summary, sizeof(summary), "%s boot=%lux%lu@%lu rowBytes=%lu limit=%u", result != nullptr ? result : "holding",
             boot.v_width, boot.v_height, boot.v_depth, boot.v_rowBytes, holdMs);
    setProperty("VVBootScreen", summary);
    VV_LOG_INFO("gpu: boot hold %s", summary);
    return mBootHoldMap != nullptr;
}

void VirtioGpuDevice::endBootHold(vv::BootHoldEnd end)
{
    if (mBootHoldMap == nullptr) {
        return;
    }
    mBootHoldMap->release();
    mBootHoldMap = nullptr;
    if (vv::bootHoldEndClearsFramebuffer(end)) {
        // 전환 순간(호스트 결함 0.7초)은 검게 보이게 한다. 지금 화면을 그대로 두면 MA-99의 빨간 사각형이 다시 나온다.
        bzero(mFramebuffer->cpuAddress(), static_cast<size_t>(vv::display::framebufferBytes(mFramebufferMode)));
    }
    char summary[kSummaryBytes];
    snprintf(summary, sizeof(summary), "held %ums mirrors=%u end=%s", mBootHoldHeldMs, mBootHoldMirrors,
             vv::bootHoldEndName(end));
    setProperty("VVBootScreen", summary);
    VV_LOG_INFO("gpu: boot hold %s", summary);
}

bool VirtioGpuDevice::continueBootHold(uint32_t elapsedMs)
{
    if (mBootHoldRemainingMs <= elapsedMs) {
        endBootHold(vv::BootHoldEnd::Timeout);
        return false;
    }
    mBootHoldRemainingMs -= elapsedMs;
    mBootHoldHeldMs += elapsedMs;
    mBootHoldSinceMirrorMs += elapsedMs;
    if (mBootHoldSinceMirrorMs >= kBootHoldMirrorMs) {
        mBootHoldSinceMirrorMs = 0;
        const vv::display::Mode mode = mFramebufferMode;
        const uint32_t rowBytes = vv::display::rowBytes(mode);
        const auto *src = static_cast<const uint8_t *>(mFramebuffer->cpuAddress());
        auto *dst = reinterpret_cast<uint8_t *>(mBootHoldMap->getVirtualAddress());
        for (uint32_t y = 0; y < mode.height; ++y) {
            const auto *srcRow = reinterpret_cast<const uint32_t *>(src + y * rowBytes);
            auto *dstRow = reinterpret_cast<uint32_t *>(dst + y * mBootHoldRowBytes);
            for (uint32_t x = 0; x < mode.width; ++x) {
                dstRow[x] = bootHoldPixel(srcRow[x]);
            }
        }
        ++mBootHoldMirrors;
    }
    return true;
}

void VirtioGpuDevice::endBootHoldForModeSet()
{
    // 전송 루프가 비춤(continueBootHold)을 하는 중일 수 있으니 루프를 멈춘 뒤 끝낸다(다른 해상도의 changeMode와 같은 순서).
    // 유지 중에는 scanout resource가 아직 없으므로, 루프를 다시 돌리면 바로 resource를 만들고 SET_SCANOUT한다.
    const bool wasRunning = mScanoutRequested;
    mScanoutRequested = false;
    for (uint32_t waited = 0; mFlushLoopRunning && waited < kFlushLoopDrainMs; waited += kDrainPollMs) {
        IOSleep(kDrainPollMs);
    }
    endBootHold(vv::BootHoldEnd::ModeSet);
    if (!wasRunning) {
        vv::publishLog(this);
        return;
    }
    mScanoutRequested = true;
    publishScanout("running");
    vv::publishLog(this);
    mFlushLoopRunning = true;
    thread_call_enter(mFlushCall);
}

IOReturn VirtioGpuDevice::startScanout()
{
    if (!isReadyForFramebuffer() || mFlushCall == nullptr) {
        return kIOReturnNotReady;
    }
    if (mScanoutRequested) {
        return kIOReturnSuccess;
    }
    mScanoutRequested = true;
    if (!mFirstScanoutCleared) {
        mFirstScanoutCleared = true;
        if (beginBootHold()) {
            // SET_SCANOUT은 전송 루프가 미루기를 끝낸 뒤(첫 모드 전환이나 제한 시간) 만든다.
            publishScanout("holding");
            vv::publishLog(this);
            mFlushLoopRunning = true;
            thread_call_enter(mFlushCall);
            return kIOReturnSuccess;
        }
        clearFirstScanout();
    }
    if (!setUpScanoutResource()) {
        // 루프가 kResourceRetryMs 간격으로 다시 시도한다.
        VV_LOG_ERR("gpu: initial scanout setup failed, will retry");
    }
    publishScanout("running");
    vv::publishLog(this);
    mFlushLoopRunning = true;
    thread_call_enter(mFlushCall);
    return kIOReturnSuccess;
}

void VirtioGpuDevice::stopScanout()
{
    if (!mScanoutRequested) {
        return;
    }
    mScanoutRequested = false;
    for (uint32_t waited = 0; mFlushLoopRunning && waited < kFlushLoopDrainMs; waited += kDrainPollMs) {
        IOSleep(kDrainPollMs);
    }
    endBootHold(vv::BootHoldEnd::Stop);
    if (!mStopping && mTransport != nullptr && !mGivenUp) {
        tearDownScanoutResource(true);
    }
    publishScanout("stopped");
    VV_LOG_INFO("gpu: scanout stopped");
    vv::publishLog(this);
}

void VirtioGpuDevice::noteFramebufferPowerState(unsigned long state)
{
    const uint16_t command = mPci != nullptr ? mPci->configRead16(kIOPCIConfigCommand) : 0;
    const uint8_t status = mTransport != nullptr ? mTransport->status() : 0;
    const bool queueOn = mTransport != nullptr && mTransport->isQueueEnabled(0);
    VV_LOG_INFO("gpu: fb power state %lu pci-cmd=0x%04x dev-status=0x%02x ctrlq=%d", state, command, status,
                queueOn ? 1 : 0);
    vv::publishLog(this);
}

void VirtioGpuDevice::setDisplayPowered(bool powered)
{
    if (powered == !mFlushPaused) {
        return;
    }
    mFlushPaused = !powered;
    if (powered) {
        ++mDisplayWakes;
    } else {
        ++mDisplaySleeps;
    }
    char summary[kSummaryBytes];
    snprintf(summary, sizeof(summary), "%s sleeps=%u wakes=%u", powered ? "on" : "off", mDisplaySleeps, mDisplayWakes);
    setProperty("VVDisplayPower", summary);
    VV_LOG_INFO("gpu: display power %s", summary);
    publishScanout(powered ? "running" : "paused");
    vv::publishLog(this);
}

IOReturn VirtioGpuDevice::changeMode(const vv::display::Mode &mode)
{
    if (!isReadyForFramebuffer()) {
        return kIOReturnNotReady;
    }
    if (!vv::display::isUsable(mode) || vv::display::framebufferBytes(mode) > mFramebuffer->length()) {
        return kIOReturnBadArgument;
    }
    if (mode == mFramebufferMode) {
        // WindowServer가 부팅 때와 같은 해상도로 모드를 설정해도 그때 유지를 끝낸다(MA-116 결함 1). 그냥 돌아가면 유지가
        // 제한 시간까지 이어져, 그동안 로그인 화면이 VGA 메모리로 비쳐 색이 틀어져 보이고 시간 초과 때 화면이 지워졌다.
        if (mBootHoldMap != nullptr) {
            endBootHoldForModeSet();
        }
        return kIOReturnSuccess;
    }
    const vv::display::Mode previous = mFramebufferMode;
    const bool wasRunning = mScanoutRequested;
    if (wasRunning) {
        // 전송 루프를 멈추고 기존 resource를 정리한다. scanout은 끄지 않는다(새 resource로 바로 바꾼다).
        mScanoutRequested = false;
        for (uint32_t waited = 0; mFlushLoopRunning && waited < kFlushLoopDrainMs; waited += kDrainPollMs) {
            IOSleep(kDrainPollMs);
        }
        tearDownScanoutResource(false);
    }
    // 로그인 창 전 첫 모드 설정이 미루기를 끝내는 기본 시점이다. 아래에서 검게 지운 새 resource로 SET_SCANOUT한다.
    endBootHold(vv::BootHoldEnd::ModeSet);
    mFramebufferMode = mode;
    // 새 크기만큼 검게 지운다 (이전 모드의 줄 간격으로 남은 내용이 어긋나 보이지 않게).
    bzero(mFramebuffer->cpuAddress(), static_cast<size_t>(vv::display::framebufferBytes(mode)));
    ++mModeChanges;
    char summary[kSummaryBytes];
    snprintf(summary, sizeof(summary), "%ux%u changes=%u", mode.width, mode.height, mModeChanges);
    setProperty("VVCurrentMode", summary);
    VV_LOG_INFO("gpu: mode %ux%u -> %ux%u", previous.width, previous.height, mode.width, mode.height);
    if (!wasRunning) {
        vv::publishLog(this);
        return kIOReturnSuccess;
    }
    mScanoutRequested = true;
    if (!setUpScanoutResource()) {
        VV_LOG_ERR("gpu: scanout setup after mode change failed, will retry");
    }
    publishScanout("running");
    vv::publishLog(this);
    mFlushLoopRunning = true;
    thread_call_enter(mFlushCall);
    return kIOReturnSuccess;
}

void VirtioGpuDevice::deferredFlushLoop(thread_call_param_t owner, thread_call_param_t)
{
    auto *self = static_cast<VirtioGpuDevice *>(owner);
    OSIncrementAtomic(&self->mDisplayQueryActive);
    self->runFlushLoop();
    self->mFlushLoopRunning = false;
    OSDecrementAtomic(&self->mDisplayQueryActive);
}

void VirtioGpuDevice::runFlushLoop()
{
    const uint32_t interval = mFlushIntervalMs;
    const uint32_t publishEvery = kPublishIntervalMs / interval > 0 ? kPublishIntervalMs / interval : 1;
    uint32_t sinceRetry = kResourceRetryMs;
    while (mScanoutRequested && !mStopping) {
        if (mGivenUp || mTransport == nullptr) {
            break;
        }
        if (mBootHoldMap != nullptr) {
            if (continueBootHold(interval)) {
                IOSleep(interval);
                continue;
            }
            sinceRetry = kResourceRetryMs;  // 제한 시간이 지났다. 바로 SET_SCANOUT한다
        }
        if (forgetLostScanout()) {
            sinceRetry = kResourceRetryMs;  // 기다리지 않고 바로 다시 만든다
        }
        if (mScanoutResourceId == 0) {
            // resource가 없으면(처음 실패했거나 장치 reset으로 잃음) 간격을 두고 다시 만든다.
            if (sinceRetry >= kResourceRetryMs) {
                sinceRetry = 0;
                if (setUpScanoutResource()) {
                    publishScanout("running");
                }
            }
            IOSleep(interval);
            sinceRetry += interval;
            continue;
        }
        const vv::display::Mode mode = mFramebufferMode;
        if (mFlushPaused) {
            // 디스플레이가 꺼져 있다 (WI-4.002). 전송을 멈추고 scanout을 끊는다(resource 0). virtio-gpu에는
            // 화면 끄기 명령이 없어서, 끊지 않으면 호스트 창에 마지막 화면이 그대로 남는다 (0.0.33 실측).
            if (!mScanoutBlanked) {
                const IOReturn blanked = setScanout(kScanoutId, 0, mode);
                mScanoutBlanked = blanked == kIOReturnSuccess;
                VV_LOG_INFO("gpu: scanout %u disabled for display sleep -> 0x%x", kScanoutId, blanked);
                if (mScanoutBlanked) {
                    ++mScanoutBlanks;
                    publishScanout("blanked");
                    vv::publishLog(this);
                } else {
                    ++mFlushErrors;
                    VV_LOG_ERR("gpu: scanout disable for display sleep failed");
                }
            }
            IOSleep(kPausedPollMs);
            continue;
        }
        if (mScanoutBlanked) {
            // 깨어났다. 같은 resource를 다시 연결하고, 아래에서 전체 화면을 보낸다.
            const IOReturn restored = setScanout(kScanoutId, mScanoutResourceId, mode);
            VV_LOG_INFO("gpu: scanout %u -> resource %u after display wake -> 0x%x", kScanoutId, mScanoutResourceId,
                        restored);
            if (restored == kIOReturnSuccess) {
                mScanoutBlanked = false;
                mShadowValid = false;  // 깨어난 뒤 첫 주기는 전체를 보낸다
                publishScanout("running");
                vv::publishLog(this);
            } else {
                ++mFlushErrors;
                VV_LOG_ERR("gpu: scanout re-enable after display sleep failed, recreating resource");
                tearDownScanoutResource(false);
                sinceRetry = kResourceRetryMs;
                continue;
            }
        }
        if (!flushFrame(mode)) {
            ++mFlushErrors;
            VV_LOG_ERR("gpu: flush failed, recreating resource");
            // 장치 쪽에 resource가 남아 있을 수 있으니 정리를 시도한 뒤 다시 만든다.
            tearDownScanoutResource(false);
            sinceRetry = kResourceRetryMs;
            publishScanout("retrying");
            vv::publishLog(this);
        } else {
            ++mFlushes;
            if (mFlushes % publishEvery == 0) {
                publishScanout("running");
                publishDirtyStats();
            }
        }
        IOSleep(interval);
    }
}
