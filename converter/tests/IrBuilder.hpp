// 시험용 내부 표현 만들기 도우미 (P12, WI-12.004·12.005). 인자 없는 커널을 블록 단위로 만든다.
#pragma once

#include "ir/Ir.hpp"

#include <utility>
#include <vector>

namespace vvair2spv::test {

struct IrBuilder {
    ir::Module m;
    uint32_t current = 0;

    IrBuilder()
    {
        m.kernel.name = "test_kernel";
        m.kernel.blocks.push_back({});
    }

    // 새 블록을 만든다(현재 블록은 바꾸지 않음).
    uint32_t newBlock()
    {
        m.kernel.blocks.push_back({});
        return static_cast<uint32_t>(m.kernel.blocks.size() - 1);
    }
    void at(uint32_t block) { current = block; }

    ir::TypeId scalar(ir::TypeKind kind, uint32_t bits = 0)
    {
        ir::Type t;
        t.kind = kind;
        t.bits = bits;
        return m.internType(t);
    }
    ir::TypeId vec(ir::TypeId element, uint64_t count)
    {
        ir::Type t;
        t.kind = ir::TypeKind::Vector;
        t.element = element;
        t.count = count;
        return m.internType(t);
    }
    ir::TypeId i32() { return scalar(ir::TypeKind::Int, 32); }
    ir::TypeId i1() { return scalar(ir::TypeKind::Bool); }
    ir::TypeId voidType() { return scalar(ir::TypeKind::Void); }

    ir::ValueRef addConstant(const ir::Constant &c)
    {
        m.constants.push_back(c);
        return {ir::ValueKind::Constant, static_cast<uint32_t>(m.constants.size() - 1)};
    }
    ir::ValueRef intConst(ir::TypeId type, uint64_t value)
    {
        ir::Constant c;
        c.kind = ir::ConstantKind::Int;
        c.type = type;
        c.intBits = value;
        return addConstant(c);
    }
    ir::ValueRef floatConst(ir::TypeId type, double value)
    {
        ir::Constant c;
        c.kind = ir::ConstantKind::Float;
        c.type = type;
        c.floatValue = value;
        return addConstant(c);
    }
    ir::ValueRef special(ir::TypeId type, ir::ConstantKind kind)
    {
        ir::Constant c;
        c.kind = kind;
        c.type = type;
        return addConstant(c);
    }
    ir::ValueRef aggregate(ir::TypeId type, const std::vector<ir::ValueRef> &elements)
    {
        ir::Constant c;
        c.kind = ir::ConstantKind::Aggregate;
        c.type = type;
        for (const ir::ValueRef &e : elements) {
            c.elements.push_back(e.index);
        }
        return addConstant(c);
    }

    ir::ValueRef inst(ir::Opcode opcode, ir::TypeId type, std::vector<ir::ValueRef> operands,
                      ir::Predicate predicate = ir::Predicate::IcmpEq, std::vector<uint32_t> blocks = {})
    {
        ir::Instruction in;
        in.opcode = opcode;
        in.type = type;
        in.operands = std::move(operands);
        in.blocks = std::move(blocks);
        in.predicate = predicate;
        in.opcodeName = ir::opcodeName(opcode);
        m.kernel.instructions.push_back(in);
        const uint32_t index = static_cast<uint32_t>(m.kernel.instructions.size() - 1);
        m.kernel.blocks.at(current).instructions.push_back(index);
        return {ir::ValueKind::Instruction, index};
    }
    ir::ValueRef cmp(ir::Predicate predicate, ir::ValueRef a, ir::ValueRef b)
    {
        return inst(ir::Opcode::ICmp, i1(), {a, b}, predicate);
    }
    ir::ValueRef add(ir::ValueRef a, ir::ValueRef b) { return inst(ir::Opcode::Add, i32(), {a, b}); }
    // phi: (값, 들어오는 블록) 목록. 뒤 블록의 값은 나중에 setPhi로 채울 수 있다.
    ir::ValueRef phi(ir::TypeId type, const std::vector<std::pair<ir::ValueRef, uint32_t>> &incoming)
    {
        std::vector<ir::ValueRef> values;
        std::vector<uint32_t> blocks;
        for (const auto &[value, block] : incoming) {
            values.push_back(value);
            blocks.push_back(block);
        }
        return inst(ir::Opcode::Phi, type, values, ir::Predicate::IcmpEq, blocks);
    }
    void setPhiValue(ir::ValueRef phi, size_t entry, ir::ValueRef value)
    {
        m.kernel.instructions.at(phi.index).operands.at(entry) = value;
    }
    void br(uint32_t target) { inst(ir::Opcode::Br, voidType(), {}, ir::Predicate::IcmpEq, {target}); }
    void condBr(ir::ValueRef condition, uint32_t ifTrue, uint32_t ifFalse)
    {
        inst(ir::Opcode::Br, voidType(), {condition}, ir::Predicate::IcmpEq, {ifTrue, ifFalse});
    }
    void ret() { inst(ir::Opcode::Ret, voidType(), {}); }
};

}  // namespace vvair2spv::test
