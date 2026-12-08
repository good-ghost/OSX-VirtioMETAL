// 구조화 제어 흐름 시험 커널 (WI-16.002, REQ-118, METAL-ANALYSIS MA-65).
// Metal 컴파일러가 구조화되지 않은 LLVM 흐름으로 남기는 모양을 하나씩 담는다: 짧은 회로, 이른 반환, switch(경우 넘어감
// 포함), 조건문 갈래 안의 break·continue, 반복문 안의 return, 겹친 반복문 안쪽의 return.
// 두 번째 조건이나 경우마다 다른 메모리 읽기를 둔 것은 컴파일러가 분기를 select나 표 조회로 바꾸지 못하게 하려는 것이다.
// CPU 기준값은 control_reference.h(같은 계산을 C로 옮긴 것)이고, 리눅스 RADV(converter/run-kernels.sh)와 VM 번들
// (tests/metal/mtlcompute.m)이 같은 기준으로 비교한다. 입력은 256개, 출력은 2 × 256개(0으로 채워 시작).
#include <metal_stdlib>
using namespace metal;

constant uint kMask = 255;

kernel void control_short_circuit(device const int *in [[buffer(0)]], device int *out [[buffer(1)]],
                                  uint gid [[thread_position_in_grid]])
{
    const int a = in[gid];
    int r = a * 3;
    if (a > 5 || in[(gid + 1) & kMask] == 3) {
        out[2 * gid + 1] = a;
        r = r + 7;
    }
    out[2 * gid] = r;
}

kernel void control_early_return(device const int *in [[buffer(0)]], device int *out [[buffer(1)]],
                                 uint gid [[thread_position_in_grid]])
{
    const int a = in[gid];
    if (a < 0) {
        out[2 * gid] = -1;
        return;
    }
    int s = 0;
    for (int j = 0; j < (a & 7); ++j) {
        s += in[(gid + uint(j)) & kMask];
    }
    out[2 * gid] = s;
    out[2 * gid + 1] = 1;
}

kernel void control_switch(device const int *in [[buffer(0)]], device int *out [[buffer(1)]],
                           uint gid [[thread_position_in_grid]])
{
    const int a = in[gid];
    int r;
    switch (a & 15) {
    case 0:
        r = in[(gid + 1) & kMask] * 2;
        break;
    case 3:
        r = in[(gid + 2) & kMask] - 5;
        break;
    case 7:
        r = a ^ 0x55;
        out[2 * gid + 1] = 9;
        break;
    case 12:
        r = in[(gid + 3) & kMask] + a;
        break;
    default:
        r = a + 100;
        break;
    }
    out[2 * gid] = r;
}

kernel void control_switch_fallthrough(device const int *in [[buffer(0)]], device int *out [[buffer(1)]],
                                       uint gid [[thread_position_in_grid]])
{
    const int a = in[gid];
    int r = 0;
    switch (a & 7) {
    case 1:
        r += in[(gid + 3) & kMask];
        [[fallthrough]];
    case 2:
        r += 10;
        out[2 * gid + 1] = r;
        break;
    case 5:
        r = in[(gid + 5) & kMask];
        [[fallthrough]];
    case 6:
        r *= 3;
        break;
    default:
        r = -7;
        break;
    }
    out[2 * gid] = r;
}

kernel void control_loop_break(device const int *in [[buffer(0)]], device int *out [[buffer(1)]],
                               uint gid [[thread_position_in_grid]])
{
    int s = 0;
    int j = 0;
    for (; j < 64; ++j) {
        const int v = in[(gid + uint(j)) & kMask];
        if (v > 15) {
            if ((v & 1) != 0) {
                break;
            }
            s += 100;
        }
        s += v;
    }
    out[2 * gid] = s;
    out[2 * gid + 1] = j;
}

kernel void control_loop_return(device const int *in [[buffer(0)]], device int *out [[buffer(1)]],
                                uint gid [[thread_position_in_grid]])
{
    const int a = in[gid];
    int s = 0;
    for (int j = 0; j < 32; ++j) {
        const int v = in[(gid * 7 + uint(j)) & kMask];
        if (v == -20 + (a & 3)) {
            out[2 * gid] = j;
            return;
        }
        s += v * j;
    }
    out[2 * gid] = s;
    out[2 * gid + 1] = 2;
}

kernel void control_loop_continue(device const int *in [[buffer(0)]], device int *out [[buffer(1)]],
                                  uint gid [[thread_position_in_grid]])
{
    int s = 0;
    for (int j = 0; j < 16; ++j) {
        const int v = in[(gid + uint(j) * 3) & kMask];
        if (v < 0) {
            if ((v & 1) != 0) {
                continue;
            }
            s -= v;
            continue;
        }
        s += v * 2;
    }
    out[2 * gid] = s;
}

kernel void control_nested_return(device const int *in [[buffer(0)]], device int *out [[buffer(1)]],
                                  uint gid [[thread_position_in_grid]])
{
    int s = 0;
    for (int i = 0; i < 8; ++i) {
        for (int j = 0; j < 8; ++j) {
            const int v = in[(gid + uint(i * 8 + j)) & kMask];
            if (v == 19) {
                out[2 * gid] = i * 8 + j;
                out[2 * gid + 1] = s;
                return;
            }
            s += v;
        }
        s ^= i;
    }
    out[2 * gid] = -1;
    out[2 * gid + 1] = s;
}
