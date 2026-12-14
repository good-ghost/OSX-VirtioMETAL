// 격자 내장 인자와 인자 정보(reflection) 시험 커널 (WI-29.010). VM의 tests/metal/mtlgrid.m도 같은 소스를 실행한다.
#include <metal_stdlib>
using namespace metal;

// 스레드마다 uint 16개를 남긴다. 격자의 폭·높이는 extent로 받아 threads_per_grid와 따로 확인한다.
kernel void grid_values(device uint *out [[buffer(0)]], constant uint2 &extent [[buffer(1)]], uint3 p [[thread_position_in_grid]],
                        uint3 g [[threadgroup_position_in_grid]], uint3 l [[thread_position_in_threadgroup]],
                        uint3 n [[threads_per_threadgroup]], uint3 threads [[threads_per_grid]], uint3 groups [[threadgroups_per_grid]],
                        uint3 nominal [[dispatch_threads_per_threadgroup]], uint index [[thread_index_in_threadgroup]])
{
    device uint *o = out + 16 * (p.x + extent.x * (p.y + extent.y * p.z));
    o[0] += 1;
    o[1] = g.x + 1000 * g.y + 1000000 * g.z;
    o[2] = l.x + 1000 * l.y + 1000000 * l.z;
    o[3] = n.x + 1000 * n.y + 1000000 * n.z;
    o[4] = threads.x;
    o[5] = threads.y;
    o[6] = threads.z;
    o[7] = groups.x + 1000 * groups.y + 1000000 * groups.z;
    o[8] = nominal.x + 1000 * nominal.y + 1000000 * nominal.z;
    o[9] = index;
}

// 1차원 격자를 ushort·uint로 받는 형식
kernel void grid_narrow(device uint *out [[buffer(0)]], ushort p [[thread_position_in_grid]], ushort threads [[threads_per_grid]],
                        ushort nominal [[dispatch_threads_per_threadgroup]], ushort n [[threads_per_threadgroup]])
{
    out[p] = uint(p) + (uint(threads) << 10) + (uint(nominal) << 20) + (uint(n) << 26);
}

struct Inner {
    float3 a;
    ushort b[4];
};

struct Params {
    float4 color;
    uint count;
    Inner inner[2];
    packed_float3 packed;
    float4x4 matrix;
    bool flag;
};

kernel void grid_arguments(device float *out [[buffer(3)]], constant Params &params [[buffer(5)]],
                           texture2d<float> source [[texture(1)]], texture2d<float, access::write> target [[texture(2)]],
                           sampler smp [[sampler(0)]], threadgroup uint *scratch [[threadgroup(0)]], device uint *unusedOne [[buffer(7)]],
                           const device Inner *list [[buffer(8)]], depth2d<float> shadow [[texture(4)]], uint2 p [[thread_position_in_grid]])
{
    scratch[0] = p.x;
    out[p.x] = params.color.x * float(params.count) + source.sample(smp, float2(0)).x + list[p.x].a.x + float(params.inner[1].b[2]) +
               float(scratch[0]);
    target.write(float4(1), p);
}
