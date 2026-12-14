// Venus 사용자 공간 인터페이스의 커널 쪽 (WI-7.007, REQ-085, NFR-014). 호출 규약은 vv/RenderApi.h.
//
// VirtioGpuRender: 3D 준비가 끝나면 VirtioGpuDevice가 만들어 등록하는 서비스. 3D를 켜지 않으면 없다.
// VirtioGpuUserClient: 연결 하나. 컨텍스트 하나를 가지며, 닫히거나 프로세스가 끝나면 모두 회수한다.
#pragma once

#include <IOKit/IOService.h>
#include <IOKit/IOUserClient.h>

class VirtioGpuDevice;

class VirtioGpuRender : public IOService {
    OSDeclareDefaultStructors(VirtioGpuRender)

public:
    // device에 붙여 시작하고 등록한다. 호출자가 release한다.
    static VirtioGpuRender *publish(VirtioGpuDevice *device);

    IOReturn newUserClient(task_t owningTask, void *securityID, UInt32 type, OSDictionary *properties,
                           IOUserClient **handler) override;
    VirtioGpuDevice *device() const { return mDevice; }

private:
    VirtioGpuDevice *mDevice = nullptr;  // provider라 이 객체보다 오래 산다
};

class VirtioGpuUserClient : public IOUserClient {
    OSDeclareDefaultStructors(VirtioGpuUserClient)

public:
    // 연결을 만들어 provider에 붙여 시작한다. provider는 VirtioGpuRender 또는 VVMetalAccelerator(WI-14.008).
    // allowWindowServer면 Q-15 밖의 _windowserver 계정도 허용한다(WI-14.004).
    static IOReturn open(IOService *provider, VirtioGpuDevice *device, task_t owningTask, void *securityID, UInt32 type,
                         bool allowWindowServer, IOUserClient **handler);

    bool initWithTask(task_t owningTask, void *securityToken, UInt32 type, OSDictionary *properties) override;
    bool start(IOService *provider) override;
    void stop(IOService *provider) override;
    IOReturn clientClose() override;
    IOReturn externalMethod(uint32_t selector, IOExternalMethodArguments *arguments,
                            IOExternalMethodDispatch *dispatch = nullptr, OSObject *target = nullptr,
                            void *reference = nullptr) override;

private:
    // 컨텍스트는 한 번만 열 수 있다. 값은 순서대로만 바뀐다(여는 데 실패하면 None으로 돌아간다).
    enum ContextPhase : UInt32 { kPhaseNone = 0, kPhaseOpening = 1, kPhaseOpen = 2, kPhaseClosed = 3 };

    static IOReturn queryDevice(OSObject *target, void *, IOExternalMethodArguments *arguments);
    static IOReturn readCapset(OSObject *target, void *, IOExternalMethodArguments *arguments);
    static IOReturn openContext(OSObject *target, void *, IOExternalMethodArguments *arguments);
    static IOReturn allocBlob(OSObject *target, void *, IOExternalMethodArguments *arguments);
    static IOReturn mapBlob(OSObject *target, void *, IOExternalMethodArguments *arguments);
    static IOReturn freeBlob(OSObject *target, void *, IOExternalMethodArguments *arguments);
    static IOReturn submit(OSObject *target, void *, IOExternalMethodArguments *arguments);
    static IOReturn wait(OSObject *target, void *, IOExternalMethodArguments *arguments);
    void closeContext();
    // 열린 컨텍스트를 가진 연결. 아니면 nullptr
    static VirtioGpuUserClient *opened(OSObject *target);

    VirtioGpuDevice *mDevice = nullptr;
    task_t mTask = nullptr;
    volatile UInt32 mPhase = kPhaseNone;
    uint32_t mContext = 0;
    bool mWindowServer = false;  // 켬 조건에서 WindowServer가 연 연결(WI-29.006). open()이 넣고 바뀌지 않는다
};
