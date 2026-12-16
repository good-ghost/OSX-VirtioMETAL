// ASTC LDR 2D 블록 해독기 (WI-32.005, REQ-139, METAL-DESIGN §10.8, MA-169).
//
// 장치(호스트 GPU)에 ASTC가 없어(MA-165) 번들이 텍스처를 올릴 때 블록을 풀어 RGBA8(sRGB 형식은 RGBA8 sRGB)로 저장한다.
// 근거는 Khronos 공개 사양(OpenGL ES 3.2 부록 C / KHR_texture_compression_astc_hdr, "ASTC Compressed Texture Image
// Formats")의 해독 절차이고 다른 구현의 코드는 보지 않았다. LDR 프로파일만 다룬다: HDR 끝점 모드·HDR void-extent·3D 블록은
// 사양의 LDR 처리대로 오류 색(불투명 마젠타)이 된다.
//
// C·C++ 어디서나 쓰도록 헤더 하나에 static 함수로 둔다(번들의 Objective-C와 단위 시험 tests/AstcTests.cpp가 함께 쓴다).
#ifndef VV_ASTC_DECODE_H
#define VV_ASTC_DECODE_H

#include <stdint.h>
#include <string.h>

enum {
    VV_ASTC_BLOCK_BYTES = 16,
    VV_ASTC_MAX_TEXELS = 144,  // 12×12
    VV_ASTC_MAX_WEIGHTS = 64,  // 사양: 가중치가 64개를 넘으면 잘못된 블록
    VV_ASTC_MAX_COLOR_VALUES = 18,
};

// 정수 수열 부호화(ISE)의 범위 하나: 값 수(levels)와 trit·quint·비트 수(사양 표 C.2.13).
typedef struct {
    uint16_t levels;
    uint8_t trits, quints, bits;
} VVAstcRange;

static const VVAstcRange kVVAstcRanges[] = {
    {2, 0, 0, 1},   {3, 1, 0, 0},   {4, 0, 0, 2},   {5, 0, 1, 0},   {6, 1, 0, 1},   {8, 0, 0, 3},   {10, 0, 1, 1},
    {12, 1, 0, 2},  {16, 0, 0, 4},  {20, 0, 1, 2},  {24, 1, 0, 3},  {32, 0, 0, 5},  {40, 0, 1, 3},  {48, 1, 0, 4},
    {64, 0, 0, 6},  {80, 0, 1, 4},  {96, 1, 0, 5},  {128, 0, 0, 7}, {160, 0, 1, 5}, {192, 1, 0, 6}, {256, 0, 0, 8},
};
enum { VV_ASTC_RANGE_COUNT = (int)(sizeof kVVAstcRanges / sizeof kVVAstcRanges[0]) };

// 블록의 start 비트부터 count 비트(작은 쪽이 먼저). 범위 밖 비트는 0.
static inline uint32_t vv_astc_bits(const uint8_t *data, int start, int count)
{
    uint32_t value = 0;
    for (int i = 0; i < count; i++) {
        const int bit = start + i;
        if (bit >= 0 && bit < 128 && ((data[bit >> 3] >> (bit & 7)) & 1) != 0) {
            value |= 1u << i;
        }
    }
    return value;
}

// count개 값을 이 범위로 부호화할 때 드는 비트 수(사양 C.2.22의 식).
static inline int vv_astc_ise_bits(int count, const VVAstcRange *r)
{
    return (count * 8 * r->trits + 4) / 5 + (count * 7 * r->quints + 2) / 3 + count * r->bits;
}

