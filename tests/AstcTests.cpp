// ASTC LDR 블록 해독기 시험 (WI-32.005, MA-169). 블록은 사양(KHR_texture_compression_astc_hdr 부록 C)의 배치대로
// 비트를 직접 짜서 만들고, 기대값은 사양의 식으로 손으로 계산한 값이다. 독립 인코더가 없어 사양을 같은 방식으로 잘못 읽으면
// 해독기와 기대값이 함께 틀릴 수 있다(MA-169의 한계).
#include "TestMain.hpp"

#include <string.h>

#include "../bundle/src/VVAstcDecode.h"

namespace {

// 블록의 position 비트부터 count 비트에 value를 쓴다(작은 쪽이 먼저).
void put(uint8_t *block, int position, int count, uint32_t value)
{
    for (int i = 0; i < count; ++i) {
        const int bit = position + i;
        if (((value >> i) & 1u) != 0) {
            block[bit >> 3] = static_cast<uint8_t>(block[bit >> 3] | (1u << (bit & 7)));
        } else {
            block[bit >> 3] = static_cast<uint8_t>(block[bit >> 3] & ~(1u << (bit & 7)));
        }
    }
}

// 가중치 흐름의 stream 비트부터 count 비트(흐름의 n번째 비트 = 블록 비트 127-n)
void putWeights(uint8_t *block, int stream, int count, uint32_t value)
{
    for (int i = 0; i < count; ++i) {
        put(block, 127 - (stream + i), 1, (value >> i) & 1u);
    }
}

// 0..2 trit 다섯 개를 담는 8비트 묶음을 찾는다(해독 표가 모든 조합을 덮는다)
uint32_t encodeTrits(const uint8_t t[5])
{
    for (uint32_t T = 0; T < 256; ++T) {
        uint8_t got[5];
        vv_astc_decode_trits(T, got);
        if (memcmp(got, t, 5) == 0) {
            return T;
        }
    }
    return 0;
}

bool isMagenta(const uint8_t *texels, unsigned count)
{
    for (unsigned i = 0; i < count; ++i) {
        const uint8_t *p = texels + i * 4;
        if (p[0] != 0xFF || p[1] != 0 || p[2] != 0xFF || p[3] != 0xFF) {
            return false;
        }
    }
    return true;
}

// 4×4 가중치 격자, 2비트 가중치(블록 모드 0x042: R=4, 0..3). 가중치는 24비트 이상이어야 하므로 1비트×16은 쓸 수 없다
const uint32_t kMode4x4Bits2 = 0x042;
// 4×4 격자, 1비트 가중치(0x041). 두 평면이면 32비트라 쓸 수 있다
const uint32_t kMode4x4Bit = 0x041;

} // namespace

VV_TEST(astc_voidExtentLdrColor)
{
    uint8_t block[16] = {0};
    put(block, 0, 9, 0x1FC);
    put(block, 9, 1, 0);      // LDR
    put(block, 10, 2, 3);     // 예약 비트
    for (int i = 0; i < 4; ++i) {
        put(block, 12 + 13 * i, 13, 0x1FFF);  // 좌표 네 개를 모두 1(범위 없음)
    }
    put(block, 64, 16, 0xFFFF);
    put(block, 80, 16, 0x8080);
    put(block, 96, 16, 0x0000);
    put(block, 112, 16, 0xFFFF);
    uint8_t out[6 * 6 * 4];
    VV_EXPECT(vv_astc_decode_block(block, 6, 6, 0, out) == 1);
    VV_EXPECT(out[0] == 255 && out[1] == 128 && out[2] == 0 && out[3] == 255);
    VV_EXPECT(memcmp(out, out + (6 * 6 - 1) * 4, 4) == 0);
    VV_EXPECT(vv_astc_decode_block(block, 6, 6, 1, out) == 1);
    VV_EXPECT(out[1] == 0x80);  // sRGB: 위 8비트
}

