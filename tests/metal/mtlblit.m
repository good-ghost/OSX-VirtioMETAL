// mtlblit: blit 인코더의 버퍼 복사·채우기 결과를 CPU 기준과 비교한다 (WI-11.006, REQ-097).
// 사용: VVMETAL_ENABLE=1 mtlblit [무작위 명령 수]   (기본 200)
// 종료 코드: 0 = 모든 검사 통과, 1 = 실패 있음, 2 = 장치 없음·사용법 오류.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static const char *const kDeviceName = "Virtio GPU";
static const char *const kBundleExecutable = "/Library/GPUBundles/VirtioMetal.bundle/Contents/MacOS/VirtioMetal";
enum { kLength = 64 * 1024 };  // 배열 크기로도 쓰므로 enum으로 둔다
static const uint8_t kSentinel = 0x5A;
static const long kDefaultRandomOps = 200;
static const long kMaxRandomOps = 100000;
// 무작위 시험을 재현할 수 있게 고정한 씨앗.
static const unsigned kRandomSeed = 20261204;

static int gChecks, gFailures;

static void check(BOOL condition, const char *what)
{
    gChecks++;
    if (!condition) {
        gFailures++;
        printf("FAIL %s\n", what);
    }
}

static id<MTLDevice> findDevice(void)
{
    for (id<MTLDevice> device in MTLCopyAllDevices()) {
        if (strcmp(device.name.UTF8String, kDeviceName) == 0) {
            return device;
        }
    }
    return nil;
}

static long bundleCount(const char *symbol)
{
    void *handle = dlopen(kBundleExecutable, RTLD_NOLOAD | RTLD_LAZY);
    long (*count)(void) = handle != NULL ? (long (*)(void))dlsym(handle, symbol) : NULL;
    return count != NULL ? count() : -1;
}

static id<MTLBuffer> sharedBuffer(id<MTLDevice> device, uint8_t fill)
{
    id<MTLBuffer> buffer = [device newBufferWithLength:kLength options:MTLResourceStorageModeShared];
    memset(buffer.contents, fill, kLength);
    return buffer;
}

static void fillRandom(uint8_t *bytes, NSUInteger length)
{
    for (NSUInteger i = 0; i < length; i++) {
        bytes[i] = (uint8_t)rand();
    }
}

static void commitAndWait(id<MTLCommandBuffer> commandBuffer, const char *what)
{
    [commandBuffer commit];
    [commandBuffer waitUntilCompleted];
    char label[160];
    snprintf(label, sizeof label, "%s: command buffer completed", what);
    check(commandBuffer.status == MTLCommandBufferStatusCompleted, label);
}

