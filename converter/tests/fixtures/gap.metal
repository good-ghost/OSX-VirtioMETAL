// 작은 빈틈 시험 함수 (WI-16.003, REQ-118, METAL-ANALYSIS MA-64·66).
// QuartzCore 셰이더가 쓰지만 WI-16.002까지 변환하지 못한 것을 하나씩 담는다: 정수 min·max·clamp·abs, 수 → bool 변환,
// thread_index_in_threadgroup(uint·ushort), threadgroups_per_grid, unpack·pack, 정수 텍스처(uint 읽기, int 읽기·쓰기), ushort vertex_id, point_size·point_coord.
// 버퍼 커널의 CPU 기준값은 gap_reference.h이고 리눅스 RADV(converter/run-kernels.sh)와 VM 번들(tests/metal/mtlcompute.m)이
// 같은 기준으로 비교한다. 텍스처·점 함수는 converter/run-render.sh와 tests/metal/mtlrender.m이 그려서 비교한다.
#include <metal_stdlib>
using namespace metal;

constant uint kMask = 255;

kernel void gap_integer_math(device const int *in [[buffer(0)]], device int *out [[buffer(1)]], uint gid [[thread_position_in_grid]])
{
    const int a = in[gid];
    const int b = in[(gid + 1) & kMask];
    out[4 * gid + 0] = min(a, b);
    out[4 * gid + 1] = int(max(uint(a), uint(b)));
    out[4 * gid + 2] = clamp(a, -5, 7);
    out[4 * gid + 3] = abs(a) + int(clamp(uint(b), 3u, 9u));
}

kernel void gap_bool_convert(device const float *f [[buffer(0)]], device const int *in [[buffer(1)]], device int *out [[buffer(2)]],
                             uint gid [[thread_position_in_grid]])
{
    const bool x = bool(f[gid]);
    const bool2 y = bool2(float2(f[gid], f[(gid + 1) & kMask]));
    const bool z = bool(in[gid]);
    out[gid] = (x ? 1 : 0) + (y.x ? 2 : 0) + (y.y ? 4 : 0) + (z ? 8 : 0);
}

kernel void gap_thread_index(device uint *out [[buffer(0)]], uint lid [[thread_index_in_threadgroup]],
                             uint gid [[thread_position_in_grid]])
{
    out[gid] = lid * 1000u + gid;
}

kernel void gap_thread_index_short(device uint *out [[buffer(0)]], ushort lid [[thread_index_in_threadgroup]],
                                   uint gid [[thread_position_in_grid]])
{
    out[gid] = uint(lid) * 1000u + gid;
}

// unpack_unorm4x8_to_float·pack_float_to_snorm4x8와 threadgroups_per_grid(threadgroup 64개 × 4 → x = 4).
kernel void gap_pack_grid(device const uint *in [[buffer(0)]], device float4 *unpacked [[buffer(1)]], device uint *packed [[buffer(2)]],
                          uint3 groups [[threadgroups_per_grid]], uint3 position [[thread_position_in_grid]])
{
    // Metal은 내장 위치 인자가 모두 스칼라이거나 모두 같은 크기의 벡터이길 요구한다.
    const uint gid = position.x;
    const float4 v = unpack_unorm4x8_to_float(in[gid]);
    unpacked[gid] = v + float(groups.x);
    packed[gid] = pack_float_to_snorm4x8(v * 2.0f - 1.0f);
}

// 8×8 uint 텍스처를 64×64 첨부에 8배로 늘려 그린다(픽셀 위치로 읽기).
fragment float4 gap_uint_texture_fragment(float4 position [[position]], texture2d<uint> source [[texture(0)]])
{
    const uint4 v = source.read(uint2(position.xy) / 8);
    return float4(v) / 255.0f;
}

// int 읽기·쓰기 텍스처: 값에서 50을 뺀다(음수 포함).
kernel void gap_int_texture(texture2d<int, access::read_write> texels [[texture(0)]], uint2 gid [[thread_position_in_grid]])
{
    const int4 v = texels.read(gid);
    texels.write(v - int4(50), gid);
}

struct GapPoint {
    float4 position [[position]];
    float size [[point_size]];
};

// 점 4개(64×64 첨부의 (16,16)·(48,16)·(16,48)·(48,48) 중심, 크기 16), ushort vertex_id.
vertex GapPoint gap_point_vertex(ushort vid [[vertex_id]])
{
    GapPoint out;
    out.position = float4((vid & 1) != 0 ? 0.5f : -0.5f, (vid & 2) != 0 ? -0.5f : 0.5f, 0.0f, 1.0f);
    out.size = 16.0f;
    return out;
}

fragment float4 gap_point_fragment(float2 coord [[point_coord]])
{
    return float4(coord.x, coord.y, 0.5f, 1.0f);
}
