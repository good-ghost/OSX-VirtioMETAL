// 메모리 배치 계산 (P12, WI-12.006).
//
// AIR의 datalayout(MA-26: "e-p:64:64:64-i1:8:8-i8:8:8-i16:16:16-i32:32:32-i64:64:64-f32:32:32-f64:64:64-
// v16:16:16-v24:32:32-v32:32:32-v48:64:64-v64:64:64-v96:128:128-v128:128:128-...")를 따른다:
//   - 스칼라: 크기 = 정렬 = 비트/8 (i1은 1바이트)
//   - 벡터: 정렬은 저장 크기(원소 수 × 원소 크기)를 2의 거듭제곱으로 올린 값(v96 → 128비트), 크기는 정렬로 올림
//     (그래서 float3은 16바이트, Metal 자료형 크기와 같음)
//   - 배열: 원소 수 × 원소 크기(원소 크기는 이미 정렬로 올림)
//   - 구조체: 필드마다 그 정렬로 올려 놓고, 전체 크기는 가장 큰 정렬로 올림(LLVM 기본 구조체 배치)
// getelementptr의 바이트 오프셋 계산에 쓴다(LLVM 언어 참조의 getelementptr 의미).
#pragma once

#include "ir/Ir.hpp"

#include <cstdint>
#include <optional>
#include <vector>

namespace vvair2spv::ir {

struct Layout {
    uint64_t size = 0;   // 할당 크기(배열 원소 간격)
    uint64_t align = 1;
    std::vector<uint64_t> fieldOffsets;  // 구조체 필드 오프셋
};

// 배치를 계산할 수 없는 형식(void, 라벨, 포인터 외 지원 밖)은 nullopt.
std::optional<Layout> layoutOf(const Module &module, TypeId type);

}  // namespace vvair2spv::ir
