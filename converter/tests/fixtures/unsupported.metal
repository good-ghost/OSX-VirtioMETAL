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

// 상수가 아닌 표본 오프셋(WI-27.008에서 더함). Vulkan 규칙상 받지 않는다(MA-71): 이 파일에서 받지 않는 기능으로 남은 것
kernel void uses_offset(texture2d<float> image [[texture(0)]], sampler s [[sampler(0)]], device float *out [[buffer(0)]],
                        uint index [[thread_position_in_grid]])
{
    out[index] = image.sample(s, float2(0.5f), level(0), int2(int(index & 1), 0)).x;
}

// 상수가 아닌 텍셀 오프셋은 LOD 0에서만 좌표로 옮길 수 있다(WI-29.010b). 다른 LOD는 mip 단계마다 텍셀 크기가 달라 받지 않는다.
kernel void uses_level_offset(texture2d<float> image [[texture(0)]], sampler s [[sampler(0)]], device float *out [[buffer(0)]],
                              uint index [[thread_position_in_grid]])
{
    out[index] = image.sample(s, float2(0.5f), level(float(index)), int2(int(index & 1), 0)).x;
}

// argument buffer에서 받지 않는 것(WI-30.009): 서로 다른 자리에서 읽은 버퍼 포인터를 골라 쓰기, 반복하며 메모리의 포인터 따라가기
struct ChooseArguments {
    device uint *a [[id(0)]];
    device uint *b [[id(1)]];
    device uint *out [[id(2)]];
};

kernel void uses_argument_choice(constant ChooseArguments &args [[buffer(0)]], uint index [[thread_position_in_grid]])
{
    device uint *chosen = (index & 1) != 0 ? args.a : args.b;
    args.out[index] = chosen[index];
}

struct ListNode {
    device ListNode *next;
    uint value;
};

kernel void uses_pointer_chase(device ListNode *head [[buffer(0)]], device uint *out [[buffer(1)]], uint index [[thread_position_in_grid]])
{
    uint sum = 0;
    device ListNode *node = head;
    for (uint i = 0; i < index + 4; i++) {
        sum += node->value;
        node = node->next;
    }
    out[index] = sum;
}
