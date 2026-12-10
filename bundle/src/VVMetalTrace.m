// 렌더 상태 기록 (WI-21.001). debug 번들에만 있다.
#import "VVMetalTrace.h"

#ifdef VV_DEBUG

#include <os/lock.h>
#include <os/log.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

static const char *const kTraceSubsystem = "local.virtiovga.VirtioMetal";
static const char *const kTraceCategory = "trace";
static const char *const kMarkPath = "/private/tmp/vvmetal-mark";
// 표시 파일을 다시 읽는 간격과, 표시가 없을 때 구간을 끊어 남기는 간격
static const uint64_t kMarkCheckNanoseconds = 500ull * 1000 * 1000;
static const uint64_t kFlushNanoseconds = 10ull * 1000 * 1000 * 1000;
static const NSUInteger kMaxEvents = 1024;
// 한 구간 요약에 남길 파이프라인 수(많이 쓴 순)
static const NSUInteger kMaxPipelinesPerFlush = 80;

static os_unfair_lock gTraceLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, NSNumber *> *gCounts;  // 지금 구간: 파이프라인 요지 → 그리기 수
static NSMutableSet<NSString *> *gEventsSeen;
static NSString *gSegment = @"-";
// 시각 기록(WI-23.001): 지금 초의 키별 수와 그 초
static os_unfair_lock gTickLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, NSNumber *> *gTickCounts;
static uint64_t gTickSecond;
// 한 tick 줄에 남길 키 수(많이 쓴 순)
static const NSUInteger kMaxKeysPerTick = 24;
static uint64_t gSegmentStarted;
static uint64_t gLastMarkCheck;

static os_log_t traceLog(void)
{
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        log = os_log_create(kTraceSubsystem, kTraceCategory);
    });
    return log;
}

static uint64_t now(void)
{
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

static NSString *readMark(void)
{
    FILE *file = fopen(kMarkPath, "r");
    if (file == NULL) {
        return @"-";
    }
    char line[64] = "";
    const BOOL read = fgets(line, sizeof line, file) != NULL;
    fclose(file);
    if (!read) {
        return @"-";
    }
    line[strcspn(line, "\r\n")] = '\0';
    return line[0] != '\0' ? @(line) : @"-";
}

// gTraceLock 안에서 부른다. 지금 구간의 그리기 수를 많이 쓴 순으로 남기고 비운다.
static void flushLocked(uint64_t at)
{
    if (gCounts.count > 0) {
        NSArray<NSString *> *keys = [gCounts keysSortedByValueUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
            return [b compare:a];
        }];
        uint64_t total = 0;
        for (NSNumber *count in gCounts.allValues) {
            total += count.unsignedLongLongValue;
        }
        os_log(traceLog(), "segment %{public}@ %.1f s draws=%llu pipelines=%lu", gSegment, (at - gSegmentStarted) / 1e9,
               (unsigned long long)total, (unsigned long)gCounts.count);
        for (NSUInteger i = 0; i < keys.count && i < kMaxPipelinesPerFlush; i++) {
            os_log(traceLog(), "segment %{public}@ uses %llu %{public}@", gSegment, gCounts[keys[i]].unsignedLongLongValue, keys[i]);
        }
        [gCounts removeAllObjects];
    }
    gSegmentStarted = at;
}

// gTraceLock 안에서 부른다. 표시가 바뀌었거나 표시 없이 오래되면 구간을 끊는다.
static void updateSegmentLocked(uint64_t at)
{
    if (gCounts == nil) {
        gCounts = [NSMutableDictionary dictionary];
        gEventsSeen = [NSMutableSet set];
        gSegmentStarted = at;
    }
    if (at - gLastMarkCheck < kMarkCheckNanoseconds) {
        return;
    }
    gLastMarkCheck = at;
    NSString *mark = readMark();
    if (![mark isEqualToString:gSegment]) {
        flushLocked(at);
        os_log(traceLog(), "segment %{public}@ begins (was %{public}@)", mark, gSegment);
        gSegment = mark;
        [gEventsSeen removeAllObjects];  // 구간마다 처음 보는 사건을 다시 남긴다(WI-22.001)
    } else if (at - gSegmentStarted >= kFlushNanoseconds) {
        flushLocked(at);
    }
}

void VVMetalTraceDraw(NSString *pipeline)
{
    const uint64_t at = now();
    os_unfair_lock_lock(&gTraceLock);
    updateSegmentLocked(at);
    gCounts[pipeline] = @(gCounts[pipeline].unsignedLongLongValue + 1);
    os_unfair_lock_unlock(&gTraceLock);
}

// gTickLock 안에서 부른다. 지난 초의 수를 한 줄로 남기고 비운다.
static void flushTickLocked(void)
{
    if (gTickCounts.count == 0) {
        return;
    }
    NSArray<NSString *> *keys = [gTickCounts keysSortedByValueUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
        return [b compare:a];
    }];
    NSMutableString *line = [NSMutableString string];
    for (NSUInteger i = 0; i < keys.count && i < kMaxKeysPerTick; i++) {
        [line appendFormat:@"%@%@=%@", i == 0 ? @"" : @" | ", keys[i], gTickCounts[keys[i]]];
    }
    os_log(traceLog(), "tick t=%llu %{public}@", (unsigned long long)gTickSecond, line);
    [gTickCounts removeAllObjects];
}

