// pointer.metal의 CPU 기준값 (WI-29.010b). kernel-run(리눅스)과 tests/metal/mtlreach.m(VM)이 함께 쓴다. C 표준 헤더만 쓴다.
#pragma once

#include <math.h>
#include <stdint.h>
#include <string.h>

enum { kPointerInputs = 256, kPointerThreads = 64, kPointerWords = 4 };

// 커널이 in[i + 작은 수]까지 읽으므로 입력은 256개로 충분하다(스레드 64개, 최대 in + 180 + 63).
static inline void pointerInput(uint32_t in[kPointerInputs], uint32_t seed)
{
    uint32_t state = seed;
    for (uint32_t i = 0; i < kPointerInputs; ++i) {
        state = state * 1664525u + 1013904223u;
        in[i] = state >> (i % 4 == 0 ? 24 : 7);  // 작은 수와 큰 수를 섞는다
    }
}

static inline void pointerWalk(const uint32_t *in, uint32_t i, uint32_t out[4])
{
    uint32_t p = (in[i] & 1) ? i : 2 * i, last = UINT32_MAX, sum = 0, steps = 0;
    while (p < kPointerInputs && steps < 20) {
        sum += in[p] * (steps + 1);
        if ((in[p] & 7) == 3) {
            last = p;
        }
        p += 1 + (in[p] & 3);
        ++steps;
    }
    out[0] = sum;
    out[1] = steps;
    out[2] = last != UINT32_MAX ? in[last] : 0xFFFFFFFFu;
    out[3] = last == UINT32_MAX;
}

static inline uint32_t pointerReadView(const uint32_t *in, uint32_t view, uint32_t at)
{
    const uint32_t p = view * 60 + at;
    return p < kPointerInputs - view ? in[p] * (view + 1) : 7;
}

static inline void pointerStruct(const uint32_t *in, uint32_t i, uint32_t out[4])
{
    out[0] = pointerReadView(in, in[i] & 3, i);
    out[1] = pointerReadView(in, i & 3, 10 * i);
    const uint32_t copy = (in[i] >> 3) & 3;
    out[2] = in[copy * 60 + i % 16] + copy + 1;
    uint32_t local[8];
    for (uint32_t k = 0; k < 8; ++k) {
        local[k] = in[i + k];
    }
    uint32_t *a = local + (i & 3), *b = local + 4 + (i & 1);
    *((in[i + 1] & 1) ? a : b) += 100;
    out[3] = *a * 3 + *b;
}

static inline void pointerConstantTable(const uint32_t *in, uint32_t i, uint32_t out[4])
{
    static const uint32_t keys[4] = {3, 70000, 0, 0xFFFFFFFFu};
    static const float weights[4] = {0.5f, -1.25f, 2.0f, 0.0f};
    static const uint32_t small[4][3] = {{1, 2, 3}, {4, 5, 255}, {7, 0, 9}, {10, 11, 12}};
    static const float pairs[4][2] = {{1.0f, -2.0f}, {0.25f, 8.0f}, {-16.0f, 0.0f}, {3.0f, 0.125f}};
    static const uint32_t shorts[5] = {1, 20, 300, 4000, 50000};
    const uint32_t e = in[i] & 3;
    out[0] = keys[e] + small[e][in[i + 1] % 3] + shorts[i % 5];
    const float sum = weights[e] + pairs[e][i & 1];
    memcpy(&out[1], &sum, sizeof sum);
    uint32_t bins[12] = {0}, total = 0;
    for (uint32_t k = 0; k < 32; ++k) {
        bins[in[i + k] % 12] += k;
        ++total;
    }
    const uint32_t next = (i + 1) % 12;
    out[2] = bins[i % 12] + (bins[next] << 8) + (total << 20);
    out[3] = 5;
}

static inline uint32_t pointerClz(uint32_t x, uint32_t bits)
{
    uint32_t n = 0;
    while (n < bits && ((x >> (bits - 1 - n)) & 1) == 0) {
        ++n;
    }
    return n;
}

static inline uint32_t pointerCtz(uint32_t x, uint32_t bits)
{
    uint32_t n = 0;
    while (n < bits && ((x >> n) & 1) == 0) {
        ++n;
    }
    return n;
}

static inline uint32_t pointerReverse(uint32_t x, uint32_t bits)
{
    uint32_t r = 0;
    for (uint32_t k = 0; k < bits; ++k) {
        r |= ((x >> k) & 1) << (bits - 1 - k);
    }
    return r;
}

static inline uint32_t pointerPopcount(uint32_t x)
{
    uint32_t n = 0;
    for (; x != 0; x &= x - 1) {
        ++n;
    }
    return n;
}

