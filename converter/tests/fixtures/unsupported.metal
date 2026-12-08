// 변환기 지원 범위 밖 기능을 쓰는 커널 (P12, WI-12.007, REQ-101).
// 각 커널을 변환하면 파이프라인 생성이 nil과 원인(기능 이름)을 담은 오류로 끝나야 한다.
// fixture 만드는 법은 같은 폴더의 README.md(`unsupported.<커널>.bc`).
#include <metal_stdlib>
using namespace metal;

// 텍스처 인자(air.texture)
kernel void uses_texture(texture2d<float, access::read> image [[texture(0)]],
                         device float *out [[buffer(0)]],
                         uint2 position [[thread_position_in_grid]])
{
    out[position.x] = image.read(position).x;
}

// 원자 연산
kernel void uses_atomic(device atomic_uint *counter [[buffer(0)]],
                        uint index [[thread_position_in_grid]])
{
    atomic_fetch_add_explicit(counter, index, memory_order_relaxed);
}

// 수학 내장 함수(@air.* 호출)
kernel void uses_math(device float *data [[buffer(0)]],
                      uint index [[thread_position_in_grid]])
{
    data[index] = sin(data[index]);
}

// 16비트 형식의 메모리 접근
kernel void uses_half(device half *data [[buffer(0)]],
                      uint index [[thread_position_in_grid]])
{
    data[index] = data[index] * 2.0h;
}

// 8비트 형식의 메모리 접근
kernel void uses_char(device uchar *data [[buffer(0)]],
                      uint index [[thread_position_in_grid]])
{
    data[index] = data[index] + 1;
}

// SIMD 그룹 함수
kernel void uses_simd(device float *data [[buffer(0)]],
                      uint index [[thread_position_in_grid]])
{
    data[index] = simd_sum(data[index]);
}
