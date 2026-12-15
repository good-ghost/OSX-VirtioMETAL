#include "VirtioGpuDevice.hpp"
#include "VirtioGpuDeviceGate.hpp"
#include "VirtioGpuDevicePrivate.hpp"

#include <IOKit/IOCommandGate.h>
#include <IOKit/IOFilterInterruptEventSource.h>
#include <IOKit/IOInterruptEventSource.h>
#include <IOKit/IOTimerEventSource.h>
#include <IOKit/IOWorkLoop.h>
#include <IOKit/pci/IOPCIDevice.h>
#include <libkern/OSAtomic.h>
#include <pexpert/pexpert.h>

#include "VVBootArgs.hpp"
#include "VVDmaBuffer.hpp"
#include "VVLog.hpp"
#include "VVMetalAccelerator.hpp"
#include "VirtioGpuUserClient.hpp"
#include "VirtioPciTransport.hpp"
#include "VirtioQueue.hpp"
#include "VirtioVideoFramebuffer.hpp"
#include "vv/GpuCommand.hpp"
#include "vv/MetalPolicy.hpp"
#include "vv/PciCapWalk.hpp"
#include "vv/VirtioFeatures.hpp"
#include "vv/VirtioGpuSpec.hpp"

OSDefineMetaClassAndStructors(VirtioGpuDevice, IOService)

namespace {

namespace v = vv::virtio;
using namespace vv::gpudevice;

// 상태 감시 주기. 외부(Apple 전송 드라이버 등)가 장치를 reset하는지 보기 위한 것이라 촘촘할 필요가 없다.
constexpr uint32_t kStatusWatchIntervalMs = 2000;
// GPU 이름 (REQ-062 v1.4). system_profiler SPDisplaysDataType가 PCI 장치의 "model"을 "Chipset Model"과 제목으로
// 보여 준다(SPDisplaysReporter 문자열 sppci_model). 펌웨어·OpenCore가 넣는 형식처럼 NUL로 끝나는 데이터로 둔다.
constexpr const char *kModelProperty = "model";
constexpr char kModelName[] = "Virtio GPU";
// 원하는 큐 크기. 장치 최대가 더 작으면 그에 맞춘다. 명령은 한 번에 하나씩 보내므로(REQ-024) 크게 둘 필요가 없다.
constexpr uint16_t kDesiredQueueSize[] = {64, 16};  // controlq, cursorq
constexpr const char *kQueueProperty[] = {"VVControlQueue", "VVCursorQueue"};
// 인터럽트 소스 목록을 훑을 최대 인덱스 (레거시 1 + MSI-X 테이블 크기보다 넉넉히).
constexpr int kMaxInterruptSourceIndex = 16;

// 복구 경로 시험용 boot-arg와 지연 (WI-1.006). 부팅이 끝나고 상태 감시가 돌기 시작한 뒤에 흉내 낸다.
constexpr const char *kTestResetBootArg = "vvideo_test_reset";
constexpr uint32_t kTestResetDelayMs = 30000;
// 값이 2이면 reset 대신 복구될 때까지 controlq를 알리지 않아 명령 시간 초과를 일으킨다 (T-13, main 0.9.2와 같은 뜻)
constexpr int kTestMuteControl = 2;
// 3D(Venus) 켜기 boot-arg (WI-7.004, REQ-080). 기본은 꺼짐.
constexpr const char *kRenderBootArg = "vvideo_3d";
// 시험 패턴 boot-arg와 시작 지연. 로그인하고 QEMU 창을 볼 시간을 준다.
constexpr const char *kTestPatternBootArg = "vvideo_test_pattern";
constexpr uint32_t kPatternStartDelayMs = 90000;
// 부트 프레임버퍼 넘겨받기 boot-arg와 시작 지연 (VirtioGpuDeviceTakeover.cpp 머리말).
constexpr const char *kTakeoverBootArg = "vvideo_takeover";
constexpr uint32_t kTakeoverDelayMs = 60000;
// 화면 전송 주기 boot-arg (WI-2.007, REQ-032). 기본 16 ms(약 60 Hz), 허용 범위 밖이면 기본값.
constexpr const char *kFlushIntervalBootArg = "vvideo_flush_ms";
constexpr uint32_t kDefaultFlushIntervalMs = 16;
constexpr uint32_t kMinFlushIntervalMs = 4;
constexpr uint32_t kMaxFlushIntervalMs = 1000;
// 실패 주입 boot-arg (WI-2.008, AC-06). 값이 단계 번호와 같으면 그 단계에서 실패한 것처럼 처리한다.
constexpr const char *kFailBootArg = "vvideo_fail";
constexpr int kFailTransport = 1;    // 전송 계층 준비
constexpr int kFailBringUp = 2;      // 장치 초기화(feature·큐·DRIVER_OK)
constexpr int kFailFramebuffer = 3;  // 프레임버퍼 할당
// stop에서 실행 중인 확인 명령이 끝나기를 기다리는 한도. 명령 기한(kCommandTimeoutMs)보다 넉넉히 잡는다.
constexpr uint32_t kDisplayQueryDrainMs = 3000;
constexpr uint32_t kDrainPollMs = 1;


constexpr uint64_t kNanosecondsPerMillisecond = 1000000;

static_assert(v::gpu::kControlQueue == 0 && v::gpu::kCursorQueue == 1, "mQueues 배열 순서");

uint32_t high32(uint64_t value)
{
    return static_cast<uint32_t>(value >> 32);
}

uint32_t low32(uint64_t value)
{
    return static_cast<uint32_t>(value);
}

bool bootArgEnabled(const char *name)
{
    int value = 0;
    return PE_parse_boot_argn(name, &value, sizeof(value)) && value != 0;
}

bool testResetRequested()
{
    return bootArgEnabled(kTestResetBootArg);
}

uint32_t flushIntervalFromBootArgs()
{
    int value = 0;
    if (!PE_parse_boot_argn(kFlushIntervalBootArg, &value, sizeof(value)) || value < static_cast<int>(kMinFlushIntervalMs) ||
        value > static_cast<int>(kMaxFlushIntervalMs)) {
        return kDefaultFlushIntervalMs;
    }
    return static_cast<uint32_t>(value);
}

bool failureInjected(int stage)
{
    int value = 0;
    return PE_parse_boot_argn(kFailBootArg, &value, sizeof(value)) && value == stage;
}

v::IrqMode irqModeFromBootArgs()
{
    int value = 0;
    const bool hasValue = PE_parse_boot_argn(v::kIrqModeBootArg, &value, sizeof(value));
    return v::irqModeFromBootArg(hasValue, value);
}

} // namespace

