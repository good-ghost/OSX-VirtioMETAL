// 앱이 쓰는 기능의 변환 시험 (P30, REQ-136, METAL-DESIGN §5.11).
// fixture appfeature.<함수>.bc(우리 장치의 함수 객체가 준 -bitcodeData, README.md)를 C API로 바꾸고 feature_<함수>.spv로 남긴다.
// build.sh가 spirv-val로 검사하고, 값은 VM의 tests/metal/mtlfeature.m이 CPU 기준값과 비교한다.
#include "Test.hpp"

#include "vvair2spv/vvair2spv.h"

#include <string>
#include <vector>

namespace {

struct Converted {
    bool ok = false;
    std::vector<std::string> varyings;
    std::vector<vvair2spv_binding> bindings;
    bool heap = false;       // uses_resource_heap
    bool addresses = false;  // uses_buffer_addresses
};

// link가 있으면 조각 입력을 그 varying 목록으로 잇는다(정점·조각 함수).
Converted convert(const std::string &function, const std::vector<std::string> *link)
{
    const std::vector<uint8_t> bitcode = vvair2spv::test::readFixture((function.rfind("args_", 0) == 0 ? "argbuffer." : "appfeature.") + function + ".bc");
    std::vector<const char *> names;
    if (link != nullptr) {
        for (const std::string &name : *link) {
            names.push_back(name.c_str());
        }
    }
    const vvair2spv_options options = {link != nullptr ? 1 : 0, names.data(), names.size(), nullptr, 0, 0, 0};
    const std::string entry = "feature_" + function;
    vvair2spv_result result;
    Converted out;
    const vvair2spv_status status = vvair2spv_convert_function(bitcode.data(), bitcode.size(), entry.c_str(), &options, &result);
    if (status == VVAIR2SPV_OK) {
        out.ok = true;
        out.heap = result.uses_resource_heap != 0;
        out.addresses = result.uses_buffer_addresses != 0;
        for (size_t i = 0; i < result.varying_count; ++i) {
            out.varyings.emplace_back(result.varyings[i]);
        }
        out.bindings.assign(result.bindings, result.bindings + result.binding_count);
        vvair2spv::test::writeSpirv(entry, std::vector<uint32_t>(result.words, result.words + result.word_count));
    } else {
        vvair2spv::test::fail(__FILE__, __LINE__, entry + ": status " + std::to_string(status) + ": " +
                                                      (result.error != nullptr ? result.error : "no reason"));
    }
    vvair2spv_result_free(&result);
    return out;
}

}  // namespace

VV_TEST(feature_cube_array_converts)
{
    const Converted sample = convert("cube_array", nullptr);
    VV_CHECK(sample.ok && sample.bindings.size() == 4);
    VV_CHECK(sample.ok && sample.bindings.back().kind != VVAIR2SPV_BINDING_CONSTANT_SAMPLER);
    const Converted query = convert("cube_array_query", nullptr);
    for (const vvair2spv_binding &b : query.bindings) {
        if (b.kind == VVAIR2SPV_BINDING_SAMPLED_IMAGE) {
            VV_CHECK(b.dimension == 4 && b.arrayed == 1);
        }
    }
    VV_CHECK(query.ok);
}

// texture_buffer는 차원 5(texel buffer): 번들이 descriptor 종류를 이것으로 고른다(WI-30.006)
VV_TEST(feature_texture_buffer_converts)
{
    for (const char *function : {"texture_buffer_read", "texture_buffer_uint", "texture_buffer_write"}) {
        const Converted converted = convert(function, nullptr);
        bool found = false;
        for (const vvair2spv_binding &b : converted.bindings) {
            found = found || (b.kind != VVAIR2SPV_BINDING_BUFFER && b.dimension == 5 && b.arrayed == 0 && b.binding == 32);
        }
        VV_CHECK(converted.ok && found);
    }
}

