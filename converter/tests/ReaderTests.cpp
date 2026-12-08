// AIR 리더 시험 (P12, WI-12.003). 기대값은 기준 커널 소스(tests/metal/kernels/*.metal)와 그 AIR(METAL-ANALYSIS MA-27)에서 온 것이다.
#include "Test.hpp"

#include "air/AirReader.hpp"
#include "air/BitcodeWrapper.hpp"

#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

using namespace vvair2spv;

namespace {

air::ReadResult readFixture(const std::string &fixture, const std::string &kernel, std::vector<uint8_t> &storage)
{
    storage = test::readFixture(fixture);
    const air::WrapperResult wrapper = air::extractBitcode(storage.data(), storage.size());
    if (!wrapper.ok) {
        air::ReadResult failed;
        failed.error = wrapper.error;
        return failed;
    }
    return air::readKernel(wrapper.bitcode, kernel);
}

std::string kernelOf(const std::string &fixture)
{
    return fixture.substr(0, fixture.find('.'));
}

std::vector<ir::Opcode> opcodesOf(const ir::Function &function, uint32_t block)
{
    std::vector<ir::Opcode> opcodes;
    for (uint32_t index : function.blocks[block].instructions) {
        opcodes.push_back(function.instructions[index].opcode);
    }
    return opcodes;
}

size_t count(const ir::Function &function, ir::Opcode opcode)
{
    size_t n = 0;
    for (const ir::Instruction &instruction : function.instructions) {
        n += instruction.opcode == opcode ? 1 : 0;
    }
    return n;
}

bool validReference(const ir::Module &module, const ir::ValueRef &ref)
{
    switch (ref.kind) {
    case ir::ValueKind::Argument: return ref.index < module.kernel.arguments.size();
    case ir::ValueKind::Instruction: return ref.index < module.kernel.instructions.size();
    case ir::ValueKind::Constant: return ref.index < module.constants.size();
    case ir::ValueKind::None: return false;
    }
    return false;
}

}  // namespace

// 8개 fixture 모두: 읽기 성공, 지원 밖 명령 없음, 모든 피연산자·블록·형식 번호가 범위 안.
VV_TEST(all_fixtures_read_with_valid_references)
{
    for (const std::string &fixture : test::functionBitcodeFixtures()) {
        std::vector<uint8_t> storage;
        const air::ReadResult result = readFixture(fixture, kernelOf(fixture), storage);
        if (result.status != air::ReadStatus::Ok) {
            test::fail(__FILE__, __LINE__, fixture + ": " + result.error);
            continue;
        }
        const ir::Module &module = result.module;
        VV_CHECK(module.targetTriple.rfind("air64", 0) == 0);
        VV_CHECK(module.airVersion == (std::vector<uint32_t>{2, 7, 0}));
        VV_CHECK_EQ(count(module.kernel, ir::Opcode::Unsupported), size_t{0});
        size_t inBlocks = 0;
        for (const ir::Block &block : module.kernel.blocks) {
            inBlocks += block.instructions.size();
        }
        VV_CHECK_EQ(inBlocks, module.kernel.instructions.size());
        for (const ir::Instruction &instruction : module.kernel.instructions) {
            VV_CHECK(instruction.type < module.types.size());
            for (const ir::ValueRef &operand : instruction.operands) {
                if (!validReference(module, operand)) {
                    test::fail(__FILE__, __LINE__, fixture + ": bad operand in " + instruction.opcodeName);
                }
            }
            for (uint32_t block : instruction.blocks) {
                VV_CHECK(block < module.kernel.blocks.size());
            }
        }
        // 모든 블록은 br 또는 ret으로 끝난다.
        for (const ir::Block &block : module.kernel.blocks) {
            const ir::Opcode last = module.kernel.instructions[block.instructions.back()].opcode;
            VV_CHECK(last == ir::Opcode::Br || last == ir::Opcode::Ret);
        }
    }
}

VV_TEST(add_arrays_arguments_and_blocks)
{
    std::vector<uint8_t> storage;
    const air::ReadResult result = readFixture("add_arrays.source.bc", "add_arrays", storage);
    VV_CHECK(result.status == air::ReadStatus::Ok);
    if (result.status != air::ReadStatus::Ok) {
        return;
    }
    const ir::Function &f = result.module.kernel;
    VV_CHECK(f.name == "add_arrays");
    VV_CHECK_EQ(f.arguments.size(), size_t{5});
    const char *names[] = {"a", "b", "out", "count", "index"};
    const uint32_t spaces[] = {1, 1, 1, 2};
    const ir::Access access[] = {ir::Access::Read, ir::Access::Read, ir::Access::ReadWrite, ir::Access::Read};
    for (uint32_t i = 0; i < 5 && i < f.arguments.size(); ++i) {
        VV_CHECK(f.arguments[i].name == names[i]);
    }
    for (uint32_t i = 0; i < 4 && i < f.arguments.size(); ++i) {
        const ir::Argument &arg = f.arguments[i];
        VV_CHECK(arg.role == ir::ArgumentRole::Buffer);
        VV_CHECK(arg.locationIndex.has_value() && *arg.locationIndex == i);
        VV_CHECK_EQ(arg.addressSpace, spaces[i]);
        VV_CHECK(arg.access == access[i]);
        VV_CHECK(result.module.types[arg.type].kind == ir::TypeKind::Pointer);
        VV_CHECK_EQ(result.module.types[arg.type].addressSpace, spaces[i]);
    }
    VV_CHECK(f.arguments[3].bufferSize.has_value() && *f.arguments[3].bufferSize == 4u);
    VV_CHECK(f.arguments[4].role == ir::ArgumentRole::ThreadPositionInGrid);
    VV_CHECK(result.module.types[f.arguments[4].type].kind == ir::TypeKind::Int);
    VV_CHECK_EQ(f.blocks.size(), size_t{3});
    using O = ir::Opcode;
    VV_CHECK((opcodesOf(f, 0) == std::vector<O>{O::Load, O::ICmp, O::Br}));
    VV_CHECK((opcodesOf(f, 1) == std::vector<O>{O::ZExt, O::GetElementPtr, O::GetElementPtr, O::GetElementPtr, O::Load,
                                                 O::Load, O::FAdd, O::Store, O::Br}));
    VV_CHECK((opcodesOf(f, 2) == std::vector<O>{O::Ret}));
    VV_CHECK(f.instructions[f.blocks[0].instructions[1]].predicate == ir::Predicate::IcmpUgt);
    const ir::Instruction &branch = f.instructions[f.blocks[0].instructions[2]];
    VV_CHECK((branch.blocks == std::vector<uint32_t>{1, 2}));
}

