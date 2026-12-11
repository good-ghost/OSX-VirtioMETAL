// 원자 연산 시험 커널 (WI-27.002, REQ-120, METAL-DESIGN §5.9, METAL-ANALYSIS MA-109).
// 장치 메모리의 32비트 정수 원자 연산(더하기·빼기·최소·최대·or·xor·교환·비교 교환·읽기·쓰기), 실수 더하기·빼기
// (비교 교환 반복), 커널 안 threadgroup 원자 변수를 쓴다. 결과는 실행 순서와 관계없이 정해지게 만들었다.
// CPU 기준값은 atomic_reference.h이고 리눅스 RADV(converter/run-kernels.sh)와 VM 번들(tests/metal/mtlcompute.m)이 같은
// 기준으로 비교한다. 입력 256개(call_reference.h의 callInput, -20..20), 출력 2 × 256 워드(0으로 시작), threadgroup 64.
#include <metal_stdlib>
using namespace metal;

kernel void atomic_add_sub(device const int *in [[buffer(0)]], device atomic_int *out [[buffer(1)]],
                           uint gid [[thread_position_in_grid]])
{
    atomic_fetch_add_explicit(&out[uint(in[gid]) & 15], 1, memory_order_relaxed);
    atomic_fetch_add_explicit(&out[16 + (gid & 15)], in[gid], memory_order_relaxed);
    atomic_fetch_sub_explicit(&out[32 + (gid & 7)], in[gid] * 2, memory_order_relaxed);
    // 더하기가 돌려준 이전 값은 0 이상이어야 한다(그 칸에는 1씩만 더한다)
    const int before = atomic_fetch_add_explicit(&out[40 + (gid & 3)], 1, memory_order_relaxed);
    atomic_fetch_add_explicit(&out[44], before >= 0 ? 1 : 1000, memory_order_relaxed);
}

kernel void atomic_min_max(device const int *in [[buffer(0)]], device atomic_int *out [[buffer(1)]],
                           uint gid [[thread_position_in_grid]])
{
    atomic_fetch_min_explicit(&out[gid & 7], in[gid], memory_order_relaxed);
    atomic_fetch_max_explicit(&out[8 + (gid & 7)], in[gid], memory_order_relaxed);
    device atomic_uint *bits = reinterpret_cast<device atomic_uint *>(out);
    atomic_fetch_max_explicit(&bits[16 + (gid & 7)], uint(in[gid]), memory_order_relaxed);
    atomic_fetch_min_explicit(&bits[24 + (gid & 7)], uint(in[gid]) | 0x80000000u, memory_order_relaxed);
    atomic_fetch_or_explicit(&bits[32 + (gid & 3)], 1u << (gid & 31), memory_order_relaxed);
    atomic_fetch_xor_explicit(&bits[36 + (gid & 3)], uint(in[gid]) * 2654435761u, memory_order_relaxed);
    atomic_fetch_and_explicit(&bits[40 + (gid & 3)], ~(1u << (gid & 31)), memory_order_relaxed);
}

kernel void atomic_exchange_cas(device const int *in [[buffer(0)]], device atomic_int *out [[buffer(1)]],
                                uint gid [[thread_position_in_grid]])
{
    // 스레드마다 자기 칸만 쓴다: 교환이 돌려준 이전 값(0), 틀린 기대값으로 실패한 비교 교환이 돌려준 현재 값,
    // 맞는 기대값으로 성공한 비교 교환
    const int old = atomic_exchange_explicit(&out[gid], in[gid], memory_order_relaxed);
    int expected = in[gid] + 1;
    const bool failed = !atomic_compare_exchange_weak_explicit(&out[gid], &expected, 7, memory_order_relaxed,
                                                               memory_order_relaxed);
    int current = in[gid];
    bool swapped = false;
    while (!swapped) {
        swapped = atomic_compare_exchange_weak_explicit(&out[gid], &current, in[gid] * 3, memory_order_relaxed,
                                                        memory_order_relaxed);
    }
    atomic_store_explicit(&out[256 + gid], old * 100 + (failed ? 1 : 0) * 10 + expected - in[gid], memory_order_relaxed);
}

kernel void atomic_counter(device const int *in [[buffer(0)]], device atomic_int *out [[buffer(1)]],
                           uint gid [[thread_position_in_grid]])
{
    // 비교 교환 반복으로 만든 공용 카운터: 모든 스레드가 1씩, 입력이 양수인 스레드는 한 번 더
    const int times = in[gid] > 0 ? 2 : 1;
    for (int k = 0; k < times; ++k) {
        int seen = atomic_load_explicit(&out[0], memory_order_relaxed);
        while (!atomic_compare_exchange_weak_explicit(&out[0], &seen, seen + 1, memory_order_relaxed,
                                                      memory_order_relaxed)) {
        }
    }
    atomic_store_explicit(&out[1 + gid], in[gid] * 5, memory_order_relaxed);
    // 방금 쓴 자기 칸을 원자 읽기로 다시 읽는다(출력 512 워드 안에서)
    if (gid < 255) {
        atomic_store_explicit(&out[257 + gid], atomic_load_explicit(&out[1 + gid], memory_order_relaxed) + 1,
                              memory_order_relaxed);
    }
}

kernel void atomic_threadgroup(device const int *in [[buffer(0)]], device atomic_int *out [[buffer(1)]],
                               uint gid [[thread_position_in_grid]], uint lid [[thread_index_in_threadgroup]],
                               uint group [[threadgroup_position_in_grid]])
{
    threadgroup atomic_int counter;
    threadgroup atomic_int sum;
    if (lid == 0) {
        atomic_store_explicit(&counter, 0, memory_order_relaxed);
        atomic_store_explicit(&sum, 0, memory_order_relaxed);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    const int ticket = atomic_fetch_add_explicit(&counter, 1, memory_order_relaxed);
    atomic_fetch_add_explicit(&sum, in[gid], memory_order_relaxed);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    // 표는 0..63 중 하나라 같은 그룹의 표를 모으면 0..63이 한 번씩 나온다
    atomic_fetch_add_explicit(&out[group * 64 + uint(ticket)], 1, memory_order_relaxed);
    if (lid == 0) {
        atomic_store_explicit(&out[256 + group], atomic_load_explicit(&counter, memory_order_relaxed), memory_order_relaxed);
        atomic_store_explicit(&out[260 + group], atomic_load_explicit(&sum, memory_order_relaxed), memory_order_relaxed);
    }
}

kernel void atomic_float_add(device const int *in [[buffer(0)]], device atomic_float *out [[buffer(1)]],
                             uint gid [[thread_position_in_grid]])
{
    // 0.5 단위의 작은 값만 더해 실행 순서와 관계없이 결과가 정확하다
    atomic_fetch_add_explicit(&out[gid & 7], float(in[gid]) * 0.5f, memory_order_relaxed);
    atomic_fetch_sub_explicit(&out[8 + (gid & 7)], float(in[gid]), memory_order_relaxed);
    const float before = atomic_fetch_add_explicit(&out[16 + (gid & 3)], 1.0f, memory_order_relaxed);
    atomic_fetch_add_explicit(&out[20], before >= 0.0f ? 1.0f : 1000.0f, memory_order_relaxed);
}