IOService *VirtioGpuDevice::probe(IOService *provider, SInt32 *score)
{
    if (vv::isDriverDisabledByBootArg()) {
        return nullptr;
    }
    return IOService::probe(provider, score);
}

IOWorkLoop *VirtioGpuDevice::getWorkLoop() const
{
    return mWorkLoop;
}

bool VirtioGpuDevice::start(IOService *provider)
{
    if (!IOService::start(provider)) {
        return false;
    }
    if (!vv::initLog()) {
        setProperty("VVLogInitFailed", true);
    }
    loadDirtySettings();
    mPci = OSDynamicCast(IOPCIDevice, provider);
    if (mPci == nullptr) {
        failDevice("provider-not-pci");
        return true;
    }
    mPci->retain();
    mFlushIntervalMs = flushIntervalFromBootArgs();
    setProperty("VVFlushIntervalMs", mFlushIntervalMs, 32);
    mWorkLoop = IOWorkLoop::workLoop();
    if (mWorkLoop == nullptr) {
        failDevice("workloop");
        return true;
    }
    publishPciDiagnostics(mPci);

    v::pci::LayoutError layoutError = v::pci::LayoutError::None;
    mTransport = VirtioPciTransport::withDevice(mPci, sizeof(v::gpu::Config), &layoutError);
    setProperty("VVLayoutResult", v::pci::layoutErrorName(layoutError));
    if (mTransport == nullptr || failureInjected(kFailTransport)) {
        failDevice(mTransport == nullptr ? "transport" : "injected:transport");
        return true;
    }
    findHostVisibleWindow();
    mRenderRequested = bootArgEnabled(kRenderBootArg);
    mMetalRequested = bootArgEnabled(vv::metal::kMetalBootArg);
    mMetalWindowServerRequested = bootArgEnabled(vv::metal::kWindowServerBootArg);
    mIrqMode = irqModeFromBootArgs();
    mGate = IOCommandGate::commandGate(this);
    mCommandBuffer = VVDmaBuffer::withLength(kCommandBufferBytes * kDisplaySlotCount);
    if (!mSlots.configure(kDisplaySlotCount, 0) || mGate == nullptr || mWorkLoop->addEventSource(mGate) != kIOReturnSuccess || mCommandBuffer == nullptr) {
        failDevice("command-setup");
        return true;
    }
    mDisplayQueryCall = thread_call_allocate(&VirtioGpuDevice::deferredDisplayQuery, this);
    mPatternCall = thread_call_allocate(&VirtioGpuDevice::deferredPatternTest, this);
    mFlushCall = thread_call_allocate(&VirtioGpuDevice::deferredFlushLoop, this);
    mTakeoverCall = thread_call_allocate(&VirtioGpuDevice::deferredTakeover, this);
    mFramebufferMatchCall = thread_call_allocate(&VirtioGpuDevice::deferredFramebufferMatch, this);
    if (mDisplayQueryCall == nullptr || mPatternCall == nullptr || mFlushCall == nullptr ||
        mTakeoverCall == nullptr || mFramebufferMatchCall == nullptr) {
        failDevice("thread-call");
        return true;
    }
    if (!prepareInterrupts()) {
        failDevice("interrupts");
        return true;
    }
    const char *failure = nullptr;
    if (failureInjected(kFailBringUp)) {
        failDevice("injected:bring-up");
        return true;
    }
    if (!bringUpDevice(&failure)) {
        failDevice(failure);
        return true;
    }
    enableInterrupts();
    startTimers();
    queryDisplayInfo();
    queryEdid();
    queryCapsets();
    prepareRender();
    prepareMetal();
    runSelfTest();
    probeContiguousAllocation();
    if (failureInjected(kFailFramebuffer)) {
        setProperty("VVFramebuffer", "injected-failure");
        restoreNdrv("injected:framebuffer");
    } else if (!allocateFramebuffer(mPreferredMode)) {
        restoreNdrv("framebuffer");
    } else if (mPci->getProperty(kModelProperty) == nullptr) {
        // 우리가 화면을 맡을 때만 이름을 붙인다. OpenCore 등이 이미 넣은 이름은 덮어쓰지 않는다.
        if (OSData *model = OSData::withBytes(kModelName, sizeof(kModelName)); model != nullptr) {
            mPci->setProperty(kModelProperty, model);
            model->release();
        }
    }
    publishCounters();
    vv::publishLog(this);
    requestFramebufferMatch();
    return true;
}

bool VirtioGpuDevice::negotiateDevice(const char **failureReason)
{
    auto fail = [failureReason](const char *reason) {
        *failureReason = reason;
        return false;
    };
    VV_LOG_INFO("gpu: status before reset=0x%02x", mTransport->status());
    // 1단계: reset. 펌웨어나 Apple 전송 드라이버가 남긴 상태(관찰값 ACK)를 가정하지 않는다.
    if (!mTransport->reset()) {
        return fail("reset");
    }
    mTransport->addStatus(v::status::kAcknowledge);
    mTransport->addStatus(v::status::kDriver);

    const uint64_t deviceFeatures = mTransport->readDeviceFeatures();
    setProperty("VVDeviceFeatures", deviceFeatures, 64);
    VV_LOG_INFO("gpu: device features hi=0x%08x lo=0x%08x", high32(deviceFeatures), low32(deviceFeatures));

    mRenderDecision = mRenderRejected ? v::RenderDecision::Rejected
                                      : v::decideRender(mRenderRequested, mHostWindowUsable, deviceFeatures);
    const auto negotiation = v::negotiateFeatures(deviceFeatures, mRenderDecision);
    setProperty("VVNegotiation", v::negotiationErrorName(negotiation.error));
    if (negotiation.error != v::NegotiationError::None) {
        return fail(v::negotiationErrorName(negotiation.error));
    }
    if (!mTransport->writeDriverFeatures(negotiation.driverFeatures)) {
        return fail("write-features");
    }
    const uint64_t readBack = mTransport->readDriverFeatures();
    setProperty("VVDriverFeatures", readBack, 64);
    VV_LOG_INFO("gpu: driver features hi=0x%08x lo=0x%08x (wanted lo=0x%08x)", high32(readBack), low32(readBack),
                low32(negotiation.driverFeatures));

    mTransport->addStatus(v::status::kFeaturesOk);
    // 6단계: FEATURES_OK를 다시 읽어 장치가 feature 조합을 받아들였는지 확인한다.
    const uint8_t status = mTransport->status();
    if ((status & v::status::kFeaturesOk) == 0) {
        if (mRenderDecision == v::RenderDecision::Enabled) {
            // 3D 때문에 화면까지 잃지 않도록 2D만으로 처음부터 다시 한다. mRenderRejected가 서서 한 번만 되풀이된다.
            VV_LOG_ERR("gpu: 3D features not accepted, retrying without them");
            mRenderRejected = true;
            return negotiateDevice(failureReason);
        }
        return fail("features-not-accepted");
    }
    VV_LOG_INFO("gpu: FEATURES_OK accepted, status=0x%02x", status);
    publishRender();
    return true;
}

