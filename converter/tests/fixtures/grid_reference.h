// grid.metal의 CPU 기준값 (WI-29.010). kernel-run(리눅스)과 tests/metal/mtlgrid.m(VM)이 함께 쓴다. C 표준 헤더만 쓴다.
#pragma once

#include <stdint.h>

enum { kGridWords = 16 };

// grid_values가 스레드 (x, y, z)에 남겨야 하는 값
static inline void gridExpected(const uint32_t grid[3], const uint32_t nominal[3], uint32_t x, uint32_t y, uint32_t z, uint32_t out[kGridWords])
{
    const uint32_t p[3] = {x, y, z};
    uint32_t group[3], local[3], size[3], groups[3];
    for (uint32_t axis = 0; axis < 3; ++axis) {
        group[axis] = p[axis] / nominal[axis];
        local[axis] = p[axis] % nominal[axis];
        groups[axis] = (grid[axis] + nominal[axis] - 1) / nominal[axis];
        const uint32_t left = grid[axis] - group[axis] * nominal[axis];
        size[axis] = left < nominal[axis] ? left : nominal[axis];
        out[4 + axis] = grid[axis];
    }
    const uint32_t y3 = 1000, z3 = 1000000;
    out[0] = 1;
    out[1] = group[0] + y3 * group[1] + z3 * group[2];
    out[2] = local[0] + y3 * local[1] + z3 * local[2];
    out[3] = size[0] + y3 * size[1] + z3 * size[2];
    out[7] = groups[0] + y3 * groups[1] + z3 * groups[2];
    out[8] = nominal[0] + y3 * nominal[1] + z3 * nominal[2];
    out[9] = local[0] + size[0] * (local[1] + size[1] * local[2]);
    for (uint32_t i = 10; i < kGridWords; ++i) {
        out[i] = 0;
    }
}

// grid_narrow(1차원)가 스레드 x에 남겨야 하는 값
static inline uint32_t gridNarrowExpected(uint32_t threads, uint32_t nominal, uint32_t x)
{
    const uint32_t left = threads - x / nominal * nominal;
    return x + (threads << 10) + (nominal << 20) + ((left < nominal ? left : nominal) << 26);
}

// 시험 격자: {격자, threadgroup 크기}. 앞의 둘은 나누어떨어지고 나머지는 축마다 다르게 남는다.
static const uint32_t kGridCases[][2][3] = {
    {{64, 8, 1}, {16, 4, 1}}, {{12, 6, 4}, {4, 3, 2}}, {{100, 1, 1}, {64, 1, 1}}, {{70, 35, 1}, {16, 8, 1}},
    {{33, 16, 1}, {16, 8, 1}}, {{16, 19, 1}, {8, 8, 1}}, {{13, 11, 7}, {4, 4, 4}},  {{5, 3, 2}, {8, 8, 4}},
    {{8, 8, 3}, {4, 4, 2}},    {{1, 1, 1}, {32, 1, 1}},
};
