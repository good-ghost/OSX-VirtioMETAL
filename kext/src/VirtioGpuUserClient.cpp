#include "VirtioGpuUserClient.hpp"

#include <IOKit/IOKitKeys.h>
#include <IOKit/IOLib.h>
#include <IOKit/IOMemoryDescriptor.h>
#include <sys/kauth.h>

#include "VVLog.hpp"
#include "VirtioGpuDevice.hpp"
#include "VirtioGpuDevicePrivate.hpp"
#include "vv/MetalPolicy.hpp"
#include "vv/RenderApi.h"

OSDefineMetaClassAndStructors(VirtioGpuRender, IOService)
OSDefineMetaClassAndStructors(VirtioGpuUserClient, IOUserClient)

namespace {
using namespace vv::gpudevice;

constexpr uint32_t kMaxWaitMs = 1000;

// 64비트 scalar를 32비트로 좁힌다. 넘치면 false (잘린 값이 다른 뜻이 되지 않게 한다).
bool narrow(uint64_t value, uint32_t *out)
{
    *out = static_cast<uint32_t>(value);
    return value <= UINT32_MAX;
}
} // namespace

VirtioGpuRender *VirtioGpuRender::publish(VirtioGpuDevice *device)
{
    auto *service = OSTypeAlloc(VirtioGpuRender);
    if (service == nullptr || !service->init()) {
        OSSafeReleaseNULL(service);
        return nullptr;
    }
    service->mDevice = device;
    if (!service->attach(device)) {
        service->release();
        return nullptr;
    }
    if (!service->start(device)) {
        service->detach(device);
        service->release();
        return nullptr;
    }
    service->registerService();
    return service;
}

IOReturn VirtioGpuRender::newUserClient(task_t owningTask, void *securityID, UInt32 type, OSDictionary *,
                                        IOUserClient **handler)
{
    if (type != kVVRenderConnectionType || isInactive()) {
        return kIOReturnBadArgument;
    }
    return VirtioGpuUserClient::open(this, mDevice, owningTask, securityID, type, mDevice->metalWindowServerAllowed(), handler);
}

IOReturn VirtioGpuUserClient::open(IOService *provider, VirtioGpuDevice *device, task_t owningTask, void *securityID,
                                   UInt32 type, bool allowWindowServer, IOUserClient **handler)
{
    if (provider == nullptr || device == nullptr || handler == nullptr) {
        return kIOReturnBadArgument;
    }
    // newUserClient는 여는 프로세스의 스레드에서 불리므로 지금 자격 증명이 그 프로세스의 것이다.
    const uint32_t uid = kauth_getuid();
    const bool windowServer = vv::metal::renderAccessForWindowServer(allowWindowServer, uid);
    // Q-15: root 또는 콘솔에 로그인한 사용자만 쓴다. WindowServer 켬 조건이 있으면 _windowserver 계정도 연다(WI-14.004 시험).
    if (IOUserClient::clientHasPrivilege(securityID, kIOClientPrivilegeAdministrator) != kIOReturnSuccess &&
        IOUserClient::clientHasPrivilege(securityID, kIOClientPrivilegeLocalUser) != kIOReturnSuccess) {
        if (!windowServer) {
            VV_LOG_INFO("render: user client refused uid=%u (not root or console user)", uid);
            return kIOReturnNotPrivileged;
        }
        VV_LOG_INFO("render: user client allowed for windowserver uid=%u (vvideo_metal_ws)", uid);
    }
    auto *client = OSTypeAlloc(VirtioGpuUserClient);
    if (client == nullptr) {
        return kIOReturnNoMemory;
    }
    if (!client->initWithTask(owningTask, securityID, type, nullptr)) {
        client->release();
        return kIOReturnInternalError;
    }
    client->mDevice = device;
    client->mWindowServer = windowServer;
    if (!client->attach(provider)) {
        client->release();
        return kIOReturnInternalError;
    }
    if (!client->start(provider)) {
        client->detach(provider);
        client->release();
        return kIOReturnInternalError;
    }
    *handler = client;
    return kIOReturnSuccess;
}

bool VirtioGpuUserClient::initWithTask(task_t owningTask, void *securityToken, UInt32 type, OSDictionary *properties)
{
    if (owningTask == nullptr || !IOUserClient::initWithTask(owningTask, securityToken, type, properties)) {
        return false;
    }
    mTask = owningTask;
    // IOKit이 호출을 잠근다: 호출들은 함께 들어오고(기다리는 호출이 다른 호출을 막지 않게), 닫기는 혼자 들어온다.
    setProperty(kIOUserClientDefaultLockingKey, kOSBooleanTrue);
    setProperty(kIOUserClientDefaultLockingSetPropertiesKey, kOSBooleanTrue);
    setProperty(kIOUserClientDefaultLockingSingleThreadExternalMethodKey, kOSBooleanFalse);
    setProperty(kIOUserClientEntitlementsKey, kOSBooleanFalse);
    return true;
}

