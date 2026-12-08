// SPIR-V 생성 기초 시험 (P12, WI-12.004).
// 내부 표현을 직접 만들어 생성하고, 쓰인 명령·기능을 확인한다. 만든 모듈은 모두 .spv로 남겨 build.sh가 spirv-val로 검증한다.
#include "IrBuilder.hpp"
#include "Test.hpp"

#include "spirv/Generator.hpp"
#include "spirv/Spirv.hpp"

#include <cmath>
#include <set>
#include <string>
#include <vector>

using namespace vvair2spv;
using spv::GenerateStatus;
using spv::Op;

namespace {

using Builder = test::IrBuilder;

std::set<uint32_t> opcodesIn(const std::vector<uint32_t> &words)
{
    std::set<uint32_t> opcodes;
    for (size_t i = 5; i < words.size();) {
        const uint32_t count = words[i] >> 16;
        opcodes.insert(words[i] & 0xFFFFu);
        if (count == 0) {
            break;
        }
        i += count;
    }
    return opcodes;
}

std::set<uint32_t> capabilitiesIn(const std::vector<uint32_t> &words)
{
    std::set<uint32_t> capabilities;
    for (size_t i = 5; i < words.size();) {
        const uint32_t count = words[i] >> 16;
        if ((words[i] & 0xFFFFu) == static_cast<uint32_t>(Op::Capability) && count == 2) {
            capabilities.insert(words[i + 1]);
        }
        if (count == 0) {
            break;
        }
        i += count;
    }
    return capabilities;
}

bool has(const std::set<uint32_t> &set, Op op)
{
    return set.count(static_cast<uint32_t>(op)) != 0;
}

// 생성에 성공해야 하는 모듈: .spv를 쓰고 명령 집합을 돌려준다.
std::set<uint32_t> generateOk(const ir::Module &module, const std::string &name, std::vector<uint32_t> *words = nullptr)
{
    const spv::GenerateResult result = spv::generate(module);
    if (result.status != GenerateStatus::Ok) {
        test::fail(__FILE__, __LINE__, name + ": " + result.error);
        return {};
    }
    test::writeSpirv(name, result.words);
    if (words != nullptr) {
        *words = result.words;
    }
    return opcodesIn(result.words);
}

}  // namespace

VV_TEST(integer_arithmetic_and_comparisons)
{
    Builder b;
    const ir::TypeId i32 = b.scalar(ir::TypeKind::Int, 32);
    const ir::TypeId i1 = b.scalar(ir::TypeKind::Bool);
    const ir::ValueRef x = b.intConst(i32, 7), y = b.intConst(i32, 3);
    using O = ir::Opcode;
    ir::ValueRef last = x;
    for (O op : {O::Add, O::Sub, O::Mul, O::UDiv, O::SDiv, O::URem, O::SRem, O::Shl, O::LShr, O::AShr, O::And, O::Or, O::Xor}) {
        last = b.inst(op, i32, {last, y});
    }
    using P = ir::Predicate;
    ir::ValueRef condition{};
    for (P p : {P::IcmpEq, P::IcmpNe, P::IcmpUgt, P::IcmpUge, P::IcmpUlt, P::IcmpUle, P::IcmpSgt, P::IcmpSge, P::IcmpSlt,
                P::IcmpSle}) {
        condition = b.inst(O::ICmp, i1, {last, x}, p);
    }
    b.inst(O::Select, i32, {condition, last, y});
    b.ret();
    const std::set<uint32_t> ops = generateOk(b.m, "int_arithmetic");
    for (Op op : {Op::IAdd, Op::ISub, Op::IMul, Op::UDiv, Op::SDiv, Op::UMod, Op::SRem, Op::ShiftLeftLogical,
                  Op::ShiftRightLogical, Op::ShiftRightArithmetic, Op::BitwiseAnd, Op::BitwiseOr, Op::BitwiseXor, Op::IEqual,
                  Op::INotEqual, Op::UGreaterThan, Op::UGreaterThanEqual, Op::ULessThan, Op::ULessThanEqual,
                  Op::SGreaterThan, Op::SGreaterThanEqual, Op::SLessThan, Op::SLessThanEqual, Op::Select, Op::Return}) {
        VV_CHECK(has(ops, op));
    }
}

