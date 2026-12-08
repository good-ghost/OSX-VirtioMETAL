/* 함수 호출 인라인 시험 버퍼 커널의 CPU 기준값 (WI-17.001). call.metal의 call_value·call_pointer를 같은 계산으로 C에 옮긴 것이다.
 * converter/tools/kernel-run.cpp(리눅스 RADV)와 tests/metal/mtlcompute.m(VM 번들)이 함께 쓴다. call.metal을 바꾸면 이 파일도
 * 같이 바꾼다. 입력 -20..20, 출력 2 × kCallCount. */
#ifndef VV_CALL_REFERENCE_H
#define VV_CALL_REFERENCE_H

#include <stdint.h>

enum { kCallCount = 256, kCallMask = 255, kCallThreadgroup = 64 };

static void callInput(int32_t *in, uint32_t seed)
{
    uint64_t state = seed;
    for (int i = 0; i < kCallCount; ++i) {
        state = state * 6364136223846793005ull + 1442695040888963407ull;
        in[i] = (int32_t)((state >> 33) % 41) - 20;
    }
}

static int32_t callPick(int32_t a, int32_t b)
{
    if (a < 0) {
        return -a * b;
    }
    if (b > 10) {
        return a + b;
    }
    return a ^ b;
}

static int32_t callWindowSum(const int32_t *in, uint32_t start, uint32_t count)
{
    int32_t s = 0;
    for (uint32_t i = 0; i < count; ++i) {
        s += in[(start + i) & kCallMask];
    }
    return s;
}

static void callValue(const int32_t *in, int32_t *out)
{
    for (uint32_t gid = 0; gid < kCallCount; ++gid) {
        const int32_t a = in[gid];
        const int32_t b = in[(gid + 1) & kCallMask];
        out[2 * gid] = callPick(a, b);
        out[2 * gid + 1] = callPick(a, b) + callPick(b, a);
    }
}

static void callPointer(const int32_t *in, int32_t *out)
{
    for (uint32_t gid = 0; gid < kCallCount; ++gid) {
        out[2 * gid] = callWindowSum(in, gid, (uint32_t)(in[gid] & 7));
        out[2 * gid + 1] = callWindowSum(in, gid * 3, 4);
    }
}

#endif
