// mtlstate: 샘플러·깊이 스텐실 상태 객체를 시험한다 (WI-15.002, METAL-DESIGN §10).
// WindowServer 합성기가 만드는 서술자(MA-58)와 그 밖의 조합이 객체가 되는지, Vulkan으로 옮길 수 없는 조합이 nil인지,
// 깊이 스텐실 SPI 값(readsDepth 등)이 서술자와 맞는지, 많이 만들고 해제해도 실패하지 않고 번들에 살아 있는 샘플러가
// 남지 않는지 본다. 실제 표본 결과는 WI-15.006에서 본다.
// Venus는 vkCreateSampler를 응답 없이 보내고 maxSamplerAllocationCount(65536)를 넘어도 실패하지 않는다(70000개 보유로
// 확인, WI-15.002). 그래서 호스트 쪽 해제는 이 도구로 판단하지 못하고, 호스트의 렌더 서버 컨텍스트 프로세스 메모리로
// 따로 확인한다(METAL-ANALYSIS MA-59).
//
// 사용: VVMETAL_ENABLE=1 mtlstate [반복 수]   (기본 70000, 설치한 번들로 시험)
// 종료 코드: 0 = 모든 검사 통과, 1 = 실패 있음, 2 = 장치 없음·사용법 오류.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <dlfcn.h>
#include <float.h>
#include <objc/message.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const char *const kDeviceName = "Virtio GPU";
static const char *const kBundleExecutable = "/Library/GPUBundles/VirtioMetal.bundle/Contents/MacOS/VirtioMetal";
// Venus 장치의 maxSamplerAllocationCount(65536, vulkaninfo)보다 많게. Venus가 한도를 지키지 않으므로 해제 확인은 아니다.
static const long kDefaultIterations = 70000;
static const long kMaxIterations = 1000000;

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

static long bundleCount(const char *symbol)
{
    void *handle = dlopen(kBundleExecutable, RTLD_NOLOAD | RTLD_LAZY);
    long (*count)(void) = handle != NULL ? (long (*)(void))dlsym(handle, symbol) : NULL;
    return count != NULL ? count() : -1;
}

// SPI 메서드(MTLDepthStencilStateSPI, 런타임 메타데이터로 확인)를 부른다. 없으면 -1.
static int spiBool(id object, const char *name)
{
    SEL selector = sel_registerName(name);
    if (![object respondsToSelector:selector]) {
        return -1;
    }
    return ((BOOL(*)(id, SEL))objc_msgSend)(object, selector) ? 1 : 0;
}

static MTLSamplerDescriptor *samplerDescriptor(MTLSamplerMinMagFilter filter, MTLSamplerMipFilter mip, NSUInteger anisotropy,
                                               BOOL normalized)
{
    MTLSamplerDescriptor *d = [MTLSamplerDescriptor new];
    d.minFilter = filter;
    d.magFilter = filter;
    d.mipFilter = mip;
    d.maxAnisotropy = anisotropy;
    d.normalizedCoordinates = normalized;
    d.lodMinClamp = 0.0f;
    d.lodMaxClamp = FLT_MAX;
    return d;
}

static void expectSampler(id<MTLDevice> device, MTLSamplerDescriptor *d, BOOL created, NSString *what)
{
    id<MTLSamplerState> sampler = [device newSamplerStateWithDescriptor:d];
    check((sampler != nil) == created, [NSString stringWithFormat:@"sampler %@ %s", what, created ? "created" : "rejected"]);
    if (sampler != nil) {
        check(sampler.device == device, [NSString stringWithFormat:@"sampler %@ device", what]);
        check(d.label == nil || [sampler.label isEqualToString:d.label], [NSString stringWithFormat:@"sampler %@ label", what]);
    }
}

// MA-58: WindowServer 합성기가 만드는 샘플러 5종
static void testWindowServerSamplers(id<MTLDevice> device)
{
    const struct {
        MTLSamplerMinMagFilter filter;
        MTLSamplerMipFilter mip;
        NSUInteger anisotropy;
        BOOL normalized;
    } kinds[] = {
        {MTLSamplerMinMagFilterNearest, MTLSamplerMipFilterNotMipmapped, 1, NO},
        {MTLSamplerMinMagFilterLinear, MTLSamplerMipFilterNotMipmapped, 1, NO},
        {MTLSamplerMinMagFilterNearest, MTLSamplerMipFilterNotMipmapped, 1, YES},
        {MTLSamplerMinMagFilterLinear, MTLSamplerMipFilterNotMipmapped, 1, YES},
        {MTLSamplerMinMagFilterLinear, MTLSamplerMipFilterLinear, 8, YES},
    };
    for (size_t i = 0; i < sizeof kinds / sizeof kinds[0]; i++) {
        MTLSamplerDescriptor *d = samplerDescriptor(kinds[i].filter, kinds[i].mip, kinds[i].anisotropy, kinds[i].normalized);
        d.label = [NSString stringWithFormat:@"ws%zu", i];
        expectSampler(device, d, YES, [NSString stringWithFormat:@"WindowServer kind %zu", i]);
        id<MTLSamplerState> sampler = [device newSamplerStateWithDescriptor:d];
        check([sampler respondsToSelector:@selector(gpuResourceID)] && sampler.gpuResourceID._impl != 0,
              [NSString stringWithFormat:@"sampler ws%zu gpuResourceID", i]);
    }
}

