// 기준 compute 커널 2: 행렬 곱 (WI-9.005, AC-16)
// 확인하는 기능: 2차원 스레드 위치(uint2), 구조체 상수 인자, 반복문, 정수 곱·덧셈 인덱스 계산, 실수 곱셈 누적
#include <metal_stdlib>
using namespace metal;

struct MatmulShape {
    uint rows;    // A와 C의 행 수
    uint inner;   // A의 열 수 = B의 행 수
    uint columns; // B와 C의 열 수
};

kernel void matmul(device const float *a [[buffer(0)]],
                   device const float *b [[buffer(1)]],
                   device float *c [[buffer(2)]],
                   constant MatmulShape &shape [[buffer(3)]],
                   uint2 position [[thread_position_in_grid]])
{
    const uint row = position.y;
    const uint column = position.x;
    if (row >= shape.rows || column >= shape.columns) {
        return;
    }
    float sum = 0.0f;
    for (uint k = 0; k < shape.inner; ++k) {
        sum += a[row * shape.inner + k] * b[k * shape.columns + column];
    }
    c[row * shape.columns + column] = sum;
}