bool VirtioGpuUserClient::start(IOService *provider)
{
    // mDevice는 open()이 provider 종류와 관계없이 넣는다(VirtioGpuRender 또는 VVMetalAccelerator, WI-14.008).
    return mDevice != nullptr && IOUserClient::start(provider);
}

void VirtioGpuUserClient::stop(IOService *provider)
{
    // 닫지 않았는데 서비스가 먼저 끝난 경우(드라이버 stop)에 대비한다.
    closeContext();
    IOUserClient::stop(provider);
}

void VirtioGpuUserClient::closeContext()
{
    if (OSCompareAndSwap(kPhaseOpen, kPhaseClosed, &mPhase)) {
        mDevice->destroyRenderContext(mContext);
    } else {
        OSCompareAndSwap(kPhaseNone, kPhaseClosed, &mPhase);
    }
}

IOReturn VirtioGpuUserClient::clientClose()
{
    // 프로세스가 끝나도 여기로 온다(IOUserClient::clientDied). 닫기는 혼자 실행되므로 진행 중인 호출이 없다.
    closeContext();
    if (!isInactive()) {
        terminate();
    }
    return kIOReturnSuccess;
}

IOReturn VirtioGpuUserClient::externalMethod(uint32_t selector, IOExternalMethodArguments *arguments,
                                             IOExternalMethodDispatch *, OSObject *, void *)
{
    // 함수, scalar 입력 수, struct 입력 크기, scalar 출력 수, struct 출력 크기. VVRenderSelector 순서다.
    static const IOExternalMethodDispatch kMethods[kVVRenderSelectorCount] = {
        {&VirtioGpuUserClient::queryDevice, 0, 0, 0, sizeof(VVRenderDeviceInfo)},
        {&VirtioGpuUserClient::readCapset, 2, 0, 0, kIOUCVariableStructureSize},
        {&VirtioGpuUserClient::openContext, 1, 0, 0, 0},
        {&VirtioGpuUserClient::allocBlob, 4, 0, 2, 0},
        {&VirtioGpuUserClient::mapBlob, 1, 0, 3, 0},
        {&VirtioGpuUserClient::freeBlob, 1, 0, 0, 0},
        {&VirtioGpuUserClient::submit, 1, kIOUCVariableStructureSize, 1, 0},
        {&VirtioGpuUserClient::wait, 3, 0, 0, 0},
    };
    if (selector >= kVVRenderSelectorCount) {
        return kIOReturnUnsupported;
    }
    if (arguments->asyncWakePort != MACH_PORT_NULL) {
        return kIOReturnUnsupported;
    }
    return IOUserClient::externalMethod(selector, arguments, const_cast<IOExternalMethodDispatch *>(&kMethods[selector]),
                                        this, nullptr);
}

VirtioGpuUserClient *VirtioGpuUserClient::opened(OSObject *target)
{
    auto *self = OSDynamicCast(VirtioGpuUserClient, target);
    return self != nullptr && self->mPhase == kPhaseOpen ? self : nullptr;
}

IOReturn VirtioGpuUserClient::queryDevice(OSObject *target, void *, IOExternalMethodArguments *arguments)
{
    auto *self = OSDynamicCast(VirtioGpuUserClient, target);
    if (self == nullptr || arguments->structureOutput == nullptr) {
        return kIOReturnBadArgument;
    }
    VVRenderDeviceInfo info = {};
    self->mDevice->describeRender(&info, self->mWindowServer);
    bcopy(&info, arguments->structureOutput, sizeof(info));
    return kIOReturnSuccess;
}

IOReturn VirtioGpuUserClient::readCapset(OSObject *target, void *, IOExternalMethodArguments *arguments)
{
    auto *self = OSDynamicCast(VirtioGpuUserClient, target);
    uint32_t id = 0;
    uint32_t version = 0;
    if (self == nullptr || arguments->structureOutput == nullptr || !narrow(arguments->scalarInput[0], &id) ||
        !narrow(arguments->scalarInput[1], &version)) {
        return kIOReturnBadArgument;
    }
    uint32_t bytes = arguments->structureOutputSize;
    const IOReturn ret = self->mDevice->readVenusCapset(id, version, arguments->structureOutput, &bytes);
    arguments->structureOutputSize = ret == kIOReturnSuccess ? bytes : 0;
    return ret;
}

IOReturn VirtioGpuUserClient::openContext(OSObject *target, void *, IOExternalMethodArguments *arguments)
{
    auto *self = OSDynamicCast(VirtioGpuUserClient, target);
    if (self == nullptr || arguments->scalarInput[0] != vv::virtio::gpu::kCapsetIdVenus) {
        return kIOReturnBadArgument;
    }
    if (!OSCompareAndSwap(kPhaseNone, kPhaseOpening, &self->mPhase)) {
        return kIOReturnExclusiveAccess;
    }
    uint32_t context = 0;
    const IOReturn ret = self->mDevice->createRenderContext(&context, self->mWindowServer);
    if (ret == kIOReturnSuccess) {
        self->mContext = context;
    }
    OSCompareAndSwap(kPhaseOpening, ret == kIOReturnSuccess ? kPhaseOpen : kPhaseNone, &self->mPhase);
    return ret;
}