static void testSamplerCombinations(id<MTLDevice> device)
{
    const MTLSamplerAddressMode modes[] = {
        MTLSamplerAddressModeClampToEdge, MTLSamplerAddressModeMirrorClampToEdge, MTLSamplerAddressModeRepeat,
        MTLSamplerAddressModeMirrorRepeat, MTLSamplerAddressModeClampToZero,    MTLSamplerAddressModeClampToBorderColor,
    };
    for (size_t m = 0; m < sizeof modes / sizeof modes[0]; m++) {
        for (int filter = 0; filter < 2; filter++) {
            for (int mip = 0; mip < 3; mip++) {
                MTLSamplerDescriptor *d = samplerDescriptor((MTLSamplerMinMagFilter)filter, (MTLSamplerMipFilter)mip, 1, YES);
                d.sAddressMode = modes[m];
                d.tAddressMode = modes[m];
                d.rAddressMode = modes[m];
                expectSampler(device, d, YES, [NSString stringWithFormat:@"address=%zu filter=%d mip=%d", m, filter, mip]);
            }
        }
    }
    for (NSUInteger border = 0; border < 3; border++) {
        MTLSamplerDescriptor *d = samplerDescriptor(MTLSamplerMinMagFilterLinear, MTLSamplerMipFilterNotMipmapped, 1, YES);
        d.sAddressMode = d.tAddressMode = d.rAddressMode = MTLSamplerAddressModeClampToBorderColor;
        d.borderColor = (MTLSamplerBorderColor)border;
        expectSampler(device, d, YES, [NSString stringWithFormat:@"border=%lu", (unsigned long)border]);
    }
    for (NSUInteger compare = 0; compare < 8; compare++) {
        MTLSamplerDescriptor *d = samplerDescriptor(MTLSamplerMinMagFilterLinear, MTLSamplerMipFilterNearest, 1, YES);
        d.compareFunction = (MTLCompareFunction)compare;
        expectSampler(device, d, YES, [NSString stringWithFormat:@"compare=%lu", (unsigned long)compare]);
    }
    const NSUInteger anisotropies[] = {1, 2, 4, 16};
    for (size_t i = 0; i < sizeof anisotropies / sizeof anisotropies[0]; i++) {
        MTLSamplerDescriptor *d = samplerDescriptor(MTLSamplerMinMagFilterLinear, MTLSamplerMipFilterLinear, anisotropies[i], YES);
        expectSampler(device, d, YES, [NSString stringWithFormat:@"anisotropy=%lu", (unsigned long)anisotropies[i]]);
    }
    MTLSamplerDescriptor *lod = samplerDescriptor(MTLSamplerMinMagFilterLinear, MTLSamplerMipFilterLinear, 1, YES);
    lod.lodMinClamp = 1.0f;
    lod.lodMaxClamp = 4.0f;
    expectSampler(device, lod, YES, @"lod 1..4");
    MTLSamplerDescriptor *pixelBorder = samplerDescriptor(MTLSamplerMinMagFilterNearest, MTLSamplerMipFilterNotMipmapped, 1, NO);
    pixelBorder.sAddressMode = pixelBorder.tAddressMode = MTLSamplerAddressModeClampToZero;
    expectSampler(device, pixelBorder, YES, @"pixel coordinates with clampToZero");
    expectSampler(device, [MTLSamplerDescriptor new], YES, @"default descriptor");
}