// trit 묶음 8비트 → trit 5개 (사양 C.2.12의 의사코드).
static inline void vv_astc_decode_trits(uint32_t T, uint8_t t[5])
{
#define VV_B(x, i) (((x) >> (i)) & 1u)
    uint32_t C;
    if (((T >> 2) & 7u) == 7u) {
        C = (((T >> 5) & 7u) << 2) | (T & 3u);
        t[4] = 2;
        t[3] = 2;
    } else {
        C = T & 0x1Fu;
        if (((T >> 5) & 3u) == 3u) {
            t[4] = 2;
            t[3] = (uint8_t)VV_B(T, 7);
        } else {
            t[4] = (uint8_t)VV_B(T, 7);
            t[3] = (uint8_t)((T >> 5) & 3u);
        }
    }
    if ((C & 3u) == 3u) {
        t[2] = 2;
        t[1] = (uint8_t)VV_B(C, 4);
        t[0] = (uint8_t)((VV_B(C, 3) << 1) | (VV_B(C, 2) & ~VV_B(C, 3) & 1u));
    } else if (((C >> 2) & 3u) == 3u) {
        t[2] = 2;
        t[1] = 2;
        t[0] = (uint8_t)(C & 3u);
    } else {
        t[2] = (uint8_t)VV_B(C, 4);
        t[1] = (uint8_t)((C >> 2) & 3u);
        t[0] = (uint8_t)((VV_B(C, 1) << 1) | (VV_B(C, 0) & ~VV_B(C, 1) & 1u));
    }
}

// quint 묶음 7비트 → quint 3개 (사양 C.2.12의 의사코드).
static inline void vv_astc_decode_quints(uint32_t Q, uint8_t q[3])
{
    if (((Q >> 1) & 3u) == 3u && ((Q >> 5) & 3u) == 0u) {
        q[2] = (uint8_t)((VV_B(Q, 0) << 2) | ((VV_B(Q, 4) & ~VV_B(Q, 0) & 1u) << 1) | (VV_B(Q, 3) & ~VV_B(Q, 0) & 1u));
        q[1] = 4;
        q[0] = 4;
        return;
    }
    uint32_t C;
    if (((Q >> 1) & 3u) == 3u) {
        q[2] = 4;
        C = (((Q >> 3) & 3u) << 3) | ((~(Q >> 5) & 3u) << 1) | (Q & 1u);
    } else {
        q[2] = (uint8_t)((Q >> 5) & 3u);
        C = Q & 0x1Fu;
    }
    if ((C & 7u) == 5u) {
        q[1] = 4;
        q[0] = (uint8_t)((C >> 3) & 3u);
    } else {
        q[1] = (uint8_t)((C >> 3) & 3u);
        q[0] = (uint8_t)(C & 7u);
    }
#undef VV_B
}

// ISE 수열을 읽는다. 결과는 (높은 자리 trit·quint, 낮은 n비트)를 합친 0..levels-1 값과, 역양자화에 쓰는 두 부분.
static inline void vv_astc_decode_ise(const uint8_t *data, int start, int count, const VVAstcRange *r, uint8_t *value,
                                      uint8_t *high, uint8_t *low)
{
    const int n = r->bits;
    int bit = start;
    for (int i = 0; i < count;) {
        if (r->trits != 0) {
            // m0 T1:0 m1 T3:2 m2 T4 m3 T6:5 m4 T7 (그림 C.5)
            static const int kTritBits[5] = {2, 2, 1, 2, 1};
            uint32_t m[5], T = 0;
            int tshift = 0;
            for (int j = 0; j < 5; j++) {
                m[j] = vv_astc_bits(data, bit, n);
                bit += n;
                T |= vv_astc_bits(data, bit, kTritBits[j]) << tshift;
                bit += kTritBits[j];
                tshift += kTritBits[j];
            }
            uint8_t t[5];
            vv_astc_decode_trits(T, t);
            for (int j = 0; j < 5 && i < count; j++, i++) {
                high[i] = t[j];
                low[i] = (uint8_t)m[j];
                value[i] = (uint8_t)((t[j] << n) | m[j]);
            }
        } else if (r->quints != 0) {
            // m0 Q2:0 m1 Q4:3 m2 Q6:5 (그림 C.6)
            static const int kQuintBits[3] = {3, 2, 2};
            uint32_t m[3], Q = 0;
            int qshift = 0;
            for (int j = 0; j < 3; j++) {
                m[j] = vv_astc_bits(data, bit, n);
                bit += n;
                Q |= vv_astc_bits(data, bit, kQuintBits[j]) << qshift;
                bit += kQuintBits[j];
                qshift += kQuintBits[j];
            }
            uint8_t q[3];
            vv_astc_decode_quints(Q, q);
            for (int j = 0; j < 3 && i < count; j++, i++) {
                high[i] = q[j];
                low[i] = (uint8_t)m[j];
                value[i] = (uint8_t)((q[j] << n) | m[j]);
            }
        } else {
            const uint32_t m = vv_astc_bits(data, bit, n);
            bit += n;
            high[i] = 0;
            low[i] = (uint8_t)m;
            value[i] = (uint8_t)m;
            i++;
        }
    }
}

