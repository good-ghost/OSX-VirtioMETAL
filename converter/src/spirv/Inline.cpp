// 함수 호출 인라인 (WI-17.001).
#include "spirv/Inline.hpp"

#include "spirv/Cfg.hpp"
#include "spirv/Structurizer.hpp"

#include <map>
#include <utility>
#include <set>
#include <string>
#include <vector>

namespace vvair2spv::spv {

namespace {

using cfg::CfgEditor;
using cfg::fail;
using cfg::kNone;

// 인라인 뒤 진입 함수의 명령 수 한도. QuartzCore UberShader(MA-68)는 내부 함수 55개, 비트코드 72 KB다. 이보다 크면 변환·
// 드라이버 컴파일 시간이 감시 한도(VVMetalConversionGuard 5초)를 넘을 수 있어 이유를 담은 오류로 끝낸다.
constexpr size_t kMaxInlinedInstructions = 1u << 18;

const ir::Function *findFunction(const ir::Module &module, const std::string &name)
{
    for (const ir::Function &function : module.functions) {
        if (function.name == name) {
            return &function;
        }
    }
    return nullptr;
}

struct CallSite {
    uint32_t block = kNone;
    uint32_t position = 0;
    uint32_t instruction = 0;
    std::string callee;
};

bool findCall(const ir::Module &module, const ir::Function &function, CallSite &site)
{
    for (uint32_t b = 0; b < function.blocks.size(); ++b) {
        const std::vector<uint32_t> &list = function.blocks[b].instructions;
        for (uint32_t i = 0; i < list.size(); ++i) {
            const ir::Instruction &instruction = function.instructions.at(list[i]);
            if (instruction.opcode == ir::Opcode::Call && findFunction(module, instruction.callee) != nullptr) {
                site = {b, i, list[i], instruction.callee};
                return true;
            }
        }
    }
    return false;
}

// 함수의 모든 명령에서 from 값을 to로 바꾼다.
void replaceUses(ir::Function &function, const ir::ValueRef &from, const ir::ValueRef &to)
{
    for (ir::Instruction &instruction : function.instructions) {
        for (ir::ValueRef &operand : instruction.operands) {
            if (operand == from) {
                operand = to;
            }
        }
    }
}

// caller의 호출 하나를 callee(이미 구조화한 함수)의 복제로 바꾼다.
void inlineOne(ir::Module &module, ir::Function &caller, const CallSite &site, const ir::Function &callee)
{
    CfgEditor editor(module, caller);
    const ir::Instruction call = caller.instructions.at(site.instruction);
    // 연결 함수(MTLLinkedFunctions)는 쓰지 않는 뒤쪽 인자를 선언에서 뺀 채 올 수 있다(MPSGraph가 합친 함수, MA-137). 남는 인자는 버린다.
    static const std::string kVisibleSuffix = ".MTL_VISIBLE_FN_REF";
    const bool linked = callee.name.size() > kVisibleSuffix.size() &&
                        callee.name.compare(callee.name.size() - kVisibleSuffix.size(), kVisibleSuffix.size(), kVisibleSuffix) == 0;
    if (call.operands.size() != callee.arguments.size() && !(linked && call.operands.size() > callee.arguments.size())) {
        fail("call to " + callee.name + " with " + std::to_string(call.operands.size()) + " arguments for " +
             std::to_string(callee.arguments.size()) + " parameters");
    }
    if (callee.blocks.empty()) {
        fail("call to " + callee.name + " without a body");
    }
    // 호출 뒤 명령을 새 블록으로 옮긴다. 다음 블록들의 phi에서 원래 블록은 새 블록이 된다.
    const uint32_t after = editor.newBlock();
    {
        std::vector<uint32_t> &list = caller.blocks[site.block].instructions;
        caller.blocks[after].instructions.assign(list.begin() + site.position + 1, list.end());
        list.resize(site.position);
    }
    for (uint32_t successor : cfg::successorsOf(caller, after)) {
        editor.renamePhiPredecessor(successor, site.block, after);
    }
    // 호출된 함수의 블록·명령을 복제한다.
    std::vector<uint32_t> blockMap(callee.blocks.size());
    for (uint32_t b = 0; b < callee.blocks.size(); ++b) {
        blockMap[b] = editor.newBlock();
    }
    std::vector<uint32_t> instructionMap(callee.instructions.size(), kNone);
    for (uint32_t b = 0; b < callee.blocks.size(); ++b) {
        for (uint32_t index : callee.blocks[b].instructions) {
            instructionMap[index] = editor.addInstruction(callee.instructions.at(index));
            caller.blocks[blockMap[b]].instructions.push_back(instructionMap[index]);
        }
    }
    auto remap = [&](ir::ValueRef value) {
        if (value.kind == ir::ValueKind::Argument) {
            return call.operands.at(value.index);
        }
        if (value.kind == ir::ValueKind::Instruction) {
            if (instructionMap.at(value.index) == kNone) {
                fail("instruction outside a block in " + callee.name);
            }
            value.index = instructionMap[value.index];
        }
        return value;
    };
    std::vector<std::pair<ir::ValueRef, uint32_t>> returned;
    for (uint32_t b = 0; b < callee.blocks.size(); ++b) {
        for (uint32_t index : caller.blocks[blockMap[b]].instructions) {
            ir::Instruction &copy = caller.instructions[index];
            for (ir::ValueRef &operand : copy.operands) {
                operand = remap(operand);
            }
            for (uint32_t &target : copy.blocks) {
                target = blockMap.at(target);
            }
            if (copy.opcode == ir::Opcode::Ret) {
                if (!copy.operands.empty()) {
                    returned.push_back({copy.operands[0], blockMap[b]});
                }
                copy.opcode = ir::Opcode::Br;
                copy.opcodeName = "br";
                copy.operands.clear();
                copy.blocks = {after};
            }
        }
    }
    editor.appendBranch(site.block, blockMap[0]);
    // 반환 값: ret가 하나면 그 값, 여럿이면 이어지는 블록의 phi(구조화한 함수는 ret가 하나다).
    const ir::ValueRef callResult = {ir::ValueKind::Instruction, site.instruction};
    if (!returned.empty()) {
        const ir::ValueRef value = returned.size() == 1 ? returned[0].first : editor.prependPhi(after, call.type, returned);
        replaceUses(caller, callResult, value);
    }
}

// 호출된 함수를 먼저 자기 안의 호출까지 인라인하고 혼자 구조화한 뒤(반환 모으기, 작은 꼬리 복제 등, CfgRewrite.hpp)
// 호출 지점에 넣는다. 구조화한 함수는 입구 하나·출구(ret) 하나인 구조화된 영역이라 호출한 쪽에 넣어도 구조가 깨지지 않는다.
// 먼저 구조화하지 않으면 호출된 함수의 이른 반환이 호출한 쪽의 나머지 전체로 가는 분기가 되어 꼬리 복제가 너무 커진다
// (QuartzCore UberShader Xgc에서 확인, MA-69).
class Inliner {
public:
    explicit Inliner(ir::Module &module) : mModule(module) {}