bool VirtioGpuDevice::bringUpDevice(const char **failureReason)
{
    // §3.1.1 순서대로 장치를 올린다. 처음 시작과 복구(WI-1.006)에서 같이 쓴다. 인터럽트 소스는 미리 만들어 둔다.
    auto fail = [failureReason](const char *reason) {
        *failureReason = reason;
        return false;
    };
    if (!negotiateDevice(failureReason)) {
        return false;
    }
    // 벡터는 reset 때마다 NO_VECTOR로 돌아가므로 매번 다시 쓴다. MSI-X가 아니면 NO_VECTOR로 둔다.
    if (!mTransport->setConfigVector(v::configVectorFor(mIrqMode))) {
        VV_LOG_ERR("gpu: config vector 0x%x not accepted", v::configVectorFor(mIrqMode));
        return fail("config-vector");
    }
    if (!setupQueues()) {
        return fail("queues");
    }
    // 8단계: 장치별 설정(큐)을 마친 뒤 DRIVER_OK. 이 뒤로 장치는 큐를 쓸 수 있다.
    mTransport->addStatus(v::status::kDriverOk);
    const uint8_t live = mTransport->status();
    if (v::classifyStatus(live) != v::DeviceHealth::Ok) {
        return fail("driver-ok");
    }
    mExpectedStatus = live;
    setProperty("VVInitResult", "driver-ok");
    setProperty("VVDeviceStatus", live, 8);
    VV_LOG_INFO("gpu: DRIVER_OK, status=0x%02x irq=%s", live, v::irqModeName(mIrqMode));
    return true;
}

void VirtioGpuDevice::releaseQueues()
{
    for (VirtioQueue *&queue : mQueues) {
        if (queue != nullptr) {
            queue->release();
            queue = nullptr;
        }
    }
}

void VirtioGpuDevice::recoverDevice(const char *reason)
{
    // 워크루프 문맥(타이머, 인터럽트 처리기, 게이트 안)에서만 부른다.
    if (mGivenUp || mTransport == nullptr) {
        return;
    }
    uint64_t uptimeTicks = 0;
    uint64_t uptimeNs = 0;
    clock_get_uptime(&uptimeTicks);
    absolutetime_to_nanoseconds(uptimeTicks, &uptimeNs);
    const uint64_t nowMs = uptimeNs / kNanosecondsPerMillisecond;
    mRecentRecoveries = v::recentRecoveries(mRecentRecoveries, nowMs - mLastRecoveryMs);
    if (!v::mayRecover(mRecentRecoveries)) {
        giveUpDevice("recovery-limit");
        return;
    }
    mLastRecoveryMs = nowMs;
    mTestMuteControl = false;
    ++mRecentRecoveries;
    ++mRecoveries;
    setProperty("VVRecoveries", mRecoveries, 32);
    setProperty("VVLastRecoveryReason", reason);
    VV_LOG_ERR("gpu: recovering device (%s), attempt %u/%u", reason, mRecentRecoveries, v::kMaxRecoveries);

    // 장치가 reset되면 blob의 호스트 메모리가 창에서 사라질 수 있다. task가 빈 주소를 읽지 않도록 매핑부터 없앤다.
    revokeBlobMappings();
    // 장치가 큐 메모리를 더 쓰지 않도록 먼저 reset하고, 걸려 있던 명령은 버린다.
    mTransport->reset();
    abortCommands();
    releaseQueues();

    const char *failure = nullptr;
    if (!bringUpDevice(&failure)) {
        VV_LOG_ERR("gpu: recovery bring-up failed: %s", failure);
        giveUpDevice(failure);
        return;
    }
    VV_LOG_INFO("gpu: recovery %u done", mRecoveries);
    // 다시 협상하면서 3D를 잃었으면 Metal 서비스를 내린다(WI-10.003).
    reviewMetalService();
    // 게이트 안에서는 명령 완료를 기다릴 수 없으므로(게이트 재진입), 확인용 명령은 워크루프 밖에서 보낸다.
    thread_call_enter(mDisplayQueryCall);
    vv::publishLog(this);
}

void VirtioGpuDevice::giveUpDevice(const char *reason)
{
    // 타이머 처리기 안에서도 부를 수 있으므로 이벤트 소스는 건드리지 않는다. 장치를 FAILED로 두고 큐를 놓는다.
    mGivenUp = true;
    VV_LOG_ERR("gpu: giving up on device: %s", reason);
    setProperty("VVInitResult", reason);
    revokeBlobMappings();
    if (mTransport != nullptr) {
        mTransport->addStatus(v::status::kFailed);
        mTransport->reset();
    }
    abortCommands();
    releaseQueues();
    // 장치를 포기하면 Metal 서비스를 내린다(WI-10.003).
    reviewMetalService();
    vv::publishLog(this);
}

void VirtioGpuDevice::deferredDisplayQuery(thread_call_param_t owner, thread_call_param_t)
{
    // 복구 뒤 확인(WI-1.006)과 디스플레이 변경 이벤트(WI-3.005)가 같이 쓴다.
    auto *self = static_cast<VirtioGpuDevice *>(owner);
    OSIncrementAtomic(&self->mDisplayQueryActive);
    if (!self->mStopping) {
        self->queryDisplayInfo();
        if (self->mDisplayChangePending) {
            self->mDisplayChangePending = false;
            self->queryEdid();
            self->notifyDisplayChanged();
        }
    }
    OSDecrementAtomic(&self->mDisplayQueryActive);
}

void VirtioGpuDevice::findInterruptSources()
{
    mMsixSourceCount = 0;
    mLegacyIndex = kNoSource;
    for (int index = 0; index < kMaxInterruptSourceIndex; ++index) {
        int type = 0;
        if (mPci->getInterruptType(index, &type) != kIOReturnSuccess) {
            break;
        }
        if ((type & kIOInterruptTypePCIMessagedX) != 0) {
            if (mMsixSourceCount < v::kSeparateMsixVectors) {
                mMsixIndices[mMsixSourceCount] = index;
            }
            ++mMsixSourceCount;
        } else if ((type & kIOInterruptTypePCIMessaged) == 0 && mLegacyIndex == kNoSource) {
            mLegacyIndex = index;  // 레벨(또는 에지) 레거시 소스
        }
    }
}

