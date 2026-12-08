// 변환기 렌더 시험 셰이더 (WI-15.004). 정점·조각 진입점과 단계 입출력의 기준이다.
// fixture 만드는 법은 README.md. 리눅스 render-run이 같은 장면을 그려 기준 픽셀과 비교한다.
#include <metal_stdlib>
using namespace metal;

// 1. 단색: 정점 버퍼 없이 vertex_id로 화면을 덮는 삼각형(상수 배열 없이 산술로)
vertex float4 solid_vertex(uint vid [[vertex_id]])
{
    const float x = vid == 1 ? 3.0f : -1.0f;
    const float y = vid == 2 ? 3.0f : -1.0f;
    return float4(x, y, 0.0f, 1.0f);
}

fragment float4 solid_fragment()
{
    return float4(0.25f, 0.5f, 0.75f, 1.0f);
}

// 2. 정점 버퍼와 보간: 장치 버퍼의 정점을 vertex_id로 읽고, 상수 버퍼의 오프셋을 더한다
struct Vertex {
    float2 position;
    float4 color;
};

struct Varyings {
    float4 position [[position]];
    float4 color;
    float2 coord [[center_no_perspective]];
    uint id [[flat]];
};

vertex Varyings buffer_vertex(const device Vertex *vertices [[buffer(0)]],
                              constant float2 &offset [[buffer(1)]],
                              uint vid [[vertex_id]],
                              uint iid [[instance_id]])
{
    Varyings out;
    const Vertex v = vertices[vid];
    out.position = float4(v.position + offset + float2(float(iid) * 0.5f, 0.0f), 0.0f, 1.0f);
    out.color = v.color;
    out.coord = v.position;
    out.id = vid + iid * 3;
    return out;
}

fragment float4 color_fragment(Varyings in [[stage_in]])
{
    return in.color;
}

fragment float4 flat_fragment(Varyings in [[stage_in]])
{
    return float4(float(in.id) * 0.25f, in.coord.x * 0.5f + 0.5f, in.coord.y * 0.5f + 0.5f, 1.0f);
}

// 3. [[stage_in]] 정점 속성(파이프라인의 정점 서술자로 읽음)
struct VertexIn {
    float2 position [[attribute(0)]];
    float4 color [[attribute(1)]];
};

vertex Varyings attribute_vertex(VertexIn in [[stage_in]], uint vid [[vertex_id]])
{
    Varyings out;
    out.position = float4(in.position, 0.0f, 1.0f);
    out.color = in.color;
    out.coord = in.position;
    out.id = vid;
    return out;
}

// 4. 조각 내장 변수, 조각 단계 버퍼, 색 출력 두 개
struct TwoColors {
    float4 first [[color(0)]];
    float4 second [[color(1)]];
};

fragment TwoColors builtin_fragment(float4 position [[position]],
                                    bool front [[front_facing]],
                                    constant float4 &tint [[buffer(0)]])
{
    TwoColors out;
    // 수학 내장 함수(floor 등)는 WI-15.005 범위라 쓰지 않는다. 픽셀 중심(x + 0.5)을 그대로 나눈다.
    out.first = float4(position.x / 64.0f, position.y / 64.0f, front ? 1.0f : 0.0f, 1.0f);
    out.second = tint;
    return out;
}
