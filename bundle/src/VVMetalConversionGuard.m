// 셰이더 변환 감시 (WI-13.002, 시간 기준 WI-18.001).
#import "VVMetalConversionGuard.h"

#include <mach/mach.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#import "VVMetalPolicy.h"

// 변환 하나에 허용하는 시간과 메모리 증가. 기준 커널의 변환은 수 ms, 메모리는 수 MB다(MA-42). 멈춘 LLVM은 초당 약
// 2 GB씩 늘리므로(MA-45) 2 GB에서 끊으면 약 1초 안에 끝난다. 시간 상한은 메모리를 늘리지 않고 도는 경우를 위해 둔다.
// 시간은 변환 스레드가 쓴 CPU 시간(사용자 + 시스템)으로 잰다(WI-18.001). 벽시계로 재면 WindowServer가 파이프라인 수십 개를
// 한꺼번에 변환할 때 CPU 경쟁으로 늦어진 정상 변환(혼자 0.75초인 Xgc가 5초 넘게 걸림)도 끝냈다(MA-72). 멈춘 LLVM은 CPU를
// 계속 쓰므로 CPU 시간으로도 잡힌다. 스레드 정보를 읽지 못하면 벽시계로 판단한다.
static const uint64_t kTimeLimitNanoseconds = 5ull * NSEC_PER_SEC;
static const uint64_t kMemoryGrowthLimitBytes = 2ull << 30;
static const uint64_t kPollIntervalNanoseconds = 100ull * NSEC_PER_MSEC;

static uint64_t physicalFootprint(void)
{
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) {
        return 0;
    }
    return info.phys_footprint;
}

// 스레드가 지금까지 쓴 CPU 시간(ns). 읽지 못하면 UINT64_MAX.
static uint64_t threadCpuTime(thread_act_t thread)
{
    thread_basic_info_data_t info;
    mach_msg_type_number_t count = THREAD_BASIC_INFO_COUNT;
    if (thread_info(thread, THREAD_BASIC_INFO, (thread_info_t)&info, &count) != KERN_SUCCESS) {
        return UINT64_MAX;
    }
    const uint64_t user = (uint64_t)info.user_time.seconds * NSEC_PER_SEC + (uint64_t)info.user_time.microseconds * NSEC_PER_USEC;
    const uint64_t system = (uint64_t)info.system_time.seconds * NSEC_PER_SEC + (uint64_t)info.system_time.microseconds * NSEC_PER_USEC;
    return user + system;
}

@implementation VVMetalConversionGuard {
    dispatch_source_t _timer;
}

+ (instancetype)guardForConversionOf:(NSString *)what
{
    return [[VVMetalConversionGuard alloc] initWithName:what];
}

- (instancetype)initWithName:(NSString *)what
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    const uint64_t startTime = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    const uint64_t startFootprint = physicalFootprint();
    NSString *name = [what copy];
    // 감시는 변환하는 스레드에서 만든다(파이프라인 생성 코드가 변환 바로 앞에서 부름). 그 스레드의 CPU 시간을 본다.
    const thread_act_t thread = mach_thread_self();
    const uint64_t startCpu = threadCpuTime(thread);
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
    dispatch_source_set_timer(_timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)kPollIntervalNanoseconds), kPollIntervalNanoseconds,
                              kPollIntervalNanoseconds / 10);
    __block BOOL warned = NO;
    dispatch_source_set_event_handler(_timer, ^{
        const uint64_t wall = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - startTime;
        const uint64_t cpuNow = startCpu == UINT64_MAX ? UINT64_MAX : threadCpuTime(thread);
        const BOOL useCpu = cpuNow != UINT64_MAX;
        if (!useCpu && !warned) {
            warned = YES;
            os_log_error(VVMetalLog(), "conversion guard for %{public}@ cannot read the thread CPU time, using wall-clock time", name);
        }
        const uint64_t elapsed = useCpu ? (cpuNow > startCpu ? cpuNow - startCpu : 0) : wall;
        const uint64_t footprint = physicalFootprint();
        const uint64_t growth = footprint > startFootprint ? footprint - startFootprint : 0;
        if (elapsed > kTimeLimitNanoseconds || growth > kMemoryGrowthLimitBytes) {
            // 변환 스레드는 LLVM 안에서 멈춰 있어 되돌릴 방법이 없다. 게스트 메모리를 지키려고 프로세스를 끝낸다.
            os_log_fault(VVMetalLog(),
                         "conversion of %{public}@ stopped the process: %.1f s %s (%.1f s wall), memory grew %llu MiB "
                         "(limits %.0f s, %llu MiB)",
                         name, (double)elapsed / NSEC_PER_SEC, useCpu ? "CPU" : "wall", (double)wall / NSEC_PER_SEC, growth >> 20,
                         (double)kTimeLimitNanoseconds / NSEC_PER_SEC, kMemoryGrowthLimitBytes >> 20);
            abort();
        }
    });
    // mach_thread_self가 더한 참조는 타이머가 끝난 뒤(취소 처리기) 돌려준다.
    dispatch_source_set_cancel_handler(_timer, ^{
        mach_port_deallocate(mach_task_self(), thread);
    });
    dispatch_resume(_timer);
    return self;
}

- (void)stop
{
    if (_timer != nil) {
        dispatch_source_cancel(_timer);
        _timer = nil;
    }
}

- (void)dealloc
{
    [self stop];
}

@end

#ifdef VV_DEBUG
void VVMetalConversionGuardTestHook(void)
{
    const char *value = getenv("VVMETAL_TEST_GUARD");
    if (value == NULL) {
        return;
    }
    const BOOL spin = strncmp(value, "spin:", 5) == 0;
    const BOOL sleep = strncmp(value, "sleep:", 6) == 0;
    if (!spin && !sleep) {
        return;
    }
    const double seconds = atof(value + (spin ? 5 : 6));
    const uint64_t until = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + (uint64_t)(seconds * NSEC_PER_SEC);
    if (sleep) {
        while (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < until) {
            usleep(10000);
        }
        return;
    }
    volatile uint64_t sink = 0;
    while (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < until) {
        sink += 1;
    }
}
#endif
