// C API 시험 (P12, WI-12.001): 인자 검사, 결과 초기화·해제, 아직 구현하지 않은 단계의 오류.
#include "Test.hpp"

#include "vvair2spv/vvair2spv.h"

#include <cstring>
#include <vector>

VV_TEST(null_arguments_are_rejected)
{
    vvair2spv_result result;
    const unsigned char byte = 0;
    VV_CHECK(vvair2spv_convert(nullptr, 1, "f", &result) == VVAIR2SPV_INVALID_ARGUMENT);
    VV_CHECK(result.words == nullptr && result.error != nullptr);
    vvair2spv_result_free(&result);
    VV_CHECK(vvair2spv_convert(&byte, 0, "f", &result) == VVAIR2SPV_INVALID_ARGUMENT);
    vvair2spv_result_free(&result);
    VV_CHECK(vvair2spv_convert(&byte, 1, nullptr, &result) == VVAIR2SPV_INVALID_ARGUMENT);
    vvair2spv_result_free(&result);
    VV_CHECK(vvair2spv_convert(&byte, 1, "", &result) == VVAIR2SPV_INVALID_ARGUMENT);
    vvair2spv_result_free(&result);
    VV_CHECK(vvair2spv_convert(&byte, 1, "f", nullptr) == VVAIR2SPV_INVALID_ARGUMENT);
}

VV_TEST(result_is_initialized_and_free_is_idempotent)
{
    vvair2spv_result result;
    std::memset(&result, 0xAB, sizeof result);  // 쓰레기 값으로 시작해도 초기화돼야 한다
    const unsigned char byte = 0;
    const vvair2spv_status status = vvair2spv_convert(&byte, 1, "f", &result);
    VV_CHECK(status != VVAIR2SPV_OK);
    VV_CHECK(result.words == nullptr && result.word_count == 0);
    vvair2spv_result_free(&result);
    VV_CHECK(result.error == nullptr);
    vvair2spv_result_free(&result);  // 두 번 불러도 안전
    vvair2spv_result_free(nullptr);
}

VV_TEST(invalid_wrapper_is_invalid_input)
{
    vvair2spv_result result;
    const unsigned char bytes[4] = {0xDE, 0xC0, 0x17, 0x0B};  // 래퍼 매직만 있고 헤더가 잘림
    VV_CHECK(vvair2spv_convert(bytes, sizeof bytes, "add_arrays", &result) == VVAIR2SPV_INVALID_INPUT);
    VV_CHECK(result.error != nullptr && std::strstr(result.error, "invalid AIR bitcode") != nullptr);
    vvair2spv_result_free(&result);
}

// 기준 커널은 끝까지 바뀌어 SPIR-V 워드를 돌려준다(WI-12.006). 세부는 KernelTests.
VV_TEST(valid_kernel_converts)
{
    const std::vector<uint8_t> bitcode = vvair2spv::test::readFixture("add_arrays.source.bc");
    vvair2spv_result result;
    VV_CHECK(vvair2spv_convert(bitcode.data(), bitcode.size(), "add_arrays", &result) == VVAIR2SPV_OK);
    VV_CHECK(result.words != nullptr && result.word_count > 5 && result.words[0] == 0x07230203u && result.error == nullptr);
    VV_CHECK_EQ(result.buffer_mask, 0xFu);  // [[buffer(0)]]~[[buffer(3)]]
    VV_CHECK_EQ(result.threadgroup_mask, 0u);
    vvair2spv_result_free(&result);
    VV_CHECK_EQ(result.buffer_mask, 0u);
}

// 번들이 descriptor와 threadgroup 길이 spec 상수를 채울 번호(WI-11.007, METAL-DESIGN §5.3).
VV_TEST(argument_masks_name_declared_slots)
{
    const std::vector<uint8_t> bitcode = vvair2spv::test::readFixture("prefix_sum.metallib.bc");
    vvair2spv_result result;
    VV_CHECK(vvair2spv_convert(bitcode.data(), bitcode.size(), "prefix_sum", &result) == VVAIR2SPV_OK);
    VV_CHECK_EQ(result.buffer_mask, 0x7u);       // input, output, count
    VV_CHECK_EQ(result.threadgroup_mask, 0x1u);  // scratch [[threadgroup(0)]]
    vvair2spv_result_free(&result);
}

// 없는 커널 이름은 호출 오류이고, 있는 커널 이름을 알려 준다.
VV_TEST(unknown_kernel_lists_available_kernels)
{
    const std::vector<uint8_t> bitcode = vvair2spv::test::readFixture("matmul.metallib.bc");
    vvair2spv_result result;
    VV_CHECK(vvair2spv_convert(bitcode.data(), bitcode.size(), "nope", &result) == VVAIR2SPV_INVALID_ARGUMENT);
    VV_CHECK(result.error != nullptr && std::strstr(result.error, "kernels: matmul") != nullptr);
    vvair2spv_result_free(&result);
}

VV_TEST(version_is_reported)
{
    VV_CHECK(std::strcmp(vvair2spv_version(), "0.3.0") == 0);
}
