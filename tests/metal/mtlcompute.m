// mtlcompute: compute 파이프라인과 인코더를 시험한다 (WI-11.007·WI-13.001, REQ-099·101, AC-16·17).
// 기준 커널 4개(tests/metal/kernels)를 소스(newLibraryWithSource:)와 metallib(newLibraryWithURL:) 두 경로, Shared·Private
// 두 저장 방식으로 실행해 CPU 기준값과 비교한다(경계 크기, 한 인코더의 잇단 dispatch, 여러 큐의 동시 제출 포함).
// 구조화 제어 흐름 커널(converter/tests/fixtures/control.metal, WI-16.002)이 CPU 기준값과 같은지,
// 지원 밖 함수(converter/tests/fixtures/unsupported.metal)가 nil과 NSError로 끝나는지, 사용 오류가 명령 버퍼 오류로
// 끝나는지, 반복 뒤 번들 자원이 남지 않는지 본다.
//
// 사용: VVMETAL_ENABLE=1 mtlcompute <저장소> [반복 수]          (기본 1회, 저장소의 build/metal-kernels/reference.metallib 필요)
//       VVMETAL_ENABLE=1 mtlcompute <저장소> --random <수> [씨앗] 무작위 크기(커널·경로·저장 방식·크기·threadgroup)
//       VVMETAL_ENABLE=1 mtlcompute <저장소> --long-job <초>   T-15: 호스트 GPU 시간 제한(약 2초)을 넘는 작업 뒤 장치 손실이
//                                                               명령 버퍼 오류로 드러나는지 본다. 장치를 잃으므로 따로 돌린다.
//   호스트는 끊은 작업을 게스트에 성공으로 보고하고, 손실은 다음 제출에서 VK_ERROR_DEVICE_LOST로 드러난다
//   (WI-8.004, PROJECT-PLAN T-15, 2026-12-03 사용자 결정 "알려진 한계"). 그래서 긴 작업 뒤 짧은 명령 버퍼를 하나 더
//   보내 둘 중 하나가 MTLCommandBufferErrorDeviceRemoved로 끝나는지 보고, 긴 작업 결과가 CPU 값과 같은지 기록한다.
// 종료 코드: 0 = 모든 검사 통과, 1 = 실패 있음, 2 = 장치 없음·사용법 오류.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <dlfcn.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "../../converter/tests/fixtures/control_reference.h"
#include "../../converter/tests/fixtures/gap_reference.h"
#include "../../converter/tests/fixtures/call_reference.h"
#include "../../converter/tests/fixtures/local_reference.h"
#include "../../converter/tests/fixtures/atomic_reference.h"
#include "../../converter/tests/fixtures/simd_reference.h"
#include "../../converter/tests/fixtures/narrow_reference.h"

static const char *const kDeviceName = "Virtio GPU";
static const char *const kBundleExecutable = "/Library/GPUBundles/VirtioMetal.bundle/Contents/MacOS/VirtioMetal";
static NSString *const kKernelNames[] = {@"add_arrays", @"matmul", @"prefix_sum", @"reduce_sum"};
enum { kKernelCount = 4 };
// uses_math(sin)는 WI-15.005 변환기부터 지원하므로 testMathKernel에서 결과를 본다. uses_texture(texture read)는 WI-20.007부터
// compute가 텍스처를 묶으므로 빠졌다(mtlmps의 read_texels가 결과를 본다).
// uses_atomic(WI-27.002), uses_simd(WI-27.003), uses_half·uses_char(WI-27.008)는 지원하게 되어 빠졌다(testCallKernels의
// atomic.metal·simd.metal·narrow.metal이 결과를 본다). 남은 것은 상수가 아닌 표본 오프셋(MA-71).
static NSString *const kUnsupportedKernels[] = {@"uses_level_offset"};
enum { kUnsupportedCount = sizeof kUnsupportedKernels / sizeof kUnsupportedKernels[0] };
static const long kMaxIterations = 1000;
// 실수 비교 허용 오차(상대). 커널은 fast-math로 컴파일되고 합의 순서가 CPU와 다를 수 있다.
static const float kTolerance = 1e-4f;
// 긴 작업 커널의 스레드 수와 시간 측정용 반복 수.
static const uint32_t kLongJobThreads = 1u << 20;
static const uint32_t kLongJobLocal = 256;
static const uint32_t kCalibrationIterations = 1u << 12;
static const uint32_t kDefaultRandomSeed = 20261204;

static _Atomic int gChecks, gFailures;

// 여러 스레드에서 부를 수 있다(runConcurrent).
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

static long bundleCount(const char *symbol)
{
    void *handle = dlopen(kBundleExecutable, RTLD_NOLOAD | RTLD_LAZY);
    long (*count)(void) = handle != NULL ? (long (*)(void))dlsym(handle, symbol) : NULL;
    return count != NULL ? count() : -1;
}

// 결정적인 의사 난수(재현 가능한 입력). 실행마다 상태를 따로 둬 스레드 사이에 섞이지 않게 한다.
typedef struct {
    uint32_t state;
} Random;

static uint32_t nextRandom(Random *random)
{
    random->state = random->state * 1664525u + 1013904223u;
    return random->state >> 8;
}

static float unitRandom(Random *random)
{
    return (float)(nextRandom(random) % 10000) / 10000.0f;
}

static BOOL nearlyEqual(float a, float b)
{
    return fabsf(a - b) <= kTolerance * fmaxf(1.0f, fabsf(b));
}

static id<MTLBuffer> sharedBuffer(id<MTLDevice> device, const void *bytes, NSUInteger length)
{
    return bytes != NULL ? [device newBufferWithBytes:bytes length:length options:MTLResourceStorageModeShared]
                         : [device newBufferWithLength:length options:MTLResourceStorageModeShared];
}

static BOOL commitAndWait(id<MTLCommandBuffer> commandBuffer)
{
    [commandBuffer commit];
    [commandBuffer waitUntilCompleted];
    if (commandBuffer.status != MTLCommandBufferStatusCompleted) {
        printf("    command buffer status=%ld error=%s\n", (long)commandBuffer.status,
               commandBuffer.error.localizedDescription.UTF8String ?: "(none)");
    }
    return commandBuffer.status == MTLCommandBufferStatusCompleted;
}

static NSUInteger roundUp(NSUInteger value, NSUInteger multiple)
{
    return (value + multiple - 1) / multiple * multiple;
}

#pragma mark - 라이브러리와 파이프라인

// 경로 하나(소스 또는 metallib)의 기준 커널 파이프라인 4개. 실패하면 nil을 담는다.
static NSArray<id<MTLComputePipelineState>> *makePipelines(id<MTLDevice> device, NSArray<id<MTLLibrary>> *libraries, NSString *path)
{
    NSMutableArray *pipelines = [NSMutableArray array];
    for (int k = 0; k < kKernelCount; k++) {
        id<MTLFunction> function = nil;
        for (id<MTLLibrary> library in libraries) {
            function = function ?: [library newFunctionWithName:kKernelNames[k]];
        }
        NSError *error = nil;
        id<MTLComputePipelineState> pipeline = function != nil ? [device newComputePipelineStateWithFunction:function error:&error] : nil;
        check(pipeline != nil && error == nil,
              [NSString stringWithFormat:@"%@ %@: pipeline (%@)", path, kKernelNames[k], error.localizedDescription ?: @"no function"]);
        if (pipeline != nil) {
            check(pipeline.maxTotalThreadsPerThreadgroup > 0 && pipeline.threadExecutionWidth > 0 && pipeline.device == device,
                  [NSString stringWithFormat:@"%@ %@: pipeline properties", path, kKernelNames[k]]);
        }
        [pipelines addObject:pipeline ?: (id)[NSNull null]];
    }
    return pipelines;
}

static NSArray<id<MTLLibrary>> *sourceLibraries(id<MTLDevice> device, NSString *root)
{
    NSMutableArray *libraries = [NSMutableArray array];
    for (int k = 0; k < kKernelCount; k++) {
        NSString *file = [NSString stringWithFormat:@"%@/tests/metal/kernels/%@.metal", root, kKernelNames[k]];
        NSString *source = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:NULL];
        NSError *error = nil;
        id<MTLLibrary> library = source != nil ? [device newLibraryWithSource:source options:nil error:&error] : nil;
        check(library != nil, [NSString stringWithFormat:@"source library %@ (%@)", kKernelNames[k], error.localizedDescription]);
        if (library != nil) {
            [libraries addObject:library];
        }
    }
    return libraries;
}

