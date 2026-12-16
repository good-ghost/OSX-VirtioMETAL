// libvvair2spv C API (P12, 정점·조각 WI-15.004).
#include "vvair2spv/vvair2spv.h"

#include "air/AirReader.hpp"
#include "air/BitcodeWrapper.hpp"
#include "spirv/Generator.hpp"
#include "spirv/TessShaders.hpp"

#include <cmath>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <new>
#include <string>
#include <vector>


namespace {

using namespace vvair2spv;

constexpr const char *kVersion = "0.5.0";  // 0.2.0: 정점·조각(WI-15.004), 0.3.0: 텍스처·수학(WI-15.005), 0.4.0: 격자·인자 정보(WI-29.010), 0.5.0: 포인터 추적·연결 함수(WI-29.010b)

void clearResult(vvair2spv_result *out)
{
    out->words = nullptr;
    out->word_count = 0;
    out->error = nullptr;
    out->buffer_mask = 0;
    out->threadgroup_mask = 0;
    out->stage = VVAIR2SPV_STAGE_KERNEL;
    out->varyings = nullptr;
    out->varying_count = 0;
    out->vertex_input_mask = 0;
    out->render_target_mask = 0;
    out->bindings = nullptr;
    out->binding_count = 0;
    out->uses_grid_constants = 0;
    out->uses_resource_heap = 0;
    out->uses_buffer_addresses = 0;
    out->optional_buffer_mask = 0;
    out->arguments = nullptr;
    out->argument_count = 0;
}

char *copyString(const std::string &text)
{
    char *copy = static_cast<char *>(std::malloc(text.size() + 1));
    if (copy != nullptr) {
        std::memcpy(copy, text.c_str(), text.size() + 1);
    }
    return copy;
}

// 원인 문자열을 malloc으로 복사해 둔다(호출자가 vvair2spv_result_free로 해제). 메모리가 없으면 NULL로 둔다.
vvair2spv_status fail(vvair2spv_result *out, vvair2spv_status status, const std::string &message)
{
    out->error = static_cast<char *>(std::malloc(message.size() + 1));
    if (out->error != nullptr) {
        std::memcpy(out->error, message.c_str(), message.size() + 1);
    }
    return status;
}

// 인자 정보를 옮긴다. 메모리가 모자라면 false(담은 데까지는 vvair2spv_result_free가 해제한다).
bool copyArguments(const ir::Function &function, vvair2spv_result *out)
{
    std::vector<std::pair<const ir::Argument *, vvair2spv_argument_kind>> chosen;
    constexpr uint32_t kThreadgroupAddressSpace = 3;
    for (const ir::Argument &argument : function.arguments) {
        if (!argument.locationIndex) {
            continue;
        }
        if (argument.role == ir::ArgumentRole::Buffer) {
            chosen.emplace_back(&argument, argument.addressSpace == kThreadgroupAddressSpace ? VVAIR2SPV_ARGUMENT_THREADGROUP
                                                                                             : VVAIR2SPV_ARGUMENT_BUFFER);
        } else if (argument.role == ir::ArgumentRole::Texture) {
            chosen.emplace_back(&argument, VVAIR2SPV_ARGUMENT_TEXTURE);
        } else if (argument.role == ir::ArgumentRole::Sampler) {
            chosen.emplace_back(&argument, VVAIR2SPV_ARGUMENT_SAMPLER);
        }
    }
    if (chosen.empty()) {
        return true;
    }
    out->arguments = static_cast<vvair2spv_argument *>(std::calloc(chosen.size(), sizeof(vvair2spv_argument)));
    if (out->arguments == nullptr) {
        return false;
    }
    out->argument_count = chosen.size();
    for (size_t i = 0; i < chosen.size(); ++i) {
        const ir::Argument &from = *chosen[i].first;
        vvair2spv_argument &to = out->arguments[i];
        to.kind = chosen[i].second;
        to.index = *from.locationIndex;
        to.name = copyString(from.name);
        to.type_name = copyString(from.argTypeName);
        to.size = from.argTypeSize;
        to.align = from.argTypeAlign;
        to.access = from.access == ir::Access::ReadWrite ? 1 : from.access == ir::Access::Write ? 2 : 0;
        to.used = from.unused ? 0 : 1;
        to.argument_buffer = from.indirect ? 1 : 0;
        if (to.name == nullptr || to.type_name == nullptr) {
            return false;
        }
        if (from.members.empty()) {
            continue;
        }
        to.members = static_cast<vvair2spv_struct_member *>(std::calloc(from.members.size(), sizeof(vvair2spv_struct_member)));
        if (to.members == nullptr) {
            return false;
        }
        to.member_count = from.members.size();
        for (size_t m = 0; m < from.members.size(); ++m) {
            const ir::StructMember &member = from.members[m];
            to.members[m] = {copyString(member.name), copyString(member.typeName), member.offset, member.size, member.arrayLength,
                             member.parent, member.isStruct ? 1 : 0, static_cast<vvair2spv_indirect_kind>(member.indirect),
                             member.indirectIndex, member.indirectCount};
            if (to.members[m].name == nullptr || to.members[m].type_name == nullptr) {
                return false;
            }
        }
    }
    return true;
}

vvair2spv_status describe(const void *bitcode, size_t size, const char *functionName, vvair2spv_result *out)
{
    if (bitcode == nullptr || size == 0 || functionName == nullptr || functionName[0] == '\0') {
        return fail(out, VVAIR2SPV_INVALID_ARGUMENT, "bitcode, size and function name are required");
    }
    const air::WrapperResult wrapper = air::extractBitcode(static_cast<const uint8_t *>(bitcode), size);
    if (!wrapper.ok) {
        return fail(out, VVAIR2SPV_INVALID_INPUT, "invalid AIR bitcode: " + wrapper.error);
    }
    const air::ReadResult read = air::readEntry(wrapper.bitcode, functionName, {});
    if (read.status != air::ReadStatus::Ok) {
        return fail(out, read.status == air::ReadStatus::Unsupported ? VVAIR2SPV_UNSUPPORTED : VVAIR2SPV_INVALID_INPUT, read.error);
    }
    return copyArguments(read.module.kernel, out) ? VVAIR2SPV_OK : VVAIR2SPV_INTERNAL;
}

vvair2spv_status convert(const void *bitcode, size_t size, const char *functionName, bool graphics,
                         const vvair2spv_options *options, vvair2spv_result *out)
{
    if (bitcode == nullptr || size == 0 || functionName == nullptr || functionName[0] == '\0') {
        return fail(out, VVAIR2SPV_INVALID_ARGUMENT, "bitcode, size and function name are required");
    }
    const air::WrapperResult wrapper = air::extractBitcode(static_cast<const uint8_t *>(bitcode), size);
    if (!wrapper.ok) {
        return fail(out, VVAIR2SPV_INVALID_INPUT, "invalid AIR bitcode: " + wrapper.error);
    }
    spv::GenerateOptions generateOptions;
    if (options != nullptr && options->link_varyings != 0) {
        if (options->varying_count > 0 && options->varyings == nullptr) {
            return fail(out, VVAIR2SPV_INVALID_ARGUMENT, "varyings is NULL but varying_count is not 0");
        }
        std::vector<std::string> varyings;
        for (size_t i = 0; i < options->varying_count; ++i) {
            if (options->varyings[i] == nullptr) {
                return fail(out, VVAIR2SPV_INVALID_ARGUMENT, "varyings has a NULL entry");
            }
            varyings.emplace_back(options->varyings[i]);
        }
        generateOptions.varyings = std::move(varyings);
    }
    if (options != nullptr) {
        generateOptions.tessellationPartition = options->tessellation_partition;
        generateOptions.tessellationWinding = options->tessellation_winding;
    }
    std::vector<air::LinkedFunction> linked;
    for (size_t i = 0; options != nullptr && i < options->linked_function_count; ++i) {
        const vvair2spv_linked_function &function = options->linked_functions[i];
        if (function.bitcode == nullptr || function.name == nullptr) {
            return fail(out, VVAIR2SPV_INVALID_ARGUMENT, "linked_functions has an empty entry");
        }
        const air::WrapperResult unwrapped = air::extractBitcode(static_cast<const uint8_t *>(function.bitcode), function.size);
        if (!unwrapped.ok) {
            return fail(out, VVAIR2SPV_INVALID_INPUT, std::string("invalid AIR bitcode of linked function ") + function.name + ": " + unwrapped.error);
        }
        linked.push_back({unwrapped.bitcode, function.name});
    }
    const air::ReadResult read =
        graphics ? air::readEntry(wrapper.bitcode, functionName, linked) : air::readKernel(wrapper.bitcode, functionName, linked);
    switch (read.status) {
    case air::ReadStatus::Ok:
        break;
    case air::ReadStatus::FunctionNotFound:
        return fail(out, VVAIR2SPV_INVALID_ARGUMENT, read.error);
    case air::ReadStatus::Unsupported:
        return fail(out, VVAIR2SPV_UNSUPPORTED, read.error);
    case air::ReadStatus::InvalidInput:
        return fail(out, VVAIR2SPV_INVALID_INPUT, read.error);
    }
    const spv::GenerateResult generated = spv::generate(read.module, generateOptions);
    switch (generated.status) {
    case spv::GenerateStatus::Ok:
        break;
    case spv::GenerateStatus::NotImplemented:
        return fail(out, VVAIR2SPV_NOT_IMPLEMENTED, generated.error);
    case spv::GenerateStatus::Unsupported:
        return fail(out, VVAIR2SPV_UNSUPPORTED, generated.error);
    }
    const size_t bytes = generated.words.size() * sizeof(uint32_t);
    out->words = static_cast<uint32_t *>(std::malloc(bytes));
    if (out->words == nullptr) {
        return VVAIR2SPV_INTERNAL;
    }
    std::memcpy(out->words, generated.words.data(), bytes);
    out->word_count = generated.words.size();
    out->buffer_mask = generated.bufferMask;
    out->threadgroup_mask = generated.threadgroupMask;
    out->stage = generated.stage == ir::Stage::Vertex     ? VVAIR2SPV_STAGE_VERTEX
                 : generated.stage == ir::Stage::Fragment ? VVAIR2SPV_STAGE_FRAGMENT
                                                          : VVAIR2SPV_STAGE_KERNEL;
    out->vertex_input_mask = generated.vertexInputMask;
    out->patch_input_mask = generated.patchInputMask;
    out->render_target_mask = generated.renderTargetMask;
    out->uses_grid_constants = generated.usesGridConstants ? 1 : 0;
    out->uses_resource_heap = generated.usesResourceHeap ? 1 : 0;
    out->uses_buffer_addresses = generated.usesBufferAddresses ? 1 : 0;
    out->optional_buffer_mask = generated.optionalBufferMask;
    out->patch_type = read.module.kernel.patch == ir::PatchKind::Triangle ? 1u : read.module.kernel.patch == ir::PatchKind::Quad ? 2u : 0u;
    out->patch_control_points = read.module.kernel.patchControlPoints;
    if (!copyArguments(read.module.kernel, out)) {
        return VVAIR2SPV_INTERNAL;
    }
    if (!generated.bindings.empty()) {
        out->bindings = static_cast<vvair2spv_binding *>(std::calloc(generated.bindings.size(), sizeof(vvair2spv_binding)));
        if (out->bindings == nullptr) {
            return VVAIR2SPV_INTERNAL;
        }
        out->binding_count = generated.bindings.size();
        for (size_t i = 0; i < generated.bindings.size(); ++i) {
            const spv::Binding &b = generated.bindings[i];
            out->bindings[i].binding = b.binding;
            out->bindings[i].kind = static_cast<vvair2spv_binding_kind>(b.kind);
            out->bindings[i].index = b.index;
            out->bindings[i].dimension = b.dimension;
            out->bindings[i].arrayed = b.arrayed ? 1 : 0;
            out->bindings[i].multisampled = b.multisampled ? 1 : 0;
            out->bindings[i].sampler_state[0] = b.samplerState[0];
            out->bindings[i].sampler_state[1] = b.samplerState[1];
            out->bindings[i].requires_normalized_coordinates = b.requiresNormalizedCoordinates ? 1 : 0;
        }
    }
    if (!generated.varyings.empty()) {
        out->varyings = static_cast<char **>(std::calloc(generated.varyings.size(), sizeof(char *)));
        if (out->varyings == nullptr) {
            return VVAIR2SPV_INTERNAL;
        }
        out->varying_count = generated.varyings.size();
        for (size_t i = 0; i < generated.varyings.size(); ++i) {
            out->varyings[i] = copyString(generated.varyings[i]);
            if (out->varyings[i] == nullptr) {
                return VVAIR2SPV_INTERNAL;
            }
        }
    }
    return VVAIR2SPV_OK;
}

}  // namespace

