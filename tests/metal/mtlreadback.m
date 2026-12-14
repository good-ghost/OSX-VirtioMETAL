// Shared 버퍼의 CPU 읽기 속도 (WI-29.007). 번들의 host-visible 매핑은 write-combine이라 memcpy 읽기가 느리다(METAL-ANALYSIS
// MA-133). 같은 내용을 memcpy와 스트리밍 읽기(SSE4.1 MOVNTDQA)로 일반 메모리에 옮겨 속도를 비교하고 내용을 확인한다.
//   VVMETAL_ENABLE=1 mtlreadback [크기 MiB, 기본 16] [반복, 기본 5]
// 종료 코드: 0 = 내용이 모두 같음, 1 = 다름, 2 = 장치 없음·사용법
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <string.h>
#include <time.h>

#include "../../bundle/src/VVMetalStreamCopy.h"

static const char *const kDeviceName = "Virtio GPU";

static double milliseconds(uint64_t since)
{
    return (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - since) / 1e6;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        const long mebibytes = argc > 1 ? strtol(argv[1], NULL, 10) : 16;
        const long rounds = argc > 2 ? strtol(argv[2], NULL, 10) : 5;
        if (argc > 3 || mebibytes < 1 || mebibytes > 64 || rounds < 1 || rounds > 1000) {
            fprintf(stderr, "사용: VVMETAL_ENABLE=1 mtlreadback [크기 MiB 1~64] [반복 1~1000]\n");
            return 2;
        }
        id<MTLDevice> device = nil;
        for (id<MTLDevice> candidate in MTLCopyAllDevices()) {
            if ([candidate.name isEqualToString:@(kDeviceName)]) {
                device = candidate;
            }
        }
        const size_t length = (size_t)mebibytes << 20;
        id<MTLBuffer> buffer = [device newBufferWithLength:length options:MTLResourceStorageModeShared];
        uint8_t *expected = malloc(length), *got = malloc(length);
        if (buffer == nil || expected == NULL || got == NULL) {
            fprintf(stderr, "%s 장치나 버퍼가 없습니다(VVMETAL_ENABLE=1, 번들 설치 확인)\n", kDeviceName);
            return 2;
        }
        arc4random_buf(expected, length);
        uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        memcpy(buffer.contents, expected, length);
        const double writeMs = milliseconds(start);
        double copyMs = 0, streamMs = 0;
        int wrong = 0;
        for (long i = 0; i < rounds; i++) {
            memset(got, 0, length);
            start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            memcpy(got, buffer.contents, length);
            copyMs += milliseconds(start);
            wrong += memcmp(got, expected, length) != 0;
            memset(got, 0, length);
            start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            VVMetalStreamCopy(got, buffer.contents, length);
            streamMs += milliseconds(start);
            wrong += memcmp(got, expected, length) != 0;
        }
        printf("size=%ldMiB write=%.0fMiB/s memcpy-read=%.0fMiB/s stream-read=%.0fMiB/s wrong=%d\n", mebibytes,
               mebibytes * 1000.0 / writeMs, mebibytes * rounds * 1000.0 / copyMs, mebibytes * rounds * 1000.0 / streamMs, wrong);
        free(expected);
        free(got);
        return wrong == 0 ? 0 : 1;
    }
}
