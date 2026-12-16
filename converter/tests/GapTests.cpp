// 작은 빈틈 변환 시험 (WI-16.003, METAL-DESIGN §5.6).
// fixture gap.<함수>.bc(우리 장치의 함수 객체가 준 -bitcodeData, README.md)를 C API로 바꾸고 gap_<함수>.spv로 남긴다.
// build.sh가 spirv-val로, 리눅스 kernel-run(버퍼 커널)·render-run(텍스처·점)이 실행해 기준값과 비교한다.
#include "Test.hpp"

#include "vvair2spv/vvair2spv.h"

#include <string>
#include <vector>

namespace {

struct Converted {
    bool ok = false;
    std::vector<std::string> varyings;
    std::vector<vvair2spv_binding> bindings;
};

// link가 있으면 조각 입력을 그 varying 목록으로 잇는다(정점·조각 함수).
Converted convert(const std::string &function, const std::vector<std::string> *link)
{
    const std::vector<uint8_t> bitcode = vvair2spv::test::readFixture("gap." + function + ".bc");
    std::vector<const char *> names;
    if (link != nullptr) {
        for (const std::string &name : *link) {
            names.push_back(name.c_str());
        }
    }
    const vvair2spv_options options = {link != nullptr ? 1 : 0, names.data(), names.size(), nullptr, 0, 0, 0};
    const std::string entry = "gap_" + function;
    vvair2spv_result result;
    Converted out;
    const vvair2spv_status status = vvair2spv_convert_function(bitcode.data(), bitcode.size(), entry.c_str(), &options, &result);
    if (status == VVAIR2SPV_OK) {
        out.ok = true;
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

VV_TEST(gap_kernels_convert)
{
    for (const char *function : {"integer_math", "bool_convert", "thread_index", "thread_index_short", "pack_grid"}) {
        VV_CHECK(convert(function, nullptr).ok);
    }
    const Converted texture = convert("int_texture", nullptr);
    VV_CHECK(texture.ok && texture.bindings.size() == 1 && texture.bindings[0].kind == VVAIR2SPV_BINDING_STORAGE_IMAGE);
}

VV_TEST(gap_graphics_functions_convert)
{
    const Converted vertex = convert("point_vertex", nullptr);
    VV_CHECK(vertex.ok);
    VV_CHECK(convert("point_fragment", &vertex.varyings).ok);
    const std::vector<std::string> none;
    const Converted uintTexture = convert("uint_texture_fragment", &none);
    VV_CHECK(uintTexture.ok && uintTexture.bindings.size() == 1 && uintTexture.bindings[0].kind == VVAIR2SPV_BINDING_SAMPLED_IMAGE);
}