    void inlineAll(ir::Function &function, size_t limit)
    {
        CallSite site;
        while (findCall(mModule, function, site)) {
            const ir::Function &callee = prepared(site.callee);
            inlineOne(mModule, function, site, callee);
            if (function.instructions.size() > limit) {
                fail("inlining " + site.callee + " makes " + function.name + " larger than " + std::to_string(limit) + " instructions");
            }
        }
    }

private:
    const ir::Function &prepared(const std::string &name)
    {
        const auto found = mPrepared.find(name);
        if (found != mPrepared.end()) {
            return found->second;
        }
        if (!mInProgress.insert(name).second) {
            fail("recursive call to " + name);
        }
        ir::Function function = *findFunction(mModule, name);
        inlineAll(function, kMaxInlinedInstructions);
        structureAlone(function);
        mInProgress.erase(name);
        return mPrepared.emplace(name, std::move(function)).first->second;
    }

    // structurize는 module.kernel을 고쳐 쓰므로 잠시 바꿔 끼운다. 구조 정보는 버리고 고쳐 쓴 흐름만 남긴다
    // (호출한 쪽을 인라인한 뒤 다시 구조화한다).
    void structureAlone(ir::Function &function)
    {
        std::swap(mModule.kernel, function);
        const StructureResult result = structurize(mModule);
        std::swap(mModule.kernel, function);
        if (!result.ok) {
            fail("in function " + function.name + ": " + result.error);
        }
    }

    ir::Module &mModule;
    std::map<std::string, ir::Function> mPrepared;
    std::set<std::string> mInProgress;
};

}  // namespace

void inlineCalls(ir::Module &module)
{
    if (module.functions.empty()) {
        return;
    }
    Inliner(module).inlineAll(module.kernel, kMaxInlinedInstructions);
}

}  // namespace vvair2spv::spv