static NSArray<id<MTLLibrary>> *metallibLibraries(id<MTLDevice> device, NSString *root)
{
    NSURL *url = [NSURL fileURLWithPath:[root stringByAppendingPathComponent:@"build/metal-kernels/reference.metallib"]];
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithURL:url error:&error];
    check(library != nil, [NSString stringWithFormat:@"metallib library (%@)", error.localizedDescription]);
    return library != nil ? @[ library ] : @[];
}

#pragma mark - 기준 커널

// 결과 비교 한 번의 실행 조건. pipelines는 kKernelNames 순서다.
// privateStorage면 입력은 Shared 스테이징에서 blit으로 Private 버퍼에 올리고, 결과는 blit으로 내려 읽는다(한 명령 버퍼 안).
typedef struct {
    __unsafe_unretained id<MTLDevice> device;
    __unsafe_unretained id<MTLCommandQueue> queue;
    __unsafe_unretained NSArray<id<MTLComputePipelineState>> *pipelines;
    __unsafe_unretained NSString *path;
    BOOL privateStorage;
} Runner;

static NSString *runnerLabel(const Runner *r)
{
    return [NSString stringWithFormat:@"%@%@", r->path, r->privateStorage ? @" private" : @""];
}

// 명령 버퍼 하나: (Private면) 올리기 blit → compute → (Private면) 내리기 blit.
@interface KernelRun : NSObject
- (instancetype)initWithRunner:(const Runner *)runner;
- (id<MTLBuffer>)input:(const void *)bytes length:(NSUInteger)length;
- (id<MTLBuffer>)output:(NSUInteger)length;
- (void)readBack:(id<MTLBuffer>)buffer;  // 입력 버퍼도 결과로 읽을 때(Private면 내리기에 넣음)
- (id<MTLComputeCommandEncoder>)beginCompute;
- (BOOL)finish;  // compute 인코더는 부르는 쪽이 끝낸다
- (const void *)contents:(id<MTLBuffer>)buffer;
@end

@implementation KernelRun {
    id<MTLDevice> _device;
    id<MTLCommandQueue> _queue;
    BOOL _private;
    id<MTLCommandBuffer> _commandBuffer;
    NSMutableArray<NSArray<id<MTLBuffer>> *> *_uploads;    // @[스테이징, Private]
    NSMapTable<id<MTLBuffer>, id<MTLBuffer>> *_downloads;  // Private → 스테이징
}

- (instancetype)initWithRunner:(const Runner *)runner
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _device = runner->device;
    _queue = runner->queue;
    _private = runner->privateStorage;
    _uploads = [NSMutableArray array];
    _downloads = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsStrongMemory | NSPointerFunctionsObjectPointerPersonality
                                       valueOptions:NSPointerFunctionsStrongMemory];
    return self;
}

- (id<MTLBuffer>)input:(const void *)bytes length:(NSUInteger)length
{
    id<MTLBuffer> staging = sharedBuffer(_device, bytes, length);
    if (!_private) {
        return staging;
    }
    id<MTLBuffer> buffer = [_device newBufferWithLength:length options:MTLResourceStorageModePrivate];
    [_uploads addObject:@[ staging, buffer ]];
    return buffer;
}

- (id<MTLBuffer>)output:(NSUInteger)length
{
    if (!_private) {
        return sharedBuffer(_device, NULL, length);
    }
    id<MTLBuffer> buffer = [_device newBufferWithLength:length options:MTLResourceStorageModePrivate];
    [self readBack:buffer];
    return buffer;
}

- (void)readBack:(id<MTLBuffer>)buffer
{
    if (_private) {
        [_downloads setObject:sharedBuffer(_device, NULL, buffer.length) forKey:buffer];
    }
}

- (id<MTLComputeCommandEncoder>)beginCompute
{
    _commandBuffer = [_queue commandBuffer];
    if (_uploads.count > 0) {
        id<MTLBlitCommandEncoder> blit = [_commandBuffer blitCommandEncoder];
        for (NSArray<id<MTLBuffer>> *pair in _uploads) {
            [blit copyFromBuffer:pair[0] sourceOffset:0 toBuffer:pair[1] destinationOffset:0 size:pair[0].length];
        }
        [blit endEncoding];
    }
    return [_commandBuffer computeCommandEncoder];
}

- (BOOL)finish
{
    if (_downloads.count > 0) {
        id<MTLBlitCommandEncoder> blit = [_commandBuffer blitCommandEncoder];
        for (id<MTLBuffer> buffer in _downloads) {
            [blit copyFromBuffer:buffer sourceOffset:0 toBuffer:[_downloads objectForKey:buffer] destinationOffset:0 size:buffer.length];
        }
        [blit endEncoding];
    }
    return commitAndWait(_commandBuffer);
}

- (const void *)contents:(id<MTLBuffer>)buffer
{
    return _private ? [_downloads objectForKey:buffer].contents : buffer.contents;
}

@end

static float *floatArray(NSMutableData **storage, NSUInteger count)
{
    *storage = [NSMutableData dataWithLength:MAX(count, (NSUInteger)1) * sizeof(float)];
    return (*storage).mutableBytes;
}

static uint32_t *uintArray(NSMutableData **storage, NSUInteger count)
{
    *storage = [NSMutableData dataWithLength:MAX(count, (NSUInteger)1) * sizeof(uint32_t)];
    return (*storage).mutableBytes;
}

static BOOL runAddArrays(const Runner *r, uint32_t count, uint32_t local, BOOL countInBuffer, BOOL useDispatchThreads)
{
    @autoreleasepool {
        Random rng = {count * 2654435761u + local};
        NSMutableData *aData, *bData;
        float *a = floatArray(&aData, count), *b = floatArray(&bData, count);
        for (uint32_t i = 0; i < count; i++) {
            a[i] = unitRandom(&rng);
            b[i] = unitRandom(&rng);
        }
        KernelRun *run = [[KernelRun alloc] initWithRunner:r];
        id<MTLBuffer> bufferA = [run input:a length:count * sizeof(float)];
        id<MTLBuffer> bufferB = [run input:b length:count * sizeof(float)];
        id<MTLBuffer> out = [run output:count * sizeof(float)];
        id<MTLComputeCommandEncoder> encoder = [run beginCompute];
        [encoder setComputePipelineState:r->pipelines[0]];
        [encoder setBuffer:bufferA offset:0 atIndex:0];
        [encoder setBuffer:bufferB offset:0 atIndex:1];
        [encoder setBuffer:out offset:0 atIndex:2];
        if (countInBuffer) {
            [encoder setBuffer:sharedBuffer(r->device, &count, sizeof count) offset:0 atIndex:3];
        } else {
            [encoder setBytes:&count length:sizeof count atIndex:3];
        }
        if (useDispatchThreads) {
            [encoder dispatchThreads:MTLSizeMake(count, 1, 1) threadsPerThreadgroup:MTLSizeMake(local, 1, 1)];
        } else {
            [encoder dispatchThreadgroups:MTLSizeMake((count + local - 1) / local, 1, 1) threadsPerThreadgroup:MTLSizeMake(local, 1, 1)];
        }
        [encoder endEncoding];
        const BOOL ran = [run finish];
        if (!ran) {  // 장치 손실 등: 결과 버퍼가 없을 수 있으므로 읽지 않는다
            check(NO, [NSString stringWithFormat:@"%@ %s: command buffer did not complete", runnerLabel(r), __func__]);
            return NO;
        }
        const float *result = [run contents:out];
        uint32_t bad = 0;
        for (uint32_t i = 0; i < count; i++) {
            bad += result[i] == a[i] + b[i] ? 0 : 1;  // 덧셈 하나는 CPU와 비트 단위로 같아야 한다
        }
        check(ran && bad == 0, [NSString stringWithFormat:@"%@ add_arrays count=%u local=%u %@%@ mismatches=%u", runnerLabel(r), count,
                                                          local, countInBuffer ? @"buffer" : @"setBytes",
                                                          useDispatchThreads ? @" dispatchThreads" : @"", bad]);
        return ran && bad == 0;
    }
}

