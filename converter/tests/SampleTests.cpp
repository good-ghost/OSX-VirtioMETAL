// 텍스처 표본 보강 시험 (WI-17.003, METAL-DESIGN §5.6).
// fixture sample.<함수>.bc(3D 텍스처 표본, 인자 셋의 min·max·median, half 미분, README.md)를 C API로 바꾸고 sample_<함수>.spv로 남긴다.
// texture.metal의 quad_vertex와 같은 varying 이름으로 잇는다. build.sh가 spirv-val로, 리눅스 render-run이 그려 비교한다.
#include "IrBuilder.hpp"
#include "Test.hpp"

#include "spirv/Generator.hpp"

#include "vvair2spv/vvair2spv.h"

#include <string>
#include <vector>

VV_TEST(sample_fragments_convert)
{
    const char *const link[] = {"generated(2uvDv2_f)"};
    const vvair2spv_options options = {1, link, 1, nullptr, 0, 0, 0};
    for (const char *function : {"3d_fragment", "minmax3_fragment", "half_derivative_fragment"}) {
        const std::vector<uint8_t> bitcode = vvair2spv::test::readFixture(std::string("sample.") + function + ".bc");
        const std::string entry = std::string("sample_") + function;
        vvair2spv_result result;
        const vvair2spv_status status = vvair2spv_convert_function(bitcode.data(), bitcode.size(), entry.c_str(), &options, &result);
        if (status == VVAIR2SPV_OK) {
            vvair2spv::test::writeSpirv(entry, std::vector<uint32_t>(result.words, result.words + result.word_count));
        } else {
            vvair2spv::test::fail(__FILE__, __LINE__, entry + ": " + (result.error != nullptr ? result.error : "no reason"));
        }
        vvair2spv_result_free(&result);
    }
}

// [[position]]을 두 번 받는 조각 함수(QuartzCore fixed_frag 특수화 모듈의 모양, MA-71): Vulkan은 같은 BuiltIn 입력 변수를 하나만
// 허용하므로 변수 하나를 같이 쓴다. Metal 소스로는 만들 수 없어 IR로 만든다. build.sh가 spirv-val로 검증한다.
VV_TEST(duplicate_position_arguments_share_one_variable)
{
    vvair2spv::test::IrBuilder b;
    b.m.kernel.stage = vvair2spv::ir::Stage::Fragment;
    b.m.kernel.returnType = b.voidType();
    for (int i = 0; i < 2; ++i) {
        vvair2spv::ir::Argument arg;
        arg.name = "position";
        arg.type = b.vec(b.scalar(vvair2spv::ir::TypeKind::Float, 32), 4);
        arg.role = vvair2spv::ir::ArgumentRole::FragmentPosition;
        b.m.kernel.arguments.push_back(arg);
    }
    b.ret();
    const vvair2spv::spv::GenerateResult result = vvair2spv::spv::generate(b.m);
    VV_CHECK(result.status == vvair2spv::spv::GenerateStatus::Ok);
    if (result.status == vvair2spv::spv::GenerateStatus::Ok) {
        vvair2spv::test::writeSpirv("sample_duplicate_position", result.words);
    }
}
