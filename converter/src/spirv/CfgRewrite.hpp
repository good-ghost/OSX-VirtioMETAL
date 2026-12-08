// 구조화 전 흐름 그래프 재작성 (WI-16.002, REQ-118, METAL-ANALYSIS MA-64·65).
//
// Metal 컴파일러가 만든 LLVM 흐름에는 SPIR-V 구조화 제어 흐름(사양 §2.11)으로 바로 옮길 수 없는 모양이 있다:
// 이른 반환, 출구가 여럿인 반복문(break와 return이 섞임), 짧은 회로 `a || b`처럼 한 블록에 두 구문 안에서 들어오는 흐름,
// 반복문 안 조건문 갈래 안의 break. 구조화(Structurizer) 전에, 또는 구조화가 알려 준 곳에, 의미를 바꾸지 않고 다음처럼 고쳐 쓴다.
//   - normalize: 같은 블록에서 온 phi 항목 중복 제거, unreachable로 끝나는 갈래 정리, 반환을 블록 하나로 모음,
//     반복문 출구를 선택 값(phi)과 분배 블록으로 하나로 모음(안쪽 반복문부터), SSA 복구.
//   - duplicateRegion: 블록 target이 지배하는 블록들을 복제해 sources의 target 간선만 복제본으로 보낸다(꼬리 복제).
//   - joinSharedTarget: 꼬리가 클 때, target과 그 구문의 합류로 가는 간선을 모음 블록 하나로 모아 표시 값으로 나눈다.
//   - collectBreaks: 반복문 안의 break 간선을 continue 블록 앞의 모음 블록으로 돌리고, 그 블록이 표시 값으로
//     반복문을 나가거나 continue로 간다.
//   - repairSsa: 흐름을 바꾼 뒤 정의가 사용을 지배하지 않게 된 값에 phi를 넣는다(정의가 없는 경로는 undef).
// 모두 실패하면 cfg::CfgError(이유)를 던진다.
#pragma once

#include "ir/Ir.hpp"

#include <cstdint>
#include <vector>

namespace vvair2spv::spv::cfg {

void normalize(ir::Module &module);
void duplicateRegion(ir::Module &module, const std::vector<uint32_t> &sources, uint32_t target);
// 공유 꼬리가 작으면 duplicateRegion, 크면 joinSharedTarget(모음 블록과 표시 값)으로 고친다(WI-17.001).
void resolveSharedTarget(ir::Module &module, const std::vector<uint32_t> &sources, uint32_t target);
void joinSharedTarget(ir::Module &module, uint32_t target);
void collectBreaks(ir::Module &module, uint32_t header);
void repairSsa(ir::Module &module);

}  // namespace vvair2spv::spv::cfg