static BOOL runMatmul(const Runner *r, uint32_t rows, uint32_t inner, uint32_t columns)
{
    @autoreleasepool {
        enum { kTile = 8 };
        Random rng = {rows * 131u + inner * 7u + columns};
        NSMutableData *aData, *bData, *expectData;
        float *a = floatArray(&aData, rows * inner), *b = floatArray(&bData, inner * columns);
        float *expect = floatArray(&expectData, rows * columns);
        for (uint32_t i = 0; i < rows * inner; i++) {
            a[i] = unitRandom(&rng);
        }
        for (uint32_t i = 0; i < inner * columns; i++) {
            b[i] = unitRandom(&rng);
        }
        for (uint32_t row = 0; row < rows; row++) {
            for (uint32_t column = 0; column < columns; column++) {
                float sum = 0;
                for (uint32_t k = 0; k < inner; k++) {
                    sum += a[row * inner + k] * b[k * columns + column];
                }
                expect[row * columns + column] = sum;
            }
        }
        const uint32_t shape[3] = {rows, inner, columns};
        KernelRun *run = [[KernelRun alloc] initWithRunner:r];
        id<MTLBuffer> bufferA = [run input:a length:rows * inner * sizeof(float)];
        id<MTLBuffer> bufferB = [run input:b length:inner * columns * sizeof(float)];
        id<MTLBuffer> out = [run output:rows * columns * sizeof(float)];
        id<MTLComputeCommandEncoder> encoder = [run beginCompute];
        [encoder setComputePipelineState:r->pipelines[1]];
        [encoder setBuffer:bufferA offset:0 atIndex:0];
        [encoder setBuffer:bufferB offset:0 atIndex:1];
        [encoder setBuffer:out offset:0 atIndex:2];
        [encoder setBytes:shape length:sizeof shape atIndex:3];
        [encoder dispatchThreadgroups:MTLSizeMake((columns + kTile - 1) / kTile, (rows + kTile - 1) / kTile, 1)
                threadsPerThreadgroup:MTLSizeMake(kTile, kTile, 1)];
        [encoder endEncoding];
        const BOOL ran = [run finish];
        if (!ran) {  // 장치 손실 등: 결과 버퍼가 없을 수 있으므로 읽지 않는다
            check(NO, [NSString stringWithFormat:@"%@ %s: command buffer did not complete", runnerLabel(r), __func__]);
            return NO;
        }
        const float *c = [run contents:out];
        uint32_t bad = 0;
        for (uint32_t i = 0; i < rows * columns; i++) {
            bad += nearlyEqual(c[i], expect[i]) ? 0 : 1;
        }
        check(ran && bad == 0, [NSString stringWithFormat:@"%@ matmul %ux%ux%u mismatches=%u", runnerLabel(r), rows, inner, columns, bad]);
        return ran && bad == 0;
    }
}

static BOOL runPrefixSum(const Runner *r, uint32_t count, uint32_t local)
{
    @autoreleasepool {
        Random rng = {count + local};
        NSMutableData *inputData, *expectData;
        uint32_t *input = uintArray(&inputData, count), *expect = uintArray(&expectData, count);
        for (uint32_t i = 0; i < count; i++) {
            input[i] = nextRandom(&rng) % 1000;
        }
        for (uint32_t i = 0; i < count; i++) {  // threadgroup마다 포함 누적합
            expect[i] = input[i] + (i % local != 0 ? expect[i - 1] : 0);
        }
        KernelRun *run = [[KernelRun alloc] initWithRunner:r];
        id<MTLBuffer> in = [run input:input length:count * sizeof(uint32_t)];
        id<MTLBuffer> out = [run output:count * sizeof(uint32_t)];
        id<MTLComputeCommandEncoder> encoder = [run beginCompute];
        [encoder setComputePipelineState:r->pipelines[2]];
        [encoder setBuffer:in offset:0 atIndex:0];
        [encoder setBuffer:out offset:0 atIndex:1];
        [encoder setBytes:&count length:sizeof count atIndex:2];
        [encoder setThreadgroupMemoryLength:roundUp(local * sizeof(uint32_t), 16) atIndex:0];
        [encoder dispatchThreadgroups:MTLSizeMake((count + local - 1) / local, 1, 1) threadsPerThreadgroup:MTLSizeMake(local, 1, 1)];
        [encoder endEncoding];
        const BOOL ran = [run finish];
        if (!ran) {  // 장치 손실 등: 결과 버퍼가 없을 수 있으므로 읽지 않는다
            check(NO, [NSString stringWithFormat:@"%@ %s: command buffer did not complete", runnerLabel(r), __func__]);
            return NO;
        }
        const uint32_t *result = [run contents:out];
        uint32_t bad = 0;
        for (uint32_t i = 0; i < count; i++) {
            bad += result[i] == expect[i] ? 0 : 1;
        }
        check(ran && bad == 0,
              [NSString stringWithFormat:@"%@ prefix_sum count=%u local=%u mismatches=%u", runnerLabel(r), count, local, bad]);
        return ran && bad == 0;
    }
}

// local은 2의 거듭제곱이어야 한다(커널이 stride를 반씩 줄여 더함).
static BOOL runReduceSum(const Runner *r, uint32_t count, uint32_t local)
{
    @autoreleasepool {
        Random rng = {count * 3u + local};
        NSMutableData *inputData, *expectData;
        float *input = floatArray(&inputData, count);
        const uint32_t groups = (count + local - 1) / local;
        float *expect = floatArray(&expectData, groups);
        for (uint32_t i = 0; i < count; i++) {
            input[i] = unitRandom(&rng);
            expect[i / local] += input[i];
        }
        KernelRun *run = [[KernelRun alloc] initWithRunner:r];
        id<MTLBuffer> in = [run input:input length:count * sizeof(float)];
        id<MTLBuffer> out = [run output:groups * sizeof(float)];
        id<MTLComputeCommandEncoder> encoder = [run beginCompute];
        [encoder setComputePipelineState:r->pipelines[3]];
        [encoder setBuffer:in offset:0 atIndex:0];
        [encoder setBuffer:out offset:0 atIndex:1];
        [encoder setBytes:&count length:sizeof count atIndex:2];
        [encoder setThreadgroupMemoryLength:roundUp(local * sizeof(float), 16) atIndex:0];
        [encoder dispatchThreadgroups:MTLSizeMake(groups, 1, 1) threadsPerThreadgroup:MTLSizeMake(local, 1, 1)];
        [encoder endEncoding];
        const BOOL ran = [run finish];
        if (!ran) {  // 장치 손실 등: 결과 버퍼가 없을 수 있으므로 읽지 않는다
            check(NO, [NSString stringWithFormat:@"%@ %s: command buffer did not complete", runnerLabel(r), __func__]);
            return NO;
        }
        const float *result = [run contents:out];
        uint32_t bad = 0;
        for (uint32_t g = 0; g < groups; g++) {
            bad += nearlyEqual(result[g], expect[g]) ? 0 : 1;  // 트리 합과 순차 합의 반올림 차이
        }
        check(ran && bad == 0,
              [NSString stringWithFormat:@"%@ reduce_sum count=%u local=%u mismatches=%u", runnerLabel(r), count, local, bad]);
        return ran && bad == 0;
    }
}

