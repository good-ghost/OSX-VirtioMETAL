/* 지역 변수 시험 버퍼 커널의 CPU 기준값 (WI-17.002). local.metal의 커널 3개를 같은 계산으로 C에 옮긴 것이다.
 * converter/tools/kernel-run.cpp(리눅스 RADV)와 tests/metal/mtlcompute.m(VM 번들)이 함께 쓴다. local.metal을 바꾸면 이 파일도
 * 같이 바꾼다. 입력 -20..20(call_reference.h의 callInput), 출력 2 × kLocalCount. */
#ifndef VV_LOCAL_REFERENCE_H
#define VV_LOCAL_REFERENCE_H

#include <stdint.h>

enum { kLocalCount = 256, kLocalMask = 255, kLocalThreadgroup = 64 };

static void localBump(int32_t *x, int32_t v)
{
    *x += v;
    if (*x > 10) {
        *x -= 7;
    }
}

static void localReference(const int32_t *in, int32_t *out)
{
    for (uint32_t gid = 0; gid < kLocalCount; ++gid) {
        int32_t x = in[gid];
        localBump(&x, in[(gid + 1) & kLocalMask]);
        localBump(&x, 3);
        out[2 * gid] = x;
        int32_t y = 0;
        for (uint32_t i = 0; i < 4; ++i) {
            localBump(&y, in[(gid + i) & kLocalMask]);
        }
        out[2 * gid + 1] = y;
    }
}

static void localArray(const int32_t *in, int32_t *out)
{
    for (uint32_t gid = 0; gid < kLocalCount; ++gid) {
        int32_t values[16];
        for (uint32_t i = 0; i < 16; ++i) {
            values[i] = in[(gid + i) & kLocalMask] * (int32_t)i;
        }
        const uint32_t k = (uint32_t)in[gid] & 15u;
        values[k] += 100;
        int32_t s = 0;
        for (uint32_t i = 0; i < 16; ++i) {
            s += values[(i * 7 + k) & 15u];
        }
        out[2 * gid] = values[k];
        out[2 * gid + 1] = s;
    }
}

static void localStruct(const int32_t *in, int32_t *out)
{
    for (uint32_t gid = 0; gid < kLocalCount; ++gid) {
        const int32_t v = in[gid];
        const int32_t c[3] = {v, v + 1, v + 2};
        const uint32_t k = (uint32_t)in[(gid + 1) & kLocalMask] % 3u;
        out[2 * gid] = v * 2 + c[k];
        out[2 * gid + 1] = (int32_t)((float)v * 0.5f * 4.0f);
    }
}

#endif