VV_TEST(feature_multisample_converts)
{
    VV_CHECK(convert("ms_read", nullptr).ok);
    VV_CHECK(convert("ms_depth", nullptr).ok);
    const Converted vertex = convert("vertex", nullptr);
    VV_CHECK(vertex.ok);
    VV_CHECK(convert("fragment", &vertex.varyings).ok);
    VV_CHECK(convert("sample_id", &vertex.varyings).ok);
    VV_CHECK(convert("sample_mask", &vertex.varyings).ok);
}

// argument buffer(WI-30.009): 버퍼 자리는 장치 주소, 텍스처·샘플러 자리는 descriptor 배열의 번호
VV_TEST(feature_argument_buffers_convert)
{
    const Converted buffer = convert("args_buffer", nullptr);
    VV_CHECK(buffer.ok && buffer.addresses && !buffer.heap && buffer.bindings.size() == 1);
    const Converted texture = convert("args_texture", nullptr);
    VV_CHECK(texture.ok && texture.heap);
    const Converted array = convert("args_array", nullptr);
    VV_CHECK(array.ok && array.heap && array.addresses);
    const Converted vertex = convert("vertex", nullptr);
    VV_CHECK(convert("args_fragment", &vertex.varyings).ok);
    const Converted plain = convert("texture_buffer_read", nullptr);
    VV_CHECK(!plain.heap && !plain.addresses);
}

// 자리 배치(argument encoder가 씀, WI-30.010): [[id(n)]]마다 종류와 위치
VV_TEST(feature_argument_buffer_layout_is_described)
{
    const std::vector<uint8_t> plain = vvair2spv::test::readFixture("argbuffer.args_buffer.bc");
    vvair2spv_result result;
    VV_CHECK(vvair2spv_describe_function(plain.data(), plain.size(), "feature_args_buffer", &result) == VVAIR2SPV_OK);
    VV_CHECK(result.word_count == 0 && result.argument_count == 1 && result.arguments[0].argument_buffer == 1);
    if (result.argument_count == 1 && result.arguments[0].member_count == 6) {
        const vvair2spv_struct_member *m = result.arguments[0].members;
        const vvair2spv_indirect_kind kinds[6] = {VVAIR2SPV_INDIRECT_BUFFER, VVAIR2SPV_INDIRECT_BUFFER, VVAIR2SPV_INDIRECT_CONSTANT,
                                                  VVAIR2SPV_INDIRECT_CONSTANT, VVAIR2SPV_INDIRECT_TEXTURE, VVAIR2SPV_INDIRECT_SAMPLER};
        const uint32_t offsets[6] = {0, 8, 16, 32, 48, 56};
        for (uint32_t i = 0; i < 6; ++i) {
            VV_CHECK(m[i].indirect_kind == kinds[i] && m[i].indirect_index == i && m[i].offset == offsets[i]);
        }
    } else {
        VV_CHECK(false);
    }
    vvair2spv_result_free(&result);
    const std::vector<uint8_t> arrays = vvair2spv::test::readFixture("argbuffer.args_array.bc");
    VV_CHECK(vvair2spv_describe_function(arrays.data(), arrays.size(), "feature_args_array", &result) == VVAIR2SPV_OK);
    // 텍스처 배열(번호 4개), 배열을 담은 구조체(번호 4부터)와 그 안의 버퍼 2개
    if (result.argument_count == 1 && result.arguments[0].member_count == 3) {
        const vvair2spv_struct_member *m = result.arguments[0].members;
        VV_CHECK(m[0].indirect_kind == VVAIR2SPV_INDIRECT_TEXTURE && m[0].indirect_index == 0 && m[0].indirect_count == 4 && m[0].size == 32);
        VV_CHECK(m[1].indirect_kind == VVAIR2SPV_INDIRECT_STRUCT && m[1].indirect_index == 4 && m[1].offset == 32);
        VV_CHECK(m[2].indirect_kind == VVAIR2SPV_INDIRECT_BUFFER && m[2].parent == 2 && m[2].array_length == 2 && m[2].size == 8);
    } else {
        VV_CHECK(false);
    }
    vvair2spv_result_free(&result);
}
