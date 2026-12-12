// mtlbuffer: 우리 Metal 장치의 MTLBuffer를 공개 Metal API로 시험한다 (WI-11.004, REQ-095).
//   1) 저장 방식(Shared·Managed·Private)별 생성, CPU 읽기·쓰기, 속성
//   2) 거절: 길이 0, 상한 초과, Private + 초기 데이터, 페이지 정렬이 아닌·Private NoCopy
//   2b) NoCopy 흉내(WI-20.003): contents가 사용자 포인터, GPU(blit·compute)가 사용자 메모리 내용을 읽음, 명령 버퍼 사이 CPU 쓰기가
//       다음 명령 버퍼에 보임, didModifyRange, 해제 때 deallocator 한 번
//   3) 생성·해제 반복 뒤 자원: 커널 VVRenderStats(blob·매핑·창 사용량)와 번들의 살아 있는 버퍼 수가 시작 값으로 돌아오는지
//   4) 창 몫이 거의 찼을 때 앞 명령 버퍼가 쥔 임시 버퍼를 기다려 다음 명령 버퍼를 제출하는지(WI-28.003)
// 사용: VVMETAL_ENABLE=1 mtlbuffer [반복 횟수]   (기본 1000)
// 종료 코드: 0 = 모든 검사 통과, 1 = 실패 있음, 2 = 장치 없음·사용법 오류.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <IOKit/IOKitLib.h>
#include <IOSurface/IOSurface.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static const char *const kDeviceName = "Virtio GPU";
static const char *const kBundleExecutable = "/Library/GPUBundles/VirtioMetal.bundle/Contents/MacOS/VirtioMetal";
static const long kDefaultIterations = 1000;
static const long kMaxIterations = 100000;
static const NSUInteger kSmallLength = 1u << 20;
static const NSUInteger kLargeSharedLength = 64u << 20;
static const NSUInteger kLargePrivateLength = 1u << 30;
// 해제한 blob이 커널 통계에 반영될 때까지 기다리는 시간. Venus는 해제를 비동기로 보내므로 바로 읽으면 앞의 값이 남는다.
static const useconds_t kSettleMicroseconds = 2000000;
static const NSUInteger kPageSize = 4096;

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

// VirtioGpuDevice는 registerService를 하지 않아(!registered) 매칭 검색으로 찾을 수 없다. 등록된 Metal 서비스
// (VVMetalAccelerator)의 부모가 VirtioGpuDevice다(kext/src/VVMetalAccelerator.cpp의 publish).
static io_service_t findVirtioGpuDevice(void)
{
    io_service_t accelerator = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("VVMetalAccelerator"));
    if (accelerator == IO_OBJECT_NULL) {
        return IO_OBJECT_NULL;
    }
    io_registry_entry_t parent = IO_OBJECT_NULL;
    const kern_return_t result = IORegistryEntryGetParentEntry(accelerator, kIOServicePlane, &parent);
    IOObjectRelease(accelerator);
    if (result != KERN_SUCCESS) {
        return IO_OBJECT_NULL;
    }
    if (!IOObjectConformsTo(parent, "VirtioGpuDevice")) {
        IOObjectRelease(parent);
        return IO_OBJECT_NULL;
    }
    return parent;
}

// 커널이 공개하는 렌더 통계에서 장치 수명과 무관하게 변하지 않아야 하는 부분(blob·매핑·창 사용량)만 남긴다.
static NSString *renderResourceStats(void)
{
    io_service_t service = findVirtioGpuDevice();
    if (service == IO_OBJECT_NULL) {
        return @"(no VirtioGpuDevice)";
    }
    CFTypeRef value = IORegistryEntryCreateCFProperty(service, CFSTR("VVRenderStats"), kCFAllocatorDefault, 0);
    IOObjectRelease(service);
    NSString *stats = CFBridgingRelease(value);
    if (![stats isKindOfClass:[NSString class]]) {
        return @"(no VVRenderStats)";
    }
    NSMutableArray<NSString *> *kept = [NSMutableArray array];
    for (NSString *field in [stats componentsSeparatedByString:@" "]) {
        if ([field hasPrefix:@"contexts="] || [field hasPrefix:@"blobs="] || [field hasPrefix:@"mapped="] ||
            [field hasPrefix:@"stuck="] || [field hasPrefix:@"window="]) {
            [kept addObject:field];
        }
    }
    return [kept componentsJoinedByString:@" "];
}

