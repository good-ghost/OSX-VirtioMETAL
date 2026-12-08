// VirtioGpuDevice::inGate의 정의. 3D 구현 파일들이 함께 쓴다 (WI-7.005, WI-7.006).
#pragma once

#include <IOKit/IOCommandGate.h>

#include "VirtioGpuDevice.hpp"

template <typename Action>
IOReturn VirtioGpuDevice::inGate(Action action)
{
    if (mGate == nullptr) {
        return kIOReturnNotReady;
    }
    return mGate->runAction(
        [](OSObject *, void *argument, void *, void *, void *) -> IOReturn { return (*static_cast<Action *>(argument))(); },
        &action);
}
