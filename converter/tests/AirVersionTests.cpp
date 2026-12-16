// 다른 macOS 빌드의 컴파일러가 만든 AIR 변환 시험 (WI-28.008·28.009, METAL-ANALYSIS MA-114·123·124).
// 같은 소스를 macOS 15가 만든 기준 fixture와 같은 옵션으로 바꿔 SPIR-V 낱말과 binding 목록(상수 샘플러 값 포함)이 같은지
// 본다. 같으면 리눅스 run-render·run-kernels가 기준 fixture로 확인한 실행 결과도 같다. 결과는 <접두사>_<이름>.spv로 남겨
// build.sh의 spirv-val을 거친다.
//   v28.<이름>.bc: macOS 26.7.3(25G342)의 런타임 컴파일러(air64_v28). 텍스처 읽기에 @air.get_read_sampler()와 오프셋이 붙는다.
//   a14.<이름>.bc: macOS 14.8.9(23J631)의 런타임 컴파일러(air64). constexpr sampler가 [2 x i64]가 아닌 i64 하나다.
//   a13.<이름>.bc: macOS 13.7.8(22H730)의 런타임 컴파일러(air64). 상수 샘플러는 14와 같고, switch (a & 15)가 trunc → i4,
//                  switch i4가 된다. 이 둘은 SPIR-V가 15와 달라(and 하나) a13_control_<이름>.spv로 남기고 리눅스 run-kernels가
//                  control_reference.h 기준값과 비교한다.
#include "Test.hpp"

#include "vvair2spv/vvair2spv.h"

#include <string>
#include <vector>

namespace {

struct Output {
    bool ok = false;
    std::vector<uint32_t> words;
    std::vector<std::string> varyings;
    std::vector<vvair2spv_binding> bindings;
};

bool sameBindings(const std::vector<vvair2spv_binding> &a, const std::vector<vvair2spv_binding> &b)
{
    if (a.size() != b.size()) {
        return false;
    }
    for (size_t i = 0; i < a.size(); ++i) {
        if (a[i].binding != b[i].binding || a[i].kind != b[i].kind || a[i].index != b[i].index ||
            a[i].sampler_state[0] != b[i].sampler_state[0] || a[i].sampler_state[1] != b[i].sampler_state[1]) {
            return false;
        }
    }
    return true;
}

Output convert(const std::string &fixture, const std::string &function, const std::vector<std::string> *link)
{
    const std::vector<uint8_t> bitcode = vvair2spv::test::readFixture(fixture);
    std::vector<const char *> names;
    if (link != nullptr) {
        for (const std::string &name : *link) {
            names.push_back(name.c_str());
        }
    }
    const vvair2spv_options options = {link != nullptr ? 1 : 0, names.data(), names.size(), nullptr, 0, 0, 0};
    vvair2spv_result result;
    Output out;
    const vvair2spv_status status = vvair2spv_convert_function(bitcode.data(), bitcode.size(), function.c_str(), &options, &result);
    out.ok = status == VVAIR2SPV_OK;
    if (out.ok) {
        out.words.assign(result.words, result.words + result.word_count);
        for (size_t i = 0; i < result.varying_count; ++i) {
            out.varyings.emplace_back(result.varyings[i]);
        }
        out.bindings.assign(result.bindings, result.bindings + result.binding_count);
    } else {
        vvair2spv::test::fail(__FILE__, __LINE__,
                              fixture + ": status " + std::to_string(status) + ": " + (result.error != nullptr ? result.error : ""));
    }
    vvair2spv_result_free(&result);
    return out;
}

// 기준 fixture와 다른 빌드의 fixture(<prefix>.<name>.bc)를 같은 옵션으로 바꿔 비교한다.
// function은 비트코드 안의 함수 이름, name은 fixture·출력 이름이다.
void compareWithBase(const std::string &prefix, const std::string &baseFixture, const std::string &function, const std::string &name,
                     const std::vector<std::string> *link)
{
    const Output base = convert(baseFixture, function, link);
    const Output other = convert(prefix + "." + name + ".bc", function, link);
    VV_CHECK(base.ok && other.ok);
    if (other.ok) {
        vvair2spv::test::writeSpirv(prefix + "_" + name, other.words);
    }
    if (base.words != other.words) {
        vvair2spv::test::fail(__FILE__, __LINE__, prefix + " " + function + ": SPIR-V differs from macOS 15 (" +
                                                      std::to_string(other.words.size()) + " vs " + std::to_string(base.words.size()) + " words)");
    }
    if (!sameBindings(base.bindings, other.bindings)) {
        vvair2spv::test::fail(__FILE__, __LINE__, prefix + " " + function + ": bindings differ from macOS 15");
    }
}

void compareWithV27(const std::string &baseFixture, const std::string &function, const std::string &name,
                    const std::vector<std::string> *link)
{
    compareWithBase("v28", baseFixture, function, name, link);
}

}  // namespace

