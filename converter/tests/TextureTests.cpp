// 텍스처·샘플러·수학·조각 전용 기능 변환 시험 (WI-15.005, METAL-DESIGN §5.6).
// fixture texture.<함수>.bc(우리 장치의 함수 객체가 준 -bitcodeData, README.md)를 C API로 바꾸고 binding 목록과 상수 샘플러
// 풀이를 본다. 조각은 quad_vertex의 varyings로 이어 texture_<함수>.spv로 남기고, build.sh가 spirv-val로, 리눅스 render-run이
// 그려서 기준 픽셀과 비교한다.
#include "Test.hpp"

#include "vvair2spv/vvair2spv.h"

#include <cmath>
#include <string>
#include <vector>

namespace {

struct Converted {
    vvair2spv_status status = VVAIR2SPV_INTERNAL;
    std::string error;
    std::vector<std::string> varyings;
    std::vector<vvair2spv_binding> bindings;
};

Converted convert(const std::string &function, const std::vector<std::string> *link)
{
    const std::vector<uint8_t> bitcode = vvair2spv::test::readFixture("texture." + function + ".bc");
    std::vector<const char *> names;
    if (link != nullptr) {
        for (const std::string &name : *link) {
            names.push_back(name.c_str());
        }
    }
    const vvair2spv_options options = {link != nullptr ? 1 : 0, names.data(), names.size(), nullptr, 0, 0, 0};
    vvair2spv_result result;
    Converted out;
    out.status = vvair2spv_convert_function(bitcode.data(), bitcode.size(), function.c_str(), &options, &result);
    out.error = result.error != nullptr ? result.error : "";
    for (size_t i = 0; i < result.varying_count; ++i) {
        out.varyings.emplace_back(result.varyings[i]);
    }
    out.bindings.assign(result.bindings, result.bindings + result.binding_count);
    if (out.status == VVAIR2SPV_OK) {
        vvair2spv::test::writeSpirv("texture_" + function, std::vector<uint32_t>(result.words, result.words + result.word_count));
    } else {
        vvair2spv::test::fail(__FILE__, __LINE__, function + ": status " + std::to_string(out.status) + ": " + out.error);
    }
    vvair2spv_result_free(&result);
    return out;
}

bool hasBinding(const Converted &c, uint32_t binding, vvair2spv_binding_kind kind, uint32_t dimension = 0, uint32_t arrayed = 0)
{
    for (const vvair2spv_binding &b : c.bindings) {
        if (b.binding == binding && b.kind == kind && (dimension == 0 || (b.dimension == dimension && b.arrayed == arrayed))) {
            return true;
        }
    }
    return false;
}

const vvair2spv_binding *constantSampler(const Converted &c)
{
    for (const vvair2spv_binding &b : c.bindings) {
        if (b.kind == VVAIR2SPV_BINDING_CONSTANT_SAMPLER) {
            return &b;
        }
    }
    return nullptr;
}

}  // namespace

VV_TEST(texture_fragments_convert_with_bindings)
{
    const Converted vertex = convert("quad_vertex", nullptr);
    const std::vector<std::string> &link = vertex.varyings;
    VV_CHECK_EQ(link.size(), size_t{1});

    const Converted sample = convert("sample_fragment", &link);
    VV_CHECK(hasBinding(sample, 32, VVAIR2SPV_BINDING_SAMPLED_IMAGE, 2, 0));
    VV_CHECK(hasBinding(sample, 160, VVAIR2SPV_BINDING_SAMPLER));

    const Converted constant = convert("constant_sampler_fragment", &link);
    VV_CHECK(hasBinding(constant, 33, VVAIR2SPV_BINDING_SAMPLED_IMAGE));
    VV_CHECK(hasBinding(constant, 176, VVAIR2SPV_BINDING_CONSTANT_SAMPLER));
    if (const vvair2spv_binding *b = constantSampler(constant)) {
        vvair2spv_sampler_desc d;
        VV_CHECK_EQ(vvair2spv_decode_constant_sampler(b->sampler_state, &d), VVAIR2SPV_OK);
        VV_CHECK(d.min_filter == 0 && d.mag_filter == 0 && d.mip_filter == 0);  // nearest, 밉 없음
        VV_CHECK(d.address[0] == 0 && d.address[1] == 0 && d.address[2] == 0);  // clampToEdge
        VV_CHECK(d.normalized_coordinates == 1 && d.compare_enabled == 0 && d.max_anisotropy == 1);
    } else {
        VV_CHECK(false);
    }

    const Converted half = convert("half_fragment", &link);
    if (const vvair2spv_binding *b = constantSampler(half)) {
        vvair2spv_sampler_desc d;
        VV_CHECK_EQ(vvair2spv_decode_constant_sampler(b->sampler_state, &d), VVAIR2SPV_OK);
        VV_CHECK(d.min_filter == 1 && d.mag_filter == 1);                       // linear
        VV_CHECK(d.address[0] == 2 && d.address[1] == 2 && d.address[2] == 2);  // repeat
    } else {
        VV_CHECK(false);
    }

    VV_CHECK(hasBinding(convert("read_fragment", &link), 32, VVAIR2SPV_BINDING_SAMPLED_IMAGE));
    VV_CHECK(hasBinding(convert("array_fragment", &link), 32, VVAIR2SPV_BINDING_SAMPLED_IMAGE, 1, 1));
    for (const char *function : {"math1_fragment", "math2_fragment", "math3_fragment", "derivative_fragment", "discard_fragment_test",
                                 "bool_fragment"}) {
        VV_CHECK(convert(function, &link).bindings.empty());
    }
}

