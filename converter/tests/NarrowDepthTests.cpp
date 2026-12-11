// 8·16비트 쓰기, 깊이 텍스처, 기울기 표본 시험 (WI-27.008, METAL-DESIGN §5.6).
// fixture narrow.<함수>.bc는 narrow_<함수>.spv로 남겨 리눅스 kernel-run이 narrow_reference.h와 비교하고,
// depth.<함수>.bc는 변환과 build.sh의 spirv-val만 본다(실행 확인은 VM의 tests/metal/mtlsample.m).
#include "Test.hpp"

#include "vvair2spv/vvair2spv.h"

#include <string>
#include <vector>

namespace {

void convertFixture(const std::string &file, const std::string &entry, const std::string &output)
{
    const std::vector<uint8_t> bitcode = vvair2spv::test::readFixture(file);
    vvair2spv_result result;
    const vvair2spv_status status = vvair2spv_convert(bitcode.data(), bitcode.size(), entry.c_str(), &result);
    if (status == VVAIR2SPV_OK) {
        vvair2spv::test::writeSpirv(output, std::vector<uint32_t>(result.words, result.words + result.word_count));
    } else {
        vvair2spv::test::fail(__FILE__, __LINE__, entry + ": " + (result.error != nullptr ? result.error : "no reason"));
    }
    vvair2spv_result_free(&result);
}

}  // namespace

VV_TEST(narrow_stores_convert)
{
    for (const char *function : {"bytes", "shorts", "vectors", "local", "threadgroup"}) {
        const std::string entry = std::string("narrow_") + function;
        convertFixture(std::string("narrow.") + function + ".bc", entry, entry);
    }
}

VV_TEST(depth_and_gradient_sampling_convert)
{
    for (const char *function : {"depth_compare", "depth_sampler_argument", "sample_gradient"}) {
        convertFixture(std::string("depth.") + function + ".bc", function, std::string("depth_") + function);
    }
}