// n비트 값을 to비트로 늘린다(높은 비트부터 되풀이).
static inline uint32_t vv_astc_replicate(uint32_t v, int n, int to)
{
    uint32_t result = 0;
    int shift = to;
    while (shift > 0) {
        shift -= n;
        result |= shift >= 0 ? v << shift : v >> -shift;
    }
    return result & ((1u << to) - 1u);
}

// 비트 문자열 B 하나를 만든다: pattern은 높은 자리부터 쓰고 '0'은 0, 'b'..'f'는 낮은 비트 값의 해당 자리.
static inline uint32_t vv_astc_pattern(const char *pattern, uint32_t lowBits)
{
    uint32_t result = 0;
    for (const char *p = pattern; *p != '\0'; p++) {
        result <<= 1;
        if (*p >= 'b' && *p <= 'f') {
            result |= (lowBits >> (*p - 'a')) & 1u;
        }
    }
    return result;
}

// 색 끝점 역양자화 → 0..255 (사양 C.2.13, 표 C.2.16).
static inline uint8_t vv_astc_unquantize_color(const VVAstcRange *r, uint8_t high, uint8_t low)
{
    if (r->trits == 0 && r->quints == 0) {
        return (uint8_t)vv_astc_replicate(low, r->bits, 8);
    }
    static const struct {
        uint16_t levels;
        uint8_t c;
        const char *b;
    } kTable[] = {
        {6, 204, "000000000"},   {10, 113, "000000000"},  {12, 93, "b000b0bb0"},  {20, 54, "b0000bb00"},
        {24, 44, "cb000cbcb"},   {40, 26, "cb0000cbc"},   {48, 22, "dcb000dcb"},  {80, 13, "dcb0000dc"},
        {96, 11, "edcb000ed"},   {160, 6, "edcb0000e"},   {192, 5, "fedcb000f"},
    };
    for (size_t i = 0; i < sizeof kTable / sizeof kTable[0]; i++) {
        if (kTable[i].levels == r->levels) {
            const uint32_t A = (low & 1u) != 0 ? 0x1FFu : 0u;
            uint32_t T = (uint32_t)high * kTable[i].c + vv_astc_pattern(kTable[i].b, low);
            T ^= A;
            T = (A & 0x80u) | (T >> 2);
            return (uint8_t)T;
        }
    }
    return 0;  // 색 범위는 0..5보다 작을 수 없다(해독 전 검사)
}

// 가중치 역양자화 → 0..64 (사양 C.2.17, 표 C.2.25·C.2.26).
static inline uint8_t vv_astc_unquantize_weight(const VVAstcRange *r, uint8_t high, uint8_t low)
{
    uint32_t T;
    if (r->trits == 0 && r->quints == 0) {
        T = vv_astc_replicate(low, r->bits, 6);
    } else if (r->bits == 0) {
        static const uint8_t kTrit[3] = {0, 32, 63}, kQuint[5] = {0, 16, 32, 47, 63};
        T = r->trits != 0 ? kTrit[high] : kQuint[high];
    } else {
        static const struct {
            uint16_t levels;
            uint8_t c;
            const char *b;
        } kTable[] = {{6, 50, "0000000"}, {10, 28, "0000000"}, {12, 23, "b000b0b"}, {20, 13, "b0000b0"}, {24, 11, "cb000cb"}};
        T = 0;
        for (size_t i = 0; i < sizeof kTable / sizeof kTable[0]; i++) {
            if (kTable[i].levels == r->levels) {
                const uint32_t A = (low & 1u) != 0 ? 0x7Fu : 0u;
                T = (uint32_t)high * kTable[i].c + vv_astc_pattern(kTable[i].b, low);
                T ^= A;
                T = (A & 0x20u) | (T >> 2);
            }
        }
    }
    return (uint8_t)(T > 32 ? T + 1 : T);
}

