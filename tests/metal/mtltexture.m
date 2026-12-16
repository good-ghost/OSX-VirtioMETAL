// mtltexture: 텍스처·IOSurface 텍스처·텍스처 blit을 시험한다 (WI-15.003, REQ-112, METAL-DESIGN §10.4).
// - 형식별: Shared 2D 텍스처에 replaceRegion으로 쓴 바이트가 getBytes로 그대로 읽히는지(전송 복사는 비트를 바꾸지 않음).
// - mip·slice(2D 배열, 큐브), 부분 영역, Private 텍스처의 버퍼 ↔ 텍스처 blit, 텍스처 ↔ 텍스처 복사, mipmap 생성, 뷰.
// - IOSurface 텍스처 왕복: CPU로 쓴 IOSurface → GPU 복사 → 다른 텍스처·버퍼, GPU가 쓴 결과 → IOSurface 메모리.
// - 3D 텍스처(WI-19.001): 층 간격(bytesPerImage)이 있는 CPU 왕복, 버퍼 ↔ 3D blit, 3D 영역 복사, mipmap, 뷰 규칙.
// - 버퍼 텍스처(WI-20.006): 버퍼 메모리를 내용으로 쓰는 텍스처의 CPU·GPU 읽기, 버퍼 변경 반영, GPU 쓰기 되돌림, NoCopy 버퍼와
//   비공개 newLinearTextureWithDescriptor:offset:bytesPerRow:bytesPerImage:, 거절.
// - 1D·1D 배열 텍스처(WI-22.003): CPU 왕복(mip·slice), 버퍼 ↔ 1D blit, 1D 사이 복사, 뷰 규칙, 거절.
// - 거절할 서술자·뷰가 nil인지, 범위 밖 blit이 무시되고 명령 버퍼가 끝나는지, 반복 뒤 번들 자원이 남지 않는지.
//
// 사용: VVMETAL_ENABLE=1 mtltexture [반복 수]   (기본 200, 설치한 번들로 시험)
// 종료 코드: 0 = 모든 검사 통과, 1 = 실패 있음, 2 = 장치 없음·사용법 오류.
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#include <dlfcn.h>
#include <objc/message.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const char *const kDeviceName = "Virtio GPU";
static const char *const kBundleExecutable = "/Library/GPUBundles/VirtioMetal.bundle/Contents/MacOS/VirtioMetal";
static const long kDefaultIterations = 200;
static const long kMaxIterations = 100000;
static const uint32_t kSeed = 20261206;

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

static void fillRandom(uint8_t *bytes, size_t length, uint32_t *state)
{
    for (size_t i = 0; i < length; i++) {
        *state = *state * 1664525u + 1013904223u;
        bytes[i] = (uint8_t)(*state >> 24);
    }
}

static BOOL runAndWait(id<MTLCommandBuffer> commandBuffer)
{
    [commandBuffer commit];
    [commandBuffer waitUntilCompleted];
    return commandBuffer.status == MTLCommandBufferStatusCompleted;
}

static MTLTextureDescriptor *descriptor2D(MTLPixelFormat format, NSUInteger width, NSUInteger height, MTLStorageMode storage)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:width height:height mipmapped:NO];
    d.storageMode = storage;
    d.usage = MTLTextureUsageShaderRead;
    return d;
}

#pragma mark 형식별 CPU 왕복

typedef struct {
    MTLPixelFormat format;
    NSUInteger bytesPerPixel;
    const char *name;
} FormatCase;

static const FormatCase kColorFormats[] = {
    {MTLPixelFormatR8Unorm, 1, "R8Unorm"},           {MTLPixelFormatR8Unorm_sRGB, 1, "R8Unorm_sRGB"},
    {MTLPixelFormatR8Uint, 1, "R8Uint"},             {MTLPixelFormatR16Float, 2, "R16Float"},
    {MTLPixelFormatR16Unorm, 2, "R16Unorm"},         {MTLPixelFormatRG8Unorm, 2, "RG8Unorm"},
    {MTLPixelFormatR32Float, 4, "R32Float"},         {MTLPixelFormatR32Uint, 4, "R32Uint"},
    {MTLPixelFormatRG16Float, 4, "RG16Float"},       {MTLPixelFormatRGBA8Unorm, 4, "RGBA8Unorm"},
    {MTLPixelFormatRGBA8Unorm_sRGB, 4, "RGBA8Unorm_sRGB"}, {MTLPixelFormatBGRA8Unorm, 4, "BGRA8Unorm"},
    {MTLPixelFormatBGRA8Unorm_sRGB, 4, "BGRA8Unorm_sRGB"}, {MTLPixelFormatRGB10A2Unorm, 4, "RGB10A2Unorm"},
    {MTLPixelFormatBGR10A2Unorm, 4, "BGR10A2Unorm"}, {MTLPixelFormatRG11B10Float, 4, "RG11B10Float"},
    {MTLPixelFormatRGB9E5Float, 4, "RGB9E5Float"},   {MTLPixelFormatRG32Float, 8, "RG32Float"},
    {MTLPixelFormatRGBA16Float, 8, "RGBA16Float"},   {MTLPixelFormatRGBA16Unorm, 8, "RGBA16Unorm"},
    {MTLPixelFormatRGBA32Float, 16, "RGBA32Float"},  {MTLPixelFormatRGBA32Uint, 16, "RGBA32Uint"},
};

// 텍스처 전체를 읽어 기대값과 비교한다.
static BOOL readMatches(id<MTLTexture> texture, NSUInteger level, NSUInteger slice, const uint8_t *expected, NSUInteger bytesPerPixel)
{
    const NSUInteger width = MAX(texture.width >> level, (NSUInteger)1), height = MAX(texture.height >> level, (NSUInteger)1);
    const NSUInteger row = width * bytesPerPixel;
    NSMutableData *got = [NSMutableData dataWithLength:row * height];
    [texture getBytes:got.mutableBytes bytesPerRow:row bytesPerImage:0 fromRegion:MTLRegionMake2D(0, 0, width, height)
          mipmapLevel:level slice:slice];
    return memcmp(got.bytes, expected, row * height) == 0;
}

static void testColorFormats(id<MTLDevice> device, uint32_t *seed)
{
    const NSUInteger width = 37, height = 19;  // 홀수 크기: 줄 길이·정렬 문제를 드러낸다
    for (size_t i = 0; i < sizeof kColorFormats / sizeof kColorFormats[0]; i++) {
        const FormatCase c = kColorFormats[i];
        id<MTLTexture> texture = [device newTextureWithDescriptor:descriptor2D(c.format, width, height, MTLStorageModeShared)];
        check(texture != nil, [NSString stringWithFormat:@"%s created", c.name]);
        if (texture == nil) {
            continue;
        }
        check(texture.pixelFormat == c.format && texture.width == width && texture.height == height &&
                  texture.textureType == MTLTextureType2D && texture.mipmapLevelCount == 1 && texture.arrayLength == 1 &&
                  texture.storageMode == MTLStorageModeShared && texture.device == device,
              [NSString stringWithFormat:@"%s properties", c.name]);
        const NSUInteger row = width * c.bytesPerPixel;
        const NSUInteger paddedRow = row + 3 * c.bytesPerPixel;  // 사용자 줄 길이가 텍스처 줄보다 긴 경우
        NSMutableData *source = [NSMutableData dataWithLength:paddedRow * height];
        fillRandom(source.mutableBytes, source.length, seed);
        [texture replaceRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0 withBytes:source.bytes bytesPerRow:paddedRow];
        NSMutableData *expected = [NSMutableData dataWithLength:row * height];
        for (NSUInteger y = 0; y < height; y++) {
            memcpy((uint8_t *)expected.mutableBytes + y * row, (const uint8_t *)source.bytes + y * paddedRow, row);
        }
        check(readMatches(texture, 0, 0, expected.bytes, c.bytesPerPixel), [NSString stringWithFormat:@"%s round trip", c.name]);

        // 부분 영역: 가운데 5×3만 바꾸고 나머지는 그대로
        const MTLRegion part = MTLRegionMake2D(7, 4, 5, 3);
        NSMutableData *patch = [NSMutableData dataWithLength:5 * 3 * c.bytesPerPixel];
        fillRandom(patch.mutableBytes, patch.length, seed);
        [texture replaceRegion:part mipmapLevel:0 withBytes:patch.bytes bytesPerRow:5 * c.bytesPerPixel];
        for (NSUInteger y = 0; y < 3; y++) {
            memcpy((uint8_t *)expected.mutableBytes + (4 + y) * row + 7 * c.bytesPerPixel,
                   (const uint8_t *)patch.bytes + y * 5 * c.bytesPerPixel, 5 * c.bytesPerPixel);
        }
        check(readMatches(texture, 0, 0, expected.bytes, c.bytesPerPixel), [NSString stringWithFormat:@"%s partial region", c.name]);
    }
}

