// capset 조회 규칙 (WI-7.004, REQ-081). 장치가 준 값은 모두 상한을 검사한다 (NFR-006, NFR-014).
#pragma once

#include <stddef.h>
#include <stdint.h>

#include "vv/VirtioGpuSpec.hpp"

namespace vv::virtio::gpu {

// 조회할 capset 수의 상한. 사양이 정의한 종류는 5개다.
inline constexpr uint32_t kMaxCapsets = 16;
// Venus capset의 상한. virglrenderer 1.1.0의 구조체는 160바이트다(venus_hw.h, MIT). 늘어날 여유를 둔다.
inline constexpr uint32_t kMaxVenusCapsetBytes = 1024;
// 맨 앞 4바이트는 wire_format_version이다. 0이면 렌더러가 Venus를 쓸 수 없다는 뜻이다.
inline constexpr uint32_t kVenusWireVersionBytes = sizeof(uint32_t);
inline constexpr uint32_t kVenusCapsetVersion = 0;

constexpr uint32_t capsetsToQuery(uint32_t numCapsets)
{
    return numCapsets < kMaxCapsets ? numCapsets : kMaxCapsets;
}

enum class CapsetStatus {
    Ready,
    Missing,        // Venus capset이 목록에 없다
    BadSize,        // 크기가 0에 가깝거나 상한을 넘는다
    QueryFailed,    // 명령이 실패했다
    NoWireVersion,  // wire_format_version이 0이다
};

constexpr const char *capsetStatusName(CapsetStatus status)
{
    switch (status) {
    case CapsetStatus::Ready: return "ready";
    case CapsetStatus::Missing: return "missing";
    case CapsetStatus::BadSize: return "bad-size";
    case CapsetStatus::QueryFailed: return "query-failed";
    case CapsetStatus::NoWireVersion: return "no-wire-version";
    }
    return "unknown";
}

constexpr bool isUsableVenusSize(uint32_t bytes)
{
    return bytes >= kVenusWireVersionBytes && bytes <= kMaxVenusCapsetBytes;
}

// 받은 capset 바이트에서 wire_format_version을 읽는다(리틀 엔디언).
constexpr uint32_t venusWireVersion(const uint8_t *data, uint32_t bytes)
{
    if (data == nullptr || bytes < kVenusWireVersionBytes) {
        return 0;
    }
    return uint32_t{data[0]} | (uint32_t{data[1]} << 8) | (uint32_t{data[2]} << 16) | (uint32_t{data[3]} << 24);
}

} // namespace vv::virtio::gpu
