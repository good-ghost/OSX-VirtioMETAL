// SIMD 그룹·quad 함수 시험 (WI-27.003, METAL-DESIGN §5.9).
// fixture simd.<함수>.bc(simd.metal, README.md)를 C API로 바꾸고 simd_<함수>.spv로 남긴다.
// build.sh가 spirv-val로, 리눅스 kernel-run이 subgroup 크기 32로 실행해 simd_reference.h의 기준값과 비교한다.
#include "Test.hpp"

#include "vvair2spv/vvair2spv.h"

#include <string>
#include <vector>

VV_TEST(simd_functions_convert)
{
    for (const char *function :
         {"builtin", "reduce", "bits", "scan", "move", "broadcast_fill", "vote", "quad", "barrier"}) {
        const std::vector<uint8_t> bitcode = vvair2spv::test::readFixture(std::string("simd.") + function + ".bc");
        const std::string entry = std::string("simd_") + function;
        vvair2spv_result result;
        const vvair2spv_status status = vvair2spv_convert(bitcode.data(), bitcode.size(), entry.c_str(), &result);
        if (status == VVAIR2SPV_OK) {
            vvair2spv::test::writeSpirv(entry, std::vector<uint32_t>(result.words, result.words + result.word_count));
        } else {
            vvair2spv::test::fail(__FILE__, __LINE__, entry + ": " + (result.error != nullptr ? result.error : "no reason"));
        }
        vvair2spv_result_free(&result);
    }
}
