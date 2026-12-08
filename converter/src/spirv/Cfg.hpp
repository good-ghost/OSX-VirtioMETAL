// 흐름 그래프 분석과 편집 (구조화 단계 공용, P12 WI-12.005에서 나눔, WI-16.002).
//
// 구조화(Structurizer)와 구조화 전 재작성(CfgRewrite)이 함께 쓴다. 분석은 지배자·후지배자·역후위 순서이고, 편집은
// 블록·명령·상수를 더하고 간선을 바꾸는 작은 연산이다. 편집 뒤에는 분석을 다시 계산한다(셰이더는 블록이 수십~수백 개라
// 충분히 빠름).
#pragma once

#include "ir/Ir.hpp"

#include <cstdint>
#include <set>
#include <string>
#include <vector>

namespace vvair2spv::spv::cfg {

constexpr uint32_t kNone = UINT32_MAX;

// 구조화할 수 없거나 망가진 흐름. message는 사용자에게 보이는 이유(REQ-101).
struct CfgError {
    std::string message;
};

[[noreturn]] void fail(const std::string &message);

struct Analysis {
    std::vector<std::vector<uint32_t>> successors;    // 중복 없는 다음 블록
    std::vector<std::vector<uint32_t>> predecessors;  // 도달 가능한 블록에서 오는 간선만, 중복 없음
    std::vector<uint32_t> rpo;                         // 입구에서 도달 가능한 블록의 역후위 순서
    std::vector<uint32_t> rpoIndex;                    // 블록 → rpo 위치(도달 불가면 kNone)
    std::vector<uint32_t> idom;                        // 직접 지배자(입구는 자기 자신, 도달 불가면 kNone)
    std::vector<uint32_t> ipdom;                       // 직접 후지배자(가상 출구면 kNone)
    // 지배자 트리의 전위 순서와 각 블록의 전위·후위 번호(WI-17.001). dominates를 상수 시간에 보고, 한 블록이 지배하는
    // 블록들을 preorder의 연속 구간 [preIndex[b], preIndex[b] + subtreeSize[b])으로 훑는다(인라인한 큰 셰이더에서 필요).
    std::vector<uint32_t> preorder;
    std::vector<uint32_t> preIndex;
    std::vector<uint32_t> postIndex;
    std::vector<uint32_t> subtreeSize;

    bool reachable(uint32_t block) const { return rpoIndex.at(block) != kNone; }
    bool dominates(uint32_t dominator, uint32_t block) const;
    // dominator가 지배하는 블록(자신 포함)
    std::vector<uint32_t> dominated(uint32_t dominator) const;
};

// 블록의 다음 블록(종결 명령 Br·Switch·Ret·Unreachable, 중복 없음). 그 밖의 종결이면 CfgError.
std::vector<uint32_t> successorsOf(const ir::Function &function, uint32_t block);

// 끝나지 않는 반복문(출구에 닿지 못하는 블록)은 CfgError.
Analysis analyze(const ir::Function &function);

// 머리 블록으로 돌아오는 간선(뒤 간선)의 출발 블록에서 머리를 거치지 않고 거꾸로 닿는 블록 = 자연 반복문.
std::set<uint32_t> loopBody(const Analysis &analysis, uint32_t header);

// 역후위 순서에서 뒤로 가는 간선의 대상(반복문 머리). 지배하지 않는 머리로 가면 비가역 흐름으로 CfgError. rpo 순서.
std::vector<uint32_t> loopHeaders(const Analysis &analysis);

// 함수를 고치는 작은 연산들. 블록·명령 번호는 더하기만 하므로 이전 번호가 그대로 유효하다.
class CfgEditor {
public:
    CfgEditor(ir::Module &module, ir::Function &function) : mModule(module), mFunction(function) {}

    ir::Module &module() { return mModule; }
    ir::Function &function() { return mFunction; }

    uint32_t newBlock();
    uint32_t addInstruction(const ir::Instruction &instruction);
    ir::Instruction &terminator(uint32_t block);
    std::vector<uint32_t> phisOf(uint32_t block) const;

    ir::TypeId voidType();
    ir::TypeId boolType();
    ir::TypeId uintType();
    ir::ValueRef uintConstant(uint32_t value);
    ir::ValueRef boolConstant(bool value);
    ir::ValueRef undefConstant(ir::TypeId type);

    // 블록 끝에 종결 명령을 둔다(블록은 아직 종결 명령이 없어야 함).
    void appendBranch(uint32_t block, uint32_t target);
    void appendConditionalBranch(uint32_t block, ir::ValueRef condition, uint32_t ifTrue, uint32_t ifFalse);
    // 블록의 종결 명령 바로 앞에 명령을 넣고 결과 값을 돌려준다.
    ir::ValueRef insertBeforeTerminator(uint32_t block, const ir::Instruction &instruction);
    // 블록 맨 앞(다른 phi 앞)에 phi를 넣는다.
    ir::ValueRef prependPhi(uint32_t block, ir::TypeId type, const std::vector<std::pair<ir::ValueRef, uint32_t>> &incoming);

    // block의 종결 명령에서 from으로 가는 갈래를 모두 to로 바꾼다.
    void retarget(uint32_t block, uint32_t from, uint32_t to);
    // target의 phi에서 from 블록이 주던 항목의 블록을 to로 바꾼다.
    void renamePhiPredecessor(uint32_t target, uint32_t from, uint32_t to);

    // from 블록들의 target 간선을 새 블록 F로 돌리고 F → target을 만든다. target의 phi에서 from이 주던 값은 F로 모은다
    // (값이 하나면 그대로, 여럿이면 F에 새 phi를 둔다). F를 돌려준다.
    uint32_t forwarder(uint32_t target, const std::vector<uint32_t> &from);

    // 값 참조가 가리키는 명령 번호(명령 결과가 아니면 kNone).
    static uint32_t instructionOf(const ir::ValueRef &value)
    {
        return value.kind == ir::ValueKind::Instruction ? value.index : kNone;
    }

private:
    ir::Module &mModule;
    ir::Function &mFunction;
};

}  // namespace vvair2spv::spv::cfg