static void testDepthFormats(id<MTLDevice> device, uint32_t *seed)
{
    enum { width = 23, height = 11 };
    // Depth32Float: [0,1] 범위의 값만(Vulkan은 범위 밖 깊이 값을 정의하지 않는다)
    id<MTLTexture> depth = [device newTextureWithDescriptor:descriptor2D(MTLPixelFormatDepth32Float, width, height, MTLStorageModeShared)];
    check(depth != nil, @"Depth32Float created");
    if (depth != nil) {
        float values[width * height];
        for (NSUInteger i = 0; i < width * height; i++) {
            values[i] = (float)i / (float)(width * height);
        }
        [depth replaceRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0 withBytes:values bytesPerRow:width * 4];
        check(readMatches(depth, 0, 0, (const uint8_t *)values, 4), @"Depth32Float round trip");
    }
    const struct {
        MTLPixelFormat format;
        NSUInteger bytesPerPixel;
        const char *name;
    } simple[] = {{MTLPixelFormatDepth16Unorm, 2, "Depth16Unorm"}, {MTLPixelFormatStencil8, 1, "Stencil8"}};
    for (size_t i = 0; i < 2; i++) {
        id<MTLTexture> texture = [device newTextureWithDescriptor:descriptor2D(simple[i].format, width, height, MTLStorageModeShared)];
        check(texture != nil, [NSString stringWithFormat:@"%s created", simple[i].name]);
        if (texture == nil) {
            continue;
        }
        NSMutableData *bytes = [NSMutableData dataWithLength:width * height * simple[i].bytesPerPixel];
        fillRandom(bytes.mutableBytes, bytes.length, seed);
        [texture replaceRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0 withBytes:bytes.bytes
                   bytesPerRow:width * simple[i].bytesPerPixel];
        check(readMatches(texture, 0, 0, bytes.bytes, simple[i].bytesPerPixel),
              [NSString stringWithFormat:@"%s round trip", simple[i].name]);
    }
    MTLTextureDescriptor *combined = descriptor2D(MTLPixelFormatDepth32Float_Stencil8, width, height, MTLStorageModePrivate);
    combined.usage = MTLTextureUsageRenderTarget;
    check([device newTextureWithDescriptor:combined] != nil, @"Depth32Float_Stencil8 render target created");
}

#pragma mark mip·slice·큐브

static void testLevelsAndSlices(id<MTLDevice> device, uint32_t *seed)
{
    const struct {
        MTLTextureType type;
        NSUInteger arrayLength, slices;
        const char *name;
    } kinds[] = {{MTLTextureType2DArray, 3, 3, "2DArray"}, {MTLTextureTypeCube, 1, 6, "Cube"}};
    for (size_t k = 0; k < 2; k++) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor new];
        d.textureType = kinds[k].type;
        d.pixelFormat = MTLPixelFormatRGBA8Unorm;
        d.width = 32;
        d.height = 32;
        d.arrayLength = kinds[k].arrayLength;
        d.mipmapLevelCount = 6;
        d.storageMode = MTLStorageModeManaged;
        id<MTLTexture> texture = [device newTextureWithDescriptor:d];
        check(texture != nil, [NSString stringWithFormat:@"%s created", kinds[k].name]);
        if (texture == nil) {
            continue;
        }
        check(texture.textureType == kinds[k].type && texture.mipmapLevelCount == 6 && texture.arrayLength == kinds[k].arrayLength,
              [NSString stringWithFormat:@"%s properties", kinds[k].name]);
        NSMutableArray<NSData *> *written = [NSMutableArray array];
        for (NSUInteger s = 0; s < kinds[k].slices; s++) {
            for (NSUInteger l = 0; l < 6; l++) {
                const NSUInteger size = 32 >> l;
                NSMutableData *bytes = [NSMutableData dataWithLength:size * size * 4];
                fillRandom(bytes.mutableBytes, bytes.length, seed);
                [texture replaceRegion:MTLRegionMake2D(0, 0, size, size) mipmapLevel:l slice:s withBytes:bytes.bytes
                           bytesPerRow:size * 4 bytesPerImage:0];
                [written addObject:bytes];
            }
        }
        BOOL all = YES;
        for (NSUInteger s = 0; s < kinds[k].slices; s++) {
            for (NSUInteger l = 0; l < 6; l++) {
                all = all && readMatches(texture, l, s, written[s * 6 + l].bytes, 4);
            }
        }
        check(all, [NSString stringWithFormat:@"%s every level and slice round trip", kinds[k].name]);

        // 뷰: 마지막 slice의 level 2부터. 뷰의 level 0 = 부모의 level 2
        const NSUInteger lastSlice = kinds[k].slices - 1;
        id<MTLTexture> view = [texture newTextureViewWithPixelFormat:MTLPixelFormatBGRA8Unorm textureType:MTLTextureType2D
                                                              levels:NSMakeRange(2, 3) slices:NSMakeRange(lastSlice, 1)];
        check(view != nil && view.width == 8 && view.mipmapLevelCount == 3 && view.parentTexture == texture &&
                  view.parentRelativeLevel == 2 && view.parentRelativeSlice == lastSlice,
              [NSString stringWithFormat:@"%s view properties", kinds[k].name]);
        check(view != nil && readMatches(view, 0, 0, written[lastSlice * 6 + 2].bytes, 4),
              [NSString stringWithFormat:@"%s view reads parent level 2", kinds[k].name]);
        NSMutableData *viaView = [NSMutableData dataWithLength:4 * 4 * 4];
        fillRandom(viaView.mutableBytes, viaView.length, seed);
        [view replaceRegion:MTLRegionMake2D(0, 0, 4, 4) mipmapLevel:1 withBytes:viaView.bytes bytesPerRow:16];
        check(readMatches(texture, 3, lastSlice, viaView.bytes, 4), [NSString stringWithFormat:@"%s view writes parent level 3", kinds[k].name]);
    }
}

#pragma mark Private 텍스처와 blit

static id<MTLBuffer> randomBuffer(id<MTLDevice> device, NSUInteger length, uint32_t *seed)
{
    id<MTLBuffer> buffer = [device newBufferWithLength:length options:MTLResourceStorageModeShared];
    fillRandom(buffer.contents, length, seed);
    return buffer;
}