// 분할 해시(사양 C.2.21).
static inline uint32_t vv_astc_hash52(uint32_t p)
{
    p ^= p >> 15;
    p -= p << 17;
    p += p << 7;
    p += p << 4;
    p ^= p >> 5;
    p += p << 16;
    p ^= p >> 7;
    p ^= p >> 3;
    p ^= p << 6;
    p ^= p >> 17;
    return p;
}

static inline int vv_astc_select_partition(int seed, int x, int y, int z, int partitions, int smallBlock)
{
    if (smallBlock) {
        x <<= 1;
        y <<= 1;
        z <<= 1;
    }
    seed += (partitions - 1) * 1024;
    const uint32_t rnum = vv_astc_hash52((uint32_t)seed);
    uint8_t s[13];
    s[1] = rnum & 0xF;
    s[2] = (rnum >> 4) & 0xF;
    s[3] = (rnum >> 8) & 0xF;
    s[4] = (rnum >> 12) & 0xF;
    s[5] = (rnum >> 16) & 0xF;
    s[6] = (rnum >> 20) & 0xF;
    s[7] = (rnum >> 24) & 0xF;
    s[8] = (rnum >> 28) & 0xF;
    s[9] = (rnum >> 18) & 0xF;
    s[10] = (rnum >> 22) & 0xF;
    s[11] = (rnum >> 26) & 0xF;
    s[12] = ((rnum >> 30) | (rnum << 2)) & 0xF;
    for (int i = 1; i <= 12; i++) {
        s[i] = (uint8_t)(s[i] * s[i]);
    }
    int sh1, sh2;
    if ((seed & 1) != 0) {
        sh1 = (seed & 2) != 0 ? 4 : 5;
        sh2 = partitions == 3 ? 6 : 5;
    } else {
        sh1 = partitions == 3 ? 6 : 5;
        sh2 = (seed & 2) != 0 ? 4 : 5;
    }
    const int sh3 = (seed & 0x10) != 0 ? sh1 : sh2;
    s[1] >>= sh1;
    s[2] >>= sh2;
    s[3] >>= sh1;
    s[4] >>= sh2;
    s[5] >>= sh1;
    s[6] >>= sh2;
    s[7] >>= sh1;
    s[8] >>= sh2;
    s[9] >>= sh3;
    s[10] >>= sh3;
    s[11] >>= sh3;
    s[12] >>= sh3;
    int a = (int)(s[1] * x + s[2] * y + s[11] * z + (rnum >> 14));
    int b = (int)(s[3] * x + s[4] * y + s[12] * z + (rnum >> 10));
    int c = (int)(s[5] * x + s[6] * y + s[9] * z + (rnum >> 6));
    int d = (int)(s[7] * x + s[8] * y + s[10] * z + (rnum >> 2));
    a &= 0x3F;
    b &= 0x3F;
    c &= 0x3F;
    d &= 0x3F;
    if (partitions < 4) {
        d = 0;
    }
    if (partitions < 3) {
        c = 0;
    }
    if (a >= b && a >= c && a >= d) {
        return 0;
    }
    if (b >= c && b >= d) {
        return 1;
    }
    return c >= d ? 2 : 3;
}

static inline void vv_astc_fill_error(unsigned texels, uint8_t *out)
{
    for (unsigned i = 0; i < texels; i++) {
        out[i * 4 + 0] = 0xFF;
        out[i * 4 + 1] = 0x00;
        out[i * 4 + 2] = 0xFF;
        out[i * 4 + 3] = 0xFF;
    }
}

// 16비트 결과 → 8비트 저장값. sRGB 색 성분은 사양대로 위 8비트를 sRGB 변환에 넘기고(저장 형식이 sRGB),
// 그 밖에는 가장 가까운 8비트 정규화 값으로 고른다.
static inline uint8_t vv_astc_to8(uint32_t c16, int srgbComponent)
{
    return (uint8_t)(srgbComponent ? c16 >> 8 : (c16 * 255u + 32767u) / 65535u);
}

static inline int vv_astc_clamp255(int v)
{
    return v < 0 ? 0 : v > 255 ? 255 : v;
}

static inline void vv_astc_bit_transfer_signed(int *a, int *b)
{
    *b >>= 1;
    *b |= *a & 0x80;
    *a >>= 1;
    *a &= 0x3F;
    if ((*a & 0x20) != 0) {
        *a -= 0x40;
    }
}

