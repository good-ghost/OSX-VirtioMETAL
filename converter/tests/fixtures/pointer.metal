// 포인터 추적, 상수 배열, 비트 함수, 반복문 안의 조건부 탈출 시험 커널 (WI-29.010b).
// 기준값은 pointer_reference.h. 리눅스 kernel-run과 VM의 tests/metal/mtlreach.m이 같은 소스를 쓴다.
// 모든 커널: buffer(0) 입력 uint 256개, buffer(1) 출력 uint 4개 × 64, 스레드 64개.
#include <metal_stdlib>
using namespace metal;

constant uint kCount = 256;

// 시작점이 조건에 따라 다르고, 중간에 null이 될 수 있는 포인터를 반복문에서 옮긴다(phi·select·null 비교).
kernel void pointer_walk(const device uint *in [[buffer(0)]], device uint *out [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    const device uint *p = (in[i] & 1) ? in + i : in + 2 * i;
    const device uint *end = in + kCount;
    const device uint *last = nullptr;
    uint sum = 0, steps = 0;
    while (p < end && steps < 20) {
        sum += *p * (steps + 1);
        if ((*p & 7) == 3) {
            last = p;
        }
        p += 1 + (*p & 3);
        ++steps;
    }
    out[4 * i] = sum;
    out[4 * i + 1] = steps;
    out[4 * i + 2] = last ? *last : 0xFFFFFFFFu;
    out[4 * i + 3] = last == nullptr;
}

struct View {
    const device uint *data;
    const device uint *limit;
    uint scale;
};

static __attribute__((noinline)) uint readView(View v, uint at)
{
    const device uint *p = v.data + at;
    return p < v.limit ? *p * v.scale : 7;
}

// 포인터를 담은 구조체를 함수에 넘기고, 지역 배열에 넣어 변수 첨자로 꺼낸다(insertvalue, 지역 변수의 포인터).
kernel void pointer_struct(const device uint *in [[buffer(0)]], device uint *out [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    View views[4];
    for (uint k = 0; k < 4; ++k) {
        views[k] = View{in + k * 60, in + kCount - k, k + 1};
    }
    out[4 * i] = readView(views[in[i] & 3], i);
    out[4 * i + 1] = readView(views[i & 3], 10 * i);
    const View copy = views[(in[i] >> 3) & 3];
    out[4 * i + 2] = copy.data[i % 16] + copy.scale;
    thread uint local[8];
    for (uint k = 0; k < 8; ++k) {
        local[k] = in[i + k];
    }
    thread uint *a = local + (i & 3), *b = local + 4 + (i & 1);
    thread uint *chosen = (in[i + 1] & 1) ? a : b;
    *chosen += 100;
    out[4 * i + 3] = *a * 3 + *b;
}

struct Entry {
    uint key;
    half weight;
    uchar small[3];
    float2 pair;
};

constant Entry kEntries[4] = {{3, 0.5h, {1, 2, 3}, {1.0f, -2.0f}},
                              {70000, -1.25h, {4, 5, 255}, {0.25f, 8.0f}},
                              {0, 2.0h, {7, 0, 9}, {-16.0f, 0.0f}},
                              {0xFFFFFFFFu, 0.0h, {10, 11, 12}, {3.0f, 0.125f}}};
constant ushort kShorts[5] = {1, 20, 300, 4000, 50000};

// 프로그램 안의 상수 배열과 0으로 채운 지역 구조체(memset), 구조체 복사(memcpy)
struct Histogram {
    uint bins[12];
    uint total;
};

kernel void constant_table(const device uint *in [[buffer(0)]], device uint *out [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    constant Entry &e = kEntries[in[i] & 3];
    out[4 * i] = e.key + e.small[in[i + 1] % 3] + kShorts[i % 5];
    out[4 * i + 1] = as_type<uint>(float(e.weight) + e.pair[i & 1]);
    Histogram h = {};
    for (uint k = 0; k < 32; ++k) {
        h.bins[in[i + k] % 12] += k;
        h.total += 1;
    }
    Histogram other = h;
    other.bins[i % 12] = 5;
    out[4 * i + 2] = h.bins[i % 12] + (other.bins[(i + 1) % 12] << 8) + (h.total << 20);
    out[4 * i + 3] = other.bins[i % 12];
}

kernel void integer_bits(const device uint *in [[buffer(0)]], device uint *out [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    const uint x = (i % 5 == 0) ? 0 : in[i], y = in[i + 1];
    const ushort xs = ushort(x);
    const uchar xc = uchar(x);
    const uint m = x < y ? x : y, M = x > y ? x : y;
    const int sm = int(x) < int(y) ? int(x) : int(y);
    out[4 * i] = clz(x) + (ctz(x) << 6) + (popcount(x) << 12) + (uint(clz(xs)) << 18) + (uint(ctz(xs)) << 23);
    out[4 * i + 1] = reverse_bits(x) ^ (uint(reverse_bits(xs)) << 3) ^ (uint(popcount(xc)) << 28);
    out[4 * i + 2] = mulhi(x, y) ^ as_type<uint>(mulhi(as_type<int>(x), as_type<int>(y))) ^ absdiff(x, y);
    out[4 * i + 3] = m ^ (M << 1) ^ (uint(sm) << 2) ^ uint(clz(xc));
}

// 조건부 탈출 뒤에 나머지가 이어지는 반복문(MPSImage traceEdges_lines와 같은 모양)과 안쪽 반복문
kernel void loop_escape(const device uint *in [[buffer(0)]], device uint *out [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    uint at = i, trail = 0, turns = 0, inner = 0;
    while (true) {
        if (in[at] & 4) {
            trail = trail * 5 + 1;
            if (++turns > 6) {
                break;
            }
        }
        if (in[at] & 8) {
            trail += in[at] & 0xFF;
        } else {
            for (uint k = 0; k < (in[at] & 3); ++k) {
                if (in[at + k] & 16) {
                    if (inner > 30) {
                        break;
                    }
                    inner += 2;
                }
                inner += 1;
            }
            trail ^= inner;
        }
        at = (at + 1 + (in[at] & 1)) % 200;
        if (at == i) {
            ++turns;
        }
        turns += (at & 31) == 0;
    }
    out[4 * i] = trail;
    out[4 * i + 1] = at;
    out[4 * i + 2] = turns;
    out[4 * i + 3] = inner;
}

// 실수 함수: 결과를 실수 비트로 남기고 허용 오차로 비교한다
kernel void float_functions(const device uint *in [[buffer(0)]], device uint *out [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    const float x = float(in[i] % 2000) / 1000.0f - 1.0f, p = float(in[i + 1] % 5000) / 1000.0f + 0.1f;
    float c;
    const float s = sincos(3.0f * x, c);
    out[4 * i] = as_type<uint>(s + 2.0f * c + sinpi(x) + cospi(x));
    out[4 * i + 1] = as_type<uint>(tanh(x) + sinh(x) + cosh(x) + atan(x));
    out[4 * i + 2] = as_type<uint>(asin(x) + acos(x * 0.5f) + asinh(x) + atanh(x * 0.5f));
    out[4 * i + 3] = as_type<uint>(log10(p) + exp10(x) + fmod(p * 3.0f, 1.7f) + fmod(-p, 0.9f));
}

// 실행 중에 고르는 메모리: 두 버퍼 사이(읽기), 크기가 다른 두 지역 배열 사이(읽고 쓰기), 반복문에서 바뀌는 포인터와 null
kernel void pointer_choice(const device uint *in [[buffer(0)]], device uint *out [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    out[4 * i] = in[i] ^ 0x55u;
    const device uint *source = (in[i] & 2) ? in + i : out + 4 * i;
    thread uint few[3], many[6];
    for (uint k = 0; k < 3; ++k) {
        few[k] = in[i + k] & 0xFFF;
    }
    for (uint k = 0; k < 6; ++k) {
        many[k] = in[i + 2 * k] & 0xFFFF;
    }
    thread uint *work = (in[i] & 4) ? few + i % 3 : many + i % 6;
    const uint first = *source;
    *work += 1000;
    const device uint *walker = nullptr;
    uint sum = 0;
    for (uint k = 0; k < 6; ++k) {
        if (walker) {
            sum = sum * 3 + *walker;
        }
        const uint turn = (in[i + k] >> 2) % 3;
        walker = turn == 0 ? nullptr : turn == 1 ? in + i + k : out + 4 * i;
    }
    out[4 * i + 1] = first;
    out[4 * i + 2] = sum;
    out[4 * i + 3] = few[0] + 3 * few[1] + 5 * few[2] + 7 * many[0] + 11 * many[1] + 13 * many[2] + 17 * many[3] + 19 * many[4] + 23 * many[5];
}