bool VirtioGpuDevice::prepareInterrupts()
{
    findInterruptSources();
    publishInterruptSources();
    const v::IrqMode requested = mIrqMode;
    mIrqMode = v::effectiveIrqMode(requested, mMsixSourceCount, mLegacyIndex != kNoSource);
    VV_LOG_INFO("gpu: irq requested=%s effective=%s (msix sources=%u, legacy index=%d)", v::irqModeName(requested),
                v::irqModeName(mIrqMode), mMsixSourceCount, mLegacyIndex);
    if (mIrqMode == v::IrqMode::MsiX && !prepareMsix()) {
        recoverFromMsixFailure();
    }
    if (mIrqMode == v::IrqMode::Intx && !prepareIntx()) {
        return false;
    }
    // 장치에 벡터를 쓰는 것은 bringUpDevice에서 한다 (reset 때마다 다시 써야 하므로).
    setProperty("VVIrqMode", v::irqModeName(mIrqMode));
    setProperty("VVIrqSharedVector", mIrqMode == v::IrqMode::MsiX && !v::usesSeparateVectors(mMsixSourceCount));
    return true;
}

bool VirtioGpuDevice::prepareMsix()
{
    const uint16_t sources = v::usesSeparateVectors(mMsixSourceCount) ? v::kSeparateMsixVectors : 1;
    for (uint16_t vector = 0; vector < sources; ++vector) {
        IOInterruptEventSource *source = IOInterruptEventSource::interruptEventSource(
            this, &VirtioGpuDevice::msixFired, mPci, mMsixIndices[vector]);
        if (source == nullptr || mWorkLoop->addEventSource(source) != kIOReturnSuccess) {
            VV_LOG_ERR("gpu: MSI-X source for vector %u (index %d) failed", vector, mMsixIndices[vector]);
            if (source != nullptr) {
                source->release();
            }
            return false;
        }
        mMsixSources[vector] = source;
    }
    VV_LOG_INFO("gpu: MSI-X %s, %u event source(s)", sources == 1 ? "shared vector 0" : "separate vectors",
                sources);
    return true;
}

// MSI-X 이벤트 소스를 만들지 못했을 때(macOS 13·14, METAL-ANALYSIS MA-120). 15·26은 PCI 계층이 MSI-X 벡터를 미리 구성해
// configureInterrupts가 kIOReturnUnsupported를 돌려주고(WI-1.005) 필요하지 않다. 13·14는 미리 구성하지 않는 것으로 보여
// 공개 API(IOPCIDevice::configureInterrupts)로 벡터를 요청한 뒤 한 번 더 해 본다. 그래도 안 되면 화면을 IONDRV에 돌려주는
// 대신 폴링으로 동작한다(Q-31 결정. 14에서 폴링으로 2D·Metal 동작 확인).
void VirtioGpuDevice::recoverFromMsixFailure()
{
    releaseInterrupts();  // 일부만 만든 소스를 정리한다
    const IOReturn configured =
        mPci->configureInterrupts(kIOInterruptTypePCIMessagedX, 1, v::kSeparateMsixVectors);
    VV_LOG_INFO("gpu: configureInterrupts(MSI-X, 1..%u) -> 0x%x", v::kSeparateMsixVectors, configured);
    if (configured == kIOReturnSuccess) {
        findInterruptSources();
        publishInterruptSources();
        if (mMsixSourceCount > 0 && prepareMsix()) {
            setProperty("VVIrqFallback", "msix-configured");
            return;
        }
        releaseInterrupts();
    }
    VV_LOG_ERR("gpu: MSI-X unavailable, falling back to polling");
    mIrqMode = v::IrqMode::Poll;
    setProperty("VVIrqFallback", "poll");
}

bool VirtioGpuDevice::prepareIntx()
{
    // 레거시 라인은 다른 장치와 공유될 수 있으므로 필터에서 ISR로 우리 인터럽트인지 가린다.
    mIntxSource = IOFilterInterruptEventSource::filterInterruptEventSource(
        this, &VirtioGpuDevice::intxFired, &VirtioGpuDevice::intxFilter, mPci, mLegacyIndex);
    if (mIntxSource == nullptr || mWorkLoop->addEventSource(mIntxSource) != kIOReturnSuccess) {
        VV_LOG_ERR("gpu: INTx source (index %d) failed", mLegacyIndex);
        return false;
    }
    return true;
}

bool VirtioGpuDevice::setupQueues()
{
    const uint16_t queueCount = mTransport->numQueues();
    setProperty("VVNumQueues", queueCount, 16);
    if (queueCount < kQueueCount) {
        VV_LOG_ERR("gpu: device has %u queues, need %u", queueCount, kQueueCount);
        return false;
    }
    for (uint16_t index = 0; index < kQueueCount; ++index) {
        const uint16_t maxSize = mTransport->queueMaxSize(index);
        // 큰 controlq는 3D를 협상했을 때만 쓴다 (NFR-015: 꺼져 있으면 0.9.1과 같다).
        const bool renderQueue = index == v::gpu::kControlQueue && mRenderDecision == v::RenderDecision::Enabled;
        const uint16_t desired = renderQueue ? kRenderControlQueueSize : kDesiredQueueSize[index];
        const uint16_t size = v::pci::chooseQueueSize(desired, maxSize);
        if (size == 0) {
            VV_LOG_ERR("gpu: queue %u not available (max %u)", index, maxSize);
            return false;
        }
        mQueues[index] = VirtioQueue::withSize(index, size);
        if (mQueues[index] == nullptr) {
            VV_LOG_ERR("gpu: queue %u allocation failed", index);
            return false;
        }
        const uint16_t vector = v::queueVectorFor(mIrqMode, index, mMsixSourceCount);
        if (!mTransport->setupQueue(mQueues[index], vector)) {
            return false;
        }
        char summary[kSummaryBytes];
        snprintf(summary, sizeof(summary), "size=%u max=%u notify=0x%x vector=0x%x enabled=%d", size, maxSize,
                 mQueues[index]->notifyOffset(), vector, mTransport->isQueueEnabled(index));
        setProperty(kQueueProperty[index], summary);
    }
    return true;
}

