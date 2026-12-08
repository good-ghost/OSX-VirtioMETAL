// 구조화 제어 흐름 시험 (P12, WI-12.005, 재작성·switch WI-16.002).
// 기준 커널에 나오는 모양(matmul의 합류 공유와 블록 하나짜리 반복문, prefix_sum의 머리 분기와 continue 합류)을 포함해
// 흐름 그래프를 직접 만들고, 생성한 모듈을 .spv로 남겨 build.sh가 spirv-val로 검증한다.
#include "IrBuilder.hpp"
#include "Test.hpp"

#include "spirv/Generator.hpp"
#include "spirv/Spirv.hpp"
#include "vvair2spv/vvair2spv.h"

#include <map>
#include <string>

using namespace vvair2spv;
using P = ir::Predicate;
using spv::GenerateStatus;
using spv::Op;

namespace {

std::map<uint32_t, int> opcodeCounts(const std::vector<uint32_t> &words)
{
    std::map<uint32_t, int> counts;
    for (size_t i = 5; i < words.size();) {
        const uint32_t count = words[i] >> 16;
        counts[words[i] & 0xFFFFu]++;
        if (count == 0) {
            break;
        }
        i += count;
    }
    return counts;
}

int countOf(const std::map<uint32_t, int> &counts, Op op)
{
    const auto found = counts.find(static_cast<uint32_t>(op));
    return found == counts.end() ? 0 : found->second;
}

std::map<uint32_t, int> generateOk(const ir::Module &module, const std::string &name)
{
    const spv::GenerateResult result = spv::generate(module);
    if (result.status != GenerateStatus::Ok) {
        test::fail(__FILE__, __LINE__, name + ": " + result.error);
        return {};
    }
    test::writeSpirv("cf_" + name, result.words);
    return opcodeCounts(result.words);
}

std::string generateError(const ir::Module &module)
{
    const spv::GenerateResult result = spv::generate(module);
    return result.status == GenerateStatus::Unsupported ? result.error : "(status " + std::to_string(static_cast<int>(result.status)) + ")";
}

}  // namespace

// if (c) x = a + b; 뒤 블록에서 phi
VV_TEST(if_then_with_phi)
{
    test::IrBuilder b;
    const uint32_t then = b.newBlock(), join = b.newBlock();
    const ir::ValueRef c = b.cmp(P::IcmpUgt, b.intConst(b.i32(), 5), b.intConst(b.i32(), 3));
    b.condBr(c, then, join);
    b.at(then);
    const ir::ValueRef x = b.add(b.intConst(b.i32(), 1), b.intConst(b.i32(), 2));
    b.br(join);
    b.at(join);
    b.phi(b.i32(), {{x, then}, {b.intConst(b.i32(), 0), 0}});
    b.ret();
    const auto counts = generateOk(b.m, "if_then");
    VV_CHECK_EQ(countOf(counts, Op::SelectionMerge), 1);
    VV_CHECK_EQ(countOf(counts, Op::Phi), 1);
    VV_CHECK_EQ(countOf(counts, Op::BranchConditional), 1);
}

VV_TEST(if_else_with_phi)
{
    test::IrBuilder b;
    const uint32_t left = b.newBlock(), right = b.newBlock(), join = b.newBlock();
    b.condBr(b.cmp(P::IcmpEq, b.intConst(b.i32(), 1), b.intConst(b.i32(), 2)), left, right);
    b.at(left);
    const ir::ValueRef l = b.add(b.intConst(b.i32(), 1), b.intConst(b.i32(), 1));
    b.br(join);
    b.at(right);
    const ir::ValueRef r = b.add(b.intConst(b.i32(), 2), b.intConst(b.i32(), 2));
    b.br(join);
    b.at(join);
    b.phi(b.i32(), {{l, left}, {r, right}});
    b.ret();
    const auto counts = generateOk(b.m, "if_else");
    VV_CHECK_EQ(countOf(counts, Op::SelectionMerge), 1);
}

