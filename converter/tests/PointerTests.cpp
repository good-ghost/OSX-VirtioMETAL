// 포인터 추적·상수 배열·비트 함수·조건부 탈출 변환 시험 (WI-29.010b, METAL-DESIGN §5.10).
// fixture pointer.<함수>.bc를 바꿔 pointer_<함수>.spv로 남긴다. 실행 비교는 리눅스 kernel-run과 VM의 mtlreach가 한다.
#include "Test.hpp"

#include "vvair2spv/vvair2spv.h"

#include <string>
#include <vector>

VV_TEST(pointer_kernels_convert)
{
    for (const std::string function : {"pointer_walk", "pointer_struct", "constant_table", "integer_bits", "loop_escape", "float_functions",
                                      "pointer_choice"}) {
        const std::vector<uint8_t> bitcode = vvair2spv::test::readFixture("pointer." + function + ".bc");
        vvair2spv_result result;
        const vvair2spv_status status = vvair2spv_convert(bitcode.data(), bitcode.size(), function.c_str(), &result);
        if (status == VVAIR2SPV_OK) {
            VV_CHECK_EQ(result.buffer_mask, 3u);
            vvair2spv::test::writeSpirv("pointer_" + function, std::vector<uint32_t>(result.words, result.words + result.word_count));
        } else {
            vvair2spv::test::fail(__FILE__, __LINE__, function + ": " + (result.error != nullptr ? result.error : "no reason"));
        }
        vvair2spv_result_free(&result);
    }
}

// 연결 함수(파이프라인 서술자의 linkedFunctions): 다른 비트코드의 몸을 이름으로 이어 인라인한다
VV_TEST(linked_functions_are_inlined)
{
    const std::vector<uint8_t> kernel = vvair2spv::test::readFixture("linked.linked_kernel.bc");
    const std::vector<uint8_t> mix = vvair2spv::test::readFixture("linked.mixValues.bc"), store = vvair2spv::test::readFixture("linked.storeScaled.bc");
    const vvair2spv_linked_function linked[2] = {{mix.data(), mix.size(), "mixValues"}, {store.data(), store.size(), "storeScaled"}};
    for (const size_t given : {size_t{2}, size_t{1}}) {
        const vvair2spv_options options = {0, nullptr, 0, linked, given, 0, 0};
        vvair2spv_result result;
        const vvair2spv_status status = vvair2spv_convert_function(kernel.data(), kernel.size(), "linked_kernel", &options, &result);
        if (given == 2) {
            VV_CHECK(status == VVAIR2SPV_OK);
            VV_CHECK_EQ(result.buffer_mask, 7u);
            if (status == VVAIR2SPV_OK) {
                vvair2spv::test::writeSpirv("linked_kernel", std::vector<uint32_t>(result.words, result.words + result.word_count));
            }
        } else {
            // 하나가 빠지면 이름을 담아 거절한다
            VV_CHECK(status == VVAIR2SPV_UNSUPPORTED);
            VV_CHECK(result.error != nullptr && std::string(result.error).find("storeScaled") != std::string::npos);
        }
        vvair2spv_result_free(&result);
    }
}

// 상수가 아닌 텍셀 오프셋(LOD 0)은 좌표로 옮기고, 그 샘플러가 정규 좌표여야 함을 알린다
VV_TEST(moving_texel_offset_needs_a_normalized_sampler)
{
    const std::vector<uint8_t> bitcode = vvair2spv::test::readFixture("unsupported.uses_offset.bc");
    vvair2spv_result result;
    const vvair2spv_status status = vvair2spv_convert(bitcode.data(), bitcode.size(), "uses_offset", &result);
    VV_CHECK(status == VVAIR2SPV_OK);
    bool flagged = false;
    for (size_t i = 0; i < result.binding_count; ++i) {
        flagged = flagged || (result.bindings[i].kind == VVAIR2SPV_BINDING_SAMPLER && result.bindings[i].requires_normalized_coordinates != 0);
    }
    VV_CHECK(flagged);
    if (status == VVAIR2SPV_OK) {
        vvair2spv::test::writeSpirv("moving_offset", std::vector<uint32_t>(result.words, result.words + result.word_count));
    }
    vvair2spv_result_free(&result);
}