extern "C" vvair2spv_status vvair2spv_describe_function(const void *bitcode, size_t size, const char *function_name, vvair2spv_result *out)
{
    if (out == nullptr) {
        return VVAIR2SPV_INVALID_ARGUMENT;
    }
    clearResult(out);
    try {
        const vvair2spv_status status = describe(bitcode, size, function_name, out);
        if (status == VVAIR2SPV_INTERNAL) {
            vvair2spv_result_free(out);
        }
        return status;
    } catch (const std::bad_alloc &) {
        vvair2spv_result_free(out);
        return VVAIR2SPV_INTERNAL;
    } catch (const std::exception &e) {
        vvair2spv_result_free(out);
        return fail(out, VVAIR2SPV_INTERNAL, std::string("internal error: ") + e.what());
    }
}

extern "C" vvair2spv_status vvair2spv_convert(const void *bitcode, size_t size, const char *function_name,
                                              vvair2spv_result *out)
{
    if (out == nullptr) {
        return VVAIR2SPV_INVALID_ARGUMENT;
    }
    clearResult(out);
    // C 경계 밖으로 예외를 내보내지 않는다. 원인은 결과의 error에 담는다.
    try {
        const vvair2spv_status status = convert(bitcode, size, function_name, false, nullptr, out);
        if (status == VVAIR2SPV_INTERNAL) {
            vvair2spv_result_free(out);  // 결과를 담다 메모리가 모자랐으면 담은 데까지 해제한다
        }
        return status;
    } catch (const std::bad_alloc &) {
        vvair2spv_result_free(out);
        return VVAIR2SPV_INTERNAL;
    } catch (const std::exception &e) {
        vvair2spv_result_free(out);
        return fail(out, VVAIR2SPV_INTERNAL, std::string("internal error: ") + e.what());
    }
}

