// 기준 커널 전체 변환 시험 (P12, WI-12.006, WI-12.005의 spirv-val 판정 포함).
// fixture 8개(우리 장치의 함수 객체가 준 -bitcodeData)를 C API로 끝까지 바꾸고 .spv로 남겨 build.sh가 spirv-val로 검증한다.
// 실행 결과 비교는 번들의 compute 파이프라인(WI-11.007)에서 한다(PHASE-PLAN-12 §3).
#include "Test.hpp"

#include "ir/Layout.hpp"
#include "spirv/Spirv.hpp"
#include "vvair2spv/vvair2spv.h"

#include <map>
#include <set>
#include <string>
#include <vector>

using namespace vvair2spv;
using spv::Op;

namespace {

struct Inspection {
    std::map<uint32_t, int> opcodes;
    std::set<uint32_t> bindings;
    std::set<uint32_t> specIds;
    std::set<uint32_t> builtIns;
    std::set<uint32_t> storageClasses;  // OpVariable의 저장 클래스
};

Inspection inspect(const std::vector<uint32_t> &words)
{
    Inspection out;
    for (size_t i = 5; i < words.size();) {
        const uint32_t count = words[i] >> 16;
        const uint32_t opcode = words[i] & 0xFFFFu;
        if (count == 0) {
            break;
        }
        out.opcodes[opcode]++;
        if (opcode == static_cast<uint32_t>(Op::Decorate) && count >= 4) {
            const uint32_t decoration = words[i + 2];
            if (decoration == static_cast<uint32_t>(spv::Decoration::Binding)) {
                out.bindings.insert(words[i + 3]);
            } else if (decoration == static_cast<uint32_t>(spv::Decoration::SpecId)) {
                out.specIds.insert(words[i + 3]);
            } else if (decoration == static_cast<uint32_t>(spv::Decoration::BuiltIn)) {
                out.builtIns.insert(words[i + 3]);
            }
        }
        if (opcode == static_cast<uint32_t>(Op::Variable) && count >= 4) {
            out.storageClasses.insert(words[i + 3]);
        }
        i += count;
    }
    return out;
}

bool convert(const std::string &fixture, std::vector<uint32_t> &words)
{
    const std::vector<uint8_t> bitcode = test::readFixture(fixture);
    const std::string kernel = fixture.substr(0, fixture.find('.'));
    vvair2spv_result result;
    const vvair2spv_status status = vvair2spv_convert(bitcode.data(), bitcode.size(), kernel.c_str(), &result);
    if (status != VVAIR2SPV_OK) {
        test::fail(__FILE__, __LINE__, fixture + ": status " + std::to_string(status) + ": " + (result.error ? result.error : ""));
        vvair2spv_result_free(&result);
        return false;
    }
    words.assign(result.words, result.words + result.word_count);
    vvair2spv_result_free(&result);
    std::string name = fixture;
    for (char &c : name) {
        c = c == '.' ? '_' : c;
    }
    test::writeSpirv("kernel_" + name.substr(0, name.size() - 3), words);  // ".bc" 뺌
    return true;
}

int count(const Inspection &i, Op op)
{
    const auto found = i.opcodes.find(static_cast<uint32_t>(op));
    return found == i.opcodes.end() ? 0 : found->second;
}

constexpr uint32_t kStorageBuffer = static_cast<uint32_t>(spv::StorageClass::StorageBuffer);
constexpr uint32_t kWorkgroup = static_cast<uint32_t>(spv::StorageClass::Workgroup);
constexpr uint32_t kGlobalId = static_cast<uint32_t>(spv::BuiltIn::GlobalInvocationId);
constexpr uint32_t kLocalId = static_cast<uint32_t>(spv::BuiltIn::LocalInvocationId);
constexpr uint32_t kGroupId = static_cast<uint32_t>(spv::BuiltIn::WorkgroupId);
constexpr uint32_t kGroupSize = static_cast<uint32_t>(spv::BuiltIn::WorkgroupSize);

}  // namespace

VV_TEST(all_reference_kernels_convert)
{
    for (const std::string &fixture : test::functionBitcodeFixtures()) {
        std::vector<uint32_t> words;
        if (!convert(fixture, words)) {
            continue;
        }
        const Inspection i = inspect(words);
        VV_CHECK(i.specIds.count(0) && i.specIds.count(1) && i.specIds.count(2));  // threadgroup 크기
        VV_CHECK(i.builtIns.count(kGroupSize) == 1);
        VV_CHECK(i.storageClasses.count(kStorageBuffer) == 1);
    }
}