// 번들이 내보내는 쉬는 임시 버퍼 수(VVMetalIdleStagingBufferCount). 번들이 이미 로드돼 있을 때만 찾는다.
static long idleStagingCount(void)
{
    void *handle = dlopen(kBundleExecutable, RTLD_NOLOAD | RTLD_LAZY);
    long (*count)(void) = handle != NULL ? (long (*)(void))dlsym(handle, "VVMetalIdleStagingBufferCount") : NULL;
    return count != NULL ? count() : -1;
}

// 번들이 내보내는 살아 있는 버퍼 수(VVMetalLiveBufferCount). 번들이 이미 로드돼 있을 때만 찾는다.
static long liveBufferCount(void)
{
    void *handle = dlopen(kBundleExecutable, RTLD_NOLOAD | RTLD_LAZY);
    long (*count)(void) = handle != NULL ? (long (*)(void))dlsym(handle, "VVMetalLiveBufferCount") : NULL;
    return count != NULL ? count() : -1;
}

// 번들의 버퍼 메모리 풀을 비운다(VVMetalBufferPoolTrim, WI-26.004). 놓은 블록 수, 찾지 못하면 -1.
static long trimBufferPool(void)
{
    void *handle = dlopen(kBundleExecutable, RTLD_NOLOAD | RTLD_LAZY);
    NSUInteger (*trim)(void) = handle != NULL ? (NSUInteger (*)(void))dlsym(handle, "VVMetalBufferPoolTrim") : NULL;
    return trim != NULL ? (long)trim() : -1;
}

static void checkCPUAccess(id<MTLBuffer> buffer, const char *label)
{
    uint32_t *words = buffer.contents;
    char what[128];
    snprintf(what, sizeof what, "%s contents not NULL", label);
    check(words != NULL, what);
    if (words == NULL) {
        return;
    }
    const NSUInteger count = buffer.length / sizeof(uint32_t);
    for (NSUInteger i = 0; i < count; i++) {
        words[i] = (uint32_t)(i * 2654435761u);
    }
    BOOL same = YES;
    for (NSUInteger i = 0; i < count && same; i++) {
        same = words[i] == (uint32_t)(i * 2654435761u);
    }
    snprintf(what, sizeof what, "%s CPU write/read", label);
    check(same, what);
}

