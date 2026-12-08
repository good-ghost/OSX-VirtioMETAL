/* 구조화 제어 흐름 시험 커널의 CPU 기준값 (WI-16.002). control.metal의 커널을 같은 계산으로 C에 옮긴 것이다.
 * converter/tools/kernel-run.cpp(리눅스 RADV)와 tests/metal/mtlcompute.m(VM 번들)이 함께 쓴다. control.metal을 바꾸면
 * 이 파일도 같이 바꾼다. 부호 있는 정수 연산은 넘치지 않는 범위(입력 -20..20)에서만 쓴다. */
#ifndef VV_CONTROL_REFERENCE_H
#define VV_CONTROL_REFERENCE_H

#include <stdint.h>

enum { kControlInputCount = 256, kControlOutputCount = 2 * kControlInputCount, kControlMask = 255, kControlKernelCount = 8 };

static const char *const kControlKernelNames[kControlKernelCount] = {
    "control_short_circuit", "control_early_return", "control_switch",        "control_switch_fallthrough",
    "control_loop_break",    "control_loop_return",  "control_loop_continue", "control_nested_return",
};

/* 입력: -20..20의 재현할 수 있는 값(선형 합동 생성기). 19와 -20..-17이 여러 번 나오게 범위를 좁게 둔다. */
static void controlInput(int32_t *in, uint32_t seed)
{
    uint64_t state = seed;
    for (int i = 0; i < kControlInputCount; ++i) {
        state = state * 6364136223846793005ull + 1442695040888963407ull;
        in[i] = (int32_t)((state >> 33) % 41) - 20;
    }
}

static void controlShortCircuit(const int32_t *in, int32_t *out, uint32_t gid)
{
    const int32_t a = in[gid];
    int32_t r = a * 3;
    if (a > 5 || in[(gid + 1) & kControlMask] == 3) {
        out[2 * gid + 1] = a;
        r = r + 7;
    }
    out[2 * gid] = r;
}

static void controlEarlyReturn(const int32_t *in, int32_t *out, uint32_t gid)
{
    const int32_t a = in[gid];
    if (a < 0) {
        out[2 * gid] = -1;
        return;
    }
    int32_t s = 0;
    for (int32_t j = 0; j < (a & 7); ++j) {
        s += in[(gid + (uint32_t)j) & kControlMask];
    }
    out[2 * gid] = s;
    out[2 * gid + 1] = 1;
}

static void controlSwitch(const int32_t *in, int32_t *out, uint32_t gid)
{
    const int32_t a = in[gid];
    int32_t r;
    switch (a & 15) {
    case 0: r = in[(gid + 1) & kControlMask] * 2; break;
    case 3: r = in[(gid + 2) & kControlMask] - 5; break;
    case 7:
        r = a ^ 0x55;
        out[2 * gid + 1] = 9;
        break;
    case 12: r = in[(gid + 3) & kControlMask] + a; break;
    default: r = a + 100; break;
    }
    out[2 * gid] = r;
}

static void controlSwitchFallthrough(const int32_t *in, int32_t *out, uint32_t gid)
{
    const int32_t a = in[gid];
    int32_t r = 0;
    switch (a & 7) {
    case 1: r += in[(gid + 3) & kControlMask]; /* fallthrough */
    case 2:
        r += 10;
        out[2 * gid + 1] = r;
        break;
    case 5: r = in[(gid + 5) & kControlMask]; /* fallthrough */
    case 6: r *= 3; break;
    default: r = -7; break;
    }
    out[2 * gid] = r;
}

static void controlLoopBreak(const int32_t *in, int32_t *out, uint32_t gid)
{
    int32_t s = 0;
    int32_t j = 0;
    for (; j < 64; ++j) {
        const int32_t v = in[(gid + (uint32_t)j) & kControlMask];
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

static void controlLoopReturn(const int32_t *in, int32_t *out, uint32_t gid)
{
    const int32_t a = in[gid];
    int32_t s = 0;
    for (int32_t j = 0; j < 32; ++j) {
        const int32_t v = in[(gid * 7 + (uint32_t)j) & kControlMask];
        if (v == -20 + (a & 3)) {
            out[2 * gid] = j;
            return;
        }
        s += v * j;
    }
    out[2 * gid] = s;
    out[2 * gid + 1] = 2;
}

static void controlLoopContinue(const int32_t *in, int32_t *out, uint32_t gid)
{
    int32_t s = 0;
    for (int32_t j = 0; j < 16; ++j) {
        const int32_t v = in[(gid + (uint32_t)j * 3) & kControlMask];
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

static void controlNestedReturn(const int32_t *in, int32_t *out, uint32_t gid)
{
    int32_t s = 0;
    for (int32_t i = 0; i < 8; ++i) {
        for (int32_t j = 0; j < 8; ++j) {
            const int32_t v = in[(gid + (uint32_t)(i * 8 + j)) & kControlMask];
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

/* 커널 번호(kControlKernelNames 순서)의 기준값을 out(kControlOutputCount개, 0으로 채워 둠)에 쓴다. */
static void controlReference(int kernel, const int32_t *in, int32_t *out)
{
    typedef void (*Body)(const int32_t *, int32_t *, uint32_t);
    static const Body bodies[kControlKernelCount] = {
        controlShortCircuit, controlEarlyReturn, controlSwitch,       controlSwitchFallthrough,
        controlLoopBreak,    controlLoopReturn,  controlLoopContinue, controlNestedReturn,
    };
    for (uint32_t gid = 0; gid < kControlInputCount; ++gid) {
        bodies[kernel](in, out, gid);
    }
}

#endif
