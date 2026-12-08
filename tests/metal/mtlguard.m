// mtlguard: 셰이더 변환 감시(VVMetalConversionGuard)를 시험한다 (WI-18.001, REQ-101, NFR-019, METAL-ANALYSIS MA-45·72).
// (가) 큰 커널(noinline 함수를 많이 부름) 여러 개를 vCPU보다 많은 스레드에서 동시에 파이프라인으로 만들어, CPU 경쟁으로
//      벽시계 시간이 감시 한도(5초)를 넘어도 프로세스가 끝나지 않고 모두 만들어지는지 본다(WindowServer의 동시 변환, MA-72).
// (나) debug 번들의 시험 훅으로 감시 구간에서 CPU를 7초 쓰는 자식은 감시가 SIGABRT로 끝내고, CPU를 쓰지 않고 7초 기다리는
//      자식은 끝내지 않는지 본다(VVMETAL_TEST_GUARD, bundle/src/VVMetalConversionGuard.h).
//
// 사용: VVMETAL_ENABLE=1 mtlguard [스레드 수] [함수 수]   (기본 24, 48, debug 번들 필요)
// 종료 코드: 0 = 모든 검사 통과, 1 = 실패 있음, 2 = 장치 없음·사용법 오류.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

static const char *const kDeviceName = "Virtio GPU";
static const long kDefaultThreads = 24;
static const long kDefaultFunctions = 48;
static const long kMaxThreads = 128;
static const long kMaxFunctions = 400;
// 시험 훅이 감시 구간에서 쓰는 시간. 한도(5초)보다 길게.
static const char *const kHookSeconds = "7";

static int gChecks, gFailures;

static void check(BOOL condition, NSString *what)
{
    gChecks++;
    if (!condition) {
        gFailures++;
        printf("FAIL %s\n", what.UTF8String);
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

// noinline 함수 functions개와 그것을 모두 부르는 커널 kernels개. 변환기는 함수를 모두 인라인하고 구조화하므로(METAL-DESIGN
// §5.8) 커널 하나의 변환이 함수 수에 비례해 무거워진다.
static NSString *heavySource(long kernels, long functions)
{
    NSMutableString *s = [NSMutableString stringWithString:@"#include <metal_stdlib>\nusing namespace metal;\n"];
    for (long f = 0; f < functions; f++) {
        [s appendFormat:@"__attribute__((noinline)) int f%ld(int x, device const int *in) {\n"
                         "    int s = x;\n"
                         "    for (int i = 0; i < 8; ++i) {\n"
                         "        if (((s + i) & 1) != 0) { s += in[(x + i) & 255]; } else { s ^= i * %ld; }\n"
                         "        switch (s & 3) { case 0: s += 1; break; case 1: s *= 3; break; case 2: s -= %ld; break; default: s ^= 7; }\n"
                         "    }\n"
                         "    return s;\n"
                         "}\n",
                        f, f + 3, f + 1];
    }
    for (long k = 0; k < kernels; k++) {
        [s appendFormat:@"kernel void heavy%ld(device const int *in [[buffer(0)]], device int *out [[buffer(1)]], uint gid [[thread_position_in_grid]]) {\n"
                         "    int v = in[gid & 255];\n",
                        k];
        for (long f = 0; f < functions; f++) {
            [s appendFormat:@"    v = f%ld(v, in);\n", f];
        }
        [s appendFormat:@"    out[gid] = v + %ld;\n}\n", k];
    }
    return s;
}

// 자식: 작은 커널 파이프라인 하나를 만든다(감시 구간에서 시험 훅이 돈다). 만들면 0, 아니면 1.
static int runChild(id<MTLDevice> device)
{
    NSString *source = @"#include <metal_stdlib>\nusing namespace metal;\n"
                        "kernel void tiny(device int *out [[buffer(0)]], uint gid [[thread_position_in_grid]]) { out[gid] = int(gid); }\n";
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithSource:source options:nil error:&error];
    id<MTLComputePipelineState> pipeline = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"tiny"] error:&error];
    return pipeline != nil ? 0 : 1;
}