VV_TEST(v28_texture_reads_match_v27)
{
    const Output vertex = convert("texture.quad_vertex.bc", "quad_vertex", nullptr);
    compareWithV27("texture.read_fragment.bc", "read_fragment", "read_fragment", &vertex.varyings);  // 표본 텍스처 읽기(float)
    compareWithV27("texture.texture_kernel.bc", "texture_kernel", "texture_kernel", nullptr);        // 읽기·쓰기 텍스처(i16 좌표)
    const std::vector<std::string> none;
    compareWithV27("gap.uint_texture_fragment.bc", "gap_uint_texture_fragment", "uint_texture_fragment", &none);   // uint 텍스처
    compareWithV27("gap.int_texture.bc", "gap_int_texture", "int_texture", nullptr);                   // int 읽기·쓰기 텍스처
}

VV_TEST(v28_depth_read_matches_v27)
{
    compareWithV27("depth.depth_compare.bc", "depth_compare", "depth_compare", nullptr);  // 깊이 읽기(인자 7개)
}

// texture_buffer·다중 표본 읽기(WI-30.008): 텍스처 뒤에 읽기 샘플러만 더 있다
VV_TEST(v28_app_feature_reads_match_v27)
{
    compareWithV27("appfeature.texture_buffer_read.bc", "feature_texture_buffer_read", "feature_texture_buffer_read", nullptr);
    compareWithV27("appfeature.ms_read.bc", "feature_ms_read", "feature_ms_read", nullptr);
    compareWithV27("appfeature.ms_depth.bc", "feature_ms_depth", "feature_ms_depth", nullptr);
}

VV_TEST(a14_constexpr_samplers_match_v27)
{
    const Output vertex = convert("texture.quad_vertex.bc", "quad_vertex", nullptr);
    compareWithBase("a14", "texture.constant_sampler_fragment.bc", "constant_sampler_fragment", "constant_sampler_fragment",
                    &vertex.varyings);                                                                            // 가장 가까운·가장자리
    compareWithBase("a14", "texture.half_fragment.bc", "half_fragment", "half_fragment", &vertex.varyings);        // 선형·반복
    compareWithBase("a14", "depth.depth_compare.bc", "depth_compare", "depth_compare", nullptr);                   // 비교 샘플러 두 개
}

VV_TEST(a13_constexpr_sampler_and_odd_width_switch)
{
    const Output vertex = convert("texture.quad_vertex.bc", "quad_vertex", nullptr);
    compareWithBase("a13", "texture.constant_sampler_fragment.bc", "constant_sampler_fragment", "constant_sampler_fragment",
                    &vertex.varyings);
    for (const char *name : {"switch", "switch_fallthrough"}) {
        const std::string function = std::string("control_") + name;
        const Output converted = convert(std::string("a13.") + name + ".bc", function, nullptr);
        VV_CHECK(converted.ok);
        if (converted.ok) {
            vvair2spv::test::writeSpirv("a13_" + function, converted.words);
        }
    }
}