VV_TEST(float_arithmetic_and_all_fcmp_predicates)
{
    Builder b;
    const ir::TypeId f32 = b.scalar(ir::TypeKind::Float, 32);
    const ir::TypeId i1 = b.scalar(ir::TypeKind::Bool);
    const ir::ValueRef x = b.floatConst(f32, 1.5), y = b.floatConst(f32, -0.25);
    using O = ir::Opcode;
    ir::ValueRef last = x;
    for (O op : {O::FAdd, O::FSub, O::FMul, O::FDiv, O::FRem}) {
        last = b.inst(op, f32, {last, y});
    }
    last = b.inst(O::FNeg, f32, {last});
    ir::ValueRef condition{};
    for (uint32_t p = 0; p <= 15; ++p) {  // FcmpFalse..FcmpTrue 전부
        condition = b.inst(O::FCmp, i1, {last, x}, static_cast<ir::Predicate>(p));
    }
    b.inst(O::Select, f32, {condition, last, y});
    b.ret();
    const std::set<uint32_t> ops = generateOk(b.m, "float_arithmetic");
    for (Op op : {Op::FAdd, Op::FSub, Op::FMul, Op::FDiv, Op::FRem, Op::FNegate, Op::FOrdEqual, Op::FUnordNotEqual,
                  Op::FOrdLessThan, Op::FUnordGreaterThanEqual, Op::IsNan, Op::LogicalOr, Op::LogicalNot, Op::ConstantTrue,
                  Op::ConstantFalse}) {
        VV_CHECK(has(ops, op));
    }
}

VV_TEST(conversions_and_width_capabilities)
{
    Builder b;
    const ir::TypeId i8 = b.scalar(ir::TypeKind::Int, 8), i16 = b.scalar(ir::TypeKind::Int, 16);
    const ir::TypeId i32 = b.scalar(ir::TypeKind::Int, 32), i64 = b.scalar(ir::TypeKind::Int, 64);
    const ir::TypeId f16 = b.scalar(ir::TypeKind::Float, 16), f32 = b.scalar(ir::TypeKind::Float, 32);
    const ir::TypeId f64 = b.scalar(ir::TypeKind::Float, 64);
    using O = ir::Opcode;
    const ir::ValueRef v = b.intConst(i32, 0xFFFFFFF0u);
    b.inst(O::ZExt, i64, {v});
    b.inst(O::SExt, i64, {v});
    b.inst(O::Trunc, i16, {v});
    b.inst(O::Trunc, i8, {v});
    const ir::ValueRef real = b.inst(O::UIToFP, f32, {v});
    b.inst(O::SIToFP, f64, {v});
    b.inst(O::FPToUI, i32, {real});
    b.inst(O::FPToSI, i64, {real});
    b.inst(O::FPExt, f64, {real});
    b.inst(O::FPTrunc, f16, {real});
    b.inst(O::BitCast, f32, {v});
    b.inst(O::Add, i64, {b.intConst(i64, 0x100000000ull), b.intConst(i64, 1)});
    b.inst(O::FAdd, f16, {b.floatConst(f16, 0.5), b.floatConst(f16, 2.0)});
    b.ret();
    std::vector<uint32_t> words;
    const std::set<uint32_t> ops = generateOk(b.m, "conversions", &words);
    for (Op op : {Op::UConvert, Op::SConvert, Op::ConvertUToF, Op::ConvertSToF, Op::ConvertFToU, Op::ConvertFToS,
                  Op::FConvert, Op::Bitcast}) {
        VV_CHECK(has(ops, op));
    }
    const std::set<uint32_t> caps = capabilitiesIn(words);
    for (spv::Capability c : {spv::Capability::Shader, spv::Capability::Int8, spv::Capability::Int16, spv::Capability::Int64,
                              spv::Capability::Float16, spv::Capability::Float64}) {
        VV_CHECK(caps.count(static_cast<uint32_t>(c)) == 1);
    }
}

VV_TEST(bool_logic_and_bool_conversions)
{
    Builder b;
    const ir::TypeId i1 = b.scalar(ir::TypeKind::Bool), i32 = b.scalar(ir::TypeKind::Int, 32);
    const ir::TypeId f32 = b.scalar(ir::TypeKind::Float, 32);
    using O = ir::Opcode;
    using P = ir::Predicate;
    const ir::ValueRef t = b.intConst(i1, 1), f = b.intConst(i1, 0);
    ir::ValueRef c = b.inst(O::And, i1, {t, f});
    c = b.inst(O::Or, i1, {c, t});
    c = b.inst(O::Xor, i1, {c, t});
    c = b.inst(O::ICmp, i1, {c, f}, P::IcmpEq);
    c = b.inst(O::ICmp, i1, {c, t}, P::IcmpNe);
    b.inst(O::ZExt, i32, {c});
    b.inst(O::SExt, i32, {c});
    b.inst(O::UIToFP, f32, {c});
    b.inst(O::SIToFP, f32, {c});
    b.inst(O::Trunc, i1, {b.intConst(i32, 6)});
    b.ret();
    const std::set<uint32_t> ops = generateOk(b.m, "bool_logic");
    for (Op op : {Op::LogicalAnd, Op::LogicalOr, Op::LogicalNotEqual, Op::LogicalEqual, Op::Select, Op::BitwiseAnd,
                  Op::INotEqual}) {
        VV_CHECK(has(ops, op));
    }
}

