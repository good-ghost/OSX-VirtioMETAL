// 지역 변수(alloca) 시험 (WI-17.002, METAL-DESIGN §5.8).
// fixture local.<함수>.bc(참조 인자, 동적 첨자 지역 배열, 지역 구조체, README.md)를 C API로 바꾸고 local_<함수>.spv로 남긴다.
// build.sh가 spirv-val로, 리눅스 kernel-run이 실행해 local_reference.h의 기준값과 비교한다.
#include "Test.hpp"

#include "vvair2spv/vvair2spv.h"

#include <string>
#include <vector>

VV_TEST(local_variables_convert)
{
    for (const char *function : {"reference", "array", "struct"}) {
        const std::vector<uint8_t> bitcode = vvair2spv::test::readFixture(std::string("local.") + function + ".bc");
        const std::string entry = std::string("local_") + function;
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