// 한 인코더에서 add_arrays를 16번 잇달아 dispatch한다(x ← a + x, 두 버퍼를 번갈아). 앞 dispatch의 결과를 다음이 읽는다.
static BOOL runPingPong(const Runner *r)
{
    @autoreleasepool {
        enum { kCount = 8192, kLocal = 256, kSteps = 16 };
        Random rng = {4242};
        NSMutableData *aData, *bData, *expectData;
        float *a = floatArray(&aData, kCount), *b = floatArray(&bData, kCount), *expect = floatArray(&expectData, kCount);
        for (uint32_t i = 0; i < kCount; i++) {
            a[i] = unitRandom(&rng);
            b[i] = unitRandom(&rng);
            expect[i] = b[i];
        }
        for (int step = 0; step < kSteps; step++) {
            for (uint32_t i = 0; i < kCount; i++) {
                expect[i] = a[i] + expect[i];  // GPU와 같은 순서의 덧셈 하나씩이라 비트 단위로 같아야 한다
            }
        }
        const uint32_t count = kCount;
        KernelRun *run = [[KernelRun alloc] initWithRunner:r];
        id<MTLBuffer> bufferA = [run input:a length:sizeof(float) * kCount];
        id<MTLBuffer> x0 = [run input:b length:sizeof(float) * kCount];
        id<MTLBuffer> x1 = [run output:sizeof(float) * kCount];
        [run readBack:x0];
        id<MTLComputeCommandEncoder> encoder = [run beginCompute];
        [encoder setComputePipelineState:r->pipelines[0]];
        [encoder setBuffer:bufferA offset:0 atIndex:0];
        [encoder setBytes:&count length:sizeof count atIndex:3];
        for (int step = 0; step < kSteps; step++) {
            [encoder setBuffer:(step % 2 == 0 ? x0 : x1) offset:0 atIndex:1];
            [encoder setBuffer:(step % 2 == 0 ? x1 : x0) offset:0 atIndex:2];
            [encoder dispatchThreadgroups:MTLSizeMake(kCount / kLocal, 1, 1) threadsPerThreadgroup:MTLSizeMake(kLocal, 1, 1)];
        }
        [encoder endEncoding];
        const BOOL ran = [run finish];
        if (!ran) {  // 장치 손실 등: 결과 버퍼가 없을 수 있으므로 읽지 않는다
            check(NO, [NSString stringWithFormat:@"%@ %s: command buffer did not complete", runnerLabel(r), __func__]);
            return NO;
        }
        const float *result = [run contents:(kSteps % 2 == 0 ? x0 : x1)];
        uint32_t bad = 0;
        for (uint32_t i = 0; i < kCount; i++) {
            bad += result[i] == expect[i] ? 0 : 1;
        }
        check(ran && bad == 0, [NSString stringWithFormat:@"%@ %d dependent dispatches in one encoder mismatches=%u", runnerLabel(r), kSteps, bad]);
        return ran && bad == 0;
    }
}

