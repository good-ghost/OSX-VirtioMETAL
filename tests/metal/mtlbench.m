// mtlbench: 기준 커널의 실행 시간을 CPU와 Metal(이 번들)로 잰다 (WI-13.003, NFR-023, 기록만 하고 목표는 없음).
//
// 같은 크기를 Vulkan 직접 경로로 재는 도구는 tests/metal/vkbench.cpp다. 두 도구의 작업 크기와 threadgroup은 같다.
// 잰 값(모두 벽시계, 밀리초):
//   create  — newComputePipelineStateWithFunction: (번들이 AIR를 SPIR-V로 변환하는 시간 포함). 프로세스의 첫 생성(cold)과
//             같은 함수의 두 번째 생성(warm)
//   first   — 첫 dispatch(명령 버퍼 만들기부터 완료까지, 번들이 threadgroup 크기별 Vulkan 파이프라인을 만드는 시간 포함)
//   dispatch — 그 뒤 반복의 중앙값과 최솟값(명령 버퍼 만들기·인코딩·commit·완료 대기)
//   batch    — 명령 버퍼 하나에 같은 dispatch kBatchDispatches개(번들이 사이에 barrier를 넣음)의 중앙값. QEMU 10.0.13은 완료를
//              10 ms 타이머로 확인하므로(VENUS-DESIGN V-05) 단일 dispatch에는 그 바닥값이 들어간다. (batch - dispatch) /
//              (kBatchDispatches - 1)이 dispatch 하나의 실제 비용 추정이다
//   cpu     — 같은 계산을 C로 한 스레드에서(반복의 중앙값·최솟값)
// 결과는 반복마다가 아니라 첫 dispatch 뒤 한 번 CPU 값과 비교한다(잰 일이 맞는 일인지 확인).
//
// 사용: VVMETAL_ENABLE=1 mtlbench <저장소> [반복 수, 기본 20]
// 종료 코드: 0 = 모두 측정·결과 일치, 1 = 불일치·실패, 2 = 장치·metallib 없음.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static const char *const kDeviceName = "Virtio GPU";
static const long kDefaultIterations = 20;
static const long kMaxIterations = 1000;
// 작업 크기(vkbench.cpp와 같게 둔다). 호스트 GPU 2초 제한(T-15)보다 충분히 짧은 크기다.
static const uint32_t kElementCount = 1u << 22;  // add_arrays, prefix_sum, reduce_sum의 원소 수
static const uint32_t kLocalSize = 256;
static const uint32_t kMatrixSize = 512;  // matmul: 512 x 512 x 512
static const uint32_t kMatrixTile = 8;
static const float kTolerance = 1e-3f;
static const int kBatchDispatches = 256;

typedef struct {
    uint32_t state;
} Random;

static float unitRandom(Random *random)
{
    random->state = random->state * 1664525u + 1013904223u;
    return (float)((random->state >> 8) % 2001) / 1000.0f - 1.0f;
}

