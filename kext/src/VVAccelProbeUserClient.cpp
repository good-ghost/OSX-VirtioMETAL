// 시험용 (WI-14.005, WI-23.002). 설명은 VVAccelProbeUserClient.hpp.
#include "VVAccelProbeUserClient.hpp"

#include <IOKit/IOKitKeys.h>
#include <IOKit/IOLib.h>
#include <sys/proc.h>

#include "VVLog.hpp"

OSDefineMetaClassAndStructors(VVAccelProbeUserClient, IOUserClient)

namespace {
constexpr uint32_t kDetailedCalls = 200;
constexpr uint32_t kSampleEvery = 100;
constexpr uint32_t kLoggedScalars = 6;
constexpr uint32_t kLoggedStructBytes = 16;
// 16바이트를 "xx" 두 글자씩 + 끝 NUL
constexpr size_t kHexBytes = kLoggedStructBytes * 2 + 1;

void hexPrefix(const void *data, uint32_t size, char (&out)[kHexBytes])
{
    static const char kDigits[] = "0123456789abcdef";
    const auto *bytes = static_cast<const uint8_t *>(data);
    const uint32_t count = size < kLoggedStructBytes ? size : kLoggedStructBytes;
    size_t used = 0;
    for (uint32_t i = 0; i < count && bytes != nullptr; i++) {
        out[used++] = kDigits[bytes[i] >> 4];
        out[used++] = kDigits[bytes[i] & 0xf];
    }
    out[used] = '\0';
}
} // namespace

VVAccelProbeUserClient *VVAccelProbeUserClient::open(IOService *provider, task_t owningTask, void *securityID, UInt32 type,
                                                     uint32_t flags)
{
    auto *client = OSTypeAlloc(VVAccelProbeUserClient);
    if (client == nullptr) {
        return nullptr;
    }
    client->mFlags = flags;
    if (!client->initWithTask(owningTask, securityID, type, nullptr) || !client->attach(provider)) {
        client->release();
        return nullptr;
    }
    if (!client->start(provider)) {
        client->detach(provider);
        client->release();
        return nullptr;
    }
    return client;
}

bool VVAccelProbeUserClient::initWithTask(task_t owningTask, void *securityToken, UInt32 type, OSDictionary *properties)
{
    if (!IOUserClient::initWithTask(owningTask, securityToken, type, properties)) {
        return false;
    }
    mType = type;
    // newUserClient는 여는 프로세스의 스레드에서 불리므로 지금 프로세스가 연 쪽이다.
    mPid = proc_selfpid();
    proc_selfname(mProcess, sizeof(mProcess));
    setProperty(kIOUserClientDefaultLockingKey, kOSBooleanTrue);
    setProperty(kIOUserClientEntitlementsKey, kOSBooleanFalse);
    VV_LOG_INFO("ucprobe: open t%u pid %d %s", mType, mPid, mProcess);
    return true;
}

bool VVAccelProbeUserClient::shouldLog()
{
    const uint32_t call = ++mCalls;
    return call <= kDetailedCalls || call % kSampleEvery == 0;
}

// 실험 응답(WI-14.005b). 성공으로 답할 호출이면 출력을 채우고 kIOReturnSuccess, 아니면 kIOReturnUnsupported.
IOReturn VVAccelProbeUserClient::answer(uint32_t selector, IOExternalMethodArguments *arguments)
{
    namespace u = vv::ucprobe;
    bool success = false;
    uint64_t firstScalar = 0;
    if (mType == 0 && selector == 7 && (mFlags & u::kAnswerSurfaceSetIDMode) != 0) {
        success = true;
    } else if (mType == 0 && (selector == 9 || selector == 17) && (mFlags & u::kAnswerSurfaceShape) != 0) {
        success = true;
    } else if (mType == 4 && (selector == 4 || selector == 7 || selector == 8) && (mFlags & u::kAnswerType4Rest) != 0) {
        success = true;
    } else if (mType == 4 && selector == 0 && (mFlags & u::kAnswerType4Query) != 0) {
        success = true;
        const uint32_t choice = (mFlags >> u::kType4ValueShift) & u::kType4ValueMask;
        if (choice == 1) {
            firstScalar = 1;
        } else if (choice == 2 && arguments->scalarInputCount > 0) {
            firstScalar = arguments->scalarInput[0];
        }
    }
    if (!success) {
        return kIOReturnUnsupported;
    }
    for (uint32_t i = 0; i < arguments->scalarOutputCount; i++) {
        arguments->scalarOutput[i] = i == 0 ? firstScalar : 0;
    }
    if (arguments->structureOutput != nullptr && arguments->structureOutputSize > 0) {
        bzero(arguments->structureOutput, arguments->structureOutputSize);
    }
    return kIOReturnSuccess;
}

