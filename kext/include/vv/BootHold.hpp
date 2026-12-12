// 부팅 화면 유지(첫 SET_SCANOUT 미루기)의 제한 시간과 끝내는 방법 (WI-27.006, WI-28.001, REQ-035 v4.16).
// 커널 헤더에 의존하지 않아 사용자 공간 단위 테스트(tests/)에서도 컴파일된다.
#pragma once

#include <stdint.h>

namespace vv {

// boot-arg `vvideo_boot_hold=<ms>`로 제한 시간을 바꾸고 0 이하면 미루지 않는다(검은 첫 scanout, REQ-035 v4.9 동작).
inline constexpr const char *kBootHoldBootArg = "vvideo_boot_hold";
inline constexpr uint32_t kBootHoldDefaultMs = 30000;
inline constexpr uint32_t kBootHoldMaxMs = 60000;

// boot-arg에서 읽은 값(없으면 hasValue=false)을 제한 시간(ms)으로 바꾼다. 0이면 유지하지 않는다.
constexpr uint32_t bootHoldMsFromBootArg(bool hasValue, int value)
{
    if (!hasValue) {
        return kBootHoldDefaultMs;
    }
    if (value <= 0) {
        return 0;
    }
    return static_cast<uint32_t>(value) > kBootHoldMaxMs ? kBootHoldMaxMs : static_cast<uint32_t>(value);
}

// 유지를 끝내는 이유.
enum class BootHoldEnd {
    ModeSet,  // WindowServer가 모드를 설정함(해상도가 같아도, MA-116)
    Timeout,  // 제한 시간이 지남
    Stop,     // scanout을 멈춤
};

// 유지를 끝낼 때 프레임버퍼를 검게 지울지. 모드 설정은 WindowServer가 그리기 전이라 지운다(전환 순간 호스트 표시 결함
// MA-99·100이 검게 보이도록). 시간 초과 때는 WindowServer가 이미 그렸을 수 있어 지우지 않는다: 지우면 다시 그리지 않는
// 영역(메뉴 막대 등)이 검게 남는다(MA-116 결함 1). 멈춤은 화면을 더 보내지 않으므로 지워도 영향이 없다.
constexpr bool bootHoldEndClearsFramebuffer(BootHoldEnd end)
{
    return end != BootHoldEnd::Timeout;
}

// 진단 속성(`VVBootScreen`)과 로그에 쓰는 이름.
constexpr const char *bootHoldEndName(BootHoldEnd end)
{
    switch (end) {
    case BootHoldEnd::ModeSet:
        return "mode-set";
    case BootHoldEnd::Timeout:
        return "timeout";
    case BootHoldEnd::Stop:
        return "stop";
    }
    return "unknown";
}

} // namespace vv