// Vulkan으로 옮길 수 없는 조합: nil이어야 한다(조용히 바꾸지 않음).
static void testSamplerRejections(id<MTLDevice> device)
{
    MTLSamplerDescriptor *d = samplerDescriptor(MTLSamplerMinMagFilterLinear, MTLSamplerMipFilterNotMipmapped, 1, NO);
    d.sAddressMode = MTLSamplerAddressModeRepeat;
    expectSampler(device, d, NO, @"pixel coordinates with repeat");

    d = samplerDescriptor(MTLSamplerMinMagFilterLinear, MTLSamplerMipFilterLinear, 1, NO);
    expectSampler(device, d, NO, @"pixel coordinates with mipmaps");

    d = samplerDescriptor(MTLSamplerMinMagFilterLinear, MTLSamplerMipFilterNotMipmapped, 1, NO);
    d.minFilter = MTLSamplerMinMagFilterNearest;
    expectSampler(device, d, NO, @"pixel coordinates with different min/mag filters");

    d = samplerDescriptor(MTLSamplerMinMagFilterLinear, MTLSamplerMipFilterNotMipmapped, 4, NO);
    expectSampler(device, d, NO, @"pixel coordinates with anisotropy");

    d = samplerDescriptor(MTLSamplerMinMagFilterLinear, MTLSamplerMipFilterLinear, 1, YES);
    d.lodMinClamp = 4.0f;
    d.lodMaxClamp = 1.0f;
    expectSampler(device, d, NO, @"lod min above max");

    d = samplerDescriptor(MTLSamplerMinMagFilterLinear, MTLSamplerMipFilterNotMipmapped, 1, YES);
    d.sAddressMode = MTLSamplerAddressModeClampToZero;
    d.tAddressMode = MTLSamplerAddressModeClampToBorderColor;
    d.borderColor = MTLSamplerBorderColorOpaqueWhite;
    expectSampler(device, d, NO, @"clampToZero with opaque white border");

    // 범위 밖 열거 값. 서술자가 값을 그대로 담을 때만 본다(설정자가 고치면 건너뜀을 기록한다).
    d = samplerDescriptor(MTLSamplerMinMagFilterLinear, MTLSamplerMipFilterNotMipmapped, 1, YES);
    d.sAddressMode = (MTLSamplerAddressMode)99;
    if (d.sAddressMode == 99) {
        expectSampler(device, d, NO, @"address mode 99");
    } else {
        printf("note: descriptor changed address mode 99 to %lu\n", (unsigned long)d.sAddressMode);
    }
    d = samplerDescriptor(MTLSamplerMinMagFilterLinear, MTLSamplerMipFilterNotMipmapped, 1, YES);
    d.maxAnisotropy = 0;
    if (d.maxAnisotropy == 0) {
        expectSampler(device, d, NO, @"maxAnisotropy 0");
    } else {
        printf("note: descriptor changed maxAnisotropy 0 to %lu\n", (unsigned long)d.maxAnisotropy);
    }
    check([device newSamplerStateWithDescriptor:(MTLSamplerDescriptor *_Nonnull)nil] == nil, @"nil sampler descriptor rejected");
}

static MTLStencilDescriptor *stencil(MTLCompareFunction compare, MTLStencilOperation pass, uint32_t writeMask)
{
    MTLStencilDescriptor *s = [MTLStencilDescriptor new];
    s.stencilCompareFunction = compare;
    s.depthStencilPassOperation = pass;
    s.writeMask = writeMask;
    return s;
}

static void expectDepthStencil(id<MTLDevice> device, MTLDepthStencilDescriptor *d, int readsDepth, int writesDepth, int readsStencil,
                               int writesStencil, NSString *what)
{
    id<MTLDepthStencilState> state = [device newDepthStencilStateWithDescriptor:d];
    check(state != nil, [NSString stringWithFormat:@"depth-stencil %@ created", what]);
    if (state == nil) {
        return;
    }
    check(state.device == device, [NSString stringWithFormat:@"depth-stencil %@ device", what]);
    check(d.label == nil || [state.label isEqualToString:d.label], [NSString stringWithFormat:@"depth-stencil %@ label", what]);
    const int got[4] = {spiBool(state, "readsDepth"), spiBool(state, "writesDepth"), spiBool(state, "readsStencil"),
                        spiBool(state, "writesStencil")};
    const int want[4] = {readsDepth, writesDepth, readsStencil, writesStencil};
    check(memcmp(got, want, sizeof got) == 0,
          [NSString stringWithFormat:@"depth-stencil %@ reads/writes depth %d/%d stencil %d/%d (want %d/%d %d/%d)", what, got[0],
                                     got[1], got[2], got[3], want[0], want[1], want[2], want[3]]);
}