VV_TEST(astc_hdrVoidExtentAndReservedModeAreErrorColor)
{
    uint8_t block[16] = {0};
    put(block, 0, 9, 0x1FC);
    put(block, 9, 1, 1);  // HDR
    put(block, 10, 2, 3);
    uint8_t out[4 * 4 * 4];
    VV_EXPECT(vv_astc_decode_block(block, 4, 4, 0, out) == 0 && isMagenta(out, 16));
    uint8_t reserved[16] = {0};  // 블록 모드 0: 비트 3:0이 0000인 예약 모드
    VV_EXPECT(vv_astc_decode_block(reserved, 4, 4, 0, out) == 0 && isMagenta(out, 16));
}

VV_TEST(astc_rgbDirectWithBitWeights)
{
    uint8_t block[16] = {0};
    put(block, 0, 11, kMode4x4Bits2);
    put(block, 11, 2, 0);  // 분할 하나
    put(block, 13, 4, 8);  // LDR RGB direct
    const uint8_t colors[6] = {0, 255, 0, 255, 0, 255};  // 남은 79비트에 8비트 값 6개(48비트)가 맞는다
    for (int i = 0; i < 6; ++i) {
        put(block, 17 + 8 * i, 8, colors[i]);
    }
    for (int i = 0; i < 16; ++i) {
        putWeights(block, 2 * i, 2, (((i % 4) + (i / 4)) & 1) != 0 ? 3u : 0u);  // 3 → 63 → 64
    }
    uint8_t out[4 * 4 * 4];
    VV_EXPECT(vv_astc_decode_block(block, 4, 4, 0, out) == 1);
    bool same = true;
    for (int i = 0; i < 16; ++i) {
        const uint8_t want = (((i % 4) + (i / 4)) & 1) != 0 ? 255 : 0;
        same = same && out[i * 4] == want && out[i * 4 + 1] == want && out[i * 4 + 2] == want && out[i * 4 + 3] == 255;
    }
    VV_EXPECT(same);
    // 격자보다 큰 블록(8×8): 가중치가 모두 같으면 보간해도 끝점 그대로다
    uint8_t ones[16];
    memcpy(ones, block, sizeof ones);
    putWeights(ones, 0, 32, 0xFFFFFFFFu);
    uint8_t big[8 * 8 * 4];
    VV_EXPECT(vv_astc_decode_block(ones, 8, 8, 0, big) == 1);
    bool white = true;
    for (int i = 0; i < 64; ++i) {
        white = white && big[i * 4] == 255 && big[i * 4 + 1] == 255 && big[i * 4 + 2] == 255;
    }
    VV_EXPECT(white);
}

VV_TEST(astc_tritWeightsGiveHalfway)
{
    uint8_t block[16] = {0};
    put(block, 0, 11, 0x051);  // 4×4 격자, 가중치 범위 0..2(trit 하나)
    put(block, 13, 4, 0);      // LDR Luminance direct
    put(block, 17, 8, 0);
    put(block, 25, 8, 255);
    uint8_t trits[16];
    for (int i = 0; i < 16; ++i) {
        trits[i] = static_cast<uint8_t>(i % 3);
    }
    for (int group = 0; group < 4; ++group) {  // 16개 = 묶음 4개(마지막은 일부)
        uint8_t t[5] = {0, 0, 0, 0, 0};
        for (int j = 0; j < 5 && group * 5 + j < 16; ++j) {
            t[j] = trits[group * 5 + j];
        }
        putWeights(block, group * 8, 8, encodeTrits(t));
    }
    uint8_t out[4 * 4 * 4];
    VV_EXPECT(vv_astc_decode_block(block, 4, 4, 0, out) == 1);
    // 가중치 0, 32, 64 → 0, (65535*32+32)/64=32768 → 128, 255
    const uint8_t want[3] = {0, 128, 255};
    bool same = true;
    for (int i = 0; i < 16; ++i) {
        same = same && out[i * 4] == want[i % 3] && out[i * 4 + 3] == 255;
    }
    VV_EXPECT(same);
}

