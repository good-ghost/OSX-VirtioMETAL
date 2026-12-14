// AIR 비트코드를 내부 표현으로 읽는다 (P12, WI-12.003, Q-20 A: LLVM 라이브러리로 읽음).
// LLVM 헤더는 AirReader.cpp에서만 쓴다. 이 헤더는 LLVM을 드러내지 않는다.
#pragma once

#include "air/BitcodeWrapper.hpp"
#include "ir/Ir.hpp"

#include <string>
#include <vector>

namespace vvair2spv::air {

enum class ReadStatus { Ok, InvalidInput, FunctionNotFound, Unsupported };

struct ReadResult {
    ReadStatus status = ReadStatus::InvalidInput;
    ir::Module module;
    std::string error;  // 실패 원인(영어). LLVM 오류 메시지를 담는다
};

// 파이프라인 서술자의 linkedFunctions로 온 함수(WI-29.010b). 셰이더는 "<이름>.MTL_VISIBLE_FN_REF"로 부른다(MA-137).
struct LinkedFunction {
    BitcodeSpan bitcode;
    std::string name;
};

// bitcode: extractBitcode가 돌려준 비트코드 구간. functionName은 !air.kernel에 있는 커널이어야 한다.
ReadResult readKernel(BitcodeSpan bitcode, const std::string &functionName, const std::vector<LinkedFunction> &linked = {});

// 커널·정점·조각 함수 가운데 functionName을 찾는다(!air.kernel, !air.vertex, !air.fragment, WI-15.004).
// 결과 module.kernel.stage가 종류다.
ReadResult readEntry(BitcodeSpan bitcode, const std::string &functionName, const std::vector<LinkedFunction> &linked = {});

namespace testing {
// 시험 전용: LLVM이 비트코드 파싱과 검증(verifyModule)을 마친 직후 부른다(무작위 입력 시험이 충돌 위치를 LLVM 파싱과 우리 코드로 나누는 데 씀,
// WI-12.007). 평소에는 nullptr이다.
extern void (*afterLlvmParse)();
}  // namespace testing

}  // namespace vvair2spv::air