void VirtioGpuDevice::enableInterrupts()
{
    for (IOInterruptEventSource *source : mMsixSources) {
        if (source != nullptr) {
            source->enable();
        }
    }
    if (mIntxSource != nullptr) {
        mIntxSource->enable();
    }
}

void VirtioGpuDevice::releaseInterrupts()
{
    for (IOInterruptEventSource *&source : mMsixSources) {
        if (source != nullptr) {
            source->disable();
            mWorkLoop->removeEventSource(source);
            source->release();
            source = nullptr;
        }
    }
    if (mIntxSource != nullptr) {
        mIntxSource->disable();
        mWorkLoop->removeEventSource(mIntxSource);
        mIntxSource->release();
        mIntxSource = nullptr;
    }
}

void VirtioGpuDevice::publishInterruptSources()
{
    char summary[kSummaryBytes] = {};
    size_t used = 0;
    for (int index = 0; index < kMaxInterruptSourceIndex && used + 16 < sizeof(summary); ++index) {
        int type = 0;
        if (mPci->getInterruptType(index, &type) != kIOReturnSuccess) {
            break;
        }
        const char *kind = (type & kIOInterruptTypePCIMessagedX) != 0 ? "msix"
                           : (type & kIOInterruptTypePCIMessaged) != 0 ? "msi"
                           : (type & kIOInterruptTypeLevel) != 0 ? "level"
                                                                 : "edge";
        const int written =
            snprintf(summary + used, sizeof(summary) - used, "%s%d:%s", used == 0 ? "" : " ", index, kind);
        if (written <= 0) {
            break;
        }
        used += static_cast<size_t>(written);
    }
    setProperty("VVInterruptSources", summary);
    VV_LOG_INFO("gpu: interrupt sources %s", summary);
}

void VirtioGpuDevice::findHostVisibleWindow()
{
    const auto error = mTransport->findSharedRegion(v::gpu::kShmIdHostVisible, mHostWindow);
    mHostWindowUsable = error == v::pci::SharedRegionError::None;
    char summary[kSummaryBytes];
    if (mHostWindowUsable) {
        snprintf(summary, sizeof(summary), "bar=%u off=0x%llx len=0x%llx phys=0x%llx", mHostWindow.bar,
                 mHostWindow.offset, mHostWindow.length, mTransport->physicalAddress(mHostWindow));
    } else {
        // 창이 없는 것은 오류가 아니다(hostmem을 켜지 않은 구성). 2D 동작에는 영향이 없다.
        snprintf(summary, sizeof(summary), "unavailable:%s", v::pci::sharedRegionErrorName(error));
    }
    setProperty("VVHostVisible", summary);
    VV_LOG_INFO("gpu: host visible window %s", summary);
}

void VirtioGpuDevice::handleQueueEvent(unsigned queue)
{
    if (queue >= kQueueCount || mQueues[queue] == nullptr) {
        return;
    }
    ++mQueueEvents[queue];
    v::RingCompletion completion{};
    for (;;) {
        const auto result = mQueues[queue]->ring().collect(completion);
        if (result == v::SplitRing::CollectResult::Empty) {
            break;
        }
        if (result == v::SplitRing::CollectResult::DeviceError) {
            ++mDeviceErrors;
            VV_LOG_ERR("gpu: queue %u returned out-of-range used id", queue);
            // 링 상태를 더 믿을 수 없다. 복구가 큐를 새로 만들므로 이 반복은 여기서 끝낸다.
            recoverDevice("used-id-out-of-range");
            return;
        }
        ++mCompletions[queue];
        if (queue == v::gpu::kControlQueue) {
            const uint32_t slot = mSlots.complete(completion.head, completion.written);
            if (slot == v::kNoSlot) {
                // 보내지 않은 명령을 끝냈다고 한다 (NFR-006). 링의 빈 목록도 어긋났을 수 있어 큐를 새로 만든다.
                ++mDeviceErrors;
                VV_LOG_ERR("gpu: controlq completed unknown head %u", completion.head);
                recoverDevice("unknown-completion");
                return;
            }
            if (mRenderSubmits[slot].active) {
                finishRenderSlot(slot);
            } else {
                mGate->commandWakeup(&mSlotEvents[slot]);
            }
        }
    }
}

void VirtioGpuDevice::handleConfigEvent()
{
    using Gpu = v::gpu::Config;
    ++mConfigEvents;
    // §2.1.2: 장치는 DEVICE_NEEDS_RESET을 올릴 때 config 변경 알림을 보낸다.
    const auto health = v::classifyStatus(mTransport->status());
    if (health != v::DeviceHealth::Ok) {
        recoverDevice(v::deviceHealthName(health));
        return;
    }
    const uint32_t events = mTransport->deviceRead32(offsetof(Gpu, eventsRead));
    if (events != 0) {
        VV_LOG_INFO("gpu: config event 0x%x (display=%d)", events, (events & v::gpu::kEventDisplay) != 0);
        // §5.7.4: 처리한 비트를 events_clear에 써서 지운다.
        mTransport->deviceWrite32(offsetof(Gpu, eventsClear), events);
        if ((events & v::gpu::kEventDisplay) != 0) {
            // WI-3.005: 워크루프에서는 명령 완료를 기다릴 수 없으므로 display info·EDID 재조회는 thread_call에서 한다.
            ++mDisplayEvents;
            setProperty("VVDisplayEvents", mDisplayEvents, 32);
            mDisplayChangePending = true;
            thread_call_enter(mDisplayQueryCall);
        }
        vv::publishLog(this);
    }
}

void VirtioGpuDevice::handleSharedEvent()
{
    // 공유 벡터는 원인을 알려 주지 않으므로 config 이벤트와 두 큐를 모두 확인한다.
    using Gpu = v::gpu::Config;
    if (mTransport->deviceRead32(offsetof(Gpu, eventsRead)) != 0) {
        handleConfigEvent();
    }
    handlePendingQueues();
}

void VirtioGpuDevice::handlePendingQueues()
{
    for (unsigned queue = 0; queue < kQueueCount; ++queue) {
        if (mQueues[queue] != nullptr && mQueues[queue]->ring().pendingCompletions() != 0) {
            handleQueueEvent(queue);
        }
    }
}