static void testStorageModes(id<MTLDevice> device)
{
    const struct {
        const char *name;
        MTLResourceOptions options;
        MTLStorageMode mode;
        BOOL cpu;
    } cases[] = {
        {"shared", MTLResourceStorageModeShared, MTLStorageModeShared, YES},
        {"managed", MTLResourceStorageModeManaged, MTLStorageModeManaged, YES},
        {"private", MTLResourceStorageModePrivate, MTLStorageModePrivate, NO},
    };
    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        @autoreleasepool {
            id<MTLBuffer> buffer = [device newBufferWithLength:kSmallLength options:cases[i].options];
            char what[128];
            snprintf(what, sizeof what, "%s created", cases[i].name);
            check(buffer != nil, what);
            if (buffer == nil) {
                continue;
            }
            snprintf(what, sizeof what, "%s length/storageMode/device", cases[i].name);
            check(buffer.length == kSmallLength && buffer.storageMode == cases[i].mode && buffer.device == device, what);
            snprintf(what, sizeof what, "%s allocatedSize >= length", cases[i].name);
            check(buffer.allocatedSize >= kSmallLength, what);
            if (cases[i].cpu) {
                checkCPUAccess(buffer, cases[i].name);
                [buffer didModifyRange:NSMakeRange(0, kSmallLength)];
            } else {
                snprintf(what, sizeof what, "%s contents is NULL", cases[i].name);
                check(buffer.contents == NULL, what);
            }
            buffer.label = @"mtlbuffer";
            check([buffer.label isEqualToString:@"mtlbuffer"], "label round trip");
            printf("%s: length=%lu allocatedSize=%lu\n", cases[i].name, (unsigned long)buffer.length,
                   (unsigned long)buffer.allocatedSize);
        }
    }
    @autoreleasepool {
        uint8_t bytes[4096];
        for (size_t i = 0; i < sizeof bytes; i++) {
            bytes[i] = (uint8_t)(i * 7 + 3);
        }
        id<MTLBuffer> copy = [device newBufferWithBytes:bytes length:sizeof bytes options:MTLResourceStorageModeShared];
        check(copy != nil && memcmp(copy.contents, bytes, sizeof bytes) == 0, "newBufferWithBytes copies bytes");
        id<MTLBuffer> large = [device newBufferWithLength:kLargeSharedLength options:MTLResourceStorageModeShared];
        check(large != nil, "64 MiB shared created");
        if (large != nil) {
            checkCPUAccess(large, "64 MiB shared");
        }
        id<MTLBuffer> huge = [device newBufferWithLength:kLargePrivateLength options:MTLResourceStorageModePrivate];
        check(huge != nil, "1 GiB private created");
    }
}

static void testRefusals(id<MTLDevice> device)
{
    @autoreleasepool {
        uint8_t byte = 0;
        check([device newBufferWithLength:0 options:MTLResourceStorageModeShared] == nil, "length 0 refused");
        check([device newBufferWithLength:device.maxBufferLength + 1 options:MTLResourceStorageModePrivate] == nil,
              "maxBufferLength + 1 refused");
        check([device newBufferWithBytes:&byte length:1 options:MTLResourceStorageModePrivate] == nil,
              "private with initial bytes refused");
        void *page = NULL;
        if (posix_memalign(&page, kPageSize, 2 * kPageSize) == 0) {
            check([device newBufferWithBytesNoCopy:(uint8_t *)page + 16 length:kPageSize options:MTLResourceStorageModeShared
                                       deallocator:nil] == nil,
                  "NoCopy with a pointer that is not page-aligned refused");
            check([device newBufferWithBytesNoCopy:page length:kPageSize options:MTLResourceStorageModePrivate deallocator:nil] == nil,
                  "NoCopy with private storage refused");
            free(page);
        }
    }
}

#pragma mark NoCopy 흉내 (WI-20.003)

static NSString *const kCopyKernel = @"#include <metal_stdlib>\nusing namespace metal;\n"
                                      "kernel void copy_words(device const uint *in [[buffer(0)]], device uint *out [[buffer(1)]],\n"
                                      "                       uint gid [[thread_position_in_grid]]) { out[gid] = in[gid] ^ 0x5a5a5a5au; }\n";

static void fillWords(uint32_t *words, NSUInteger count, uint32_t seed)
{
    for (NSUInteger i = 0; i < count; i++) {
        words[i] = (uint32_t)(i * 2654435761u) ^ seed;
    }
}

