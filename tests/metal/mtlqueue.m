// mtlqueue: 우리 Metal 장치의 명령 큐·명령 버퍼를 공개 Metal API로 시험한다 (WI-11.005, REQ-096).
// 사용: VVMETAL_ENABLE=1 mtlqueue [basic|lost|watch <초>]
//   basic  생명주기·처리기 순서·enqueue 순서·1000개 연속·최대 수 제한·남은 버퍼 수 (기본)
//   lost   장치 손실 알림. debug 번들과 VVMETAL_TEST_DEVICE_LOST_AFTER=<n>이 필요하다(n개 완료 뒤 손실을 흉내 냄)
//   watch  <초> 동안 명령 버퍼를 계속 제출하며 첫 오류를 보고한다. 그동안 다른 터미널에서 장치 reset을 일으켜 실제 손실을 본다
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
static const int kBurstCount = 1000;
static const int kLostCount = 10;
static const useconds_t kBlockCheckMicroseconds = 300000;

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

static long liveCommandBuffers(void)
{
    void *handle = dlopen(kBundleExecutable, RTLD_NOLOAD | RTLD_LAZY);
    long (*count)(void) = handle != NULL ? (long (*)(void))dlsym(handle, "VVMetalLiveCommandBufferCount") : NULL;
    return count != NULL ? count() : -1;
}

static void testLifecycle(id<MTLCommandQueue> queue)
{
    @autoreleasepool {
        id<MTLCommandBuffer> buffer = [queue commandBuffer];
        check(buffer != nil, "commandBuffer created");
        check(buffer.status == MTLCommandBufferStatusNotEnqueued, "initial status NotEnqueued");
        check(buffer.commandQueue == queue && buffer.device == queue.device, "commandQueue/device");
        buffer.label = @"lifecycle";
        NSMutableArray<NSString *> *events = [NSMutableArray array];
        NSLock *lock = [[NSLock alloc] init];
        [buffer addScheduledHandler:^(id<MTLCommandBuffer> b) {
            (void)b;
            [lock lock];
            [events addObject:@"scheduled"];
            [lock unlock];
        }];
        [buffer addCompletedHandler:^(id<MTLCommandBuffer> b) {
            [lock lock];
            [events addObject:[NSString stringWithFormat:@"completed:%lu", (unsigned long)b.status]];
            [lock unlock];
        }];
        [buffer commit];
        check(buffer.status >= MTLCommandBufferStatusCommitted, "status >= Committed after commit");
        [buffer waitUntilCompleted];
        check(buffer.status == MTLCommandBufferStatusCompleted && buffer.error == nil, "Completed without error");
        [lock lock];
        NSString *joined = [events componentsJoinedByString:@","];
        [lock unlock];
        printf("lifecycle events: %s gpu=%.6f..%.6f\n", joined.UTF8String, buffer.GPUStartTime, buffer.GPUEndTime);
        check([joined isEqualToString:@"scheduled,completed:4"], "handlers once, scheduled then completed, status visible");
        check(buffer.GPUStartTime > 0 && buffer.GPUEndTime >= buffer.GPUStartTime, "GPU start/end times");
        check([buffer.label isEqualToString:@"lifecycle"], "label");
    }
}

// enqueue 순서가 제출 순서다. B를 먼저 커밋해도 A가 먼저 끝나야 한다.
static void testEnqueueOrder(id<MTLCommandQueue> queue)
{
    @autoreleasepool {
        id<MTLCommandBuffer> a = [queue commandBuffer];
        id<MTLCommandBuffer> b = [queue commandBuffer];
        [a enqueue];
        [b enqueue];
        check(a.status == MTLCommandBufferStatusEnqueued, "enqueue status");
        NSMutableArray<NSString *> *order = [NSMutableArray array];
        NSLock *lock = [[NSLock alloc] init];
        [a addCompletedHandler:^(id<MTLCommandBuffer> x) {
            (void)x;
            [lock lock];
            [order addObject:@"A"];
            [lock unlock];
        }];
        [b addCompletedHandler:^(id<MTLCommandBuffer> x) {
            (void)x;
            [lock lock];
            [order addObject:@"B"];
            [lock unlock];
        }];
        [b commit];
        usleep(50000);
        check(b.status == MTLCommandBufferStatusCommitted, "B waits for A (still Committed)");
        [a commit];
        [b waitUntilCompleted];
        [a waitUntilCompleted];
        [lock lock];
        NSString *joined = [order componentsJoinedByString:@""];
        [lock unlock];
        printf("enqueue order: %s\n", joined.UTF8String);
        check([joined isEqualToString:@"AB"], "completion follows enqueue order");
    }
}