void VirtioGpuDevice::msixFired(OSObject *owner, IOInterruptEventSource *sender, int)
{
    auto *self = OSDynamicCast(VirtioGpuDevice, owner);
    if (self == nullptr || self->mTransport == nullptr) {
        return;
    }
    ++self->mInterrupts;
    if (!v::usesSeparateVectors(self->mMsixSourceCount)) {
        self->handleSharedEvent();
    } else if (sender == self->mMsixSources[v::kConfigVector]) {
        self->handleConfigEvent();
    } else if (sender == self->mMsixSources[v::kControlQueueVector]) {
        self->handleQueueEvent(v::gpu::kControlQueue);
    } else if (sender == self->mMsixSources[v::kCursorQueueVector]) {
        self->handleQueueEvent(v::gpu::kCursorQueue);
    }
}

bool VirtioGpuDevice::intxFilter(OSObject *owner, IOFilterInterruptEventSource *)
{
    // 1차 인터럽트 문맥. 로그·할당·락을 쓰지 않는다. ISR을 읽어(읽으면 지워짐) 우리 것이면 원인을 쌓는다.
    auto *self = static_cast<VirtioGpuDevice *>(owner);
    if (self->mTransport == nullptr) {
        return false;
    }
    const uint8_t isr = self->mTransport->readIsr();
    if (isr == 0) {
        return false;  // 공유 라인의 다른 장치 인터럽트
    }
    OSBitOrAtomic(isr, &self->mIntxPendingIsr);
    return true;
}

void VirtioGpuDevice::intxFired(OSObject *owner, IOInterruptEventSource *, int)
{
    auto *self = OSDynamicCast(VirtioGpuDevice, owner);
    if (self == nullptr) {
        return;
    }
    ++self->mInterrupts;
    const auto isr = static_cast<uint8_t>(OSBitAndAtomic(0, &self->mIntxPendingIsr));
    if (v::isrHasConfigEvent(isr)) {
        self->handleConfigEvent();
    }
    if (v::isrHasQueueEvent(isr)) {
        // ISR은 어느 큐인지 알려 주지 않으므로 둘 다 확인한다.
        self->handleQueueEvent(v::gpu::kControlQueue);
        self->handleQueueEvent(v::gpu::kCursorQueue);
    }
}

void VirtioGpuDevice::pollTimerFired(OSObject *owner, IOTimerEventSource *sender)
{
    auto *self = OSDynamicCast(VirtioGpuDevice, owner);
    if (self == nullptr || self->mTransport == nullptr) {
        return;
    }
    if (self->mPollPacer.due(v::pollIntervalMs(self->mPollBusy))) {
        self->handleSharedEvent();
    } else {
        self->handlePendingQueues();
    }
    self->mPollBusy = self->mSlots.hasInFlight();
    sender->setTimeoutMS(v::pollIntervalMs(self->mPollBusy));
}

void VirtioGpuDevice::pollSoon()
{
    // 이미 짧은 주기면 그대로 둔다. 제출할 때마다 다시 걸면 확인이 계속 뒤로 밀린다.
    if (mPollTimer == nullptr || mPollBusy) {
        return;
    }
    mPollBusy = true;
    mPollTimer->setTimeoutMS(v::pollIntervalMs(true));
}

bool VirtioGpuDevice::allocateFramebuffer(const vv::display::Mode &mode)
{
    // WI-2.003, WI-3.002: 최대 모드(2560×1600) 크기의 물리 연속 버퍼 하나를 잡고, 현재 모드는 그 앞부분을 쓴다.
    // 실행 중 모드 전환에서 큰 연속 메모리를 다시 할당하다 단편화로 실패하는 것을 피하기 위해서다 (T-01 남은 위험).
    if (!vv::display::isUsable(mode) || !vv::display::fitsInPool(vv::display::kMaxMode)) {
        VV_LOG_ERR("gpu: framebuffer mode %ux%u not allowed", mode.width, mode.height);
        return false;
    }
    // WI-3.008: 풀 상한(128 MiB, Q-03)을 실제로 잡는다. IOFramebuffer는 VRAM 범위(getVRAMRange) 길이를
    // IOFBMemorySize로 보고하므로, 숫자만 덮어쓰지 않고 그만큼의 메모리를 가진다 (0.0.26 실측: 덮어쓴 값이 무시됨).
    // 연속 할당에 실패하면 최대 모드 크기로 물러선다.
    uint64_t bytes = vv::display::kFramebufferPoolBytes;
    VVDmaBuffer *buffer = VVDmaBuffer::withLength(static_cast<size_t>(bytes));
    if (buffer == nullptr || buffer->physicalAddress() == 0) {
        if (buffer != nullptr) {
            buffer->release();
        }
        VV_LOG_ERR("gpu: %llu-byte contiguous pool unavailable, falling back to max mode size", bytes);
        bytes = vv::display::framebufferBytes(vv::display::kMaxMode);
        buffer = VVDmaBuffer::withLength(static_cast<size_t>(bytes));
    }
    char summary[kSummaryBytes];
    if (buffer == nullptr) {
        snprintf(summary, sizeof(summary), "%ux%u alloc-failed", mode.width, mode.height);
        setProperty("VVFramebuffer", summary);
        VV_LOG_ERR("gpu: framebuffer %ux%u (%llu bytes) allocation failed", mode.width, mode.height, bytes);
        return false;
    }
    if (mFramebuffer != nullptr) {
        mFramebuffer->release();
    }
    mFramebuffer = buffer;
    mFramebufferMode = mode;
    // 장치 주소와 CPU 물리 주소가 같으면 IOMMU 변환이 없다는 뜻이다 (aperture에 물리 주소를 써도 된다).
    const bool identity = buffer->physicalAddress() != 0 && buffer->physicalAddress() == buffer->deviceAddress();
    snprintf(summary, sizeof(summary), "%ux%u bytes=%zu contiguous=%d dma-identity=%d", mode.width, mode.height,
             buffer->length(), buffer->physicalAddress() != 0, identity);
    setProperty("VVFramebuffer", summary);
    VV_LOG_INFO("gpu: framebuffer %s", summary);
    vv::publishLog(this);
    return true;
}

void VirtioGpuDevice::probeContiguousAllocation()
{
#if VV_DEBUG
    // T-01 확인: 최대 모드(2560×1600, 약 16 MiB)의 물리 연속 할당이 부팅 직후 성공하는지. 확인만 하고 바로 놓는다.
    const uint64_t bytes = vv::display::framebufferBytes(vv::display::kMaxMode);
    VVDmaBuffer *probe = VVDmaBuffer::withLength(static_cast<size_t>(bytes));
    char summary[kSummaryBytes];
    snprintf(summary, sizeof(summary), "%ux%u bytes=%llu %s", vv::display::kMaxMode.width,
             vv::display::kMaxMode.height, bytes,
             probe == nullptr ? "FAILED" : (probe->physicalAddress() != 0 ? "ok-contiguous" : "ok-not-contiguous"));
    setProperty("VVContigProbe", summary);
    VV_LOG_INFO("gpu: contiguous probe %s", summary);
    if (probe != nullptr) {
        probe->release();
    }
#endif
}