VV_TEST(astc_twoPartitionsUseTheirOwnEndpoints)
{
    uint8_t block[16] = {0};
    put(block, 0, 11, kMode4x4Bits2);
    put(block, 11, 2, 1);     // 분할 둘
    put(block, 13, 10, 37);   // 분할 번호
    put(block, 23, 2, 0);     // 모든 분할이 같은 끝점 모드
    put(block, 25, 4, 0);     // LDR Luminance direct
    const uint8_t colors[4] = {40, 41, 220, 221};
    for (int i = 0; i < 4; ++i) {
        put(block, 29 + 8 * i, 8, colors[i]);
    }
    uint8_t out[4 * 4 * 4];  // 가중치는 모두 0: 텍셀 = 그 분할의 첫 끝점
    VV_EXPECT(vv_astc_decode_block(block, 4, 4, 0, out) == 1);
    bool same = true, sawBoth[2] = {false, false};
    for (int t = 0; t < 4; ++t) {
        for (int s = 0; s < 4; ++s) {
            const int part = vv_astc_select_partition(37, s, t, 0, 2, 1);
            sawBoth[part] = true;
            same = same && out[(t * 4 + s) * 4] == (part == 0 ? 40 : 220);
        }
    }
    VV_EXPECT(same);
    VV_EXPECT(sawBoth[0] && sawBoth[1]);
}

VV_TEST(astc_dualPlaneDrivesOneComponent)
{
    uint8_t block[16] = {0};
    put(block, 0, 11, kMode4x4Bit | (1u << 10));  // 두 평면
    put(block, 13, 4, 12);                        // LDR RGBA direct
    const uint8_t colors[8] = {10, 11, 20, 21, 30, 31, 40, 250};
    for (int i = 0; i < 8; ++i) {
        put(block, 17 + 8 * i, 8, colors[i]);
    }
    for (int i = 0; i < 16; ++i) {
        putWeights(block, 2 * i, 1, 0);      // 평면 0: 0
        putWeights(block, 2 * i + 1, 1, 1);  // 평면 1: 64
    }
    put(block, 128 - 32 - 2, 2, 3);  // CCS 3: 알파가 평면 1을 쓴다
    uint8_t out[4 * 4 * 4];
    VV_EXPECT(vv_astc_decode_block(block, 4, 4, 0, out) == 1);
    VV_EXPECT(out[0] == 10 && out[1] == 20 && out[2] == 30 && out[3] == 250);
    VV_EXPECT(memcmp(out, out + 15 * 4, 4) == 0);
}

VV_TEST(astc_rangeHelpersMatchSpecTables)
{
    // 색 역양자화: trit·quint 범위는 부호 순서가 값 순서와 다르다(낮은 비트 a가 값을 가운데 기준으로 뒤집는다).
    // 범위 0..5: (t, a) = (0,0) 0, (0,1) 255, (2,0) 408>>2 = 102, (2,1) ((408^511)>>2)|128 = 153
    VV_EXPECT(vv_astc_unquantize_color(&kVVAstcRanges[4], 0, 0) == 0);
    VV_EXPECT(vv_astc_unquantize_color(&kVVAstcRanges[4], 0, 1) == 255);
    VV_EXPECT(vv_astc_unquantize_color(&kVVAstcRanges[4], 2, 0) == 102);
    VV_EXPECT(vv_astc_unquantize_color(&kVVAstcRanges[4], 2, 1) == 153);
    VV_EXPECT(vv_astc_unquantize_color(&kVVAstcRanges[20], 0, 0x5A) == 0x5A);
    // 가중치: 0..4 표(0, 16, 32, 47, 63 → 47→47, 63→64)
    VV_EXPECT(vv_astc_unquantize_weight(&kVVAstcRanges[3], 3, 0) == 48);
    VV_EXPECT(vv_astc_unquantize_weight(&kVVAstcRanges[3], 4, 0) == 64);
    // ISE 비트 수: trit 묶음 5개 = 8 + 5n
    VV_EXPECT(vv_astc_ise_bits(5, &kVVAstcRanges[4]) == 8 + 5);
    VV_EXPECT(vv_astc_ise_bits(3, &kVVAstcRanges[3]) == 7);
}
