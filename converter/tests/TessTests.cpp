// 테셀레이션 변환 시험 (WI-32.006, METAL-DESIGN §5.12).
// fixture tess.<함수>.bc(우리 장치의 함수 객체가 준 -bitcodeData, README.md)를 TES로 바꿔 tess_<함수>.spv로 남기고, 통과 정점·제어
// 셰이더도 남긴다. build.sh가 spirv-val로 검사한다. 그림은 VM의 tests/metal/mtlfeature.m이 확인한다.
#include "Test.hpp"

#include "vvair2spv/vvair2spv.h"

#include <string>
#include <vector>

namespace {

struct Converted {
    bool ok = false;
    uint32_t patchType = 0;
    uint32_t controlPoints = 0;
    uint32_t bufferMask = 0;
    uint32_t vertexInputs = 0;
    uint32_t patchInputs = 0;
    std::vector<uint32_t> words;
};

Converted convert(const std::string &function, uint32_t partition, uint32_t winding)
{
    const std::vector<uint8_t> bitcode = vvair2spv::test::readFixture("tess." + function + ".bc");
    vvair2spv_options options = {};
    options.tessellation_partition = partition;
    options.tessellation_winding = winding;
    const std::string entry = "tess_" + function;
    vvair2spv_result result;
    Converted out;
    const vvair2spv_status status = vvair2spv_convert_function(bitcode.data(), bitcode.size(), entry.c_str(), &options, &result);
    if (status == VVAIR2SPV_OK) {
        out.ok = true;
        out.patchType = result.patch_type;
        out.controlPoints = result.patch_control_points;
        out.bufferMask = result.buffer_mask;
        out.vertexInputs = result.vertex_input_mask;
        out.patchInputs = result.patch_input_mask;
        out.words.assign(result.words, result.words + result.word_count);
        vvair2spv::test::writeSpirv(entry + "_p" + std::to_string(partition) + "w" + std::to_string(winding), out.words);
    } else {
        vvair2spv::test::fail(__FILE__, __LINE__, entry + ": status " + std::to_string(status) + ": " +
                                                      (result.error != nullptr ? result.error : "no reason"));
    }
    vvair2spv_result_free(&result);
    return out;
}

// 실행 모델과 실행 모드를 찾는다: OpEntryPoint(15)의 첫 피연산자, OpExecutionMode(16)의 두 번째 피연산자.
bool hasInstruction(const std::vector<uint32_t> &words, uint32_t opcode, uint32_t operandIndex, uint32_t value)
{
    for (size_t i = 5; i < words.size();) {
        const uint32_t count = words[i] >> 16;
        if ((words[i] & 0xffff) == opcode && operandIndex < count - 1 && words[i + 1 + operandIndex] == value) {
            return true;
        }
        i += count > 0 ? count : 1;
    }
    return false;
}

constexpr uint32_t kOpEntryPoint = 15;
constexpr uint32_t kOpExecutionMode = 16;
constexpr uint32_t kModelTessEval = 2;

}  // namespace

VV_TEST(tess_triangle_becomes_tessellation_evaluation)
{
    const Converted c = convert("triangle", 0, 0);
    VV_CHECK(c.ok && c.patchType == 1 && c.controlPoints == 3 && c.bufferMask == 1);
    VV_CHECK(hasInstruction(c.words, kOpEntryPoint, 0, kModelTessEval));
    VV_CHECK(hasInstruction(c.words, kOpExecutionMode, 1, 22));  // Triangles
    VV_CHECK(hasInstruction(c.words, kOpExecutionMode, 1, 1));   // pow2 → SpacingEqual
    VV_CHECK(hasInstruction(c.words, kOpExecutionMode, 1, 4));   // clockwise → VertexOrderCw
}

VV_TEST(tess_quad_partition_and_winding)
{
    const Converted odd = convert("quad", 2, 1);
    VV_CHECK(odd.ok && odd.patchType == 2 && odd.controlPoints == 4);
    VV_CHECK(hasInstruction(odd.words, kOpExecutionMode, 1, 24));  // Quads
    VV_CHECK(hasInstruction(odd.words, kOpExecutionMode, 1, 3));   // fractionalOdd
    VV_CHECK(hasInstruction(odd.words, kOpExecutionMode, 1, 5));   // counterClockwise → VertexOrderCcw
    const Converted even = convert("quad", 3, 0);
    VV_CHECK(even.ok && hasInstruction(even.words, kOpExecutionMode, 1, 2));  // fractionalEven
}

