// 함수 호출 인라인 시험 (WI-17.001, METAL-DESIGN §5.8).
// fixture call.<함수>.bc(noinline 함수를 부르는 커널·조각, README.md)를 C API로 바꾸고 call_<함수>.spv로 남긴다.
// build.sh가 spirv-val로, 리눅스 kernel-run·render-run이 실행해 기준값과 비교한다. 재귀 호출은 IR로 만들어 오류를 본다.
#include "IrBuilder.hpp"
#include "Test.hpp"

#include "spirv/Generator.hpp"
#include "vvair2spv/vvair2spv.h"

#include <string>
#include <vector>

using namespace vvair2spv;

namespace {

bool convert(const std::string &function, const std::vector<std::string> *link)
{
    const std::vector<uint8_t> bitcode = test::readFixture("call." + function + ".bc");
    std::vector<const char *> names;
    if (link != nullptr) {
        for (const std::string &name : *link) {
            names.push_back(name.c_str());
        }
    }
    const vvair2spv_options options = {link != nullptr ? 1 : 0, names.data(), names.size(), nullptr, 0, 0, 0};
    const std::string entry = "call_" + function;
    vvair2spv_result result;
    const vvair2spv_status status = vvair2spv_convert_function(bitcode.data(), bitcode.size(), entry.c_str(), &options, &result);
    const bool ok = status == VVAIR2SPV_OK;
    if (ok) {
        test::writeSpirv(entry, std::vector<uint32_t>(result.words, result.words + result.word_count));
    } else {
        test::fail(__FILE__, __LINE__, entry + ": status " + std::to_string(status) + ": " + (result.error != nullptr ? result.error : ""));
    }
    vvair2spv_result_free(&result);
    return ok;
}

}  // namespace

VV_TEST(noinline_calls_convert)
{
    VV_CHECK(convert("value", nullptr));
    VV_CHECK(convert("pointer", nullptr));
    // quad_vertex(texture.metal)와 같은 varying 이름(generated(2uvDv2_f))으로 잇는다.
    const std::vector<std::string> link = {"generated(2uvDv2_f)"};
    VV_CHECK(convert("texture_fragment", &link));
}

// 진입 함수 → f → f(재귀): 이름을 담은 오류로 끝난다.
VV_TEST(recursive_call_is_reported)
{
    test::IrBuilder b;
    ir::Function f;
    f.name = "f";
    f.returnType = b.voidType();
    f.blocks.push_back({});
    ir::Instruction call;
    call.opcode = ir::Opcode::Call;
    call.type = b.voidType();
    call.callee = "f";
    call.opcodeName = "call";
    f.instructions.push_back(call);
    ir::Instruction ret;
    ret.opcode = ir::Opcode::Ret;
    ret.type = b.voidType();
    ret.opcodeName = "ret";
    f.instructions.push_back(ret);
    f.blocks[0].instructions = {0, 1};
    b.m.functions.push_back(f);
    ir::Instruction &entryCall = b.m.kernel.instructions.emplace_back(call);
    (void)entryCall;
    b.m.kernel.blocks.at(0).instructions.push_back(static_cast<uint32_t>(b.m.kernel.instructions.size() - 1));
    b.ret();
    const spv::GenerateResult result = spv::generate(b.m);
    VV_CHECK(result.status == spv::GenerateStatus::Unsupported && result.error.find("recursive call to f") != std::string::npos);
}
