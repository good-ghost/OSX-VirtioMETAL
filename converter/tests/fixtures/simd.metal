// SIMD 그룹·quad 함수 시험 커널 (WI-27.003, REQ-120, METAL-DESIGN §5.9, METAL-ANALYSIS MA-109).
// SIMD 폭 32를 전제로 한다(번들과 리눅스 kernel-run은 subgroup 크기를 32로 고정해 실행한다). threadgroup 64라 SIMD 그룹은
// gid 32개씩이고 레인은 gid & 31이다. CPU 기준값은 simd_reference.h이고 리눅스 RADV(converter/run-kernels.sh)와 VM 번들
// (tests/metal/mtlcompute.m)이 같은 기준으로 비교한다. 입력 256개(call_reference.h의 callInput, -20..20), 출력 2 × 256 워드.
#include <metal_stdlib>
using namespace metal;

kernel void simd_builtin(device const int *in [[buffer(0)]], device int *out [[buffer(1)]], uint gid [[thread_position_in_grid]],
                         uint lane [[thread_index_in_simdgroup]], uint sg [[simdgroup_index_in_threadgroup]],
                         uint width [[threads_per_simdgroup]], uint groups [[simdgroups_per_threadgroup]],
                         ushort quadLane [[thread_index_in_quadgroup]], ushort quad [[quadgroup_index_in_threadgroup]],
                         ushort quads [[quadgroups_per_threadgroup]])
{
    out[gid] = int(lane | (sg << 8) | (width << 16) | (groups << 24));
    out[256 + gid] = int(uint(quadLane) | (uint(quad) << 8) | (uint(quads) << 16));
}

kernel void simd_reduce(device const int *in [[buffer(0)]], device int *out [[buffer(1)]], uint gid [[thread_position_in_grid]])
{
    const int v = in[gid];
    out[gid] = simd_sum(v) * 4 + int(simd_sum(float(v)) - float(simd_sum(v)));
    out[256 + gid] = simd_max(v) * 64 + simd_min(v) + int(simd_max(float(v)) - float(simd_max(v)));
}

kernel void simd_bits(device const int *in [[buffer(0)]], device int *out [[buffer(1)]], uint gid [[thread_position_in_grid]])
{
    const uint u = uint(in[gid]) * 2654435761u;
    out[gid] = int(simd_and(u) ^ simd_or(u));
    out[256 + gid] = int(simd_xor(u) + simd_product(uint(in[gid] & 3) + 1u));
}

kernel void simd_scan(device const int *in [[buffer(0)]], device int *out [[buffer(1)]], uint gid [[thread_position_in_grid]])
{
    const int v = in[gid];
    out[gid] = simd_prefix_inclusive_sum(v);
    out[256 + gid] = int(simd_prefix_exclusive_sum(float(v)));
}

kernel void simd_move(device const int *in [[buffer(0)]], device int *out [[buffer(1)]], uint gid [[thread_position_in_grid]],
                      uint lane [[thread_index_in_simdgroup]])
{
    const int v = in[gid];
    out[gid] = simd_shuffle(v, ushort((lane * 7 + 3) & 31)) * 100 + simd_shuffle_xor(v, ushort(5));
    out[256 + gid] = simd_shuffle_down(v, ushort(3)) * 100 + simd_shuffle_up(v, ushort(5));
}

kernel void simd_broadcast_fill(device const int *in [[buffer(0)]], device int *out [[buffer(1)]], uint gid [[thread_position_in_grid]])
{
    const float v = float(in[gid]);
    out[gid] = int(simd_broadcast(v, ushort(9))) * 100 + int(simd_broadcast_first(v));
    out[256 + gid] = int(simd_shuffle_and_fill_down(v, v * 2.0f, ushort(4))) * 100 +
                     int(simd_shuffle_and_fill_up(v, v * 3.0f, ushort(6), ushort(8)));
}

kernel void simd_vote(device const int *in [[buffer(0)]], device int *out [[buffer(1)]], uint gid [[thread_position_in_grid]])
{
    const int v = in[gid];
    out[gid] = (simd_any(v > 18) ? 1 : 0) + (simd_all(v > -21) ? 2 : 0) + (simd_is_first() ? 4 : 0) + (simd_any(v > 99) ? 8 : 0);
    out[256 + gid] = int(uint(uint64_t(simd_ballot(v > 0))));
}

kernel void simd_quad(device const int *in [[buffer(0)]], device int *out [[buffer(1)]], uint gid [[thread_position_in_grid]])
{
    const int v = in[gid];
    out[gid] = quad_sum(v) * 100 + quad_max(v);
    out[256 + gid] = quad_shuffle_xor(v, ushort(2)) * 10000 + (quad_shuffle_down(v, ushort(1)) + 50) * 100 + (quad_broadcast(v, ushort(2)) + 50);
}

kernel void simd_barrier(device const int *in [[buffer(0)]], device int *out [[buffer(1)]], uint gid [[thread_position_in_grid]],
                         uint lid [[thread_index_in_threadgroup]])
{
    threadgroup int shared[64];
    shared[lid] = in[gid] * 3;
    simdgroup_barrier(mem_flags::mem_threadgroup);
    out[gid] = shared[lid ^ 1];
    out[256 + gid] = (quad_any(in[gid] > 15) ? 1 : 0) + (quad_all(in[gid] > -15) ? 2 : 0);
}
