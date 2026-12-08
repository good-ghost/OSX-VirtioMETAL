/* 작은 빈틈 시험 버퍼 커널의 CPU 기준값 (WI-16.003). gap.metal의 gap_integer_math·gap_bool_convert·gap_thread_index(_short)를
 * 같은 계산으로 C에 옮긴 것이다. converter/tools/kernel-run.cpp(리눅스 RADV)와 tests/metal/mtlcompute.m(VM 번들)이 함께 쓴다.
 * gap.metal을 바꾸면 이 파일도 같이 바꾼다. threadgroup은 1차원 64개다. */
#ifndef VV_GAP_REFERENCE_H
#define VV_GAP_REFERENCE_H

#include <stdint.h>

enum { kGapCount = 256, kGapMask = 255, kGapThreadgroup = 64 };

/* 정수 입력 -40..40과 실수 입력(0, -0, NaN, 무한대, 작은 수, 보통 수가 섞임). */
static void gapInput(int32_t *ints, float *floats, uint32_t seed)
{
    static const float kSpecial[] = {0.0f, -0.0f, 1.0f, -2.5f, 1e-30f, 0.25f};
    uint64_t state = seed;
    for (int i = 0; i < kGapCount; ++i) {
        state = state * 6364136223846793005ull + 1442695040888963407ull;
        const uint32_t r = (uint32_t)(state >> 33);
        ints[i] = (int32_t)(r % 81) - 40;
        if (i % 17 == 5) {
            floats[i] = __builtin_nanf("");
        } else if (i % 19 == 7) {
            floats[i] = __builtin_inff();
        } else {
            floats[i] = kSpecial[r % 6];
        }
    }
}

static int32_t gapMin(int32_t a, int32_t b) { return a < b ? a : b; }
static uint32_t gapUMax(uint32_t a, uint32_t b) { return a > b ? a : b; }
static int32_t gapClamp(int32_t v, int32_t lo, int32_t hi) { return v < lo ? lo : (v > hi ? hi : v); }
static uint32_t gapUClamp(uint32_t v, uint32_t lo, uint32_t hi) { return v < lo ? lo : (v > hi ? hi : v); }

/* out: 4 × kGapCount */
static void gapIntegerMath(const int32_t *in, int32_t *out)
{
    for (uint32_t gid = 0; gid < kGapCount; ++gid) {
        const int32_t a = in[gid];
        const int32_t b = in[(gid + 1) & kGapMask];
        out[4 * gid + 0] = gapMin(a, b);
        out[4 * gid + 1] = (int32_t)gapUMax((uint32_t)a, (uint32_t)b);
        out[4 * gid + 2] = gapClamp(a, -5, 7);
        out[4 * gid + 3] = (a < 0 ? -a : a) + (int32_t)gapUClamp((uint32_t)b, 3u, 9u);
    }
}

/* 수 → bool은 0이 아니면 참(NaN도 참). out: kGapCount */
static void gapBoolConvert(const float *f, const int32_t *in, int32_t *out)
{
    for (uint32_t gid = 0; gid < kGapCount; ++gid) {
        const float x = f[gid];
        const float y = f[(gid + 1) & kGapMask];
        out[gid] = (x != 0.0f ? 1 : 0) + (x != 0.0f ? 2 : 0) + (y != 0.0f ? 4 : 0) + (in[gid] != 0 ? 8 : 0);
    }
}

/* gap_thread_index·gap_thread_index_short. out: kGapCount */
static void gapThreadIndex(uint32_t *out)
{
    for (uint32_t gid = 0; gid < kGapCount; ++gid) {
        out[gid] = (gid % kGapThreadgroup) * 1000u + gid;
    }
}

/* gap_pack_grid: in은 32비트 값, unpacked는 4 × kGapCount(실수), packed는 kGapCount. 묶기는 바이트마다 ±1을 허용해 비교한다
 * (반올림 방식, 확인하지 않은 GPU 차이). */
static void gapPackInput(uint32_t *in, uint32_t seed)
{
    uint64_t state = seed;
    for (int i = 0; i < kGapCount; ++i) {
        state = state * 6364136223846793005ull + 1442695040888963407ull;
        in[i] = (uint32_t)(state >> 32);
    }
}

static int32_t gapRound(float v) { return (int32_t)(v < 0.0f ? v - 0.5f : v + 0.5f); }

static void gapPackGrid(const uint32_t *in, uint32_t groups, float *unpacked, uint32_t *packed)
{
    for (uint32_t gid = 0; gid < kGapCount; ++gid) {
        uint32_t word = 0;
        for (int c = 0; c < 4; ++c) {
            const float v = (float)((in[gid] >> (8 * c)) & 0xFFu) / 255.0f;
            unpacked[4 * gid + (uint32_t)c] = v + (float)groups;
            float s = v * 2.0f - 1.0f;
            s = s < -1.0f ? -1.0f : (s > 1.0f ? 1.0f : s);
            word |= ((uint32_t)gapRound(s * 127.0f) & 0xFFu) << (8 * c);
        }
        packed[gid] = word;
    }
}

#endif