static void testBurst(id<MTLCommandQueue> queue)
{
    @autoreleasepool {
        __block int completed = 0;
        __block int outOfOrder = 0;
        __block int last = -1;
        NSLock *lock = [[NSLock alloc] init];
        id<MTLCommandBuffer> lastBuffer = nil;
        const NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
        for (int i = 0; i < kBurstCount; i++) {
            id<MTLCommandBuffer> buffer = [queue commandBuffer];
            [buffer addCompletedHandler:^(id<MTLCommandBuffer> b) {
                (void)b;
                [lock lock];
                completed++;
                outOfOrder += i != last + 1;
                last = i;
                [lock unlock];
            }];
            [buffer commit];
            lastBuffer = buffer;
        }
        [lastBuffer waitUntilCompleted];
        const NSTimeInterval seconds = NSProcessInfo.processInfo.systemUptime - start;
        [lock lock];
        printf("burst: %d committed, %d completed, outOfOrder=%d, %.3f s (%.1f us each)\n", kBurstCount, completed,
               outOfOrder, seconds, seconds * 1e6 / kBurstCount);
        check(completed == kBurstCount && outOfOrder == 0, "burst: all completed in order");
        [lock unlock];
    }
}

// 최대 수가 2인 큐에서 끝나지 않은 버퍼가 2개면 세 번째 생성은 하나가 끝날 때까지 기다린다.
static void testMaxCount(id<MTLDevice> device)
{
    @autoreleasepool {
        id<MTLCommandQueue> queue = [device newCommandQueueWithMaxCommandBufferCount:2];
        id<MTLCommandBuffer> first = [queue commandBuffer];
        id<MTLCommandBuffer> second = [queue commandBuffer];
        __block id<MTLCommandBuffer> third = nil;
        dispatch_semaphore_t got = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
            third = [queue commandBuffer];
            dispatch_semaphore_signal(got);
        });
        usleep(kBlockCheckMicroseconds);
        check(third == nil, "max count: third commandBuffer blocks");
        [first commit];
        const long waited = dispatch_semaphore_wait(got, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
        check(waited == 0 && third != nil, "max count: third created after first completes");
        [second commit];
        [third commit];
        [third waitUntilCompleted];
    }
}

static int runBasic(id<MTLDevice> device)
{
    id<MTLCommandQueue> queue = [device newCommandQueue];
    check(queue != nil && queue.device == device, "newCommandQueue");
    printf("queue class=%s\n", NSStringFromClass([(id)queue class]).UTF8String);
    testLifecycle(queue);
    testEnqueueOrder(queue);
    testBurst(queue);
    testMaxCount(device);
    usleep(100000);  // 처리기 큐가 마지막 해제를 마치게 한다
    const long live = liveCommandBuffers();
    printf("live command buffers after tests: %ld\n", live);
    check(live == 0, "no live command buffers left");
    return 0;
}

