// linked_kernel.metal이 부르는 함수들 (WI-29.010b). 두 함수가 같은 이름의 안쪽 함수를 따로 가져도 섞이지 않아야 한다.
#include <metal_stdlib>
using namespace metal;

static __attribute__((noinline)) uint helper(uint x, uint rounds)
{
    for (uint k = 0; k < rounds; ++k) {
        x = (x & 1) ? x * 3 + 1 : x / 2;
    }
    return x;
}

[[visible]] uint mixValues(uint a, uint b)
{
    return helper(a, b % 7) ^ (b << 8);
}

[[visible]] void storeScaled(device uint *to, constant uint &scale, uint value)
{
    *to = helper(value, 3) * scale;
}
