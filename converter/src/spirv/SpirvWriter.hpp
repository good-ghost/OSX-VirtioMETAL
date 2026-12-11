// SPIR-V 모듈 기록기 (P12, WI-12.001).
// 사양 §2.4 "Logical Layout of a Module"의 절 순서대로 명령을 모았다가 한 번에 워드 배열로 낸다.
// 명령 인코딩(§2.3): 첫 워드 = (워드 수 << 16) | opcode. 문자열 리터럴은 UTF-8 + NUL을 4바이트 단위로 0 채움.
#pragma once

#include "spirv/Spirv.hpp"

#include <cstdint>
#include <initializer_list>
#include <string_view>
#include <vector>

namespace vvair2spv::spv {

// 모듈의 논리 절(§2.4). 순서가 곧 출력 순서다.
enum class Section {
    Capabilities,
    Extensions,
    ExtInstImports,
    MemoryModel,
    EntryPoints,
    ExecutionModes,
    DebugNames,
    Annotations,
    TypesConstantsGlobals,
    Functions,
    // 진입 함수 뒤에 두는 보조 함수(실수 원자 연산의 비교 교환 반복, WI-27.002). 진입 함수를 만드는 중에도 따로 쌓는다.
    HelperFunctions,
    Count,
};

class SpirvWriter {
public:
    // 새 결과 id를 받는다. id는 1부터이고 bound는 마지막 id + 1이다(§2.3).
    uint32_t newId();

    // operands: 결과 타입·결과 id를 포함한 피연산자 워드 전체(opcode 워드 제외).
    void emit(Section section, Op op, std::initializer_list<uint32_t> operands);

    // 피연산자 수가 실행 중에 정해지는 명령(OpTypeStruct, OpConstantComposite 등).
    void emitWords(Section section, Op op, const std::vector<uint32_t> &operands);

    // 피연산자 중간에 문자열 리터럴이 들어가는 명령(OpName, OpEntryPoint 등).
    // before + 문자열 + after 순서로 인코딩한다.
    void emitWithString(Section section, Op op, std::initializer_list<uint32_t> before, std::string_view text,
                        std::initializer_list<uint32_t> after = {});

    // 헤더(§2.3) + 절 순서대로 이어 붙인 워드 배열.
    std::vector<uint32_t> finish(uint32_t version = kVersion1_5) const;

    // 문자열 리터럴 인코딩(시험용으로 공개). NUL 종단을 포함해 4바이트 단위로 채운다.
    static std::vector<uint32_t> encodeString(std::string_view text);

private:
    void appendInstruction(Section section, Op op, const std::vector<uint32_t> &operands);

    std::vector<uint32_t> mSections[static_cast<int>(Section::Count)];
    uint32_t mNextId = 1;
};

// 시험 하네스용 최소 compute 모듈: 빈 main, LocalSize x y z. spirv-val이 받아야 한다.
std::vector<uint32_t> buildEmptyComputeModule(uint32_t localX, uint32_t localY, uint32_t localZ);

}  // namespace vvair2spv::spv
