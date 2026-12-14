// 연결 함수(MTLLinkedFunctions) 시험 (WI-29.010b). 몸이 없는 visible 함수를 이름으로 부른다. 몸은 linked_functions.metal에 있다.
#include <metal_stdlib>
using namespace metal;

[[visible]] uint mixValues(uint a, uint b);
[[visible]] void storeScaled(device uint *to, constant uint &scale, uint value);

kernel void linked_kernel(const device uint *in [[buffer(0)]], device uint *out [[buffer(1)]], constant uint &scale [[buffer(2)]],
                          uint i [[thread_position_in_grid]])
{
    storeScaled(out + i, scale, mixValues(in[i], i));
}
