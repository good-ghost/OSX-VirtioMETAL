// 정점·조각 함수 변환 시험 (WI-15.004, METAL-DESIGN §5.5).
// fixture render.<함수>.bc(우리 장치의 함수 객체가 준 -bitcodeData, README.md)를 C API로 바꾸고 단계, varying 이름과
// Location, 정점 속성·색 출력 번호, 꾸밈(내장 변수·보간)을 본다. 정점 결과의 varyings로 조각을 이은 모듈을
// render_<함수>.spv로 남겨 build.sh가 spirv-val로 검증하고, 리눅스 render-run이 같은 파일로 그려 기준 픽셀과 비교한다.
#include "Test.hpp"

#include "spirv/Spirv.hpp"
#include "vvair2spv/vvair2spv.h"

#include <map>
#include <set>
#include <string>
#include <vector>

using namespace vvair2spv;

namespace {

const char *const kColorVarying = "generated(5colorDv4_f)";
const char *const kCoordVarying = "generated(5coordDv2_f)";
const char *const kIdVarying = "generated(2idj)";

struct Converted {
    vvair2spv_status status = VVAIR2SPV_INTERNAL;
    std::vector<uint32_t> words;
    std::string error;
    vvair2spv_stage stage = VVAIR2SPV_STAGE_KERNEL;
    std::vector<std::string> varyings;
    uint32_t bufferMask = 0;
    uint32_t vertexInputMask = 0;
    uint32_t renderTargetMask = 0;
};

// link가 있으면 그 목록으로 조각 입력을 잇는다.
Converted convert(const std::string &function, const std::vector<std::string> *link = nullptr)
{
    const std::vector<uint8_t> bitcode = test::readFixture("render." + function + ".bc");
    std::vector<const char *> names;
    if (link != nullptr) {
        for (const std::string &name : *link) {
            names.push_back(name.c_str());
        }
    }
    const vvair2spv_options options = {link != nullptr ? 1 : 0, names.data(), names.size(), nullptr, 0, 0, 0};
    vvair2spv_result result;
    Converted out;
    out.status = vvair2spv_convert_function(bitcode.data(), bitcode.size(), function.c_str(), &options, &result);
    if (result.words != nullptr) {
        out.words.assign(result.words, result.words + result.word_count);
    }
    out.error = result.error != nullptr ? result.error : "";
    out.stage = result.stage;
    for (size_t i = 0; i < result.varying_count; ++i) {
        out.varyings.emplace_back(result.varyings[i]);
    }
    out.bufferMask = result.buffer_mask;
    out.vertexInputMask = result.vertex_input_mask;
    out.renderTargetMask = result.render_target_mask;
    vvair2spv_result_free(&result);
    return out;
}

Converted convertOk(const std::string &function, const std::vector<std::string> *link = nullptr)
{
    Converted c = convert(function, link);
    if (c.status != VVAIR2SPV_OK) {
        test::fail(__FILE__, __LINE__, function + ": status " + std::to_string(c.status) + ": " + c.error);
    } else {
        test::writeSpirv("render_" + function, c.words);
    }
    return c;
}

struct Inspection {
    uint32_t executionModel = UINT32_MAX;
    std::set<uint32_t> executionModes;
    std::set<uint32_t> builtIns;
    std::multiset<uint32_t> locations;
    std::map<uint32_t, int> decorations;  // 꾸밈 종류 → 수
    std::set<std::pair<uint32_t, uint32_t>> descriptorSets;  // (변수, set)
};

Inspection inspect(const std::vector<uint32_t> &words)
{
    Inspection out;
    for (size_t i = 5; i < words.size();) {
        const uint32_t count = words[i] >> 16;
        const uint32_t opcode = words[i] & 0xFFFFu;
        if (count == 0) {
            break;
        }
        if (opcode == static_cast<uint32_t>(spv::Op::EntryPoint)) {
            out.executionModel = words[i + 1];
        } else if (opcode == static_cast<uint32_t>(spv::Op::ExecutionMode) && count >= 3) {
            out.executionModes.insert(words[i + 2]);
        } else if (opcode == static_cast<uint32_t>(spv::Op::Decorate) && count >= 3) {
            const uint32_t decoration = words[i + 2];
            out.decorations[decoration]++;
            if (decoration == static_cast<uint32_t>(spv::Decoration::BuiltIn)) {
                out.builtIns.insert(words[i + 3]);
            } else if (decoration == static_cast<uint32_t>(spv::Decoration::Location)) {
                out.locations.insert(words[i + 3]);
            } else if (decoration == static_cast<uint32_t>(spv::Decoration::DescriptorSet)) {
                out.descriptorSets.insert({words[i + 1], words[i + 3]});
            }
        }
        i += count;
    }
    return out;
}

int decorationCount(const Inspection &i, spv::Decoration d)
{
    const auto found = i.decorations.find(static_cast<uint32_t>(d));
    return found == i.decorations.end() ? 0 : found->second;
}

bool hasBuiltIn(const Inspection &i, spv::BuiltIn b)
{
    return i.builtIns.count(static_cast<uint32_t>(b)) != 0;
}

bool allSets(const Inspection &i, uint32_t set)
{
    for (const auto &[variable, s] : i.descriptorSets) {
        if (s != set) {
            return false;
        }
    }
    return true;
}

const std::vector<std::string> kVaryings = {kColorVarying, kCoordVarying, kIdVarying};

}  // namespace