// matmul 앞부분: 두 분기가 같은 블록(ret)으로 합류한다. 안쪽 분기에는 전달 블록이 생겨야 한다.
VV_TEST(nested_selections_sharing_merge)
{
    test::IrBuilder b;
    const uint32_t second = b.newBlock(), inner = b.newBlock(), exit = b.newBlock();
    b.condBr(b.cmp(P::IcmpUlt, b.intConst(b.i32(), 1), b.intConst(b.i32(), 2)), second, exit);
    b.at(second);
    b.condBr(b.cmp(P::IcmpUlt, b.intConst(b.i32(), 3), b.intConst(b.i32(), 4)), inner, exit);
    b.at(inner);
    b.add(b.intConst(b.i32(), 5), b.intConst(b.i32(), 6));
    b.br(exit);
    b.at(exit);
    b.ret();
    const auto counts = generateOk(b.m, "shared_merge");
    VV_CHECK_EQ(countOf(counts, Op::SelectionMerge), 2);
    VV_CHECK(countOf(counts, Op::Label) >= 5);  // 원래 4개 + 전달 블록
}

// matmul 반복문: 블록 하나가 자기 자신으로 돌아가고, 반복문 출구가 앞의 분기(가드)의 합류 블록과 같다.
VV_TEST(guarded_single_block_loop)
{
    test::IrBuilder b;
    const uint32_t loop = b.newBlock(), done = b.newBlock();
    const ir::ValueRef n = b.intConst(b.i32(), 8);
    b.condBr(b.cmp(P::IcmpEq, n, b.intConst(b.i32(), 0)), done, loop);
    b.at(loop);
    const ir::ValueRef i = b.phi(b.i32(), {{b.intConst(b.i32(), 0), 0}, {b.intConst(b.i32(), 0), loop}});
    const ir::ValueRef sum = b.phi(b.i32(), {{b.intConst(b.i32(), 0), 0}, {b.intConst(b.i32(), 0), loop}});
    const ir::ValueRef next = b.add(i, b.intConst(b.i32(), 1));
    const ir::ValueRef total = b.add(sum, i);
    b.setPhiValue(i, 1, next);
    b.setPhiValue(sum, 1, total);
    b.condBr(b.cmp(P::IcmpEq, next, n), done, loop);
    b.at(done);
    b.phi(b.i32(), {{b.intConst(b.i32(), 0), 0}, {total, loop}});
    b.ret();
    const auto counts = generateOk(b.m, "single_block_loop");
    VV_CHECK_EQ(countOf(counts, Op::LoopMerge), 1);
    VV_CHECK_EQ(countOf(counts, Op::SelectionMerge), 1);
}

// prefix_sum 반복문: 머리에 조건 분기가 있고 두 갈래가 continue 블록에서 phi로 합류한다. 가드로 앞에서 건너뛸 수 있다.
VV_TEST(loop_with_header_branch_into_continue)
{
    test::IrBuilder b;
    const uint32_t header = b.newBlock(), side = b.newBlock(), latch = b.newBlock(), exit = b.newBlock();
    const ir::ValueRef size = b.intConst(b.i32(), 64);
    b.condBr(b.cmp(P::IcmpUgt, size, b.intConst(b.i32(), 1)), header, exit);
    b.at(header);
    const ir::ValueRef stride = b.phi(b.i32(), {{b.intConst(b.i32(), 1), 0}, {b.intConst(b.i32(), 0), latch}});
    b.condBr(b.cmp(P::IcmpUgt, stride, b.intConst(b.i32(), 3)), latch, side);
    b.at(side);
    const ir::ValueRef v = b.add(stride, b.intConst(b.i32(), 7));
    b.br(latch);
    b.at(latch);
    const ir::ValueRef picked = b.phi(b.i32(), {{v, side}, {b.intConst(b.i32(), 0), header}});
    b.add(picked, picked);
    const ir::ValueRef doubled = b.inst(ir::Opcode::Shl, b.i32(), {stride, b.intConst(b.i32(), 1)});
    b.setPhiValue(stride, 1, doubled);
    b.condBr(b.cmp(P::IcmpUlt, doubled, size), header, exit);
    b.at(exit);
    b.ret();
    const auto counts = generateOk(b.m, "header_branch_loop");
    VV_CHECK_EQ(countOf(counts, Op::LoopMerge), 1);
    VV_CHECK_EQ(countOf(counts, Op::SelectionMerge), 2);  // 가드와 반복문 몸체의 분기
}