// 끝점 두 개(RGBA 0..255). LDR 모드가 아니면 0을 돌려준다(그 분할의 텍셀은 오류 색).
static inline int vv_astc_endpoints(int cem, const int *v, int e0[4], int e1[4])
{
#define VV_SET(e, r, g, b, a) (e[0] = (r), e[1] = (g), e[2] = (b), e[3] = (a))
#define VV_BLUE(e, r, g, b, a) VV_SET(e, ((r) + (b)) >> 1, ((g) + (b)) >> 1, (b), (a))
    int w[8];
    memcpy(w, v, sizeof w);
    switch (cem) {
    case 0:
        VV_SET(e0, w[0], w[0], w[0], 0xFF);
        VV_SET(e1, w[1], w[1], w[1], 0xFF);
        return 1;
    case 1: {
        const int l0 = (w[0] >> 2) | (w[1] & 0xC0);
        int l1 = l0 + (w[1] & 0x3F);
        if (l1 > 0xFF) {
            l1 = 0xFF;
        }
        VV_SET(e0, l0, l0, l0, 0xFF);
        VV_SET(e1, l1, l1, l1, 0xFF);
        return 1;
    }
    case 4:
        VV_SET(e0, w[0], w[0], w[0], w[2]);
        VV_SET(e1, w[1], w[1], w[1], w[3]);
        return 1;
    case 5:
        vv_astc_bit_transfer_signed(&w[1], &w[0]);
        vv_astc_bit_transfer_signed(&w[3], &w[2]);
        VV_SET(e0, w[0], w[0], w[0], w[2]);
        VV_SET(e1, w[0] + w[1], w[0] + w[1], w[0] + w[1], w[2] + w[3]);
        break;
    case 6:
        VV_SET(e0, (w[0] * w[3]) >> 8, (w[1] * w[3]) >> 8, (w[2] * w[3]) >> 8, 0xFF);
        VV_SET(e1, w[0], w[1], w[2], 0xFF);
        return 1;
    case 8:
    case 12: {
        const int a0 = cem == 12 ? w[6] : 0xFF, a1 = cem == 12 ? w[7] : 0xFF;
        if (w[1] + w[3] + w[5] >= w[0] + w[2] + w[4]) {
            VV_SET(e0, w[0], w[2], w[4], a0);
            VV_SET(e1, w[1], w[3], w[5], a1);
        } else {
            VV_BLUE(e0, w[1], w[3], w[5], a1);
            VV_BLUE(e1, w[0], w[2], w[4], a0);
        }
        return 1;
    }
    case 9:
    case 13: {
        vv_astc_bit_transfer_signed(&w[1], &w[0]);
        vv_astc_bit_transfer_signed(&w[3], &w[2]);
        vv_astc_bit_transfer_signed(&w[5], &w[4]);
        int a0 = 0xFF, a1 = 0xFF;
        if (cem == 13) {
            vv_astc_bit_transfer_signed(&w[7], &w[6]);
            a0 = w[6];
            a1 = w[6] + w[7];
        }
        if (w[1] + w[3] + w[5] >= 0) {
            VV_SET(e0, w[0], w[2], w[4], a0);
            VV_SET(e1, w[0] + w[1], w[2] + w[3], w[4] + w[5], a1);
        } else {
            VV_BLUE(e0, w[0] + w[1], w[2] + w[3], w[4] + w[5], a1);
            VV_BLUE(e1, w[0], w[2], w[4], a0);
        }
        break;
    }
    case 10:
        VV_SET(e0, (w[0] * w[3]) >> 8, (w[1] * w[3]) >> 8, (w[2] * w[3]) >> 8, w[4]);
        VV_SET(e1, w[0], w[1], w[2], w[5]);
        return 1;
    default:
        return 0;  // HDR 모드(2, 3, 7, 11, 14, 15)
    }
    for (int i = 0; i < 4; i++) {  // base+offset 모드의 clamp_unorm8
        e0[i] = vv_astc_clamp255(e0[i]);
        e1[i] = vv_astc_clamp255(e1[i]);
    }
    return 1;
#undef VV_SET
#undef VV_BLUE
}

