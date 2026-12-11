// 8·16비트 쓰기 시험 커널 (WI-27.008, REQ-118, METAL-DESIGN §5.6). 한 워드에 여러 스레드의 원소가 함께 들어가도록 쓴다
// (스레드마다 자기 원소만 씀). 장치 메모리(원자 and·or), 워드 단위로 묶이는 벡터, 지역 배열(읽고 고쳐 쓰기), threadgroup
// 배열을 다룬다. CPU 기준값은 narrow_reference.h이고 리눅스 RADV(converter/run-kernels.sh)와 VM 번들(tests/metal/mtlcompute.m)이
// 같은 기준으로 비교한다. 입력 256개(call_reference.h의 callInput, -20..20), 출력 2 × 256 워드(0으로 시작), threadgroup 64.
#include <metal_stdlib>
using namespace metal;

kernel void narrow_bytes(device const int *in [[buffer(0)]], device uchar *out [[buffer(1)]], uint gid [[thread_position_in_grid]])
{
    out[gid] = uchar(in[gid] + 100);
    out[256 + gid * 3] = uchar(gid);  // 워드 경계를 넘나드는 간격
    out[1025 + gid] = uchar(255 - gid);
}

kernel void narrow_shorts(device const int *in [[buffer(0)]], device ushort *out [[buffer(1)]], uint gid [[thread_position_in_grid]])
{
    out[gid] = ushort(in[gid] * 7 + 300);
    device half *h = reinterpret_cast<device half *>(out + 256);
    h[gid] = half(in[gid]) * 0.5h;
    out[512 + gid * 2] = ushort(gid * 257);  // 2칸 간격: 워드마다 한 스레드
}

kernel void narrow_vectors(device const int *in [[buffer(0)]], device uint *out [[buffer(1)]], uint gid [[thread_position_in_grid]])
{
    device uchar4 *bytes = reinterpret_cast<device uchar4 *>(out);
    bytes[gid] = uchar4(uchar(gid), uchar(in[gid] + 50), uchar(gid ^ 0x5a), 7);
    device half2 *halves = reinterpret_cast<device half2 *>(out + 256);
    halves[gid] = half2(half(in[gid]), -half(gid & 63));
}

kernel void narrow_local(device const int *in [[buffer(0)]], device uchar *out [[buffer(1)]], uint gid [[thread_position_in_grid]])
{
    uchar values[8];
    for (uint i = 0; i < 8; ++i) {
        values[i] = uchar(i * 11);
    }
    values[uint(in[gid]) & 7] = uchar(gid);
    for (uint i = 0; i < 8; ++i) {
        out[gid * 8 + i] = values[i];
    }
}

kernel void narrow_threadgroup(device const int *in [[buffer(0)]], device uchar *out [[buffer(1)]], uint gid [[thread_position_in_grid]],
                               uint lid [[thread_index_in_threadgroup]])
{
    threadgroup uchar shared[64];
    threadgroup ushort wide[64];
    shared[lid] = uchar(in[gid] + 30);
    wide[lid] = ushort(gid * 3);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    out[gid] = shared[lid ^ 1];
    out[256 + gid * 2] = uchar(wide[lid ^ 2] & 0xff);
    out[257 + gid * 2] = uchar(wide[lid ^ 2] >> 8);
}