static void testDepthStencil(id<MTLDevice> device)
{
    // MA-58: WindowServer 합성기의 깊이 스텐실(비교 always, 쓰기 끔, 앞·뒤 스텐실 기본값)
    MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new];
    d.label = @"ws";
    d.depthCompareFunction = MTLCompareFunctionAlways;
    d.frontFaceStencil = [MTLStencilDescriptor new];
    d.backFaceStencil = [MTLStencilDescriptor new];
    expectDepthStencil(device, d, 0, 0, 0, 0, @"WindowServer");

    expectDepthStencil(device, [MTLDepthStencilDescriptor new], 0, 0, 0, 0, @"default");

    d = [MTLDepthStencilDescriptor new];
    d.depthCompareFunction = MTLCompareFunctionLess;
    d.depthWriteEnabled = YES;
    expectDepthStencil(device, d, 1, 1, 0, 0, @"depth less + write");

    d = [MTLDepthStencilDescriptor new];
    d.depthWriteEnabled = YES;
    expectDepthStencil(device, d, 0, 1, 0, 0, @"depth always + write");

    d = [MTLDepthStencilDescriptor new];
    d.frontFaceStencil = stencil(MTLCompareFunctionEqual, MTLStencilOperationKeep, 0xFF);
    expectDepthStencil(device, d, 0, 0, 1, 0, @"stencil equal, keep");

    d = [MTLDepthStencilDescriptor new];
    d.backFaceStencil = stencil(MTLCompareFunctionAlways, MTLStencilOperationReplace, 0xFF);
    expectDepthStencil(device, d, 0, 0, 0, 1, @"back stencil replace");

    d = [MTLDepthStencilDescriptor new];
    d.frontFaceStencil = stencil(MTLCompareFunctionAlways, MTLStencilOperationIncrementWrap, 0);
    expectDepthStencil(device, d, 0, 0, 0, 0, @"stencil op with write mask 0");

    for (NSUInteger compare = 0; compare < 8; compare++) {
        d = [MTLDepthStencilDescriptor new];
        d.depthCompareFunction = (MTLCompareFunction)compare;
        expectDepthStencil(device, d, compare != MTLCompareFunctionAlways, 0, 0, 0,
                           [NSString stringWithFormat:@"depth compare %lu", (unsigned long)compare]);
    }
    for (NSUInteger operation = 0; operation < 8; operation++) {
        d = [MTLDepthStencilDescriptor new];
        d.frontFaceStencil = stencil(MTLCompareFunctionNotEqual, (MTLStencilOperation)operation, 0x0F);
        expectDepthStencil(device, d, 0, 0, 1, operation != MTLStencilOperationKeep,
                           [NSString stringWithFormat:@"stencil operation %lu", (unsigned long)operation]);
    }
    check([device newDepthStencilStateWithDescriptor:(MTLDepthStencilDescriptor *_Nonnull)nil] == nil,
          @"nil depth-stencil descriptor rejected");
}

// 샘플러 한도보다 많이 만들고 바로 해제한다. 만들기가 실패하지 않고 번들의 생존 수가 0으로 돌아오는지 본다.
static void testSamplerChurn(id<MTLDevice> device, long iterations)
{
    MTLSamplerDescriptor *d = samplerDescriptor(MTLSamplerMinMagFilterLinear, MTLSamplerMipFilterLinear, 8, YES);
    NSDate *start = [NSDate date];
    long failures = 0;
    for (long i = 0; i < iterations; i++) {
        @autoreleasepool {
            id<MTLSamplerState> sampler = [device newSamplerStateWithDescriptor:d];
            if (sampler == nil && failures++ == 0) {
                printf("first churn failure at iteration %ld\n", i);
            }
        }
    }
    printf("churn iterations=%ld seconds=%.2f failures=%ld\n", iterations, -start.timeIntervalSinceNow, failures);
    check(failures == 0, @"sampler churn above the allocation limit");
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        long iterations = kDefaultIterations;
        if (argc > 2 || (argc == 2 && ((iterations = strtol(argv[1], NULL, 10)) < 1 || iterations > kMaxIterations))) {
            fprintf(stderr, "사용: VVMETAL_ENABLE=1 mtlstate [반복 수 1..%ld]\n", kMaxIterations);
            return 2;
        }
        id<MTLDevice> device = findDevice();
        if (device == nil) {
            fprintf(stderr, "장치 없음: %s (VVMETAL_ENABLE=1과 설치한 번들 필요)\n", kDeviceName);
            return 2;
        }
        @autoreleasepool {
            testWindowServerSamplers(device);
            testSamplerCombinations(device);
            testSamplerRejections(device);
            testDepthStencil(device);
        }
        const long afterCases = bundleCount("VVMetalLiveSamplerCount");
        printf("live samplers after cases: %ld\n", afterCases);
        check(afterCases == 0, @"no live samplers after cases");
        testSamplerChurn(device, iterations);
        const long afterChurn = bundleCount("VVMetalLiveSamplerCount");
        printf("live samplers after churn: %ld\n", afterChurn);
        check(afterChurn == 0, @"no live samplers after churn");
        printf("checks=%d failures=%d\n", gChecks, gFailures);
        return gFailures == 0 ? 0 : 1;
    }
}
