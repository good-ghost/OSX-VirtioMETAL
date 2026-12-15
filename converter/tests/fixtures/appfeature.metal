// 앱이 쓰는 Metal 기능의 시험 함수 (WI-30.005, REQ-136). AIR 형식 관찰과 변환기·번들 시험에 함께 쓴다.
// 큐브 배열과 texture buffer(WI-30.006), 다중 표본 텍스처와 표본 번호(WI-30.007). argument buffer는 argbuffer.metal에 있다.
#include <metal_stdlib>
using namespace metal;

// ---- 큐브 배열
kernel void feature_cube_array(texturecube_array<float> t [[texture(0)]], sampler s [[sampler(0)]], device float4 *out [[buffer(0)]],
                               constant packed_float3 *directions [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    out[i] = t.sample(s, float3(directions[i % 6]), i / 6, level(0));
}

kernel void feature_cube_array_query(texturecube_array<float> t [[texture(0)]], device uint *out [[buffer(0)]])
{
    out[0] = t.get_width();
    out[1] = t.get_height();
    out[2] = t.get_array_size();
    out[3] = t.get_num_mip_levels();
}

// ---- texture buffer
kernel void feature_texture_buffer_read(texture_buffer<float> t [[texture(0)]], device float4 *out [[buffer(0)]],
                                        uint i [[thread_position_in_grid]])
{
    out[i] = t.read(i) * 2.0f + float(t.get_width());
}

kernel void feature_texture_buffer_uint(texture_buffer<uint> t [[texture(0)]], device uint4 *out [[buffer(0)]],
                                        uint i [[thread_position_in_grid]])
{
    out[i] = t.read(i) + 1u;
}

kernel void feature_texture_buffer_write(texture_buffer<float, access::write> t [[texture(0)]], uint i [[thread_position_in_grid]])
{
    t.write(float4(float(i) / 255.0f, 0.5f, 0.0f, 1.0f), i);
}

// ---- 다중 표본
kernel void feature_ms_read(texture2d_ms<float> t [[texture(0)]], device float4 *out [[buffer(0)]], uint2 p [[thread_position_in_grid]])
{
    const uint width = t.get_width(), count = t.get_num_samples();
    for (uint s = 0; s < count; s++) {
        out[(p.y * width + p.x) * count + s] = t.read(p, s);
    }
}

kernel void feature_ms_depth(depth2d_ms<float> t [[texture(0)]], device float *out [[buffer(0)]], uint2 p [[thread_position_in_grid]])
{
    out[(p.y * t.get_width() + p.x)] = t.read(p, 0) + t.read(p, t.get_num_samples() - 1);
}

struct FeatureVertex {
    float4 position [[position]];
    float4 color;
    float4 sampled [[sample_perspective]];
};

vertex FeatureVertex feature_vertex(uint id [[vertex_id]], constant float4 *positions [[buffer(0)]], constant float4 &color [[buffer(1)]])
{
    return {positions[id], color, positions[id]};
}

fragment float4 feature_fragment(FeatureVertex in [[stage_in]])
{
    return in.color;
}

fragment float4 feature_sample_id(FeatureVertex in [[stage_in]], uint sample [[sample_id]])
{
    return float4(float(sample) / 4.0f, in.color.gba);
}

struct FeatureMaskOut {
    float4 color [[color(0)]];
    uint mask [[sample_mask]];
};

fragment FeatureMaskOut feature_sample_mask(FeatureVertex in [[stage_in]], uint covered [[sample_mask]])
{
    return {in.color, covered & 0x5u};
}