IOReturn VVAccelProbeUserClient::externalMethod(uint32_t selector, IOExternalMethodArguments *arguments,
                                                IOExternalMethodDispatch *, OSObject *, void *)
{
    const IOReturn result = answer(selector, arguments);
    if (!shouldLog()) {
        return result;
    }
    uint64_t scalars[kLoggedScalars] = {};
    for (uint32_t i = 0; i < kLoggedScalars && i < arguments->scalarInputCount; i++) {
        scalars[i] = arguments->scalarInput[i];
    }
    char hex[kHexBytes] = {};
    hexPrefix(arguments->structureInput, arguments->structureInputSize, hex);
    const uint64_t structInDescriptorBytes =
        arguments->structureInputDescriptor != nullptr ? arguments->structureInputDescriptor->getLength() : 0;
    const uint64_t structOutDescriptorBytes =
        arguments->structureOutputDescriptor != nullptr ? arguments->structureOutputDescriptor->getLength() : 0;
    VV_LOG_INFO("ucprobe: call t%u pid %d %s #%u sel=%u scalarIn=%u [%llx %llx %llx %llx] structIn=%u/%llu [%s] "
                "scalarOut=%u structOut=%u/%llu async=%d -> %s out0=%llx [%llx %llx]",
                mType, mPid, mProcess, mCalls, selector, arguments->scalarInputCount, scalars[0], scalars[1], scalars[2],
                scalars[3], arguments->structureInputSize, structInDescriptorBytes, hex, arguments->scalarOutputCount,
                arguments->structureOutputSize, structOutDescriptorBytes, arguments->asyncWakePort != MACH_PORT_NULL,
                result == kIOReturnSuccess ? "ok" : "fail",
                arguments->scalarOutputCount > 0 && result == kIOReturnSuccess ? arguments->scalarOutput[0] : 0ULL,
                scalars[4], scalars[5]);
    return result;
}

IOReturn VVAccelProbeUserClient::clientMemoryForType(UInt32 type, IOOptionBits *options, IOMemoryDescriptor **memory)
{
    if (shouldLog()) {
        VV_LOG_INFO("ucprobe: memory t%u pid %d %s #%u memoryType=%u options=%x", mType, mPid, mProcess, mCalls, type,
                    options != nullptr ? *options : 0);
    }
    if (memory != nullptr) {
        *memory = nullptr;
    }
    return kIOReturnUnsupported;
}

IOReturn VVAccelProbeUserClient::registerNotificationPort(mach_port_t, UInt32 type, io_user_reference_t refCon)
{
    if (shouldLog()) {
        VV_LOG_INFO("ucprobe: notify t%u pid %d %s #%u portType=%u refCon=%llx", mType, mPid, mProcess, mCalls, type,
                    static_cast<unsigned long long>(refCon));
    }
    return kIOReturnUnsupported;
}

IOReturn VVAccelProbeUserClient::connectClient(IOUserClient *client)
{
    if (shouldLog()) {
        VV_LOG_INFO("ucprobe: connect t%u pid %d %s #%u other=%s", mType, mPid, mProcess, mCalls,
                    client != nullptr ? client->getMetaClass()->getClassName() : "null");
    }
    return kIOReturnUnsupported;
}

IOReturn VVAccelProbeUserClient::setProperties(OSObject *properties)
{
    if (shouldLog()) {
        VV_LOG_INFO("ucprobe: setProperties t%u pid %d %s #%u kind=%s", mType, mPid, mProcess, mCalls,
                    properties != nullptr ? properties->getMetaClass()->getClassName() : "null");
    }
    return kIOReturnUnsupported;
}

IOReturn VVAccelProbeUserClient::clientClose()
{
    VV_LOG_INFO("ucprobe: close t%u pid %d %s calls=%u", mType, mPid, mProcess, mCalls);
    terminate();
    return kIOReturnSuccess;
}
