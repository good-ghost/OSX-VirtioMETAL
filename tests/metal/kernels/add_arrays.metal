// 기준 compute 커널 1: 배열 덧셈 (WI-9.005, AC-16)
// 확인하는 기능: 장치 메모리 버퍼 인자, 상수 인자, thread_position_in_grid, 범위 검사 분기, 실수 덧셈
#include <metal_stdlib>
using namespace metal;

kernel void add_arrays(device const float *a [[buffer(0)]],
                       device const float *b [[buffer(1)]],
                       device float *out [[buffer(2)]],
                       constant uint &count [[buffer(3)]],
                       uint index [[thread_position_in_grid]])
{
    if (index >= count) {
        return;
    }
    out[index] = a[index] + b[index];
}
