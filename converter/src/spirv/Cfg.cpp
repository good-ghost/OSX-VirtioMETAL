// 흐름 그래프 분석과 편집 (WI-16.002).
// 지배자 계산은 Cooper·Harvey·Kennedy의 반복 알고리즘("A Simple, Fast Dominance Algorithm", 2001)을 쓴다.
#include "spirv/Cfg.hpp"

#include <algorithm>

namespace vvair2spv::spv::cfg {

void fail(const std::string &message)
{
    throw CfgError{message};
}

bool Analysis::dominates(uint32_t dominator, uint32_t block) const
{
    if (rpoIndex.at(block) == kNone || rpoIndex.at(dominator) == kNone) {
        return false;
    }
    return preIndex[dominator] <= preIndex[block] && postIndex[block] <= postIndex[dominator];
}

std::vector<uint32_t> Analysis::dominated(uint32_t dominator) const
{
    if (rpoIndex.at(dominator) == kNone) {
        return {};
    }
    const auto begin = preorder.begin() + preIndex[dominator];
    return {begin, begin + subtreeSize[dominator]};
}

std::vector<uint32_t> successorsOf(const ir::Function &function, uint32_t block)
{
    const ir::Block &b = function.blocks.at(block);
    if (b.instructions.empty()) {
        fail("empty basic block");
    }
    const ir::Instruction &last = function.instructions.at(b.instructions.back());
    switch (last.opcode) {
    case ir::Opcode::Br:
    case ir::Opcode::Switch: {
        std::vector<uint32_t> unique;
        for (uint32_t target : last.blocks) {
            if (std::find(unique.begin(), unique.end(), target) == unique.end()) {
                unique.push_back(target);
            }
        }
        return unique;
    }
    case ir::Opcode::Ret:
    case ir::Opcode::Unreachable:
        return {};
    default:
        fail("block does not end with br, switch or ret (" + last.opcodeName + ")");
    }
}

namespace {

// 역후위 순서(반복 DFS). graph[b]는 b의 다음 블록.
std::vector<uint32_t> reversePostorder(const std::vector<std::vector<uint32_t>> &graph, uint32_t start)
{
    std::vector<uint8_t> seen(graph.size(), 0);
    std::vector<uint32_t> postorder;
    std::vector<std::pair<uint32_t, size_t>> stack = {{start, 0}};
    seen[start] = 1;
    while (!stack.empty()) {
        auto &[block, next] = stack.back();
        if (next < graph[block].size()) {
            const uint32_t s = graph[block][next++];
            if (seen[s] == 0) {
                seen[s] = 1;
                stack.push_back({s, 0});
            }
        } else {
            postorder.push_back(block);
            stack.pop_back();
        }
    }
    return {postorder.rbegin(), postorder.rend()};
}

// order[0]이 시작인 그래프에서 직접 지배자. predecessors[b]는 b의 앞 블록.
std::vector<uint32_t> dominators(const std::vector<uint32_t> &order, const std::vector<std::vector<uint32_t>> &predecessors, size_t size)
{
    std::vector<uint32_t> index(size, kNone);
    for (uint32_t i = 0; i < order.size(); ++i) {
        index[order[i]] = i;
    }
    std::vector<uint32_t> dom(size, kNone);
    dom[order[0]] = order[0];
    auto intersect = [&](uint32_t x, uint32_t y) {
        while (x != y) {
            while (index[x] > index[y]) {
                x = dom[x];
            }
            while (index[y] > index[x]) {
                y = dom[y];
            }
        }
        return x;
    };
    for (bool changed = true; changed;) {
        changed = false;
        for (uint32_t i = 1; i < order.size(); ++i) {
            const uint32_t b = order[i];
            uint32_t newIdom = kNone;
            for (uint32_t p : predecessors[b]) {
                if (dom[p] == kNone) {
                    continue;
                }
                newIdom = newIdom == kNone ? p : intersect(p, newIdom);
            }
            if (newIdom != dom[b]) {
                dom[b] = newIdom;
                changed = true;
            }
        }
    }
    return dom;
}

}  // namespace

Analysis analyze(const ir::Function &function)
{
    const uint32_t n = static_cast<uint32_t>(function.blocks.size());
    Analysis a;
    a.successors.resize(n);
    a.predecessors.resize(n);
    for (uint32_t b = 0; b < n; ++b) {
        a.successors[b] = successorsOf(function, b);
    }
    a.rpo = reversePostorder(a.successors, 0);
    a.rpoIndex.assign(n, kNone);
    for (uint32_t i = 0; i < a.rpo.size(); ++i) {
        a.rpoIndex[a.rpo[i]] = i;
    }
    for (uint32_t b : a.rpo) {
        for (uint32_t s : a.successors[b]) {
            a.predecessors[s].push_back(b);
        }
    }
    a.idom = dominators(a.rpo, a.predecessors, n);
    // 지배자 트리 번호: 자식 목록을 만들고 반복 DFS로 전위·후위 번호를 매긴다.
    {
        std::vector<std::vector<uint32_t>> children(n);
        for (uint32_t b : a.rpo) {
            if (b != 0 && a.idom[b] != kNone) {
                children[a.idom[b]].push_back(b);
            }
        }
        a.preIndex.assign(n, kNone);
        a.postIndex.assign(n, kNone);
        a.subtreeSize.assign(n, 0);
        uint32_t post = 0;
        std::vector<std::pair<uint32_t, size_t>> stack = {{0, 0}};
        a.preIndex[0] = 0;
        a.preorder.push_back(0);
        while (!stack.empty()) {
            auto &[block, next] = stack.back();
            if (next < children[block].size()) {
                const uint32_t child = children[block][next++];
                a.preIndex[child] = static_cast<uint32_t>(a.preorder.size());
                a.preorder.push_back(child);
                stack.push_back({child, 0});
            } else {
                a.postIndex[block] = post++;
                a.subtreeSize[block] = static_cast<uint32_t>(a.preorder.size()) - a.preIndex[block];
                stack.pop_back();
            }
        }
    }

    // 후지배자: 반대 방향 그래프, 가상 출구(번호 n)가 ret·unreachable 블록들의 뒤
    const uint32_t exit = n;
    std::vector<std::vector<uint32_t>> reverseSucc(n + 1);  // 반대 그래프의 다음 블록 = 원래의 앞 블록
    std::vector<std::vector<uint32_t>> reversePred(n + 1);  // 반대 그래프의 앞 블록 = 원래의 다음 블록(+출구)
    for (uint32_t b : a.rpo) {
        if (a.successors[b].empty()) {
            reverseSucc[exit].push_back(b);
            reversePred[b].push_back(exit);
        }
        for (uint32_t s : a.successors[b]) {
            reverseSucc[s].push_back(b);
            reversePred[b].push_back(s);
        }
    }
    const std::vector<uint32_t> reverseOrder = reversePostorder(reverseSucc, exit);
    std::vector<uint8_t> reachesExit(n + 1, 0);
    for (uint32_t b : reverseOrder) {
        reachesExit[b] = 1;
    }
    for (uint32_t b : a.rpo) {
        if (reachesExit[b] == 0) {
            fail("a block cannot reach the function exit (infinite loop)");
        }
    }
    const std::vector<uint32_t> pdom = dominators(reverseOrder, reversePred, n + 1);
    a.ipdom.assign(n, kNone);
    for (uint32_t b = 0; b < n; ++b) {
        a.ipdom[b] = pdom[b] == exit ? kNone : pdom[b];
    }
    return a;
}

std::set<uint32_t> loopBody(const Analysis &a, uint32_t header)
{
    std::set<uint32_t> body = {header};
    std::vector<uint32_t> work;
    for (uint32_t p : a.predecessors[header]) {
        if (a.dominates(header, p)) {
            work.push_back(p);
        }
    }
    while (!work.empty()) {
        const uint32_t b = work.back();
        work.pop_back();
        if (!body.insert(b).second) {
            continue;
        }
        for (uint32_t p : a.predecessors[b]) {
            work.push_back(p);
        }
    }
    return body;
}

std::vector<uint32_t> loopHeaders(const Analysis &a)
{
    std::vector<uint32_t> headers;
    for (uint32_t b : a.rpo) {
        for (uint32_t s : a.successors[b]) {
            if (a.rpoIndex[s] <= a.rpoIndex[b]) {
                if (!a.dominates(s, b)) {
                    fail("irreducible control flow");
                }
                if (std::find(headers.begin(), headers.end(), s) == headers.end()) {
                    headers.push_back(s);
                }
            }
        }
    }
    std::sort(headers.begin(), headers.end(), [&](uint32_t x, uint32_t y) { return a.rpoIndex[x] < a.rpoIndex[y]; });
    return headers;
}

uint32_t CfgEditor::newBlock()
{
    mFunction.blocks.push_back({});
    return static_cast<uint32_t>(mFunction.blocks.size() - 1);
}

uint32_t CfgEditor::addInstruction(const ir::Instruction &instruction)
{
    mFunction.instructions.push_back(instruction);
    return static_cast<uint32_t>(mFunction.instructions.size() - 1);
}

ir::Instruction &CfgEditor::terminator(uint32_t block)
{
    const ir::Block &b = mFunction.blocks.at(block);
    if (b.instructions.empty()) {
        fail("empty basic block");
    }
    return mFunction.instructions.at(b.instructions.back());
}

std::vector<uint32_t> CfgEditor::phisOf(uint32_t block) const
{
    std::vector<uint32_t> phis;
    for (uint32_t index : mFunction.blocks.at(block).instructions) {
        if (mFunction.instructions.at(index).opcode == ir::Opcode::Phi) {
            phis.push_back(index);
        }
    }
    return phis;
}

ir::TypeId CfgEditor::voidType()
{
    ir::Type t;
    t.kind = ir::TypeKind::Void;
    return mModule.internType(t);
}

ir::TypeId CfgEditor::boolType()
{
    ir::Type t;
    t.kind = ir::TypeKind::Bool;
    return mModule.internType(t);
}

ir::TypeId CfgEditor::uintType()
{
    ir::Type t;
    t.kind = ir::TypeKind::Int;
    t.bits = 32;
    return mModule.internType(t);
}

ir::ValueRef CfgEditor::uintConstant(uint32_t value)
{
    ir::Constant c;
    c.kind = ir::ConstantKind::Int;
    c.type = uintType();
    c.intBits = value;
    mModule.constants.push_back(c);
    return {ir::ValueKind::Constant, static_cast<uint32_t>(mModule.constants.size() - 1)};
}

ir::ValueRef CfgEditor::boolConstant(bool value)
{
    ir::Constant c;
    c.kind = ir::ConstantKind::Int;
    c.type = boolType();
    c.intBits = value ? 1 : 0;
    mModule.constants.push_back(c);
    return {ir::ValueKind::Constant, static_cast<uint32_t>(mModule.constants.size() - 1)};
}

ir::ValueRef CfgEditor::undefConstant(ir::TypeId type)
{
    ir::Constant c;
    c.kind = ir::ConstantKind::Undef;
    c.type = type;
    mModule.constants.push_back(c);
    return {ir::ValueKind::Constant, static_cast<uint32_t>(mModule.constants.size() - 1)};
}

void CfgEditor::appendBranch(uint32_t block, uint32_t target)
{
    ir::Instruction branch;
    branch.opcode = ir::Opcode::Br;
    branch.type = voidType();
    branch.blocks = {target};
    branch.opcodeName = "br";
    mFunction.blocks.at(block).instructions.push_back(addInstruction(branch));
}

void CfgEditor::appendConditionalBranch(uint32_t block, ir::ValueRef condition, uint32_t ifTrue, uint32_t ifFalse)
{
    ir::Instruction branch;
    branch.opcode = ir::Opcode::Br;
    branch.type = voidType();
    branch.operands = {condition};
    branch.blocks = {ifTrue, ifFalse};
    branch.opcodeName = "br";
    mFunction.blocks.at(block).instructions.push_back(addInstruction(branch));
}

ir::ValueRef CfgEditor::insertBeforeTerminator(uint32_t block, const ir::Instruction &instruction)
{
    const uint32_t index = addInstruction(instruction);
    std::vector<uint32_t> &list = mFunction.blocks.at(block).instructions;
    list.insert(list.end() - 1, index);
    return {ir::ValueKind::Instruction, index};
}

ir::ValueRef CfgEditor::prependPhi(uint32_t block, ir::TypeId type, const std::vector<std::pair<ir::ValueRef, uint32_t>> &incoming)
{
    ir::Instruction phi;
    phi.opcode = ir::Opcode::Phi;
    phi.type = type;
    phi.opcodeName = "phi";
    for (const auto &[value, from] : incoming) {
        phi.operands.push_back(value);
        phi.blocks.push_back(from);
    }
    const uint32_t index = addInstruction(phi);
    std::vector<uint32_t> &list = mFunction.blocks.at(block).instructions;
    list.insert(list.begin(), index);
    return {ir::ValueKind::Instruction, index};
}

void CfgEditor::retarget(uint32_t block, uint32_t from, uint32_t to)
{
    for (uint32_t &successor : terminator(block).blocks) {
        if (successor == from) {
            successor = to;
        }
    }
}

void CfgEditor::renamePhiPredecessor(uint32_t target, uint32_t from, uint32_t to)
{
    for (uint32_t phiIndex : phisOf(target)) {
        for (uint32_t &incoming : mFunction.instructions[phiIndex].blocks) {
            if (incoming == from) {
                incoming = to;
            }
        }
    }
}

uint32_t CfgEditor::forwarder(uint32_t target, const std::vector<uint32_t> &from)
{
    const uint32_t f = newBlock();
    const std::set<uint32_t> sources(from.begin(), from.end());
    for (uint32_t phiIndex : phisOf(target)) {
        const ir::Instruction phi = mFunction.instructions.at(phiIndex);
        ir::Instruction moved;
        moved.opcode = ir::Opcode::Phi;
        moved.type = phi.type;
        moved.opcodeName = "phi";
        ir::Instruction kept = phi;
        kept.operands.clear();
        kept.blocks.clear();
        for (size_t i = 0; i < phi.operands.size(); ++i) {
            if (sources.count(phi.blocks[i]) != 0) {
                moved.operands.push_back(phi.operands[i]);
                moved.blocks.push_back(phi.blocks[i]);
            } else {
                kept.operands.push_back(phi.operands[i]);
                kept.blocks.push_back(phi.blocks[i]);
            }
        }
        if (moved.operands.empty()) {
            continue;
        }
        ir::ValueRef incoming = moved.operands[0];
        if (moved.operands.size() > 1) {
            const uint32_t newPhi = addInstruction(moved);
            mFunction.blocks[f].instructions.push_back(newPhi);
            incoming = {ir::ValueKind::Instruction, newPhi};
        }
        kept.operands.push_back(incoming);
        kept.blocks.push_back(f);
        mFunction.instructions[phiIndex] = kept;
    }
    appendBranch(f, target);
    for (uint32_t source : sources) {
        retarget(source, target, f);
    }
    return f;
}

}  // namespace vvair2spv::spv::cfg
