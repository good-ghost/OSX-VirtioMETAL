// SPIR-V 모듈 기록기 (P12, WI-12.001).
#include "spirv/SpirvWriter.hpp"

#include <limits>
#include <stdexcept>

namespace vvair2spv::spv {

namespace {

// 명령 하나의 워드 수는 첫 워드의 상위 16비트에 들어간다(§2.3).
constexpr uint32_t kMaxInstructionWords = std::numeric_limits<uint16_t>::max();
constexpr uint32_t kWordCountShift = 16;
constexpr size_t kBytesPerWord = 4;

}  // namespace

uint32_t SpirvWriter::newId()
{
    return mNextId++;
}

std::vector<uint32_t> SpirvWriter::encodeString(std::string_view text)
{
    // NUL 종단까지 담고 남는 바이트는 0으로 둔다. 바이트 순서는 리틀 엔디언(첫 바이트가 워드의 하위 8비트, §2.2.1).
    std::vector<uint32_t> words(text.size() / kBytesPerWord + 1, 0);
    for (size_t i = 0; i < text.size(); ++i) {
        words[i / kBytesPerWord] |= static_cast<uint32_t>(static_cast<uint8_t>(text[i])) << (8 * (i % kBytesPerWord));
    }
    return words;
}

void SpirvWriter::appendInstruction(Section section, Op op, const std::vector<uint32_t> &operands)
{
    const size_t wordCount = operands.size() + 1;
    if (wordCount > kMaxInstructionWords) {
        throw std::length_error("SPIR-V instruction too long");
    }
    auto &out = mSections[static_cast<int>(section)];
    out.push_back((static_cast<uint32_t>(wordCount) << kWordCountShift) | static_cast<uint16_t>(op));
    out.insert(out.end(), operands.begin(), operands.end());
}

void SpirvWriter::emit(Section section, Op op, std::initializer_list<uint32_t> operands)
{
    appendInstruction(section, op, std::vector<uint32_t>(operands));
}

void SpirvWriter::emitWords(Section section, Op op, const std::vector<uint32_t> &operands)
{
    appendInstruction(section, op, operands);
}

void SpirvWriter::emitWithString(Section section, Op op, std::initializer_list<uint32_t> before, std::string_view text,
                                 std::initializer_list<uint32_t> after)
{
    std::vector<uint32_t> operands(before);
    const std::vector<uint32_t> literal = encodeString(text);
    operands.insert(operands.end(), literal.begin(), literal.end());
    operands.insert(operands.end(), after.begin(), after.end());
    appendInstruction(section, op, operands);
}

std::vector<uint32_t> SpirvWriter::finish(uint32_t version) const
{
    // §2.3 헤더: magic, version, generator, bound, schema(0)
    std::vector<uint32_t> words = {kMagic, version, kGeneratorUnregistered, mNextId, 0};
    for (const auto &section : mSections) {
        words.insert(words.end(), section.begin(), section.end());
    }
    return words;
}

std::vector<uint32_t> buildEmptyComputeModule(uint32_t localX, uint32_t localY, uint32_t localZ)
{
    SpirvWriter writer;
    const uint32_t voidType = writer.newId();
    const uint32_t functionType = writer.newId();
    const uint32_t mainFunction = writer.newId();
    const uint32_t entryLabel = writer.newId();

    writer.emit(Section::Capabilities, Op::Capability, {static_cast<uint32_t>(Capability::Shader)});
    writer.emit(Section::MemoryModel, Op::MemoryModel,
                {static_cast<uint32_t>(AddressingModel::Logical), static_cast<uint32_t>(MemoryModel::GLSL450)});
    writer.emitWithString(Section::EntryPoints, Op::EntryPoint, {static_cast<uint32_t>(ExecutionModel::GLCompute), mainFunction},
                          "main");
    writer.emit(Section::ExecutionModes, Op::ExecutionMode,
                {mainFunction, static_cast<uint32_t>(ExecutionMode::LocalSize), localX, localY, localZ});
    writer.emitWithString(Section::DebugNames, Op::Name, {mainFunction}, "main");
    writer.emit(Section::TypesConstantsGlobals, Op::TypeVoid, {voidType});
    writer.emit(Section::TypesConstantsGlobals, Op::TypeFunction, {functionType, voidType});
    writer.emit(Section::Functions, Op::Function, {voidType, mainFunction, kFunctionControlNone, functionType});
    writer.emit(Section::Functions, Op::Label, {entryLabel});
    writer.emit(Section::Functions, Op::Return, {});
    writer.emit(Section::Functions, Op::FunctionEnd, {});
    return writer.finish();
}

}  // namespace vvair2spv::spv