// 같은 명령 버퍼 안에서 blit 채우기 → add_arrays → reduce_sum(앞 결과를 읽음). 명령 사이 의존과 offset 바인딩을 본다(Shared).
static void runChained(const Runner *r)
{
    @autoreleasepool {
        enum { kCount = 2048, kLocal = 128, kOffset = 256 };
        Random rng = {77};
        float a[kCount];
        for (uint32_t i = 0; i < kCount; i++) {
            a[i] = unitRandom(&rng);
        }
        const uint32_t count = kCount;
        id<MTLDevice> device = r->device;
        id<MTLBuffer> bufferA = sharedBuffer(device, a, sizeof a);
        id<MTLBuffer> bufferB = sharedBuffer(device, NULL, sizeof a);
        // sum은 앞 kOffset 바이트를 비우고 그 뒤에 결과를 쓴다(offset 바인딩).
        id<MTLBuffer> sum = sharedBuffer(device, NULL, kOffset + sizeof a);
        id<MTLBuffer> partial = sharedBuffer(device, NULL, kCount / kLocal * sizeof(float));
        id<MTLCommandBuffer> commandBuffer = [r->queue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [commandBuffer blitCommandEncoder];
        [blit fillBuffer:bufferB range:NSMakeRange(0, sizeof a) value:0];  // b = 0
        [blit endEncoding];
        id<MTLComputeCommandEncoder> encoder = [commandBuffer computeCommandEncoder];
        [encoder setComputePipelineState:r->pipelines[0]];
        [encoder setBuffer:bufferA offset:0 atIndex:0];
        [encoder setBuffer:bufferB offset:0 atIndex:1];
        [encoder setBuffer:sum offset:kOffset atIndex:2];
        [encoder setBytes:&count length:sizeof count atIndex:3];
        [encoder dispatchThreadgroups:MTLSizeMake(kCount / kLocal, 1, 1) threadsPerThreadgroup:MTLSizeMake(kLocal, 1, 1)];
        [encoder setComputePipelineState:r->pipelines[3]];
        [encoder setBuffer:sum offset:kOffset atIndex:0];
        [encoder setBuffer:partial offset:0 atIndex:1];
        [encoder setBytes:&count length:sizeof count atIndex:2];
        [encoder setThreadgroupMemoryLength:kLocal * sizeof(float) atIndex:0];
        [encoder dispatchThreadgroups:MTLSizeMake(kCount / kLocal, 1, 1) threadsPerThreadgroup:MTLSizeMake(kLocal, 1, 1)];
        [encoder endEncoding];
        const BOOL ran = commitAndWait(commandBuffer);
        if (!ran || partial == nil) {
            check(NO, [NSString stringWithFormat:@"%@ chained: command buffer did not complete", runnerLabel(r)]);
            return;
        }
        const float *result = partial.contents;
        uint32_t bad = 0;
        for (uint32_t g = 0; g < kCount / kLocal; g++) {
            float expect = 0;
            for (uint32_t i = 0; i < kLocal; i++) {
                expect += a[g * kLocal + i];
            }
            bad += nearlyEqual(result[g], expect) ? 0 : 1;
        }
        check(ran && bad == 0,
              [NSString stringWithFormat:@"%@ blit→add_arrays→reduce_sum in one command buffer mismatches=%u", runnerLabel(r), bad]);
    }
}

static BOOL pipelinesReady(const Runner *r)
{
    for (id pipeline in r->pipelines) {
        if (pipeline == [NSNull null]) {
            check(NO, [NSString stringWithFormat:@"%@: kernels skipped (missing pipeline)", runnerLabel(r)]);
            return NO;
        }
    }
    return YES;
}

// AC-16 기준 묶음: WI-11.007의 크기에 경계 크기를 더한다(WI-13.001).
static void runReferenceKernels(const Runner *r)
{
    if (!pipelinesReady(r)) {
        return;
    }
    const uint32_t maxThreads = (uint32_t)((id<MTLComputePipelineState>)r->pipelines[0]).maxTotalThreadsPerThreadgroup;
    runAddArrays(r, 1000, 64, NO, NO);
    runAddArrays(r, 4096, 256, YES, NO);
    runAddArrays(r, 4096, 256, NO, YES);
    runAddArrays(r, 1, 1, NO, NO);                     // 원소 하나
    runAddArrays(r, 1, 64, NO, NO);                    // threadgroup보다 적은 원소
    runAddArrays(r, maxThreads + 1, maxThreads, NO, NO);  // threadgroup 상한, 나누어떨어지지 않는 개수
    runAddArrays(r, 4u << 20, 256, YES, NO);           // 원소 400만 개(버퍼 16 MiB씩)
    runMatmul(r, 17, 23, 31);
    runMatmul(r, 64, 64, 64);
    runMatmul(r, 1, 1, 1);
    runMatmul(r, 1, 100, 1);
    runMatmul(r, 100, 1, 100);
    runMatmul(r, 128, 128, 128);
    runPrefixSum(r, 1000, 64);
    runPrefixSum(r, 256, 256);
    runPrefixSum(r, 1, 1);
    runPrefixSum(r, 5, 8);
    runPrefixSum(r, 3000, maxThreads);
    runReduceSum(r, 1000, 64);
    runReduceSum(r, 4096, 128);
    runReduceSum(r, 1, 1);
    runReduceSum(r, 7, 4);
    runReduceSum(r, 1u << 20, maxThreads);
    runPingPong(r);
    if (!r->privateStorage) {
        runChained(r);
    }
}

// 여러 스레드가 각자의 명령 큐로 동시에 제출한다(장치 하나의 VkQueue를 함께 씀, METAL-DESIGN §3.3).
static void runConcurrent(id<MTLDevice> device, NSArray<id<MTLComputePipelineState>> *pipelines, NSString *path)
{
    enum { kThreads = 4, kRounds = 10 };
    __block _Atomic int failed = 0;
    NSDate *start = [NSDate date];
    dispatch_apply(kThreads, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^(size_t thread) {
        @autoreleasepool {
            id<MTLCommandQueue> queue = [device newCommandQueue];
            const Runner r = {device, queue, pipelines, path, thread % 2 == 1};
            for (int round = 0; round < kRounds; round++) {
                failed += runAddArrays(&r, 4096 + (uint32_t)thread, 256, NO, NO) ? 0 : 1;
                failed += runMatmul(&r, 48 + (uint32_t)thread, 32, 40) ? 0 : 1;
                failed += runReduceSum(&r, 8192 + (uint32_t)thread, 128) ? 0 : 1;
            }
        }
    });
    printf("concurrent: %d threads x %d rounds in %.2f s\n", kThreads, kRounds, -start.timeIntervalSinceNow);
    check(failed == 0, [NSString stringWithFormat:@"%@ concurrent submissions from %d queues failures=%d", path, kThreads, (int)failed]);
}

// 무작위 크기(씨앗 고정). WI-13.002·003에서 부하로도 쓴다.
static void runRandomCases(id<MTLDevice> device, NSArray<NSArray *> *pipelineSets, NSArray<NSString *> *paths, long cases,
                           uint32_t seed)
{
    static const uint32_t kPowerOfTwoLocals[] = {1, 2, 4, 8, 16, 32, 64, 128, 256, 512, 1024};
    enum { kLocalChoices = sizeof kPowerOfTwoLocals / sizeof kPowerOfTwoLocals[0] };
    Random rng = {seed};
    id<MTLCommandQueue> queue = [device newCommandQueue];
    long failed = 0;
    NSDate *start = [NSDate date];
    for (long i = 0; i < cases; i++) {
        @autoreleasepool {
            const NSUInteger set = nextRandom(&rng) % pipelineSets.count;
            const Runner r = {device, queue, pipelineSets[set], paths[set], nextRandom(&rng) % 2 == 1};
            if (!pipelinesReady(&r)) {
                return;
            }
            const uint32_t maxThreads = (uint32_t)((id<MTLComputePipelineState>)r.pipelines[0]).maxTotalThreadsPerThreadgroup;
            uint32_t local = kPowerOfTwoLocals[nextRandom(&rng) % kLocalChoices];
            local = MIN(local, maxThreads);
            BOOL ok = YES;
            switch (nextRandom(&rng) % 4) {
            case 0: {
                const uint32_t count = 1 + nextRandom(&rng) % 65536;
                ok = runAddArrays(&r, count, local, nextRandom(&rng) % 2 == 1, count % local == 0);
                break;
            }
            case 1:
                ok = runMatmul(&r, 1 + nextRandom(&rng) % 96, 1 + nextRandom(&rng) % 96, 1 + nextRandom(&rng) % 96);
                break;
            case 2:
                ok = runPrefixSum(&r, 1 + nextRandom(&rng) % 20000, 1 + nextRandom(&rng) % maxThreads);
                break;
            default:
                ok = runReduceSum(&r, 1 + nextRandom(&rng) % 100000, local);
                break;
            }
            failed += ok ? 0 : 1;
        }
    }
    printf("random: %ld cases (seed %u) in %.2f s, failures=%ld\n", cases, seed, -start.timeIntervalSinceNow, failed);
}

#pragma mark - 오류 경로 (REQ-101)

// uses_math(sin, WI-15.005 변환기의 GLSL.std.450): CPU sinf와 비교(fast-math 허용 오차)
static void testMathKernel(id<MTLDevice> device, NSString *root)
{
    @autoreleasepool {
        NSString *file = [root stringByAppendingPathComponent:@"converter/tests/fixtures/unsupported.metal"];
        NSString *source = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:NULL];
        id<MTLLibrary> library = source != nil ? [device newLibraryWithSource:source options:nil error:NULL] : nil;
        NSError *error = nil;
        id<MTLComputePipelineState> pipeline =
            [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"uses_math"] error:&error];
        check(pipeline != nil, [NSString stringWithFormat:@"uses_math pipeline (%@)", error.localizedDescription]);
        if (pipeline == nil) {
            return;
        }
        enum { kCount = 256 };
        float input[kCount];
        for (int i = 0; i < kCount; i++) {
            input[i] = (float)i * 0.05f - 6.0f;
        }
        id<MTLBuffer> data = [device newBufferWithBytes:input length:sizeof input options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> commandBuffer = [[device newCommandQueue] commandBuffer];
        id<MTLComputeCommandEncoder> encoder = [commandBuffer computeCommandEncoder];
        [encoder setComputePipelineState:pipeline];
        [encoder setBuffer:data offset:0 atIndex:0];
        [encoder dispatchThreads:MTLSizeMake(kCount, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
        [encoder endEncoding];
        [commandBuffer commit];
        [commandBuffer waitUntilCompleted];
        const float *out = data.contents;
        float worst = 0.0f;
        for (int i = 0; i < kCount; i++) {
            worst = fmaxf(worst, fabsf(out[i] - sinf(input[i])));
        }
        printf("  uses_math: %d values, worst |sin error| %.2e\n", kCount, worst);
        check(commandBuffer.status == MTLCommandBufferStatusCompleted && worst < 1e-3f, @"uses_math matches sinf");
    }
}

// 구조화 제어 흐름 커널(WI-16.002, converter/tests/fixtures/control.metal): 짧은 회로, 이른 반환, switch, 갈래 안의
// break·continue, 반복문 안의 return. 변환기의 재작성 결과가 번들·Venus에서도 CPU 기준값과 비트 단위로 같은지 본다.
static void testControlFlowKernels(id<MTLDevice> device, NSString *root)
{
    @autoreleasepool {
        NSString *file = [root stringByAppendingPathComponent:@"converter/tests/fixtures/control.metal"];
        NSString *source = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:NULL];
        NSError *error = nil;
        id<MTLLibrary> library = source != nil ? [device newLibraryWithSource:source options:nil error:&error] : nil;
        check(library != nil, [NSString stringWithFormat:@"control.metal library (%@)", error.localizedDescription]);
        if (library == nil) {
            return;
        }
        int32_t input[kControlInputCount];
        controlInput(input, 20261206u);
        id<MTLCommandQueue> queue = [device newCommandQueue];
        for (int k = 0; k < kControlKernelCount; k++) {
            NSString *name = @(kControlKernelNames[k]);
            error = nil;
            id<MTLComputePipelineState> pipeline =
                [device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&error];
            check(pipeline != nil, [NSString stringWithFormat:@"%@ pipeline (%@)", name, error.localizedDescription]);
            if (pipeline == nil) {
                continue;
            }
            int32_t expect[kControlOutputCount] = {0};
            controlReference(k, input, expect);
            id<MTLBuffer> inBuffer = sharedBuffer(device, input, sizeof input);
            id<MTLBuffer> outBuffer = sharedBuffer(device, NULL, sizeof expect);
            memset(outBuffer.contents, 0, sizeof expect);
            id<MTLCommandBuffer> commandBuffer = [queue commandBuffer];
            id<MTLComputeCommandEncoder> encoder = [commandBuffer computeCommandEncoder];
            [encoder setComputePipelineState:pipeline];
            [encoder setBuffer:inBuffer offset:0 atIndex:0];
            [encoder setBuffer:outBuffer offset:0 atIndex:1];
            [encoder dispatchThreads:MTLSizeMake(kControlInputCount, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
            [encoder endEncoding];
            const BOOL completed = commitAndWait(commandBuffer);
            const int32_t *out = outBuffer.contents;
            int bad = 0;
            for (int i = 0; i < kControlOutputCount; i++) {
                bad += out[i] == expect[i] ? 0 : 1;
            }
            check(completed && bad == 0, [NSString stringWithFormat:@"%@ matches the CPU reference (%d mismatches)", name, bad]);
        }
    }
}

// 작은 빈틈 버퍼 커널(WI-16.003, converter/tests/fixtures/gap.metal): 정수 수학, bool 변환, thread_index_in_threadgroup(uint·ushort),
// unpack·pack과 threadgroups_per_grid. gap_reference.h의 기준값과 비교한다(묶기는 바이트마다 ±1).
static void runGapKernel(id<MTLDevice> device, id<MTLCommandQueue> queue, id<MTLLibrary> library, NSString *name,
                         NSArray<id<MTLBuffer>> *buffers)
{
    NSError *error = nil;
    id<MTLComputePipelineState> pipeline =
        [device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&error];
    check(pipeline != nil, [NSString stringWithFormat:@"%@ pipeline (%@)", name, error.localizedDescription]);
    if (pipeline == nil) {
        return;
    }
    id<MTLCommandBuffer> commandBuffer = [queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [commandBuffer computeCommandEncoder];
    [encoder setComputePipelineState:pipeline];
    for (NSUInteger i = 0; i < buffers.count; i++) {
        [encoder setBuffer:buffers[i] offset:0 atIndex:i];
    }
    [encoder dispatchThreadgroups:MTLSizeMake(kGapCount / kGapThreadgroup, 1, 1) threadsPerThreadgroup:MTLSizeMake(kGapThreadgroup, 1, 1)];
    [encoder endEncoding];
    check(commitAndWait(commandBuffer), [NSString stringWithFormat:@"%@ completed", name]);
}

static void testGapKernels(id<MTLDevice> device, NSString *root)
{
    @autoreleasepool {
        NSString *file = [root stringByAppendingPathComponent:@"converter/tests/fixtures/gap.metal"];
        NSString *source = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:NULL];
        NSError *error = nil;
        id<MTLLibrary> library = source != nil ? [device newLibraryWithSource:source options:nil error:&error] : nil;
        check(library != nil, [NSString stringWithFormat:@"gap.metal library (%@)", error.localizedDescription]);
        if (library == nil) {
            return;
        }
        id<MTLCommandQueue> queue = [device newCommandQueue];
        int32_t ints[kGapCount];
        float floats[kGapCount];
        gapInput(ints, floats, 20261207u);
        id<MTLBuffer> intBuffer = sharedBuffer(device, ints, sizeof ints);
        id<MTLBuffer> floatBuffer = sharedBuffer(device, floats, sizeof floats);

        int32_t mathExpect[4 * kGapCount];
        gapIntegerMath(ints, mathExpect);
        id<MTLBuffer> mathOut = sharedBuffer(device, NULL, sizeof mathExpect);
        runGapKernel(device, queue, library, @"gap_integer_math", @[ intBuffer, mathOut ]);
        check(memcmp(mathOut.contents, mathExpect, sizeof mathExpect) == 0, @"gap_integer_math matches the CPU reference");

        int32_t boolExpect[kGapCount];
        gapBoolConvert(floats, ints, boolExpect);
        id<MTLBuffer> boolOut = sharedBuffer(device, NULL, sizeof boolExpect);
        runGapKernel(device, queue, library, @"gap_bool_convert", @[ floatBuffer, intBuffer, boolOut ]);
        check(memcmp(boolOut.contents, boolExpect, sizeof boolExpect) == 0, @"gap_bool_convert matches the CPU reference");

        uint32_t indexExpect[kGapCount];
        gapThreadIndex(indexExpect);
        for (NSString *name in @[ @"gap_thread_index", @"gap_thread_index_short" ]) {
            id<MTLBuffer> out = sharedBuffer(device, NULL, sizeof indexExpect);
            runGapKernel(device, queue, library, name, @[ out ]);
            check(memcmp(out.contents, indexExpect, sizeof indexExpect) == 0, [NSString stringWithFormat:@"%@ matches the CPU reference", name]);
        }

        uint32_t packInput[kGapCount];
        gapPackInput(packInput, 20261208u);
        float unpacked[4 * kGapCount];
        uint32_t packed[kGapCount];
        gapPackGrid(packInput, kGapCount / kGapThreadgroup, unpacked, packed);
        id<MTLBuffer> unpackedOut = sharedBuffer(device, NULL, sizeof unpacked);
        id<MTLBuffer> packedOut = sharedBuffer(device, NULL, sizeof packed);
        runGapKernel(device, queue, library, @"gap_pack_grid", @[ sharedBuffer(device, packInput, sizeof packInput), unpackedOut, packedOut ]);
        int bad = 0;
        const float *gotUnpacked = unpackedOut.contents;
        const uint32_t *gotPacked = packedOut.contents;
        for (int i = 0; i < 4 * kGapCount; i++) {
            bad += fabsf(gotUnpacked[i] - unpacked[i]) <= 1e-6f ? 0 : 1;
        }
        for (int i = 0; i < kGapCount; i++) {
            for (int c = 0; c < 4; c++) {
                const int got = (int8_t)((gotPacked[i] >> (8 * c)) & 0xFFu);
                const int want = (int8_t)((packed[i] >> (8 * c)) & 0xFFu);
                bad += abs(got - want) <= 1 ? 0 : 1;
            }
        }
        check(bad == 0, [NSString stringWithFormat:@"gap_pack_grid matches the CPU reference (%d mismatches)", bad]);
    }
}

// 함수 호출 인라인 버퍼 커널(WI-17.001, converter/tests/fixtures/call.metal): call_reference.h의 기준값과 비교한다.
static void testCallKernelsFrom(id<MTLDevice> device, NSString *root, NSString *fixture, NSArray<NSString *> *names,
                               void (*const *references)(const int32_t *, int32_t *))
{
    @autoreleasepool {
        NSString *file = [root stringByAppendingPathComponent:[@"converter/tests/fixtures/" stringByAppendingString:fixture]];
        NSString *source = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:NULL];
        NSError *error = nil;
        id<MTLLibrary> library = source != nil ? [device newLibraryWithSource:source options:nil error:&error] : nil;
        check(library != nil, [NSString stringWithFormat:@"%@ library (%@)", fixture, error.localizedDescription]);
        if (library == nil) {
            return;
        }
        id<MTLCommandQueue> queue = [device newCommandQueue];
        int32_t input[kCallCount];
        callInput(input, 20261209u);
        id<MTLBuffer> inBuffer = sharedBuffer(device, input, sizeof input);
        for (NSUInteger k = 0; k < names.count; k++) {
            int32_t expect[2 * kCallCount] = {0};
            references[k](input, expect);
            id<MTLBuffer> out = sharedBuffer(device, NULL, sizeof expect);
            memset(out.contents, 0, sizeof expect);
            runGapKernel(device, queue, library, names[k], @[ inBuffer, out ]);
            check(memcmp(out.contents, expect, sizeof expect) == 0,
                  [NSString stringWithFormat:@"%@ matches the CPU reference", names[k]]);
        }
    }
}

// 함수 호출(WI-17.001, call.metal)과 지역 변수(WI-17.002, local.metal) 버퍼 커널
static void testCallKernels(id<MTLDevice> device, NSString *root)
{
    void (*const callReferences[])(const int32_t *, int32_t *) = {callValue, callPointer};
    testCallKernelsFrom(device, root, @"call.metal", @[ @"call_value", @"call_pointer" ], callReferences);
    void (*const localReferences[])(const int32_t *, int32_t *) = {localReference, localArray, localStruct};
    testCallKernelsFrom(device, root, @"local.metal", @[ @"local_reference", @"local_array", @"local_struct" ], localReferences);
    // 원자 연산(WI-27.002): 출력은 0으로 시작하고 결과는 실행 순서와 관계없다
    void (*const atomicReferences[])(const int32_t *, int32_t *) = {atomicAddSub,  atomicMinMax,      atomicExchangeCas,
                                                                     atomicCounter, atomicThreadgroup, atomicFloatAdd};
    testCallKernelsFrom(device, root, @"atomic.metal",
                        @[ @"atomic_add_sub", @"atomic_min_max", @"atomic_exchange_cas", @"atomic_counter", @"atomic_threadgroup",
                           @"atomic_float_add" ],
                        atomicReferences);
    // SIMD 그룹·quad(WI-27.003): 기준값은 SIMD 폭 32 전제. 장치가 다른 폭이면 건너뛰지 않고 실패로 드러낸다
    void (*const simdReferences[])(const int32_t *, int32_t *) = {simdBuiltin, simdReduce,        simdBits, simdScan, simdMove,
                                                                   simdBroadcastFill, simdVote, simdQuad, simdBarrier};
    @autoreleasepool {
        // 파이프라인의 threadExecutionWidth가 기준값이 전제한 SIMD 폭(32)과 같아야 한다(번들이 subgroup 크기를 고정, WI-27.003)
        NSString *file = [root stringByAppendingPathComponent:@"converter/tests/fixtures/simd.metal"];
        NSString *source = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:NULL];
        NSError *error = nil;
        id<MTLLibrary> library = source != nil ? [device newLibraryWithSource:source options:nil error:&error] : nil;
        id<MTLComputePipelineState> pipeline =
            library != nil ? [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"simd_builtin"] error:&error]
                           : nil;
        check(pipeline != nil && pipeline.threadExecutionWidth == kSimdWidth,
              [NSString stringWithFormat:@"simd_builtin threadExecutionWidth %lu (want %d)", (unsigned long)pipeline.threadExecutionWidth,
                                         kSimdWidth]);
    }
    // 8·16비트 쓰기(WI-27.008)
    void (*const narrowReferences[])(const int32_t *, int32_t *) = {narrowBytes, narrowShorts, narrowVectors, narrowLocal,
                                                                     narrowThreadgroup};
    testCallKernelsFrom(device, root, @"narrow.metal",
                        @[ @"narrow_bytes", @"narrow_shorts", @"narrow_vectors", @"narrow_local", @"narrow_threadgroup" ],
                        narrowReferences);
    testCallKernelsFrom(device, root, @"simd.metal",
                        @[ @"simd_builtin", @"simd_reduce", @"simd_bits", @"simd_scan", @"simd_move", @"simd_broadcast_fill",
                           @"simd_vote", @"simd_quad", @"simd_barrier" ],
                        simdReferences);
}