// 뒤 간선이 둘인 반복문(두 갈래가 각자 머리로 돌아감): continue 블록 하나로 모아야 한다. 출구는 머리에서 나간다.
VV_TEST(loop_with_two_latches)
{
    test::IrBuilder b;
    const uint32_t header = b.newBlock(), body = b.newBlock(), a = b.newBlock(), c = b.newBlock(), exit = b.newBlock();
    b.br(header);
    b.at(header);
    const ir::ValueRef i =
        b.phi(b.i32(), {{b.intConst(b.i32(), 0), 0}, {b.intConst(b.i32(), 0), a}, {b.intConst(b.i32(), 0), c}});
    b.condBr(b.cmp(P::IcmpUlt, i, b.intConst(b.i32(), 10)), body, exit);
    b.at(body);
    b.condBr(b.cmp(P::IcmpUlt, i, b.intConst(b.i32(), 5)), a, c);
    b.at(a);
    const ir::ValueRef ia = b.add(i, b.intConst(b.i32(), 1));
    b.br(header);
    b.at(c);
    const ir::ValueRef ic = b.add(i, b.intConst(b.i32(), 2));
    b.br(header);
    b.setPhiValue(i, 1, ia);
    b.setPhiValue(i, 2, ic);
    b.at(exit);
    b.ret();
    const auto counts = generateOk(b.m, "two_latches");
    VV_CHECK_EQ(countOf(counts, Op::LoopMerge), 1);
    VV_CHECK(countOf(counts, Op::Phi) >= 2);  // 머리의 phi + 모은 continue 블록의 phi
}

// while 반복문과 몸체 중간의 break: 머리와 몸체가 같은 출구로 나간다(출구는 하나).
VV_TEST(while_loop_with_break)
{
    test::IrBuilder b;
    const uint32_t header = b.newBlock(), body = b.newBlock(), latch = b.newBlock(), exit = b.newBlock();
    b.br(header);
    b.at(header);
    const ir::ValueRef i = b.phi(b.i32(), {{b.intConst(b.i32(), 0), 0}, {b.intConst(b.i32(), 0), latch}});
    b.condBr(b.cmp(P::IcmpUlt, i, b.intConst(b.i32(), 10)), body, exit);
    b.at(body);
    b.condBr(b.cmp(P::IcmpEq, i, b.intConst(b.i32(), 7)), exit, latch);
    b.at(latch);
    b.setPhiValue(i, 1, b.add(i, b.intConst(b.i32(), 1)));
    b.br(header);
    b.at(exit);
    b.ret();
    const auto counts = generateOk(b.m, "while_break");
    VV_CHECK_EQ(countOf(counts, Op::LoopMerge), 1);
}