extern "C" vvair2spv_status vvair2spv_convert_function(const void *bitcode, size_t size, const char *function_name,
                                                       const vvair2spv_options *options, vvair2spv_result *out)
{
    if (out == nullptr) {
        return VVAIR2SPV_INVALID_ARGUMENT;
    }
    clearResult(out);
    try {
        const vvair2spv_status status = convert(bitcode, size, function_name, true, options, out);
        if (status == VVAIR2SPV_INTERNAL) {
            vvair2spv_result_free(out);  // 결과를 담다 메모리가 모자랐으면 담은 데까지 해제한다
        }
        return status;
    } catch (const std::bad_alloc &) {
        vvair2spv_result_free(out);
        return VVAIR2SPV_INTERNAL;
    } catch (const std::exception &e) {
        vvair2spv_result_free(out);
        return fail(out, VVAIR2SPV_INTERNAL, std::string("internal error: ") + e.what());
    }
}

extern "C" void vvair2spv_result_free(vvair2spv_result *out)
{
    if (out == nullptr) {
        return;
    }
    std::free(out->words);
    std::free(out->error);
    for (size_t i = 0; out->varyings != nullptr && i < out->varying_count; ++i) {
        std::free(out->varyings[i]);
    }
    std::free(out->varyings);
    std::free(out->bindings);
    for (size_t i = 0; out->arguments != nullptr && i < out->argument_count; ++i) {
        vvair2spv_argument &argument = out->arguments[i];
        std::free(argument.name);
        std::free(argument.type_name);
        for (size_t m = 0; argument.members != nullptr && m < argument.member_count; ++m) {
            std::free(argument.members[m].name);
            std::free(argument.members[m].type_name);
        }
        std::free(argument.members);
    }
    std::free(out->arguments);
    clearResult(out);
}

