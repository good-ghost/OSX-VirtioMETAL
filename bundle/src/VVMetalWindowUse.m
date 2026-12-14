// 호스트 창 몫의 종류별 사용량 (WI-29.005, REQ-131).
#import "VVMetalWindowUse.h"

#import <IOKit/IOKitLib.h>
#import <os/lock.h>
#import <os/log.h>

#import "VVMetalStats.h"

static const uint64_t kMiB = 1024 * 1024;
// 앞 최고값보다 이만큼 늘 때마다 한 줄 남긴다.
static const uint64_t kPeakLogStep = 8 * kMiB;
// 크기별로 나눠 적는 가장 작은 덩어리.
static const uint64_t kDetailMinBytes = kMiB;
static const char *const kKindNames[VVMetalWindowKindCount] = {
    "shared", "managed", "nocopy", "stagingLeased", "stagingIdle", "upload", "poolIdle",
};

typedef struct {
    VVMetalWindowKind kind;
    uint64_t bytes;
    uint64_t since;  // 이 종류가 된 때(ns)
} Entry;

static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSNumber *, NSValue *> *gEntries;  // gLock
static uint64_t gTotal;                                        // gLock
static uint64_t gLoggedPeak;                                   // gLock

static os_log_t windowLog(void)
{
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        log = os_log_create("local.virtiovga.VirtioMetal", "window");
    });
    return log;
}

static NSNumber *keyOf(const void *key)
{
    return @((uintptr_t)key);
}

void VVMetalWindowUseAdd(const void *key, VVMetalWindowKind kind, uint64_t bytes)
{
    if (!VVMetalMeasuring()) {
        return;
    }
    const Entry entry = {kind, bytes, VVMetalMeasureNow()};
    os_unfair_lock_lock(&gLock);
    if (gEntries == nil) {
        gEntries = [NSMutableDictionary dictionary];
    }
    gEntries[keyOf(key)] = [NSValue valueWithBytes:&entry objCType:@encode(Entry)];
    gTotal += bytes;
    const BOOL peak = gTotal >= gLoggedPeak + kPeakLogStep;
    if (peak) {
        gLoggedPeak = gTotal;
    }
    os_unfair_lock_unlock(&gLock);
    if (peak) {
        VVMetalWindowUseLog("peak", 0);
    }
}

void VVMetalWindowUseSetKind(const void *key, VVMetalWindowKind kind)
{
    if (!VVMetalMeasuring()) {
        return;
    }
    os_unfair_lock_lock(&gLock);
    NSValue *value = gEntries[keyOf(key)];
    if (value != nil) {
        Entry entry;
        [value getValue:&entry size:sizeof entry];
        entry.kind = kind;
        entry.since = VVMetalMeasureNow();
        gEntries[keyOf(key)] = [NSValue valueWithBytes:&entry objCType:@encode(Entry)];
    }
    os_unfair_lock_unlock(&gLock);
}

void VVMetalWindowUseRemove(const void *key)
{
    if (!VVMetalMeasuring()) {
        return;
    }
    os_unfair_lock_lock(&gLock);
    NSValue *value = gEntries[keyOf(key)];
    if (value != nil) {
        Entry entry;
        [value getValue:&entry size:sizeof entry];
        gTotal -= entry.bytes;
        [gEntries removeObjectForKey:keyOf(key)];
    }
    os_unfair_lock_unlock(&gLock);
}

// 커널이 공개한 창 사용량(모든 컨텍스트). 커널이 주기적으로만 갱신하므로 조금 늦은 값일 수 있다.
static NSString *kernelWindowUse(void)
{
    const io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("VVMetalAccelerator"));
    if (service == IO_OBJECT_NULL) {
        return @"(no service)";
    }
    // 값은 부모 VirtioGpuDevice가 공개한다. 그 서비스는 등록하지 않아 이름으로 찾을 수 없다.
    id stats = CFBridgingRelease(IORegistryEntrySearchCFProperty(service, kIOServicePlane, CFSTR("VVRenderStats"), kCFAllocatorDefault,
                                                                 kIORegistryIterateRecursively | kIORegistryIterateParents));
    IOObjectRelease(service);
    if (![stats isKindOfClass:[NSString class]]) {
        return @"(none)";
    }
    const NSRange blobs = [stats rangeOfString:@"blobs="];
    return blobs.location != NSNotFound ? [stats substringFromIndex:blobs.location] : stats;
}

void VVMetalWindowUseLog(const char *reason, uint64_t wanted)
{
    if (!VVMetalMeasuring()) {
        return;
    }
    @autoreleasepool {
        const uint64_t now = VVMetalMeasureNow();
        uint64_t count[VVMetalWindowKindCount] = {0};
        uint64_t bytes[VVMetalWindowKindCount] = {0};
        uint64_t oldest[VVMetalWindowKindCount] = {0};
        NSCountedSet<NSString *> *large = [NSCountedSet set];
        os_unfair_lock_lock(&gLock);
        NSArray<NSValue *> *values = gEntries.allValues;
        const uint64_t total = gTotal;
        os_unfair_lock_unlock(&gLock);
        for (NSValue *value in values) {
            Entry entry;
            [value getValue:&entry size:sizeof entry];
            count[entry.kind]++;
            bytes[entry.kind] += entry.bytes;
            oldest[entry.kind] = MAX(oldest[entry.kind], now > entry.since ? now - entry.since : 0);
            if (entry.bytes >= kDetailMinBytes) {
                [large addObject:[NSString stringWithFormat:@"%s:%.2f", kKindNames[entry.kind], (double)entry.bytes / kMiB]];
            }
        }
        // 종류=개수/MiB/가장 오래된 것의 나이(초)
        NSMutableString *kinds = [NSMutableString string];
        for (NSUInteger i = 0; i < VVMetalWindowKindCount; i++) {
            [kinds appendFormat:@" %s=%llu/%.1f/%.1f", kKindNames[i], count[i], (double)bytes[i] / kMiB, oldest[i] / 1e9];
        }
        NSMutableArray<NSString *> *sizes = [NSMutableArray array];
        for (NSString *item in [large.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
            [sizes addObject:[NSString stringWithFormat:@"%@x%lu", item, (unsigned long)[large countForObject:item]]];
        }
        os_log(windowLog(), "window reason=%{public}s wanted=%.2f total=%.1f%{public}@ kernel: %{public}@", reason,
               (double)wanted / kMiB, (double)total / kMiB, kinds, kernelWindowUse());
        os_log(windowLog(), "window large reason=%{public}s %{public}@", reason, [sizes componentsJoinedByString:@" "]);
    }
}
