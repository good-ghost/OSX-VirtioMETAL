// mtlstats: 번들의 Metal 상태 카운터(REQ-103)가 실제 작업 수와 맞는지 같은 프로세스 안에서 확인한다 (WI-11.008).
// 끝나면 번들이 남긴 종료 요약(reason=exit)을 scripts/metal-stats.sh로 확인할 수 있도록 pid와 기대 합계를 출력한다.
// 사용: VVMETAL_ENABLE=1 mtlstats
// 종료 코드: 0 = 모든 검사 통과, 1 = 실패 있음, 2 = 장치 없음.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static const char *const kDeviceName = "Virtio GPU";
static const char *const kBundleExecutable = "/Library/GPUBundles/VirtioMetal.bundle/Contents/MacOS/VirtioMetal";
static const int kBuffers = 5;
static const int kEmptyCommandBuffers = 7;
static const int kBlitCommandBuffers = 3;
static const NSUInteger kLength = 4096;

static int gChecks, gFailures;

static void check(BOOL condition, const char *what)
{
    gChecks++;
    if (!condition) {
        gFailures++;
        printf("FAIL %s\n", what);
    }
}

static NSDictionary<NSString *, NSNumber *> *statistics(void)
{
    void *handle = dlopen(kBundleExecutable, RTLD_NOLOAD | RTLD_LAZY);
    NSDictionary *(*copy)(void) = handle != NULL ? (NSDictionary * (*)(void)) dlsym(handle, "VVMetalCopyStatistics") : NULL;
    return copy != NULL ? copy() : nil;
}

static long delta(NSDictionary *before, NSDictionary *after, NSString *key)
{
    return [after[key] longValue] - [before[key] longValue];
}

int main(void)
{
    @autoreleasepool {
        id<MTLDevice> device = nil;
        for (id<MTLDevice> candidate in MTLCopyAllDevices()) {
            if (strcmp(candidate.name.UTF8String, kDeviceName) == 0) {
                device = candidate;
            }
        }
        if (device == nil) {
            fprintf(stderr, "%s 장치가 없습니다(VVMETAL_ENABLE=1, 번들 설치 확인)\n", kDeviceName);
            return 2;
        }
        NSDictionary *before = statistics();
        check(before != nil, "VVMetalCopyStatistics available");
        check([before[@"devices"] longValue] == 1, "devices == 1 after device creation");
        id<MTLCommandQueue> queue = [device newCommandQueue];
        NSMutableArray<id<MTLBuffer>> *buffers = [NSMutableArray array];
        for (int i = 0; i < kBuffers; i++) {
            [buffers addObject:[device newBufferWithLength:kLength options:MTLResourceStorageModeShared]];
        }
        check([device newBufferWithLength:0 options:MTLResourceStorageModeShared] == nil, "length 0 refused");
        id<MTLCommandBuffer> last = nil;
        for (int i = 0; i < kEmptyCommandBuffers + kBlitCommandBuffers; i++) {
            id<MTLCommandBuffer> commandBuffer = [queue commandBuffer];
            if (i >= kEmptyCommandBuffers) {
                id<MTLBlitCommandEncoder> blit = [commandBuffer blitCommandEncoder];
                [blit copyFromBuffer:buffers[0] sourceOffset:0 toBuffer:buffers[1] destinationOffset:0 size:kLength];
                [blit endEncoding];
            }
            [commandBuffer commit];
            last = commandBuffer;
        }
        [last waitUntilCompleted];
        usleep(100000);  // 완료 스레드가 마지막 완료를 세게 한다
        NSDictionary *after = statistics();
        const int commandBuffers = kEmptyCommandBuffers + kBlitCommandBuffers;
        printf("delta: buffers=%ld bufferFailures=%ld submitted=%ld completed=%ld errors=%ld\n",
               delta(before, after, @"buffers"), delta(before, after, @"bufferFailures"), delta(before, after, @"submitted"),
               delta(before, after, @"completed"), delta(before, after, @"errors"));
        check(delta(before, after, @"buffers") == kBuffers, "buffers counted");
        check(delta(before, after, @"bufferFailures") == 1, "buffer failure counted");
        check(delta(before, after, @"submitted") == commandBuffers, "submitted counted");
        check(delta(before, after, @"completed") == commandBuffers, "completed counted");
        check(delta(before, after, @"errors") == 0, "no errors");
        check([after[@"liveBuffers"] longValue] == kBuffers, "liveBuffers");
        // 종료 요약과 비교할 값. 프로세스 전체 합계다.
        printf("pid=%d expect exit summary: devices=%ld buffers=%ld bufferFailures=%ld submitted=%ld completed=%ld errors=%ld\n",
               getpid(), [after[@"devices"] longValue], [after[@"buffers"] longValue], [after[@"bufferFailures"] longValue],
               [after[@"submitted"] longValue], [after[@"completed"] longValue], [after[@"errors"] longValue]);
        printf("checks=%d failures=%d\n", gChecks, gFailures);
        return gFailures == 0 ? 0 : 1;
    }
}