static void testUnsupported(id<MTLDevice> device, NSString *root)
{
    @autoreleasepool {
        NSString *file = [root stringByAppendingPathComponent:@"converter/tests/fixtures/unsupported.metal"];
        NSString *source = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:NULL];
        NSError *error = nil;
        id<MTLLibrary> library = source != nil ? [device newLibraryWithSource:source options:nil error:&error] : nil;
        check(library != nil, [NSString stringWithFormat:@"unsupported.metal library (%@)", error.localizedDescription]);
        for (int k = 0; k < kUnsupportedCount && library != nil; k++) {
            id<MTLFunction> function = [library newFunctionWithName:kUnsupportedKernels[k]];
            NSError *pipelineError = nil;
            id<MTLComputePipelineState> pipeline = [device newComputePipelineStateWithFunction:function error:&pipelineError];
            printf("  %s: %s\n", kUnsupportedKernels[k].UTF8String, pipelineError.localizedDescription.UTF8String ?: "(no error)");
            check(pipeline == nil && [pipelineError.domain isEqualToString:MTLLibraryErrorDomain] &&
                      pipelineError.code == MTLLibraryErrorUnsupported && pipelineError.localizedDescription.length > 0,
                  [NSString stringWithFormat:@"%@: nil pipeline and MTLLibraryErrorUnsupported", kUnsupportedKernels[k]]);
        }
    }
}