VV_TEST(vectors_constants_and_element_access)
{
    Builder b;
    const ir::TypeId i32 = b.scalar(ir::TypeKind::Int, 32), f32 = b.scalar(ir::TypeKind::Float, 32);
    const ir::TypeId i1 = b.scalar(ir::TypeKind::Bool);
    const ir::TypeId v2i = b.vec(i32, 2), v4f = b.vec(f32, 4), v4b = b.vec(i1, 4);
    using O = ir::Opcode;
    const ir::ValueRef position = b.aggregate(v2i, {b.intConst(i32, 3), b.intConst(i32, 9)});
    const ir::ValueRef zero = b.special(v4f, ir::ConstantKind::ZeroAggregate);
    const ir::ValueRef ones = b.aggregate(v4f, {b.floatConst(f32, 1), b.floatConst(f32, 1), b.floatConst(f32, 1),
                                                b.floatConst(f32, 1)});
    const ir::ValueRef y = b.inst(O::ExtractElement, i32, {position, b.intConst(i32, 1)});
    b.inst(O::ExtractElement, i32, {position, y});  // 동적 첨자
    const ir::ValueRef sum = b.inst(O::FAdd, v4f, {zero, ones});
    const ir::ValueRef inserted = b.inst(O::InsertElement, v4f, {sum, b.floatConst(f32, 2), b.intConst(i32, 0)});
    b.inst(O::InsertElement, v4f, {inserted, b.floatConst(f32, 4), y});  // 동적 첨자
    const ir::ValueRef mask = b.inst(O::FCmp, v4b, {sum, ones}, ir::Predicate::FcmpOlt);
    b.inst(O::Select, v4f, {mask, sum, ones});
    b.inst(O::Add, i32, {b.special(i32, ir::ConstantKind::Undef), b.special(i32, ir::ConstantKind::Poison)});
    b.ret();
    const std::set<uint32_t> ops = generateOk(b.m, "vectors");
    for (Op op : {Op::TypeVector, Op::ConstantComposite, Op::ConstantNull, Op::CompositeExtract, Op::VectorExtractDynamic,
                  Op::CompositeInsert, Op::VectorInsertDynamic, Op::FOrdLessThan, Op::Undef}) {
        VV_CHECK(has(ops, op));
    }
}

VV_TEST(later_stages_are_reported_with_work_items)
{
    using O = ir::Opcode;
    {
        Builder b;  // 포인터 피연산자가 없는 load는 잘못된 내부 표현 → 지원 밖으로 끝남(죽지 않음)
        b.inst(O::Load, b.scalar(ir::TypeKind::Int, 32), {});
        b.ret();
        const spv::GenerateResult r = spv::generate(b.m);
        VV_CHECK(r.status == GenerateStatus::Unsupported);
    }
    {
        Builder b;  // 지원 밖 명령은 이름을 담은 Unsupported
        ir::ValueRef v = b.inst(O::Unsupported, b.scalar(ir::TypeKind::Void), {});
        b.m.kernel.instructions[v.index].opcodeName = "atomicrmw";
        b.ret();
        const spv::GenerateResult r = spv::generate(b.m);
        VV_CHECK(r.status == GenerateStatus::Unsupported && r.error.find("atomicrmw") != std::string::npos);
    }
    {
        Builder b;  // i24는 지원 밖
        const ir::TypeId i24 = b.scalar(ir::TypeKind::Int, 24);
        b.inst(O::Add, i24, {b.intConst(i24, 1), b.intConst(i24, 2)});
        b.ret();
        const spv::GenerateResult r = spv::generate(b.m);
        VV_CHECK(r.status == GenerateStatus::Unsupported && r.error.find("i24") != std::string::npos);
    }
}

VV_TEST(half_precision_constant_bits)
{
    VV_CHECK_EQ(spv::toHalfBits(1.0), uint16_t{0x3C00});
    VV_CHECK_EQ(spv::toHalfBits(-2.0), uint16_t{0xC000});
    VV_CHECK_EQ(spv::toHalfBits(0.5), uint16_t{0x3800});
    VV_CHECK_EQ(spv::toHalfBits(65504.0), uint16_t{0x7BFF});
    VV_CHECK_EQ(spv::toHalfBits(1e6), uint16_t{0x7C00});
    VV_CHECK_EQ(spv::toHalfBits(std::ldexp(1.0, -24)), uint16_t{0x0001});
    VV_CHECK_EQ(spv::toHalfBits(0.1), uint16_t{0x2E66});
    VV_CHECK_EQ(spv::toHalfBits(-0.0), uint16_t{0x8000});
    VV_CHECK_EQ(spv::toHalfBits(std::nan("")), uint16_t{0x7E00});
}
