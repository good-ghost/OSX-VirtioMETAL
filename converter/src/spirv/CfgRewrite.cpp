// 구조화 전 흐름 그래프 재작성 (WI-16.002).
#include "spirv/CfgRewrite.hpp"

#include "spirv/Cfg.hpp"

#include <algorithm>
#include <map>
#include <set>

namespace vvair2spv::spv::cfg {

namespace {

// 복제 한 번에 허용하는 명령 수. 셰이더의 꼬리는 보통 수십 명령이다. 더 크면 복제 대신 오류로 끝낸다.
constexpr size_t kMaxDuplicatedInstructions = 4096;
// 이보다 큰 공유 꼬리는 복제하지 않고 모음 블록(joinSharedTarget)으로 고친다. 작은 꼬리는 복제가 흐름을 덜 바꾼다
// (WI-16.002의 결과를 그대로 두려고 경계를 둠). 인라인한 UberShader의 짧은 회로 본문은 4천 명령이 넘었다(MA-69).
constexpr size_t kPreferDuplicationInstructions = 256;

bool isPointer(const ir::Module &module, ir::TypeId type)
{
    return module.types.at(type).kind == ir::TypeKind::Pointer;
}

ir::Instruction makeCompare(CfgEditor &editor, ir::ValueRef left, ir::ValueRef right)
{
    ir::Instruction compare;
    compare.opcode = ir::Opcode::ICmp;
    compare.predicate = ir::Predicate::IcmpEq;
    compare.type = editor.boolType();
    compare.operands = {left, right};
    compare.opcodeName = "icmp";
    return compare;
}

ir::Instruction makeSelect(ir::TypeId type, ir::ValueRef condition, ir::ValueRef ifTrue, ir::ValueRef ifFalse)
{
    ir::Instruction select;
    select.opcode = ir::Opcode::Select;
    select.type = type;
    select.operands = {condition, ifTrue, ifFalse};
    select.opcodeName = "select";
    return select;
}

// 같은 블록에서 온 phi 항목은 첫 것만 남긴다. LLVM은 같은 앞 블록에서 두 간선(switch의 두 경우가 같은 대상 등)이 오면
// 간선마다 항목을 두지만, SPIR-V OpPhi는 앞 블록마다 하나여야 한다(값은 같음).
void dedupePhiEntries(ir::Function &function)
{
    for (ir::Instruction &instruction : function.instructions) {
        if (instruction.opcode != ir::Opcode::Phi) {
            continue;
        }
        std::set<uint32_t> seen;
        ir::Instruction kept = instruction;
        kept.operands.clear();
        kept.blocks.clear();
        for (size_t i = 0; i < instruction.blocks.size(); ++i) {
            if (seen.insert(instruction.blocks[i]).second) {
                kept.operands.push_back(instruction.operands.at(i));
                kept.blocks.push_back(instruction.blocks[i]);
            }
        }
        instruction = kept;
    }
}

bool endsWithUnreachable(CfgEditor &editor, uint32_t block)
{
    return editor.terminator(block).opcode == ir::Opcode::Unreachable;
}

// unreachable로 끝나는 블록으로 가는 갈래는 정의되지 않은 동작이므로 다른 갈래로 바꾼다. switch의 기본 대상이
// unreachable인 모양(Metal 컴파일러가 모든 경우를 다룬 switch에 넣음)을 구조화할 수 있게 한다.
void pruneUnreachableEdges(CfgEditor &editor)
{
    ir::Function &function = editor.function();
    for (uint32_t b = 0; b < function.blocks.size(); ++b) {
        if (function.blocks[b].instructions.empty()) {
            continue;
        }
        ir::Instruction &term = editor.terminator(b);
        if (term.opcode != ir::Opcode::Br && term.opcode != ir::Opcode::Switch) {
            continue;
        }
        uint32_t alive = kNone;
        for (uint32_t target : term.blocks) {
            if (!endsWithUnreachable(editor, target)) {
                alive = target;
                break;
            }
        }
        if (alive == kNone) {
            continue;
        }
        if (term.opcode == ir::Opcode::Br && term.blocks.size() == 2) {
            if (endsWithUnreachable(editor, term.blocks[0]) || endsWithUnreachable(editor, term.blocks[1])) {
                term.blocks = {alive};
                term.operands.clear();
            }
        } else if (term.opcode == ir::Opcode::Switch) {
            for (uint32_t &target : term.blocks) {
                if (endsWithUnreachable(editor, target)) {
                    target = alive;
                }
            }
        }
    }
}

// ret 블록이 여럿이면 새 블록 하나로 모은다(반환 값은 phi). 이른 반환이 있는 조건문도 합류 블록을 갖게 된다.
void unifyReturns(CfgEditor &editor)
{
    ir::Function &function = editor.function();
    const Analysis a = analyze(function);
    std::vector<uint32_t> returns;
    for (uint32_t b : a.rpo) {
        if (editor.terminator(b).opcode == ir::Opcode::Ret) {
            returns.push_back(b);
        }
    }
    if (returns.size() <= 1) {
        return;
    }
    const uint32_t unified = editor.newBlock();
    const bool hasValue = !editor.terminator(returns.front()).operands.empty();
    std::vector<std::pair<ir::ValueRef, uint32_t>> incoming;
    for (uint32_t b : returns) {
        ir::Instruction &term = editor.terminator(b);
        if (term.operands.empty() == hasValue) {
            fail("returns with and without a value");
        }
        if (hasValue) {
            incoming.push_back({term.operands[0], b});
        }
        term.opcode = ir::Opcode::Br;
        term.opcodeName = "br";
        term.operands.clear();
        term.blocks = {unified};
    }
    ir::Instruction ret;
    ret.opcode = ir::Opcode::Ret;
    ret.type = editor.voidType();
    ret.opcodeName = "ret";
    if (hasValue) {
        ret.operands = {editor.prependPhi(unified, function.returnType, incoming)};
    }
    function.blocks[unified].instructions.push_back(editor.addInstruction(ret));
}

// 반복문 header의 출구 대상이 여럿이면 새 블록 E 하나로 모은다. E의 phi(선택 값)가 원래 대상을 기억하고, E 뒤의 분배
// 블록들이 선택 값을 비교해 원래 대상으로 간다. 대상의 phi 값은 E에서 모아 분배 블록에서 넘긴다. 바꿨으면 true.
bool unifyLoopExits(CfgEditor &editor, const Analysis &a, uint32_t header)
{
    ir::Function &function = editor.function();
    const std::set<uint32_t> body = loopBody(a, header);
    std::vector<uint32_t> targets;
    std::vector<uint32_t> exiting;
    for (uint32_t b : body) {
        for (uint32_t s : a.successors[b]) {
            if (body.count(s) != 0) {
                continue;
            }
            if (std::find(targets.begin(), targets.end(), s) == targets.end()) {
                targets.push_back(s);
            }
            if (std::find(exiting.begin(), exiting.end(), b) == exiting.end()) {
                exiting.push_back(b);
            }
        }
    }
    if (targets.size() <= 1) {
        return false;
    }
    std::sort(targets.begin(), targets.end(), [&](uint32_t x, uint32_t y) { return a.rpoIndex[x] < a.rpoIndex[y]; });
    std::map<uint32_t, uint32_t> selectorOf;  // 대상 → 선택 값
    for (uint32_t i = 0; i < targets.size(); ++i) {
        selectorOf[targets[i]] = i;
    }
    // 대상의 phi에서 반복문 안 블록이 주던 값(대상, phi) → [(블록, 값)]
    std::map<uint32_t, std::vector<std::pair<uint32_t, ir::ValueRef>>> movedValues;
    for (uint32_t t : targets) {
        for (uint32_t phiIndex : editor.phisOf(t)) {
            ir::Instruction &phi = function.instructions[phiIndex];
            ir::Instruction kept = phi;
            kept.operands.clear();
            kept.blocks.clear();
            for (size_t i = 0; i < phi.blocks.size(); ++i) {
                if (body.count(phi.blocks[i]) != 0) {
                    movedValues[phiIndex].push_back({phi.blocks[i], phi.operands[i]});
                } else {
                    kept.operands.push_back(phi.operands[i]);
                    kept.blocks.push_back(phi.blocks[i]);
                }
            }
            phi = kept;
        }
    }

    const uint32_t exitBlock = editor.newBlock();
    std::vector<std::pair<ir::ValueRef, uint32_t>> selectorIncoming;
    for (uint32_t b : exiting) {
        ir::Instruction &term = editor.terminator(b);
        std::vector<uint32_t> outside;
        for (uint32_t s : term.blocks) {
            if (body.count(s) == 0 && std::find(outside.begin(), outside.end(), s) == outside.end()) {
                outside.push_back(s);
            }
        }
        if (outside.size() == 1) {
            selectorIncoming.push_back({editor.uintConstant(selectorOf[outside[0]]), b});
            editor.retarget(b, outside[0], exitBlock);
        } else if (term.opcode == ir::Opcode::Br && outside.size() == 2) {
            // 두 갈래 모두 다른 출구: 조건으로 선택 값을 고르고 E로 간다.
            const ir::ValueRef condition = term.operands.at(0);
            const ir::ValueRef ifTrue = editor.uintConstant(selectorOf[term.blocks[0]]);
            const ir::ValueRef ifFalse = editor.uintConstant(selectorOf[term.blocks[1]]);
            const ir::ValueRef chosen = editor.insertBeforeTerminator(b, makeSelect(editor.uintType(), condition, ifTrue, ifFalse));
            ir::Instruction &branch = editor.terminator(b);
            branch.operands.clear();
            branch.blocks = {exitBlock};
            selectorIncoming.push_back({chosen, b});
        } else {
            fail("loop exit through a switch with several exit targets");
        }
    }
    const ir::ValueRef selector = editor.prependPhi(exitBlock, editor.uintType(), selectorIncoming);

    // 분배: E → (선택 값 == 0 ? 대상0 : D1), D1 → (== 1 ? 대상1 : D2) …, 마지막 분배 블록은 남은 두 대상으로 간다.
    std::map<uint32_t, uint32_t> dispatcherOf;  // 대상 → 그 대상으로 가는 분배 블록
    uint32_t current = exitBlock;
    for (uint32_t i = 0; i + 1 < targets.size(); ++i) {
        const bool last = i + 2 == targets.size();
        const uint32_t next = last ? targets[i + 1] : editor.newBlock();
        const uint32_t compare = editor.addInstruction(makeCompare(editor, selector, editor.uintConstant(i)));
        function.blocks[current].instructions.push_back(compare);
        const ir::ValueRef equal = {ir::ValueKind::Instruction, compare};
        editor.appendConditionalBranch(current, equal, targets[i], next);
        dispatcherOf[targets[i]] = current;
        if (last) {
            dispatcherOf[targets[i + 1]] = current;
        }
        current = next;
    }
    // 대상 phi의 값: 들어오던 값이 모두 같으면 그 값, 아니면 E에 phi를 두어 모은다(이 대상으로 오지 않는 앞 블록은 undef).
    for (const auto &[phiIndex, values] : movedValues) {
        const ir::Instruction phi = function.instructions[phiIndex];
        uint32_t target = kNone;
        for (uint32_t t : targets) {
            const std::vector<uint32_t> phis = editor.phisOf(t);
            if (std::find(phis.begin(), phis.end(), phiIndex) != phis.end()) {
                target = t;
            }
        }
        ir::ValueRef incoming = values.front().second;
        const bool same = std::all_of(values.begin(), values.end(), [&](const auto &v) { return v.second == incoming; });
        if (!same) {
            std::vector<std::pair<ir::ValueRef, uint32_t>> gathered;
            const ir::ValueRef undef = editor.undefConstant(phi.type);
            for (const auto &[selectorValue, from] : selectorIncoming) {
                (void)selectorValue;
                ir::ValueRef chosen = undef;
                for (const auto &[block, v] : values) {
                    if (block == from) {
                        chosen = v;
                    }
                }
                gathered.push_back({chosen, from});
            }
            incoming = editor.prependPhi(exitBlock, phi.type, gathered);
        }
        ir::Instruction &updated = function.instructions[phiIndex];
        updated.operands.push_back(incoming);
        updated.blocks.push_back(dispatcherOf.at(target));
    }
    return true;
}

void unifyAllLoopExits(CfgEditor &editor)
{
    // 안쪽 반복문부터(머리의 역후위 순서가 뒤인 것부터). 바꾸면 흐름이 달라지므로 처음부터 다시 본다.
    // 분석 하나로 모든 반복문을 보고, 바꾼 때만 다시 분석한다.
    for (bool changed = true; changed;) {
        changed = false;
        const Analysis a = analyze(editor.function());
        std::vector<uint32_t> headers = loopHeaders(a);
        std::reverse(headers.begin(), headers.end());
        for (uint32_t header : headers) {
            if (unifyLoopExits(editor, a, header)) {
                changed = true;
                break;
            }
        }
    }
}

// 지배 경계(Cooper·Harvey·Kennedy): 앞 블록이 둘 이상인 블록 b에 대해 각 앞 블록에서 idom(b)까지 올라가며 b를 넣는다.
std::vector<std::set<uint32_t>> dominanceFrontiers(const Analysis &a)
{
    std::vector<std::set<uint32_t>> frontiers(a.successors.size());
    for (uint32_t b : a.rpo) {
        if (a.predecessors[b].size() < 2) {
            continue;
        }
        for (uint32_t p : a.predecessors[b]) {
            for (uint32_t runner = p; runner != a.idom[b]; runner = a.idom[runner]) {
                frontiers[runner].insert(b);
                if (runner == 0) {
                    break;
                }
            }
        }
    }
    return frontiers;
}

struct Location {
    uint32_t block = kNone;
    uint32_t position = 0;
};

std::vector<Location> instructionLocations(const ir::Function &function)
{
    std::vector<Location> where(function.instructions.size());
    for (uint32_t b = 0; b < function.blocks.size(); ++b) {
        const std::vector<uint32_t> &list = function.blocks[b].instructions;
        for (uint32_t i = 0; i < list.size(); ++i) {
            where.at(list[i]) = {b, i};
        }
    }
    return where;
}

// 값 하나(정의 블록 D)를 고친다: D의 반복 지배 경계에 phi를 두고, 모든 사용을 그 지점에 닿는 정의로 바꾼다.
void repairValue(CfgEditor &editor, const Analysis &a, const std::vector<std::set<uint32_t>> &frontiers, uint32_t value,
                 uint32_t defBlock)
{
    ir::Function &function = editor.function();
    const ir::TypeId type = function.instructions.at(value).type;
    if (isPointer(editor.module(), type)) {
        fail("a pointer value is used across restructured control flow");
    }
    std::set<uint32_t> phiBlocks;
    std::vector<uint32_t> work = {defBlock};
    while (!work.empty()) {
        const uint32_t b = work.back();
        work.pop_back();
        for (uint32_t f : frontiers[b]) {
            if (f != defBlock && phiBlocks.insert(f).second) {
                work.push_back(f);
            }
        }
    }
    const ir::ValueRef original = {ir::ValueKind::Instruction, value};
    const ir::ValueRef undef = editor.undefConstant(type);
    std::map<uint32_t, ir::ValueRef> phiOf;
    for (uint32_t b : phiBlocks) {
        phiOf[b] = editor.prependPhi(b, type, {});
    }
    auto reaching = [&](uint32_t block) {
        for (uint32_t b = block;; b = a.idom[b]) {
            if (b == defBlock) {
                return original;
            }
            const auto found = phiOf.find(b);
            if (found != phiOf.end()) {
                return found->second;
            }
            if (b == 0) {
                return undef;
            }
        }
    };
    for (const auto &[b, phi] : phiOf) {
        ir::Instruction &instruction = function.instructions[phi.index];
        for (uint32_t p : a.predecessors[b]) {
            instruction.operands.push_back(reaching(p));
            instruction.blocks.push_back(p);
        }
    }
    std::set<uint32_t> inserted;
    for (const auto &entry : phiOf) {
        inserted.insert(entry.second.index);
    }
    for (uint32_t b : a.rpo) {
        for (uint32_t index : function.blocks[b].instructions) {
            if (inserted.count(index) != 0) {
                continue;
            }
            ir::Instruction &user = function.instructions[index];
            for (size_t i = 0; i < user.operands.size(); ++i) {
                if (!(user.operands[i] == original)) {
                    continue;
                }
                if (user.opcode == ir::Opcode::Phi) {
                    if (a.reachable(user.blocks.at(i))) {
                        user.operands[i] = reaching(user.blocks[i]);
                    }
                } else if (b != defBlock) {
                    user.operands[i] = reaching(b);
                }
            }
        }
    }
}

}  // namespace

void repairSsa(ir::Module &module)
{
    CfgEditor editor(module, module.kernel);
    ir::Function &function = module.kernel;
    const Analysis a = analyze(function);
    const std::vector<Location> where = instructionLocations(function);
    std::set<uint32_t> broken;
    for (uint32_t b : a.rpo) {
        const std::vector<uint32_t> &list = function.blocks[b].instructions;
        for (uint32_t position = 0; position < list.size(); ++position) {
            const ir::Instruction &user = function.instructions[list[position]];
            for (size_t i = 0; i < user.operands.size(); ++i) {
                const uint32_t def = CfgEditor::instructionOf(user.operands[i]);
                if (def == kNone || where.at(def).block == kNone || !a.reachable(where[def].block)) {
                    continue;
                }
                const Location &d = where[def];
                bool ok = false;
                if (user.opcode == ir::Opcode::Phi) {
                    const uint32_t from = user.blocks.at(i);
                    ok = !a.reachable(from) || a.dominates(d.block, from);
                } else if (d.block == b) {
                    ok = d.position < position;
                } else {
                    ok = a.dominates(d.block, b);
                }
                if (!ok) {
                    broken.insert(def);
                }
            }
        }
    }
    if (broken.empty()) {
        return;
    }
    const std::vector<std::set<uint32_t>> frontiers = dominanceFrontiers(a);
    for (uint32_t value : broken) {
        repairValue(editor, a, frontiers, value, where[value].block);
    }
}

void normalize(ir::Module &module)
{
    CfgEditor editor(module, module.kernel);
    dedupePhiEntries(module.kernel);
    pruneUnreachableEdges(editor);
    unifyReturns(editor);
    unifyAllLoopExits(editor);
    repairSsa(module);
}

void duplicateRegion(ir::Module &module, const std::vector<uint32_t> &sources, uint32_t target)
{
    CfgEditor editor(module, module.kernel);
    ir::Function &function = module.kernel;
    const Analysis a = analyze(function);
    if (target == 0 || !a.reachable(target)) {
        fail("cannot duplicate the entry block or an unreachable block");
    }
    std::vector<uint32_t> region;
    size_t size = 0;
    for (uint32_t b : a.rpo) {
        if (a.dominates(target, b)) {
            region.push_back(b);
            size += function.blocks[b].instructions.size();
        }
    }
    for (uint32_t source : sources) {
        if (std::find(region.begin(), region.end(), source) != region.end()) {
            fail("cannot duplicate a region for an edge from inside it");
        }
    }
    if (size > kMaxDuplicatedInstructions) {
        fail("unstructured control flow whose shared tail is too large to duplicate (" + std::to_string(size) + " instructions)");
    }
    std::map<uint32_t, uint32_t> blockMap;
    std::map<uint32_t, uint32_t> instructionMap;
    for (uint32_t b : region) {
        blockMap[b] = editor.newBlock();
    }
    for (uint32_t b : region) {
        const std::vector<uint32_t> list = function.blocks[b].instructions;
        for (uint32_t index : list) {
            const uint32_t copy = editor.addInstruction(function.instructions[index]);
            instructionMap[index] = copy;
            function.blocks[blockMap[b]].instructions.push_back(copy);
        }
    }
    const std::set<uint32_t> sourceSet(sources.begin(), sources.end());
    auto remapValue = [&](ir::ValueRef value) {
        const uint32_t def = CfgEditor::instructionOf(value);
        if (def != kNone) {
            const auto found = instructionMap.find(def);
            if (found != instructionMap.end()) {
                value.index = found->second;
            }
        }
        return value;
    };
    for (const auto &[original, copy] : instructionMap) {
        ir::Instruction &instruction = function.instructions[copy];
        for (ir::ValueRef &operand : instruction.operands) {
            operand = remapValue(operand);
        }
        if (instruction.opcode == ir::Opcode::Phi) {
            // 복제한 target의 phi는 sources에서 오는 항목만, 나머지 블록의 phi는 영역 안 앞 블록(복제본)의 항목만 남는다.
            ir::Instruction kept = instruction;
            kept.operands.clear();
            kept.blocks.clear();
            const bool isTargetPhi = std::find(function.blocks[blockMap[target]].instructions.begin(),
                                               function.blocks[blockMap[target]].instructions.end(),
                                               copy) != function.blocks[blockMap[target]].instructions.end();
            for (size_t i = 0; i < instruction.blocks.size(); ++i) {
                const uint32_t from = instruction.blocks[i];
                const auto mapped = blockMap.find(from);
                if (isTargetPhi && mapped == blockMap.end()) {
                    if (sourceSet.count(from) != 0) {
                        kept.operands.push_back(instruction.operands[i]);
                        kept.blocks.push_back(from);
                    }
                } else if (mapped != blockMap.end()) {
                    kept.operands.push_back(instruction.operands[i]);
                    kept.blocks.push_back(mapped->second);
                }
            }
            instruction = kept;
        } else {
            for (uint32_t &successor : instruction.blocks) {
                const auto mapped = blockMap.find(successor);
                if (mapped != blockMap.end()) {
                    successor = mapped->second;
                }
            }
        }
    }
    // 영역 밖 대상의 phi: 영역 안 블록이 주던 항목마다 복제본에서 오는 항목을 더한다.
    const std::set<uint32_t> regionSet(region.begin(), region.end());
    std::set<uint32_t> outsideTargets;
    for (uint32_t b : region) {
        for (uint32_t s : a.successors[b]) {
            if (regionSet.count(s) == 0) {
                outsideTargets.insert(s);
            }
        }
    }
    for (uint32_t t : outsideTargets) {
        for (uint32_t phiIndex : editor.phisOf(t)) {
            ir::Instruction &phi = function.instructions[phiIndex];
            const size_t count = phi.blocks.size();
            for (size_t i = 0; i < count; ++i) {
                const auto mapped = blockMap.find(phi.blocks[i]);
                if (mapped != blockMap.end()) {
                    phi.operands.push_back(remapValue(phi.operands[i]));
                    phi.blocks.push_back(mapped->second);
                }
            }
        }
    }
    // 원래 target의 phi에서 sources 항목을 빼고, sources의 간선을 복제본으로 돌린다.
    for (uint32_t phiIndex : editor.phisOf(target)) {
        ir::Instruction &phi = function.instructions[phiIndex];
        ir::Instruction kept = phi;
        kept.operands.clear();
        kept.blocks.clear();
        for (size_t i = 0; i < phi.blocks.size(); ++i) {
            if (sourceSet.count(phi.blocks[i]) == 0) {
                kept.operands.push_back(phi.operands[i]);
                kept.blocks.push_back(phi.blocks[i]);
            }
        }
        phi = kept;
    }
    for (uint32_t source : sources) {
        editor.retarget(source, target, blockMap[target]);
    }
}

// 공유 대상 s(직접 지배자 P, P의 직후 후지배자 M)로 들어가는 간선과, P의 구문 가운데 s 밖에서 M으로 가는 간선을 새 블록 J로
// 모은다. J의 표시 값(phi)이 참이면 s, 거짓이면 M으로 간다. 짧은 회로 `if (a || b) { 큰 본문 }`에서 본문을 복제하지 않고
// `t = a || b; if (t) { 본문 }`으로 바꾸는 것과 같다(WI-17.001, MA-69).
void joinSharedTarget(ir::Module &module, uint32_t target)
{
    CfgEditor editor(module, module.kernel);
    ir::Function &function = module.kernel;
    const Analysis a = analyze(function);
    if (target == 0 || !a.reachable(target)) {
        fail("cannot join at the entry block or an unreachable block");
    }
    const uint32_t header = a.idom[target];
    const uint32_t merge = a.ipdom[header];
    if (merge == kNone || merge == target) {
        fail("shared target without a merge to join at");
    }
    std::vector<uint32_t> users;
    for (uint32_t u : a.rpo) {
        if (u == merge || !a.dominates(header, u) || a.dominates(target, u) || a.dominates(merge, u)) {
            continue;
        }
        const std::vector<uint32_t> &next = a.successors[u];
        if (std::find(next.begin(), next.end(), target) != next.end() || std::find(next.begin(), next.end(), merge) != next.end()) {
            users.push_back(u);
        }
    }
    if (users.empty()) {
        fail("shared target without edges to join");
    }
    // switch에서 오는 간선은 전달 블록(무조건 분기)으로 나눠 그 블록을 모을 간선의 출발로 쓴다.
    for (size_t i = 0; i < users.size(); ++i) {
        const uint32_t u = users[i];
        if (editor.terminator(u).opcode != ir::Opcode::Switch) {
            continue;
        }
        const std::vector<uint32_t> next = editor.terminator(u).blocks;
        std::vector<uint32_t> split;
        for (uint32_t t : {target, merge}) {
            if (std::find(next.begin(), next.end(), t) != next.end()) {
                split.push_back(editor.forwarder(t, {u}));
            }
        }
        users.erase(users.begin() + static_cast<std::ptrdiff_t>(i));
        users.insert(users.begin() + static_cast<std::ptrdiff_t>(i), split.begin(), split.end());
        i += split.size() - 1;
    }
    const uint32_t join = editor.newBlock();
    // s·M의 phi에서 users가 주던 값을 J로 옮긴다.
    std::map<uint32_t, std::vector<std::pair<uint32_t, ir::ValueRef>>> moved;  // phi → [(블록, 값)]
    for (uint32_t t : {target, merge}) {
        for (uint32_t phiIndex : editor.phisOf(t)) {
            ir::Instruction &phi = function.instructions[phiIndex];
            ir::Instruction kept = phi;
            kept.operands.clear();
            kept.blocks.clear();
            for (size_t i = 0; i < phi.blocks.size(); ++i) {
                if (std::find(users.begin(), users.end(), phi.blocks[i]) != users.end()) {
                    moved[phiIndex].push_back({phi.blocks[i], phi.operands[i]});
                } else {
                    kept.operands.push_back(phi.operands[i]);
                    kept.blocks.push_back(phi.blocks[i]);
                }
            }
            phi = kept;
        }
    }
    std::vector<std::pair<ir::ValueRef, uint32_t>> flagIncoming;
    for (uint32_t u : users) {
        ir::Instruction &term = editor.terminator(u);
        const bool toTarget = std::find(term.blocks.begin(), term.blocks.end(), target) != term.blocks.end();
        const bool toMerge = std::find(term.blocks.begin(), term.blocks.end(), merge) != term.blocks.end();
        if (toTarget && toMerge) {
            if (term.opcode != ir::Opcode::Br || term.blocks.size() != 2) {
                fail("branch with an unexpected form at a shared target");
            }
            const bool targetOnTrue = term.blocks[0] == target;
            const ir::ValueRef flag = editor.insertBeforeTerminator(
                u, makeSelect(editor.boolType(), term.operands.at(0), editor.boolConstant(targetOnTrue), editor.boolConstant(!targetOnTrue)));
            ir::Instruction &branch = editor.terminator(u);
            branch.operands.clear();
            branch.blocks = {join};
            flagIncoming.push_back({flag, u});
        } else {
            editor.retarget(u, toTarget ? target : merge, join);
            flagIncoming.push_back({editor.boolConstant(toTarget), u});
        }
    }
    const ir::ValueRef flag = editor.prependPhi(join, editor.boolType(), flagIncoming);
    for (const auto &[phiIndex, values] : moved) {
        const ir::Instruction phi = function.instructions[phiIndex];
        std::vector<std::pair<ir::ValueRef, uint32_t>> gathered;
        const ir::ValueRef undef = editor.undefConstant(phi.type);
        for (uint32_t u : users) {
            ir::ValueRef chosen = undef;
            for (const auto &[block, v] : values) {
                if (block == u) {
                    chosen = v;
                }
            }
            gathered.push_back({chosen, u});
        }
        const ir::ValueRef value = editor.prependPhi(join, phi.type, gathered);
        ir::Instruction &updated = function.instructions[phiIndex];
        updated.operands.push_back(value);
        updated.blocks.push_back(join);
    }
    editor.appendConditionalBranch(join, flag, target, merge);
    repairSsa(module);
}

void resolveSharedTarget(ir::Module &module, const std::vector<uint32_t> &sources, uint32_t target)
{
    const Analysis a = analyze(module.kernel);
    size_t size = 0;
    for (uint32_t b : a.rpo) {
        if (a.dominates(target, b)) {
            size += module.kernel.blocks[b].instructions.size();
        }
    }
    if (size <= kPreferDuplicationInstructions) {
        duplicateRegion(module, sources, target);
    } else {
        joinSharedTarget(module, target);
    }
}

void collectBreaks(ir::Module &module, uint32_t header)
{
    CfgEditor editor(module, module.kernel);
    ir::Function &function = module.kernel;
    Analysis a = analyze(function);
    std::set<uint32_t> body = loopBody(a, header);
    std::vector<uint32_t> latches;
    for (uint32_t p : a.predecessors[header]) {
        if (body.count(p) != 0) {
            latches.push_back(p);
        }
    }
    if (latches.size() > 1) {
        editor.forwarder(header, latches);
        a = analyze(function);
        body = loopBody(a, header);
    }
    uint32_t latch = kNone;
    for (uint32_t p : a.predecessors[header]) {
        if (body.count(p) != 0) {
            latch = p;
        }
    }
    if (latch == kNone || latch == header) {
        fail("loop whose breaks cannot be collected");
    }
    uint32_t exitTarget = kNone;
    std::vector<uint32_t> breakers;
    for (uint32_t b : body) {
        for (uint32_t s : a.successors[b]) {
            if (body.count(s) != 0) {
                continue;
            }
            if (exitTarget != kNone && exitTarget != s) {
                fail("loop with several exit targets after normalization");
            }
            exitTarget = s;
            if (b != latch && std::find(breakers.begin(), breakers.end(), b) == breakers.end()) {
                breakers.push_back(b);
            }
        }
    }
    if (breakers.empty()) {
        fail("loop selection that leaves the loop without a break to collect");
    }
    // switch에서 나가는 간선은 전달 블록(무조건 break)으로 나눈다. 그 블록을 break 블록으로 다룬다.
    for (uint32_t &b : breakers) {
        if (editor.terminator(b).opcode == ir::Opcode::Switch) {
            b = editor.forwarder(exitTarget, {b});
        }
    }
    // 모음 블록 C: latch로 가던 간선을 모두 받고(표시 거짓), break 간선도 받는다(표시 참). C는 표시로 나가거나 latch로 간다.
    const uint32_t collector = editor.forwarder(latch, a.predecessors[latch]);
    std::vector<std::pair<ir::ValueRef, uint32_t>> flagIncoming;
    for (uint32_t p : a.predecessors[latch]) {
        if (std::find(breakers.begin(), breakers.end(), p) == breakers.end()) {
            flagIncoming.push_back({editor.boolConstant(false), p});
        }
    }
    // break 블록의 출구 phi 값은 C에 모아 넘긴다.
    std::map<uint32_t, std::vector<std::pair<uint32_t, ir::ValueRef>>> exitValues;
    for (uint32_t phiIndex : editor.phisOf(exitTarget)) {
        ir::Instruction &phi = function.instructions[phiIndex];
        ir::Instruction kept = phi;
        kept.operands.clear();
        kept.blocks.clear();
        for (size_t i = 0; i < phi.blocks.size(); ++i) {
            if (std::find(breakers.begin(), breakers.end(), phi.blocks[i]) != breakers.end()) {
                exitValues[phiIndex].push_back({phi.blocks[i], phi.operands[i]});
            } else {
                kept.operands.push_back(phi.operands[i]);
                kept.blocks.push_back(phi.blocks[i]);
            }
        }
        phi = kept;
    }
    for (uint32_t b : breakers) {
        ir::Instruction &term = editor.terminator(b);
        const bool alsoLatch = std::find(term.blocks.begin(), term.blocks.end(), collector) != term.blocks.end();
        if (alsoLatch && term.blocks.size() == 2) {
            // 한 갈래는 latch(이제 C), 다른 갈래는 break: 조건이 표시 값이 된다.
            const bool breakOnTrue = term.blocks[0] == exitTarget;
            const ir::ValueRef flag = editor.insertBeforeTerminator(
                b, makeSelect(editor.boolType(), term.operands.at(0), editor.boolConstant(breakOnTrue), editor.boolConstant(!breakOnTrue)));
            ir::Instruction &branch = editor.terminator(b);
            branch.operands.clear();
            branch.blocks = {collector};
            // forwarder가 이 블록에서 오는 latch phi 항목을 이미 C로 옮겼다.
            for (auto &entry : flagIncoming) {
                if (entry.second == b) {
                    entry.first = flag;
                }
            }
            if (std::none_of(flagIncoming.begin(), flagIncoming.end(), [&](const auto &e) { return e.second == b; })) {
                flagIncoming.push_back({flag, b});
            }
        } else {
            editor.retarget(b, exitTarget, collector);
            flagIncoming.push_back({editor.boolConstant(true), b});
        }
    }
    // C의 phi(latch 쪽에서 옮겨 온 것)에 break 블록에서 오는 항목을 undef로 채운다.
    for (uint32_t phiIndex : editor.phisOf(collector)) {
        ir::Instruction &phi = function.instructions[phiIndex];
        for (uint32_t b : breakers) {
            if (std::find(phi.blocks.begin(), phi.blocks.end(), b) == phi.blocks.end()) {
                phi.operands.push_back(editor.undefConstant(phi.type));
                phi.blocks.push_back(b);
            }
        }
    }
    const ir::ValueRef flag = editor.prependPhi(collector, editor.boolType(), flagIncoming);
    // C의 종결: 표시 참이면 출구, 거짓이면 latch.
    function.blocks[collector].instructions.pop_back();
    editor.appendConditionalBranch(collector, flag, exitTarget, latch);
    const std::vector<uint32_t> collectorPreds = [&] {
        std::vector<uint32_t> preds;
        for (const auto &entry : flagIncoming) {
            preds.push_back(entry.second);
        }
        return preds;
    }();
    for (const auto &[phiIndex, values] : exitValues) {
        ir::Instruction phi = function.instructions[phiIndex];
        std::vector<std::pair<ir::ValueRef, uint32_t>> gathered;
        const ir::ValueRef undef = editor.undefConstant(phi.type);
        for (uint32_t p : collectorPreds) {
            ir::ValueRef chosen = undef;
            for (const auto &[block, v] : values) {
                if (block == p) {
                    chosen = v;
                }
            }
            gathered.push_back({chosen, p});
        }
        const ir::ValueRef gatheredValue = editor.prependPhi(collector, phi.type, gathered);
        ir::Instruction &updated = function.instructions[phiIndex];
        updated.operands.push_back(gatheredValue);
        updated.blocks.push_back(collector);
    }
    repairSsa(module);
}

}  // namespace vvair2spv::spv::cfg
