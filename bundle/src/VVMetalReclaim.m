// 쉬는 매핑 메모리 줄이기 (WI-29.006).
#import "VVMetalReclaim.h"

#import <os/lock.h>

#import "VVMetalBuffer.h"
#import "VVMetalPolicy.h"
#import "VVMetalStaging.h"
#import "VVMetalStats.h"

// 조용할 때 남기는 양. 임시 버퍼는 창을 그릴 때마다 다시 쓰이므로 2560×1600 BGRA8 화면(16 MiB) 두 장을 남기고, 크기가 맞아야
// 다시 쓰이는 버퍼 메모리 풀은 덜 남긴다. 큰 HiDPI 모드의 WindowServer가 조용할 때 허용 앱 몫이 128 MiB 아래로 내려가지 않게
// 정한 값이다(MA-132).
const NSUInteger VVMetalQuietKeepStagingBytes = 32 * 1024 * 1024;
const NSUInteger VVMetalQuietKeepPoolBytes = 16 * 1024 * 1024;
static const int64_t kCheckNanoseconds = NSEC_PER_SEC;
// 앞 확인 뒤 제출이 이 수 이하이고 걸려 있는 것이 없으면 조용하다고 본다. 가만히 있는 WindowServer는 초당 3~4번 제출했다.
static const uint64_t kQuietSubmissions = 5;

// 이만큼 이어서 조용해야 놓기 시작한다. 잠깐 쉴 때마다 놓으면 바로 이어진 화면 작업이 멈춤을 맞고 같은 크기를 다시 만든다.
static const NSUInteger kQuietChecks = 3;

// 커널의 창 몫에서 Mesa(Venus)에 남기는 양. 번들 밖에서 쓰는 양은 9~19 MiB로 관찰했다(8 MiB 공유 메모리 풀이 하나씩 늘어남).
static const uint64_t kMesaReserveBytes = 32ull * 1024 * 1024;
// WindowServer는 더 남겨 허용 앱 몫을 늘린다. 32에서 48로 늘려도 모드 전환 때 놓는 횟수는 늘지 않았다(80회에 63번 → 58번,
// MA-132).
static const uint64_t kWindowServerReserveBytes = 48ull * 1024 * 1024;

static _Atomic uint64_t gMappedBytes;
static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static BOOL gScheduled;  // gLock

// 쉬는 임시 버퍼를 놓는다. 그 메모리는 해제되며 버퍼 메모리 풀로 옮겨 가므로(WI-26.004) 풀에서도 놓아야 창이 빈다. 풀이 받지
// 않았으면 이미 놓였다.
static NSUInteger releaseStaging(NSUInteger minBytes)
{
    const NSUInteger staging = VVMetalStagingRelease(minBytes);
    if (staging == 0) {
        return 0;
    }
    const NSUInteger pooled = VVMetalBufferPoolRelease(staging);
    return pooled != 0 ? pooled : staging;
}

NSUInteger VVMetalReclaimIdle(NSUInteger wanted)
{
    // 같은 조건이면 버퍼 메모리 풀을 먼저 놓는다: 임시 버퍼는 화면을 그릴 때마다 다시 쓰인다.
    NSUInteger released = 0;
    while (released < wanted) {
        NSUInteger bytes = VVMetalBufferPoolRelease(wanted);
        bytes = bytes != 0 ? bytes : releaseStaging(wanted);
        bytes = bytes != 0 ? bytes : VVMetalBufferPoolRelease(0);
        bytes = bytes != 0 ? bytes : releaseStaging(0);
        if (bytes == 0) {
            break;
        }
        released += bytes;
    }
    return released;
}

void VVMetalMappedAdd(uint64_t bytes)
{
    gMappedBytes += bytes;
}

void VVMetalMappedRemove(uint64_t bytes)
{
    gMappedBytes -= bytes;
}

void VVMetalReclaimBeforeMapping(uint64_t bytes)
{
    const uint64_t quota = VVMetalWindowQuota();
    const uint64_t reserve = VVMetalAllowedAsWindowServer() ? kWindowServerReserveBytes : kMesaReserveBytes;
    const uint64_t budget = quota > reserve ? quota - reserve : 0;
    // 다른 스레드가 함께 만들면 조금 넘을 수 있다. 남긴 자리가 그 차이를 받는다.
    const uint64_t after = gMappedBytes + bytes;
    if (after > budget) {
        VVMetalReclaimIdle((NSUInteger)(after - budget));
    }
}

static void schedule(uint64_t seenSubmitted, NSUInteger quietChecks);

static void check(uint64_t seenSubmitted, NSUInteger quietChecks)
{
    const uint64_t submitted = VVMetalCounterValue(VVMetalCounterCommandBuffersSubmitted);
    const uint64_t completed = VVMetalCounterValue(VVMetalCounterCommandBuffersCompleted);
    const uint64_t failed = VVMetalCounterValue(VVMetalCounterCommandBufferErrors);
    const BOOL quiet = submitted <= completed + failed && submitted - seenSubmitted <= kQuietSubmissions;
    quietChecks = quiet ? quietChecks + 1 : 0;
    if (quietChecks >= kQuietChecks) {
        // 한 번에 하나만 놓아, 그 사이 들어온 화면 작업이 기다리는 시간을 멈춤 한 번으로 묶는다.
        @autoreleasepool {
            if (VVMetalBufferPoolReleaseOldest(VVMetalQuietKeepPoolBytes) == 0 &&
                VVMetalStagingReleaseOldest(VVMetalQuietKeepStagingBytes) == 0) {
                os_unfair_lock_lock(&gLock);
                gScheduled = NO;
                os_unfair_lock_unlock(&gLock);
                return;  // 낮은 선까지 줄었다. 다음에 풀에 넣을 때 다시 예약한다
            }
        }
    }
    schedule(submitted, quietChecks);
}

static void schedule(uint64_t seenSubmitted, NSUInteger quietChecks)
{
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("VirtioMetal.reclaim", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kCheckNanoseconds), queue, ^{
        check(seenSubmitted, quietChecks);
    });
}

void VVMetalReclaimWhenQuiet(void)
{
    os_unfair_lock_lock(&gLock);
    const BOOL start = !gScheduled;
    gScheduled = YES;
    os_unfair_lock_unlock(&gLock);
    if (start) {
        schedule(VVMetalCounterValue(VVMetalCounterCommandBuffersSubmitted), 0);
    }
}
