// 나누어떨어지지 않는 격자를 threadgroup 크기가 같은 조각들로 나눈다 (WI-29.010, METAL-DESIGN §5.3).
// Vulkan의 threadgroup 크기는 파이프라인마다 하나라서, 안쪽과 가장자리를 크기가 다른 파이프라인으로 따로 실행한다.
// 번들과 리눅스 시험(converter/tools/kernel-run.cpp)이 함께 쓰므로 C 표준 헤더만 쓴다.
#pragma once

#include <stdint.h>

enum { kVVGridMaxParts = 8 };  // 축마다 안쪽·가장자리 둘, 2 × 2 × 2

typedef struct VVGridPart {
    uint32_t base[3];    // 첫 threadgroup의 위치
    uint32_t groups[3];  // threadgroup 수
    uint32_t size[3];    // 이 조각의 threadgroup 크기(스레드)
} VVGridPart;

// grid 스레드를 threadgroup 크기 nominal로 나눈다. 0이 있으면 조각이 없다. 안쪽(크기 nominal)이 있으면 항상 첫 조각이다.
static inline uint32_t VVSplitGrid(const uint32_t grid[3], const uint32_t nominal[3], VVGridPart parts[kVVGridMaxParts])
{
    uint32_t count = 0;
    if (nominal[0] == 0 || nominal[1] == 0 || nominal[2] == 0) {
        return 0;
    }
    for (uint32_t edges = 0; edges < kVVGridMaxParts; ++edges) {
        VVGridPart part;
        int empty = 0;
        for (uint32_t axis = 0; axis < 3; ++axis) {
            const uint32_t whole = grid[axis] / nominal[axis], rest = grid[axis] % nominal[axis];
            const int edge = ((edges >> axis) & 1u) != 0;
            part.base[axis] = edge ? whole : 0;
            part.groups[axis] = edge ? (rest != 0 ? 1 : 0) : whole;
            part.size[axis] = edge ? rest : nominal[axis];
            empty = empty || part.groups[axis] == 0;
        }
        if (!empty) {
            parts[count++] = part;
        }
    }
    return count;
}
