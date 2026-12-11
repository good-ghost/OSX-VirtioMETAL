/* 원자 연산 시험 커널의 CPU 기준값 (WI-27.002). atomic.metal의 커널 6개를 같은 계산으로 C에 옮긴 것이다(결과는 실행 순서와
 * 관계없다). converter/tools/kernel-run.cpp(리눅스 RADV)와 tests/metal/mtlcompute.m(VM 번들)이 함께 쓴다. atomic.metal을
 * 바꾸면 이 파일도 같이 바꾼다. 입력은 call_reference.h의 callInput(-20..20), 출력 2 × kAtomicCount 워드(0으로 시작). */
#ifndef VV_ATOMIC_REFERENCE_H
#define VV_ATOMIC_REFERENCE_H

#include <stdint.h>
#include <string.h>

enum { kAtomicCount = 256, kAtomicThreadgroup = 64 };

static int32_t atomicMin32(int32_t a, int32_t b) { return a < b ? a : b; }
static int32_t atomicMax32(int32_t a, int32_t b) { return a > b ? a : b; }

static void atomicAddSub(const int32_t *in, int32_t *out)
{
    for (uint32_t gid = 0; gid < kAtomicCount; ++gid) {
        out[(uint32_t)in[gid] & 15u] += 1;
        out[16 + (gid & 15u)] += in[gid];
        out[32 + (gid & 7u)] -= in[gid] * 2;
        out[40 + (gid & 3u)] += 1;
        out[44] += 1;
    }
}

static void atomicMinMax(const int32_t *in, int32_t *out)
{
    uint32_t *bits = (uint32_t *)out;
    for (uint32_t gid = 0; gid < kAtomicCount; ++gid) {
        out[gid & 7u] = atomicMin32(out[gid & 7u], in[gid]);
        out[8 + (gid & 7u)] = atomicMax32(out[8 + (gid & 7u)], in[gid]);
        const uint32_t u = (uint32_t)in[gid];
        bits[16 + (gid & 7u)] = bits[16 + (gid & 7u)] > u ? bits[16 + (gid & 7u)] : u;
        const uint32_t m = u | 0x80000000u;
        bits[24 + (gid & 7u)] = bits[24 + (gid & 7u)] < m ? bits[24 + (gid & 7u)] : m;
        bits[32 + (gid & 3u)] |= 1u << (gid & 31u);
        bits[36 + (gid & 3u)] ^= u * 2654435761u;
        bits[40 + (gid & 3u)] &= ~(1u << (gid & 31u));
    }
}

static void atomicExchangeCas(const int32_t *in, int32_t *out)
{
    for (uint32_t gid = 0; gid < kAtomicCount; ++gid) {
        out[gid] = in[gid] * 3;
        /* 교환이 돌려준 이전 값 0, 실패한 비교 교환(1 × 10), 기대값이 현재 값 in으로 바뀜(in - in = 0) */
        out[256 + gid] = 0 * 100 + 10 + 0;
    }
}

static void atomicCounter(const int32_t *in, int32_t *out)
{
    for (uint32_t gid = 0; gid < kAtomicCount; ++gid) {
        out[0] += in[gid] > 0 ? 2 : 1;
        out[1 + gid] = in[gid] * 5;
        if (257 + gid < 2 * kAtomicCount) {
            out[257 + gid] = in[gid] * 5 + 1;
        }
    }
}

static void atomicThreadgroup(const int32_t *in, int32_t *out)
{
    for (uint32_t i = 0; i < kAtomicCount; ++i) {
        out[i] = 1;
    }
    for (uint32_t group = 0; group < kAtomicCount / kAtomicThreadgroup; ++group) {
        int32_t sum = 0;
        for (uint32_t lid = 0; lid < kAtomicThreadgroup; ++lid) {
            sum += in[group * kAtomicThreadgroup + lid];
        }
        out[256 + group] = kAtomicThreadgroup;
        out[260 + group] = sum;
    }
}

static void atomicFloatAdd(const int32_t *in, int32_t *out)
{
    float values[21] = {0};
    for (uint32_t gid = 0; gid < kAtomicCount; ++gid) {
        values[gid & 7u] += (float)in[gid] * 0.5f;
        values[8 + (gid & 7u)] -= (float)in[gid];
        values[16 + (gid & 3u)] += 1.0f;
        values[20] += 1.0f;
    }
    memcpy(out, values, sizeof values);
}

#endif
