// 메모리 배치 계산 (P12, WI-12.006).
#include "ir/Layout.hpp"

#include <algorithm>

namespace vvair2spv::ir {

namespace {

constexpr uint64_t kPointerBytes = 8;  // datalayout p:64:64:64

uint64_t roundUp(uint64_t value, uint64_t align)
{
    return (value + align - 1) / align * align;
}

uint64_t nextPowerOfTwo(uint64_t value)
{
    uint64_t power = 1;
    while (power < value) {
        power <<= 1;
    }
    return power;
}

}  // namespace

std::optional<Layout> layoutOf(const Module &module, TypeId typeId)
{
    if (typeId >= module.types.size()) {
        return std::nullopt;
    }
    const Type &t = module.types[typeId];
    Layout layout;
    switch (t.kind) {
    case TypeKind::Bool:
        layout.size = layout.align = 1;
        return layout;
    case TypeKind::Int:
    case TypeKind::Float:
        if (t.bits == 0 || t.bits % 8 != 0) {
            return std::nullopt;
        }
        layout.size = layout.align = t.bits / 8;
        return layout;
    case TypeKind::Pointer:
        layout.size = layout.align = kPointerBytes;
        return layout;
    case TypeKind::Vector: {
        const std::optional<Layout> element = layoutOf(module, t.element);
        if (!element || t.count == 0) {
            return std::nullopt;
        }
        layout.align = nextPowerOfTwo(element->size * t.count);
        layout.size = roundUp(element->size * t.count, layout.align);
        return layout;
    }
    case TypeKind::Array: {
        const std::optional<Layout> element = layoutOf(module, t.element);
        if (!element) {
            return std::nullopt;
        }
        layout.align = element->align;
        layout.size = element->size * t.count;
        return layout;
    }
    case TypeKind::Struct: {
        uint64_t offset = 0;
        // packed 구조체(<{...}>)는 필드 사이를 채우지 않고 정렬 1이다(LLVM 언어 참조 "Structure Type").
        for (TypeId field : t.fields) {
            const std::optional<Layout> f = layoutOf(module, field);
            if (!f) {
                return std::nullopt;
            }
            if (!t.packed) {
                offset = roundUp(offset, f->align);
                layout.align = std::max(layout.align, f->align);
            }
            layout.fieldOffsets.push_back(offset);
            offset += f->size;
        }
        layout.size = roundUp(offset, layout.align);
        return layout;
    }
    case TypeKind::Void:
    case TypeKind::Label:
    case TypeKind::Unsupported:
        break;
    }
    return std::nullopt;
}

}  // namespace vvair2spv::ir