void VirtioGpuDevice::failDevice(const char *reason)
{
    VV_LOG_ERR("gpu: init failed: %s", reason);
    setProperty("VVInitResult", reason);
    restoreNdrv(reason);
    if (mTransport != nullptr) {
        // §3.1.1: 회복할 수 없으면 FAILED를 쓴다.
        mTransport->addStatus(v::status::kFailed);
    }
    releaseDevice();
    vv::publishLog(this);
}

void VirtioGpuDevice::releaseDevice()
{
    stopTimers();
    if (mGate != nullptr) {
        inGateRevokeBlobs();
    }
    // 장치가 큐 메모리를 더 쓰지 않도록 reset을 먼저 한다. reset 뒤에는 인터럽트도 오지 않는다.
    if (mTransport != nullptr) {
        mTransport->reset();
    }
    if (mWorkLoop != nullptr) {
        releaseInterrupts();
    }
    releaseQueues();
    if (mTransport != nullptr) {
        mTransport->release();
        mTransport = nullptr;
    }
    if (mGate != nullptr) {
        if (mWorkLoop != nullptr) {
            mWorkLoop->removeEventSource(mGate);
        }
        mGate->release();
        mGate = nullptr;
    }
    // 장치를 reset한 뒤라 프레임버퍼·명령 버퍼를 더는 쓰지 않는다.
    if (mFramebuffer != nullptr) {
        mFramebuffer->release();
        mFramebuffer = nullptr;
    }
    if (mCommandBuffer != nullptr) {
        mCommandBuffer->release();
        mCommandBuffer = nullptr;
    }
    if (mRenderBuffer != nullptr) {
        mRenderBuffer->release();
        mRenderBuffer = nullptr;
    }
    freeBlobState();
    releaseCursor();
    releaseShadow();
}

void VirtioGpuDevice::publishPciDiagnostics(IOPCIDevice *pci)
{
    const uint16_t command = pci->configRead16(kIOPCIConfigCommand);
    auto read8 = [pci](uint8_t offset) { return pci->configRead8(offset); };
    const uint8_t msix = vv::pci::findCapability(read8, vv::pci::kCapIdMsix);
    const uint16_t msixControl =
        msix != 0 ? pci->configRead16(static_cast<uint8_t>(msix + vv::pci::kMsixControlOffset)) : 0;
    setProperty("VVPciCommand", command, 16);
    setProperty("VVMsixControl", msixControl, 16);
    VV_LOG_INFO("gpu: pci cmd=0x%04x msix cap=0x%02x control=0x%04x", command, msix, msixControl);
}

void VirtioGpuDevice::startTimers()
{
    mStatusTimer = IOTimerEventSource::timerEventSource(this, &VirtioGpuDevice::statusTimerFired);
    if (mStatusTimer == nullptr || mWorkLoop->addEventSource(mStatusTimer) != kIOReturnSuccess) {
        VV_LOG_ERR("gpu: status timer setup failed");
    } else {
        mStatusTimer->setTimeoutMS(kStatusWatchIntervalMs);
    }
    if (testResetRequested()) {
        mTestResetTimer = IOTimerEventSource::timerEventSource(this, &VirtioGpuDevice::testResetFired);
        if (mTestResetTimer != nullptr && mWorkLoop->addEventSource(mTestResetTimer) == kIOReturnSuccess) {
            mTestResetTimer->setTimeoutMS(kTestResetDelayMs);
            VV_LOG_INFO("gpu: test reset scheduled in %u ms", kTestResetDelayMs);
        }
    }
    if (bootArgEnabled(kTestPatternBootArg)) {
        mPatternTimer = IOTimerEventSource::timerEventSource(this, &VirtioGpuDevice::patternTimerFired);
        if (mPatternTimer != nullptr && mWorkLoop->addEventSource(mPatternTimer) == kIOReturnSuccess) {
            mPatternTimer->setTimeoutMS(kPatternStartDelayMs);
            setProperty("VVPatternTest", "scheduled");
            VV_LOG_INFO("gpu: pattern test scheduled in %u ms", kPatternStartDelayMs);
        }
    }
    if (bootArgEnabled(kTakeoverBootArg)) {
        mTakeoverTimer = IOTimerEventSource::timerEventSource(this, &VirtioGpuDevice::takeoverTimerFired);
        if (mTakeoverTimer != nullptr && mWorkLoop->addEventSource(mTakeoverTimer) == kIOReturnSuccess) {
            mTakeoverTimer->setTimeoutMS(kTakeoverDelayMs);
            setProperty("VVTakeover", "scheduled");
            VV_LOG_INFO("gpu: takeover scheduled in %u ms", kTakeoverDelayMs);
        }
    }
    if (mIrqMode != v::IrqMode::Poll) {
        return;
    }
    mPollTimer = IOTimerEventSource::timerEventSource(this, &VirtioGpuDevice::pollTimerFired);
    if (mPollTimer == nullptr || mWorkLoop->addEventSource(mPollTimer) != kIOReturnSuccess) {
        VV_LOG_ERR("gpu: poll timer setup failed");
        return;
    }
    mPollTimer->setTimeoutMS(v::pollIntervalMs(mPollBusy));
}

void VirtioGpuDevice::stopTimers()
{
    // mPollTimer는 명령을 보내는 스레드도 쓴다(pollSoon). 게이트 안에서 먼저 거두어, 놓은 타이머를 다시 걸지 않게 한다.
    IOTimerEventSource *pollTimer = mPollTimer;
    if (mGate != nullptr) {
        inGate([this]() {
            mPollTimer = nullptr;
            mPollBusy = false;
            return kIOReturnSuccess;
        });
    }
    mPollTimer = nullptr;
    IOTimerEventSource **timers[] = {&mStatusTimer, &pollTimer, &mTestResetTimer, &mPatternTimer, &mTakeoverTimer};
    for (IOTimerEventSource **timer : timers) {
        if (*timer == nullptr) {
            continue;
        }
        (*timer)->cancelTimeout();
        mWorkLoop->removeEventSource(*timer);
        (*timer)->release();
        *timer = nullptr;
    }
}

void VirtioGpuDevice::statusTimerFired(OSObject *owner, IOTimerEventSource *sender)
{
    auto *self = OSDynamicCast(VirtioGpuDevice, owner);
    if (self == nullptr) {
        return;
    }
    self->checkStatus();
    self->publishCounters();
    sender->setTimeoutMS(kStatusWatchIntervalMs);
}

