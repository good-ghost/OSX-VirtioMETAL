// 함수 호출 인라인 (WI-17.001, REQ-118, METAL-ANALYSIS MA-68).
//
// Metal 컴파일러는 대부분의 함수를 인라인하지만, noinline 함수(QuartzCore UberShader의 apply_color_opcode_noinline 등)와
// 크기가 큰 함수는 호출로 남긴다. SPIR-V로 함수를 따로 내보내면 포인터 인자(버퍼·텍스처·지역 변수)를 함수 경계 너머로
// 추적해야 하므로, 생성 전에 IR 단계에서 모든 호출을 진입 함수 안으로 인라인한다(LLVM 라이브러리를 더하지 않음).
//
// 호출 지점에서 블록을 나누고, 호출된 함수의 블록·명령을 복제해 인자를 실제 값으로 바꾸고, ret는 이어지는 블록으로 가는 분기와
// 반환 값 phi로 바꾼다. 호출된 함수 안의 호출도 같은 방식으로 풀린다. 재귀 호출, 진입 함수 크기 한도 초과는
// cfg::CfgError(이유)로 끝난다. module.functions에 없는 함수 호출(@air.* 등)은 그대로 둔다.
#pragma once

#include "ir/Ir.hpp"

namespace vvair2spv::spv {

void inlineCalls(ir::Module &module);

}  // namespace vvair2spv::spv