// Metal 검증 레이어가 켜졌는지(WI-29.011). 켜져 있으면 일부러 잘못 쓰는 항목은 레이어가 프로세스를 끝내므로 건너뛴다.
static BOOL validationLayerIsOn(void)
{
    const char *value = getenv("MTL_DEBUG_LAYER");
    return value != NULL && strcmp(value, "0") != 0;
}

// 사용 오류는 명령 버퍼를 오류로 끝낸다(번들 설계, 결과가 틀린 채 성공으로 보이지 않게).
static void expectEncodingError(id<MTLCommandBuffer> commandBuffer, NSString *what)
{
    [commandBuffer commit];
    [commandBuffer waitUntilCompleted];
    check(commandBuffer.status == MTLCommandBufferStatusError && commandBuffer.error.code == MTLCommandBufferErrorInvalidResource,
          [NSString stringWithFormat:@"%@: command buffer error (status %ld)", what, (long)commandBuffer.status]);
}

static void testUsageErrors(id<MTLDevice> device, id<MTLCommandQueue> queue, id<MTLComputePipelineState> addArrays)
{
    @autoreleasepool {
        id<MTLBuffer> buffer = sharedBuffer(device, NULL, 4096);
        // 버퍼 하나가 빠짐
        id<MTLCommandBuffer> commandBuffer = [queue commandBuffer];
        id<MTLComputeCommandEncoder> encoder = [commandBuffer computeCommandEncoder];
        [encoder setComputePipelineState:addArrays];
        [encoder setBuffer:buffer offset:0 atIndex:0];
        [encoder setBuffer:buffer offset:0 atIndex:1];
        [encoder dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
        [encoder endEncoding];
        expectEncodingError(commandBuffer, @"missing buffer");
        // 나누어떨어지지 않는 dispatchThreads는 WI-29.010부터 오류가 아니다(값 비교는 mtlgrid)
        commandBuffer = [queue commandBuffer];
        encoder = [commandBuffer computeCommandEncoder];
        [encoder setComputePipelineState:addArrays];
        for (NSUInteger i = 0; i < 4; i++) {
            [encoder setBuffer:buffer offset:0 atIndex:i];
        }
        [encoder dispatchThreads:MTLSizeMake(100, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
        [encoder endEncoding];
        [commandBuffer commit];
        [commandBuffer waitUntilCompleted];
        check(commandBuffer.status == MTLCommandBufferStatusCompleted, @"non-uniform dispatchThreads completes");
        // threadgroup 크기가 상한을 넘음
        commandBuffer = [queue commandBuffer];
        encoder = [commandBuffer computeCommandEncoder];
        [encoder setComputePipelineState:addArrays];
        for (NSUInteger i = 0; i < 4; i++) {
            [encoder setBuffer:buffer offset:0 atIndex:i];
        }
        [encoder dispatchThreadgroups:MTLSizeMake(1, 1, 1)
                threadsPerThreadgroup:MTLSizeMake(addArrays.maxTotalThreadsPerThreadgroup + 1, 1, 1)];
        [encoder endEncoding];
        expectEncodingError(commandBuffer, @"threadgroup too large");
        // 파이프라인 없이 dispatch
        commandBuffer = [queue commandBuffer];
        encoder = [commandBuffer computeCommandEncoder];
        [encoder dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
        [encoder endEncoding];
        expectEncodingError(commandBuffer, @"no pipeline");
        // 오류 뒤에도 같은 큐가 정상 동작한다
        commandBuffer = [queue commandBuffer];
        encoder = [commandBuffer computeCommandEncoder];
        [encoder endEncoding];
        check(commitAndWait(commandBuffer), @"queue still works after encoding errors");
    }
}

// 비동기 생성과 descriptor 생성(maxTotalThreadsPerThreadgroup 제한).
static void testOtherCreationPaths(id<MTLDevice> device, id<MTLLibrary> library)
{
    @autoreleasepool {
        id<MTLFunction> function = [library newFunctionWithName:@"add_arrays"];
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block id<MTLComputePipelineState> asyncPipeline = nil;
        __block NSError *asyncError = nil;
        [device newComputePipelineStateWithFunction:function
                                  completionHandler:^(id<MTLComputePipelineState> pipeline, NSError *error) {
                                      asyncPipeline = pipeline;
                                      asyncError = error;
                                      dispatch_semaphore_signal(done);
                                  }];
        const long waited = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC));
        check(waited == 0 && asyncPipeline != nil && asyncError == nil, @"async pipeline creation");

        MTLComputePipelineDescriptor *descriptor = [[MTLComputePipelineDescriptor alloc] init];
        descriptor.computeFunction = function;
        descriptor.label = @"limited";
        descriptor.maxTotalThreadsPerThreadgroup = 64;
        NSError *error = nil;
        id<MTLComputePipelineState> limited = [device newComputePipelineStateWithDescriptor:descriptor
                                                                                    options:MTLPipelineOptionNone
                                                                                 reflection:NULL
                                                                                      error:&error];
        check(limited != nil && limited.maxTotalThreadsPerThreadgroup == 64 && [limited.label isEqualToString:@"limited"],
              @"descriptor pipeline with maxTotalThreadsPerThreadgroup 64 and label");
    }
}

#pragma mark - T-15

// 반복 수 n만큼 정수 계산을 되풀이하는 커널. 시간은 n에 비례한다.
static NSString *const kLongJobSource = @"#include <metal_stdlib>\n"
                                        @"using namespace metal;\n"
                                        @"kernel void spin(device uint *data [[buffer(0)]], constant uint &n [[buffer(1)]],\n"
                                        @"                 uint i [[thread_position_in_grid]]) {\n"
                                        @"    uint x = data[i];\n"
                                        @"    for (uint k = 0; k < n; ++k) { x = x * 1664525u + 1013904223u; }\n"
                                        @"    data[i] = x;\n"
                                        @"}\n";

static double runSpin(id<MTLCommandQueue> queue, id<MTLComputePipelineState> pipeline, id<MTLBuffer> data,
                      uint32_t iterations, id<MTLCommandBuffer> *outCommandBuffer)
{
    id<MTLCommandBuffer> commandBuffer = [queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [commandBuffer computeCommandEncoder];
    [encoder setComputePipelineState:pipeline];
    [encoder setBuffer:data offset:0 atIndex:0];
    [encoder setBytes:&iterations length:sizeof iterations atIndex:1];
    [encoder dispatchThreadgroups:MTLSizeMake(kLongJobThreads / kLongJobLocal, 1, 1)
            threadsPerThreadgroup:MTLSizeMake(kLongJobLocal, 1, 1)];
    [encoder endEncoding];
    NSDate *start = [NSDate date];
    [commandBuffer commit];
    [commandBuffer waitUntilCompleted];
    *outCommandBuffer = commandBuffer;
    return -start.timeIntervalSinceNow;
}

static int runLongJob(id<MTLDevice> device, double targetSeconds)
{
    id<MTLCommandQueue> queue = [device newCommandQueue];
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithSource:kLongJobSource options:nil error:&error];
    id<MTLComputePipelineState> pipeline =
        library != nil ? [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"spin"] error:&error] : nil;
    if (pipeline == nil) {
        printf("FAIL long job pipeline: %s\n", error.localizedDescription.UTF8String);
        return 1;
    }
    id<MTLBuffer> data = sharedBuffer(device, NULL, kLongJobThreads * sizeof(uint32_t));
    id<MTLCommandBuffer> commandBuffer = nil;
    const double calibration = runSpin(queue, pipeline, data, kCalibrationIterations, &commandBuffer);
    check(commandBuffer.status == MTLCommandBufferStatusCompleted, @"long job: calibration run completed");
    const double perIteration = calibration / kCalibrationIterations;
    const double wanted = targetSeconds / fmax(perIteration, 1e-12);
    const uint32_t iterations = (uint32_t)fmin(wanted, (double)UINT32_MAX);
    printf("calibration: %u iterations in %.3f s, long job %u iterations (about %.1f s)\n", kCalibrationIterations, calibration,
           iterations, iterations * perIteration);
    memset(data.contents, 0, data.length);
    const double seconds = runSpin(queue, pipeline, data, iterations, &commandBuffer);
    printf("long job: status=%ld seconds=%.2f error=%s\n", (long)commandBuffer.status, seconds,
           commandBuffer.error.localizedDescription.UTF8String ?: "(none)");
    const BOOL longJobLost =
        commandBuffer.status == MTLCommandBufferStatusError && commandBuffer.error.code == MTLCommandBufferErrorDeviceRemoved;
    // 모든 스레드가 0에서 시작하므로 기대값은 하나다.
    uint32_t expect = 0;
    for (uint32_t k = 0; k < iterations; k++) {
        expect = expect * 1664525u + 1013904223u;
    }
    const uint32_t *values = data.contents;
    uint32_t wrong = 0;
    for (uint32_t i = 0; i < kLongJobThreads; i++) {
        wrong += values[i] == expect ? 0 : 1;
    }
    printf("long job values: %u of %u differ from the CPU value\n", wrong, kLongJobThreads);
    id<MTLCommandBuffer> next = nil;
    runSpin(queue, pipeline, data, 1, &next);
    printf("next command buffer: status=%ld error=%s\n", (long)next.status, next.error.localizedDescription.UTF8String ?: "(none)");
    const BOOL nextLost = next.status == MTLCommandBufferStatusError && next.error.code == MTLCommandBufferErrorDeviceRemoved;
    check(longJobLost || nextLost, @"device loss after the long job is reported as MTLCommandBufferErrorDeviceRemoved (T-15)");
    printf("checks=%d failures=%d\n", (int)gChecks, (int)gFailures);
    return gFailures == 0 ? 0 : 1;
}

#pragma mark - main

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc < 2 || argc > 5) {
            fprintf(stderr, "사용: VVMETAL_ENABLE=1 mtlcompute <저장소> [반복 수 | --random <수> [씨앗] | --long-job <초>]\n");
            return 2;
        }
        NSString *root = @(argv[1]);
        id<MTLDevice> device = findDevice();
        if (device == nil) {
            fprintf(stderr, "%s 장치가 없습니다(VVMETAL_ENABLE=1, 번들 설치 확인)\n", kDeviceName);
            return 2;
        }
        if (argc == 4 && strcmp(argv[2], "--long-job") == 0) {
            const double seconds = strtod(argv[3], NULL);
            if (seconds <= 0) {
                fprintf(stderr, "--long-job 초는 0보다 커야 합니다\n");
                return 2;
            }
            return runLongJob(device, seconds);
        }
        if (argc >= 4 && strcmp(argv[2], "--random") == 0) {
            const long cases = strtol(argv[3], NULL, 10);
            const uint32_t seed = argc == 5 ? (uint32_t)strtoul(argv[4], NULL, 10) : kDefaultRandomSeed;
            if (cases < 1) {
                fprintf(stderr, "--random 수는 1 이상입니다\n");
                return 2;
            }
            NSArray *sets = @[ makePipelines(device, sourceLibraries(device, root), @"source"),
                               makePipelines(device, metallibLibraries(device, root), @"metallib") ];
            runRandomCases(device, sets, @[ @"source", @"metallib" ], cases, seed);
            printf("checks=%d failures=%d\n", (int)gChecks, (int)gFailures);
            return gFailures == 0 ? 0 : 1;
        }
        const long iterations = argc == 3 ? strtol(argv[2], NULL, 10) : 1;
        if (argc >= 4 || iterations < 1 || iterations > kMaxIterations) {
            fprintf(stderr, "반복 수는 1~%ld입니다\n", kMaxIterations);
            return 2;
        }
        NSDate *start = [NSDate date];
        for (long iteration = 0; iteration < iterations; iteration++) {
            @autoreleasepool {
                id<MTLCommandQueue> queue = [device newCommandQueue];
                NSArray<id<MTLLibrary>> *source = sourceLibraries(device, root);
                NSArray<id<MTLLibrary>> *metallib = metallibLibraries(device, root);
                NSArray *sourcePipelines = makePipelines(device, source, @"source");
                NSArray *metallibPipelines = makePipelines(device, metallib, @"metallib");
                for (int storage = 0; storage < 2; storage++) {
                    const Runner sourceRunner = {device, queue, sourcePipelines, @"source", storage == 1};
                    const Runner metallibRunner = {device, queue, metallibPipelines, @"metallib", storage == 1};
                    runReferenceKernels(&sourceRunner);
                    runReferenceKernels(&metallibRunner);
                }
                if (iteration == 0) {
                    runConcurrent(device, metallibPipelines, @"metallib");
                    testUnsupported(device, root);
                    testMathKernel(device, root);
                    testControlFlowKernels(device, root);
                    testGapKernels(device, root);
                    testCallKernels(device, root);
                    if (sourcePipelines[0] != [NSNull null]) {
                        if (!validationLayerIsOn()) {
                            testUsageErrors(device, queue, sourcePipelines[0]);
                        }
                    }
                    if (metallib.count > 0) {
                        testOtherCreationPaths(device, metallib[0]);
                    }
                }
            }
        }
        const double seconds = -start.timeIntervalSinceNow;
        usleep(200000);  // 처리기 큐가 마지막 기록을 해제하게 한다
        const long recordings = bundleCount("VVMetalLiveRecordingCount");
        const long commandBuffers = bundleCount("VVMetalLiveCommandBufferCount");
        const long pipelines = bundleCount("VVMetalLivePipelineCount");
        const long buffers = bundleCount("VVMetalLiveBufferCount");
        const long idleUploads = bundleCount("VVMetalIdleUploadChunkCount");
        const long fillPattern = buffers - idleUploads;  // blit의 정렬된 채우기만 써서 패턴 버퍼는 없어야 함
        printf("iterations=%ld seconds=%.2f\n", iterations, seconds);
        printf("live after tests: recordings=%ld commandBuffers=%ld pipelines=%ld buffers=%ld idleUploadChunks=%ld\n", recordings,
               commandBuffers, pipelines, buffers, idleUploads);
        check(recordings == 0 && commandBuffers == 0 && pipelines == 0 && fillPattern == 0 && idleUploads <= 8,
              @"no live recordings, command buffers, pipelines or buffers except idle upload chunks");
        printf("checks=%d failures=%d\n", (int)gChecks, (int)gFailures);
        return gFailures == 0 ? 0 : 1;
    }
}
