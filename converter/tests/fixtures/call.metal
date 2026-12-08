// 함수 호출 인라인 시험 함수 (WI-17.001, REQ-118, METAL-ANALYSIS MA-68·69).
// Metal 컴파일러가 noinline으로 남기는 함수 호출을 담는다: 값 인자와 여러 반환, 장치 포인터 인자, void 함수, 함수 안의 호출,
// 텍스처·샘플러 인자. 참조 인자(thread T &)는 지역 변수(alloca)를 만들므로 WI-17.002의 시험에 둔다.
// 버퍼 커널의 CPU 기준값은 call_reference.h이고 리눅스 RADV(converter/run-kernels.sh)와 VM 번들(tests/metal/mtlcompute.m)이
// 같은 기준으로 비교한다. 조각 함수는 converter/run-render.sh와 tests/metal/mtlrender.m이 그려서 비교한다.
#include <metal_stdlib>
using namespace metal;

constant uint kMask = 255;

__attribute__((noinline)) int pick(int a, int b)
{
    if (a < 0) {
        return -a * b;
    }
    if (b > 10) {
        return a + b;
    }
    return a ^ b;
}

__attribute__((noinline)) int twice(int a, int b)
{
    return pick(a, b) + pick(b, a);
}

__attribute__((noinline)) int window_sum(device const int *in, uint start, uint count)
{
    int s = 0;
    for (uint i = 0; i < count; ++i) {
        s += in[(start + i) & kMask];
    }
    return s;
}

__attribute__((noinline)) void put(device int *out, uint index, int value)
{
    out[index] = value;
}

kernel void call_value(device const int *in [[buffer(0)]], device int *out [[buffer(1)]], uint gid [[thread_position_in_grid]])
{
    const int a = in[gid];
    const int b = in[(gid + 1) & kMask];
    out[2 * gid] = pick(a, b);
    out[2 * gid + 1] = twice(a, b);
}

kernel void call_pointer(device const int *in [[buffer(0)]], device int *out [[buffer(1)]], uint gid [[thread_position_in_grid]])
{
    const int s = window_sum(in, gid, uint(in[gid] & 7));
    put(out, 2 * gid, s);
    put(out, 2 * gid + 1, window_sum(in, gid * 3, 4));
}

__attribute__((noinline)) float4 shade(texture2d<float> t, sampler s, float2 uv, float scale)
{
    const float4 c = t.sample(s, uv);
    if (c.r > 0.5f) {
        return c * scale;
    }
    return float4(c.g, c.b, c.r, 1.0f);
}

struct CallVaryings {
    float4 position [[position]];
    float2 uv;
};

fragment float4 call_texture_fragment(CallVaryings in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]])
{
    return shade(t, s, in.uv, 0.5f);
}