// 자기 자신을 "child" 인자와 VVMETAL_TEST_GUARD=<hook>으로 띄워 끝난 방식을 돌려준다(waitpid 상태).
static int spawnChild(const char *self, const char *hook)
{
    NSMutableArray<NSString *> *environment = [NSMutableArray array];
    for (char **e = environ; *e != NULL; e++) {
        if (strncmp(*e, "VVMETAL_TEST_GUARD=", 19) != 0) {
            [environment addObject:@(*e)];
        }
    }
    [environment addObject:[NSString stringWithFormat:@"VVMETAL_TEST_GUARD=%s", hook]];
    char *envp[environment.count + 1];
    for (NSUInteger i = 0; i < environment.count; i++) {
        envp[i] = (char *)environment[i].UTF8String;
    }
    envp[environment.count] = NULL;
    char *argv[] = {(char *)self, (char *)"child", NULL};
    pid_t pid = 0;
    if (posix_spawn(&pid, self, NULL, NULL, argv, envp) != 0) {
        return -1;
    }
    int status = 0;
    waitpid(pid, &status, 0);
    return status;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        id<MTLDevice> device = findDevice();
        if (device == nil) {
            fprintf(stderr, "mtlguard: no %s device (VVMETAL_ENABLE=1?)\n", kDeviceName);
            return 2;
        }
        if (argc == 2 && strcmp(argv[1], "child") == 0) {
            return runChild(device);
        }
        long threads = kDefaultThreads, functions = kDefaultFunctions;
        if (argc > 3 || (argc >= 2 && ((threads = strtol(argv[1], NULL, 10)) < 1 || threads > kMaxThreads)) ||
            (argc == 3 && ((functions = strtol(argv[2], NULL, 10)) < 1 || functions > kMaxFunctions))) {
            fprintf(stderr, "usage: VVMETAL_ENABLE=1 mtlguard [threads 1..%ld] [functions 1..%ld]\n", kMaxThreads, kMaxFunctions);
            return 2;
        }

        // (가) 동시 변환
        NSError *error = nil;
        NSDate *compileStart = [NSDate date];
        id<MTLLibrary> library = [device newLibraryWithSource:heavySource(threads, functions) options:nil error:&error];
        check(library != nil, [NSString stringWithFormat:@"heavy library (%@)", error.localizedDescription]);
        if (library == nil) {
            return 1;
        }
        printf("  compiled %ld kernels x %ld noinline functions in %.1f s\n", threads, functions, -compileStart.timeIntervalSinceNow);
        NSDate *single = [NSDate date];
        id<MTLComputePipelineState> one = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"heavy0"] error:&error];
        const double singleSeconds = -single.timeIntervalSinceNow;
        check(one != nil, [NSString stringWithFormat:@"single heavy pipeline (%@)", error.localizedDescription]);
        printf("  one pipeline alone: %.2f s\n", singleSeconds);
        __block long created = 0;
        NSLock *lock = [NSLock new];
        NSMutableArray<NSNumber *> *seconds = [NSMutableArray array];
        NSDate *start = [NSDate date];
        dispatch_apply((size_t)threads, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t k) {
            NSDate *t = [NSDate date];
            NSError *e = nil;
            id<MTLFunction> function = [library newFunctionWithName:[NSString stringWithFormat:@"heavy%zu", k]];
            id<MTLComputePipelineState> pipeline = [device newComputePipelineStateWithFunction:function error:&e];
            [lock lock];
            created += pipeline != nil ? 1 : 0;
            [seconds addObject:@(-t.timeIntervalSinceNow)];
            [lock unlock];
        });
        double slowest = 0;
        for (NSNumber *n in seconds) {
            slowest = MAX(slowest, n.doubleValue);
        }
        printf("  %ld pipelines on %ld threads: %.1f s total, slowest %.1f s wall (cpus %ld)\n", created, threads,
               -start.timeIntervalSinceNow, slowest, (long)NSProcessInfo.processInfo.activeProcessorCount);
        check(created == threads, @"every concurrent heavy pipeline created (the guard did not end the process)");
        if (slowest <= 5.0) {
            printf("  note: the slowest conversion stayed under 5 s wall; raise the thread or function count to exceed the old limit\n");
        }

        // (나) 시험 훅: CPU를 쓰는 멈춤은 감시가 끝내고, 기다림은 끝내지 않는다
        char spin[32], sleep[32];
        snprintf(spin, sizeof spin, "spin:%s", kHookSeconds);
        snprintf(sleep, sizeof sleep, "sleep:%s", kHookSeconds);
        const int spinStatus = spawnChild(argv[0], spin);
        printf("  child with %s: %s %d\n", spin, WIFSIGNALED(spinStatus) ? "signal" : "exit",
               WIFSIGNALED(spinStatus) ? WTERMSIG(spinStatus) : WEXITSTATUS(spinStatus));
        check(spinStatus >= 0 && WIFSIGNALED(spinStatus) && WTERMSIG(spinStatus) == SIGABRT, @"a CPU-spinning conversion is ended by the guard");
        const int sleepStatus = spawnChild(argv[0], sleep);
        printf("  child with %s: %s %d\n", sleep, WIFSIGNALED(sleepStatus) ? "signal" : "exit",
               WIFSIGNALED(sleepStatus) ? WTERMSIG(sleepStatus) : WEXITSTATUS(sleepStatus));
        check(sleepStatus >= 0 && WIFEXITED(sleepStatus) && WEXITSTATUS(sleepStatus) == 0, @"a conversion that waits without CPU is not ended");

        printf("checks=%d failures=%d\n", gChecks, gFailures);
        return gFailures == 0 ? 0 : 1;
    }
}