static void testBlits(id<MTLDevice> device, id<MTLCommandQueue> queue, uint32_t *seed)
{
    const NSUInteger width = 45, height = 29, row = 256;  // 버퍼 줄 길이가 텍스처 줄(180)보다 길다
    id<MTLBuffer> source = randomBuffer(device, 64 + row * height, seed);
    id<MTLBuffer> back = [device newBufferWithLength:64 + row * height options:MTLResourceStorageModeShared];
    memset(back.contents, 0, back.length);
    id<MTLTexture> privateTexture =
        [device newTextureWithDescriptor:descriptor2D(MTLPixelFormatBGRA8Unorm, width, height, MTLStorageModePrivate)];
    id<MTLTexture> copyTarget =
        [device newTextureWithDescriptor:descriptor2D(MTLPixelFormatBGRA8Unorm, width, height, MTLStorageModeShared)];
    check(privateTexture != nil && copyTarget != nil, @"blit textures created");
    if (privateTexture == nil || copyTarget == nil) {
        return;
    }
    id<MTLCommandBuffer> commandBuffer = [queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [commandBuffer blitCommandEncoder];
    [blit copyFromBuffer:source sourceOffset:64 sourceBytesPerRow:row sourceBytesPerImage:0
              sourceSize:MTLSizeMake(width, height, 1) toTexture:privateTexture destinationSlice:0 destinationLevel:0
       destinationOrigin:MTLOriginMake(0, 0, 0)];
    [blit copyFromTexture:privateTexture toTexture:copyTarget];
    [blit copyFromTexture:privateTexture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
               sourceSize:MTLSizeMake(width, height, 1) toBuffer:back destinationOffset:64 destinationBytesPerRow:row
 destinationBytesPerImage:0];
    [blit endEncoding];
    check(runAndWait(commandBuffer), @"buffer → private texture → buffer command buffer completed");
    BOOL same = YES;
    for (NSUInteger y = 0; y < height; y++) {
        same = same && memcmp((const uint8_t *)source.contents + 64 + y * row, (const uint8_t *)back.contents + 64 + y * row,
                              width * 4) == 0;
    }
    check(same, @"buffer → private texture → buffer round trip");
    NSMutableData *expected = [NSMutableData dataWithLength:width * height * 4];
    for (NSUInteger y = 0; y < height; y++) {
        memcpy((uint8_t *)expected.mutableBytes + y * width * 4, (const uint8_t *)source.contents + 64 + y * row, width * 4);
    }
    check(readMatches(copyTarget, 0, 0, expected.bytes, 4), @"copyFromTexture:toTexture result");

    // 영역 복사: copyTarget의 (3,2)부터 10×6 → 다른 텍스처 (20,15)
    id<MTLTexture> regionTarget =
        [device newTextureWithDescriptor:descriptor2D(MTLPixelFormatRGBA8Unorm, width, height, MTLStorageModeShared)];
    NSMutableData *zero = [NSMutableData dataWithLength:width * height * 4];
    [regionTarget replaceRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0 withBytes:zero.bytes bytesPerRow:width * 4];
    commandBuffer = [queue commandBuffer];
    blit = [commandBuffer blitCommandEncoder];
    [blit copyFromTexture:copyTarget sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(3, 2, 0)
               sourceSize:MTLSizeMake(10, 6, 1) toTexture:regionTarget destinationSlice:0 destinationLevel:0
        destinationOrigin:MTLOriginMake(20, 15, 0)];
    [blit endEncoding];
    check(runAndWait(commandBuffer), @"region copy command buffer completed");
    NSMutableData *regionExpected = [NSMutableData dataWithLength:width * height * 4];
    for (NSUInteger y = 0; y < 6; y++) {
        memcpy((uint8_t *)regionExpected.mutableBytes + ((15 + y) * width + 20) * 4,
               (const uint8_t *)expected.bytes + ((2 + y) * width + 3) * 4, 40);
    }
    check(readMatches(regionTarget, 0, 0, regionExpected.bytes, 4), @"region copy between formats of the same size");

    // 범위 밖 명령은 무시되고 명령 버퍼는 끝난다
    commandBuffer = [queue commandBuffer];
    blit = [commandBuffer blitCommandEncoder];
    [blit copyFromTexture:copyTarget sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(40, 0, 0)
               sourceSize:MTLSizeMake(10, 6, 1) toTexture:regionTarget destinationSlice:0 destinationLevel:0
        destinationOrigin:MTLOriginMake(0, 0, 0)];
    [blit copyFromBuffer:source sourceOffset:2 sourceBytesPerRow:row sourceBytesPerImage:0 sourceSize:MTLSizeMake(4, 4, 1)
               toTexture:regionTarget destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
    [blit copyFromBuffer:source sourceOffset:0 sourceBytesPerRow:row sourceBytesPerImage:0 sourceSize:MTLSizeMake(4, 4, 1)
               toTexture:regionTarget destinationSlice:1 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
    [blit endEncoding];
    check(runAndWait(commandBuffer), @"ignored out-of-range blits still complete");
    check(readMatches(regionTarget, 0, 0, regionExpected.bytes, 4), @"ignored blits did not change the texture");
}

static void testMipmaps(id<MTLDevice> device, id<MTLCommandQueue> queue)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:16 height:16
                                                                             mipmapped:YES];
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> texture = [device newTextureWithDescriptor:d];
    check(texture != nil && texture.mipmapLevelCount == 5, @"mipmapped texture created");
    if (texture == nil) {
        return;
    }
    // 세로 줄무늬(짝수 열 0, 홀수 열 200): 모든 아래 단계는 평균 100(선형 필터, 반올림 ±1)
    uint8_t pixels[16 * 16 * 4];
    for (NSUInteger i = 0; i < 16 * 16; i++) {
        const uint8_t v = (i % 2) == 0 ? 0 : 200;
        pixels[i * 4 + 0] = v;
        pixels[i * 4 + 1] = v;
        pixels[i * 4 + 2] = v;
        pixels[i * 4 + 3] = 255;
    }
    [texture replaceRegion:MTLRegionMake2D(0, 0, 16, 16) mipmapLevel:0 withBytes:pixels bytesPerRow:64];
    id<MTLCommandBuffer> commandBuffer = [queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [commandBuffer blitCommandEncoder];
    [blit generateMipmapsForTexture:texture];
    [blit endEncoding];
    check(runAndWait(commandBuffer), @"generateMipmaps command buffer completed");
    BOOL averaged = YES;
    for (NSUInteger level = 1; level < 5; level++) {
        const NSUInteger size = 16 >> level;
        uint8_t got[8 * 8 * 4];
        [texture getBytes:got bytesPerRow:size * 4 fromRegion:MTLRegionMake2D(0, 0, size, size) mipmapLevel:level];
        for (NSUInteger i = 0; i < size * size; i++) {
            averaged = averaged && abs((int)got[i * 4] - 100) <= 1 && got[i * 4 + 3] == 255;
        }
    }
    check(averaged, @"generated mipmap levels hold the average");
}

#pragma mark IOSurface 텍스처

static IOSurfaceRef newSurface(NSUInteger width, NSUInteger height, uint32_t pixelFormat, NSUInteger bytesPerElement)
{
    NSDictionary *properties = @{
        (id)kIOSurfaceWidth : @(width),
        (id)kIOSurfaceHeight : @(height),
        (id)kIOSurfaceBytesPerElement : @(bytesPerElement),
        (id)kIOSurfacePixelFormat : @(pixelFormat),
    };
    return IOSurfaceCreate((__bridge CFDictionaryRef)properties);
}

static void testIOSurface(id<MTLDevice> device, id<MTLCommandQueue> queue, uint32_t *seed)
{
    const NSUInteger width = 61, height = 33;
    IOSurfaceRef surfaceA = newSurface(width, height, 'BGRA', 4);
    IOSurfaceRef surfaceB = newSurface(width, height, 'BGRA', 4);
    check(surfaceA != NULL && surfaceB != NULL, @"IOSurfaces created");
    if (surfaceA == NULL || surfaceB == NULL) {
        return;
    }
    const size_t rowA = IOSurfaceGetBytesPerRow(surfaceA), rowB = IOSurfaceGetBytesPerRow(surfaceB);
    IOSurfaceLock(surfaceA, 0, NULL);
    fillRandom(IOSurfaceGetBaseAddress(surfaceA), rowA * height, seed);
    IOSurfaceUnlock(surfaceA, 0, NULL);
    IOSurfaceLock(surfaceB, 0, NULL);
    memset(IOSurfaceGetBaseAddress(surfaceB), 0, rowB * height);
    IOSurfaceUnlock(surfaceB, 0, NULL);

    MTLTextureDescriptor *d = descriptor2D(MTLPixelFormatBGRA8Unorm, width, height, MTLStorageModeManaged);
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    id<MTLTexture> textureA = [device newTextureWithDescriptor:d iosurface:surfaceA plane:0];
    id<MTLTexture> textureB = [device newTextureWithDescriptor:d iosurface:surfaceB plane:0];
    check(textureA != nil && textureB != nil && textureA.iosurface == surfaceA && textureA.iosurfacePlane == 0,
          @"IOSurface textures created");
    if (textureA == nil || textureB == nil) {
        CFRelease(surfaceA);
        CFRelease(surfaceB);
        return;
    }
    NSMutableData *expected = [NSMutableData dataWithLength:width * height * 4];
    IOSurfaceLock(surfaceA, kIOSurfaceLockReadOnly, NULL);
    for (NSUInteger y = 0; y < height; y++) {
        memcpy((uint8_t *)expected.mutableBytes + y * width * 4, (const uint8_t *)IOSurfaceGetBaseAddress(surfaceA) + y * rowA, width * 4);
    }
    IOSurfaceUnlock(surfaceA, kIOSurfaceLockReadOnly, NULL);
    check(readMatches(textureA, 0, 0, expected.bytes, 4), @"IOSurface texture getBytes reads the surface");

    // GPU: A → Private 텍스처 → B, 그리고 A → 버퍼. B는 GPU가 썼으므로 완료 뒤 IOSurface B에 되돌려져야 한다.
    id<MTLTexture> middle = [device newTextureWithDescriptor:descriptor2D(MTLPixelFormatBGRA8Unorm, width, height, MTLStorageModePrivate)];
    id<MTLBuffer> buffer = [device newBufferWithLength:width * height * 4 options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> commandBuffer = [queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [commandBuffer blitCommandEncoder];
    [blit copyFromTexture:textureA toTexture:middle];
    [blit copyFromTexture:middle toTexture:textureB];
    [blit copyFromTexture:textureA sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
               sourceSize:MTLSizeMake(width, height, 1) toBuffer:buffer destinationOffset:0 destinationBytesPerRow:width * 4
 destinationBytesPerImage:0];
    [blit endEncoding];
    __block BOOL handlerSawSurface = NO;
    [commandBuffer addCompletedHandler:^(id<MTLCommandBuffer> completed) {
        (void)completed;
        IOSurfaceLock(surfaceB, kIOSurfaceLockReadOnly, NULL);
        handlerSawSurface = memcmp((const uint8_t *)IOSurfaceGetBaseAddress(surfaceB), expected.bytes, width * 4) == 0;
        IOSurfaceUnlock(surfaceB, kIOSurfaceLockReadOnly, NULL);
    }];
    check(runAndWait(commandBuffer), @"IOSurface copy command buffer completed");
    check(memcmp(buffer.contents, expected.bytes, width * height * 4) == 0, @"IOSurface texture → buffer matches the surface");
    BOOL surfaceMatches = YES;
    IOSurfaceLock(surfaceB, kIOSurfaceLockReadOnly, NULL);
    for (NSUInteger y = 0; y < height; y++) {
        surfaceMatches = surfaceMatches && memcmp((const uint8_t *)IOSurfaceGetBaseAddress(surfaceB) + y * rowB,
                                                  (const uint8_t *)expected.bytes + y * width * 4, width * 4) == 0;
    }
    IOSurfaceUnlock(surfaceB, kIOSurfaceLockReadOnly, NULL);
    check(surfaceMatches, @"GPU result written back to IOSurface B memory");
    check(handlerSawSurface, @"completed handler sees the written-back IOSurface");

    // CPU가 IOSurface를 바꾼 뒤 새 명령 버퍼는 새 내용을 본다
    IOSurfaceLock(surfaceA, 0, NULL);
    memset(IOSurfaceGetBaseAddress(surfaceA), 0x5A, rowA * height);
    IOSurfaceUnlock(surfaceA, 0, NULL);
    commandBuffer = [queue commandBuffer];
    blit = [commandBuffer blitCommandEncoder];
    [blit copyFromTexture:textureA sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
               sourceSize:MTLSizeMake(width, height, 1) toBuffer:buffer destinationOffset:0 destinationBytesPerRow:width * 4
 destinationBytesPerImage:0];
    [blit endEncoding];
    check(runAndWait(commandBuffer), @"second IOSurface command buffer completed");
    BOOL updated = YES;
    for (NSUInteger i = 0; i < width * height * 4; i++) {
        updated = updated && ((const uint8_t *)buffer.contents)[i] == 0x5A;
    }
    check(updated, @"later command buffer sees CPU changes to the IOSurface");

    // replaceRegion은 IOSurface 메모리에 바로 쓴다
    uint8_t patch[4 * 4 * 4];
    memset(patch, 0xC3, sizeof patch);
    [textureA replaceRegion:MTLRegionMake2D(2, 3, 4, 4) mipmapLevel:0 withBytes:patch bytesPerRow:16];
    IOSurfaceLock(surfaceA, kIOSurfaceLockReadOnly, NULL);
    const uint8_t *pixel = (const uint8_t *)IOSurfaceGetBaseAddress(surfaceA) + 3 * rowA + 2 * 4;
    const BOOL direct = pixel[0] == 0xC3 && pixel[15] == 0xC3 && pixel[16] == 0x5A;
    IOSurfaceUnlock(surfaceA, kIOSurfaceLockReadOnly, NULL);
    check(direct, @"replaceRegion on an IOSurface texture writes the surface");

    // 거절: 요소 크기가 다른 형식, 없는 평면, 표면보다 큰 텍스처, 밉맵
    check([device newTextureWithDescriptor:descriptor2D(MTLPixelFormatRG8Unorm, width, height, MTLStorageModeManaged)
                                 iosurface:surfaceA plane:0] == nil, @"IOSurface texture with a different element size rejected");
    check([device newTextureWithDescriptor:d iosurface:surfaceA plane:1] == nil, @"IOSurface plane 1 of a non-planar surface rejected");
    check([device newTextureWithDescriptor:descriptor2D(MTLPixelFormatBGRA8Unorm, width + 1, height, MTLStorageModeManaged)
                                 iosurface:surfaceA plane:0] == nil, @"IOSurface texture larger than the surface rejected");
    CFRelease(surfaceA);
    CFRelease(surfaceB);
}

#pragma mark 거절

#pragma mark 버퍼 텍스처 (WI-20.006)

// texture 전체를 Private 텍스처로 blit한 뒤 읽어 expected(빈틈 없음)와 비교한다(GPU가 버퍼 내용을 올리는지).
static BOOL gpuReadMatches(id<MTLDevice> device, id<MTLCommandQueue> queue, id<MTLTexture> texture, const uint8_t *expected)
{
    MTLTextureDescriptor *d = descriptor2D(texture.pixelFormat, texture.width, texture.height, MTLStorageModeShared);
    id<MTLTexture> copy = [device newTextureWithDescriptor:d];
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
    [blit copyFromTexture:texture toTexture:copy];
    [blit endEncoding];
    return copy != nil && runAndWait(cb) && readMatches(copy, 0, 0, expected, 4);
}

static void testBufferTexture(id<MTLDevice> device, id<MTLCommandQueue> queue, uint32_t *seed)
{
    const NSUInteger width = 37, height = 19, row = 256, offset = 512;
    id<MTLBuffer> buffer = [device newBufferWithLength:offset + row * height options:MTLResourceStorageModeShared];
    fillRandom(buffer.contents, buffer.length, seed);
    MTLTextureDescriptor *d = descriptor2D(MTLPixelFormatRGBA8Unorm, width, height, MTLStorageModeShared);
    d.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> texture = [buffer newTextureWithDescriptor:d offset:offset bytesPerRow:row];
    check(texture != nil && texture.buffer == buffer && texture.bufferOffset == offset && texture.bufferBytesPerRow == row,
          @"buffer texture created (buffer, offset, bytesPerRow)");
    if (texture == nil) {
        return;
    }
    NSMutableData *expected = [NSMutableData dataWithLength:width * height * 4];
    for (NSUInteger y = 0; y < height; y++) {
        memcpy((uint8_t *)expected.mutableBytes + y * width * 4, (const uint8_t *)buffer.contents + offset + y * row, width * 4);
    }
    check(readMatches(texture, 0, 0, expected.bytes, 4), @"buffer texture CPU read is the buffer memory");
    check(gpuReadMatches(device, queue, texture, expected.bytes), @"buffer texture GPU read is the buffer memory");
    // 버퍼를 CPU로 바꾸면 다음 명령 버퍼가 새 내용을 본다
    fillRandom(buffer.contents, buffer.length, seed);
    for (NSUInteger y = 0; y < height; y++) {
        memcpy((uint8_t *)expected.mutableBytes + y * width * 4, (const uint8_t *)buffer.contents + offset + y * row, width * 4);
    }
    check(gpuReadMatches(device, queue, texture, expected.bytes), @"buffer texture GPU read after CPU writes to the buffer");
    // replaceRegion은 버퍼 메모리에 쓴다
    uint8_t texel[4] = {1, 2, 3, 4};
    [texture replaceRegion:MTLRegionMake2D(5, 6, 1, 1) mipmapLevel:0 withBytes:texel bytesPerRow:4];
    check(memcmp((const uint8_t *)buffer.contents + offset + 6 * row + 5 * 4, texel, 4) == 0, @"buffer texture replaceRegion writes the buffer");
    // GPU 쓰기(다른 텍스처 → 버퍼 텍스처 blit)는 완료 뒤 버퍼에 보인다
    id<MTLTexture> source = [device newTextureWithDescriptor:descriptor2D(MTLPixelFormatRGBA8Unorm, width, height, MTLStorageModeShared)];
    NSMutableData *pattern = [NSMutableData dataWithLength:width * height * 4];
    fillRandom(pattern.mutableBytes, pattern.length, seed);
    [source replaceRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0 withBytes:pattern.bytes bytesPerRow:width * 4];
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
    [blit copyFromTexture:source toTexture:texture];
    [blit endEncoding];
    check(runAndWait(cb), @"blit into the buffer texture completed");
    BOOL same = YES;
    for (NSUInteger y = 0; y < height; y++) {
        same = same && memcmp((const uint8_t *)buffer.contents + offset + y * row, (const uint8_t *)pattern.bytes + y * width * 4,
                              width * 4) == 0;
    }
    check(same, @"GPU writes to the buffer texture reach the buffer");

    // NoCopy 버퍼와 비공개 newLinearTextureWithDescriptor(WindowServer의 copy_image_to_texture 경로)
    void *memory = NULL;
    if (posix_memalign(&memory, 4096, 2 * 4096) == 0) {
        fillRandom(memory, 2 * 4096, seed);
        @autoreleasepool {
            id<MTLBuffer> nocopy = [device newBufferWithBytesNoCopy:memory length:2 * 4096 options:MTLResourceStorageModeManaged
                                                        deallocator:nil];
            MTLTextureDescriptor *ld = descriptor2D(MTLPixelFormatBGRA8Unorm, 16, 16, MTLStorageModeManaged);
            const SEL linear = NSSelectorFromString(@"newLinearTextureWithDescriptor:offset:bytesPerRow:bytesPerImage:");
            check(nocopy != nil && [(id)nocopy respondsToSelector:linear], @"NoCopy buffer answers newLinearTextureWithDescriptor");
            if (nocopy != nil && [(id)nocopy respondsToSelector:linear]) {
                // new 계열이라 +1로 돌아온다. 함수 포인터로 부르면 ARC가 그것을 모르므로 ns_returns_retained로 알린다.
                typedef id (*LinearTextureFn)(id, SEL, id, NSUInteger, NSUInteger, NSUInteger) __attribute__((ns_returns_retained));
                id<MTLTexture> lt = ((LinearTextureFn)objc_msgSend)(nocopy, linear, ld, 0, 64, 64 * 16);
                check(lt != nil, @"linear texture on a NoCopy buffer created");
                if (lt != nil) {
                    check(gpuReadMatches(device, queue, lt, memory), @"linear texture on a NoCopy buffer: GPU reads the user memory");
                    fillRandom(memory, 64 * 16, seed);
                    check(gpuReadMatches(device, queue, lt, memory), @"linear texture on a NoCopy buffer: later CPU writes are seen");
                }
            }
        }
        free(memory);
    }

    // 거절: 정렬 안 된 offset, 버퍼보다 큰 범위, Private 버퍼, 2D가 아닌 종류
    check([buffer newTextureWithDescriptor:d offset:offset + 2 bytesPerRow:row] == nil, @"buffer texture with misaligned offset rejected");
    check([buffer newTextureWithDescriptor:d offset:offset bytesPerRow:row * 4] == nil, @"buffer texture larger than the buffer rejected");
    id<MTLBuffer> privateBuffer = [device newBufferWithLength:row * height options:MTLResourceStorageModePrivate];
    MTLTextureDescriptor *pd = descriptor2D(MTLPixelFormatRGBA8Unorm, width, height, MTLStorageModePrivate);
    check([privateBuffer newTextureWithDescriptor:pd offset:0 bytesPerRow:row] == nil, @"buffer texture on a private buffer rejected");
    MTLTextureDescriptor *ad = descriptor2D(MTLPixelFormatRGBA8Unorm, width, height, MTLStorageModeShared);
    ad.textureType = MTLTextureType2DArray;
    ad.arrayLength = 2;
    check([buffer newTextureWithDescriptor:ad offset:0 bytesPerRow:row] == nil, @"2D array buffer texture rejected");
}

#pragma mark 선형·IOSurface 텍스처 정렬 (WI-23.006)

// 줄 길이를 직접 정한 BGRA IOSurface
static IOSurfaceRef newSurfaceWithRow(NSUInteger width, NSUInteger height, NSUInteger rowBytes)
{
    NSDictionary *properties = @{
        (id)kIOSurfaceWidth : @(width), (id)kIOSurfaceHeight : @(height), (id)kIOSurfaceBytesPerElement : @4,
        (id)kIOSurfaceBytesPerRow : @(rowBytes), (id)kIOSurfacePixelFormat : @((uint32_t)'BGRA'),
    };
    return IOSurfaceCreate((__bridge CFDictionaryRef)properties);
}

// 줄 길이가 256 배수가 아닌 IOSurface(WindowServer에서 관찰한 44×24 줄 192, 1568 폭 줄 6272)가 CPU·blit·렌더 대상으로 맞는지
static void testMisalignedSurface(id<MTLDevice> device, id<MTLCommandQueue> queue, NSUInteger width, NSUInteger height,
                                  NSUInteger rowBytes, uint32_t *seed)
{
    IOSurfaceRef surface = newSurfaceWithRow(width, height, rowBytes);
    check(surface != NULL && IOSurfaceGetBytesPerRow(surface) == rowBytes,
          [NSString stringWithFormat:@"IOSurface %lux%lu with row bytes %lu created", (unsigned long)width, (unsigned long)height,
                                     (unsigned long)rowBytes]);
    if (surface == NULL) {
        return;
    }
    IOSurfaceLock(surface, 0, NULL);
    fillRandom(IOSurfaceGetBaseAddress(surface), rowBytes * height, seed);
    NSMutableData *expected = [NSMutableData dataWithLength:width * height * 4];
    for (NSUInteger y = 0; y < height; y++) {
        memcpy((uint8_t *)expected.mutableBytes + y * width * 4, (const uint8_t *)IOSurfaceGetBaseAddress(surface) + y * rowBytes, width * 4);
    }
    IOSurfaceUnlock(surface, 0, NULL);
    MTLTextureDescriptor *d = descriptor2D(MTLPixelFormatBGRA8Unorm, width, height, MTLStorageModeManaged);
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    id<MTLTexture> texture = [device newTextureWithDescriptor:d iosurface:surface plane:0];
    NSString *label = [NSString stringWithFormat:@"row %lu", (unsigned long)rowBytes];
    check(texture != nil, [label stringByAppendingString:@": IOSurface texture created"]);
    if (texture == nil) {
        CFRelease(surface);
        return;
    }
    check(readMatches(texture, 0, 0, expected.bytes, 4), [label stringByAppendingString:@": getBytes reads the surface"]);
    id<MTLBuffer> buffer = [device newBufferWithLength:width * height * 4 options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
    [blit copyFromTexture:texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(width, height, 1)
                 toBuffer:buffer destinationOffset:0 destinationBytesPerRow:width * 4 destinationBytesPerImage:0];
    [blit endEncoding];
    check(runAndWait(cb) && memcmp(buffer.contents, expected.bytes, expected.length) == 0,
          [label stringByAppendingString:@": GPU reads the surface"]);
    // 렌더 패스로 지우면 그 색이 IOSurface 메모리로 되돌려진다
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = texture;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 1.0, 0.0, 1.0);
    cb = [queue commandBuffer];
    [[cb renderCommandEncoderWithDescriptor:pass] endEncoding];
    BOOL cleared = runAndWait(cb);
    IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL);
    for (NSUInteger y = 0; y < height && cleared; y++) {
        const uint8_t *line = (const uint8_t *)IOSurfaceGetBaseAddress(surface) + y * rowBytes;
        for (NSUInteger x = 0; x < width && cleared; x++) {
            cleared = line[x * 4] == 0 && line[x * 4 + 1] == 255 && line[x * 4 + 2] == 0 && line[x * 4 + 3] == 255;
        }
    }
    IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
    check(cleared, [label stringByAppendingString:@": render pass clear reaches the surface memory"]);
    CFRelease(surface);
}

static void testLinearAlignment(id<MTLDevice> device, id<MTLCommandQueue> queue, uint32_t *seed)
{
    // 장치 응답: 지원 형식의 가장 큰 텍셀(16바이트) 이하이고 0이 아님(QuartzCore가 묻는 값, MA-90)
    const NSUInteger linear = [device minimumLinearTextureAlignmentForPixelFormat:MTLPixelFormatBGRA8Unorm];
    const NSUInteger textureBuffer = [device minimumTextureBufferAlignmentForPixelFormat:MTLPixelFormatBGRA8Unorm];
    check(linear > 0 && linear <= 16, [NSString stringWithFormat:@"linear texture alignment %lu <= 16", (unsigned long)linear]);
    check(textureBuffer > 0 && textureBuffer <= 16,
          [NSString stringWithFormat:@"texture buffer alignment %lu <= 16", (unsigned long)textureBuffer]);
    // 비공개 메서드(런타임 메타데이터의 타입 인코딩 Q32@0:8@16^Q24, NFR-020 v2.5)
    const SEL pitch = NSSelectorFromString(@"minLinearTexturePitchAlignmentForDescriptor:mustMatchExactly:");
    if ([(id)device respondsToSelector:pitch]) {
        typedef unsigned long long (*PitchFn)(id, SEL, id, unsigned long long *);
        unsigned long long exact = 0;
        const unsigned long long value = ((PitchFn)objc_msgSend)(device, pitch, descriptor2D(MTLPixelFormatBGRA8Unorm, 44, 24,
                                                                                            MTLStorageModeManaged), &exact);
        check(value > 0 && value <= 16, [NSString stringWithFormat:@"linear texture pitch alignment %llu <= 16", value]);
    }
    testMisalignedSurface(device, queue, 44, 24, 192, seed);
    testMisalignedSurface(device, queue, 1568, 3, 6272, seed);

    // 줄 길이 160·시작 16(256 배수 아님)인 버퍼 텍스처
    const NSUInteger width = 37, height = 11, row = 160, offset = 16;
    id<MTLBuffer> buffer = [device newBufferWithLength:offset + row * height options:MTLResourceStorageModeShared];
    fillRandom(buffer.contents, buffer.length, seed);
    MTLTextureDescriptor *d = descriptor2D(MTLPixelFormatRGBA8Unorm, width, height, MTLStorageModeShared);
    d.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> texture = [buffer newTextureWithDescriptor:d offset:offset bytesPerRow:row];
    check(texture != nil, @"buffer texture with row 160 and offset 16 created");
    if (texture != nil) {
        NSMutableData *expected = [NSMutableData dataWithLength:width * height * 4];
        for (NSUInteger y = 0; y < height; y++) {
            memcpy((uint8_t *)expected.mutableBytes + y * width * 4, (const uint8_t *)buffer.contents + offset + y * row, width * 4);
        }
        check(gpuReadMatches(device, queue, texture, expected.bytes), @"buffer texture with row 160: GPU reads the buffer memory");
    }
}

#pragma mark 1D 텍스처 (WI-22.003)

static MTLTextureDescriptor *descriptor1D(MTLTextureType type, NSUInteger width, NSUInteger slices, NSUInteger levels, MTLStorageMode storage)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.textureType = type;
    d.pixelFormat = MTLPixelFormatRGBA8Unorm;
    d.width = width;
    d.height = 1;
    d.arrayLength = slices;
    d.mipmapLevelCount = levels;
    d.storageMode = storage;
    d.usage = MTLTextureUsageShaderRead;
    return d;
}

static void test1D(id<MTLDevice> device, id<MTLCommandQueue> queue, uint32_t *seed)
{
    const NSUInteger width = 37;
    id<MTLTexture> line = [device newTextureWithDescriptor:descriptor1D(MTLTextureType1D, width, 1, 3, MTLStorageModeShared)];
    check(line != nil && line.textureType == MTLTextureType1D && line.height == 1 && line.mipmapLevelCount == 3, @"1D texture created (37, 3 levels)");
    id<MTLTexture> array = [device newTextureWithDescriptor:descriptor1D(MTLTextureType1DArray, width, 4, 1, MTLStorageModeShared)];
    check(array != nil && array.arrayLength == 4, @"1D array texture created (37 x 4)");
    if (line == nil || array == nil) {
        return;
    }
    // CPU 왕복: 단계 0·1·2(37·18·9 텍셀)
    BOOL same = YES;
    for (NSUInteger level = 0; level < 3; level++) {
        const NSUInteger w = MAX(width >> level, (NSUInteger)1);
        NSMutableData *bytes = [NSMutableData dataWithLength:w * 4];
        fillRandom(bytes.mutableBytes, bytes.length, seed);
        [line replaceRegion:MTLRegionMake1D(0, w) mipmapLevel:level withBytes:bytes.bytes bytesPerRow:w * 4];
        NSMutableData *got = [NSMutableData dataWithLength:w * 4];
        [line getBytes:got.mutableBytes bytesPerRow:w * 4 fromRegion:MTLRegionMake1D(0, w) mipmapLevel:level];
        same = same && [got isEqualToData:bytes];
    }
    check(same, @"1D texture CPU round trip on every level");
    // 1D 배열 slice마다 왕복
    NSMutableArray<NSData *> *slices = [NSMutableArray array];
    for (NSUInteger slice = 0; slice < 4; slice++) {
        NSMutableData *bytes = [NSMutableData dataWithLength:width * 4];
        fillRandom(bytes.mutableBytes, bytes.length, seed);
        [array replaceRegion:MTLRegionMake1D(0, width) mipmapLevel:0 slice:slice withBytes:bytes.bytes bytesPerRow:width * 4 bytesPerImage:0];
        [slices addObject:bytes];
    }
    same = YES;
    for (NSUInteger slice = 0; slice < 4; slice++) {
        NSMutableData *got = [NSMutableData dataWithLength:width * 4];
        [array getBytes:got.mutableBytes bytesPerRow:width * 4 bytesPerImage:0 fromRegion:MTLRegionMake1D(0, width) mipmapLevel:0 slice:slice];
        same = same && [got isEqualToData:slices[slice]];
    }
    check(same, @"1D array texture CPU round trip on every slice");
    // 버퍼 → Private 1D → 다른 1D(복사) → 버퍼
    id<MTLBuffer> source = randomBuffer(device, 64 + width * 4, seed);
    id<MTLBuffer> back = [device newBufferWithLength:64 + width * 4 options:MTLResourceStorageModeShared];
    id<MTLTexture> privateLine = [device newTextureWithDescriptor:descriptor1D(MTLTextureType1D, width, 1, 1, MTLStorageModePrivate)];
    id<MTLTexture> copyLine = [device newTextureWithDescriptor:descriptor1D(MTLTextureType1D, width, 1, 1, MTLStorageModePrivate)];
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
    [blit copyFromBuffer:source sourceOffset:64 sourceBytesPerRow:width * 4 sourceBytesPerImage:0 sourceSize:MTLSizeMake(width, 1, 1)
               toTexture:privateLine destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
    [blit copyFromTexture:privateLine toTexture:copyLine];
    [blit copyFromTexture:copyLine sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(width, 1, 1)
                 toBuffer:back destinationOffset:64 destinationBytesPerRow:width * 4 destinationBytesPerImage:0];
    [blit endEncoding];
    check(runAndWait(cb), @"1D blit command buffer completed");
    check(memcmp((const uint8_t *)source.contents + 64, (const uint8_t *)back.contents + 64, width * 4) == 0,
          @"buffer -> 1D -> 1D -> buffer round trip");
    // 뷰: 1D 배열의 slice 하나를 1D로(sRGB), 1D를 2D로는 거절
    id<MTLTexture> view = [array newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm_sRGB textureType:MTLTextureType1D
                                                        levels:NSMakeRange(0, 1) slices:NSMakeRange(2, 1)];
    check(view != nil && view.textureType == MTLTextureType1D, @"1D view of one 1D array slice created");
    check([line newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm textureType:MTLTextureType2D levels:NSMakeRange(0, 1)
                                       slices:NSMakeRange(0, 1)] == nil, @"2D view of a 1D texture rejected");
    // 거절: 높이 2, 렌더 대상, 1D ↔ 2D 복사(무시)
    MTLTextureDescriptor *tall = descriptor1D(MTLTextureType1D, width, 1, 1, MTLStorageModeShared);
    tall.height = 2;
    check([device newTextureWithDescriptor:tall] == nil, @"1D texture with height 2 rejected");
    MTLTextureDescriptor *target = descriptor1D(MTLTextureType1D, width, 1, 1, MTLStorageModeShared);
    target.usage = MTLTextureUsageRenderTarget;
    check([device newTextureWithDescriptor:target] == nil, @"1D render target rejected");
    id<MTLTexture> flat = [device newTextureWithDescriptor:descriptor2D(MTLPixelFormatRGBA8Unorm, width, 1, MTLStorageModeShared)];
    cb = [queue commandBuffer];
    blit = [cb blitCommandEncoder];
    [blit copyFromTexture:line sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(4, 1, 1)
                toTexture:flat destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
    [blit endEncoding];
    check(runAndWait(cb), @"ignored 1D -> 2D copy still completes");
}

static void testRejections(id<MTLDevice> device)
{
    // ASTC는 WI-32.005부터 올릴 때 풀어서 지원한다. ETC2·EAC는 여전히 형식 표에 없다
    MTLTextureDescriptor *d = descriptor2D(MTLPixelFormatETC2_RGB8, 8, 8, MTLStorageModeShared);
    check([device newTextureWithDescriptor:d] == nil, @"ETC2 rejected (BC and ASTC are the only compressed formats)");
    // A8Unorm은 표본용으로만(WI-15.007): 렌더 대상은 거절
    d = descriptor2D(MTLPixelFormatA8Unorm, 8, 8, MTLStorageModeShared);
    check([device newTextureWithDescriptor:d] != nil, @"A8Unorm sampled texture created");
    d.usage = MTLTextureUsageRenderTarget;
    check([device newTextureWithDescriptor:d] == nil, @"A8Unorm render target rejected");
    d = descriptor2D(MTLPixelFormatRGBA8Unorm, 8, 8, MTLStorageModeShared);
    d.textureType = MTLTextureType3D;
    d.depth = 4;
    d.usage = MTLTextureUsageRenderTarget;
    check([device newTextureWithDescriptor:d] == nil, @"3D render target rejected");
    d.usage = MTLTextureUsageShaderRead;
    d.depth = 2049;
    check([device newTextureWithDescriptor:d] == nil, @"3D depth above 2048 rejected");
    d = descriptor2D(MTLPixelFormatRGBA8Unorm, 8, 8, MTLStorageModeShared);
    d.depth = 2;
    check([device newTextureWithDescriptor:d] == nil, @"2D texture with depth 2 rejected");
    d = descriptor2D(MTLPixelFormatRGBA8Unorm, 8, 8, MTLStorageModePrivate);
    d.textureType = MTLTextureType2DMultisample;
    d.sampleCount = 3;  // 다중 표본 자체는 된다(WI-30.007, mtlfeature)
    check([device newTextureWithDescriptor:d] == nil, @"multisample texture with 3 samples rejected");
    d = descriptor2D(MTLPixelFormatRGBA8Unorm, 8, 8, MTLStorageModeShared);
    d.mipmapLevelCount = 5;
    check([device newTextureWithDescriptor:d] == nil, @"too many mipmap levels rejected");
    d = descriptor2D(MTLPixelFormatRGBA8Unorm, 16385, 8, MTLStorageModeShared);
    check([device newTextureWithDescriptor:d] == nil, @"width above 16384 rejected");
    d = descriptor2D(MTLPixelFormatRGBA8Unorm, 8, 8, MTLStorageModeMemoryless);
    check([device newTextureWithDescriptor:d] == nil, @"memoryless texture rejected");
    check([device newTextureWithDescriptor:(MTLTextureDescriptor *_Nonnull)nil] == nil, @"nil descriptor rejected");

    id<MTLTexture> texture = [device newTextureWithDescriptor:descriptor2D(MTLPixelFormatRGBA8Unorm, 8, 8, MTLStorageModeShared)];
    check([texture newTextureViewWithPixelFormat:MTLPixelFormatR8Unorm] == nil, @"view with a different texel size rejected");
    check([texture newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm textureType:MTLTextureType2D levels:NSMakeRange(1, 1)
                                          slices:NSMakeRange(0, 1)] == nil, @"view with levels out of range rejected");
    MTLTextureDescriptor *array = [MTLTextureDescriptor new];
    array.textureType = MTLTextureType2DArray;
    array.pixelFormat = MTLPixelFormatRGBA8Unorm;
    array.width = 8;
    array.height = 8;
    array.arrayLength = 6;
    id<MTLTexture> arrayTexture = [device newTextureWithDescriptor:array];
    check(arrayTexture != nil && [arrayTexture newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm textureType:MTLTextureTypeCube
                                                                      levels:NSMakeRange(0, 1) slices:NSMakeRange(0, 6)] == nil,
          @"cube view of a 2D array that is not cube-compatible rejected");
    check([arrayTexture newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm_sRGB textureType:MTLTextureType2D
                                               levels:NSMakeRange(0, 1) slices:NSMakeRange(4, 1)] != nil,
          @"sRGB 2D view of one array slice created");

    // Private 텍스처의 CPU 접근은 무시된다(Metal 사용 오류)
    id<MTLTexture> privateTexture = [device newTextureWithDescriptor:descriptor2D(MTLPixelFormatRGBA8Unorm, 8, 8, MTLStorageModePrivate)];
    uint8_t bytes[8 * 8 * 4] = {0};
    [privateTexture replaceRegion:MTLRegionMake2D(0, 0, 8, 8) mipmapLevel:0 withBytes:bytes bytesPerRow:32];
    check(privateTexture != nil, @"private texture CPU access ignored without crashing");
}

#pragma mark 3D 텍스처 (WI-19.001)

static MTLTextureDescriptor *descriptor3D(NSUInteger width, NSUInteger height, NSUInteger depth, NSUInteger levels, MTLStorageMode storage)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.textureType = MTLTextureType3D;
    d.pixelFormat = MTLPixelFormatRGBA8Unorm;
    d.width = width;
    d.height = height;
    d.depth = depth;
    d.mipmapLevelCount = levels;
    d.storageMode = storage;
    d.usage = MTLTextureUsageShaderRead;
    return d;
}

// 3D 텍스처 한 단계 전체를 빈틈 없이 읽는다.
static NSData *read3D(id<MTLTexture> texture, NSUInteger level)
{
    const NSUInteger w = MAX(texture.width >> level, (NSUInteger)1), h = MAX(texture.height >> level, (NSUInteger)1),
                     z = MAX(texture.depth >> level, (NSUInteger)1);
    NSMutableData *got = [NSMutableData dataWithLength:w * h * z * 4];
    [texture getBytes:got.mutableBytes bytesPerRow:w * 4 bytesPerImage:w * h * 4 fromRegion:MTLRegionMake3D(0, 0, 0, w, h, z)
          mipmapLevel:level slice:0];
    return got;
}

static void test3D(id<MTLDevice> device, id<MTLCommandQueue> queue, uint32_t *seed)
{
    const NSUInteger width = 13, height = 7, depth = 5, row = width * 4, image = row * height;
    id<MTLTexture> texture = [device newTextureWithDescriptor:descriptor3D(width, height, depth, 2, MTLStorageModeShared)];
    check(texture != nil && texture.textureType == MTLTextureType3D && texture.depth == depth && texture.arrayLength == 1,
          @"3D texture created (13x7x5, 2 levels)");
    if (texture == nil) {
        return;
    }
    // CPU 왕복: 쓰기는 층 사이에 빈 바이트가 있는 간격(image + 24), 읽기는 빈틈 없이
    const NSUInteger paddedImage = image + 24;
    NSMutableData *padded = [NSMutableData dataWithLength:paddedImage * depth];
    fillRandom(padded.mutableBytes, padded.length, seed);
    [texture replaceRegion:MTLRegionMake3D(0, 0, 0, width, height, depth) mipmapLevel:0 slice:0 withBytes:padded.bytes
               bytesPerRow:row bytesPerImage:paddedImage];
    NSMutableData *expected = [NSMutableData dataWithLength:image * depth];
    for (NSUInteger z = 0; z < depth; z++) {
        memcpy((uint8_t *)expected.mutableBytes + z * image, (const uint8_t *)padded.bytes + z * paddedImage, image);
    }
    check([read3D(texture, 0) isEqualToData:expected], @"3D replaceRegion with bytesPerImage → getBytes round trip");

    // bytesPerImage가 없는 짧은 형식: (2,1,1)부터 4×3×3 영역을 0으로
    uint8_t zeros[4 * 3 * 3 * 4] = {0};
    [texture replaceRegion:MTLRegionMake3D(2, 1, 1, 4, 3, 3) mipmapLevel:0 withBytes:zeros bytesPerRow:16];
    for (NSUInteger z = 1; z < 4; z++) {
        for (NSUInteger y = 1; y < 4; y++) {
            memset((uint8_t *)expected.mutableBytes + z * image + y * row + 2 * 4, 0, 16);
        }
    }
    check([read3D(texture, 0) isEqualToData:expected], @"3D partial region replace (short form)");

    // 단계 1은 6×3×2
    const MTLSize level1 = MTLSizeMake(6, 3, 2);
    NSMutableData *small = [NSMutableData dataWithLength:level1.width * level1.height * level1.depth * 4];
    fillRandom(small.mutableBytes, small.length, seed);
    [texture replaceRegion:MTLRegionMake3D(0, 0, 0, 6, 3, 2) mipmapLevel:1 slice:0 withBytes:small.bytes bytesPerRow:24
             bytesPerImage:72];
    check([read3D(texture, 1) isEqualToData:small], @"3D level 1 (6x3x2) round trip");

    // 버퍼 → Private 3D → 버퍼, 버퍼 줄 64바이트·층 간격 64×(높이+2)
    const NSUInteger bufferRow = 64, bufferImage = bufferRow * (height + 2), offset = 128;
    id<MTLBuffer> source = randomBuffer(device, offset + bufferImage * depth, seed);
    id<MTLBuffer> back = [device newBufferWithLength:source.length options:MTLResourceStorageModeShared];
    memset(back.contents, 0, back.length);
    id<MTLTexture> privateTexture = [device newTextureWithDescriptor:descriptor3D(width, height, depth, 1, MTLStorageModePrivate)];
    id<MTLTexture> copyTarget = [device newTextureWithDescriptor:descriptor3D(width, height, depth, 1, MTLStorageModeShared)];
    id<MTLTexture> regionTarget = [device newTextureWithDescriptor:descriptor3D(width, height, depth, 1, MTLStorageModeShared)];
    check(privateTexture != nil && copyTarget != nil && regionTarget != nil, @"3D blit textures created");
    if (privateTexture == nil || copyTarget == nil || regionTarget == nil) {
        return;
    }
    NSMutableData *zero = [NSMutableData dataWithLength:image * depth];
    [regionTarget replaceRegion:MTLRegionMake3D(0, 0, 0, width, height, depth) mipmapLevel:0 slice:0 withBytes:zero.bytes
                    bytesPerRow:row bytesPerImage:image];
    id<MTLCommandBuffer> commandBuffer = [queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [commandBuffer blitCommandEncoder];
    [blit copyFromBuffer:source sourceOffset:offset sourceBytesPerRow:bufferRow sourceBytesPerImage:bufferImage
              sourceSize:MTLSizeMake(width, height, depth) toTexture:privateTexture destinationSlice:0 destinationLevel:0
       destinationOrigin:MTLOriginMake(0, 0, 0)];
    [blit copyFromTexture:privateTexture toTexture:copyTarget];
    // 영역 복사: (3,2,1)부터 5×4×3 → (7,0,2)
    [blit copyFromTexture:privateTexture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(3, 2, 1)
               sourceSize:MTLSizeMake(5, 4, 3) toTexture:regionTarget destinationSlice:0 destinationLevel:0
        destinationOrigin:MTLOriginMake(7, 0, 2)];
    [blit copyFromTexture:privateTexture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
               sourceSize:MTLSizeMake(width, height, depth) toBuffer:back destinationOffset:offset destinationBytesPerRow:bufferRow
 destinationBytesPerImage:bufferImage];
    [blit endEncoding];
    check(runAndWait(commandBuffer), @"3D blit command buffer completed");
    BOOL same = YES;
    NSMutableData *fromBuffer = [NSMutableData dataWithLength:image * depth];
    for (NSUInteger z = 0; z < depth; z++) {
        for (NSUInteger y = 0; y < height; y++) {
            const NSUInteger at = offset + z * bufferImage + y * bufferRow;
            same = same && memcmp((const uint8_t *)source.contents + at, (const uint8_t *)back.contents + at, row) == 0;
            memcpy((uint8_t *)fromBuffer.mutableBytes + z * image + y * row, (const uint8_t *)source.contents + at, row);
        }
    }
    check(same, @"buffer → private 3D texture → buffer round trip (bytesPerImage)");
    check([read3D(copyTarget, 0) isEqualToData:fromBuffer], @"3D copyFromTexture:toTexture result");
    NSMutableData *regionExpected = [NSMutableData dataWithLength:image * depth];
    for (NSUInteger z = 0; z < 3; z++) {
        for (NSUInteger y = 0; y < 4; y++) {
            memcpy((uint8_t *)regionExpected.mutableBytes + (2 + z) * image + y * row + 7 * 4,
                   (const uint8_t *)fromBuffer.bytes + (1 + z) * image + (2 + y) * row + 3 * 4, 5 * 4);
        }
    }
    check([read3D(regionTarget, 0) isEqualToData:regionExpected], @"3D region copy with z offsets");

    // 무시: 층 간격이 층보다 작은 버퍼 복사, 깊이 범위 밖 영역, 2D ↔ 3D 복사
    id<MTLTexture> flat =
        [device newTextureWithDescriptor:descriptor2D(MTLPixelFormatRGBA8Unorm, width, height, MTLStorageModeShared)];
    commandBuffer = [queue commandBuffer];
    blit = [commandBuffer blitCommandEncoder];
    [blit copyFromBuffer:source sourceOffset:offset sourceBytesPerRow:bufferRow sourceBytesPerImage:bufferRow
              sourceSize:MTLSizeMake(width, height, 2) toTexture:regionTarget destinationSlice:0 destinationLevel:0
       destinationOrigin:MTLOriginMake(0, 0, 0)];
    [blit copyFromTexture:privateTexture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 3)
               sourceSize:MTLSizeMake(4, 4, 3) toTexture:regionTarget destinationSlice:0 destinationLevel:0
        destinationOrigin:MTLOriginMake(0, 0, 0)];
    [blit copyFromTexture:privateTexture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
               sourceSize:MTLSizeMake(4, 4, 1) toTexture:flat destinationSlice:0 destinationLevel:0
        destinationOrigin:MTLOriginMake(0, 0, 0)];
    [blit endEncoding];
    check(runAndWait(commandBuffer), @"ignored 3D blits still complete");
    check([read3D(regionTarget, 0) isEqualToData:regionExpected], @"ignored 3D blits did not change the texture");

    // mipmap: 모든 텍셀이 같은 값이면 아래 단계도 같은 값(8×8×4 → 4×4×2 → … → 1×1×1)
    id<MTLTexture> mipmapped = [device newTextureWithDescriptor:descriptor3D(8, 8, 4, 4, MTLStorageModeShared)];
    check(mipmapped != nil, @"mipmapped 3D texture created");
    if (mipmapped != nil) {
        NSMutableData *constant = [NSMutableData dataWithLength:8 * 8 * 4 * 4];
        for (NSUInteger i = 0; i < constant.length; i += 4) {
            const uint8_t texel[4] = {40, 120, 200, 255};
            memcpy((uint8_t *)constant.mutableBytes + i, texel, 4);
        }
        [mipmapped replaceRegion:MTLRegionMake3D(0, 0, 0, 8, 8, 4) mipmapLevel:0 slice:0 withBytes:constant.bytes bytesPerRow:32
                   bytesPerImage:256];
        commandBuffer = [queue commandBuffer];
        blit = [commandBuffer blitCommandEncoder];
        [blit generateMipmapsForTexture:mipmapped];
        [blit endEncoding];
        check(runAndWait(commandBuffer), @"3D generateMipmaps command buffer completed");
        for (NSUInteger level = 1; level < 4; level++) {
            NSData *got = read3D(mipmapped, level);
            check([got isEqualToData:[constant subdataWithRange:NSMakeRange(0, got.length)]],
                  [NSString stringWithFormat:@"3D mipmap level %lu keeps the constant value", (unsigned long)level]);
        }
    }

    // 뷰: 3D → 3D(형식 바꿈)는 만들고, 3D → 2D는 거절
    id<MTLTexture> view = [texture newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm_sRGB textureType:MTLTextureType3D
                                                          levels:NSMakeRange(1, 1) slices:NSMakeRange(0, 1)];
    check(view != nil && view.depth == 2 && view.width == 6, @"3D sRGB view of level 1 created (depth 2)");
    check([texture newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm textureType:MTLTextureType2D levels:NSMakeRange(0, 1)
                                          slices:NSMakeRange(0, 1)] == nil, @"2D view of a 3D texture rejected");
}

#pragma mark 반복

static void testChurn(id<MTLDevice> device, id<MTLCommandQueue> queue, long iterations, uint32_t *seed)
{
    NSDate *start = [NSDate date];
    long failures = 0;
    for (long i = 0; i < iterations; i++) {
        @autoreleasepool {
            id<MTLTexture> texture =
                [device newTextureWithDescriptor:descriptor2D(MTLPixelFormatBGRA8Unorm, 256, 256, MTLStorageModeShared)];
            id<MTLTexture> other =
                [device newTextureWithDescriptor:descriptor2D(MTLPixelFormatBGRA8Unorm, 256, 256, MTLStorageModePrivate)];
            if (texture == nil || other == nil) {
                failures++;
                continue;
            }
            uint32_t pixel = (uint32_t)i;
            [texture replaceRegion:MTLRegionMake2D((NSUInteger)i % 256, 0, 1, 1) mipmapLevel:0 withBytes:&pixel bytesPerRow:4];
            id<MTLCommandBuffer> commandBuffer = [queue commandBuffer];
            id<MTLBlitCommandEncoder> blit = [commandBuffer blitCommandEncoder];
            [blit copyFromTexture:texture toTexture:other];
            [blit endEncoding];
            if (!runAndWait(commandBuffer)) {
                failures++;
            }
        }
    }
    (void)seed;
    printf("churn iterations=%ld seconds=%.2f failures=%ld\n", iterations, -start.timeIntervalSinceNow, failures);
    check(failures == 0, @"texture create, copy and release loop");
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        long iterations = kDefaultIterations;
        if (argc > 2 || (argc == 2 && ((iterations = strtol(argv[1], NULL, 10)) < 1 || iterations > kMaxIterations))) {
            fprintf(stderr, "사용: VVMETAL_ENABLE=1 mtltexture [반복 수 1..%ld]\n", kMaxIterations);
            return 2;
        }
        id<MTLDevice> device = findDevice();
        if (device == nil) {
            fprintf(stderr, "장치 없음: %s (VVMETAL_ENABLE=1과 설치한 번들 필요)\n", kDeviceName);
            return 2;
        }
        uint32_t seed = kSeed;
        const long buffersBefore = bundleCount("VVMetalLiveBufferCount");
        @autoreleasepool {
            id<MTLCommandQueue> queue = [device newCommandQueue];
            testColorFormats(device, &seed);
            testDepthFormats(device, &seed);
            testLevelsAndSlices(device, &seed);
            testBlits(device, queue, &seed);
            testMipmaps(device, queue);
            testIOSurface(device, queue, &seed);
            test3D(device, queue, &seed);
            testBufferTexture(device, queue, &seed);
            testLinearAlignment(device, queue, &seed);
            test1D(device, queue, &seed);
            testRejections(device);
            testChurn(device, queue, iterations, &seed);
        }
        usleep(200000);  // 완료 스레드가 마지막 기록을 해제하게 한다
        const long images = bundleCount("VVMetalLiveImageCount");
        const long recordings = bundleCount("VVMetalLiveRecordingCount");
        const long buffers = bundleCount("VVMetalLiveBufferCount") - buffersBefore;
        const long idle = bundleCount("VVMetalIdleStagingBufferCount") + bundleCount("VVMetalIdleUploadChunkCount");
        printf("live after tests: images=%ld recordings=%ld buffers(new)=%ld idle staging+upload=%ld\n", images, recordings, buffers,
               idle);
        check(images == 0 && recordings == 0, @"no live images or recordings");
        check(buffers <= idle, @"no live buffers except idle pool buffers");
        printf("checks=%d failures=%d\n", gChecks, gFailures);
        return gFailures == 0 ? 0 : 1;
    }
}
