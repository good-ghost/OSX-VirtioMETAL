// 텍스처 표본 보강 시험 함수 (WI-17.003, REQ-118, METAL-ANALYSIS MA-70·71).
// QuartzCore UberShader(Xgc)의 3D LUT 표본(texture3d)을 담는다. (상수가 아닌 표본 오프셋은 Vulkan 규칙상 받지 않는다, MA-71.)
// converter/run-render.sh(texture.metal의 quad_vertex와 이음)가 그려서 기준 픽셀과 비교한다.
#include <metal_stdlib>
using namespace metal;

struct SampleVaryings {
    float4 position [[position]];
    float2 uv;
};

// 4×4×4 3D 텍스처를 (uv, 0.6)에서 표본(최근접 → z 층 2)
fragment float4 sample_3d_fragment(SampleVaryings in [[stage_in]], texture3d<float> t [[texture(0)]], sampler s [[sampler(0)]])
{
    return t.sample(s, float3(in.uv, 0.6f));
}

// fmax3·fmin3·fmedian3(인자 셋, Xgc가 씀): uv와 상수로 색을 만든다.
fragment float4 sample_minmax3_fragment(SampleVaryings in [[stage_in]])
{
    const float a = in.uv.x, b = in.uv.y, c = 0.4f;
    return float4(fmax3(a, b, c), fmin3(a, b, c), fmedian3(a, b, c), 1.0f);
}

// half 값의 미분(QuartzCore 조각 함수와 같은 모양): fwidth(half2(uv)) × 16 = 0.25(uv가 픽셀마다 1/64), 파랑 = position.x / 64.
// ([[position]]을 두 번 받는 인자는 Metal 소스로 만들 수 없어 IR 시험으로 본다, SampleTests.cpp.)
fragment float4 sample_half_derivative_fragment(SampleVaryings in [[stage_in]])
{
    const half2 d = fwidth(half2(in.uv));
    return float4(float2(d) * 16.0f, in.position.x / 64.0f, 1.0f);
}
