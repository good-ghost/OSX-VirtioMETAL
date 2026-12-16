// 테셀레이션 뒤 정점 함수 fixture(WI-32.006). 제어점은 버퍼에서 patch_id로 읽는다(stage_in 없음, 1단계).
#include <metal_stdlib>
using namespace metal;

struct TessOut {
    float4 position [[position]];
    float4 color;
};

[[patch(triangle, 3)]]
vertex TessOut tess_triangle(const device float4 *points [[buffer(0)]], float3 bary [[position_in_patch]],
                             uint patch [[patch_id]], uint instance [[instance_id]]) {
    TessOut out;
    out.position = points[patch * 3] * bary.x + points[patch * 3 + 1] * bary.y + points[patch * 3 + 2] * bary.z;
    out.position.x += 0.5 * float(instance);
    out.color = float4(bary, 1);
    return out;
}

[[patch(quad, 4)]]
vertex TessOut tess_quad(const device float4 *points [[buffer(0)]], float2 uv [[position_in_patch]], uint patch [[patch_id]]) {
    TessOut out;
    const float4 top = mix(points[patch * 4], points[patch * 4 + 1], uv.x);
    const float4 bottom = mix(points[patch * 4 + 2], points[patch * 4 + 3], uv.x);
    out.position = mix(top, bottom, uv.y);
    out.color = float4(uv, 0, 1);
    return out;
}

// 2단계: stage_in 제어점과 패치마다 하나인 속성. 제어점 번호는 상수와 버퍼 값 둘 다.
struct ControlPoint {
    float4 position [[attribute(0)]];
    float2 uv [[attribute(1)]];
    int id [[attribute(3)]];
};
struct QuadPatch {
    patch_control_point<ControlPoint> points;
    float4 tint [[attribute(2)]];
};

[[patch(quad, 4)]]
vertex TessOut tess_control_points(QuadPatch patch [[stage_in]], float2 uv [[position_in_patch]]) {
    TessOut out;
    const float4 top = mix(patch.points[0].position, patch.points[1].position, uv.x);
    const float4 bottom = mix(patch.points[2].position, patch.points[3].position, uv.x);
    out.position = mix(top, bottom, uv.y);
    out.color = patch.tint + float4(patch.points[1].uv, float(patch.points[2].id), 0);
    return out;
}

struct TrianglePatch {
    patch_control_point<ControlPoint> points;
};

[[patch(triangle, 3)]]
vertex TessOut tess_dynamic_point(TrianglePatch patch [[stage_in]], float3 bary [[position_in_patch]], constant uint &k [[buffer(1)]]) {
    TessOut out;
    out.position = patch.points[k].position * bary.x + patch.points[0].position * (bary.y + bary.z);
    out.color = float4(bary, 1);
    return out;
}