// 2D 블록 모드(사양 표 C.2.8): 가중치 격자 크기, 가중치 범위, 두 평면. 잘못된 모드면 0.
static inline int vv_astc_block_mode(uint32_t mode, int *gw, int *gh, const VVAstcRange **range, int *dualPlane)
{
    int R, H = (int)((mode >> 9) & 1u), D = (int)((mode >> 10) & 1u);
    const int A = (int)((mode >> 5) & 3u);
    if ((mode & 3u) != 0) {
        R = (int)(((mode & 3u) << 1) | ((mode >> 4) & 1u));  // R2 R1 = 비트 1:0, R0 = 비트 4
        const int B = (int)((mode >> 7) & 3u);
        switch ((mode >> 2) & 3u) {
        case 0: *gw = B + 4; *gh = A + 2; break;
        case 1: *gw = B + 8; *gh = A + 2; break;
        case 2: *gw = A + 2; *gh = B + 8; break;
        default:
            if (((mode >> 8) & 1u) == 0) {
                *gw = A + 2;
                *gh = (int)((mode >> 7) & 1u) + 6;
            } else {
                *gw = (int)((mode >> 7) & 1u) + 2;
                *gh = A + 2;
            }
            break;
        }
    } else {
        R = (int)(((mode >> 1) & 6u) | ((mode >> 4) & 1u));  // R2 R1 = 비트 3:2, R0 = 비트 4
        if (R < 2) {
            return 0;  // 비트 3:0이 0000: 예약
        }
        switch ((mode >> 7) & 3u) {
        case 0: *gw = 12; *gh = A + 2; break;
        case 1: *gw = A + 2; *gh = 12; break;
        case 2:  // 비트 10:9가 B, D·H는 없다
            *gw = A + 6;
            *gh = (int)((mode >> 9) & 3u) + 6;
            D = 0;
            H = 0;
            break;
        default:
            if (((mode >> 5) & 3u) == 0) {
                *gw = 6;
                *gh = 10;
            } else if (((mode >> 5) & 3u) == 1) {
                *gw = 10;
                *gh = 6;
            } else {
                return 0;  // 예약(1111은 void-extent에서 따로 본다)
            }
            break;
        }
    }
    if (R < 2) {
        return 0;
    }
    static const uint16_t kLevels[2][8] = {{0, 0, 2, 3, 4, 5, 6, 8}, {0, 0, 10, 12, 16, 20, 24, 32}};
    const uint16_t levels = kLevels[H][R];
    *range = 0;
    for (int i = 0; i < VV_ASTC_RANGE_COUNT; i++) {
        if (kVVAstcRanges[i].levels == levels) {
            *range = &kVVAstcRanges[i];
        }
    }
    *dualPlane = D;
    return *range != 0;
}

// void-extent 블록(사양 C.2.23). LDR이면 색을 채우고 1, 잘못됐거나 HDR이면 오류 색을 채우고 0.
static inline int vv_astc_void_extent(const uint8_t *block, unsigned texels, int srgb, uint8_t *out)
{
    if (vv_astc_bits(block, 9, 1) != 0 || vv_astc_bits(block, 10, 2) != 3u) {
        vv_astc_fill_error(texels, out);  // HDR(비트 9) 또는 예약 비트가 1이 아님
        return 0;
    }
    const uint32_t minS = vv_astc_bits(block, 12, 13), maxS = vv_astc_bits(block, 25, 13);
    const uint32_t minT = vv_astc_bits(block, 38, 13), maxT = vv_astc_bits(block, 51, 13);
    const int allOnes = minS == 0x1FFFu && maxS == 0x1FFFu && minT == 0x1FFFu && maxT == 0x1FFFu;
    if (!allOnes && (minS >= maxS || minT >= maxT)) {
        vv_astc_fill_error(texels, out);
        return 0;
    }
    uint8_t rgba[4];
    for (int c = 0; c < 4; c++) {
        rgba[c] = vv_astc_to8(vv_astc_bits(block, 64 + 16 * c, 16), srgb && c < 3);
    }
    for (unsigned i = 0; i < texels; i++) {
        memcpy(out + i * 4, rgba, 4);
    }
    return 1;
}

