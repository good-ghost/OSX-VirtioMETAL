// 캐시하지 않는 메모리를 빠르게 읽는 복사 (WI-29.007, METAL-ANALYSIS MA-133).
//
// 번들의 host-visible 매핑은 write-combine이다(VENUS-DESIGN §4.5). 쓰기는 빠르지만 memcpy로 읽으면 매번 메모리까지 가서 약
// 250 MiB/s였다. SSE4.1 스트리밍 읽기(MOVNTDQA)는 64바이트를 한 번에 가져와 약 5 GiB/s다. 일반(write-back) 메모리를 읽으면 보통
// 읽기와 같으므로 원본이 어느 쪽인지 몰라도 쓸 수 있다. macOS 13 이상의 x86_64는 모두 SSE4.1이 있다.
// 커널·Metal에 의존하지 않아 단위 테스트(tests/MetalStreamCopyTests.cpp)가 그대로 쓴다.
#ifndef VV_METAL_STREAM_COPY_H
#define VV_METAL_STREAM_COPY_H

#include <smmintrin.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

// 스트리밍 읽기는 이 크기의 버퍼로 묶인다. 이보다 작게 나눠 읽으면 이득이 없다.
enum { kVVMetalStreamLine = 64 };

// source에서 destination으로 length바이트를 복사한다. 겹치면 안 된다. 정렬은 상관없다.
static inline void VVMetalStreamCopy(void *destination, const void *source, size_t length)
{
    uint8_t *to = (uint8_t *)destination;
    const uint8_t *from = (const uint8_t *)source;
    const size_t misaligned = (size_t)((uintptr_t)from % kVVMetalStreamLine);
    const size_t head = misaligned == 0 ? 0 : kVVMetalStreamLine - misaligned;
    if (length < head + kVVMetalStreamLine) {
        memcpy(to, from, length);
        return;
    }
    memcpy(to, from, head);
    to += head;
    from += head;
    length -= head;
    // 스트리밍 읽기는 순서가 느슨하다. 앞서 확인한 GPU 완료보다 먼저 읽은 값을 쓰지 않게 막는다.
    _mm_mfence();
    for (; length >= kVVMetalStreamLine; length -= kVVMetalStreamLine) {
        __m128i *line = (__m128i *)(uintptr_t)from;  // 64바이트 정렬이다. 내장 함수가 const를 받지 않는다
        const __m128i a = _mm_stream_load_si128(line);
        const __m128i b = _mm_stream_load_si128(line + 1);
        const __m128i c = _mm_stream_load_si128(line + 2);
        const __m128i d = _mm_stream_load_si128(line + 3);
        _mm_storeu_si128((__m128i *)(void *)to, a);
        _mm_storeu_si128((__m128i *)(void *)(to + 16), b);
        _mm_storeu_si128((__m128i *)(void *)(to + 32), c);
        _mm_storeu_si128((__m128i *)(void *)(to + 48), d);
        to += kVVMetalStreamLine;
        from += kVVMetalStreamLine;
    }
    memcpy(to, from, length);
}

#endif