// blit으로 NoCopy 버퍼 전체를 Shared 버퍼로 복사해 사용자 메모리와 같은지 본다.
static BOOL blitMatches(id<MTLCommandQueue> queue, id<MTLBuffer> source, id<MTLBuffer> target, const void *expected, NSUInteger length)
{
    memset(target.contents, 0, length);
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
    [blit copyFromBuffer:source sourceOffset:0 toBuffer:target destinationOffset:0 size:length];
    [blit endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    return cb.status == MTLCommandBufferStatusCompleted && memcmp(target.contents, expected, length) == 0;
}

static void testNoCopy(id<MTLDevice> device)
{
    const NSUInteger length = 3 * kPageSize, words = length / 4;
    void *memory = NULL;
    if (posix_memalign(&memory, kPageSize, length) != 0) {
        check(NO, "NoCopy: page-aligned memory");
        return;
    }
    __block int deallocated = 0;
    __block void *deallocatedPointer = NULL;
    @autoreleasepool {
        id<MTLCommandQueue> queue = [device newCommandQueue];
        id<MTLBuffer> target = [device newBufferWithLength:length options:MTLResourceStorageModeShared];
        fillWords(memory, words, 0x1234u);
        id<MTLBuffer> buffer = [device newBufferWithBytesNoCopy:memory length:length options:MTLResourceStorageModeManaged
                                                    deallocator:^(void *pointer, NSUInteger size) {
                                                        deallocated++;
                                                        deallocatedPointer = pointer;
                                                        (void)size;
                                                    }];
        check(buffer != nil, "NoCopy: managed buffer created");
        if (buffer != nil) {
            check(buffer.contents == memory && buffer.length == length, "NoCopy: contents is the caller's pointer");
            check(blitMatches(queue, buffer, target, memory, length), "NoCopy: blit reads the caller's memory");
            // 명령 버퍼 사이 CPU 쓰기는 다음 명령 버퍼에 보인다
            fillWords(memory, words, 0xbeefu);
            check(blitMatches(queue, buffer, target, memory, length), "NoCopy: CPU writes between command buffers are seen");
            // didModifyRange 뒤에도 같다
            ((uint32_t *)memory)[7] = 0xdeadbeefu;
            [buffer didModifyRange:NSMakeRange(28, 4)];
            check(blitMatches(queue, buffer, target, memory, length), "NoCopy: didModifyRange");
            // compute 입력
            NSError *error = nil;
            id<MTLLibrary> library = [device newLibraryWithSource:kCopyKernel options:nil error:&error];
            id<MTLComputePipelineState> pipeline =
                [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"copy_words"] error:&error];
            check(pipeline != nil, "NoCopy: compute pipeline created");
            if (pipeline != nil) {
                fillWords(memory, words, 0x777u);
                id<MTLCommandBuffer> cb = [queue commandBuffer];
                id<MTLComputeCommandEncoder> compute = [cb computeCommandEncoder];
                [compute setComputePipelineState:pipeline];
                [compute setBuffer:buffer offset:0 atIndex:0];
                [compute setBuffer:target offset:0 atIndex:1];
                [compute dispatchThreads:MTLSizeMake(words, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
                [compute endEncoding];
                [cb commit];
                [cb waitUntilCompleted];
                BOOL same = cb.status == MTLCommandBufferStatusCompleted;
                for (NSUInteger i = 0; same && i < words; i++) {
                    same = ((const uint32_t *)target.contents)[i] == (((const uint32_t *)memory)[i] ^ 0x5a5a5a5au);
                }
                check(same, "NoCopy: compute kernel reads the caller's memory");
            }
            check(deallocated == 0, "NoCopy: deallocator not called while the buffer lives");
        }
    }
    usleep(200000);  // 완료 스레드가 기록을 놓게 한다
    check(deallocated == 1 && deallocatedPointer == memory, "NoCopy: deallocator called once with the pointer after release");
    check(liveBufferCount() == 0, "NoCopy: no live buffers left");
    free(memory);
}

static NSString *settledStats(const char *label)
{
    usleep(kSettleMicroseconds);
    NSString *stats = renderResourceStats();
    printf("stats %-14s %s live=%ld\n", label, stats.UTF8String, liveBufferCount());
    return stats;
}

// 버퍼 메모리 재사용(WI-26.004): 같은 크기의 Shared 버퍼를 놓고 다시 만들면 풀의 메모리를 다시 쓴다. 앞 버퍼의 내용이
// 보이지 않고 0이어야 한다(새 버퍼처럼).
static void testPoolReuseIsZeroed(id<MTLDevice> device)
{
    const NSUInteger length = 256 * 1024;
    @autoreleasepool {
        id<MTLBuffer> first = [device newBufferWithLength:length options:MTLResourceStorageModeShared];
        check(first != nil, "pool: first buffer created");
        memset(first.contents, 0xab, length);
    }
    BOOL zero = YES;
    @autoreleasepool {
        id<MTLBuffer> second = [device newBufferWithLength:length options:MTLResourceStorageModeShared];
        check(second != nil, "pool: second buffer created");
        const uint8_t *bytes = second.contents;
        for (NSUInteger i = 0; zero && i < length; i++) {
            zero = bytes[i] == 0;
        }
    }
    check(zero, "pool: a reused buffer starts zeroed");
}

static void testChurn(id<MTLDevice> device, long iterations, NSString *baseline)
{
    const long liveBefore = liveBufferCount();
    const NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
    long created = 0;
    for (long i = 0; i < iterations; i++) {
        @autoreleasepool {
            const NSUInteger length = (NSUInteger)4096 << (i % 9);  // 4 KiB ~ 1 MiB
            const MTLResourceOptions options = (i % 2 == 0) ? MTLResourceStorageModePrivate : MTLResourceStorageModeShared;
            id<MTLBuffer> buffer = [device newBufferWithLength:length options:options];
            created += buffer != nil;
        }
    }
    const NSTimeInterval seconds = NSProcessInfo.processInfo.systemUptime - start;
    printf("churn: iterations=%ld created=%ld seconds=%.1f\n", iterations, created, seconds);
    // 번들은 해제한 Shared 버퍼의 메모리를 풀에 두었다 다시 쓴다(WI-26.004). 풀을 비우면 모두 돌아와야 한다.
    const long trimmed = trimBufferPool();
    printf("churn: pooled blocks released=%ld\n", trimmed);
    check(trimmed >= 0, "churn: bundle exports VVMetalBufferPoolTrim");
    NSString *after = settledStats("after churn");
    const long liveAfter = liveBufferCount();
    check(created == iterations, "churn: every buffer created");
    // 기준은 장치를 만든 직후(버퍼 시험 전)의 값이다.
    check([baseline isEqualToString:after], "churn: render resources back to baseline");
    check(liveBefore == liveAfter && liveAfter == 0, "churn: no live buffers left");
}

// 호스트 창 몫과 쉬는 임시 버퍼(WI-24.001, METAL-ANALYSIS MA-94). 커널은 컨텍스트마다 매핑한 blob을 호스트 창의 몫까지만
// 허락한다. 큰 텍스처의 CPU 복사로 장치의 임시 버퍼 풀에 큰 버퍼를 쉬게 둔 뒤 Shared 버퍼를 몫이 찰 때까지 만들면, 쉬는
// 임시 버퍼가 몫을 차지해 버퍼가 일찍 모자란다. 번들은 매핑이 실패하면 쉬는 임시 버퍼를 내놓고 다시 만들어야 한다.
static void fillStagingPool(id<MTLDevice> device)
{
    // 4096×2048·2048×2048·2048×1024 RGBA8: 임시 버퍼 32·16·8 MiB(합 56 MiB, 풀 상한 80 MiB 안)
    const NSUInteger sizes[][2] = {{4096, 2048}, {2048, 2048}, {2048, 1024}};
    for (size_t i = 0; i < sizeof sizes / sizeof sizes[0]; i++) {
        @autoreleasepool {
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                         width:sizes[i][0]
                                                                                        height:sizes[i][1]
                                                                                     mipmapped:NO];
            d.storageMode = MTLStorageModeShared;
            id<MTLTexture> texture = [device newTextureWithDescriptor:d];
            NSMutableData *bytes = [NSMutableData dataWithLength:sizes[i][0] * sizes[i][1] * 4];
            [texture replaceRegion:MTLRegionMake2D(0, 0, sizes[i][0], sizes[i][1]) mipmapLevel:0 withBytes:bytes.bytes
                       bytesPerRow:sizes[i][0] * 4];
        }
    }
}

static void testWindowPressure(id<MTLDevice> device)
{
    enum { kPieceMiB = 8, kMaxPieces = 24, kExpectedPieces = 13 };
    fillStagingPool(device);
    printf("window pressure: staging filled, %s\n", renderResourceStats().UTF8String);
    NSMutableArray<id<MTLBuffer>> *pieces = [NSMutableArray array];
    @autoreleasepool {
        for (int i = 0; i < kMaxPieces; i++) {
            id<MTLBuffer> piece = [device newBufferWithLength:(NSUInteger)kPieceMiB << 20 options:MTLResourceStorageModeShared];
            if (piece == nil) {
                break;
            }
            memset(piece.contents, i, piece.length);
            [pieces addObject:piece];
        }
    }
    printf("window pressure: %lu Shared buffers of %d MiB, %s idle staging=%ld\n", (unsigned long)pieces.count, kPieceMiB,
           renderResourceStats().UTF8String, idleStagingCount());
    // 몫(호스트 창 256 MiB의 절반 = 128 MiB)에서 장치의 다른 매핑(링, 업로드 버퍼 등)을 뺀 만큼은 만들어져야 한다.
    // 쉬는 임시 버퍼를 내놓지 않던 번들은 10개(80 MiB)에서 멈췄고, 고친 번들은 14개였다(WI-24.001). 다른 매핑의 차이를
    // 생각해 하나 적게 본다.
    check(pieces.count >= kExpectedPieces, "window pressure: Shared buffers fill the window quota");
    check(idleStagingCount() == 0, "window pressure: idle staging buffers released when the quota ran out");
    [pieces removeAllObjects];
}

// 앞 명령 버퍼가 쥔 임시 버퍼(WI-28.003, METAL-ANALYSIS MA-115). 창 몫이 거의 찬 상태에서 IOSurface 텍스처를 쓰는 명령
// 버퍼 둘을 잇달아 커밋한다. 첫째의 완료 처리기를 붙잡아 그 임시 버퍼(16 MiB)가 둘째를 인코딩할 때 아직 돌아오지 않게 한다.
// 남은 자리는 임시 버퍼 하나 몫이라 둘째는 첫째가 끝나 버퍼가 돌아와야 만들 수 있다. 번들이 기다리지 않으면 둘째는
// 제출되지 않고(오류) 끝난다.
static id<MTLTexture> surfaceTexture(id<MTLDevice> device, NSUInteger side, uint32_t fill)
{
    NSDictionary *properties = @{
        (id)kIOSurfaceWidth : @(side),
        (id)kIOSurfaceHeight : @(side),
        (id)kIOSurfaceBytesPerElement : @4,
        (id)kIOSurfacePixelFormat : @((uint32_t)'BGRA'),
    };
    IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)properties);
    if (surface == NULL) {
        return nil;
    }
    IOSurfaceLock(surface, 0, NULL);
    uint32_t *pixels = IOSurfaceGetBaseAddress(surface);
    const size_t rowWords = IOSurfaceGetBytesPerRow(surface) / 4;
    for (size_t i = 0; i < rowWords * side; i++) {
        pixels[i] = fill;
    }
    IOSurfaceUnlock(surface, 0, NULL);
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                 width:side
                                                                                height:side
                                                                             mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> texture = [device newTextureWithDescriptor:d iosurface:surface plane:0];
    CFRelease(surface);
    return texture;
}