static void testCopy(id<MTLDevice> device, id<MTLCommandQueue> queue)
{
    @autoreleasepool {
        id<MTLBuffer> a = sharedBuffer(device, 0);
        id<MTLBuffer> b = sharedBuffer(device, kSentinel);
        id<MTLBuffer> c = sharedBuffer(device, kSentinel);
        fillRandom(a.contents, kLength);
        uint8_t expectB[kLength], expectC[kLength];
        memset(expectB, kSentinel, kLength);
        memset(expectC, kSentinel, kLength);
        // 정렬되지 않은 오프셋·크기, 그리고 앞 복사 결과를 다음 복사가 읽는 순서 의존.
        memcpy(expectB + 5, (uint8_t *)a.contents + 3, 1001);
        memcpy(expectC + 7, expectB + 4, 999);
        id<MTLCommandBuffer> commandBuffer = [queue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [commandBuffer blitCommandEncoder];
        check(blit != nil, "copy: blitCommandEncoder");
        [blit copyFromBuffer:a sourceOffset:3 toBuffer:b destinationOffset:5 size:1001];
        [blit copyFromBuffer:b sourceOffset:4 toBuffer:c destinationOffset:7 size:999];
        [blit endEncoding];
        commitAndWait(commandBuffer, "copy");
        check(memcmp(b.contents, expectB, kLength) == 0, "copy: unaligned A->B matches CPU");
        check(memcmp(c.contents, expectC, kLength) == 0, "copy: dependent B->C matches CPU");
    }
}

static void testPrivateRoundTrip(id<MTLDevice> device, id<MTLCommandQueue> queue)
{
    @autoreleasepool {
        id<MTLBuffer> source = sharedBuffer(device, 0);
        fillRandom(source.contents, kLength);
        id<MTLBuffer> gpuOnly = [device newBufferWithLength:kLength options:MTLResourceStorageModePrivate];
        id<MTLBuffer> back = sharedBuffer(device, kSentinel);
        id<MTLCommandBuffer> commandBuffer = [queue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [commandBuffer blitCommandEncoder];
        [blit copyFromBuffer:source sourceOffset:0 toBuffer:gpuOnly destinationOffset:0 size:kLength];
        [blit copyFromBuffer:gpuOnly sourceOffset:0 toBuffer:back destinationOffset:0 size:kLength];
        [blit endEncoding];
        commitAndWait(commandBuffer, "private");
        check(memcmp(back.contents, source.contents, kLength) == 0, "private: shared->private->shared round trip");
    }
}

static void testFill(id<MTLDevice> device, id<MTLCommandQueue> queue)
{
    const struct {
        NSUInteger location, length;
        uint8_t value;
    } cases[] = {
        {0, 4096, 0x00}, {1, 10, 0xAB}, {3, 1, 0xFF}, {5, 2, 0x11}, {4, 4, 0x80},
        {6, 9999, 0x7E}, {0, kLength, 0xC3}, {kLength - 3, 3, 0x01}, {100, 0, 0x99},
    };
    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        @autoreleasepool {
            id<MTLBuffer> buffer = sharedBuffer(device, kSentinel);
            uint8_t expect[kLength];
            memset(expect, kSentinel, kLength);
            memset(expect + cases[i].location, cases[i].value, cases[i].length);
            id<MTLCommandBuffer> commandBuffer = [queue commandBuffer];
            id<MTLBlitCommandEncoder> blit = [commandBuffer blitCommandEncoder];
            [blit fillBuffer:buffer range:NSMakeRange(cases[i].location, cases[i].length) value:cases[i].value];
            [blit endEncoding];
            char what[128];
            snprintf(what, sizeof what, "fill %lu+%lu=0x%02x", (unsigned long)cases[i].location,
                     (unsigned long)cases[i].length, cases[i].value);
            commitAndWait(commandBuffer, what);
            check(memcmp(buffer.contents, expect, kLength) == 0, what);
        }
    }
}

// 두 명령 버퍼: 첫째가 채우고 둘째가 복사한다. 둘째가 첫째의 결과를 봐야 한다.
static void testCrossCommandBuffer(id<MTLDevice> device, id<MTLCommandQueue> queue)
{
    @autoreleasepool {
        id<MTLBuffer> x = [device newBufferWithLength:kLength options:MTLResourceStorageModePrivate];
        id<MTLBuffer> y = sharedBuffer(device, kSentinel);
        id<MTLCommandBuffer> first = [queue commandBuffer];
        id<MTLBlitCommandEncoder> fill = [first blitCommandEncoder];
        [fill fillBuffer:x range:NSMakeRange(0, kLength) value:0x3C];
        [fill endEncoding];
        id<MTLCommandBuffer> second = [queue commandBuffer];
        id<MTLBlitCommandEncoder> copy = [second blitCommandEncoder];
        [copy copyFromBuffer:x sourceOffset:0 toBuffer:y destinationOffset:0 size:kLength];
        [copy endEncoding];
        [first commit];
        [second commit];
        [second waitUntilCompleted];
        uint8_t expect[kLength];
        memset(expect, 0x3C, kLength);
        check(first.status == MTLCommandBufferStatusCompleted && second.status == MTLCommandBufferStatusCompleted,
              "cross: both completed");
        check(memcmp(y.contents, expect, kLength) == 0, "cross: second command buffer sees first's writes");
    }
}

// 범위를 벗어난 명령은 기록하지 않는다. 대상이 그대로여야 하고, 명령 버퍼는 정상 완료한다.
static void testOutOfRange(id<MTLDevice> device, id<MTLCommandQueue> queue)
{
    @autoreleasepool {
        id<MTLBuffer> a = sharedBuffer(device, 0x11);
        id<MTLBuffer> b = sharedBuffer(device, kSentinel);
        id<MTLCommandBuffer> commandBuffer = [queue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [commandBuffer blitCommandEncoder];
        [blit copyFromBuffer:a sourceOffset:kLength - 10 toBuffer:b destinationOffset:0 size:11];
        [blit copyFromBuffer:a sourceOffset:0 toBuffer:b destinationOffset:NSUIntegerMax - 4 size:8];
        [blit fillBuffer:b range:NSMakeRange(kLength, 1) value:0];
        [blit fillBuffer:b range:NSMakeRange(1, NSUIntegerMax) value:0];
        [blit endEncoding];
        commitAndWait(commandBuffer, "out of range");
        uint8_t expect[kLength];
        memset(expect, kSentinel, kLength);
        check(memcmp(b.contents, expect, kLength) == 0, "out of range: destination untouched");
    }
}

// 무작위 복사·채우기를 한 명령 버퍼에 담고 CPU에서 같은 순서로 따라 한 결과와 비교한다.
static void testRandom(id<MTLDevice> device, id<MTLCommandQueue> queue, long ops)
{
    @autoreleasepool {
        srand(kRandomSeed);
        id<MTLBuffer> buffers[2] = {sharedBuffer(device, 0), sharedBuffer(device, 0)};
        uint8_t *mirror[2] = {malloc(kLength), malloc(kLength)};
        for (int i = 0; i < 2; i++) {
            fillRandom(buffers[i].contents, kLength);
            memcpy(mirror[i], buffers[i].contents, kLength);
        }
        id<MTLCommandBuffer> commandBuffer = [queue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [commandBuffer blitCommandEncoder];
        for (long op = 0; op < ops; op++) {
            const NSUInteger length = (NSUInteger)(rand() % 3000);
            const NSUInteger maxStart = kLength - length;
            if (rand() % 2 == 0) {
                const int s = rand() % 2, d = 1 - s;  // 다른 버퍼 사이만(같은 버퍼 겹침은 정의되지 않음)
                const NSUInteger from = (NSUInteger)rand() % (maxStart + 1), to = (NSUInteger)rand() % (maxStart + 1);
                [blit copyFromBuffer:buffers[s] sourceOffset:from toBuffer:buffers[d] destinationOffset:to size:length];
                memcpy(mirror[d] + to, mirror[s] + from, length);
            } else {
                const int t = rand() % 2;
                const NSUInteger at = (NSUInteger)rand() % (maxStart + 1);
                const uint8_t value = (uint8_t)rand();
                [blit fillBuffer:buffers[t] range:NSMakeRange(at, length) value:value];
                memset(mirror[t] + at, value, length);
            }
        }
        [blit endEncoding];
        const NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
        commitAndWait(commandBuffer, "random");
        printf("random: %ld ops, GPU %.3f s\n", ops, NSProcessInfo.processInfo.systemUptime - start);
        check(memcmp(buffers[0].contents, mirror[0], kLength) == 0 && memcmp(buffers[1].contents, mirror[1], kLength) == 0,
              "random: both buffers match CPU mirror");
        free(mirror[0]);
        free(mirror[1]);
    }
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        const long ops = argc > 1 ? strtol(argv[1], NULL, 10) : kDefaultRandomOps;
        if (argc > 2 || ops < 0 || ops > kMaxRandomOps) {
            fprintf(stderr, "사용: VVMETAL_ENABLE=1 mtlblit [무작위 명령 수 0~%ld]\n", kMaxRandomOps);
            return 2;
        }
        id<MTLDevice> device = findDevice();
        if (device == nil) {
            fprintf(stderr, "%s 장치가 없습니다(VVMETAL_ENABLE=1, 번들 설치 확인)\n", kDeviceName);
            return 2;
        }
        id<MTLCommandQueue> queue = [device newCommandQueue];
        testCopy(device, queue);
        testPrivateRoundTrip(device, queue);
        testFill(device, queue);
        testCrossCommandBuffer(device, queue);
        testOutOfRange(device, queue);
        testRandom(device, queue, ops);
        usleep(200000);  // 처리기 큐가 마지막 기록을 해제하게 한다
        const long recordings = bundleCount("VVMetalLiveRecordingCount");
        const long commandBuffers = bundleCount("VVMetalLiveCommandBufferCount");
        // 장치의 채우기 패턴 버퍼 하나는 장치가 사는 동안 남는다.
        const long buffers = bundleCount("VVMetalLiveBufferCount");
        printf("live after tests: recordings=%ld commandBuffers=%ld buffers=%ld (fill pattern 1)\n", recordings,
               commandBuffers, buffers);
        check(recordings == 0 && commandBuffers == 0 && buffers == 1, "no live recordings/command buffers, only the pattern buffer");
        printf("checks=%d failures=%d\n", gChecks, gFailures);
        return gFailures == 0 ? 0 : 1;
    }
}