static inline void pointerIntegerBits(const uint32_t *in, uint32_t i, uint32_t out[4])
{
    const uint32_t x = i % 5 == 0 ? 0 : in[i], y = in[i + 1], xs = x & 0xFFFFu, xc = x & 0xFFu;
    const uint32_t low = x < y ? x : y, high = x > y ? x : y;
    const uint32_t lowSigned = (int32_t)x < (int32_t)y ? x : y;
    out[0] = pointerClz(x, 32) + (pointerCtz(x, 32) << 6) + (pointerPopcount(x) << 12) + (pointerClz(xs, 16) << 18) + (pointerCtz(xs, 16) << 23);
    out[1] = pointerReverse(x, 32) ^ (pointerReverse(xs, 16) << 3) ^ (pointerPopcount(xc) << 28);
    out[2] = (uint32_t)(((uint64_t)x * y) >> 32) ^ (uint32_t)(((int64_t)(int32_t)x * (int32_t)y) >> 32) ^ (high - low);
    out[3] = low ^ (high << 1) ^ (lowSigned << 2) ^ pointerClz(xc, 8);
}

static inline void pointerLoopEscape(const uint32_t *in, uint32_t i, uint32_t out[4])
{
    uint32_t at = i, trail = 0, turns = 0, inner = 0;
    for (;;) {
        if (in[at] & 4) {
            trail = trail * 5 + 1;
            if (++turns > 6) {
                break;
            }
        }
        if (in[at] & 8) {
            trail += in[at] & 0xFF;
        } else {
            for (uint32_t k = 0; k < (in[at] & 3); ++k) {
                if (in[at + k] & 16) {
                    if (inner > 30) {
                        break;
                    }
                    inner += 2;
                }
                inner += 1;
            }
            trail ^= inner;
        }
        at = (at + 1 + (in[at] & 1)) % 200;
        if (at == i) {
            ++turns;
        }
        turns += (at & 31) == 0;
    }
    out[0] = trail;
    out[1] = at;
    out[2] = turns;
    out[3] = inner;
}

static inline void pointerFloatFunctions(const uint32_t *in, uint32_t i, float out[4])
{
    const double pi = 3.14159265358979323846;
    const double x = (float)(in[i] % 2000) / 1000.0f - 1.0f, p = (float)(in[i + 1] % 5000) / 1000.0f + 0.1f;
    out[0] = (float)(sin(3 * x) + 2 * cos(3 * x) + sin(pi * x) + cos(pi * x));
    out[1] = (float)(tanh(x) + sinh(x) + cosh(x) + atan(x));
    out[2] = (float)(asin(x) + acos(x * 0.5) + asinh(x) + atanh(x * 0.5));
    out[3] = (float)(log10(p) + pow(10, x) + fmod(p * 3, 1.7f) + fmod(-p, 0.9f));
}

static inline void pointerChoice(const uint32_t *in, uint32_t i, uint32_t out[4])
{
    static const uint32_t weights[9] = {1, 3, 5, 7, 11, 13, 17, 19, 23};
    uint32_t local[9];  // few[3], many[6]
    out[0] = in[i] ^ 0x55u;
    for (uint32_t k = 0; k < 9; ++k) {
        local[k] = k < 3 ? in[i + k] & 0xFFF : in[i + 2 * (k - 3)] & 0xFFFF;
    }
    local[(in[i] & 4) ? i % 3 : 3 + i % 6] += 1000;
    out[1] = (in[i] & 2) ? in[i] : out[0];
    const uint32_t *walker = 0;
    out[2] = 0;
    for (uint32_t k = 0; k < 6; ++k) {
        if (walker) {
            out[2] = out[2] * 3 + *walker;
        }
        const uint32_t turn = (in[i + k] >> 2) % 3;
        walker = turn == 0 ? 0 : turn == 1 ? in + i + k : out;
    }
    out[3] = 0;
    for (uint32_t k = 0; k < 9; ++k) {
        out[3] += weights[k] * local[k];
    }
}

typedef void (*PointerKernel)(const uint32_t *in, uint32_t i, uint32_t out[4]);

static const struct {
    const char *name;
    PointerKernel expected;
} kPointerKernels[] = {
    {"pointer_walk", pointerWalk},           {"pointer_struct", pointerStruct}, {"constant_table", pointerConstantTable},
    {"integer_bits", pointerIntegerBits},    {"loop_escape", pointerLoopEscape},   {"pointer_choice", pointerChoice},
};

// float_functions의 허용 오차. Vulkan은 asin·acos·atan·sinh 등에 4096 ULP까지 허용한다(정밀도 표). fmod는 나눗셈 오차로 몫이 한 칸
// 어긋나면 나누는 수만큼 달라질 수 있어, 몫이 정수에 가까운 값은 비교하지 않는다.
static const float kPointerFloatTolerance = 4e-3f;

static inline int pointerFloatComparable(const uint32_t *in, uint32_t i)
{
    const double p = (float)(in[i + 1] % 5000) / 1000.0f + 0.1f;
    const double a = p * 3 / 1.7f, b = p / 0.9f;
    return fabs(a - nearbyint(a)) > 1e-3 && fabs(b - nearbyint(b)) > 1e-3;
}

// linked_kernel의 기준값
static inline uint32_t linkedHelper(uint32_t x, uint32_t rounds)
{
    for (uint32_t k = 0; k < rounds; ++k) {
        x = (x & 1) ? x * 3 + 1 : x / 2;
    }
    return x;
}

static inline uint32_t linkedExpected(uint32_t input, uint32_t scale, uint32_t i)
{
    return linkedHelper(linkedHelper(input, i % 7) ^ (i << 8), 3) * scale;
}
