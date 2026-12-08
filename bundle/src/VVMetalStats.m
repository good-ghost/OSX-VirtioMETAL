// 번들의 Metal 상태 카운터와 로그 요약 (WI-11.008, REQ-103).
#import "VVMetalStats.h"

#import "VVMetalBuffer.h"
#import "VVMetalCommandQueue.h"
#import "VVMetalRecording.h"

#include <os/log.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <time.h>

static const char *const kLogSubsystem = "local.virtiovga.VirtioMetal";
static const char *const kStatsCategory = "stats";
// 활동 중 요약 간격. 값이 바뀌지 않았으면 남기지 않는다.
static const int64_t kPeriodicSeconds = 10;

// 로그 줄과 VVMetalCopyStatistics의 키. VVMetalCounter 순서와 같아야 한다.
static const char *const kCounterNames[VVMetalCounterCount] = {
    "devices", "deviceFailures", "buffers", "bufferFailures", "pipelines", "pipelineFailures",
    "submitted", "completed", "errors",
};

static _Atomic uint64_t gCounters[VVMetalCounterCount];

static os_log_t statsLog(void)
{
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        log = os_log_create(kLogSubsystem, kStatsCategory);
    });
    return log;
}
static _Atomic uint64_t gChanges;  // 카운터가 바뀐 횟수. 주기 요약이 변화 여부를 본다
#ifdef VV_DEBUG
static const char *const kMeasureNames[VVMetalMeasureCount] = {"upload", "download", "gpu", "gap", "nocopy"};
// 끊김 판정 기준(60 Hz 한 프레임)
static const uint64_t kFrameNanoseconds = 16666667;
static _Atomic uint64_t gMeasureCount[VVMetalMeasureCount];
static _Atomic uint64_t gMeasureTotal[VVMetalMeasureCount];
static _Atomic uint64_t gMeasureMax[VVMetalMeasureCount];
static _Atomic uint64_t gMeasureOverFrame[VVMetalMeasureCount];
static _Atomic uint64_t gMeasureBytes[VVMetalMeasureCount];
static const char *const kSurfaceEventNames[VVMetalSurfaceEventCount] = {"staleSurfaceUploads", "skippedSurfaceUploads",
                                                                          "sharedSurfaceImages", "separateSurfaceImages"};
static _Atomic uint64_t gSurfaceEvents[VVMetalSurfaceEventCount];

uint64_t VVMetalMeasureNow(void)
{
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

void VVMetalMeasureAdd(VVMetalMeasure measure, uint64_t nanoseconds, uint64_t bytes)
{
    if (measure >= VVMetalMeasureCount) {
        return;
    }
    gMeasureCount[measure]++;
    gMeasureTotal[measure] += nanoseconds;
    gMeasureBytes[measure] += bytes;
    if (nanoseconds > kFrameNanoseconds) {
        gMeasureOverFrame[measure]++;
    }
    uint64_t seen = gMeasureMax[measure];
    while (nanoseconds > seen && !atomic_compare_exchange_weak(&gMeasureMax[measure], &seen, nanoseconds)) {
    }
    gChanges++;
}

void VVMetalCountSurfaceEvent(VVMetalSurfaceEvent event)
{
    if (event < VVMetalSurfaceEventCount) {
        gSurfaceEvents[event]++;
        gChanges++;
    }
}

// 항목마다 n(횟수) total·max(ms) over(16.7 ms 넘은 횟수) MiB. 형식은 WI-19.003 조사용이라 스크립트가 읽지 않는다.
static void logTiming(const char *reason)
{
    char line[512];
    size_t used = 0;
    for (NSUInteger i = 0; i < VVMetalMeasureCount && used < sizeof line; i++) {
        used += (size_t)snprintf(line + used, sizeof line - used, " %s=%llu/%.1f/%.1f/%llu/%.1f", kMeasureNames[i],
                                 (unsigned long long)gMeasureCount[i], gMeasureTotal[i] / 1e6, gMeasureMax[i] / 1e6,
                                 (unsigned long long)gMeasureOverFrame[i], gMeasureBytes[i] / 1048576.0);
    }
    for (NSUInteger i = 0; i < VVMetalSurfaceEventCount && used < sizeof line; i++) {
        used += (size_t)snprintf(line + used, sizeof line - used, " %s=%llu", kSurfaceEventNames[i],
                                 (unsigned long long)gSurfaceEvents[i]);
    }
    os_log(statsLog(), "timing reason=%{public}s%{public}s", reason, line);
}
#endif
static uint64_t gLoggedChanges;    // 마지막 요약 때의 gChanges (타이머 큐에서만 씀)
// 주기 요약 타이머. 프로세스가 끝날 때까지 두므로 전역으로 잡아 해제되지 않게 한다.
static dispatch_source_t gStatsTimer;

void VVMetalCount(VVMetalCounter counter)
{
    if (counter < VVMetalCounterCount) {
        gCounters[counter]++;
        gChanges++;
    }
}


void VVMetalStatsLog(const char *reason)
{
    uint64_t v[VVMetalCounterCount];
    for (NSUInteger i = 0; i < VVMetalCounterCount; i++) {
        v[i] = gCounters[i];
    }
    // 형식은 scripts/metal-stats.sh가 읽는다. 바꾸면 스크립트도 고친다.
    os_log(statsLog(),
           "stats reason=%{public}s devices=%llu deviceFailures=%llu buffers=%llu bufferFailures=%llu pipelines=%llu "
           "pipelineFailures=%llu submitted=%llu completed=%llu errors=%llu liveBuffers=%ld liveCommandBuffers=%ld "
           "liveRecordings=%ld",
           reason, v[0], v[1], v[2], v[3], v[4], v[5], v[6], v[7], v[8], VVMetalLiveBufferCount(),
           VVMetalLiveCommandBufferCount(), VVMetalLiveRecordingCount());
#ifdef VV_DEBUG
    logTiming(reason);
#endif
}

static void logAtExit(void)
{
    VVMetalStatsLog("exit");
}

void VVMetalStatsStart(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        atexit(logAtExit);
        dispatch_queue_t queue = dispatch_queue_create("VirtioMetal.stats", DISPATCH_QUEUE_SERIAL);
        dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, kPeriodicSeconds * NSEC_PER_SEC),
                                  (uint64_t)kPeriodicSeconds * NSEC_PER_SEC, NSEC_PER_SEC);
        dispatch_source_set_event_handler(timer, ^{
            const uint64_t changes = gChanges;
            if (changes != gLoggedChanges) {
                gLoggedChanges = changes;
                VVMetalStatsLog("periodic");
            }
        });
        dispatch_resume(timer);
        gStatsTimer = timer;
        VVMetalStatsLog("start");
    });
}

NSDictionary<NSString *, NSNumber *> *VVMetalCopyStatistics(void)
{
    NSMutableDictionary<NSString *, NSNumber *> *result = [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i < VVMetalCounterCount; i++) {
        result[@(kCounterNames[i])] = @(gCounters[i]);
    }
    result[@"liveBuffers"] = @(VVMetalLiveBufferCount());
    result[@"liveCommandBuffers"] = @(VVMetalLiveCommandBufferCount());
    result[@"liveRecordings"] = @(VVMetalLiveRecordingCount());
    return result;
}