// 겹친 반복문(바깥 반복문 안에 안쪽 반복문)
VV_TEST(nested_loops)
{
    test::IrBuilder b;
    const uint32_t outer = b.newBlock(), inner = b.newBlock(), outerLatch = b.newBlock(), exit = b.newBlock();
    b.br(outer);
    b.at(outer);
    const ir::ValueRef i = b.phi(b.i32(), {{b.intConst(b.i32(), 0), 0}, {b.intConst(b.i32(), 0), outerLatch}});
    b.br(inner);
    b.at(inner);
    const ir::ValueRef j = b.phi(b.i32(), {{b.intConst(b.i32(), 0), outer}, {b.intConst(b.i32(), 0), inner}});
    const ir::ValueRef j2 = b.add(j, b.intConst(b.i32(), 1));
    b.setPhiValue(j, 1, j2);
    b.condBr(b.cmp(P::IcmpUlt, j2, b.intConst(b.i32(), 4)), inner, outerLatch);
    b.at(outerLatch);
    const ir::ValueRef i2 = b.add(i, j2);
    b.setPhiValue(i, 1, i2);
    b.condBr(b.cmp(P::IcmpUlt, i2, b.intConst(b.i32(), 100)), outer, exit);
    b.at(exit);
    b.ret();
    const auto counts = generateOk(b.m, "nested_loops");
    VV_CHECK_EQ(countOf(counts, Op::LoopMerge), 2);
}

VV_TEST(irreducible_flow_is_reported)
{
    // 비가역: 입구에서 두 블록으로 들어가 서로 오간다(재작성으로도 고치지 않음, REQ-101)
    test::IrBuilder b;
    const uint32_t x = b.newBlock(), y = b.newBlock(), exit = b.newBlock();
    b.condBr(b.cmp(P::IcmpEq, b.intConst(b.i32(), 1), b.intConst(b.i32(), 1)), x, y);
    b.at(x);
    b.condBr(b.cmp(P::IcmpEq, b.intConst(b.i32(), 2), b.intConst(b.i32(), 2)), y, exit);
    b.at(y);
    b.condBr(b.cmp(P::IcmpEq, b.intConst(b.i32(), 3), b.intConst(b.i32(), 3)), x, exit);
    b.at(exit);
    b.ret();
    VV_CHECK(generateError(b.m).find("irreducible") != std::string::npos);
}

// 아래는 WI-16.002 전에는 거부하던 모양이다(재작성 뒤 구조화, CfgRewrite.hpp).

// 출구가 두 곳인 반복문(break와 return): 선택 값으로 출구를 하나로 모은다.
VV_TEST(loop_with_two_exits)
{
    test::IrBuilder b;
    const uint32_t header = b.newBlock(), body = b.newBlock(), exitA = b.newBlock(), exitB = b.newBlock();
    b.br(header);
    b.at(header);
    const ir::ValueRef i = b.phi(b.i32(), {{b.intConst(b.i32(), 0), 0}, {b.intConst(b.i32(), 0), body}});
    b.condBr(b.cmp(P::IcmpEq, i, b.intConst(b.i32(), 9)), exitA, body);
    b.at(body);
    const ir::ValueRef next = b.add(i, b.intConst(b.i32(), 1));
    b.setPhiValue(i, 1, next);
    b.condBr(b.cmp(P::IcmpUlt, next, b.intConst(b.i32(), 100)), header, exitB);
    b.at(exitA);
    b.add(i, b.intConst(b.i32(), 5));  // 반복문 안에서 정의한 값을 출구 뒤에서 쓴다(SSA 복구)
    b.ret();
    b.at(exitB);
    b.add(next, b.intConst(b.i32(), 6));
    b.ret();
    const auto counts = generateOk(b.m, "loop_with_two_exits");
    VV_CHECK_EQ(countOf(counts, Op::LoopMerge), 1);
    VV_CHECK_EQ(countOf(counts, Op::Return), 1);
}

// 한쪽이 먼저 끝나는 분기: 반환을 하나로 모은다.
VV_TEST(early_return)
{
    test::IrBuilder b;
    const uint32_t early = b.newBlock(), late = b.newBlock();
    b.condBr(b.cmp(P::IcmpEq, b.intConst(b.i32(), 1), b.intConst(b.i32(), 2)), early, late);
    b.at(early);
    b.ret();
    b.at(late);
    b.ret();
    const auto counts = generateOk(b.m, "early_return");
    VV_CHECK_EQ(countOf(counts, Op::SelectionMerge), 1);
    VV_CHECK_EQ(countOf(counts, Op::Return), 1);
}

