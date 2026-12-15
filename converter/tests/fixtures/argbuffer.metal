// argument buffer 시험 함수 (WI-30.005, REQ-136). AIR 형식 관찰과 WI-30.009·010의 변환기·번들 시험에 쓴다.
#include <metal_stdlib>
using namespace metal;

struct FeatureVertex {
    float4 position [[position]];
    float4 color;
    float4 sampled [[sample_perspective]];
};

struct FeatureArguments {
    device uint *out [[id(0)]];
    constant uint *in [[id(1)]];
    uint add [[id(2)]];
    float4 scale [[id(3)]];
    texture2d<float> image [[id(4)]];
    sampler smp [[id(5)]];
};

kernel void feature_args_buffer(constant FeatureArguments &a [[buffer(0)]], uint i [[thread_position_in_grid]])
{
    a.out[i] = a.in[i] + a.add;
}

kernel void feature_args_texture(constant FeatureArguments &a [[buffer(2)]], device float4 *out [[buffer(0)]],
                                 uint i [[thread_position_in_grid]])
{
    out[i] = a.image.sample(a.smp, float2((float(i) + 0.5f) / 4.0f, 0.5f), level(0)) * a.scale;
}

struct FeatureArrayArguments {
    array<texture2d<float>, 4> images [[id(0)]];
    array<device float4 *, 2> outs [[id(4)]];
};

kernel void feature_args_array(constant FeatureArrayArguments &a [[buffer(0)]], uint i [[thread_position_in_grid]])
{
    a.outs[1][i] = a.images[i % 4].read(uint2(0, 0));
}

fragment float4 feature_args_fragment(FeatureVertex in [[stage_in]], constant FeatureArguments &a [[buffer(0)]])
{
    return in.color * a.scale + a.image.sample(a.smp, float2(0.5f), level(0));
}