// 블록 하나(16바이트)를 bw×bh 텍셀 RGBA8(줄 순서)로 푼다. 정상이면 1, 오류 색을 쓴 부분이 있으면 0.
static inline int vv_astc_decode_block(const uint8_t *block, unsigned bw, unsigned bh, int srgb, uint8_t *out)
{
    const unsigned texels = bw * bh;
    if (bw < 4 || bh < 4 || bw > 12 || bh > 12) {
        return 0;
    }
    const uint32_t mode = vv_astc_bits(block, 0, 11);
    if ((mode & 0x1FFu) == 0x1FCu) {
        return vv_astc_void_extent(block, texels, srgb, out);
    }
    int gw, gh, dual;
    const VVAstcRange *weightRange;
    if (!vv_astc_block_mode(mode, &gw, &gh, &weightRange, &dual)) {
        vv_astc_fill_error(texels, out);
        return 0;
    }
    const int partitions = (int)vv_astc_bits(block, 11, 2) + 1;
    const int weightCount = gw * gh * (dual ? 2 : 1);
    const int weightBits = vv_astc_ise_bits(weightCount, weightRange);
    if (weightCount > VV_ASTC_MAX_WEIGHTS || weightBits < 24 || weightBits > 96 || gw > (int)bw || gh > (int)bh ||
        (partitions == 4 && dual)) {
        vv_astc_fill_error(texels, out);
        return 0;
    }
    // 끝점 모드: 분할 하나는 비트 16:13, 여럿은 비트 28:23과 가중치 바로 아래의 추가 비트
    int cems[4] = {0, 0, 0, 0};
    int configBits, extraBits = 0, colorStart;
    int partitionSeed = 0;
    if (partitions == 1) {
        cems[0] = (int)vv_astc_bits(block, 13, 4);
        configBits = 17;
        colorStart = 17;
    } else {
        partitionSeed = (int)vv_astc_bits(block, 13, 10);
        const uint32_t selector = vv_astc_bits(block, 23, 2);
        colorStart = 29;
        if (selector == 0) {
            const int cem = (int)vv_astc_bits(block, 25, 4);
            for (int p = 0; p < partitions; p++) {
                cems[p] = cem;
            }
            configBits = 29;
        } else {
            extraBits = 3 * partitions - 4;
            configBits = 25 + 3 * partitions;
            const uint32_t encoded = vv_astc_bits(block, 25, 4) | (vv_astc_bits(block, 128 - weightBits - extraBits, extraBits) << 4);
            const int baseClass = (int)selector - 1;
            for (int p = 0; p < partitions; p++) {
                const int classBit = (int)((encoded >> p) & 1u);
                const int low = (int)((encoded >> (partitions + 2 * p)) & 3u);
                cems[p] = ((baseClass + classBit) << 2) | low;
            }
        }
    }
    if (dual) {
        configBits += 2;
    }
    int colorValues = 0;
    for (int p = 0; p < partitions; p++) {
        colorValues += 2 * ((cems[p] >> 2) + 1);
    }
    const int remaining = 128 - configBits - weightBits;
    if (colorValues > VV_ASTC_MAX_COLOR_VALUES || remaining < (13 * colorValues + 4) / 5) {
        vv_astc_fill_error(texels, out);
        return 0;
    }
    const VVAstcRange *colorRange = 0;
    for (int i = VV_ASTC_RANGE_COUNT - 1; i >= 0 && colorRange == 0; i--) {
        if (vv_astc_ise_bits(colorValues, &kVVAstcRanges[i]) <= remaining) {
            colorRange = &kVVAstcRanges[i];
        }
    }
    if (colorRange == 0 || colorRange->levels < 6) {
        vv_astc_fill_error(texels, out);
        return 0;
    }
    uint8_t value[VV_ASTC_MAX_WEIGHTS], high[VV_ASTC_MAX_WEIGHTS], low[VV_ASTC_MAX_WEIGHTS];
    vv_astc_decode_ise(block, colorStart, colorValues, colorRange, value, high, low);
    int colors[VV_ASTC_MAX_COLOR_VALUES];
    for (int i = 0; i < colorValues; i++) {
        colors[i] = vv_astc_unquantize_color(colorRange, high[i], low[i]);
    }
    int endpoints[4][2][4];
    int ldr[4];
    for (int p = 0, offset = 0; p < partitions; p++) {
        int v[8] = {0, 0, 0, 0, 0, 0, 0, 0};
        const int n = 2 * ((cems[p] >> 2) + 1);
        memcpy(v, colors + offset, (size_t)n * sizeof(int));
        offset += n;
        ldr[p] = vv_astc_endpoints(cems[p], v, endpoints[p][0], endpoints[p][1]);
    }
    // 가중치: 블록의 맨 위 비트부터 거꾸로 읽는다(흐름의 n번째 비트 = 블록 비트 127-n)
    uint8_t reversed[VV_ASTC_BLOCK_BYTES];
    for (int i = 0; i < VV_ASTC_BLOCK_BYTES; i++) {
        uint8_t b = block[15 - i], r = 0;
        for (int k = 0; k < 8; k++) {
            r = (uint8_t)((r << 1) | ((b >> k) & 1u));
        }
        reversed[i] = r;
    }
    vv_astc_decode_ise(reversed, 0, weightCount, weightRange, value, high, low);
    uint8_t weights[VV_ASTC_MAX_WEIGHTS];
    for (int i = 0; i < weightCount; i++) {
        weights[i] = vv_astc_unquantize_weight(weightRange, high[i], low[i]);
    }
    const int ccs = dual ? (int)vv_astc_bits(block, 128 - weightBits - extraBits - 2, 2) : -1;
    const int Ds = (1024 + (int)bw / 2) / ((int)bw - 1), Dt = (1024 + (int)bh / 2) / ((int)bh - 1);
    const int smallBlock = texels < 31;
    int allOk = 1;
    for (unsigned t = 0; t < bh; t++) {
        for (unsigned s = 0; s < bw; s++) {
            const int part = partitions > 1 ? vv_astc_select_partition(partitionSeed, (int)s, (int)t, 0, partitions, smallBlock) : 0;
            uint8_t *texel = out + (t * bw + s) * 4;
            if (!ldr[part]) {
                texel[0] = 0xFF;
                texel[1] = 0x00;
                texel[2] = 0xFF;
                texel[3] = 0xFF;
                allOk = 0;
                continue;
            }
            // 가중치 격자 → 텍셀 보간(사양 C.2.18)
            const int cs = Ds * (int)s, ct = Dt * (int)t;
            const int gs = (cs * (gw - 1) + 32) >> 6, gt = (ct * (gh - 1) + 32) >> 6;
            const int js = gs >> 4, fs = gs & 0x0F, jt = gt >> 4, ft = gt & 0x0F;
            const int w11 = (fs * ft + 8) >> 4, w10 = ft - w11, w01 = fs - w11, w00 = 16 - fs - ft + w11;
            int planeWeight[2];
            for (int plane = 0; plane < (dual ? 2 : 1); plane++) {
                const int v0 = js + jt * gw;
                const int stride = dual ? 2 : 1;
#define VV_W(i) ((i) < gw * gh ? weights[(i) * stride + plane] : 0)
                const int p00 = VV_W(v0), p01 = js + 1 < gw ? VV_W(v0 + 1) : 0;
                const int p10 = jt + 1 < gh ? VV_W(v0 + gw) : 0;
                const int p11 = js + 1 < gw && jt + 1 < gh ? VV_W(v0 + gw + 1) : 0;
#undef VV_W
                planeWeight[plane] = (p00 * w00 + p01 * w01 + p10 * w10 + p11 * w11 + 8) >> 4;
            }
            for (int c = 0; c < 4; c++) {
                const int w = dual && c == ccs ? planeWeight[1] : planeWeight[0];
                const int srgbComponent = srgb && c < 3;
                const uint32_t c0 = (uint32_t)endpoints[part][0][c], c1 = (uint32_t)endpoints[part][1][c];
                const uint32_t e0 = srgbComponent ? (c0 << 8) | 0x80u : (c0 << 8) | c0;
                const uint32_t e1 = srgbComponent ? (c1 << 8) | 0x80u : (c1 << 8) | c1;
                const uint32_t c16 = (e0 * (uint32_t)(64 - w) + e1 * (uint32_t)w + 32u) / 64u;
                texel[c] = vv_astc_to8(c16, srgbComponent);
            }
        }
    }
    return allOk;
}

#endif  // VV_ASTC_DECODE_H