VV_TEST(vertex_functions_convert_with_varyings_and_builtins)
{
    const Converted solid = convertOk("solid_vertex");
    VV_CHECK(solid.stage == VVAIR2SPV_STAGE_VERTEX);
    VV_CHECK(solid.varyings.empty());
    const Inspection s = inspect(solid.words);
    VV_CHECK_EQ(s.executionModel, static_cast<uint32_t>(spv::ExecutionModel::Vertex));
    VV_CHECK(hasBuiltIn(s, spv::BuiltIn::VertexIndex) && hasBuiltIn(s, spv::BuiltIn::Position));

    const Converted buffer = convertOk("buffer_vertex");
    VV_CHECK(buffer.varyings == kVaryings);
    VV_CHECK_EQ(buffer.bufferMask, 0x3u);
    const Inspection b = inspect(buffer.words);
    VV_CHECK(hasBuiltIn(b, spv::BuiltIn::VertexIndex) && hasBuiltIn(b, spv::BuiltIn::InstanceIndex));
    VV_CHECK((b.locations == std::multiset<uint32_t>{0, 1, 2}));
    VV_CHECK(allSets(b, 0));
    VV_CHECK_EQ(decorationCount(b, spv::Decoration::NonWritable), 2);  // 읽기 전용 장치 버퍼와 상수 버퍼

    const Converted attribute = convertOk("attribute_vertex");
    VV_CHECK(attribute.varyings == kVaryings);  // 같은 Varyings 구조체 → 같은 Location
    VV_CHECK_EQ(attribute.vertexInputMask, 0x3u);
    const Inspection a = inspect(attribute.words);
    // 입력 속성 Location 0·1과 출력 varying Location 0·1·2
    VV_CHECK((a.locations == std::multiset<uint32_t>{0, 0, 1, 1, 2}));
}

VV_TEST(fragment_functions_link_to_vertex_varyings)
{
    const Converted color = convertOk("color_fragment", &kVaryings);
    VV_CHECK(color.stage == VVAIR2SPV_STAGE_FRAGMENT);
    VV_CHECK(color.varyings == kVaryings);
    VV_CHECK_EQ(color.renderTargetMask, 0x1u);
    const Inspection c = inspect(color.words);
    VV_CHECK_EQ(c.executionModel, static_cast<uint32_t>(spv::ExecutionModel::Fragment));
    VV_CHECK(c.executionModes.count(static_cast<uint32_t>(spv::ExecutionMode::OriginUpperLeft)) == 1);
    VV_CHECK(hasBuiltIn(c, spv::BuiltIn::FragCoord));

    const Converted flat = convertOk("flat_fragment", &kVaryings);
    const Inspection f = inspect(flat.words);
    VV_CHECK_EQ(decorationCount(f, spv::Decoration::Flat), 1);           // uint id [[flat]]
    VV_CHECK_EQ(decorationCount(f, spv::Decoration::NoPerspective), 1);  // coord [[center_no_perspective]] (FragCoord 제외)

    // 조각 입력이 없는 함수는 빈 목록으로 잇는다(solid_vertex는 varying이 없음)
    const std::vector<std::string> none;
    const Converted solid = convertOk("solid_fragment", &none);
    VV_CHECK_EQ(solid.renderTargetMask, 0x1u);
    const Converted builtin = convertOk("builtin_fragment", &none);
    VV_CHECK_EQ(builtin.renderTargetMask, 0x3u);
    VV_CHECK_EQ(builtin.bufferMask, 0x1u);
    const Inspection bi = inspect(builtin.words);
    VV_CHECK(hasBuiltIn(bi, spv::BuiltIn::FragCoord) && hasBuiltIn(bi, spv::BuiltIn::FrontFacing));
    VV_CHECK(allSets(bi, 1));  // 조각 단계 버퍼는 set 1
    VV_CHECK((bi.locations == std::multiset<uint32_t>{0, 1}));
}

VV_TEST(fragment_inputs_missing_from_the_vertex_function_are_rejected)
{
    const std::vector<std::string> none;
    const Converted color = convert("color_fragment", &none);
    VV_CHECK_EQ(color.status, VVAIR2SPV_UNSUPPORTED);
    VV_CHECK(color.error.find(kColorVarying) != std::string::npos);
    // 쓰지 않는 입력(coord, id)은 목록에 없어도 된다
    const std::vector<std::string> onlyColor = {kColorVarying};
    VV_CHECK_EQ(convert("color_fragment", &onlyColor).status, VVAIR2SPV_OK);
    // 단독 변환은 입력 순서대로 Location을 준다
    VV_CHECK(convert("color_fragment").varyings == kVaryings);
}

VV_TEST(kernel_api_does_not_accept_graphics_functions)
{
    const std::vector<uint8_t> bitcode = test::readFixture("render.solid_vertex.bc");
    vvair2spv_result result;
    VV_CHECK_EQ(vvair2spv_convert(bitcode.data(), bitcode.size(), "solid_vertex", &result), VVAIR2SPV_INVALID_ARGUMENT);
    vvair2spv_result_free(&result);
    // 정점·조각 API는 커널도 받는다
    const std::vector<uint8_t> kernel = test::readFixture("add_arrays.source.bc");
    VV_CHECK_EQ(vvair2spv_convert_function(kernel.data(), kernel.size(), "add_arrays", nullptr, &result), VVAIR2SPV_OK);
    VV_CHECK(result.stage == VVAIR2SPV_STAGE_KERNEL);
    vvair2spv_result_free(&result);
}
