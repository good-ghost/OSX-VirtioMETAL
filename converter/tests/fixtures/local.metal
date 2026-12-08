// 지역 변수(alloca) 시험 커널 (WI-17.002, REQ-118, METAL-ANALYSIS MA-68·70).
// Metal 컴파일러가 지역 메모리(alloca)로 남기는 것을 담는다: noinline 함수에 참조로 넘기는 지역 변수, 동적 첨자를 쓰는 지역 배열,
// noinline 함수에 참조로 넘기는 지역 구조체. CPU 기준값은 local_reference.h이고 리눅스 RADV(converter/run-kernels.sh)와
// VM 번들(tests/metal/mtlcompute.m)이 같은 기준으로 비교한다. 입력 256개, 출력 2 × 256개.
#include <metal_stdlib>
using namespace metal;

constant uint kMask = 255;

__attribute__((noinline)) void bump(thread int &x, int v)
{
    x += v;
    if (x > 10) {
        x -= 7;
    }
}

kernel void local_reference(device const int *in [[buffer(0)]], device int *out [[buffer(1)]], uint gid [[thread_position_in_grid]])
{
    int x = in[gid];
    bump(x, in[(gid + 1) & kMask]);
    bump(x, 3);
    out[2 * gid] = x;
    int y = 0;
    for (uint i = 0; i < 4; ++i) {
        bump(y, in[(gid + i) & kMask]);
    }
    out[2 * gid + 1] = y;
}

kernel void local_array(device const int *in [[buffer(0)]], device int *out [[buffer(1)]], uint gid [[thread_position_in_grid]])
{
    int values[16];
    for (uint i = 0; i < 16; ++i) {
        values[i] = in[(gid + i) & kMask] * int(i);
    }
    const uint k = uint(in[gid]) & 15;
    values[k] += 100;
    int s = 0;
    for (uint i = 0; i < 16; ++i) {
        s += values[(i * 7 + k) & 15];
    }
    out[2 * gid] = values[k];
    out[2 * gid + 1] = s;
}

struct LocalRecord {
    int a;
    float b;
    int c[3];
};

__attribute__((noinline)) void fill(thread LocalRecord &r, int v)
{
    r.a = v * 2;
    r.b = float(v) * 0.5f;
    for (int i = 0; i < 3; ++i) {
        r.c[i] = v + i;
    }
}

kernel void local_struct(device const int *in [[buffer(0)]], device int *out [[buffer(1)]], uint gid [[thread_position_in_grid]])
{
    LocalRecord r;
    fill(r, in[gid]);
    const uint k = uint(in[(gid + 1) & kMask]) % 3;
    out[2 * gid] = r.a + r.c[k];
    out[2 * gid + 1] = int(r.b * 4.0f);
}