extern "C" vvair2spv_status vvair2spv_tessellation_shaders(uint32_t vertices_per_patch, const vvair2spv_tess_attribute *attributes,
                                                           size_t attribute_count, vvair2spv_result *vertex_out,
                                                           vvair2spv_result *control_out)
{
    if (vertex_out == nullptr || control_out == nullptr) {
        return VVAIR2SPV_INVALID_ARGUMENT;
    }
    *vertex_out = vvair2spv_result{};
    *control_out = vvair2spv_result{};
    if (attribute_count > 0 && attributes == nullptr) {
        return fail(vertex_out, VVAIR2SPV_INVALID_ARGUMENT, "attributes is NULL but attribute_count is not 0");
    }
    try {
        std::vector<spv::TessAttribute> list;
        for (size_t i = 0; i < attribute_count; ++i) {
            const vvair2spv_tess_attribute &a = attributes[i];
            if (a.scalar > VVAIR2SPV_TESS_UINT) {
                return fail(vertex_out, VVAIR2SPV_INVALID_ARGUMENT, "tessellation attribute with an unknown scalar kind");
            }
            list.push_back({a.location, static_cast<spv::TessScalar>(a.scalar), a.per_patch != 0, a.components, a.buffer_index, a.offset,
                            a.stride});
        }
        const spv::TessShaderSet set = spv::buildTessellationShaders(vertices_per_patch, list);
        if (!set.ok) {
            return fail(vertex_out, VVAIR2SPV_UNSUPPORTED, set.error);
        }
        const auto copy = [](const std::vector<uint32_t> &words, vvair2spv_result *out) {
            out->words = static_cast<uint32_t *>(std::malloc(words.size() * sizeof(uint32_t)));
            if (out->words == nullptr) {
                return false;
            }
            std::memcpy(out->words, words.data(), words.size() * sizeof(uint32_t));
            out->word_count = words.size();
            return true;
        };
        if (!copy(set.vertex, vertex_out) || !copy(set.control, control_out)) {
            vvair2spv_result_free(vertex_out);
            vvair2spv_result_free(control_out);
            return VVAIR2SPV_INTERNAL;
        }
        return VVAIR2SPV_OK;
    } catch (const std::bad_alloc &) {
        return VVAIR2SPV_INTERNAL;
    }
}

