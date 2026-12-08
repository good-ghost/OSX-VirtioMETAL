// 변환기 텍스처·수학·조각 기능 시험 셰이더 (WI-15.005). 리눅스 render-run이 같은 장면을 그려 기준 픽셀과 비교한다.
// fixture 만드는 법은 README.md.
#include <metal_stdlib>
using namespace metal;

struct Varyings {
    float4 position [[position]];
    float2 uv;  // 첨부 왼쪽 위 (0,0) ~ 오른쪽 아래 (1,1)
};

// 화면을 덮는 삼각형. uv는 정규화 좌표에서 계산한다(위쪽이 v = 0).
vertex Varyings quad_vertex(uint vid [[vertex_id]])
{
    const float x = vid == 1 ? 3.0f : -1.0f;
    const float y = vid == 2 ? 3.0f : -1.0f;
    Varyings out;
    out.position = float4(x, y, 0.0f, 1.0f);
    out.uv = float2((x + 1.0f) * 0.5f, (1.0f - y) * 0.5f);
    return out;
}

// 1. 샘플러 인자로 2D 표본
fragment float4 sample_fragment(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]])
{
    return t.sample(s, in.uv);
}

// 2. 상수 샘플러(최근접, 가장자리 고정)와 명시 LOD, 오프셋
constexpr sampler kNearestClamp(filter::nearest, address::clamp_to_edge);
fragment float4 constant_sampler_fragment(Varyings in [[stage_in]], texture2d<float> t [[texture(1)]])
{
    return t.sample(kNearestClamp, in.uv, level(0.0f), int2(1, 0));
}

// 3. half 텍스처와 반복 주소 상수 샘플러
constexpr sampler kLinearRepeat(filter::linear, address::repeat);
fragment float4 half_fragment(Varyings in [[stage_in]], texture2d<half> t [[texture(0)]])
{
    return float4(t.sample(kLinearRepeat, in.uv * 2.0f));
}

// 4. 읽기(정수 좌표)와 크기 조회
fragment float4 read_fragment(Varyings in [[stage_in]], texture2d<float, access::read> t [[texture(0)]])
{
    const uint2 size = uint2(t.get_width(), t.get_height());
    return t.read(uint2(in.position.xy) * size / 64u);
}

// 5. 1D 배열 표본(배열 번호 1)
fragment float4 array_fragment(Varyings in [[stage_in]], texture1d_array<float> t [[texture(0)]], sampler s [[sampler(0)]])
{
    return t.sample(s, in.uv.x, 1);
}

// 6~8. 수학 내장 함수(SkyLight가 쓰는 것, METAL-DESIGN §5.4)
fragment float4 math1_fragment(Varyings in [[stage_in]])
{
    const float a = in.uv.x, b = in.uv.y;
    return float4(saturate(a * 2.0f - 0.5f), pow(a, 2.2f), sqrt(a), rsqrt(b + 1.0f) * 0.5f);
}

fragment float4 math2_fragment(Varyings in [[stage_in]])
{
    const float a = in.uv.x, b = in.uv.y;
    return float4(mix(a, b, 0.25f), fract(a * 3.7f), fabs(a - b), clamp(a, 0.2f, 0.6f));
}

fragment float4 math3_fragment(Varyings in [[stage_in]])
{
    const float a = in.uv.x, b = in.uv.y;
    const float3 v = float3(a, b, 1.0f);
    return float4(dot(v, float3(0.2f, 0.3f, 0.1f)), fmin(a, b), sign(a - 0.5f) * 0.5f + 0.5f, fmax(a, b));
}

// 9. 미분: 픽셀마다 uv가 1/64씩 바뀐다
fragment float4 derivative_fragment(Varyings in [[stage_in]])
{
    return float4(dfdx(in.uv.x) * 64.0f, dfdy(in.uv.y) * 64.0f, fwidth(in.uv.x) * 32.0f, 1.0f);
}

// 10. discard: 왼쪽 절반은 그리지 않음
fragment float4 discard_fragment_test(Varyings in [[stage_in]])
{
    if (in.uv.x < 0.5f) {
        discard_fragment();
    }
    return float4(1.0f, 0.5f, 0.25f, 1.0f);
}

// 11. bool 벡터 변환과 any·all
fragment float4 bool_fragment(Varyings in [[stage_in]])
{
    const bool3 b = bool3(in.uv.x > 0.5f, in.uv.y > 0.5f, true);
    return float4(float3(b) * 0.5f, any(b.xy) && !all(b) ? 1.0f : 0.0f);
}

// 12. 계산 단계의 읽기·쓰기 텍스처(ushort2 좌표)
kernel void texture_kernel(texture2d<float, access::read_write> t [[texture(0)]],
                           texture2d<half, access::write> h [[texture(1)]],
                           ushort2 gid [[thread_position_in_grid]])
{
    t.write(t.read(gid) * 0.5f, gid);
    h.write(half4(float4(float(gid.x), float(gid.y), 0.0f, 255.0f) / 255.0f), gid);
}
