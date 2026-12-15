// mtlfeature: 앱이 쓰는 Metal 기능을 CPU 기준값과 비교한다 (P30, REQ-136).
// BC 압축 텍스처·큐브 배열·texture buffer·깊이 clamp·선으로 채우기(WI-30.006), 다중 표본과 해결(WI-30.007),
// 가림 질의·병렬 렌더 인코더(WI-30.008), argument buffer(WI-30.009·010). 큐브 배열 함수는 converter/tests/fixtures/appfeature.metal.
// 사용: VVMETAL_ENABLE=1 mtlfeature <저장소>
// 종료 코드: 0 = 모든 검사 통과, 1 = 실패 있음, 2 = 장치 없음·사용법 오류.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <math.h>

static const char *const kDeviceName = "Virtio GPU";
static int gChecks, gFailures;
static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLLibrary> gLibrary, gFixtures, gArguments;

static void check(BOOL condition, NSString *what)
{
    gChecks++;
    if (!condition) {
        gFailures++;
        printf("FAIL %s\n", what.UTF8String);
    }
}

static NSString *const kSource =
    @"#include <metal_stdlib>\n"
     "using namespace metal;\n"
     "kernel void readLevel(texture2d<float> t [[texture(0)]], device float4 *out [[buffer(0)]], constant uint &level [[buffer(1)]],\n"
     "                      uint2 p [[thread_position_in_grid]]) { out[p.y * t.get_width(level) + p.x] = t.read(p, level); }\n"
     "struct V { float4 position [[position]]; };\n"
     "vertex V triangle(uint i [[vertex_id]], constant packed_float4 *p [[buffer(0)]]) { return {float4(p[i])}; }\n"
     "fragment float4 white() { return float4(1); }\n";

// 명령 버퍼 하나를 채워 실행한다. 끝났으면 YES.
static BOOL run(NSString *what, void (^encode)(id<MTLCommandBuffer> commands))
{
    id<MTLCommandBuffer> commands = [gQueue commandBuffer];
    encode(commands);
    [commands commit];
    [commands waitUntilCompleted];
    const BOOL done = commands.status == MTLCommandBufferStatusCompleted;
    check(done, [NSString stringWithFormat:@"%@: command buffer (%@)", what, commands.error.localizedDescription]);
    return done;
}

static id<MTLComputePipelineState> kernel(id<MTLLibrary> library, NSString *name)
{
    NSError *error = nil;
    id<MTLFunction> function = [library newFunctionWithName:name];
    id<MTLComputePipelineState> pipeline = function != nil ? [gDevice newComputePipelineStateWithFunction:function error:&error] : nil;
    check(pipeline != nil, [NSString stringWithFormat:@"%@ pipeline (%@)", name, error.localizedDescription]);
    return pipeline;
}

#pragma mark - BC

enum { kBlock = 4, kSide = 8, kLevels = 4, kMaxBlockBytes = 16 };

// 128비트 블록에 아래 비트부터 값을 채운다(BC6H·BC7)
typedef struct {
    uint8_t bytes[kMaxBlockBytes];
    uint32_t position;
} BitWriter;

static void put(BitWriter *w, uint32_t value, uint32_t bits)
{
    for (uint32_t i = 0; i < bits; i++, w->position++) {
        w->bytes[w->position / 8] |= (uint8_t)(((value >> i) & 1u) << (w->position % 8));
    }
}

static float halfToFloat(uint32_t h)
{
    const int exponent = (int)((h >> 10) & 31u);
    const float mantissa = (float)(h & 1023u);
    const float magnitude = exponent == 0 ? ldexpf(mantissa, -24) : ldexpf(1024.0f + mantissa, exponent - 25);
    return (h & 0x8000u) != 0 ? -magnitude : magnitude;
}

static float srgbToLinear(float c)
{
    return c <= 0.04045f ? c / 12.92f : powf((c + 0.055f) / 1.055f, 2.4f);
}

// 단색 블록 하나와 그 색. 두 끝점을 같게 두어 색인과 관계없이 한 값이 나온다. seed로 블록마다 다른 색을 만든다.
static void solidBlock(MTLPixelFormat format, uint32_t seed, uint8_t *block, float color[4])
{
    const uint32_t r = (seed * 7 + 3) % 32, g = (seed * 13 + 5) % 64, b = (seed * 11 + 9) % 32, a = (seed * 5 + 4) % 16;
    const uint16_t c565 = (uint16_t)(r << 11 | g << 5 | b);
    const BOOL srgb = format == MTLPixelFormatBC1_RGBA_sRGB || format == MTLPixelFormatBC2_RGBA_sRGB ||
                      format == MTLPixelFormatBC3_RGBA_sRGB || format == MTLPixelFormatBC7_RGBAUnorm_sRGB;
    memset(block, 0, kMaxBlockBytes);
    color[0] = (float)r / 31.0f;
    color[1] = (float)g / 63.0f;
    color[2] = (float)b / 31.0f;
    color[3] = 1.0f;
    const uint32_t v0 = (seed * 37 + 20) % 256, v1 = (seed * 59 + 90) % 256;
    switch (format) {
    case MTLPixelFormatBC1_RGBA:
    case MTLPixelFormatBC1_RGBA_sRGB:
        memcpy(block, &c565, 2);
        memcpy(block + 2, &c565, 2);
        break;
    case MTLPixelFormatBC2_RGBA:
    case MTLPixelFormatBC2_RGBA_sRGB:
        memset(block, (int)(a << 4 | a), 8);
        memcpy(block + 8, &c565, 2);
        memcpy(block + 10, &c565, 2);
        color[3] = (float)a / 15.0f;
        break;
    case MTLPixelFormatBC3_RGBA:
    case MTLPixelFormatBC3_RGBA_sRGB:
        block[0] = block[1] = (uint8_t)v0;
        memcpy(block + 8, &c565, 2);
        memcpy(block + 10, &c565, 2);
        color[3] = (float)v0 / 255.0f;
        break;
    case MTLPixelFormatBC4_RUnorm:
    case MTLPixelFormatBC5_RGUnorm:
        block[0] = block[1] = (uint8_t)v0;
        color[0] = (float)v0 / 255.0f;
        color[1] = color[2] = 0.0f;
        if (format == MTLPixelFormatBC5_RGUnorm) {
            block[8] = block[9] = (uint8_t)v1;
            color[1] = (float)v1 / 255.0f;
        }
        break;
    case MTLPixelFormatBC4_RSnorm:
    case MTLPixelFormatBC5_RGSnorm: {
        const int s0 = (int)(v0 % 255) - 127, s1 = (int)(v1 % 255) - 127;
        block[0] = block[1] = (uint8_t)(int8_t)s0;
        color[0] = (float)s0 / 127.0f;
        color[1] = color[2] = 0.0f;
        if (format == MTLPixelFormatBC5_RGSnorm) {
            block[8] = block[9] = (uint8_t)(int8_t)s1;
            color[1] = (float)s1 / 127.0f;
        }
        break;
    }
    case MTLPixelFormatBC6H_RGBUfloat:
    case MTLPixelFormatBC6H_RGBFloat: {
        // 모드 11(비트 00011): 끝점이 채널마다 10비트로 그대로 들어간다
        const BOOL isSigned = format == MTLPixelFormatBC6H_RGBFloat;
        const uint32_t endpoints[3] = {100 + (seed * 17) % 300, 120 + (seed * 23) % 300, 140 + (seed * 29) % 300};
        BitWriter w = {.position = 0};
        put(&w, 3, 5);
        for (int end = 0; end < 2; end++) {
            for (int c = 0; c < 3; c++) {
                put(&w, endpoints[c], 10);
            }
        }
        memcpy(block, w.bytes, kMaxBlockBytes);
        for (int c = 0; c < 3; c++) {
            const uint32_t half = isSigned ? ((((endpoints[c] << 15) + 0x4000u) >> 9) * 31u) >> 5
                                           : ((((endpoints[c] << 16) + 0x8000u) >> 10) * 31u) >> 6;
            color[c] = halfToFloat(half);
        }
        break;
    }
    case MTLPixelFormatBC7_RGBAUnorm:
    case MTLPixelFormatBC7_RGBAUnorm_sRGB: {
        // 모드 5: 회전 2비트, RGB 끝점 7비트씩, 알파 끝점 8비트씩
        const uint32_t rgb[3] = {v0 / 2, v1 / 2, (v0 + v1) % 128};
        BitWriter w = {.position = 0};
        put(&w, 1u << 5, 6);
        put(&w, 0, 2);
        for (int c = 0; c < 3; c++) {
            put(&w, rgb[c], 7);
            put(&w, rgb[c], 7);
            color[c] = (float)(rgb[c] << 1 | rgb[c] >> 6) / 255.0f;
        }
        put(&w, v1, 8);
        put(&w, v1, 8);
        memcpy(block, w.bytes, kMaxBlockBytes);
        color[3] = (float)v1 / 255.0f;
        break;
    }
    default:
        break;
    }
    if (srgb) {
        for (int c = 0; c < 3; c++) {
            color[c] = srgbToLinear(color[c]);
        }
    }
}