IOReturn VirtioGpuUserClient::allocBlob(OSObject *target, void *, IOExternalMethodArguments *arguments)
{
    VirtioGpuUserClient *self = opened(target);
    if (self == nullptr) {
        return kIOReturnNotOpen;
    }
    uint32_t flags = 0;
    uint32_t handle = 0;
    uint32_t resourceId = 0;
    if (arguments->scalarInput[0] != kVVRenderBlobHost3d || !narrow(arguments->scalarInput[1], &flags)) {
        return kIOReturnBadArgument;
    }
    const IOReturn ret = self->mDevice->createBlob(self->mContext, flags, arguments->scalarInput[2],
                                                   arguments->scalarInput[3], &handle, &resourceId);
    arguments->scalarOutput[0] = handle;
    arguments->scalarOutput[1] = resourceId;
    return ret;
}

IOReturn VirtioGpuUserClient::mapBlob(OSObject *target, void *, IOExternalMethodArguments *arguments)
{
    VirtioGpuUserClient *self = opened(target);
    if (self == nullptr) {
        return kIOReturnNotOpen;
    }
    uint32_t handle = 0;
    uint32_t cache = 0;
    mach_vm_address_t address = 0;
    uint64_t size = 0;
    if (!narrow(arguments->scalarInput[0], &handle)) {
        return kIOReturnBadArgument;
    }
    const IOReturn ret = self->mDevice->mapBlob(self->mContext, handle, self->mTask, &address, &size, &cache);
    arguments->scalarOutput[0] = address;
    arguments->scalarOutput[1] = size;
    arguments->scalarOutput[2] = cache;
    return ret;
}

IOReturn VirtioGpuUserClient::freeBlob(OSObject *target, void *, IOExternalMethodArguments *arguments)
{
    VirtioGpuUserClient *self = opened(target);
    uint32_t handle = 0;
    if (self == nullptr) {
        return kIOReturnNotOpen;
    }
    if (!narrow(arguments->scalarInput[0], &handle)) {
        return kIOReturnBadArgument;
    }
    return self->mDevice->freeBlob(self->mContext, handle);
}

IOReturn VirtioGpuUserClient::submit(OSObject *target, void *, IOExternalMethodArguments *arguments)
{
    VirtioGpuUserClient *self = opened(target);
    uint32_t ring = 0;
    uint64_t sequence = 0;
    if (self == nullptr) {
        return kIOReturnNotOpen;
    }
    if (!narrow(arguments->scalarInput[0], &ring)) {
        return kIOReturnBadArgument;
    }
    IOReturn ret = kIOReturnSuccess;
    if (IOMemoryDescriptor *memory = arguments->structureInputDescriptor; memory != nullptr) {
        // 4 KiB를 넘는 입력은 사용자 메모리로 온다. 한 번에 커널로 복사해 두어, 검사한 뒤 바뀌지 않게 한다.
        const uint64_t length = memory->getLength();
        if (length == 0 || length > kMaxRenderSubmitBytes) {
            return kIOReturnBadArgument;
        }
        const auto bytes = static_cast<uint32_t>(length);
        void *copy = IOMallocData(bytes);
        if (copy == nullptr) {
            return kIOReturnNoMemory;
        }
        ret = memory->prepare(kIODirectionOut);
        if (ret == kIOReturnSuccess) {
            const bool complete = memory->readBytes(0, copy, bytes) == bytes;
            memory->complete(kIODirectionOut);
            ret = complete ? self->mDevice->submitRender(self->mContext, ring, copy, bytes, &sequence)
                           : kIOReturnVMError;
        }
        IOFreeData(copy, bytes);
    } else {
        ret = self->mDevice->submitRender(self->mContext, ring, arguments->structureInput,
                                          arguments->structureInputSize, &sequence);
    }
    arguments->scalarOutput[0] = sequence;
    return ret;
}

IOReturn VirtioGpuUserClient::wait(OSObject *target, void *, IOExternalMethodArguments *arguments)
{
    VirtioGpuUserClient *self = opened(target);
    uint32_t ring = 0;
    if (self == nullptr) {
        return kIOReturnNotOpen;
    }
    if (!narrow(arguments->scalarInput[0], &ring)) {
        return kIOReturnBadArgument;
    }
    const uint64_t requested = arguments->scalarInput[2];
    const uint32_t timeoutMs = requested < kMaxWaitMs ? static_cast<uint32_t>(requested) : kMaxWaitMs;
    return self->mDevice->waitRender(self->mContext, ring, arguments->scalarInput[1], timeoutMs);
}