static void testInFlightStaging(id<MTLDevice> device)
{
    enum { kSide = 2048, kPieceMiB = 8, kMaxPieces = 40, kRoomPieces = 3 };
    const useconds_t kHoldMicroseconds = 300000;
    id<MTLCommandQueue> queue = [device newCommandQueue];
    id<MTLTexture> first = surfaceTexture(device, kSide, 0xff102030u);
    id<MTLTexture> second = surfaceTexture(device, kSide, 0xff405060u);
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                 width:kSide
                                                                                height:kSide
                                                                             mipmapped:NO];
    d.storageMode = MTLStorageModePrivate;
    id<MTLTexture> target = [device newTextureWithDescriptor:d];
    check(queue != nil && first != nil && second != nil && target != nil, "in-flight staging: objects created");
    if (queue == nil || first == nil || second == nil || target == nil) {
        return;
    }
    // 창 몫을 채운 뒤 임시 버퍼 하나(16 MiB)만 들어갈 자리(24 MiB)를 남긴다.
    NSMutableArray<id<MTLBuffer>> *pieces = [NSMutableArray array];
    @autoreleasepool {
        for (int i = 0; i < kMaxPieces; i++) {
            id<MTLBuffer> piece = [device newBufferWithLength:(NSUInteger)kPieceMiB << 20 options:MTLResourceStorageModeShared];
            if (piece == nil) {
                break;
            }
            [pieces addObject:piece];
        }
    }
    for (int i = 0; i < kRoomPieces && pieces.count > 0; i++) {
        [pieces removeLastObject];
    }
    printf("in-flight staging: %lu Shared buffers of %d MiB kept, %s idle staging=%ld\n", (unsigned long)pieces.count,
           kPieceMiB, renderResourceStats().UTF8String, idleStagingCount());
    const MTLOrigin origin = MTLOriginMake(0, 0, 0);
    const MTLSize size = MTLSizeMake(kSide, kSide, 1);
    id<MTLCommandBuffer> held = [queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [held blitCommandEncoder];
    [blit copyFromTexture:first sourceSlice:0 sourceLevel:0 sourceOrigin:origin sourceSize:size toTexture:target
         destinationSlice:0 destinationLevel:0 destinationOrigin:origin];
    [blit endEncoding];
    [held addCompletedHandler:^(id<MTLCommandBuffer> buffer) {
        (void)buffer;
        usleep(kHoldMicroseconds);  // 완료 처리를 붙잡아 임시 버퍼가 풀에 늦게 돌아오게 한다
    }];
    [held commit];
    id<MTLCommandBuffer> next = [queue commandBuffer];
    blit = [next blitCommandEncoder];
    [blit copyFromTexture:second sourceSlice:0 sourceLevel:0 sourceOrigin:origin sourceSize:size toTexture:target
         destinationSlice:0 destinationLevel:0 destinationOrigin:origin];
    [blit endEncoding];
    [next commit];
    [next waitUntilCompleted];
    [held waitUntilCompleted];
    if (next.error != nil) {
        printf("in-flight staging: second command buffer error: %s\n", next.error.localizedDescription.UTF8String);
    }
    check(held.status == MTLCommandBufferStatusCompleted, "in-flight staging: first command buffer completed");
    check(next.status == MTLCommandBufferStatusCompleted && next.error == nil,
          "in-flight staging: second command buffer waits for the first one's staging buffer");
    [pieces removeAllObjects];
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        const long iterations = argc > 1 ? strtol(argv[1], NULL, 10) : kDefaultIterations;
        if (argc > 2 || iterations < 0 || iterations > kMaxIterations) {
            fprintf(stderr, "사용: VVMETAL_ENABLE=1 mtlbuffer [반복 횟수 0~%ld]\n", kMaxIterations);
            return 2;
        }
        id<MTLDevice> device = findDevice();
        if (device == nil) {
            fprintf(stderr, "%s 장치가 없습니다(VVMETAL_ENABLE=1, 번들 설치 확인)\n", kDeviceName);
            return 2;
        }
        printf("device=%s class=%s maxBufferLength=%lu\n", device.name.UTF8String,
               NSStringFromClass([(id)device class]).UTF8String, (unsigned long)device.maxBufferLength);
        NSString *baseline = settledStats("baseline");
        testStorageModes(device);
        testRefusals(device);
        testPoolReuseIsZeroed(device);
        settledStats("after modes");
        if (iterations > 0) {
            testChurn(device, iterations, baseline);
        }
        // 명령 버퍼를 쓰므로 장치의 임시 버퍼 풀이 생겨 커널 자원 기준이 바뀐다. 그래서 churn 비교 뒤에 한다.
        testNoCopy(device);
        testWindowPressure(device);
        testInFlightStaging(device);
        printf("checks=%d failures=%d\n", gChecks, gFailures);
        return gFailures == 0 ? 0 : 1;
    }
}
