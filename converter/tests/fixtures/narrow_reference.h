/* 8·16비트 쓰기 시험 커널의 CPU 기준값 (WI-27.008). narrow.metal의 커널 5개를 같은 계산으로 C에 옮긴 것이다.
 * converter/tools/kernel-run.cpp(리눅스 RADV)와 tests/metal/mtlcompute.m(VM 번들)이 함께 쓴다. narrow.metal을 바꾸면
 * 이 파일도 같이 바꾼다. 입력은 call_reference.h의 callInput(-20..20), 출력 2 × kNarrowCount 워드(0으로 시작). */
#ifndef VV_NARROW_REFERENCE_H
#define VV_NARROW_REFERENCE_H

#include <stdint.h>
#include <string.h>

enum { kNarrowCount = 256, kNarrowThreadgroup = 64 };

/* IEEE 754 binary16(round-to-nearest-even). 입력이 작은 정수와 그 절반이라 정확히 나타난다. */
static uint16_t narrowHalfBits(float value)
{
    uint32_t bits;
    memcpy(&bits, &value, sizeof bits);
    const uint32_t sign = (bits >> 16) & 0x8000u;
    const int32_t exponent = (int32_t)((bits >> 23) & 0xFFu) - 127 + 15;
    const uint32_t mantissa = bits & 0x7FFFFFu;
    if ((bits & 0x7FFFFFFFu) == 0) {
        return (uint16_t)sign;
    }
    return (uint16_t)(sign | ((uint32_t)exponent << 10) | (mantissa >> 13));
}

static void narrowBytes(const int32_t *in, int32_t *out)
{
    uint8_t *b = (uint8_t *)out;
    for (uint32_t gid = 0; gid < kNarrowCount; ++gid) {
        b[gid] = (uint8_t)(in[gid] + 100);
        b[256 + gid * 3] = (uint8_t)gid;
        b[1025 + gid] = (uint8_t)(255 - gid);
    }
}

static void narrowShorts(const int32_t *in, int32_t *out)
{
    uint16_t *h = (uint16_t *)out;
    for (uint32_t gid = 0; gid < kNarrowCount; ++gid) {
        h[gid] = (uint16_t)(in[gid] * 7 + 300);
        h[256 + gid] = narrowHalfBits((float)in[gid] * 0.5f);
        h[512 + gid * 2] = (uint16_t)(gid * 257);
    }
}

static void narrowVectors(const int32_t *in, int32_t *out)
{
    uint8_t *b = (uint8_t *)out;
    uint16_t *h = (uint16_t *)out;
    for (uint32_t gid = 0; gid < kNarrowCount; ++gid) {
        b[gid * 4 + 0] = (uint8_t)gid;
        b[gid * 4 + 1] = (uint8_t)(in[gid] + 50);
        b[gid * 4 + 2] = (uint8_t)(gid ^ 0x5au);
        b[gid * 4 + 3] = 7;
        h[512 + gid * 2] = narrowHalfBits((float)in[gid]);
        h[513 + gid * 2] = narrowHalfBits(-(float)(gid & 63u));
    }
}

static void narrowLocal(const int32_t *in, int32_t *out)
{
    uint8_t *b = (uint8_t *)out;
    for (uint32_t gid = 0; gid < kNarrowCount; ++gid) {
        uint8_t values[8];
        for (uint32_t i = 0; i < 8; ++i) {
            values[i] = (uint8_t)(i * 11);
        }
        values[(uint32_t)in[gid] & 7u] = (uint8_t)gid;
        memcpy(b + gid * 8, values, 8);
    }
}

static void narrowThreadgroup(const int32_t *in, int32_t *out)
{
    uint8_t *b = (uint8_t *)out;
    for (uint32_t gid = 0; gid < kNarrowCount; ++gid) {
        const uint32_t lid = gid % kNarrowThreadgroup, base = gid - lid;
        b[gid] = (uint8_t)(in[base + (lid ^ 1u)] + 30);
        const uint16_t wide = (uint16_t)((base + (lid ^ 2u)) * 3u);
        b[256 + gid * 2] = (uint8_t)(wide & 0xFFu);
        b[257 + gid * 2] = (uint8_t)(wide >> 8);
    }
}

#endif