void VVMetalTraceTick(NSString *key)
{
    const uint64_t second = now() / (1000ull * 1000 * 1000);
    os_unfair_lock_lock(&gTickLock);
    if (gTickCounts == nil) {
        gTickCounts = [NSMutableDictionary dictionary];
        gTickSecond = second;
    }
    if (second != gTickSecond) {
        flushTickLocked();
        gTickSecond = second;
    }
    gTickCounts[key] = @(gTickCounts[key].unsignedLongLongValue + 1);
    os_unfair_lock_unlock(&gTickLock);
}

void VVMetalTraceTimeline(NSString *event)
{
    os_log(traceLog(), "timeline t=%llu %{public}@", (unsigned long long)(now() / (1000ull * 1000 * 1000)), event);
}

void VVMetalTraceEvent(NSString *event)
{
    const uint64_t at = now();
    os_unfair_lock_lock(&gTraceLock);
    updateSegmentLocked(at);
    const BOOL fresh = gEventsSeen.count < kMaxEvents && ![gEventsSeen containsObject:event];
    if (fresh) {
        [gEventsSeen addObject:event];
    }
    NSString *segment = gSegment;
    os_unfair_lock_unlock(&gTraceLock);
    if (fresh) {
        os_log(traceLog(), "segment %{public}@ event %{public}@", segment, event);
    }
}

// 변환에 성공해도 비트코드를 남길 함수 이름 조각(WI-21.002·WI-26.001). 환경 변수가 먼저이고, 없으면 재부팅 뒤에도
// 남는 문 파일 /private/var/tmp/vvmetal-dump-functions의 첫 줄. 둘 다 없거나 비어 있으면 nil.
NSString *_Nullable VVMetalTraceRequestedNames(void)
{
    static NSString *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *value = getenv("VVMETAL_DUMP_FUNCTIONS");
        if (value != NULL && value[0] != '\0') {
            names = @(value);
            return;
        }
        NSString *file = [NSString stringWithContentsOfFile:@"/private/var/tmp/vvmetal-dump-functions" encoding:NSUTF8StringEncoding
                                                      error:NULL];
        NSString *line = [[file componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] firstObject];
        line = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        names = line.length > 0 ? line : nil;
    });
    return names;
}

static const char *const kDumpGatePath = "/private/var/tmp/vvmetal-dump-frames";
static const char *const kDumpDirectory = "/private/var/tmp/vvmetal-frames";
// 부트 로고부터 로그인 창까지(MA 기록상 약 12초)를 덮을 만큼만 남긴다
static const uint64_t kDumpWindowNanoseconds = 40ull * 1000 * 1000 * 1000;
static const NSUInteger kDumpMaxFiles = 400;
static const size_t kDumpMinWidth = 640;
static const size_t kDumpScale = 4;
static const uint32_t kPixelFormatBGRA = 0x42475241;  // 'BGRA'

void VVMetalTraceDumpSurface(uint32_t surfaceID, const void *bytes, size_t width, size_t height, size_t rowBytes, uint32_t pixelFormat)
{
    static dispatch_once_t once;
    static BOOL enabled;
    static uint64_t started;
    static NSUInteger written;
    static os_unfair_lock dumpLock = OS_UNFAIR_LOCK_INIT;
    dispatch_once(&once, ^{
        enabled = access(kDumpGatePath, F_OK) == 0;
        if (enabled) {
            mkdir(kDumpDirectory, 0755);
        }
    });
    if (!enabled || width < kDumpMinWidth || pixelFormat != kPixelFormatBGRA || rowBytes < width * 4) {
        return;
    }
    const uint64_t at = now();
    os_unfair_lock_lock(&dumpLock);
    if (started == 0) {
        started = at;
    }
    const BOOL take = at - started <= kDumpWindowNanoseconds && written < kDumpMaxFiles;
    const NSUInteger index = take ? written++ : 0;
    os_unfair_lock_unlock(&dumpLock);
    if (!take) {
        return;
    }
    const size_t outWidth = width / kDumpScale, outHeight = height / kDumpScale;
    NSMutableData *ppm = [NSMutableData data];
    NSString *header = [NSString stringWithFormat:@"P6\n%zu %zu\n255\n", outWidth, outHeight];
    [ppm appendData:[header dataUsingEncoding:NSASCIIStringEncoding]];
    NSMutableData *rgb = [NSMutableData dataWithLength:outWidth * outHeight * 3];
    uint8_t *out = rgb.mutableBytes;
    for (size_t y = 0; y < outHeight; y++) {
        const uint8_t *row = (const uint8_t *)bytes + y * kDumpScale * rowBytes;
        for (size_t x = 0; x < outWidth; x++) {
            const uint8_t *px = row + x * kDumpScale * 4;  // BGRA
            uint8_t *o = out + (y * outWidth + x) * 3;
            o[0] = px[2];
            o[1] = px[1];
            o[2] = px[0];
        }
    }
    [ppm appendData:rgb];
    NSString *path = [NSString stringWithFormat:@"%s/%04lu-sid%u-%zux%zu-%llums.ppm", kDumpDirectory, (unsigned long)index, surfaceID,
                                                width, height, (unsigned long long)((at - started) / (1000ull * 1000))];
    NSError *error = nil;
    if (![ppm writeToFile:path options:0 error:&error]) {
        os_log_error(traceLog(), "frame dump %{public}@ failed: %{public}@", path, error.localizedDescription);
        return;
    }
    os_log(traceLog(), "timeline t=%llu frame %{public}@", (unsigned long long)(at / (1000ull * 1000 * 1000)), path.lastPathComponent);
}

#endif
