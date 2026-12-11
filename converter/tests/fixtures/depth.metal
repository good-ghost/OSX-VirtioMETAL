// 깊이 텍스처·기울기 표본 시험 커널 (WI-27.008, REQ-118, METAL-DESIGN §5.6).
// 8×8 Depth32Float 텍스처(값 (x + 8y) / 64)와 8×8 RGBA8 텍스처를 compute 커널에서 읽는다. 표본은 모두 최근접·LOD 0이라
// 결과가 텍셀 값과 같다. VM 번들(tests/metal/mtlsample.m)이 CPU 값과 비교하고, 리눅스는 변환과 spirv-val만 본다(DepthTests.cpp).
// 스레드 64개(gid = x + 8y), 출력 float 4 × 64개.
#include <metal_stdlib>
using namespace metal;

constexpr sampler kCompareLess(filter::nearest, compare_func::less);
constexpr sampler kNearest(filter::nearest);

static float2 texelCenter(uint gid)
{
    return (float2(gid % 8, gid / 8) + 0.5f) / 8.0f;
}

kernel void depth_compare(depth2d<float> d [[texture(0)]], device float *out [[buffer(0)]], uint gid [[thread_position_in_grid]])
{
    const float2 uv = texelCenter(gid);
    out[gid] = d.sample_compare(kCompareLess, uv, 0.5f, level(0));       // 0.5 < 깊이면 1
    out[64 + gid] = d.sample(kNearest, uv, level(0));
    out[128 + gid] = d.read(uint2(gid % 8, gid / 8));
    out[192 + gid] = d.sample_compare(kCompareLess, uv, float(gid) / 64.0f - 0.01f, level(0));  // 늘 1
}

kernel void depth_sampler_argument(depth2d<float> d [[texture(0)]], sampler s [[sampler(0)]], device float *out [[buffer(0)]],
                                   uint gid [[thread_position_in_grid]])
{
    // 비교 함수는 번들이 MTLSamplerDescriptor.compareFunction(Greater)로 정한다
    out[gid] = d.sample_compare(s, texelCenter(gid), 0.25f, level(0));
}

kernel void sample_gradient(texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], device float *out [[buffer(0)]],
                            uint gid [[thread_position_in_grid]])
{
    const float4 c = t.sample(s, texelCenter(gid), gradient2d(float2(0.125f, 0.0f), float2(0.0f, 0.125f)));
    out[gid] = c.x;
    out[64 + gid] = c.y;
}
