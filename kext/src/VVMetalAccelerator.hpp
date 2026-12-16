// Metal.framework가 찾는 IOAccelerator 서비스 (WI-10.001·10.002, REQ-090·091·092·103, METAL-DESIGN §2).
//
// Metal.framework는 IOServicePublish 알림으로 {IOProviderClass = IOAccelerator}를 기다리고,
// 서비스의 MetalPluginName·MetalPluginClassName으로 /Library/GPUBundles의 번들을 찾는다(METAL-ANALYSIS MA-08·10·28).
// 공개 헤더의 IOAccelerator만 상속하고(MA-09) GPU 작업은 하지 않는다. user client는 모두 거절하고(K2, REQ-092)
// 거절 횟수를 type별로 세어 VVMetalStats 속성으로 공개한다(REQ-103).
// VirtioGpuDevice가 3D(Venus) 준비를 마친 뒤 vvideo_metal=1일 때만 만들어 등록한다.
#pragma once

#include <IOKit/IOLocks.h>
#include <IOKit/graphics/IOAccelerator.h>

#include "vv/MetalPolicy.hpp"

class VirtioGpuDevice;

class VVMetalAccelerator : public IOAccelerator {
    OSDeclareDefaultStructors(VVMetalAccelerator)

public:
    // device에 붙여 시작하고 등록한다. 실패하면 nullptr. 호출자가 release한다.
    // allowWindowServer면 등록 전에 VVMetalWindowServer 속성을 둔다(WI-14.002, REQ-116).
    static VVMetalAccelerator *publish(VirtioGpuDevice *device, bool allowWindowServer);

    bool init(OSDictionary *properties = nullptr) override;
    void free() override;

    // K2: Metal용 user client는 제공하지 않는다. type별 거절 횟수만 기록한다.
    IOReturn newUserClient(task_t owningTask, void *securityID, UInt32 type, IOUserClient **handler) override;
    IOReturn newUserClient(task_t owningTask, void *securityID, UInt32 type, OSDictionary *properties,
                           IOUserClient **handler) override;

private:
    void publishDisplayPipeCapabilities();
    void publishStats(const vv::metal::RefusalCounts &counts);

    IOLock *mStatsLock = nullptr;  // newUserClient는 여러 프로세스에서 동시에 불릴 수 있다
    uint32_t mProbeFlags = 0;      // 시험용 boot-arg vvideo_metal_ucprobe 값(WI-14.005·23.002)
    VirtioGpuDevice *mDevice = nullptr;  // provider라 이 객체보다 오래 산다. Venus 연결(WI-14.008)에 쓴다
    vv::metal::RefusalCounts mRefusals;
};