// VVMETAL_TEST_DEVICE_LOST_AFTER=n: n개가 완료된 뒤 장치 손실을 흉내 낸다. 이후 버퍼는 오류, 새 커밋도 바로 오류여야 한다.
static int runLost(id<MTLDevice> device)
{
    const char *after = getenv("VVMETAL_TEST_DEVICE_LOST_AFTER");
    if (after == NULL) {
        fprintf(stderr, "lost 모드는 debug 번들과 VVMETAL_TEST_DEVICE_LOST_AFTER가 필요합니다\n");
        return 2;
    }
    const long lostAfter = strtol(after, NULL, 10);
    id<MTLCommandQueue> queue = [device newCommandQueue];
    NSMutableArray<id<MTLCommandBuffer>> *buffers = [NSMutableArray array];
    for (int i = 0; i < kLostCount; i++) {
        id<MTLCommandBuffer> buffer = [queue commandBuffer];
        [buffer commit];
        [buffer waitUntilCompleted];  // 하나씩 끝내 손실 시점을 분명히 한다
        [buffers addObject:buffer];
    }
    int completed = 0, errors = 0;
    for (int i = 0; i < kLostCount; i++) {
        id<MTLCommandBuffer> b = buffers[i];
        printf("buffer %d: status=%lu error=%s code=%ld\n", i, (unsigned long)b.status,
               b.error != nil ? b.error.domain.UTF8String : "-", (long)b.error.code);
        completed += b.status == MTLCommandBufferStatusCompleted;
        errors += b.status == MTLCommandBufferStatusError && [b.error.domain isEqualToString:MTLCommandBufferErrorDomain] &&
                  b.error.code == MTLCommandBufferErrorDeviceRemoved;
    }
    check(completed == lostAfter && errors == kLostCount - lostAfter, "lost: completed before, DeviceRemoved after");
    id<MTLCommandBuffer> late = [queue commandBuffer];
    [late commit];
    [late waitUntilCompleted];
    check(late.status == MTLCommandBufferStatusError && late.error.code == MTLCommandBufferErrorDeviceRemoved,
          "lost: later commit fails immediately");
    return 0;
}

// 실제 장치 손실(장치 reset)을 보기 위해 계속 제출한다.
static int runWatch(id<MTLDevice> device, double seconds)
{
    id<MTLCommandQueue> queue = [device newCommandQueue];
    const NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
    long submitted = 0;
    while (NSProcessInfo.processInfo.systemUptime - start < seconds) {
        @autoreleasepool {
            id<MTLCommandBuffer> buffer = [queue commandBuffer];
            [buffer commit];
            [buffer waitUntilCompleted];
            submitted++;
            if (buffer.status == MTLCommandBufferStatusError) {
                printf("watch: error after %ld buffers at %.1f s: domain=%s code=%ld %s\n", submitted,
                       NSProcessInfo.processInfo.systemUptime - start, buffer.error.domain.UTF8String,
                       (long)buffer.error.code, buffer.error.localizedDescription.UTF8String);
                check(buffer.error.code == MTLCommandBufferErrorDeviceRemoved, "watch: device loss reported as DeviceRemoved");
                return 0;
            }
        }
        usleep(10000);
    }
    printf("watch: no error in %.0f s (%ld buffers)\n", seconds, submitted);
    check(NO, "watch: device loss observed");
    return 0;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        const char *mode = argc > 1 ? argv[1] : "basic";
        id<MTLDevice> device = findDevice();
        if (device == nil) {
            fprintf(stderr, "%s 장치가 없습니다(VVMETAL_ENABLE=1, 번들 설치 확인)\n", kDeviceName);
            return 2;
        }
        int status;
        if (strcmp(mode, "basic") == 0) {
            status = runBasic(device);
        } else if (strcmp(mode, "lost") == 0) {
            status = runLost(device);
        } else if (strcmp(mode, "watch") == 0 && argc > 2) {
            status = runWatch(device, strtod(argv[2], NULL));
        } else {
            fprintf(stderr, "사용: VVMETAL_ENABLE=1 mtlqueue [basic|lost|watch <초>]\n");
            return 2;
        }
        if (status != 0) {
            return status;
        }
        printf("checks=%d failures=%d\n", gChecks, gFailures);
        return gFailures == 0 ? 0 : 1;
    }
}
