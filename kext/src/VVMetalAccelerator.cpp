#include "VVMetalAccelerator.hpp"

#include <IOKit/IOLib.h>

#include "VVAccelProbeUserClient.hpp"
#include "VVLog.hpp"
#include "VirtioGpuDevice.hpp"
#include "VirtioGpuUserClient.hpp"
#include "vv/RenderApi.h"

OSDefineMetaClassAndStructors(VVMetalAccelerator, IOAccelerator)

namespace m = vv::metal;

namespace {
// "refused=<합계> t0=<n> t4=<n> … other=<n>" 형식. 0인 type은 쓰지 않는다. 16개가 모두 차도 들어가는 크기.
constexpr size_t kStatsBytes = 384;
// 시험용(WI-14.005·23.002, PHASE-PLAN-23 §3): boot-arg에 kEnable 비트가 있으면 type 0·4를 기록용 user client로 열어 준다.
constexpr const char *kProbeBootArg = "vvideo_metal_ucprobe";
constexpr UInt32 kProbedTypes[] = {0, 4};
constexpr UInt32 kMetalDeviceConnectionType = 5;  // MTLIOAccelDevice가 여는 type(거절해도 정상, MA-14·22)

uint32_t probeFlags()
{
    int value = 0;
    return PE_parse_boot_argn(kProbeBootArg, &value, sizeof(value)) ? static_cast<uint32_t>(value) : 0;
}

bool probedType(UInt32 type)
{
    for (UInt32 probed : kProbedTypes) {
        if (type == probed) {
            return true;
        }
    }
    return false;
}
constexpr unsigned kQuotaPropertyBits = 64;
} // namespace

VVMetalAccelerator *VVMetalAccelerator::publish(VirtioGpuDevice *device, bool allowWindowServer)
{
    auto *service = OSTypeAlloc(VVMetalAccelerator);
    if (service == nullptr || !service->init()) {
        OSSafeReleaseNULL(service);
        return nullptr;
    }
    service->mDevice = device;
    service->setProperty(m::kMetalPluginNameKey, m::kMetalPluginName);
    service->setProperty(m::kMetalPluginClassNameKey, m::kMetalPluginClassName);
    // 번들은 장치를 만들 때(+allocWithZone:) 이 속성을 읽으므로 등록 전에 둔다.
    if (allowWindowServer) {
        service->setProperty(m::kWindowServerAllowedKey, kOSBooleanTrue);
    }
    VVRenderDeviceInfo info = {};
    device->describeRender(&info, false);
    service->setProperty(m::kWindowQuotaKey, info.maxMappedBytes, kQuotaPropertyBits);
    device->describeRender(&info, true);
    service->setProperty(m::kWindowServerQuotaKey, info.maxMappedBytes, kQuotaPropertyBits);
    service->publishStats(service->mRefusals);
    if ((service->mProbeFlags & vv::ucprobe::kPublishDisplayPipeCaps) != 0) {
        service->publishDisplayPipeCapabilities();
    }
    if (!service->attach(device)) {
        service->release();
        return nullptr;
    }
    if (!service->start(device)) {
        service->detach(device);
        service->release();
        return nullptr;
    }
    // 게시 알림(IOServicePublish)으로 Metal.framework가 찾는다(MA-08, MA-28).
    service->registerService();
    return service;
}

bool VVMetalAccelerator::init(OSDictionary *properties)
{
    if (!IOAccelerator::init(properties)) {
        return false;
    }
    mStatsLock = IOLockAlloc();
    mProbeFlags = probeFlags();
    if ((mProbeFlags & vv::ucprobe::kEnable) != 0) {
        VV_LOG_INFO("ucprobe: enabled for types 0 and 4 flags=0x%x", mProbeFlags);
    }
    return mStatsLock != nullptr;
}

void VVMetalAccelerator::free()
{
    if (mStatsLock != nullptr) {
        IOLockFree(mStatsLock);
        mStatsLock = nullptr;
    }
    IOAccelerator::free();
}

// 시험용(WI-33.001): Intel·Paravirt 가속기 Info.plist의 값과 같은 사전. 값의 뜻은 이름에서 짐작할 뿐이고, 붙였을 때
// WindowServer·CoreDisplay가 무엇을 더 요청하는지 보려는 것이다.
void VVMetalAccelerator::publishDisplayPipeCapabilities()
{
    OSDictionary *caps = OSDictionary::withCapacity(2);
    if (caps == nullptr) {
        return;
    }
    caps->setObject("DisplayPipeSupported", kOSBooleanTrue);
    caps->setObject("TransactionsSupported", kOSBooleanTrue);
    setProperty("IOAccelDisplayPipeCapabilities", caps);
    caps->release();
    VV_LOG_INFO("ucprobe: published IOAccelDisplayPipeCapabilities");
}

void VVMetalAccelerator::publishStats(const m::RefusalCounts &counts)
{
    char summary[kStatsBytes];
    int used = snprintf(summary, sizeof(summary), "refused=%u", counts.total);
    for (uint32_t type = 0; type < m::kTrackedUserClientTypes && used > 0 && size_t(used) < sizeof(summary); type++) {
        if (counts.byType[type] != 0) {
            used += snprintf(summary + used, sizeof(summary) - size_t(used), " t%u=%u", type, counts.byType[type]);
        }
    }
    if (used > 0 && size_t(used) < sizeof(summary)) {
        snprintf(summary + used, sizeof(summary) - size_t(used), " other=%u", counts.other);
    }
    setProperty(m::kMetalStatsProperty, summary);
}

IOReturn VVMetalAccelerator::newUserClient(task_t owningTask, void *securityID, UInt32 type, IOUserClient **handler)
{
    // WindowServer(type 0·4)와 MTLIOAccelDevice(type 5)는 거절돼도 정상 동작한다(MA-14·22·23).
    if (handler != nullptr) {
        *handler = nullptr;
    }
    // WI-14.008: WindowServer 켬 조건이 있을 때만 Venus 연결을 이 서비스로도 연다(샌드박스가 VirtioGpuRender를 막음, MA-53·54).
    if (type == kVVRenderAcceleratorConnectionType && mDevice != nullptr && mDevice->metalWindowServerAllowed() &&
        !isInactive()) {
        return VirtioGpuUserClient::open(this, mDevice, owningTask, securityID, type, true, handler);
    }
    const bool probeOther = (mProbeFlags & vv::ucprobe::kProbeOtherTypes) != 0 && type != kMetalDeviceConnectionType;
    if ((mProbeFlags & vv::ucprobe::kEnable) != 0 && (probedType(type) || probeOther) && handler != nullptr && !isInactive()) {
        *handler = VVAccelProbeUserClient::open(this, owningTask, securityID, type, mProbeFlags);
        if (*handler != nullptr) {
            return kIOReturnSuccess;
        }
    }
    // 속성 갱신까지 잠금 안에서 해 동시에 열 때 오래된 값이 나중에 쓰이지 않게 한다.
    // setProperty가 잡는 레지스트리 잠금은 이 잠금을 다시 잡지 않으므로 교착이 생기지 않는다.
    IOLockLock(mStatsLock);
    m::countRefusal(mRefusals, type);
    publishStats(mRefusals);
    IOLockUnlock(mStatsLock);
    return kIOReturnUnsupported;
}

IOReturn VVMetalAccelerator::newUserClient(task_t owningTask, void *securityID, UInt32 type, OSDictionary *,
                                           IOUserClient **handler)
{
    return newUserClient(owningTask, securityID, type, handler);
}
