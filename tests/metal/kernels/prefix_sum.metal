// 기준 compute 커널 3: threadgroup 안 누적합(inclusive scan) (WI-9.005, AC-16)
// 확인하는 기능: threadgroup 메모리, threadgroup_barrier, thread_position_in_threadgroup·threads_per_threadgroup,
//               threadgroup_position_in_grid, 조건 분기가 있는 반복문, 정수 덧셈
// 각 threadgroup이 자기 구간만 누적한다(구간 사이 전파는 하지 않음). 결과 비교는 구간별 CPU 누적합과 한다.
#include <metal_stdlib>
using namespace metal;

kernel void prefix_sum(device const uint *input [[buffer(0)]],
                       device uint *output [[buffer(1)]],
                       constant uint &count [[buffer(2)]],
                       threadgroup uint *scratch [[threadgroup(0)]],
                       uint local [[thread_position_in_threadgroup]],
                       uint group_size [[threads_per_threadgroup]],
                       uint group [[threadgroup_position_in_grid]])
{
    const uint index = group * group_size + local;
    scratch[local] = index < count ? input[index] : 0u;
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // Hillis-Steele: 거리를 두 배씩 늘리며 앞 원소를 더한다.
    for (uint offset = 1; offset < group_size; offset <<= 1) {
        const uint addend = local >= offset ? scratch[local - offset] : 0u;
        threadgroup_barrier(mem_flags::mem_threadgroup);
        scratch[local] += addend;
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    if (index < count) {
        output[index] = scratch[local];
    }
}
