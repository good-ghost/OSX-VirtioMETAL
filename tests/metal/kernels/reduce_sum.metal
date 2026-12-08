// 기준 compute 커널 4: threadgroup 리덕션(합) (WI-9.005, AC-16)
// 확인하는 기능: threadgroup 메모리, threadgroup_barrier, 반으로 줄이는 반복문, 실수 덧셈, 그룹마다 결과 하나 쓰기
// threads_per_threadgroup은 2의 거듭제곱이어야 한다(호출하는 쪽이 보장).
#include <metal_stdlib>
using namespace metal;

kernel void reduce_sum(device const float *input [[buffer(0)]],
                       device float *partial_sums [[buffer(1)]],
                       constant uint &count [[buffer(2)]],
                       threadgroup float *scratch [[threadgroup(0)]],
                       uint local [[thread_position_in_threadgroup]],
                       uint group_size [[threads_per_threadgroup]],
                       uint group [[threadgroup_position_in_grid]])
{
    const uint index = group * group_size + local;
    scratch[local] = index < count ? input[index] : 0.0f;
    threadgroup_barrier(mem_flags::mem_threadgroup);

    for (uint stride = group_size / 2; stride > 0; stride >>= 1) {
        if (local < stride) {
            scratch[local] += scratch[local + stride];
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    if (local == 0) {
        partial_sums[group] = scratch[0];
    }
}
