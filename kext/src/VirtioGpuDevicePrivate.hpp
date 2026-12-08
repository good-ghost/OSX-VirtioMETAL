// VirtioGpuDevice 구현 파일들(VirtioGpuDevice.cpp, VirtioGpuDeviceCommands.cpp)이 같이 쓰는 상수.
// 클래스 바깥에 공개할 것이 아니라 이 디렉터리 안에서만 포함한다.
#pragma once

#include <IOKit/IOLib.h>

#include "vv/VirtioGpuSpec.hpp"

namespace vv::gpudevice {

// 속성·로그 요약 문자열 버퍼 크기.
inline constexpr size_t kSummaryBytes = 128;

// 명령 응답 대기 한도 (REQ-024). QEMU는 수 ms 안에 응답하므로 넉넉히 잡는다. 한 번 지나면 링을 직접 확인하고 한 번 더
// 기다린 뒤에 장치를 되돌린다.
inline constexpr uint32_t kCommandTimeoutMs = 1000;
// 다른 명령이 슬롯을 놓기를 기다리는 한도. 명령 하나가 쓸 수 있는 시간(기한 두 번)보다 길게 잡는다.
inline constexpr uint32_t kSlotWaitMs = kCommandTimeoutMs * 3;
// blob 매핑·해제의 응답 한도 (WI-7.006). QEMU는 unmap이 끝날 때까지 명령 처리를 멈추므로 더 길게 잡는다.
// 그동안 다른 명령의 기한도 늘린다(gatedSubmit).
inline constexpr uint32_t kBlobMapTimeoutMs = 5000;
// 동시에 보내는 2D 명령 수 (REQ-024: 하나씩). 명령 버퍼는 슬롯마다 하나다 (WI-7.002).
inline constexpr uint32_t kDisplaySlotCount = 1;
// 슬롯의 명령 버퍼: 앞쪽에 요청, kResponseOffset부터 응답. 가장 큰 응답(RespEdid, 1056바이트)도 들어간다.
inline constexpr uint32_t kCommandBufferBytes = PAGE_SIZE;
inline constexpr uint32_t kResponseOffset = 1024;
inline constexpr uint32_t kMaxRequestBytes = kResponseOffset;
static_assert(sizeof(vv::virtio::gpu::RespEdid) <= kCommandBufferBytes - kResponseOffset,
              "응답 영역이 가장 큰 응답보다 작다");

// 렌더 슬롯의 버퍼 (WI-7.005): 앞 한 page는 화면 슬롯과 같은 요청·응답, 그 뒤가 제출 명령 본문이다.
inline constexpr uint32_t kMaxRenderSubmitBytes = 64 * 1024;
inline constexpr uint32_t kRenderSlotBytes = kCommandBufferBytes + kMaxRenderSubmitBytes;
// 컨텍스트 하나가 매핑할 수 있는 창의 몫 (창 크기 / 이 값).
inline constexpr uint32_t kWindowQuotaDivisor = 2;
// 3D를 협상했을 때의 controlq 크기. 화면 몫과 렌더 슬롯이 모두 들어간다.
inline constexpr uint16_t kRenderControlQueueSize = 256;

} // namespace vv::gpudevice
