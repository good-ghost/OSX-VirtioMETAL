// 격자 내장 인자와 인자 정보 변환 시험 (WI-29.010, METAL-DESIGN §5.3).
// fixture grid.<함수>.bc를 C API로 바꿔 grid_<함수>.spv로 남긴다. 실행 비교는 리눅스 kernel-run과 VM의 mtlgrid가 한다.
#include "Test.hpp"

#include "vvair2spv/vvair2spv.h"

#include <cstring>
#include <string>
#include <vector>

namespace {

struct Converted {
    vvair2spv_result result;
    bool ok = false;

    explicit Converted(const std::string &function)
    {
        const std::vector<uint8_t> bitcode = vvair2spv::test::readFixture("grid." + function + ".bc");
        const std::string entry = "grid_" + function;
        ok = vvair2spv_convert(bitcode.data(), bitcode.size(), entry.c_str(), &result) == VVAIR2SPV_OK;
        if (ok) {
            vvair2spv::test::writeSpirv(entry, std::vector<uint32_t>(result.words, result.words + result.word_count));
        } else {
            vvair2spv::test::fail(__FILE__, __LINE__, entry + ": " + (result.error != nullptr ? result.error : "no reason"));
        }
    }
    ~Converted() { vvair2spv_result_free(&result); }
    Converted(const Converted &) = delete;
    Converted &operator=(const Converted &) = delete;

    const vvair2spv_argument *argument(const char *name) const
    {
        for (size_t i = 0; i < result.argument_count; ++i) {
            if (std::strcmp(result.arguments[i].name, name) == 0) {
                return &result.arguments[i];
            }
        }
        return nullptr;
    }
};

}  // namespace

VV_TEST(grid_kernels_convert)
{
    for (const char *function : {"values", "narrow"}) {
        const Converted converted(function);
        VV_CHECK(converted.ok && converted.result.uses_grid_constants == 1);
    }
}

VV_TEST(grid_position_alone_needs_no_constants)
{
    const Converted converted("arguments");
    VV_CHECK(converted.ok && converted.result.uses_grid_constants == 0);
}

VV_TEST(argument_information)
{
    const Converted converted("arguments");
    if (!converted.ok) {
        return;
    }
    VV_CHECK_EQ(converted.result.argument_count, size_t{9});
    const auto check = [&](const char *name, vvair2spv_argument_kind kind, uint32_t index, const char *type, uint32_t size,
                           uint32_t access, int used) {
        const vvair2spv_argument *a = converted.argument(name);
        if (a == nullptr || a->kind != kind || a->index != index || std::strcmp(a->type_name, type) != 0 || a->size != size ||
            a->access != access || a->used != used) {
            vvair2spv::test::fail(__FILE__, __LINE__, std::string("argument ") + name);
        }
    };
    check("out", VVAIR2SPV_ARGUMENT_BUFFER, 3, "float", 4, 1, 1);
    check("params", VVAIR2SPV_ARGUMENT_BUFFER, 5, "Params", 192, 0, 1);
    check("source", VVAIR2SPV_ARGUMENT_TEXTURE, 1, "texture2d<float, sample>", 0, 0, 1);
    check("target", VVAIR2SPV_ARGUMENT_TEXTURE, 2, "texture2d<float, write>", 0, 2, 1);
    check("smp", VVAIR2SPV_ARGUMENT_SAMPLER, 0, "sampler", 0, 0, 1);
    check("scratch", VVAIR2SPV_ARGUMENT_THREADGROUP, 0, "uint", 4, 1, 1);
    check("unusedOne", VVAIR2SPV_ARGUMENT_BUFFER, 7, "uint", 4, 1, 0);
    check("list", VVAIR2SPV_ARGUMENT_BUFFER, 8, "Inner", 32, 0, 1);
    check("shadow", VVAIR2SPV_ARGUMENT_TEXTURE, 4, "depth2d<float, sample>", 0, 0, 0);
}

VV_TEST(argument_struct_members)
{
    const Converted converted("arguments");
    const vvair2spv_argument *params = converted.ok ? converted.argument("params") : nullptr;
    if (params == nullptr) {
        return;
    }
    struct Want {
        const char *name, *type;
        uint32_t offset, size, length, parent;
        int isStruct;
    };
    const Want wants[] = {
        {"color", "float4", 0, 16, 0, 0, 0},  {"count", "uint", 16, 4, 0, 0, 0},           {"inner", "Inner", 32, 32, 2, 0, 1},
        {"a", "float3", 0, 16, 0, 3, 0},      {"b", "ushort", 16, 2, 4, 3, 0},             {"packed", "packed_float3", 96, 12, 0, 0, 0},
        {"matrix", "float4x4", 112, 64, 0, 0, 0}, {"flag", "bool", 176, 1, 0, 0, 0},
    };
    VV_CHECK_EQ(params->member_count, sizeof wants / sizeof wants[0]);
    for (size_t i = 0; i < params->member_count && i < sizeof wants / sizeof wants[0]; ++i) {
        const vvair2spv_struct_member &m = params->members[i];
        const Want &w = wants[i];
        if (std::strcmp(m.name, w.name) != 0 || std::strcmp(m.type_name, w.type) != 0 || m.offset != w.offset || m.size != w.size ||
            m.array_length != w.length || m.parent != w.parent || m.is_struct != w.isStruct) {
            vvair2spv::test::fail(__FILE__, __LINE__, std::string("member ") + w.name);
        }
    }
}
