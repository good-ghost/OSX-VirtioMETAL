/* SIMD 그룹·quad 시험 커널의 CPU 기준값 (WI-27.003). simd.metal의 커널 9개를 같은 계산으로 C에 옮긴 것이다.
 * SIMD 폭 32, threadgroup 64라 SIMD 그룹은 gid 32개씩이고 레인은 gid & 31, quad는 gid 4개씩이다.
 * converter/tools/kernel-run.cpp(리눅스 RADV)와 tests/metal/mtlcompute.m(VM 번들)이 함께 쓴다(둘 다 subgroup 크기 32로 실행).
 * simd.metal을 바꾸면 이 파일도 같이 바꾼다. 입력은 call_reference.h의 callInput(-20..20), 출력 2 × kSimdCount 워드. */
#ifndef VV_SIMD_REFERENCE_H
#define VV_SIMD_REFERENCE_H

#include <stdint.h>

enum { kSimdCount = 256, kSimdWidth = 32, kSimdThreadgroup = 64 };

static uint32_t simdBase(uint32_t gid) { return gid & ~(uint32_t)(kSimdWidth - 1); }
static uint32_t simdLane(uint32_t gid) { return gid & (uint32_t)(kSimdWidth - 1); }
static uint32_t quadBase(uint32_t gid) { return gid & ~3u; }

static void simdBuiltin(const int32_t *in, int32_t *out)
{
    (void)in;
    for (uint32_t gid = 0; gid < kSimdCount; ++gid) {
        const uint32_t lid = gid % kSimdThreadgroup;
        out[gid] = (int32_t)(simdLane(gid) | ((lid / kSimdWidth) << 8) | ((uint32_t)kSimdWidth << 16) |
                             ((uint32_t)(kSimdThreadgroup / kSimdWidth) << 24));
        out[256 + gid] = (int32_t)((gid & 3u) | ((lid >> 2) << 8) | ((uint32_t)(kSimdThreadgroup / 4) << 16));
    }
}

static void simdReduce(const int32_t *in, int32_t *out)
{
    for (uint32_t gid = 0; gid < kSimdCount; ++gid) {
        int32_t sum = 0, max = in[simdBase(gid)], min = in[simdBase(gid)];
        for (uint32_t k = 0; k < kSimdWidth; ++k) {
            const int32_t v = in[simdBase(gid) + k];
            sum += v;
            max = v > max ? v : max;
            min = v < min ? v : min;
        }
        out[gid] = sum * 4;
        out[256 + gid] = max * 64 + min;
    }
}

static void simdBits(const int32_t *in, int32_t *out)
{
    for (uint32_t gid = 0; gid < kSimdCount; ++gid) {
        uint32_t all = 0xFFFFFFFFu, any = 0, x = 0, product = 1;
        for (uint32_t k = 0; k < kSimdWidth; ++k) {
            const uint32_t u = (uint32_t)in[simdBase(gid) + k] * 2654435761u;
            all &= u;
            any |= u;
            x ^= u;
            product *= (uint32_t)(in[simdBase(gid) + k] & 3) + 1u;
        }
        out[gid] = (int32_t)(all ^ any);
        out[256 + gid] = (int32_t)(x + product);
    }
}

static void simdScan(const int32_t *in, int32_t *out)
{
    for (uint32_t gid = 0; gid < kSimdCount; ++gid) {
        int32_t inclusive = 0;
        float exclusive = 0.0f;
        for (uint32_t k = 0; k <= simdLane(gid); ++k) {
            inclusive += in[simdBase(gid) + k];
            if (k < simdLane(gid)) {
                exclusive += (float)in[simdBase(gid) + k];
            }
        }
        out[gid] = inclusive;
        out[256 + gid] = (int32_t)exclusive;
    }
}

static void simdMove(const int32_t *in, int32_t *out)
{
    for (uint32_t gid = 0; gid < kSimdCount; ++gid) {
        const uint32_t base = simdBase(gid), lane = simdLane(gid);
        const int32_t shuffled = in[base + ((lane * 7 + 3) & 31u)];
        const int32_t flipped = in[base + (lane ^ 5u)];
        const int32_t down = lane + 3 < kSimdWidth ? in[gid + 3] : in[gid];
        const int32_t up = lane >= 5 ? in[gid - 5] : in[gid];
        out[gid] = shuffled * 100 + flipped;
        out[256 + gid] = down * 100 + up;
    }
}

static void simdBroadcastFill(const int32_t *in, int32_t *out)
{
    for (uint32_t gid = 0; gid < kSimdCount; ++gid) {
        const uint32_t base = simdBase(gid), lane = simdLane(gid);
        out[gid] = in[base + 9] * 100 + in[base];
        /* fill_down(v, 2v, 4): 폭 32 안에서 아래로 4, 넘치면 2v의 (j - 32)번 레인 */
        const uint32_t j = lane + 4;
        const float down = j < kSimdWidth ? (float)in[base + j] : 2.0f * (float)in[base + j - kSimdWidth];
        /* fill_up(v, 3v, 6, 8): 8레인 묶음 안에서 위로 6, 모자라면 3v의 (local + 8 - 6)번 레인 */
        const uint32_t local = lane % 8u, segment = lane - local;
        const float up = local >= 6 ? (float)in[base + segment + local - 6] : 3.0f * (float)in[base + segment + local + 8 - 6];
        out[256 + gid] = (int32_t)down * 100 + (int32_t)up;
    }
}

static void simdVote(const int32_t *in, int32_t *out)
{
    for (uint32_t gid = 0; gid < kSimdCount; ++gid) {
        const uint32_t base = simdBase(gid);
        int any18 = 0, all = 1, any99 = 0;
        uint32_t ballot = 0;
        for (uint32_t k = 0; k < kSimdWidth; ++k) {
            const int32_t v = in[base + k];
            any18 |= v > 18;
            all &= v > -21;
            any99 |= v > 99;
            ballot |= (uint32_t)(v > 0) << k;
        }
        out[gid] = (any18 ? 1 : 0) + (all ? 2 : 0) + (simdLane(gid) == 0 ? 4 : 0) + (any99 ? 8 : 0);
        out[256 + gid] = (int32_t)ballot;
    }
}

static void simdQuad(const int32_t *in, int32_t *out)
{
    for (uint32_t gid = 0; gid < kSimdCount; ++gid) {
        const uint32_t q = quadBase(gid);
        int32_t sum = 0, max = in[q];
        for (uint32_t k = 0; k < 4; ++k) {
            sum += in[q + k];
            max = in[q + k] > max ? in[q + k] : max;
        }
        const int32_t down = (gid & 3u) < 3 ? in[gid + 1] : in[gid];
        out[gid] = sum * 100 + max;
        out[256 + gid] = in[gid ^ 2u] * 10000 + (down + 50) * 100 + (in[q + 2] + 50);
    }
}

static void simdBarrier(const int32_t *in, int32_t *out)
{
    for (uint32_t gid = 0; gid < kSimdCount; ++gid) {
        const uint32_t q = quadBase(gid);
        int any = 0, all = 1;
        for (uint32_t k = 0; k < 4; ++k) {
            any |= in[q + k] > 15;
            all &= in[q + k] > -15;
        }
        out[gid] = in[gid ^ 1u] * 3;
        out[256 + gid] = (any ? 1 : 0) + (all ? 2 : 0);
    }
}

#endif