// add_arrays: 버퍼 4개(binding 0~3, 그중 3은 상수), thread_position_in_grid, 분기 하나.
VV_TEST(add_arrays_interface)
{
    std::vector<uint32_t> words;
    if (!convert("add_arrays.source.bc", words)) {
        return;
    }
    const Inspection i = inspect(words);
    VV_CHECK((i.bindings == std::set<uint32_t>{0, 1, 2, 3}));
    // 격자를 조각으로 나눌 수 있게 WorkgroupId와 LocalInvocationId로 구한다(WI-29.010)
    VV_CHECK(i.builtIns.count(kGlobalId) == 0 && i.builtIns.count(kGroupId) == 1 && i.builtIns.count(kLocalId) == 1);
    VV_CHECK_EQ(count(i, Op::SelectionMerge), 1);
    VV_CHECK(count(i, Op::Load) >= 4);  // count, a[i], b[i], 내장 변수
    VV_CHECK_EQ(count(i, Op::Store), 1);
}

// matmul: 상수 구조체 필드 접근, uint2 위치(VectorShuffle), 반복문.
VV_TEST(matmul_interface)
{
    std::vector<uint32_t> words;
    if (!convert("matmul.metallib.bc", words)) {
        return;
    }
    const Inspection i = inspect(words);
    VV_CHECK((i.bindings == std::set<uint32_t>{0, 1, 2, 3}));
    VV_CHECK(count(i, Op::VectorShuffle) == 1);
    VV_CHECK_EQ(count(i, Op::LoopMerge), 1);
}

// prefix_sum·reduce_sum: threadgroup 메모리(SpecId 100), barrier, 내장 변수 3종.
VV_TEST(threadgroup_kernels_interface)
{
    for (const char *fixture : {"prefix_sum.source.bc", "reduce_sum.metallib.bc"}) {
        std::vector<uint32_t> words;
        if (!convert(fixture, words)) {
            continue;
        }
        const Inspection i = inspect(words);
        VV_CHECK(i.storageClasses.count(kWorkgroup) == 1);
        VV_CHECK(i.specIds.count(100) == 1);
        VV_CHECK(count(i, Op::ControlBarrier) >= 2);
        VV_CHECK(i.builtIns.count(kLocalId) == 1 && i.builtIns.count(kGroupId) == 1);
        VV_CHECK_EQ(count(i, Op::LoopMerge), 1);
    }
}

VV_TEST(layout_follows_air_datalayout)
{
    ir::Module m;
    auto scalar = [&](ir::TypeKind kind, uint32_t bits) {
        ir::Type t;
        t.kind = kind;
        t.bits = bits;
        return m.internType(t);
    };
    const ir::TypeId i8 = scalar(ir::TypeKind::Int, 8), i32 = scalar(ir::TypeKind::Int, 32);
    const ir::TypeId f32 = scalar(ir::TypeKind::Float, 32);
    ir::Type v3;
    v3.kind = ir::TypeKind::Vector;
    v3.element = f32;
    v3.count = 3;
    const ir::TypeId float3 = m.internType(v3);
    ir::Type v2;
    v2.kind = ir::TypeKind::Vector;
    v2.element = i32;
    v2.count = 2;
    const ir::TypeId uint2 = m.internType(v2);
    ir::Type shape;
    shape.kind = ir::TypeKind::Struct;
    shape.fields = {i32, i32, i32};
    const ir::TypeId matmulShape = m.internType(shape);
    ir::Type mixed;
    mixed.kind = ir::TypeKind::Struct;
    mixed.fields = {i8, i32, float3};
    const ir::TypeId mixedStruct = m.internType(mixed);
    ir::Type array;
    array.kind = ir::TypeKind::Array;
    array.element = float3;
    array.count = 4;
    const ir::TypeId float3x4 = m.internType(array);

    VV_CHECK_EQ(ir::layoutOf(m, float3)->size, uint64_t{16});  // Metal float3는 16바이트
    VV_CHECK_EQ(ir::layoutOf(m, uint2)->size, uint64_t{8});
    const ir::Layout s = *ir::layoutOf(m, matmulShape);
    VV_CHECK_EQ(s.size, uint64_t{12});
    VV_CHECK((s.fieldOffsets == std::vector<uint64_t>{0, 4, 8}));
    const ir::Layout x = *ir::layoutOf(m, mixedStruct);
    VV_CHECK((x.fieldOffsets == std::vector<uint64_t>{0, 4, 16}));
    VV_CHECK_EQ(x.size, uint64_t{32});
    VV_CHECK_EQ(ir::layoutOf(m, float3x4)->size, uint64_t{64});
}