extern "C" const char *vvair2spv_version(void)
{
    return kVersion;
}

// constexpr sampler 값의 비트 배치(METAL-ANALYSIS MA-62, 시험 셰이더 15개를 하나씩 바꿔 관찰):
//   0~2·3~5·6~8 s·t·r 주소(0 clamp_to_zero·clamp_to_border, 1 clamp_to_edge, 2 repeat, 3 mirrored_repeat),
//   9 mag·11 min 필터(0 nearest, 1 linear), 13~14 mip 필터(0 없음, 1 nearest, 2 linear), 15 픽셀 좌표,
//   16~19 비교(8 없음, 1 less), 20~23 이방성 - 1, 24~39·40~55 LOD 최소·최대(half), 56~57 테두리 색.
// 관찰하지 않은 비트(10, 12, 58~63, 두 번째 워드)나 값이 있으면 거절한다.
extern "C" vvair2spv_status vvair2spv_decode_constant_sampler(const uint64_t state[2], vvair2spv_sampler_desc *out)
{
    if (state == nullptr || out == nullptr) {
        return VVAIR2SPV_INVALID_ARGUMENT;
    }
    const uint64_t bits = state[0];
    constexpr uint64_t kKnownBits = 0x03FF'FFFF'FFFF'EBFFull;  // 10·12·58~63 제외
    if (state[1] != 0 || (bits & ~kKnownBits) != 0) {
        return VVAIR2SPV_UNSUPPORTED;
    }
    const auto field = [bits](unsigned shift, unsigned width) { return static_cast<uint32_t>((bits >> shift) & ((1ull << width) - 1)); };
    const auto half = [](uint32_t h) {
        // binary16 → float(정규수·0·무한대만, LOD 값은 이 범위)
        const uint32_t sign = (h >> 15) & 1, exponent = (h >> 10) & 0x1F, mantissa = h & 0x3FF;
        float value = 0.0f;
        if (exponent == 0x1F) {
            value = mantissa == 0 ? 3.402823466e38f : 0.0f;
        } else if (exponent != 0) {
            value = std::ldexp(1.0f + static_cast<float>(mantissa) / 1024.0f, static_cast<int>(exponent) - 15);
        } else {
            value = std::ldexp(static_cast<float>(mantissa) / 1024.0f, -14);
        }
        return sign != 0 ? -value : value;
    };
    vvair2spv_sampler_desc d{};
    const uint32_t border = field(56, 2);
    if (border > 2) {
        return VVAIR2SPV_UNSUPPORTED;
    }
    d.border_color = border;  // MTLSamplerBorderColor: 투명 검정 0, 불투명 검정 1, 불투명 흰색 2
    for (int axis = 0; axis < 3; ++axis) {
        // MTLSamplerAddressMode: clampToEdge 0, repeat 2, mirrorRepeat 3, clampToZero 4, clampToBorderColor 5
        switch (field(3 * axis, 3)) {
        case 0: d.address[axis] = border == 0 ? 4 : 5; break;
        case 1: d.address[axis] = 0; break;
        case 2: d.address[axis] = 2; break;
        case 3: d.address[axis] = 3; break;
        default: return VVAIR2SPV_UNSUPPORTED;
        }
    }
    d.mag_filter = field(9, 1);
    d.min_filter = field(11, 1);
    d.mip_filter = field(13, 2);
    if (d.mip_filter > 2) {
        return VVAIR2SPV_UNSUPPORTED;
    }
    d.normalized_coordinates = field(15, 1) == 0;
    const uint32_t compare = field(16, 4);
    if (compare == 8) {
        d.compare_enabled = 0;
    } else if (compare == 1) {
        d.compare_enabled = 1;
        d.compare_function = 1;  // MTLCompareFunctionLess
    } else {
        return VVAIR2SPV_UNSUPPORTED;  // 다른 비교 함수의 값은 관찰하지 않았다
    }
    d.max_anisotropy = field(20, 4) + 1;
    d.lod_min_clamp = half(field(24, 16));
    d.lod_max_clamp = half(field(40, 16));
    *out = d;
    return VVAIR2SPV_OK;
}