// stage_in 제어점(속성 0·1·3)과 패치 속성(2): 앞 단계가 채울 속성 번호를 알려 준다(WI-32.006 2단계)
VV_TEST(tess_stage_in_control_points)
{
    const Converted quad = convert("control_points", 0, 0);
    VV_CHECK(quad.ok && quad.patchType == 2 && quad.controlPoints == 4);
    VV_CHECK(quad.vertexInputs == 0xBu && quad.patchInputs == 0x4u);
    // 버퍼 값으로 고른 제어점, 쓰지 않는 속성(uv, id)은 앞 단계에 요구하지 않는다
    const Converted dynamic = convert("dynamic_point", 0, 0);
    VV_CHECK(dynamic.ok && dynamic.patchType == 1 && dynamic.vertexInputs == 0x1u && dynamic.patchInputs == 0 && dynamic.bufferMask == 0x2u);
}

// 통과 정점·제어 셰이더: 1단계(속성 없음, 패치마다 정점 하나), 2단계(제어점 속성 셋 + 패치 속성 하나, 정점 넷)
VV_TEST(tess_passthrough_shaders)
{
    const struct {
        const char *name;
        uint32_t vertices;
        std::vector<vvair2spv_tess_attribute> attributes;
    } cases[] = {
        {"plain", 1, {}},
        {"stage_in", 4,
         {{0, VVAIR2SPV_TESS_FLOAT, 0, 4, 0, 0, 0},
          {1, VVAIR2SPV_TESS_FLOAT, 0, 2, 0, 0, 0},
          {3, VVAIR2SPV_TESS_INT, 0, 1, 0, 0, 0},
          {2, VVAIR2SPV_TESS_FLOAT, 1, 4, 5, 16, 32}}},
    };
    for (const auto &c : cases) {
        vvair2spv_result vertex, control;
        const vvair2spv_status status =
            vvair2spv_tessellation_shaders(c.vertices, c.attributes.data(), c.attributes.size(), &vertex, &control);
        VV_CHECK(status == VVAIR2SPV_OK && vertex.word_count > 5 && control.word_count > 5);
        if (status == VVAIR2SPV_OK) {
            const std::vector<uint32_t> controlModule(control.words, control.words + control.word_count);
            VV_CHECK(hasInstruction(controlModule, kOpEntryPoint, 0, 1));    // TessellationControl
            VV_CHECK(hasInstruction(controlModule, kOpExecutionMode, 1, 26));  // OutputVertices
            vvair2spv::test::writeSpirv(std::string("tess_passthrough_") + c.name + "_vert",
                                        std::vector<uint32_t>(vertex.words, vertex.words + vertex.word_count));
            vvair2spv::test::writeSpirv(std::string("tess_passthrough_") + c.name + "_tesc", controlModule);
        }
        vvair2spv_result_free(&vertex);
        vvair2spv_result_free(&control);
    }
    // 잘못된 입력: 정점 0개, 같은 속성 두 번, 4바이트 단위가 아닌 패치 속성
    vvair2spv_result vertex, control;
    VV_CHECK(vvair2spv_tessellation_shaders(0, nullptr, 0, &vertex, &control) == VVAIR2SPV_UNSUPPORTED);
    vvair2spv_result_free(&vertex);
    const vvair2spv_tess_attribute twice[2] = {{1, VVAIR2SPV_TESS_FLOAT, 0, 4, 0, 0, 0}, {1, VVAIR2SPV_TESS_UINT, 0, 4, 0, 0, 0}};
    VV_CHECK(vvair2spv_tessellation_shaders(3, twice, 2, &vertex, &control) == VVAIR2SPV_UNSUPPORTED);
    vvair2spv_result_free(&vertex);
    const vvair2spv_tess_attribute odd = {2, VVAIR2SPV_TESS_FLOAT, 1, 4, 0, 2, 16};
    VV_CHECK(vvair2spv_tessellation_shaders(3, &odd, 1, &vertex, &control) == VVAIR2SPV_UNSUPPORTED);
    vvair2spv_result_free(&vertex);
}