VV_TEST(matmul_vector_position_struct_and_loop)
{
    std::vector<uint8_t> storage;
    const air::ReadResult result = readFixture("matmul.source.bc", "matmul", storage);
    VV_CHECK(result.status == air::ReadStatus::Ok);
    if (result.status != air::ReadStatus::Ok) {
        return;
    }
    const ir::Module &m = result.module;
    const ir::Argument &position = m.kernel.arguments.at(4);
    VV_CHECK(position.role == ir::ArgumentRole::ThreadPositionInGrid);
    VV_CHECK(position.argTypeName == "uint2");
    VV_CHECK(m.types[position.type].kind == ir::TypeKind::Vector && m.types[position.type].count == 2);
    VV_CHECK(m.kernel.arguments.at(3).argTypeName == "MatmulShape");
    bool shape = false;
    for (const ir::Instruction &instruction : m.kernel.instructions) {
        if (instruction.opcode == ir::Opcode::GetElementPtr) {
            const ir::Type &source = m.types[instruction.sourceElementType];
            if (source.kind == ir::TypeKind::Struct && source.fields.size() == 3) {
                shape = true;
            }
        }
    }
    VV_CHECK(shape);
    VV_CHECK(count(m.kernel, ir::Opcode::Phi) >= 2);
    VV_CHECK(count(m.kernel, ir::Opcode::ExtractElement) == 2);
}

VV_TEST(threadgroup_kernels_have_barriers_and_builtins)
{
    for (const char *kernel : {"prefix_sum", "reduce_sum"}) {
        std::vector<uint8_t> storage;
        const air::ReadResult result = readFixture(std::string(kernel) + ".source.bc", kernel, storage);
        VV_CHECK(result.status == air::ReadStatus::Ok);
        if (result.status != air::ReadStatus::Ok) {
            continue;
        }
        const ir::Function &f = result.module.kernel;
        const ir::Argument &scratch = f.arguments.at(3);
        VV_CHECK(scratch.role == ir::ArgumentRole::Buffer && scratch.addressSpace == 3u);
        VV_CHECK(f.arguments.at(4).role == ir::ArgumentRole::ThreadPositionInThreadgroup);
        VV_CHECK(f.arguments.at(5).role == ir::ArgumentRole::ThreadsPerThreadgroup);
        VV_CHECK(f.arguments.at(6).role == ir::ArgumentRole::ThreadgroupPositionInGrid);
        size_t barriers = 0;
        for (const ir::Instruction &instruction : f.instructions) {
            if (instruction.opcode == ir::Opcode::Call) {
                VV_CHECK(instruction.callee == "air.wg.barrier");
                VV_CHECK_EQ(instruction.operands.size(), size_t{2});
                ++barriers;
            }
        }
        VV_CHECK(barriers >= 2);
    }
}

// 래퍼는 맞지만 비트코드가 망가진 입력은 원인을 담은 오류로 끝난다(프로세스는 죽지 않는다).
VV_TEST(unreadable_bitcode_reports_reason)
{
    std::vector<uint8_t> storage = test::readFixture("add_arrays.source.bc");
    const air::WrapperResult wrapper = air::extractBitcode(storage.data(), storage.size());
    VV_CHECK(wrapper.ok);
    if (!wrapper.ok) {
        return;
    }
    // 비트코드 매직 뒤를 0으로 지운다(첫 블록부터 읽을 수 없음).
    std::vector<uint8_t> broken(wrapper.bitcode.data, wrapper.bitcode.data + wrapper.bitcode.size);
    std::memset(broken.data() + 4, 0, broken.size() - 4);
    const air::ReadResult zeroed = air::readKernel({broken.data(), broken.size()}, "add_arrays");
    VV_CHECK(zeroed.status == air::ReadStatus::InvalidInput);
    VV_CHECK(zeroed.error.find("cannot read bitcode") != std::string::npos);
    // 뒤 절반을 잘라 낸 비트코드
    std::vector<uint8_t> half(wrapper.bitcode.data, wrapper.bitcode.data + (wrapper.bitcode.size / 2 / 4 * 4));
    const air::ReadResult truncated = air::readKernel({half.data(), half.size()}, "add_arrays");
    VV_CHECK(truncated.status == air::ReadStatus::InvalidInput);
    VV_CHECK(!truncated.error.empty());
    std::printf("  zeroed: %s\n  truncated: %s\n", zeroed.error.c_str(), truncated.error.c_str());
}