void VirtioGpuDevice::testResetFired(OSObject *owner, IOTimerEventSource *)
{
    // 외부 reset을 흉내 낸다: 드라이버 상태를 그대로 둔 채 장치만 reset한다. 상태 감시가 이를 Lost로 보고 복구해야 한다.
    auto *self = OSDynamicCast(VirtioGpuDevice, owner);
    if (self == nullptr || self->mTransport == nullptr || self->mGivenUp) {
        return;
    }
    self->setProperty("VVTestResetDone", true);
    int kind = 0;
    if (PE_parse_boot_argn(kTestResetBootArg, &kind, sizeof(kind)) && kind == kTestMuteControl) {
        VV_LOG_INFO("gpu: test: controlq will not be notified until recovery");
        self->mTestMuteControl = true;
        return;
    }
    VV_LOG_INFO("gpu: test: simulating external device reset");
    self->mTransport->reset();
}

void VirtioGpuDevice::checkStatus()
{
    if (mTransport == nullptr) {
        return;
    }
    const uint8_t status = mTransport->status();
    ++mStatusChecks;
    if (status != mExpectedStatus && !mGivenUp) {
        ++mStatusMismatches;
        VV_LOG_ERR("gpu: device status changed externally 0x%02x -> 0x%02x", mExpectedStatus, status);
        mExpectedStatus = status;
        const auto health = v::classifyStatus(status);
        if (health != v::DeviceHealth::Ok) {
            recoverDevice(v::deviceHealthName(health));
        }
        vv::publishLog(this);
    }
    setProperty("VVDeviceStatus", status, 8);
    setProperty("VVStatusChecks", mStatusChecks, 32);
    setProperty("VVStatusMismatches", mStatusMismatches, 32);

    // 인터럽트가 오지 않을 때 원인을 가르기 위한 현재 값 (WI-1.005).
    // events_read가 남아 있으면 장치는 이벤트를 냈는데 인터럽트가 처리되지 않은 것이다.
    using Gpu = v::gpu::Config;
    setProperty("VVGpuEventsReadNow", mTransport->deviceRead32(offsetof(Gpu, eventsRead)), 32);
    if (mPci != nullptr) {
        auto read8 = [this](uint8_t offset) { return mPci->configRead8(offset); };
        const uint8_t msix = vv::pci::findCapability(read8, vv::pci::kCapIdMsix);
        if (msix != 0) {
            setProperty("VVMsixControlNow",
                        mPci->configRead16(static_cast<uint8_t>(msix + vv::pci::kMsixControlOffset)), 16);
        }
        setProperty("VVPciCommandNow", mPci->configRead16(kIOPCIConfigCommand), 16);
    }
}

void VirtioGpuDevice::publishCounters()
{
    // 카운터 11개는 kSummaryBytes(128)를 넘어 뒤가 잘렸다 (WI-5.008 vvstat로 발견). 이 요약만 두 배로 잡는다.
    char summary[kSummaryBytes * 2];
    snprintf(summary, sizeof(summary),
             "interrupts=%u config=%u controlq=%u cursorq=%u completions=%u/%u device-errors=%u commands=%u "
             "timeouts=%u errors=%u recoveries=%u",
             mInterrupts, mConfigEvents, mQueueEvents[0], mQueueEvents[1], mCompletions[0], mCompletions[1],
             mDeviceErrors, mCommandsSent, mCommandTimeouts, mCommandErrors, mRecoveries);
    setProperty("VVEventCounters", summary);
    publishCursor();
    publishRenderStats();
}

void VirtioGpuDevice::stop(IOService *provider)
{
    // Metal 서비스는 Venus 서비스보다 먼저 내린다(번들이 Venus 경로를 쓰므로, WI-10.001).
    // 복구 경로와 겹치지 않도록 게이트 안에서 넘겨받고, 기다리는 종료는 게이트 밖에서 한다(WI-10.003).
    if (VVMetalAccelerator *metal = takeMetalService(); metal != nullptr) {
        metal->terminate(kIOServiceRequired | kIOServiceSynchronous);
        metal->release();
    }
    if (mRenderService != nullptr) {
        // 연결이 모두 닫히고 컨텍스트가 회수될 때까지 기다린다.
        mRenderService->terminate(kIOServiceRequired | kIOServiceSynchronous);
        mRenderService->release();
        mRenderService = nullptr;
    }
    mStopping = true;
    mScanoutRequested = false;  // 전송 루프를 멈춘다
    // 대기 중인 thread_call은 취소하고, 이미 실행 중이면 끝날 때까지 기다린다 (mStopping을 보고 빨리 끝난다).
    // (thread_call_cancel_wait는 com.apple.kpi.private라 서드파티 kext가 쓸 수 없다.)
    thread_call_t *calls[] = {&mDisplayQueryCall, &mPatternCall, &mFlushCall, &mTakeoverCall, &mFramebufferMatchCall};
    for (thread_call_t *call : calls) {
        if (*call != nullptr) {
            thread_call_cancel(*call);
        }
    }
    for (uint32_t waited = 0; mDisplayQueryActive != 0 && waited < kDisplayQueryDrainMs; waited += kDrainPollMs) {
        IOSleep(kDrainPollMs);
    }
    for (thread_call_t *call : calls) {
        if (*call == nullptr) {
            continue;
        }
        if (mDisplayQueryActive != 0 || !thread_call_free(*call)) {
            // 해제하지 못하면 메모리를 남기는 쪽을 택한다 (실행 중인 호출이 해제된 객체를 쓰는 것보다 안전).
            VV_LOG_ERR("gpu: thread call still active at stop, leaking it");
        }
        *call = nullptr;
    }
    // 장치를 다른 드라이버(또는 다음 부팅)가 처음부터 쓸 수 있게 reset해 둔다.
    releaseDevice();
    VV_LOG_INFO("gpu: stop");
    vv::publishLog(this);
    if (mWorkLoop != nullptr) {
        mWorkLoop->release();
        mWorkLoop = nullptr;
    }
    if (mPci != nullptr) {
        mPci->release();
        mPci = nullptr;
    }
    IOService::stop(provider);
}

void VirtioGpuDevice::notifyDisplayChanged()
{
    auto *framebuffer = OSDynamicCast(VirtioVideoFramebuffer, mFramebufferClient);
    if (framebuffer != nullptr) {
        framebuffer->displayConfigChanged();
    }
    vv::publishLog(this);
}