VV_TEST(texture_kernel_uses_storage_images)
{
    const Converted kernel = convert("texture_kernel", nullptr);
    VV_CHECK(hasBinding(kernel, 32, VVAIR2SPV_BINDING_STORAGE_IMAGE, 2, 0));
    VV_CHECK(hasBinding(kernel, 33, VVAIR2SPV_BINDING_STORAGE_IMAGE, 2, 0));
}

// 시험 셰이더 15개(c0~c14)에서 관찰한 상수 샘플러 값(METAL-ANALYSIS MA-62)
VV_TEST(constant_sampler_values_decode)
{
    struct Case {
        uint64_t bits;
        uint32_t minFilter, magFilter, mipFilter, s, t, r;
        int normalized;
        uint32_t anisotropy;
        int compare;
        float lodMin, lodMax;
        uint32_t border;
    };
    const float kMax = 65504.0f;  // half 최댓값(lod_clamp 기본)
    const Case cases[] = {
        {34901797601017929ull, 0, 0, 0, 0, 0, 0, 1, 1, 0, 0, kMax, 0},  // filter::nearest
        {34901797601020489ull, 1, 1, 0, 0, 0, 0, 1, 1, 0, 0, kMax, 0},  // filter::linear
        {34901797601018441ull, 0, 1, 0, 0, 0, 0, 1, 1, 0, 0, kMax, 0},  // mag linear, min nearest
        {34901797601034313ull, 0, 0, 2, 0, 0, 0, 1, 1, 0, 0, kMax, 0},  // mip linear
        {34901797601026121ull, 0, 0, 1, 0, 0, 0, 1, 1, 0, 0, kMax, 0},  // mip nearest
        {34901797601018002ull, 0, 0, 0, 2, 2, 2, 1, 1, 0, 0, kMax, 0},  // repeat
        {34901797601018075ull, 0, 0, 0, 3, 3, 3, 1, 1, 0, 0, kMax, 0},  // mirrored_repeat
        {34901797601017856ull, 0, 0, 0, 4, 4, 4, 1, 1, 0, 0, kMax, 0},  // clamp_to_zero
        {179016985676873728ull, 0, 0, 0, 5, 5, 5, 1, 1, 0, 0, kMax, 2}, // clamp_to_border, opaque_white
        {34901797601017882ull, 0, 0, 0, 2, 3, 4, 1, 1, 0, 0, kMax, 0},  // s repeat, t mirrored, r clamp_to_zero
        {34901797601050697ull, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, kMax, 0},  // coord::pixel
        {34901797608357961ull, 0, 0, 0, 0, 0, 0, 1, 8, 0, 0, kMax, 0},  // max_anisotropy(8)
        {34901797600559177ull, 0, 0, 0, 0, 0, 0, 1, 1, 1, 0, kMax, 0},  // compare_func::less
        {19140556114886729ull, 0, 0, 0, 0, 0, 0, 1, 1, 0, 1, 4, 0},     // lod_clamp(1, 4)
        {106959391638945792ull, 0, 0, 0, 5, 5, 5, 1, 1, 0, 0, kMax, 1}, // clamp_to_border, opaque_black
    };
    for (const Case &c : cases) {
        const uint64_t state[2] = {c.bits, 0};
        vvair2spv_sampler_desc d;
        VV_CHECK_EQ(vvair2spv_decode_constant_sampler(state, &d), VVAIR2SPV_OK);
        VV_CHECK(d.min_filter == c.minFilter && d.mag_filter == c.magFilter && d.mip_filter == c.mipFilter);
        VV_CHECK(d.address[0] == c.s && d.address[1] == c.t && d.address[2] == c.r);
        VV_CHECK(d.normalized_coordinates == c.normalized && d.max_anisotropy == c.anisotropy);
        VV_CHECK(d.compare_enabled == c.compare && (c.compare == 0 || d.compare_function == 1));
        VV_CHECK(std::fabs(d.lod_min_clamp - c.lodMin) < 1e-3f && std::fabs(d.lod_max_clamp - c.lodMax) < 1.0f);
        VV_CHECK_EQ(d.border_color, c.border);
    }
    // 관찰하지 않은 비트(10)·두 번째 워드는 거절
    const uint64_t unknownBit[2] = {34901797601017929ull | (1ull << 10), 0};
    const uint64_t secondWord[2] = {34901797601017929ull, 1};
    vvair2spv_sampler_desc d;
    VV_CHECK_EQ(vvair2spv_decode_constant_sampler(unknownBit, &d), VVAIR2SPV_UNSUPPORTED);
    VV_CHECK_EQ(vvair2spv_decode_constant_sampler(secondWord, &d), VVAIR2SPV_UNSUPPORTED);
}
