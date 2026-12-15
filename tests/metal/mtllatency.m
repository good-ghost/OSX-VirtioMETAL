// mtllatency: 명령 버퍼 하나의 왕복 시간(commit부터 waitUntilCompleted까지)을 잰다 (WI-30.004, REQ-135).
//
// mtlbench는 큰 작업의 시간을 재므로 GPU 시간이 섞인다. 이 도구는 거의 일이 없는 작업을 보내 완료를 알아채는 지연만 본다.
//   empty    — 인코더가 없는 명령 버퍼
//   dispatch — 값 하나를 쓰는 compute dispatch 하나
//   back     — 같은 dispatch를 쉬지 않고 잇달아 보냄
// 호스트(QEMU 10.0.13)와 13·14의 커널이 10 ms 주기로 완료를 확인하므로(VENUS-DESIGN V-05, MA-121), empty와 dispatch는
// 보내기 전에 0~10 ms를 무작위로 쉬어 주기의 어느 때에나 보내게 한다. 결과 값도 확인한다.
//
// 사용: VVMETAL_ENABLE=1 mtllatency [반복 수, 기본 300]
// 종료 코드: 0 = 측정하고 결과도 맞음, 1 = 명령 실패·값 다름, 2 = 장치·파이프라인 없음.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

static const long kDefaultIterations = 300;
static const long kMaxIterations = 10000;
static const uint32_t kMaxPauseMicroseconds = 10000;

static NSString *const kSource = @"#include <metal_stdlib>\n"
                                  "using namespace metal;\n"
                                  "kernel void stamp(device uint *out [[buffer(0)]], constant uint &value [[buffer(1)]]) { out[0] = value; }\n";

static int compareDouble(const void *a, const void *b)
{
    const double x = *(const double *)a, y = *(const double *)b;
    return x < y ? -1 : x > y;
}

static void report(const char *name, double *ms, long count)
{
    double sum = 0;
    for (long i = 0; i < count; i++) {
        sum += ms[i];
    }
    qsort(ms, (size_t)count, sizeof *ms, compareDouble);
    printf("latency %-8s n=%ld mean=%.2f p50=%.2f p95=%.2f min=%.2f max=%.2f ms\n", name, count, sum / (double)count,
           ms[count / 2], ms[count * 95 / 100], ms[0], ms[count - 1]);
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        const long count = argc > 1 ? strtol(argv[1], NULL, 10) : kDefaultIterations;
        if (count < 1 || count > kMaxIterations) {
            fprintf(stderr, "usage: mtllatency [1..%ld]\n", kMaxIterations);
            return 2;
        }
        id<MTLDevice> device = MTLCopyAllDevices().firstObject;
        NSError *error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:kSource options:nil error:&error];
        id<MTLFunction> function = [library newFunctionWithName:@"stamp"];
        id<MTLComputePipelineState> pipeline =
            function != nil ? [device newComputePipelineStateWithFunction:function error:&error] : nil;
        id<MTLCommandQueue> queue = [device newCommandQueue];
        id<MTLBuffer> buffer = [device newBufferWithLength:sizeof(uint32_t) options:MTLResourceStorageModeShared];
        double *ms = calloc((size_t)count, sizeof *ms);
        if (pipeline == nil || queue == nil || buffer == nil || ms == NULL) {
            fprintf(stderr, "no device or pipeline: %s\n", error.localizedDescription.UTF8String ?: "-");
            free(ms);
            return 2;
        }
        long failures = 0;
        const char *const names[] = {"empty", "dispatch", "back"};
        for (int kind = 0; kind < 3; kind++) {
            for (long i = 0; i < count; i++) {
                @autoreleasepool {
                    const uint32_t value = (uint32_t)(kind * kMaxIterations + i + 1);
                    if (kind != 2) {
                        usleep(arc4random_uniform(kMaxPauseMicroseconds));
                    }
                    id<MTLCommandBuffer> commands = [queue commandBuffer];
                    if (kind != 0) {
                        id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
                        [encoder setComputePipelineState:pipeline];
                        [encoder setBuffer:buffer offset:0 atIndex:0];
                        [encoder setBytes:&value length:sizeof value atIndex:1];
                        [encoder dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
                        [encoder endEncoding];
                    }
                    const uint64_t started = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
                    [commands commit];
                    [commands waitUntilCompleted];
                    ms[i] = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - started) / 1e6;
                    if (commands.status != MTLCommandBufferStatusCompleted ||
                        (kind != 0 && *(const volatile uint32_t *)buffer.contents != value)) {
                        failures++;
                    }
                }
            }
            report(names[kind], ms, count);
        }
        free(ms);
        printf("failures=%ld\n", failures);
        return failures == 0 ? 0 : 1;
    }
}
