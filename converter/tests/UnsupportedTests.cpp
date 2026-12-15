// 지원 범위 밖 기능의 오류 시험 (P12, WI-12.007, REQ-101).
// fixture는 converter/tests/fixtures/unsupported.metal의 커널을 우리 장치에서 컴파일한 함수 비트코드다.
// 변환은 죽지 않고 VVAIR2SPV_UNSUPPORTED와 기능 이름을 담은 원인으로 끝나야 한다.
// uses_texture(텍스처 읽기)와 uses_math(sin)는 WI-15.005, uses_atomic(원자 더하기)는 WI-27.002, uses_simd(simd_sum)는 WI-27.003, uses_half·uses_char(8·16비트 쓰기)는 WI-27.008에서 지원하게 되어 변환되어야
// 한다(결과는 spirv-val로 검증).
#include "Test.hpp"

#include "vvair2spv/vvair2spv.h"

#include <cstdio>
#include <string>
#include <vector>

namespace {

struct Case {
    const char *kernel;
    const char *expectedName;  // 원인에 들어가야 하는 기능 이름
};

}  // namespace

VV_TEST(unsupported_features_are_named)
{
    const Case cases[] = {
        {"uses_level_offset", "non-constant offset"},
        // argument buffer(WI-30.009): 주소를 값으로 고르거나 반복하며 따라가는 포인터
        {"uses_argument_choice", "choosing between a pointer from an argument buffer"},
        {"uses_pointer_chase", "pointer read from memory"},
    };
    for (const Case &c : cases) {
        const std::vector<uint8_t> bitcode = vvair2spv::test::readFixture(std::string("unsupported.") + c.kernel + ".bc");
        vvair2spv_result result;
        const vvair2spv_status status = vvair2spv_convert(bitcode.data(), bitcode.size(), c.kernel, &result);
        const std::string error = result.error != nullptr ? result.error : "";
        std::printf("  %s: status=%d %s\n", c.kernel, status, error.c_str());
        if (status != VVAIR2SPV_UNSUPPORTED || error.find(c.expectedName) == std::string::npos) {
            vvair2spv::test::fail(__FILE__, __LINE__,
                                  std::string(c.kernel) + ": expected UNSUPPORTED naming '" + c.expectedName + "'");
        }
        vvair2spv_result_free(&result);
    }
}

VV_TEST(formerly_unsupported_texture_math_and_atomic_kernels_convert)
{
    for (const char *kernel : {"uses_texture", "uses_math", "uses_atomic", "uses_simd", "uses_half", "uses_char"}) {
        const std::vector<uint8_t> bitcode = vvair2spv::test::readFixture(std::string("unsupported.") + kernel + ".bc");
        vvair2spv_result result;
        const vvair2spv_status status = vvair2spv_convert(bitcode.data(), bitcode.size(), kernel, &result);
        if (status != VVAIR2SPV_OK) {
            vvair2spv::test::fail(__FILE__, __LINE__,
                                  std::string(kernel) + ": status " + std::to_string(status) + ": " + (result.error ? result.error : ""));
        } else {
            vvair2spv::test::writeSpirv(std::string("supported_") + kernel,
                                        std::vector<uint32_t>(result.words, result.words + result.word_count));
        }
        vvair2spv_result_free(&result);
    }
}