// then 갈래가 else 갈래 블록으로 들어간다(WI-12.007 무작위 입력에서 나온 모양, 짧은 회로와 같은 꼴): 꼬리를 복제한다.
VV_TEST(branch_into_other_arm)
{
    test::IrBuilder b;
    const uint32_t then = b.newBlock(), other = b.newBlock(), join = b.newBlock();
    const ir::ValueRef c = b.add(b.intConst(b.i32(), 1), b.intConst(b.i32(), 2));
    b.condBr(b.cmp(P::IcmpEq, c, b.intConst(b.i32(), 3)), then, other);
    b.at(then);
    b.condBr(b.cmp(P::IcmpEq, c, b.intConst(b.i32(), 4)), other, join);
    b.at(other);
    const ir::ValueRef o = b.add(c, b.intConst(b.i32(), 10));
    b.br(join);
    b.at(join);
    const ir::ValueRef p = b.phi(b.i32(), {{c, then}, {o, other}});
    b.add(p, b.intConst(b.i32(), 1));
    b.ret();
    const auto counts = generateOk(b.m, "branch_into_other_arm");
    VV_CHECK_EQ(countOf(counts, Op::SelectionMerge), 2);
}

// 반복문 안 조건문 갈래 안의 break: break를 continue 앞 모음 블록으로 모은다.
VV_TEST(break_inside_selection)
{
    test::IrBuilder b;
    const uint32_t header = b.newBlock(), check = b.newBlock(), stop = b.newBlock(), keep = b.newBlock(), latch = b.newBlock(),
                   exit = b.newBlock();
    b.br(header);
    b.at(header);
    const ir::ValueRef i = b.phi(b.i32(), {{b.intConst(b.i32(), 0), 0}, {b.intConst(b.i32(), 0), latch}});
    b.condBr(b.cmp(P::IcmpUgt, i, b.intConst(b.i32(), 5)), check, keep);
    b.at(check);
    b.condBr(b.cmp(P::IcmpEq, i, b.intConst(b.i32(), 7)), stop, keep);
    b.at(stop);
    const ir::ValueRef found = b.add(i, b.intConst(b.i32(), 100));
    b.br(exit);
    b.at(keep);
    b.br(latch);
    b.at(latch);
    const ir::ValueRef next = b.add(i, b.intConst(b.i32(), 1));
    b.setPhiValue(i, 1, next);
    b.condBr(b.cmp(P::IcmpUlt, next, b.intConst(b.i32(), 10)), header, exit);
    b.at(exit);
    const ir::ValueRef result = b.phi(b.i32(), {{found, stop}, {next, latch}});
    b.add(result, b.intConst(b.i32(), 1));
    b.ret();
    const auto counts = generateOk(b.m, "break_inside_selection");
    VV_CHECK_EQ(countOf(counts, Op::LoopMerge), 1);
}