// level의 모든 텍셀을 읽어 블록마다 기대한 색과 비교한다. 다른 텍셀 수.
static uint32_t compareLevel(id<MTLTexture> texture, MTLPixelFormat format, uint32_t level, uint32_t seed)
{
    static id<MTLComputePipelineState> pipeline;
    if (pipeline == nil) {
        pipeline = kernel(gLibrary, @"readLevel");
    }
    const uint32_t side = kSide >> level;
    id<MTLBuffer> out = [gDevice newBufferWithLength:kSide * kSide * 4 * sizeof(float) options:MTLResourceStorageModeShared];
    memset(out.contents, 0xFF, out.length);
    if (pipeline == nil || !run(@"readLevel", ^(id<MTLCommandBuffer> commands) {
            id<MTLComputeCommandEncoder> e = [commands computeCommandEncoder];
            [e setComputePipelineState:pipeline];
            [e setTexture:texture atIndex:0];
            [e setBuffer:out offset:0 atIndex:0];
            [e setBytes:&level length:sizeof level atIndex:1];
            [e dispatchThreadgroups:MTLSizeMake(side, side, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
            [e endEncoding];
        })) {
        return UINT32_MAX;
    }
    const float(*got)[4] = out.contents;
    uint32_t bad = 0;
    for (uint32_t y = 0; y < side; y++) {
        for (uint32_t x = 0; x < side; x++) {
            uint8_t block[kMaxBlockBytes];
            float want[4];
            solidBlock(format, seed + level * 16 + y / kBlock * 4 + x / kBlock, block, want);
            BOOL same = YES;
            for (int c = 0; c < 4; c++) {
                // 해제 정밀도는 장치마다 조금 다르다: 정규화 값 1/255, BC6H는 half 한 단계(상대 1/1024)
                const float tolerance = MAX(1.0f / 255.0f, fabsf(want[c]) / 1024.0f);
                same = same && fabsf(got[y * side + x][c] - want[c]) <= tolerance;
            }
            if (!same && bad == 0) {
                printf("  level %u (%u,%u): got %g %g %g %g want %g %g %g %g\n", level, x, y, (double)got[y * side + x][0],
                       (double)got[y * side + x][1], (double)got[y * side + x][2], (double)got[y * side + x][3], (double)want[0],
                       (double)want[1], (double)want[2], (double)want[3]);
            }
            bad += same ? 0 : 1;
        }
    }
    return bad;
}

static NSUInteger blocksAt(uint32_t level)
{
    return MAX((kSide >> level) / kBlock, 1);
}

// level의 블록을 줄 간격 rowBytes로 채운다
static void fillBlocks(MTLPixelFormat format, NSUInteger blockBytes, uint32_t level, uint32_t seed, uint8_t *bytes, NSUInteger rowBytes)
{
    for (uint32_t y = 0; y < blocksAt(level); y++) {
        for (uint32_t x = 0; x < blocksAt(level); x++) {
            uint8_t block[kMaxBlockBytes];
            float color[4];
            solidBlock(format, seed + level * 16 + y * 4 + x, block, color);
            memcpy(bytes + y * rowBytes + x * blockBytes, block, blockBytes);
        }
    }
}

static void testBC(void)
{
    const struct {
        MTLPixelFormat format, pair;  // pair: 같은 블록을 다르게 읽는 형식(뷰). 없으면 Invalid
        NSUInteger blockBytes;
        const char *name;
    } formats[] = {
        {MTLPixelFormatBC1_RGBA, MTLPixelFormatBC1_RGBA_sRGB, 8, "BC1"},
        {MTLPixelFormatBC2_RGBA, MTLPixelFormatBC2_RGBA_sRGB, 16, "BC2"},
        {MTLPixelFormatBC3_RGBA, MTLPixelFormatBC3_RGBA_sRGB, 16, "BC3"},
        {MTLPixelFormatBC4_RUnorm, MTLPixelFormatInvalid, 8, "BC4"},
        {MTLPixelFormatBC4_RSnorm, MTLPixelFormatInvalid, 8, "BC4S"},
        {MTLPixelFormatBC5_RGUnorm, MTLPixelFormatInvalid, 16, "BC5"},
        {MTLPixelFormatBC5_RGSnorm, MTLPixelFormatInvalid, 16, "BC5S"},
        {MTLPixelFormatBC6H_RGBUfloat, MTLPixelFormatInvalid, 16, "BC6HU"},
        {MTLPixelFormatBC6H_RGBFloat, MTLPixelFormatInvalid, 16, "BC6H"},
        {MTLPixelFormatBC7_RGBAUnorm, MTLPixelFormatBC7_RGBAUnorm_sRGB, 16, "BC7"},
    };
    if (getenv("MTL_DEBUG_LAYER") != NULL) {
        // 검증 레이어가 BC를 다루지 못해(supportsFamily:가 NO) 이 모드에서는 지원하지 않는다고 답한다
        MTLTextureDescriptor *none = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBC1_RGBA width:8 height:8 mipmapped:NO];
        check(!gDevice.supportsBCTextureCompression && [gDevice newTextureWithDescriptor:none] == nil, @"BC is not claimed under validation");
        return;
    }
    check(gDevice.supportsBCTextureCompression, @"supportsBCTextureCompression");
    for (size_t f = 0; f < sizeof formats / sizeof formats[0]; f++) {
        const MTLPixelFormat format = formats[f].format;
        const NSUInteger blockBytes = formats[f].blockBytes, padded = blockBytes * 2 + 32;
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:kSide height:kSide mipmapped:YES];
        d.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
        d.storageMode = MTLStorageModeManaged;
        id<MTLTexture> texture = [gDevice newTextureWithDescriptor:d];
        check(texture != nil && texture.mipmapLevelCount == kLevels, [NSString stringWithFormat:@"%s texture", formats[f].name]);
        if (texture == nil) {
            continue;
        }
        uint8_t bytes[256] = {0}, back[256];
        for (uint32_t level = 0; level < kLevels; level++) {
            const NSUInteger side = kSide >> level;
            fillBlocks(format, blockBytes, level, 1, bytes, padded);
            [texture replaceRegion:MTLRegionMake2D(0, 0, side, side) mipmapLevel:level withBytes:bytes bytesPerRow:padded];
            check(compareLevel(texture, format, level, 1) == 0, [NSString stringWithFormat:@"%s level %u values", formats[f].name, level]);
            memset(back, 0, sizeof back);
            [texture getBytes:back bytesPerRow:padded fromRegion:MTLRegionMake2D(0, 0, side, side) mipmapLevel:level];
            BOOL same = YES;
            for (NSUInteger y = 0; y < blocksAt(level); y++) {
                same = same && memcmp(back + y * padded, bytes + y * padded, blocksAt(level) * blockBytes) == 0;
            }
            check(same, [NSString stringWithFormat:@"%s level %u getBytes returns the same blocks", formats[f].name, level]);
        }
        if (formats[f].pair != MTLPixelFormatInvalid) {
            id<MTLTexture> view = [texture newTextureViewWithPixelFormat:formats[f].pair];
            check(view != nil && compareLevel(view, formats[f].pair, 0, 1) == 0, [NSString stringWithFormat:@"%s sRGB view", formats[f].name]);
        }
        check([texture newTextureViewWithPixelFormat:blockBytes == 8 ? MTLPixelFormatRG32Uint : MTLPixelFormatRGBA32Uint] == nil,
              [NSString stringWithFormat:@"%s view of an uncompressed format is refused", formats[f].name]);

        // 버퍼 → 텍스처 일부(오른쪽 아래 블록) → 다른 텍스처 → 버퍼
        id<MTLTexture> copy = [gDevice newTextureWithDescriptor:d];
        id<MTLBuffer> in = [gDevice newBufferWithLength:512 options:MTLResourceStorageModeShared];
        id<MTLBuffer> out = [gDevice newBufferWithLength:512 options:MTLResourceStorageModeShared];
        uint8_t block[kMaxBlockBytes];
        float color[4];
        solidBlock(format, 99, block, color);
        memcpy((uint8_t *)in.contents + blockBytes * 2, block, blockBytes);
        run(@"BC blit", ^(id<MTLCommandBuffer> commands) {
            id<MTLBlitCommandEncoder> e = [commands blitCommandEncoder];
            [e copyFromBuffer:in sourceOffset:blockBytes * 2 sourceBytesPerRow:padded sourceBytesPerImage:0 sourceSize:MTLSizeMake(4, 4, 1)
                    toTexture:texture destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(4, 4, 0)];
            [e copyFromTexture:texture toTexture:copy];
            [e copyFromTexture:copy sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(8, 8, 1)
                      toBuffer:out destinationOffset:0 destinationBytesPerRow:padded destinationBytesPerImage:padded * 2];
            [e endEncoding];
        });
        fillBlocks(format, blockBytes, 0, 1, bytes, padded);
        memcpy(bytes + padded + blockBytes, block, blockBytes);
        const uint8_t *got = out.contents;
        check(memcmp(got, bytes, blockBytes * 2) == 0 && memcmp(got + padded, bytes + padded, blockBytes * 2) == 0,
              [NSString stringWithFormat:@"%s blit buffer → texture → texture → buffer", formats[f].name]);
    }

    // 큐브·2D 배열도 만들 수 있고, 렌더 대상·셰이더 쓰기·3D·1D는 거절한다
    MTLTextureDescriptor *d = [MTLTextureDescriptor textureCubeDescriptorWithPixelFormat:MTLPixelFormatBC7_RGBAUnorm size:kSide mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead;
    check([gDevice newTextureWithDescriptor:d] != nil, @"BC7 cube");
    d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBC1_RGBA width:kSide height:kSide mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget;
    check([gDevice newTextureWithDescriptor:d] == nil, @"BC1 render target is refused");
    d.usage = MTLTextureUsageShaderWrite;
    check([gDevice newTextureWithDescriptor:d] == nil, @"BC1 shader write is refused");
}

#pragma mark - 큐브 배열

static void testCubeArray(void)
{
    enum { kCubes = 2, kFaces = 6, kTexels = 16, kOutputs = kCubes * kFaces };
    MTLTextureDescriptor *d = [[MTLTextureDescriptor alloc] init];
    d.textureType = MTLTextureTypeCubeArray;
    d.pixelFormat = MTLPixelFormatRGBA8Unorm;
    d.width = d.height = 4;
    d.arrayLength = kCubes;
    d.usage = MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeManaged;
    id<MTLTexture> texture = [gDevice newTextureWithDescriptor:d];
    check(texture != nil && texture.arrayLength == kCubes && texture.textureType == MTLTextureTypeCubeArray, @"cube array texture");
    if (texture == nil) {
        return;
    }
    for (uint32_t slice = 0; slice < kOutputs; slice++) {
        uint8_t texels[kTexels * 4];
        for (int i = 0; i < kTexels; i++) {
            texels[i * 4] = (uint8_t)(slice * 20);
            texels[i * 4 + 1] = (uint8_t)(255 - slice);
            texels[i * 4 + 2] = 0;
            texels[i * 4 + 3] = 255;
        }
        [texture replaceRegion:MTLRegionMake2D(0, 0, 4, 4) mipmapLevel:0 slice:slice withBytes:texels bytesPerRow:16 bytesPerImage:64];
    }
    id<MTLComputePipelineState> sample = kernel(gFixtures, @"feature_cube_array"), query = kernel(gFixtures, @"feature_cube_array_query");
    if (sample == nil || query == nil) {
        return;
    }
    static const float kDirections[kFaces * 3] = {1, 0, 0, -1, 0, 0, 0, 1, 0, 0, -1, 0, 0, 0, 1, 0, 0, -1};
    id<MTLBuffer> out = [gDevice newBufferWithLength:kOutputs * 16 options:MTLResourceStorageModeShared];
    id<MTLBuffer> info = [gDevice newBufferWithLength:16 options:MTLResourceStorageModeShared];
    id<MTLSamplerState> sampler = [gDevice newSamplerStateWithDescriptor:[[MTLSamplerDescriptor alloc] init]];
    void (^sampleInto)(id<MTLTexture>) = ^(id<MTLTexture> source) {
        memset(out.contents, 0, out.length);
        run(@"cube array", ^(id<MTLCommandBuffer> commands) {
            id<MTLComputeCommandEncoder> e = [commands computeCommandEncoder];
            [e setComputePipelineState:sample];
            [e setTexture:source atIndex:0];
            [e setSamplerState:sampler atIndex:0];
            [e setBuffer:out offset:0 atIndex:0];
            [e setBytes:kDirections length:sizeof kDirections atIndex:1];
            [e dispatchThreadgroups:MTLSizeMake(source.arrayLength * kFaces, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
            [e setComputePipelineState:query];
            [e setTexture:source atIndex:0];
            [e setBuffer:info offset:0 atIndex:0];
            [e dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
            [e endEncoding];
        });
    };
    uint32_t (^badFrom)(uint32_t, uint32_t) = ^(uint32_t first, uint32_t count) {
        const float(*got)[4] = out.contents;
        uint32_t bad = 0;
        for (uint32_t i = 0; i < count; i++) {
            const float red = (float)((first + i) * 20) / 255.0f, green = (float)(255 - first - i) / 255.0f;
            bad += fabsf(got[i][0] - red) < 1e-3f && fabsf(got[i][1] - green) < 1e-3f ? 0 : 1;
        }
        return bad;
    };
    sampleInto(texture);
    check(badFrom(0, kOutputs) == 0, @"cube array samples each face of each cube");
    const uint32_t *v = info.contents;
    check(v[0] == 4 && v[1] == 4 && v[2] == kCubes && v[3] == 1, [NSString stringWithFormat:@"cube array query %u %u %u %u", v[0], v[1], v[2], v[3]]);
    // 두 번째 큐브만 담은 큐브 배열 뷰
    id<MTLTexture> view = [texture newTextureViewWithPixelFormat:texture.pixelFormat textureType:MTLTextureTypeCubeArray
                                                          levels:NSMakeRange(0, 1) slices:NSMakeRange(6, 6)];
    check(view != nil && view.arrayLength == 1, @"cube array view of the second cube");
    if (view != nil) {
        sampleInto(view);
        check(badFrom(6, 6) == 0, @"cube array view samples");
    }
}

#pragma mark - texture buffer

static BOOL dispatch(NSString *name, id<MTLTexture> texture, id<MTLBuffer> out, NSUInteger count)
{
    id<MTLComputePipelineState> pipeline = kernel(gFixtures, name);
    return pipeline != nil && run(name, ^(id<MTLCommandBuffer> commands) {
        id<MTLComputeCommandEncoder> e = [commands computeCommandEncoder];
        [e setComputePipelineState:pipeline];
        [e setTexture:texture atIndex:0];
        if (out != nil) {
            [e setBuffer:out offset:0 atIndex:0];
        }
        [e dispatchThreadgroups:MTLSizeMake(count, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
        [e endEncoding];
    });
}

static void testTextureBuffer(void)
{
    enum { kWidth = 64, kOffset = 256 };
    MTLTextureDescriptor *d = [MTLTextureDescriptor textureBufferDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:kWidth
                                                                           resourceOptions:MTLResourceStorageModeShared
                                                                                     usage:MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite];
    id<MTLBuffer> memory = [gDevice newBufferWithLength:kOffset + kWidth * 4 options:MTLResourceStorageModeShared];
    uint8_t *texels = (uint8_t *)memory.contents + kOffset;
    for (int i = 0; i < kWidth * 4; i++) {
        texels[i] = (uint8_t)(i * 3);
    }
    id<MTLTexture> texture = [memory newTextureWithDescriptor:d offset:kOffset bytesPerRow:kWidth * 4];
    check(texture != nil && texture.textureType == MTLTextureTypeTextureBuffer && texture.width == kWidth && texture.buffer == memory &&
              texture.bufferOffset == kOffset, @"texture buffer from a buffer");
    id<MTLBuffer> out = [gDevice newBufferWithLength:kWidth * 16 options:MTLResourceStorageModeShared];
    if (texture == nil) {
        return;
    }
    const float *got = out.contents;
    uint32_t bad = 0;
    if (dispatch(@"feature_texture_buffer_read", texture, out, kWidth)) {
        for (int i = 0; i < kWidth * 4; i++) {
            bad += fabsf(got[i] - ((float)texels[i] / 255.0f * 2.0f + kWidth)) < 1e-4f * kWidth ? 0 : 1;
        }
        check(bad == 0, [NSString stringWithFormat:@"texture buffer read (%u wrong)", bad]);
    }
    // 셰이더가 쓴 값이 복사 없이 버퍼 메모리에 바로 있다
    if (dispatch(@"feature_texture_buffer_write", texture, nil, kWidth)) {
        bad = 0;
        for (int i = 0; i < kWidth; i++) {
            bad += texels[i * 4] == i && abs(texels[i * 4 + 1] - 128) <= 1 && texels[i * 4 + 2] == 0 && texels[i * 4 + 3] == 255 ? 0 : 1;
        }
        check(bad == 0, [NSString stringWithFormat:@"texture buffer write reaches the buffer (%u wrong)", bad]);
    }
    // 장치가 만든 texture buffer와 정수 형식, CPU 접근
    d.pixelFormat = MTLPixelFormatRGBA32Uint;
    id<MTLTexture> own = [gDevice newTextureWithDescriptor:d];
    check(own != nil && own.buffer == nil, @"texture buffer from the device");
    if (own != nil) {
        uint32_t values[kWidth * 4], back[kWidth * 4] = {0};
        for (uint32_t i = 0; i < kWidth * 4; i++) {
            values[i] = i * 0x01010101u;
        }
        [own replaceRegion:MTLRegionMake1D(0, kWidth) mipmapLevel:0 withBytes:values bytesPerRow:sizeof values];
        [own getBytes:back bytesPerRow:sizeof back fromRegion:MTLRegionMake1D(0, kWidth) mipmapLevel:0];
        check(memcmp(values, back, sizeof values) == 0, @"texture buffer replaceRegion and getBytes");
        if (dispatch(@"feature_texture_buffer_uint", own, out, kWidth)) {
            const uint32_t *u = out.contents;
            bad = 0;
            for (uint32_t i = 0; i < kWidth * 4; i++) {
                bad += u[i] == values[i] + 1 ? 0 : 1;
            }
            check(bad == 0, [NSString stringWithFormat:@"uint texture buffer read (%u wrong)", bad]);
        }
        check([own newTextureViewWithPixelFormat:MTLPixelFormatRGBA32Sint] == nil, @"view of a texture buffer is refused");
    }
    // 종류가 다른 텍스처를 묶으면 틀린 결과 대신 오류로 끝난다
    id<MTLTexture> flat = [gDevice newTextureWithDescriptor:[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                                              width:4 height:4 mipmapped:NO]];
    id<MTLComputePipelineState> pipeline = kernel(gFixtures, @"feature_texture_buffer_read");
    id<MTLCommandBuffer> commands = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> e = [commands computeCommandEncoder];
    [e setComputePipelineState:pipeline];
    [e setTexture:flat atIndex:0];
    [e setBuffer:out offset:0 atIndex:0];
    [e dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
    [e endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    check(commands.status == MTLCommandBufferStatusError, @"2D texture for a texture buffer argument is an error");
}

#pragma mark - 깊이 clamp·선으로 채우기

enum { kTarget = 32 };

// 삼각형 하나를 그리고 칠해진 픽셀 수를 준다. -1이면 실패.
static int drawTriangle(const float *positions, MTLDepthClipMode clip, MTLTriangleFillMode fill, float *depthOut, BOOL *center)
{
    static id<MTLRenderPipelineState> pipeline;
    NSError *error = nil;
    if (pipeline == nil) {
        MTLRenderPipelineDescriptor *d = [[MTLRenderPipelineDescriptor alloc] init];
        d.vertexFunction = [gLibrary newFunctionWithName:@"triangle"];
        d.fragmentFunction = [gLibrary newFunctionWithName:@"white"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatR8Unorm;
        d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        pipeline = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
        check(pipeline != nil, [NSString stringWithFormat:@"triangle pipeline (%@)", error.localizedDescription]);
    }
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm width:kTarget height:kTarget mipmapped:NO];
    t.usage = MTLTextureUsageRenderTarget;
    t.storageMode = MTLStorageModePrivate;
    id<MTLTexture> color = [gDevice newTextureWithDescriptor:t];
    t.pixelFormat = MTLPixelFormatDepth32Float;
    id<MTLTexture> depth = [gDevice newTextureWithDescriptor:t];
    MTLDepthStencilDescriptor *s = [[MTLDepthStencilDescriptor alloc] init];
    s.depthWriteEnabled = YES;
    id<MTLDepthStencilState> state = [gDevice newDepthStencilStateWithDescriptor:s];
    id<MTLBuffer> out = [gDevice newBufferWithLength:kTarget * kTarget * 5 + 1024 options:MTLResourceStorageModeShared];
    if (pipeline == nil || color == nil || depth == nil) {
        return -1;
    }
    const NSUInteger depthOffset = kTarget * kTarget;
    const BOOL done = run(@"triangle", ^(id<MTLCommandBuffer> commands) {
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = color;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.depthAttachment.texture = depth;
        pass.depthAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.storeAction = MTLStoreActionStore;
        pass.depthAttachment.clearDepth = 0.25;
        id<MTLRenderCommandEncoder> e = [commands renderCommandEncoderWithDescriptor:pass];
        [e setRenderPipelineState:pipeline];
        [e setDepthStencilState:state];
        [e setDepthClipMode:clip];
        [e setTriangleFillMode:fill];
        [e setVertexBytes:positions length:12 * sizeof(float) atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding];
        id<MTLBlitCommandEncoder> b = [commands blitCommandEncoder];
        const MTLSize size = MTLSizeMake(kTarget, kTarget, 1);
        [b copyFromTexture:color sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:size toBuffer:out
            destinationOffset:0 destinationBytesPerRow:kTarget destinationBytesPerImage:depthOffset];
        [b copyFromTexture:depth sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:size toBuffer:out
            destinationOffset:depthOffset destinationBytesPerRow:kTarget * 4 destinationBytesPerImage:depthOffset * 4];
        [b endEncoding];
    });
    if (!done) {
        return -1;
    }
    int covered = 0;
    const uint8_t *pixels = out.contents;
    for (int i = 0; i < kTarget * kTarget; i++) {
        covered += pixels[i] == 255 ? 1 : 0;
    }
    const int middle = kTarget / 2 * kTarget + kTarget / 2;
    memcpy(depthOut, pixels + depthOffset + middle * 4, sizeof *depthOut);
    *center = pixels[middle] == 255;
    return covered;
}

static void testRaster(void)
{
    static const float kBeyond[12] = {-1, -1, 1.5f, 1, 3, -1, 1.5f, 1, -1, 3, 1.5f, 1};    // 화면을 덮고 z = 1.5
    static const float kNegative[12] = {-1, -1, -0.5f, 1, 3, -1, -0.5f, 1, -1, 3, -0.5f, 1};
    static const float kInside[12] = {-0.75f, -0.75f, 0.5f, 1, 0.75f, -0.75f, 0.5f, 1, 0, 0.75f, 0.5f, 1};
    float depth = 0;
    BOOL center = NO;
    int covered = drawTriangle(kBeyond, MTLDepthClipModeClip, MTLTriangleFillModeFill, &depth, &center);
    check(covered == 0 && depth == 0.25f, [NSString stringWithFormat:@"clip: z = 1.5 draws nothing (%d pixels, depth %g)", covered, (double)depth]);
    covered = drawTriangle(kBeyond, MTLDepthClipModeClamp, MTLTriangleFillModeFill, &depth, &center);
    check(covered == kTarget * kTarget && depth == 1.0f, [NSString stringWithFormat:@"clamp: z = 1.5 → depth 1 (%d, %g)", covered, (double)depth]);
    covered = drawTriangle(kNegative, MTLDepthClipModeClamp, MTLTriangleFillModeFill, &depth, &center);
    check(covered == kTarget * kTarget && depth == 0.0f, [NSString stringWithFormat:@"clamp: z = -0.5 → depth 0 (%d, %g)", covered, (double)depth]);
    const int filled = drawTriangle(kInside, MTLDepthClipModeClip, MTLTriangleFillModeFill, &depth, &center);
    check(filled > 200 && center && depth == 0.5f, [NSString stringWithFormat:@"fill: %d pixels", filled]);
    const int lines = drawTriangle(kInside, MTLDepthClipModeClip, MTLTriangleFillModeLines, &depth, &center);
    check(lines > 40 && lines < filled / 2 && !center, [NSString stringWithFormat:@"lines: %d of %d pixels, center empty", lines, filled]);
    const int again = drawTriangle(kInside, MTLDepthClipModeClip, MTLTriangleFillModeFill, &depth, &center);
    check(again == filled, @"fill again after lines");
}

#pragma mark - 다중 표본 (WI-30.007)

enum { kSamples = 4, kMSTarget = 16 };
// 표준 4표본 위치(Metal의 기본 위치와 Vulkan standardSampleLocations가 같다)
static const float kSamplePositions[kSamples][2] = {{0.375f, 0.125f}, {0.875f, 0.375f}, {0.125f, 0.625f}, {0.625f, 0.875f}};
// 화면 좌표(픽셀)의 삼각형. 픽셀·표본 위치를 지나지 않는 모서리를 고른다.
static const float kTrianglePixels[3][2] = {{1.3f, 1.7f}, {14.6f, 4.2f}, {5.1f, 14.9f}};

static BOOL insideTriangle(float x, float y)
{
    int positive = 0, negative = 0;
    for (int i = 0; i < 3; i++) {
        const float *a = kTrianglePixels[i], *b = kTrianglePixels[(i + 1) % 3];
        const float side = (b[0] - a[0]) * (y - a[1]) - (b[1] - a[1]) * (x - a[0]);
        positive += side > 0 ? 1 : 0;
        negative += side < 0 ? 1 : 0;
    }
    return positive == 0 || negative == 0;
}

// 깊이는 화면에서 선형: z = 0.2 + 0.6 * x / 폭 (정점의 z로 넣는다)
// 래스터라이저는 정점을 1/256 픽셀 단위로 맞추므로 깊이가 기울기(0.6 / 폭) × 1/256만큼 다를 수 있다.
static const float kDepthTolerance = 0.6f / kMSTarget / 256.0f;
static float depthAt(float x)
{
    return 0.2f + 0.6f * x / kMSTarget;
}

static id<MTLTexture> target(MTLPixelFormat format, NSUInteger samples)
{
    MTLTextureDescriptor *d = [[MTLTextureDescriptor alloc] init];
    d.textureType = samples > 1 ? MTLTextureType2DMultisample : MTLTextureType2D;
    d.pixelFormat = format;
    d.width = d.height = kMSTarget;
    d.sampleCount = samples;
    d.storageMode = samples > 1 ? MTLStorageModePrivate : MTLStorageModeManaged;
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    return [gDevice newTextureWithDescriptor:d];
}

static id<MTLRenderPipelineState> samplePipeline(NSString *fragment, BOOL depth, NSUInteger samples)
{
    NSError *error = nil;
    MTLRenderPipelineDescriptor *d = [[MTLRenderPipelineDescriptor alloc] init];
    d.vertexFunction = [gFixtures newFunctionWithName:@"feature_vertex"];
    d.fragmentFunction = [gFixtures newFunctionWithName:fragment];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    d.depthAttachmentPixelFormat = depth ? MTLPixelFormatDepth32Float : MTLPixelFormatInvalid;
    d.rasterSampleCount = samples;
    id<MTLRenderPipelineState> state = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
    check(state != nil, [NSString stringWithFormat:@"%@ with %lu samples (%@)", fragment, (unsigned long)samples, error.localizedDescription]);
    return state;
}

// 삼각형을 4표본으로 그리고 color(표본마다)와 resolved(해결)를 남긴다. deferred면 저장 동작을 인코더에서 정한다.
static void drawSamples(NSString *what, id<MTLRenderPipelineState> state, id<MTLTexture> color, id<MTLTexture> resolved, id<MTLTexture> depth,
                        id<MTLTexture> resolvedDepth, MTLMultisampleDepthResolveFilter filter, BOOL deferred, BOOL barrier)
{
    float values[12];
    float *const positions = values;  // 블록은 배열을 담지 못한다. run은 끝날 때까지 기다리므로 포인터로 충분하다
    for (int i = 0; i < 3; i++) {
        positions[i * 4] = kTrianglePixels[i][0] / kMSTarget * 2 - 1;
        positions[i * 4 + 1] = 1 - kTrianglePixels[i][1] / kMSTarget * 2;
        positions[i * 4 + 2] = depthAt(kTrianglePixels[i][0]);
        positions[i * 4 + 3] = 1;
    }
    MTLDepthStencilDescriptor *s = [[MTLDepthStencilDescriptor alloc] init];
    s.depthWriteEnabled = depth != nil;
    id<MTLDepthStencilState> depthState = [gDevice newDepthStencilStateWithDescriptor:s];
    run(what, ^(id<MTLCommandBuffer> commands) {
        static const float kWhite[4] = {1, 1, 1, 1};
        const MTLStoreAction store = deferred ? MTLStoreActionUnknown : MTLStoreActionStoreAndMultisampleResolve;
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = color;
        pass.colorAttachments[0].resolveTexture = resolved;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].storeAction = store;
        if (depth != nil) {
            pass.depthAttachment.texture = depth;
            pass.depthAttachment.resolveTexture = resolvedDepth;
            pass.depthAttachment.depthResolveFilter = filter;
            pass.depthAttachment.loadAction = MTLLoadActionClear;
            pass.depthAttachment.storeAction = store;
            pass.depthAttachment.clearDepth = 1;
        }
        id<MTLRenderCommandEncoder> e = [commands renderCommandEncoderWithDescriptor:pass];
        [e setRenderPipelineState:state];
        [e setDepthStencilState:depthState];
        [e setVertexBytes:positions length:sizeof values atIndex:0];
        [e setVertexBytes:kWhite length:sizeof kWhite atIndex:1];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        if (barrier) {
            // 패스를 나눠도 해결은 끝에서 한 번 한다
            [e memoryBarrierWithScope:MTLBarrierScopeRenderTargets afterStages:MTLRenderStageFragment beforeStages:MTLRenderStageFragment];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        }
        if (deferred) {
            [e setColorStoreAction:MTLStoreActionStoreAndMultisampleResolve atIndex:0];
            if (depth != nil) {
                [e setDepthStoreAction:MTLStoreActionStoreAndMultisampleResolve];
            }
        }
        [e endEncoding];
        if (depth == nil) {
            id<MTLBlitCommandEncoder> b = [commands blitCommandEncoder];
            [b synchronizeResource:resolved];
            [b endEncoding];
        }
    });
}

// 해결한 색의 빨강이 (덮인 표본 수 / 4) × scale인지. 다른 픽셀 수.
static uint32_t wrongPixels(id<MTLTexture> resolved, float scale)
{
    uint8_t pixels[kMSTarget * kMSTarget * 4];
    [resolved getBytes:pixels bytesPerRow:kMSTarget * 4 fromRegion:MTLRegionMake2D(0, 0, kMSTarget, kMSTarget) mipmapLevel:0];
    uint32_t bad = 0;
    for (int y = 0; y < kMSTarget; y++) {
        for (int x = 0; x < kMSTarget; x++) {
            float sum = 0;
            for (int s = 0; s < kSamples; s++) {
                sum += insideTriangle((float)x + kSamplePositions[s][0], (float)y + kSamplePositions[s][1]) ? 1 : 0;
            }
            bad += fabsf((float)pixels[(y * kMSTarget + x) * 4] - sum / kSamples * scale * 255) <= 1.01f ? 0 : 1;
        }
    }
    return bad;
}

static void testMultisample(void)
{
    check([gDevice supportsTextureSampleCount:1] && [gDevice supportsTextureSampleCount:kSamples] && ![gDevice supportsTextureSampleCount:3],
          @"supportsTextureSampleCount");
    id<MTLTexture> color = target(MTLPixelFormatRGBA8Unorm, kSamples), resolved = target(MTLPixelFormatRGBA8Unorm, 1);
    id<MTLTexture> depth = target(MTLPixelFormatDepth32Float, kSamples);
    check(color != nil && color.sampleCount == kSamples && color.textureType == MTLTextureType2DMultisample && depth != nil, @"4x textures");
    id<MTLRenderPipelineState> plain = samplePipeline(@"feature_fragment", NO, kSamples);
    if (color == nil || depth == nil || plain == nil) {
        return;
    }
    drawSamples(@"4x resolve", plain, color, resolved, nil, nil, 0, NO, NO);
    uint32_t bad = wrongPixels(resolved, 1);
    check(bad == 0, [NSString stringWithFormat:@"4x resolve averages the covered samples (%u wrong pixels)", bad]);

    // 저장한 다중 표본 텍스처를 compute로 표본마다 읽는다
    id<MTLComputePipelineState> read = kernel(gFixtures, @"feature_ms_read"), readDepth = kernel(gFixtures, @"feature_ms_depth");
    id<MTLBuffer> out = [gDevice newBufferWithLength:kMSTarget * kMSTarget * kSamples * 16 options:MTLResourceStorageModeShared];
    void (^readInto)(id<MTLComputePipelineState>, id<MTLTexture>) = ^(id<MTLComputePipelineState> state, id<MTLTexture> texture) {
        memset(out.contents, 0xFF, out.length);
        run(@"read samples", ^(id<MTLCommandBuffer> commands) {
            id<MTLComputeCommandEncoder> e = [commands computeCommandEncoder];
            [e setComputePipelineState:state];
            [e setTexture:texture atIndex:0];
            [e setBuffer:out offset:0 atIndex:0];
            [e dispatchThreadgroups:MTLSizeMake(kMSTarget, kMSTarget, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
            [e endEncoding];
        });
    };
    if (read != nil && readDepth != nil) {
        readInto(read, color);
        const float(*samples)[4] = out.contents;
        bad = 0;
        for (int i = 0; i < kMSTarget * kMSTarget * kSamples; i++) {
            const int pixel = i / kSamples;
            const float *p = kSamplePositions[i % kSamples];
            const BOOL covered = insideTriangle((float)(pixel % kMSTarget) + p[0], (float)(pixel / kMSTarget) + p[1]);
            bad += samples[i][0] == (covered ? 1.0f : 0.0f) ? 0 : 1;
        }
        check(bad == 0, [NSString stringWithFormat:@"texture2d_ms reads every sample (%u wrong)", bad]);
    }
    drawSamples(@"4x deferred store", plain, color, resolved, nil, nil, 0, YES, NO);
    check(wrongPixels(resolved, 1) == 0, @"4x resolve chosen with setColorStoreAction");
    if (getenv("MTL_DEBUG_LAYER") == NULL) {  // 렌더 장벽도 패밀리로 막힌다
        drawSamples(@"4x with a barrier", plain, color, resolved, nil, nil, 0, NO, YES);
        check(wrongPixels(resolved, 1) == 0, @"4x resolve after a render barrier");
    }

    // 표본 번호: 빨강 = 번호 / 4. 모두 덮인 픽셀(5, 6)의 평균은 (0 + 1 + 2 + 3) / 16
    id<MTLRenderPipelineState> numbered = samplePipeline(@"feature_sample_id", NO, kSamples), masked = samplePipeline(@"feature_sample_mask", NO, kSamples);
    uint8_t pixel[4];
    if (numbered != nil) {
        drawSamples(@"sample id", numbered, color, resolved, nil, nil, 0, NO, NO);
        [resolved getBytes:pixel bytesPerRow:4 fromRegion:MTLRegionMake2D(5, 6, 1, 1) mipmapLevel:0];
        check(abs(pixel[0] - 96) <= 1 && pixel[1] == 255, [NSString stringWithFormat:@"sample_id average %u (want 96)", pixel[0]]);
    }
    if (masked != nil) {
        drawSamples(@"sample mask", masked, color, resolved, nil, nil, 0, NO, NO);
        [resolved getBytes:pixel bytesPerRow:4 fromRegion:MTLRegionMake2D(5, 6, 1, 1) mipmapLevel:0];
        check(abs(pixel[0] - 128) <= 1, [NSString stringWithFormat:@"sample_mask keeps 2 of 4 samples: %u (want 128)", pixel[0]]);
    }

    if (getenv("MTL_DEBUG_LAYER") != NULL) {
        return;  // 깊이 해결은 패밀리로 막히고, 그 뒤는 일부러 틀리게 쓰는 검사라 검증 레이어가 중단한다
    }
    // 깊이 해결: 픽셀 안 네 표본의 깊이 가운데 첫 표본·최소·최대
    id<MTLRenderPipelineState> withDepth = samplePipeline(@"feature_fragment", YES, kSamples);
    id<MTLTexture> flat = target(MTLPixelFormatDepth32Float, 1);
    const float low = depthAt(5.125f), high = depthAt(5.875f), first = depthAt(5.375f), last = depthAt(5.625f);
    const struct { MTLMultisampleDepthResolveFilter filter; float want; const char *name; } filters[] = {
        {MTLMultisampleDepthResolveFilterSample0, first, "sample0"}, {MTLMultisampleDepthResolveFilterMin, low, "min"},
        {MTLMultisampleDepthResolveFilterMax, high, "max"}};
    id<MTLBuffer> depths = [gDevice newBufferWithLength:kMSTarget * kMSTarget * 4 options:MTLResourceStorageModeShared];
    for (size_t i = 0; withDepth != nil && i < sizeof filters / sizeof filters[0]; i++) {
        drawSamples(@"depth resolve", withDepth, color, resolved, depth, flat, filters[i].filter, i == 1, NO);
        run(@"copy depth", ^(id<MTLCommandBuffer> commands) {
            id<MTLBlitCommandEncoder> b = [commands blitCommandEncoder];
            [b copyFromTexture:flat sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(kMSTarget, kMSTarget, 1)
                      toBuffer:depths destinationOffset:0 destinationBytesPerRow:kMSTarget * 4 destinationBytesPerImage:kMSTarget * kMSTarget * 4];
            [b endEncoding];
        });
        const float got = ((const float *)depths.contents)[6 * kMSTarget + 5];
        check(fabsf(got - filters[i].want) < kDepthTolerance, [NSString stringWithFormat:@"depth resolve %s: %g (want %g)", filters[i].name, (double)got, (double)filters[i].want]);
    }
    if (withDepth != nil && readDepth != nil) {
        readInto(readDepth, depth);
        const float got = ((const float *)out.contents)[6 * kMSTarget + 5];
        check(fabsf(got - (first + last)) < 2 * kDepthTolerance, [NSString stringWithFormat:@"depth2d_ms read %g (want %g)", (double)got, (double)(first + last)]);
    }

    // 표본 수가 다르면 오류, 정수 형식은 정수로 지움
    id<MTLCommandBuffer> commands = [gQueue commandBuffer];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = resolved;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [commands renderCommandEncoderWithDescriptor:pass];
    [e setRenderPipelineState:plain];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    check(commands.status == MTLCommandBufferStatusError, @"4x pipeline in a 1x pass is an error");
    id<MTLTexture> integers = target(MTLPixelFormatRGBA32Uint, 1);
    run(@"integer clear", ^(id<MTLCommandBuffer> c) {
        MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
        p.colorAttachments[0].texture = integers;
        p.colorAttachments[0].loadAction = MTLLoadActionClear;
        p.colorAttachments[0].storeAction = MTLStoreActionStore;
        p.colorAttachments[0].clearColor = MTLClearColorMake(7, 70000, 3, 1);
        [[c renderCommandEncoderWithDescriptor:p] endEncoding];
        id<MTLBlitCommandEncoder> b = [c blitCommandEncoder];
        [b synchronizeResource:integers];
        [b endEncoding];
    });
    uint32_t value[4] = {0};
    [integers getBytes:value bytesPerRow:16 fromRegion:MTLRegionMake2D(3, 3, 1, 1) mipmapLevel:0];
    check(value[0] == 7 && value[1] == 70000 && value[2] == 3 && value[3] == 1, [NSString stringWithFormat:@"uint clear: %u %u", value[0], value[1]]);
}

#pragma mark - 가림 질의·병렬 렌더 인코더 (WI-30.008)

// 픽셀 사각형(왼쪽 위 원점) 하나를 덮는 삼각형 두 개. 깊이 z.
static void setQuad(id<MTLRenderCommandEncoder> e, float x, float y, float w, float h, float z)
{
    const float left = x / kMSTarget * 2 - 1, right = (x + w) / kMSTarget * 2 - 1;
    const float top = 1 - y / kMSTarget * 2, bottom = 1 - (y + h) / kMSTarget * 2;
    const float v[24] = {left, top, z, 1, right, top, z, 1, left, bottom, z, 1, right, top, z, 1, right, bottom, z, 1, left, bottom, z, 1};
    [e setVertexBytes:v length:sizeof v atIndex:0];
}

static MTLRenderPassDescriptor *plainPass(id<MTLTexture> color, id<MTLTexture> depth)
{
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = color;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    if (depth != nil) {
        pass.depthAttachment.texture = depth;
        pass.depthAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.clearDepth = 1;
    }
    return pass;
}

static const float *colorFor(int i)
{
    static float values[32][4];
    values[i][0] = (float)(i * 8) / 255.0f;
    values[i][1] = (float)(255 - i * 5) / 255.0f;
    values[i][2] = (i & 1) != 0 ? 1.0f : 0.25f;
    values[i][3] = 1.0f;
    return values[i];
}

static void testVisibility(void)
{
    id<MTLRenderPipelineState> one = samplePipeline(@"feature_fragment", YES, 1), four = samplePipeline(@"feature_fragment", NO, kSamples);
    MTLDepthStencilDescriptor *s = [[MTLDepthStencilDescriptor alloc] init];
    s.depthCompareFunction = MTLCompareFunctionLess;
    s.depthWriteEnabled = YES;
    id<MTLDepthStencilState> less = [gDevice newDepthStencilStateWithDescriptor:s];
    id<MTLBuffer> results = [gDevice newBufferWithLength:64 options:MTLResourceStorageModeShared];
    memset(results.contents, 0xEE, results.length);
    id<MTLTexture> color = target(MTLPixelFormatRGBA8Unorm, 1), depth = target(MTLPixelFormatDepth32Float, 1);
    if (one == nil || four == nil) {
        return;
    }
    run(@"visibility", ^(id<MTLCommandBuffer> commands) {
        MTLRenderPassDescriptor *pass = plainPass(color, depth);
        pass.visibilityResultBuffer = results;
        id<MTLRenderCommandEncoder> e = [commands renderCommandEncoderWithDescriptor:pass];
        [e setRenderPipelineState:one];
        [e setDepthStencilState:less];
        [e setVertexBytes:colorFor(1) length:16 atIndex:1];
        [e setVisibilityResultMode:MTLVisibilityResultModeCounting offset:8];
        setQuad(e, 2, 3, 5, 4, 0.5f);
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];  // 20 픽셀
        setQuad(e, 10, 10, 3, 3, 0.5f);
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];  // 같은 자리에 9 픽셀 더
        [e setVisibilityResultMode:MTLVisibilityResultModeCounting offset:16];
        setQuad(e, 2, 3, 5, 5, 0.7f);
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];  // 25 가운데 20은 가려짐
        [e setVisibilityResultMode:MTLVisibilityResultModeBoolean offset:24];
        setQuad(e, 2, 3, 5, 4, 0.9f);
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];  // 모두 가려짐
        [e setVisibilityResultMode:MTLVisibilityResultModeBoolean offset:32];
        setQuad(e, 0, 0, 1, 1, 0.9f);
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        [e setVisibilityResultMode:MTLVisibilityResultModeDisabled offset:0];
        setQuad(e, 0, 8, 8, 8, 0.1f);
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        [e endEncoding];
    });
    const uint64_t *r = results.contents;
    check(r[1] == 29 && r[2] == 5, [NSString stringWithFormat:@"visibility counting %llu (want 29), %llu (want 5)", r[1], r[2]]);
    check(r[3] == 0 && r[4] != 0, [NSString stringWithFormat:@"visibility boolean %llu (want 0), %llu (want nonzero)", r[3], r[4]]);
    check(r[0] == 0xEEEEEEEEEEEEEEEEull && r[5] == 0xEEEEEEEEEEEEEEEEull, @"visibility leaves other results alone");
    // 다중 표본에서는 표본을 센다
    id<MTLTexture> many = target(MTLPixelFormatRGBA8Unorm, kSamples);
    run(@"visibility 4x", ^(id<MTLCommandBuffer> commands) {
        MTLRenderPassDescriptor *pass = plainPass(many, nil);
        pass.visibilityResultBuffer = results;
        id<MTLRenderCommandEncoder> e = [commands renderCommandEncoderWithDescriptor:pass];
        [e setRenderPipelineState:four];
        [e setVertexBytes:colorFor(1) length:16 atIndex:1];
        [e setVisibilityResultMode:MTLVisibilityResultModeCounting offset:0];
        setQuad(e, 2, 3, 5, 4, 0.5f);
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        [e endEncoding];
    });
    check(r[0] == 80, [NSString stringWithFormat:@"visibility counts samples: %llu (want 80)", r[0]]);
    // 같은 자리를 나눠서 다시 쓰면 오류
    id<MTLCommandBuffer> commands = [gQueue commandBuffer];
    MTLRenderPassDescriptor *pass = plainPass(color, depth);
    pass.visibilityResultBuffer = results;
    id<MTLRenderCommandEncoder> e = [commands renderCommandEncoderWithDescriptor:pass];
    [e setVisibilityResultMode:MTLVisibilityResultModeCounting offset:0];
    [e setVisibilityResultMode:MTLVisibilityResultModeCounting offset:8];
    [e setVisibilityResultMode:MTLVisibilityResultModeCounting offset:0];
    [e endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    check(commands.status == MTLCommandBufferStatusError, @"visibility offset used twice is an error");
}

static void testParallel(void)
{
    enum { kEncoders = 8, kDraws = 16 };
    id<MTLRenderPipelineState> state = samplePipeline(@"feature_fragment", NO, 1);
    if (state == nil) {
        return;
    }
    // 겹치는 사각형을 순서대로 그린다. 순서가 바뀌면 그림이 달라진다.
    void (^drawPart)(id<MTLRenderCommandEncoder>, int) = ^(id<MTLRenderCommandEncoder> e, int part) {
        [e setRenderPipelineState:state];
        for (int i = 0; i < kDraws; i++) {
            const int n = part * kDraws + i;
            setQuad(e, (float)(n * 5 % 11), (float)(n * 7 % 9), 6, 7, 0.5f);
            float color[4];
            memcpy(color, colorFor(n % 32), sizeof color);
            [e setVertexBytes:color length:sizeof color atIndex:1];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        }
        [e endEncoding];
    };
    for (int i = 0; i < 32; i++) {
        (void)colorFor(i);  // 여러 스레드가 부르기 전에 채워 둔다
    }
    uint8_t images[2][kMSTarget * kMSTarget * 4];
    for (int pass = 0; pass < 2; pass++) {
        id<MTLTexture> color = target(MTLPixelFormatRGBA8Unorm, 1);
        run(pass == 0 ? @"serial draws" : @"parallel draws", ^(id<MTLCommandBuffer> commands) {
            if (pass == 0) {
                id<MTLRenderCommandEncoder> e = [commands renderCommandEncoderWithDescriptor:plainPass(color, nil)];
                [e setRenderPipelineState:state];
                for (int n = 0; n < kEncoders * kDraws; n++) {
                    setQuad(e, (float)(n * 5 % 11), (float)(n * 7 % 9), 6, 7, 0.5f);
                    [e setVertexBytes:colorFor(n % 32) length:16 atIndex:1];
                    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
                }
                [e endEncoding];
            } else {
                id<MTLParallelRenderCommandEncoder> parallel = [commands parallelRenderCommandEncoderWithDescriptor:plainPass(color, nil)];
                check(parallel != nil && parallel.device == gDevice, @"parallel render encoder");
                NSMutableArray *encoders = [NSMutableArray array];
                for (int i = 0; i < kEncoders; i++) {
                    [encoders addObject:[parallel renderCommandEncoder]];
                }
                dispatch_apply(kEncoders, DISPATCH_APPLY_AUTO, ^(size_t i) {
                    drawPart(encoders[kEncoders - 1 - i], kEncoders - 1 - (int)i);  // 만든 순서와 다른 순서로 채운다
                });
                [parallel endEncoding];
            }
            id<MTLBlitCommandEncoder> b = [commands blitCommandEncoder];
            [b synchronizeResource:color];
            [b endEncoding];
        });
        [color getBytes:images[pass] bytesPerRow:kMSTarget * 4 fromRegion:MTLRegionMake2D(0, 0, kMSTarget, kMSTarget) mipmapLevel:0];
    }
    check(memcmp(images[0], images[1], sizeof images[0]) == 0 && images[0][(5 * kMSTarget + 8) * 4 + 3] == 255, @"parallel encoders draw the same image as one encoder");
}

#pragma mark - argument buffer (WI-30.009·010)

static void testArgumentBuffer(void)
{
    enum { kCount = 16 };
    id<MTLFunction> function = [gArguments newFunctionWithName:@"feature_args_buffer"];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    MTLAutoreleasedArgument info = nil;
    id<MTLArgumentEncoder> encoder = [function newArgumentEncoderWithBufferIndex:0 reflection:&info];
    check(encoder != nil && encoder.encodedLength == 64 && encoder.alignment == 16 && encoder.device == gDevice, @"argument encoder layout");
    check(info != nil && info.bufferStructType.members.count == 6 && [info.bufferStructType memberByName:@"image"].dataType == MTLDataTypeTexture,
          @"argument encoder reflection");
#pragma clang diagnostic pop
    if (encoder == nil) {
        return;
    }
    const NSUInteger shared = MTLResourceStorageModeShared;
    // 배열로 놓은 argument buffer 두 개. 두 번째를 offset으로 묶는다
    id<MTLBuffer> arguments = [gDevice newBufferWithLength:encoder.encodedLength * 2 options:shared];
    id<MTLBuffer> in = [gDevice newBufferWithLength:kCount * 4 + 64 options:shared], out = [gDevice newBufferWithLength:kCount * 16 + 64 options:shared];
    uint32_t *source = (uint32_t *)((uint8_t *)in.contents + 64);
    for (uint32_t i = 0; i < kCount; i++) {
        source[i] = i * 100;
    }
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:4 height:1 mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> image = [gDevice newTextureWithDescriptor:d];
    uint8_t texels[16];
    for (int i = 0; i < 16; i++) {
        texels[i] = (uint8_t)(i * 15);
    }
    [image replaceRegion:MTLRegionMake2D(0, 0, 4, 1) mipmapLevel:0 withBytes:texels bytesPerRow:16];
    MTLSamplerDescriptor *sd = [[MTLSamplerDescriptor alloc] init];
    sd.supportArgumentBuffers = YES;
    id<MTLSamplerState> sampler = [gDevice newSamplerStateWithDescriptor:sd];
    const float scale[4] = {2, 3, 4, 5};
    for (NSUInteger element = 0; element < 2; element++) {
        [encoder setArgumentBuffer:arguments startOffset:0 arrayElement:element];
        [encoder setBuffer:out offset:64 atIndex:0];
        [encoder setBuffer:in offset:64 atIndex:1];
        *(uint32_t *)[encoder constantDataAtIndex:2] = element == 0 ? 7 : 9;
        memcpy([encoder constantDataAtIndex:3], scale, sizeof scale);
        [encoder setTexture:image atIndex:4];
        [encoder setSamplerState:sampler atIndex:5];
    }
    BOOL (^runKernel)(NSString *, NSUInteger, NSUInteger, id<MTLBuffer>, NSArray<id<MTLResource>> *, NSUInteger) =
        ^(NSString *name, NSUInteger slot, NSUInteger offset, id<MTLBuffer> direct, NSArray<id<MTLResource>> *used, NSUInteger count) {
            id<MTLComputePipelineState> pipeline = kernel(gArguments, name);
            return (BOOL)(pipeline != nil && run(name, ^(id<MTLCommandBuffer> commands) {
                id<MTLComputeCommandEncoder> e = [commands computeCommandEncoder];
                [e setComputePipelineState:pipeline];
                [e setBuffer:arguments offset:offset atIndex:slot];
                if (direct != nil) {
                    [e setBuffer:direct offset:0 atIndex:0];
                }
                for (id<MTLResource> resource in used) {
                    [e useResource:resource usage:MTLResourceUsageRead | MTLResourceUsageWrite];
                }
                [e dispatchThreadgroups:MTLSizeMake(count, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
                [e endEncoding];
            }));
        };
    if (runKernel(@"feature_args_buffer", 0, encoder.encodedLength, nil, @[in, out], kCount)) {
        const uint32_t *got = (const uint32_t *)((const uint8_t *)out.contents + 64);
        uint32_t bad = 0;
        for (uint32_t i = 0; i < kCount; i++) {
            bad += got[i] == i * 100 + 9 ? 0 : 1;
        }
        check(bad == 0, [NSString stringWithFormat:@"argument buffer: buffers and a constant (%u wrong, first %u)", bad, got[0]]);
    }
    if (runKernel(@"feature_args_texture", 2, 0, out, @[image], 4)) {
        const float *got = out.contents;
        uint32_t bad = 0;
        for (int i = 0; i < 16; i++) {
            bad += fabsf(got[i] - (float)texels[i] / 255.0f * scale[i % 4]) < 1e-4f ? 0 : 1;
        }
        check(bad == 0, [NSString stringWithFormat:@"argument buffer: texture and sampler (%u wrong)", bad]);
    }
    // 번호로 고르는 텍스처 배열(스레드마다 다른 번호)과 버퍼 배열
    id<MTLArgumentEncoder> array = [[gArguments newFunctionWithName:@"feature_args_array"] newArgumentEncoderWithBufferIndex:0];
    check(array != nil && array.encodedLength == 48, @"argument encoder of arrays");
    if (array != nil) {
        NSMutableArray<id<MTLResource>> *used = [NSMutableArray arrayWithObject:out];
        [array setArgumentBuffer:arguments offset:0];
        for (uint32_t t = 0; t < 4; t++) {
            id<MTLTexture> one = [gDevice newTextureWithDescriptor:d];
            const uint8_t texel[4] = {(uint8_t)(t * 40 + 10), (uint8_t)(200 - t * 30), 0, 255};
            [one replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:texel bytesPerRow:4];
            [array setTexture:one atIndex:t];
            [used addObject:one];
        }
        [array setBuffer:nil offset:0 atIndex:4];
        [array setBuffer:out offset:0 atIndex:5];
        if (runKernel(@"feature_args_array", 0, 0, nil, used, kCount)) {
            const float *got = out.contents;
            uint32_t bad = 0;
            for (uint32_t i = 0; i < kCount; i++) {
                const uint32_t t = i % 4;
                bad += fabsf(got[i * 4] * 255.0f - (float)(t * 40 + 10)) < 0.01f && fabsf(got[i * 4 + 1] * 255.0f - (float)(200 - t * 30)) < 0.01f ? 0 : 1;
            }
            check(bad == 0, [NSString stringWithFormat:@"argument buffer: arrays of textures and buffers (%u wrong)", bad]);
        }
    }
    // 렌더: 조각 함수가 argument buffer의 상수·텍스처를 읽는다. 장치에서 서술자로 만든 encoder의 배치도 같아야 한다
    NSMutableArray<MTLArgumentDescriptor *> *list = [NSMutableArray array];
    const MTLDataType types[6] = {MTLDataTypePointer, MTLDataTypePointer, MTLDataTypeUInt, MTLDataTypeFloat4, MTLDataTypeTexture, MTLDataTypeSampler};
    for (NSUInteger i = 0; i < 6; i++) {
        MTLArgumentDescriptor *a = [MTLArgumentDescriptor argumentDescriptor];
        a.index = i;
        a.dataType = types[i];
        [list addObject:a];
    }
    id<MTLArgumentEncoder> described = [gDevice newArgumentEncoderWithArguments:list];
    check(described != nil && described.encodedLength == 64, @"argument encoder from descriptors");
    MTLRenderPipelineDescriptor *rd = [[MTLRenderPipelineDescriptor alloc] init];
    rd.vertexFunction = [gFixtures newFunctionWithName:@"feature_vertex"];
    rd.fragmentFunction = [gArguments newFunctionWithName:@"feature_args_fragment"];
    rd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    NSError *error = nil;
    id<MTLRenderPipelineState> state = [gDevice newRenderPipelineStateWithDescriptor:rd error:&error];
    check(state != nil, [NSString stringWithFormat:@"argument buffer render pipeline (%@)", error.localizedDescription]);
    if (described != nil && state != nil) {
        const float half[4] = {0.5f, 0.25f, 0, 0};
        [described setArgumentBuffer:arguments offset:0];
        memcpy([described constantDataAtIndex:3], half, sizeof half);
        [described setTexture:image atIndex:4];
        [described setSamplerState:sampler atIndex:5];
        id<MTLTexture> color = target(MTLPixelFormatRGBA8Unorm, 1);
        run(@"argument buffer draw", ^(id<MTLCommandBuffer> commands) {
            static const float kColor[4] = {0.5f, 1, 1, 1};
            id<MTLRenderCommandEncoder> e = [commands renderCommandEncoderWithDescriptor:plainPass(color, nil)];
            [e setRenderPipelineState:state];
            setQuad(e, 0, 0, kMSTarget, kMSTarget, 0.5f);
            [e setVertexBytes:kColor length:sizeof kColor atIndex:1];
            [e setFragmentBuffer:arguments offset:0 atIndex:0];
            [e useResource:image usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            [e endEncoding];
            id<MTLBlitCommandEncoder> b = [commands blitCommandEncoder];
            [b synchronizeResource:color];
            [b endEncoding];
        });
        uint8_t pixel[4];
        [color getBytes:pixel bytesPerRow:4 fromRegion:MTLRegionMake2D(8, 8, 1, 1) mipmapLevel:0];
        // 가운데 표본은 세 번째 텍셀(120, 135, …): 0.5 × 0.5 + 120/255, 1 × 0.25 + 135/255
        check(abs(pixel[0] - 184) <= 1 && abs(pixel[1] - 199) <= 1, [NSString stringWithFormat:@"argument buffer draw: %u %u (want 184 199)", pixel[0], pixel[1]]);
    }
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        if (argc != 2) {
            fprintf(stderr, "usage: mtlfeature <repository>\n");
            return 2;
        }
        for (id<MTLDevice> candidate in MTLCopyAllDevices()) {
            if ([candidate.name isEqualToString:@(kDeviceName)]) {
                gDevice = candidate;
            }
        }
        if (gDevice == nil) {
            fprintf(stderr, "no %s device (VVMETAL_ENABLE=1?)\n", kDeviceName);
            return 2;
        }
        gQueue = [gDevice newCommandQueue];
        NSError *error = nil;
        gLibrary = [gDevice newLibraryWithSource:kSource options:nil error:&error];
        check(gLibrary != nil, [NSString stringWithFormat:@"test library (%@)", error.localizedDescription]);
        NSString *file = [@(argv[1]) stringByAppendingPathComponent:@"converter/tests/fixtures/appfeature.metal"];
        NSString *source = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:NULL];
        gFixtures = source != nil ? [gDevice newLibraryWithSource:source options:nil error:&error] : nil;
        check(gFixtures != nil, [NSString stringWithFormat:@"appfeature.metal library (%@)", error.localizedDescription]);
        file = [@(argv[1]) stringByAppendingPathComponent:@"converter/tests/fixtures/argbuffer.metal"];
        source = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:NULL];
        gArguments = source != nil ? [gDevice newLibraryWithSource:source options:nil error:&error] : nil;
        check(gArguments != nil, [NSString stringWithFormat:@"argbuffer.metal library (%@)", error.localizedDescription]);
        testBC();
        testCubeArray();
        if (getenv("MTL_DEBUG_LAYER") == NULL) {
            // 검증 레이어는 Shared 버퍼의 texture buffer와 깊이 clamp를 패밀리로 판단하는데 우리 장치는 패밀리를 답하지 않는다
            testTextureBuffer();
            testRaster();
        }
        testMultisample();
        if (getenv("MTL_DEBUG_LAYER") == NULL) {
            testVisibility();  // Counting은 패밀리로 막힌다
        }
        testParallel();
        if (getenv("MTL_DEBUG_LAYER") == NULL) {
            testArgumentBuffer();  // 검증 레이어는 우리 장치의 함수에 없는 인자 목록을 요구한다(MA-148)
        }
        printf("checks=%d failures=%d\n", gChecks, gFailures);
        return gFailures == 0 ? 0 : 1;
    }
}