static double nowMs(void)
{
    return (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6;
}

static int compareDouble(const void *a, const void *b)
{
    const double x = *(const double *)a, y = *(const double *)b;
    return x < y ? -1 : x > y;
}

static double median(double *values, long count)
{
    qsort(values, (size_t)count, sizeof *values, compareDouble);
    return count % 2 ? values[count / 2] : (values[count / 2 - 1] + values[count / 2]) / 2;
}

static BOOL nearlyEqual(float a, float b)
{
    return fabsf(a - b) <= kTolerance * fmaxf(1.0f, fabsf(b));
}

#pragma mark - 작업

// 커널 하나의 작업: 입력 버퍼, 결과 버퍼, 인코딩, CPU 계산, 비교.
typedef struct {
    const char *name;
    NSUInteger pipelineIndex;
    NSData *inputs[2];
    NSUInteger outputLength;
    void (*cpu)(NSData *const inputs[2], void *output);
    void (*encode)(id<MTLComputeCommandEncoder> encoder, NSArray<id<MTLBuffer>> *buffers);
    BOOL isInteger;
} Workload;

static void cpuAddArrays(NSData *const inputs[2], void *output)
{
    const float *a = inputs[0].bytes, *b = inputs[1].bytes;
    float *out = output;
    for (uint32_t i = 0; i < kElementCount; i++) {
        out[i] = a[i] + b[i];
    }
}

static void cpuMatmul(NSData *const inputs[2], void *output)
{
    const float *a = inputs[0].bytes, *b = inputs[1].bytes;
    float *c = output;
    for (uint32_t r = 0; r < kMatrixSize; r++) {
        for (uint32_t col = 0; col < kMatrixSize; col++) {
            float sum = 0;
            for (uint32_t k = 0; k < kMatrixSize; k++) {
                sum += a[r * kMatrixSize + k] * b[k * kMatrixSize + col];
            }
            c[r * kMatrixSize + col] = sum;
        }
    }
}

static void cpuPrefixSum(NSData *const inputs[2], void *output)
{
    const uint32_t *in = inputs[0].bytes;
    uint32_t *out = output;
    for (uint32_t i = 0; i < kElementCount; i++) {
        out[i] = in[i] + (i % kLocalSize != 0 ? out[i - 1] : 0);
    }
}

static void cpuReduceSum(NSData *const inputs[2], void *output)
{
    const float *in = inputs[0].bytes;
    float *out = output;
    memset(out, 0, kElementCount / kLocalSize * sizeof(float));
    for (uint32_t i = 0; i < kElementCount; i++) {
        out[i / kLocalSize] += in[i];
    }
}

static void encodeAddArrays(id<MTLComputeCommandEncoder> encoder, NSArray<id<MTLBuffer>> *buffers)
{
    const uint32_t count = kElementCount;
    [encoder setBuffer:buffers[0] offset:0 atIndex:0];
    [encoder setBuffer:buffers[1] offset:0 atIndex:1];
    [encoder setBuffer:buffers[2] offset:0 atIndex:2];
    [encoder setBytes:&count length:sizeof count atIndex:3];
    [encoder dispatchThreadgroups:MTLSizeMake(kElementCount / kLocalSize, 1, 1) threadsPerThreadgroup:MTLSizeMake(kLocalSize, 1, 1)];
}

static void encodeMatmul(id<MTLComputeCommandEncoder> encoder, NSArray<id<MTLBuffer>> *buffers)
{
    const uint32_t shape[3] = {kMatrixSize, kMatrixSize, kMatrixSize};
    [encoder setBuffer:buffers[0] offset:0 atIndex:0];
    [encoder setBuffer:buffers[1] offset:0 atIndex:1];
    [encoder setBuffer:buffers[2] offset:0 atIndex:2];
    [encoder setBytes:shape length:sizeof shape atIndex:3];
    [encoder dispatchThreadgroups:MTLSizeMake(kMatrixSize / kMatrixTile, kMatrixSize / kMatrixTile, 1)
            threadsPerThreadgroup:MTLSizeMake(kMatrixTile, kMatrixTile, 1)];
}

// prefix_sum·reduce_sum: 입력 하나, 결과 하나, 원소 수, threadgroup 메모리(스레드마다 4바이트).
static void encodeGroupKernel(id<MTLComputeCommandEncoder> encoder, NSArray<id<MTLBuffer>> *buffers)
{
    const uint32_t count = kElementCount;
    [encoder setBuffer:buffers[0] offset:0 atIndex:0];
    [encoder setBuffer:buffers[2] offset:0 atIndex:1];
    [encoder setBytes:&count length:sizeof count atIndex:2];
    [encoder setThreadgroupMemoryLength:kLocalSize * sizeof(uint32_t) atIndex:0];
    [encoder dispatchThreadgroups:MTLSizeMake(kElementCount / kLocalSize, 1, 1) threadsPerThreadgroup:MTLSizeMake(kLocalSize, 1, 1)];
}

static NSData *randomFloats(uint32_t count, uint32_t seed)
{
    NSMutableData *data = [NSMutableData dataWithLength:count * sizeof(float)];
    float *values = data.mutableBytes;
    Random rng = {seed};
    for (uint32_t i = 0; i < count; i++) {
        values[i] = unitRandom(&rng);
    }
    return data;
}

static NSData *randomSmallIntegers(uint32_t count, uint32_t seed)
{
    NSMutableData *data = [NSMutableData dataWithLength:count * sizeof(uint32_t)];
    uint32_t *values = data.mutableBytes;
    Random rng = {seed};
    for (uint32_t i = 0; i < count; i++) {
        values[i] = (uint32_t)((unitRandom(&rng) + 1.0f) * 500.0f);
    }
    return data;
}

static NSArray<NSValue *> *workloads(void)
{
    static Workload list[4];
    const uint32_t matrixElements = kMatrixSize * kMatrixSize;
    list[0] = (Workload){"add_arrays", 0, {randomFloats(kElementCount, 1), randomFloats(kElementCount, 2)}, kElementCount * sizeof(float),
                         cpuAddArrays, encodeAddArrays, NO};
    list[1] = (Workload){"matmul", 1, {randomFloats(matrixElements, 3), randomFloats(matrixElements, 4)}, matrixElements * sizeof(float),
                         cpuMatmul, encodeMatmul, NO};
    list[2] = (Workload){"prefix_sum", 2, {randomSmallIntegers(kElementCount, 5), nil}, kElementCount * sizeof(uint32_t), cpuPrefixSum,
                         encodeGroupKernel, YES};
    list[3] = (Workload){"reduce_sum", 3, {randomFloats(kElementCount, 6), nil}, kElementCount / kLocalSize * sizeof(float), cpuReduceSum,
                         encodeGroupKernel, NO};
    NSMutableArray<NSValue *> *values = [NSMutableArray array];
    for (int i = 0; i < 4; i++) {
        [values addObject:[NSValue valueWithPointer:&list[i]]];
    }
    return values;
}

#pragma mark - 측정

static id<MTLDevice> findDevice(void)
{
    for (id<MTLDevice> device in MTLCopyAllDevices()) {
        if (strcmp(device.name.UTF8String, kDeviceName) == 0) {
            return device;
        }
    }
    return nil;
}

static BOOL runDispatches(id<MTLCommandQueue> queue, id<MTLComputePipelineState> pipeline, const Workload *w,
                          NSArray<id<MTLBuffer>> *buffers, int dispatches)
{
    id<MTLCommandBuffer> commandBuffer = [queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [commandBuffer computeCommandEncoder];
    [encoder setComputePipelineState:pipeline];
    for (int i = 0; i < dispatches; i++) {
        w->encode(encoder, buffers);
    }
    [encoder endEncoding];
    [commandBuffer commit];
    [commandBuffer waitUntilCompleted];
    return commandBuffer.status == MTLCommandBufferStatusCompleted;
}

static BOOL matches(const Workload *w, const void *gpu, const void *cpu)
{
    const NSUInteger count = w->outputLength / 4;
    for (NSUInteger i = 0; i < count; i++) {
        const BOOL same = w->isInteger ? ((const uint32_t *)gpu)[i] == ((const uint32_t *)cpu)[i]
                                       : nearlyEqual(((const float *)gpu)[i], ((const float *)cpu)[i]);
        if (!same) {
            return NO;
        }
    }
    return YES;
}

static BOOL benchKernel(id<MTLDevice> device, id<MTLCommandQueue> queue, id<MTLLibrary> library, const Workload *w, long iterations)
{
    @autoreleasepool {
        double *samples = calloc((size_t)iterations, sizeof *samples);
        NSMutableData *expect = [NSMutableData dataWithLength:w->outputLength];
        for (long i = 0; i < iterations; i++) {
            const double start = nowMs();
            w->cpu(w->inputs, expect.mutableBytes);
            samples[i] = nowMs() - start;
        }
        const double cpuMedian = median(samples, iterations);  // median()이 정렬하므로 samples[0]이 최솟값
        printf("cpu   %-10s run median=%.3f min=%.3f ms\n", w->name, cpuMedian, samples[0]);

        id<MTLFunction> function = [library newFunctionWithName:@(w->name)];
        NSError *error = nil;
        double start = nowMs();
        id<MTLComputePipelineState> pipeline = [device newComputePipelineStateWithFunction:function error:&error];
        const double coldCreate = nowMs() - start;
        start = nowMs();
        id<MTLComputePipelineState> again = [device newComputePipelineStateWithFunction:function error:&error];
        const double warmCreate = nowMs() - start;
        if (pipeline == nil || again == nil) {
            printf("FAIL metal %s pipeline: %s\n", w->name, error.localizedDescription.UTF8String);
            free(samples);
            return NO;
        }
        NSMutableArray<id<MTLBuffer>> *buffers = [NSMutableArray array];
        for (int i = 0; i < 2; i++) {
            NSData *input = w->inputs[i] ?: w->inputs[0];
            [buffers addObject:[device newBufferWithBytes:input.bytes length:input.length options:MTLResourceStorageModeShared]];
        }
        [buffers addObject:[device newBufferWithLength:w->outputLength options:MTLResourceStorageModeShared]];
        start = nowMs();
        BOOL ok = runDispatches(queue, pipeline, w, buffers, 1);
        const double first = nowMs() - start;
        ok = ok && matches(w, buffers[2].contents, expect.bytes);
        for (long i = 0; ok && i < iterations; i++) {
            start = nowMs();
            ok = runDispatches(queue, pipeline, w, buffers, 1);
            samples[i] = nowMs() - start;
        }
        const double dispatchMedian = ok ? median(samples, iterations) : 0;
        const double dispatchMin = samples[0];
        for (long i = 0; ok && i < iterations; i++) {
            start = nowMs();
            ok = runDispatches(queue, pipeline, w, buffers, kBatchDispatches);
            samples[i] = nowMs() - start;
        }
        if (ok) {
            const double batchMedian = median(samples, iterations);
            printf("metal %-10s create cold=%.2f warm=%.2f ms, first dispatch=%.2f ms, dispatch median=%.3f min=%.3f ms, "
                   "batch(%d) median=%.3f ms, per extra dispatch=%.3f ms\n",
                   w->name, coldCreate, warmCreate, first, dispatchMedian, dispatchMin, kBatchDispatches, batchMedian,
                   (batchMedian - dispatchMedian) / (kBatchDispatches - 1));
        } else {
            printf("FAIL metal %s: dispatch did not complete or result differs from the CPU\n", w->name);
        }
        free(samples);
        return ok;
    }
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc < 2 || argc > 3) {
            fprintf(stderr, "사용: VVMETAL_ENABLE=1 mtlbench <저장소> [반복 수]\n");
            return 2;
        }
        const long iterations = argc == 3 ? strtol(argv[2], NULL, 10) : kDefaultIterations;
        if (iterations < 1 || iterations > kMaxIterations) {
            fprintf(stderr, "반복 수는 1~%ld입니다\n", kMaxIterations);
            return 2;
        }
        id<MTLDevice> device = findDevice();
        NSString *path = [@(argv[1]) stringByAppendingPathComponent:@"build/metal-kernels/reference.metallib"];
        NSError *error = nil;
        id<MTLLibrary> library = device == nil ? nil : [device newLibraryWithURL:[NSURL fileURLWithPath:path] error:&error];
        if (library == nil) {
            fprintf(stderr, "장치(%s) 또는 기준 metallib이 없습니다: %s\n", kDeviceName, error.localizedDescription.UTF8String ?: "");
            return 2;
        }
        printf("sizes: elements=%u local=%u matmul=%ux%ux%u tile=%ux%u, iterations=%ld\n", kElementCount, kLocalSize, kMatrixSize,
               kMatrixSize, kMatrixSize, kMatrixTile, kMatrixTile, iterations);
        id<MTLCommandQueue> queue = [device newCommandQueue];
        int failures = 0;
        for (NSValue *value in workloads()) {
            failures += benchKernel(device, queue, library, value.pointerValue, iterations) ? 0 : 1;
        }
        printf("failures=%d\n", failures);
        return failures == 0 ? 0 : 1;
    }
}