// switch: 경우 둘과 기본, 기본 대상이 unreachable인 모양, 반복문 안에서 경우가 반복문 합류로 바로 가는 모양.
VV_TEST(switch_shapes)
{
    {
        test::IrBuilder b;
        const uint32_t one = b.newBlock(), two = b.newBlock(), other = b.newBlock(), join = b.newBlock();
        const ir::ValueRef v = b.add(b.intConst(b.i32(), 1), b.intConst(b.i32(), 2));
        b.inst(ir::Opcode::Switch, b.voidType(), {v, b.intConst(b.i32(), 1), b.intConst(b.i32(), 2), b.intConst(b.i32(), 5)},
               P::IcmpEq, {other, one, two, two});
        b.at(one);
        b.br(join);
        b.at(two);
        b.br(join);
        b.at(other);
        b.br(join);
        b.at(join);
        b.phi(b.i32(), {{b.intConst(b.i32(), 10), one}, {b.intConst(b.i32(), 20), two}, {b.intConst(b.i32(), 20), two},
                        {b.intConst(b.i32(), 30), other}});
        b.ret();
        const auto counts = generateOk(b.m, "switch_basic");
        VV_CHECK_EQ(countOf(counts, Op::Switch), 1);
        VV_CHECK_EQ(countOf(counts, Op::SelectionMerge), 1);
    }
    {
        test::IrBuilder b;
        const uint32_t one = b.newBlock(), two = b.newBlock(), dead = b.newBlock(), join = b.newBlock();
        const ir::ValueRef v = b.add(b.intConst(b.i32(), 1), b.intConst(b.i32(), 2));
        b.inst(ir::Opcode::Switch, b.voidType(), {v, b.intConst(b.i32(), 0), b.intConst(b.i32(), 1)}, P::IcmpEq, {dead, one, two});
        b.at(one);
        b.br(join);
        b.at(two);
        b.br(join);
        b.at(dead);
        b.inst(ir::Opcode::Unreachable, b.voidType(), {});
        b.at(join);
        b.ret();
        const auto counts = generateOk(b.m, "switch_unreachable_default");
        VV_CHECK_EQ(countOf(counts, Op::Switch), 1);
    }
    {
        test::IrBuilder b;
        const uint32_t header = b.newBlock(), body = b.newBlock(), latch = b.newBlock(), exit = b.newBlock();
        b.br(header);
        b.at(header);
        const ir::ValueRef i = b.phi(b.i32(), {{b.intConst(b.i32(), 0), 0}, {b.intConst(b.i32(), 0), latch}});
        b.inst(ir::Opcode::Switch, b.voidType(), {i, b.intConst(b.i32(), 3), b.intConst(b.i32(), 4)}, P::IcmpEq,
               {latch, exit, body});
        b.at(body);
        b.br(latch);
        b.at(latch);
        const ir::ValueRef next = b.add(i, b.intConst(b.i32(), 1));
        b.setPhiValue(i, 1, next);
        b.condBr(b.cmp(P::IcmpUlt, next, b.intConst(b.i32(), 10)), header, exit);
        b.at(exit);
        b.ret();
        const auto counts = generateOk(b.m, "switch_in_loop");
        VV_CHECK_EQ(countOf(counts, Op::Switch), 1);
        VV_CHECK_EQ(countOf(counts, Op::LoopMerge), 1);
    }
}

// Metal이 컴파일한 시험 커널(control.metal): 전에는 거부하던 것 포함 모두 변환되고, RADV 실행 비교용 .spv를 남긴다
// (converter/run-kernels.sh, tools/kernel-run.cpp).
VV_TEST(control_fixtures_convert)
{
    const char *const kernels[] = {"short_circuit", "early_return", "switch",        "switch_fallthrough",
                                   "loop_break",    "loop_return",  "loop_continue", "nested_return"};
    for (const char *kernel : kernels) {
        const std::string name = std::string("control_") + kernel;
        const std::vector<uint8_t> bitcode = test::readFixture(std::string("control.") + kernel + ".bc");
        vvair2spv_result result;
        const vvair2spv_status status = vvair2spv_convert(bitcode.data(), bitcode.size(), name.c_str(), &result);
        if (status != VVAIR2SPV_OK) {
            test::fail(__FILE__, __LINE__, name + ": " + (result.error != nullptr ? result.error : "no reason"));
        } else {
            const std::vector<uint32_t> words(result.words, result.words + result.word_count);
            test::writeSpirv(name, words);
            const auto counts = opcodeCounts(words);
            if (std::string(kernel).rfind("switch", 0) == 0) {
                VV_CHECK_EQ(countOf(counts, Op::Switch), 1);
            }
        }
        vvair2spv_result_free(&result);
    }
}
