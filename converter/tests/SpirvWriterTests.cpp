// SPIR-V 기록기 시험 (P12, WI-12.001). 기대값은 SPIR-V 사양 §2.3(Physical Layout)의 인코딩 규칙에서 손으로 계산한 것이다.
#include "Test.hpp"

#include "spirv/SpirvWriter.hpp"

#include <cstdint>
#include <vector>

using namespace vvair2spv::spv;

VV_TEST(string_literal_is_nul_terminated_and_padded)
{
    // "main" 4바이트 + NUL → 2워드, 두 번째 워드는 0
    const std::vector<uint32_t> main = SpirvWriter::encodeString("main");
    VV_CHECK_EQ(main.size(), size_t{2});
    VV_CHECK_EQ(main[0], uint32_t{0x6E69616D});  // 'm' 'a' 'i' 'n' 리틀 엔디언
    VV_CHECK_EQ(main[1], uint32_t{0});
    // 빈 문자열 → NUL만 담은 1워드
    VV_CHECK_EQ(SpirvWriter::encodeString("").size(), size_t{1});
    // 3바이트 → NUL 포함 4바이트, 1워드
    const std::vector<uint32_t> abc = SpirvWriter::encodeString("abc");
    VV_CHECK_EQ(abc.size(), size_t{1});
    VV_CHECK_EQ(abc[0], uint32_t{0x00636261});
}

VV_TEST(instruction_word_count_and_opcode)
{
    SpirvWriter writer;
    writer.emit(Section::Capabilities, Op::Capability, {static_cast<uint32_t>(Capability::Shader)});
    const std::vector<uint32_t> words = writer.finish();
    // 헤더 5워드 뒤 첫 명령: (2 << 16) | 17
    VV_CHECK_EQ(words.size(), size_t{7});
    VV_CHECK_EQ(words[5], (uint32_t{2} << 16) | uint32_t{17});
    VV_CHECK_EQ(words[6], uint32_t{1});
}

VV_TEST(header_fields_and_bound)
{
    SpirvWriter writer;
    const uint32_t first = writer.newId();
    const uint32_t second = writer.newId();
    VV_CHECK_EQ(first, uint32_t{1});
    VV_CHECK_EQ(second, uint32_t{2});
    const std::vector<uint32_t> words = writer.finish();
    VV_CHECK_EQ(words.size(), size_t{5});
    VV_CHECK_EQ(words[0], kMagic);
    VV_CHECK_EQ(words[1], kVersion1_5);
    VV_CHECK_EQ(words[2], kGeneratorUnregistered);
    VV_CHECK_EQ(words[3], uint32_t{3});  // bound = 마지막 id + 1
    VV_CHECK_EQ(words[4], uint32_t{0});  // schema
}

// 절은 넣은 순서가 아니라 §2.4 논리 순서대로 나와야 한다.
VV_TEST(sections_follow_logical_layout)
{
    SpirvWriter writer;
    const uint32_t voidType = writer.newId();
    writer.emit(Section::TypesConstantsGlobals, Op::TypeVoid, {voidType});
    writer.emit(Section::Capabilities, Op::Capability, {static_cast<uint32_t>(Capability::Shader)});
    const std::vector<uint32_t> words = writer.finish();
    VV_CHECK_EQ(words[5] & 0xFFFFu, uint32_t{17});  // OpCapability 먼저
    VV_CHECK_EQ(words[7] & 0xFFFFu, uint32_t{19});  // 그다음 OpTypeVoid
}

// spirv-val 하네스 확인용: build.sh가 이 파일을 검증한다.
VV_TEST(empty_compute_module_is_written_for_spirv_val)
{
    const std::vector<uint32_t> module = buildEmptyComputeModule(64, 1, 1);
    VV_CHECK(module.size() > 5);
    VV_CHECK_EQ(module[0], kMagic);
    vvair2spv::test::writeSpirv("empty_compute", module);
}
