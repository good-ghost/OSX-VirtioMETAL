// 변환기가 새로 받는 셰이더 (WI-29.010b, REQ-132, METAL-ANALYSIS MA-137): 포인터·상수 배열·비트 함수 커널과, 배열·큐브·3D 텍스처의
// 표본·모으기·읽기·쓰기·크기, 상수가 아닌 텍셀 오프셋, 조각 함수의 깊이 출력을 CPU 값과 비교한다.
//   VVMETAL_ENABLE=1 mtlreach <converter/tests/fixtures/pointer.metal>   (같은 폴더의 linked_*.metal도 읽는다)
// 종료 코드: 0 = 모두 통과, 1 = 실패 있음, 2 = 장치 없음·인자 오류
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include "../../converter/tests/fixtures/pointer_reference.h"

static const char *const kDeviceName = "Virtio GPU";
static int gChecks, gFailures;
static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;

static void check(BOOL ok, NSString *what)
{
    gChecks++;
    if (!ok) {
        gFailures++;
        printf("FAIL %s\n", what.UTF8String);
    }
}

// Metal 검증 레이어가 켜졌는지(WI-29.011). 켜져 있으면 일부러 잘못 쓰는 항목은 레이어가 프로세스를 끝내므로 건너뛴다.
static BOOL validationLayerIsOn(void)
{
    const char *value = getenv("MTL_DEBUG_LAYER");
    return value != NULL && strcmp(value, "0") != 0;
}

typedef void (^Encode)(id<MTLComputeCommandEncoder> encoder);

static NSError *run(Encode encode)
{
    id<MTLCommandBuffer> commands = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
    encode(encoder);
    [encoder endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    return commands.error;
}

static id<MTLComputePipelineState> kernelNamed(id<MTLLibrary> library, NSString *name)
{
    NSError *error = nil;
    id<MTLComputePipelineState> pipeline = [gDevice newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&error];
    check(pipeline != nil, [NSString stringWithFormat:@"pipeline %@: %@", name, error.localizedDescription]);
    return pipeline;
}

#pragma mark - 버퍼 커널

static void testPointerKernels(id<MTLLibrary> library)
{
    for (uint32_t seed = 1; seed <= 4; seed++) {
        uint32_t in[kPointerInputs];
        pointerInput(in, seed * 7919);
        id<MTLBuffer> input = [gDevice newBufferWithBytes:in length:sizeof in options:MTLResourceStorageModeShared];
        id<MTLBuffer> output = [gDevice newBufferWithLength:kPointerThreads * kPointerWords * 4 options:MTLResourceStorageModeShared];
        const uint32_t *out = output.contents;
        Encode (^with)(id<MTLComputePipelineState>) = ^Encode(id<MTLComputePipelineState> pipeline) {
            return ^(id<MTLComputeCommandEncoder> e) {
                [e setComputePipelineState:pipeline];
                [e setBuffer:input offset:0 atIndex:0];
                [e setBuffer:output offset:0 atIndex:1];
                [e dispatchThreads:MTLSizeMake(kPointerThreads, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
            };
        };
        for (size_t k = 0; k < sizeof kPointerKernels / sizeof kPointerKernels[0]; k++) {
            id<MTLComputePipelineState> pipeline = kernelNamed(library, @(kPointerKernels[k].name));
            if (pipeline == nil) {
                continue;
            }
            NSError *error = run(with(pipeline));
            NSUInteger bad = 0;
            for (uint32_t i = 0; i < kPointerThreads; i++) {
                uint32_t want[kPointerWords];
                kPointerKernels[k].expected(in, i, want);
                bad += memcmp(out + i * kPointerWords, want, sizeof want) != 0;
            }
            check(error == nil && bad == 0, [NSString stringWithFormat:@"%s seed %u: %lu wrong %@", kPointerKernels[k].name, seed, (unsigned long)bad,
                                                                       error.localizedDescription ?: @""]);
        }
        id<MTLComputePipelineState> floats = kernelNamed(library, @"float_functions");
        if (floats != nil && run(with(floats)) == nil) {
            NSUInteger bad = 0;
            for (uint32_t i = 0; i < kPointerThreads; i++) {
                float want[kPointerWords];
                pointerFloatFunctions(in, i, want);
                const float *got = (const float *)out + i * kPointerWords;
                for (int k = 0; k < kPointerWords; k++) {
                    const BOOL skip = k == 3 && !pointerFloatComparable(in, i);
                    bad += !skip && !(fabsf(got[k] - want[k]) <= kPointerFloatTolerance * fmaxf(1, fabsf(want[k])));
                }
            }
            check(bad == 0, [NSString stringWithFormat:@"float_functions seed %u: %lu wrong", seed, (unsigned long)bad]);
        }
    }
}

// 파이프라인 서술자의 연결 함수(MPSGraph가 쓰는 방식, MA-137)
static void testLinkedFunctions(NSURL *folder)
{
    NSMutableDictionary<NSString *, id<MTLFunction>> *functions = [NSMutableDictionary dictionary];
    for (NSString *file in @[ @"linked_kernel.metal", @"linked_functions.metal" ]) {
        NSError *error = nil;
        NSString *source = [NSString stringWithContentsOfURL:[folder URLByAppendingPathComponent:file] encoding:NSUTF8StringEncoding error:&error];
        id<MTLLibrary> library = source == nil ? nil : [gDevice newLibraryWithSource:source options:nil error:&error];
        check(library != nil, [NSString stringWithFormat:@"%@: %@", file, error.localizedDescription]);
        for (NSString *name in library.functionNames) {
            functions[name] = [library newFunctionWithName:name];
        }
    }
    MTLComputePipelineDescriptor *descriptor = [MTLComputePipelineDescriptor new];
    descriptor.computeFunction = functions[@"linked_kernel"];
    NSError *error = nil;
    check([gDevice newComputePipelineStateWithDescriptor:descriptor options:0 reflection:NULL error:&error] == nil && error != nil,
          @"a kernel without its linked functions is refused");
    MTLLinkedFunctions *linked = [MTLLinkedFunctions new];
    if (functions[@"mixValues"] != nil && functions[@"storeScaled"] != nil) {
        linked.functions = @[ functions[@"mixValues"] ];
        linked.privateFunctions = @[ functions[@"storeScaled"] ];
    }
    descriptor.linkedFunctions = linked;
    id<MTLComputePipelineState> pipeline = [gDevice newComputePipelineStateWithDescriptor:descriptor options:0 reflection:NULL error:&error];
    check(pipeline != nil, [NSString stringWithFormat:@"linked pipeline: %@", error.localizedDescription]);
    if (pipeline == nil) {
        return;
    }
    uint32_t in[kPointerInputs];
    pointerInput(in, 31);
    const uint32_t *values = in;
    const uint32_t scale = 9;
    id<MTLBuffer> out = [gDevice newBufferWithLength:kPointerThreads * 4 options:MTLResourceStorageModeShared];
    NSError *failure = run(^(id<MTLComputeCommandEncoder> e) {
        [e setComputePipelineState:pipeline];
        [e setBytes:values length:kPointerInputs * 4 atIndex:0];
        [e setBuffer:out offset:0 atIndex:1];
        [e setBytes:&scale length:sizeof scale atIndex:2];
        [e dispatchThreads:MTLSizeMake(kPointerThreads, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
    });
    NSUInteger bad = 0;
    for (uint32_t i = 0; i < kPointerThreads; i++) {
        bad += ((const uint32_t *)out.contents)[i] != linkedExpected(in[i], scale, i);
    }
    check(failure == nil && bad == 0, [NSString stringWithFormat:@"linked kernel: %lu wrong %@", (unsigned long)bad, failure ?: @""]);
}

#pragma mark - 텍스처

static NSString *const kTextureSource =
    @"#include <metal_stdlib>\n"
     "using namespace metal;\n"
     "constexpr sampler nearest(filter::nearest, address::clamp_to_edge);\n"
     "kernel void array_sample(texture2d_array<float> t [[texture(0)]], texture2d_array<half> h [[texture(1)]],\n"
     "                         device float4 *out [[buffer(0)]], uint i [[thread_position_in_grid]]) {\n"
     "  const float2 c = (float2(i % 8, i / 8 % 4) + 0.5f) / float2(8, 4);\n"
     "  out[2 * i] = t.sample(nearest, c, i / 32);\n"
     "  out[2 * i + 1] = float4(h.sample(nearest, c, 2 - i / 32, int2(1, 0))); }\n"
     "kernel void cube_sample(texturecube<float> t [[texture(0)]], sampler s [[sampler(0)]], constant float3 *d [[buffer(1)]],\n"
     "                        device float4 *out [[buffer(0)]], uint i [[thread_position_in_grid]]) {\n"
     "  out[i] = t.sample(s, d[i], level(0)) + float4(0, 0, float(t.get_width()), float(t.get_num_mip_levels()) * 100); }\n"
     "kernel void array_read_write(texture2d_array<float, access::read> in [[texture(0)]], texture2d_array<float, access::write> out [[texture(1)]],\n"
     "                             device uint *size [[buffer(0)]], ushort3 p [[thread_position_in_grid]]) {\n"
     "  if (p.x < in.get_width() && p.y < in.get_height()) { out.write(in.read(p.xy, p.z) * 0.5f, p.xy, in.get_array_size() - 1 - p.z); }\n"
     "  if (all(p == ushort3(0))) { size[0] = in.get_width(); size[1] = in.get_height(); size[2] = in.get_array_size(); size[3] = out.get_array_size(); } }\n"
     "kernel void volume_copy(texture3d<uint, access::read> in [[texture(0)]], texture3d<uint, access::write> out [[texture(1)]],\n"
     "                        device uint *size [[buffer(0)]], uint3 p [[thread_position_in_grid]]) {\n"
     "  out.write(in.read(p) + uint4(p, 7), p.xyz);\n"
     "  if (all(p == 0)) { size[0] = in.get_width(); size[1] = in.get_height(); size[2] = in.get_depth(); } }\n"
     "kernel void gather_all(texture2d<float> t [[texture(0)]], texture2d_array<float> a [[texture(1)]], depth2d<float> z [[texture(2)]],\n"
     "                       sampler s [[sampler(0)]], device float4 *out [[buffer(0)]], uint i [[thread_position_in_grid]]) {\n"
     "  const float2 c = float2(i % 6 + 1, i / 6 + 1) / float2(8, 4);\n"
     "  out[4 * i] = t.gather(s, c);\n"
     "  out[4 * i + 1] = t.gather(s, c, int2(1, 0), component::y);\n"
     "  out[4 * i + 2] = a.gather(s, c, 2, int2(0), component::z);\n"
     "  out[4 * i + 3] = z.gather(s, c); }\n"
     "kernel void moving_offset(texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant int2 *o [[buffer(1)]],\n"
     "                          device float4 *out [[buffer(0)]], uint i [[thread_position_in_grid]]) {\n"
     "  out[i] = t.sample(s, float2(3.5f / 8, 1.5f / 4), o[i]); }\n"
     "struct V { float4 position [[position]]; float2 uv; };\n"
     "constant float2 kCorners[6] = {float2(0, 0), float2(1, 0), float2(0, 1), float2(1, 0), float2(1, 1), float2(0, 1)};\n"
     "vertex V corner(uint v [[vertex_id]]) { const float2 c = kCorners[v]; return {float4(c * 2 - 1, 0.25f, 1), float2(c.x, 1 - c.y)}; }\n"
     "struct F { float4 color [[color(0)]]; float depth [[depth(any)]]; };\n"
     "fragment F layered(V in [[stage_in]], texture2d_array<half> t [[texture(0)]], texturecube<float> c [[texture(1)]]) {\n"
     "  const uint layer = in.uv.x < 0.5f ? 0 : 2;\n"
     "  return {float4(float2(t.sample(nearest, in.uv, layer).xy), c.sample(nearest, float3(0, 0, 1)).xy), in.uv.x < 0.5f ? 0.75f : 0.125f}; }\n";

enum { kWidth = 8, kHeight = 4, kLayers = 3 };

// 텍셀 값: (x, y, 층, 식별값)을 실수로
static void texel(uint32_t x, uint32_t y, uint32_t layer, float out[4])
{
    out[0] = x;
    out[1] = 10 + y;
    out[2] = 100 * layer + x + y;
    out[3] = layer + 1;
}

static id<MTLTexture> makeTexture(MTLTextureType type, MTLPixelFormat format, NSUInteger width, NSUInteger height, NSUInteger depth, NSUInteger layers,
                                  MTLTextureUsage usage)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.textureType = type;
    d.pixelFormat = format;
    d.width = width;
    d.height = height;
    d.depth = depth;
    d.arrayLength = layers;
    d.usage = usage;
    d.storageMode = format == MTLPixelFormatDepth32Float ? MTLStorageModePrivate : MTLStorageModeManaged;
    return [gDevice newTextureWithDescriptor:d];
}

static id<MTLTexture> filledTexture(MTLTextureType type, NSUInteger width, NSUInteger height, NSUInteger layers, NSUInteger slices)
{
    id<MTLTexture> t = makeTexture(type, MTLPixelFormatRGBA32Float, width, height, 1, layers, MTLTextureUsageShaderRead);
    for (uint32_t layer = 0; layer < slices; layer++) {
        float data[kHeight * kWidth][4];
        for (uint32_t i = 0; i < width * height; i++) {
            texel(i % width, i / width, layer, data[i]);
        }
        [t replaceRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0 slice:layer withBytes:data bytesPerRow:width * 16 bytesPerImage:0];
    }
    return t;
}

static id<MTLSamplerState> samplerWith(MTLSamplerMinMagFilter filter, BOOL normalized)
{
    MTLSamplerDescriptor *d = [MTLSamplerDescriptor new];
    d.minFilter = d.magFilter = filter;
    d.normalizedCoordinates = normalized;
    return [gDevice newSamplerStateWithDescriptor:d];
}

static BOOL same(const float *got, const float *want)
{
    for (int k = 0; k < 4; k++) {
        if (!(fabsf(got[k] - want[k]) <= 1e-3f * fmaxf(1, fabsf(want[k])))) {
            return NO;
        }
    }
    return YES;
}

static void readBack(id<MTLTexture> texture)
{
    id<MTLCommandBuffer> commands = [gQueue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
    [blit synchronizeResource:texture];
    [blit endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
}

static void testArrayAndCube(id<MTLLibrary> library)
{
    id<MTLTexture> array = filledTexture(MTLTextureType2DArray, kWidth, kHeight, kLayers, kLayers);
    id<MTLBuffer> out = [gDevice newBufferWithLength:4096 options:MTLResourceStorageModeShared];
    const float(*got)[4] = out.contents;
    id<MTLComputePipelineState> sample = kernelNamed(library, @"array_sample");
    if (sample != nil) {
        NSError *error = run(^(id<MTLComputeCommandEncoder> e) {
            [e setComputePipelineState:sample];
            [e setTexture:array atIndex:0];
            [e setTexture:array atIndex:1];
            [e setBuffer:out offset:0 atIndex:0];
            [e dispatchThreads:MTLSizeMake(96, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
        });
        NSUInteger bad = 0;
        for (uint32_t i = 0; i < 96; i++) {
            float a[4], b[4];
            texel(i % 8, i / 8 % 4, i / 32, a);
            texel(MIN(i % 8 + 1, 7), i / 8 % 4, 2 - i / 32, b);
            bad += !same(got[2 * i], a) + !same(got[2 * i + 1], b);
        }
        check(error == nil && bad == 0, [NSString stringWithFormat:@"array sample: %lu wrong %@", (unsigned long)bad, error ?: @""]);
    }
    id<MTLTexture> cube = filledTexture(MTLTextureTypeCube, kHeight, kHeight, 1, 6);
    id<MTLComputePipelineState> cubeSample = kernelNamed(library, @"cube_sample");
    if (cubeSample != nil) {
        const float directions[6][4] = {{1, 0.25f, -0.25f}, {-1, 0.25f, 0.25f}, {0.25f, 1, -0.25f}, {0.25f, -1, 0.25f}, {0.25f, 0.25f, 1}, {-0.25f, 0.25f, -1}};
        const float *bytes = &directions[0][0];
        NSError *error = run(^(id<MTLComputeCommandEncoder> e) {
            [e setComputePipelineState:cubeSample];
            [e setTexture:cube atIndex:0];
            [e setSamplerState:samplerWith(MTLSamplerMinMagFilterNearest, YES) atIndex:0];
            [e setBuffer:out offset:0 atIndex:0];
            [e setBytes:bytes length:sizeof(float[6][4]) atIndex:1];
            [e dispatchThreads:MTLSizeMake(6, 1, 1) threadsPerThreadgroup:MTLSizeMake(6, 1, 1)];
        });
        NSUInteger bad = 0;
        for (uint32_t face = 0; face < 6; face++) {
            float want[4];
            texel(2, 1, face, want);  // 방향은 면마다 (u, v) = (0.625, 0.375) → 텍셀 (2, 1)
            want[2] += kHeight;
            want[3] += 100;
            bad += !same(got[face], want);
        }
        check(error == nil && bad == 0, [NSString stringWithFormat:@"cube sample: %lu wrong (first %g %g %g %g) %@", (unsigned long)bad, got[0][0],
                                                                   got[0][1], got[0][2], got[0][3], error ?: @""]);
    }
    id<MTLTexture> written = makeTexture(MTLTextureType2DArray, MTLPixelFormatRGBA32Float, kWidth, kHeight, 1, kLayers, MTLTextureUsageShaderWrite);
    id<MTLComputePipelineState> copy = kernelNamed(library, @"array_read_write");
    if (copy != nil) {
        NSError *error = run(^(id<MTLComputeCommandEncoder> e) {
            [e setComputePipelineState:copy];
            [e setTexture:array atIndex:0];
            [e setTexture:written atIndex:1];
            [e setBuffer:out offset:0 atIndex:0];
            [e dispatchThreads:MTLSizeMake(kWidth, kHeight, kLayers) threadsPerThreadgroup:MTLSizeMake(4, 4, 2)];
        });
        readBack(written);
        NSUInteger bad = 0;
        for (uint32_t layer = 0; layer < kLayers; layer++) {
            float data[kHeight * kWidth][4];
            [written getBytes:data bytesPerRow:kWidth * 16 bytesPerImage:0 fromRegion:MTLRegionMake2D(0, 0, kWidth, kHeight) mipmapLevel:0 slice:layer];
            for (uint32_t i = 0; i < kWidth * kHeight; i++) {
                float want[4];
                texel(i % kWidth, i / kWidth, kLayers - 1 - layer, want);
                for (int k = 0; k < 4; k++) {
                    want[k] *= 0.5f;
                }
                bad += !same(data[i], want);
            }
        }
        const uint32_t *size = out.contents;
        check(error == nil && bad == 0, [NSString stringWithFormat:@"array read and write: %lu wrong %@", (unsigned long)bad, error ?: @""]);
        check(size[0] == kWidth && size[1] == kHeight && size[2] == kLayers && size[3] == kLayers, @"array size");
    }
}

static void testVolume(id<MTLLibrary> library)
{
    enum { kSide = 4, kDepth = 3 };
    id<MTLTexture> in = makeTexture(MTLTextureType3D, MTLPixelFormatRGBA16Uint, kSide, kSide, kDepth, 1, MTLTextureUsageShaderRead);
    id<MTLTexture> out = makeTexture(MTLTextureType3D, MTLPixelFormatRGBA16Uint, kSide, kSide, kDepth, 1, MTLTextureUsageShaderWrite);
    uint16_t data[kDepth * kSide * kSide][4];
    for (int i = 0; i < kDepth * kSide * kSide; i++) {
        for (int k = 0; k < 4; k++) {
            data[i][k] = (uint16_t)(i * 11 + k);
        }
    }
    const MTLRegion region = MTLRegionMake3D(0, 0, 0, kSide, kSide, kDepth);
    [in replaceRegion:region mipmapLevel:0 slice:0 withBytes:data bytesPerRow:kSide * 8 bytesPerImage:kSide * kSide * 8];
    id<MTLComputePipelineState> copy = kernelNamed(library, @"volume_copy");
    if (copy == nil) {
        return;
    }
    id<MTLBuffer> size = [gDevice newBufferWithLength:16 options:MTLResourceStorageModeShared];
    NSError *error = run(^(id<MTLComputeCommandEncoder> e) {
        [e setComputePipelineState:copy];
        [e setTexture:in atIndex:0];
        [e setTexture:out atIndex:1];
        [e setBuffer:size offset:0 atIndex:0];
        [e dispatchThreads:MTLSizeMake(kSide, kSide, kDepth) threadsPerThreadgroup:MTLSizeMake(4, 2, 1)];
    });
    readBack(out);
    uint16_t got[kDepth * kSide * kSide][4];
    [out getBytes:got bytesPerRow:kSide * 8 bytesPerImage:kSide * kSide * 8 fromRegion:region mipmapLevel:0 slice:0];
    NSUInteger bad = 0;
    for (int i = 0; i < kDepth * kSide * kSide; i++) {
        const int add[4] = {i % kSide, i / kSide % kSide, i / kSide / kSide, 7};
        for (int k = 0; k < 4; k++) {
            bad += got[i][k] != data[i][k] + add[k];
        }
    }
    const uint32_t *s = size.contents;
    check(error == nil && bad == 0 && s[0] == kSide && s[1] == kSide && s[2] == kDepth,
          [NSString stringWithFormat:@"3D read and write: %lu wrong, size %u %u %u %@", (unsigned long)bad, s[0], s[1], s[2], error ?: @""]);
}

static id<MTLTexture> depthTexture(void)
{
    id<MTLTexture> depth = makeTexture(MTLTextureType2D, MTLPixelFormatDepth32Float, kWidth, kHeight, 1, 1,
                                       MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget);
    float values[kWidth * kHeight];
    for (int i = 0; i < kWidth * kHeight; i++) {
        values[i] = (float)i / 64;
    }
    id<MTLBuffer> source = [gDevice newBufferWithBytes:values length:sizeof values options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> commands = [gQueue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
    [blit copyFromBuffer:source sourceOffset:0 sourceBytesPerRow:kWidth * 4 sourceBytesPerImage:sizeof values sourceSize:MTLSizeMake(kWidth, kHeight, 1)
               toTexture:depth destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
    [blit endEncoding];
    [commands commit];
    return depth;
}

static void testGather(id<MTLLibrary> library)
{
    id<MTLComputePipelineState> gather = kernelNamed(library, @"gather_all");
    id<MTLTexture> flat = filledTexture(MTLTextureType2D, kWidth, kHeight, 1, 1), array = filledTexture(MTLTextureType2DArray, kWidth, kHeight, kLayers, kLayers);
    id<MTLTexture> depth = depthTexture();
    if (gather == nil) {
        return;
    }
    enum { kPoints = 18 };
    id<MTLBuffer> out = [gDevice newBufferWithLength:kPoints * 64 options:MTLResourceStorageModeShared];
    NSError *error = run(^(id<MTLComputeCommandEncoder> e) {
        [e setComputePipelineState:gather];
        [e setTexture:flat atIndex:0];
        [e setTexture:array atIndex:1];
        [e setTexture:depth atIndex:2];
        [e setSamplerState:samplerWith(MTLSamplerMinMagFilterLinear, YES) atIndex:0];
        [e setBuffer:out offset:0 atIndex:0];
        [e dispatchThreads:MTLSizeMake(kPoints, 1, 1) threadsPerThreadgroup:MTLSizeMake(6, 1, 1)];
    });
    const float(*got)[4] = out.contents;
    NSUInteger bad = 0;
    for (uint32_t i = 0; i < kPoints; i++) {
        // 텍셀 (x, y)와 (x + 1, y + 1) 사이의 모서리. 순서: (0,1) (1,1) (1,0) (0,0)
        const uint32_t x = i % 6, y = i / 6, order[4][2] = {{0, 1}, {1, 1}, {1, 0}, {0, 0}};
        float want[4][4];
        for (int k = 0; k < 4; k++) {
            float t[4];
            const uint32_t tx = x + order[k][0], ty = y + order[k][1];
            texel(tx, ty, 0, t);
            want[0][k] = t[0];
            texel(MIN(tx + 1, kWidth - 1u), ty, 0, t);
            want[1][k] = t[1];
            texel(tx, ty, 2, t);
            want[2][k] = t[2];
            want[3][k] = (float)(ty * kWidth + tx) / 64;
        }
        for (int k = 0; k < 4; k++) {
            bad += !same(got[4 * i + k], want[k]);
        }
    }
    check(error == nil && bad == 0, [NSString stringWithFormat:@"gather: %lu wrong %@", (unsigned long)bad, error ?: @""]);
}

static void testMovingOffset(id<MTLLibrary> library)
{
    id<MTLComputePipelineState> pipeline = kernelNamed(library, @"moving_offset");
    if (pipeline == nil) {
        return;
    }
    enum { kOffsets = 5 };
    const int32_t offsets[kOffsets][2] = {{0, 0}, {2, 1}, {-3, 0}, {1, -1}, {4, 2}};
    id<MTLTexture> flat = filledTexture(MTLTextureType2D, kWidth, kHeight, 1, 1);
    id<MTLBuffer> out = [gDevice newBufferWithLength:kOffsets * 16 options:MTLResourceStorageModeShared];
    const int32_t *bytes = &offsets[0][0];
    for (int pass = 0; pass < 2; pass++) {
        const BOOL normalized = pass == 0;
        id<MTLSamplerState> sampler = samplerWith(MTLSamplerMinMagFilterNearest, normalized);
        NSError *error = run(^(id<MTLComputeCommandEncoder> e) {
            [e setComputePipelineState:pipeline];
            [e setTexture:flat atIndex:0];
            [e setSamplerState:sampler atIndex:0];
            [e setBuffer:out offset:0 atIndex:0];
            [e setBytes:bytes length:sizeof(int32_t[kOffsets][2]) atIndex:1];
            [e dispatchThreads:MTLSizeMake(kOffsets, 1, 1) threadsPerThreadgroup:MTLSizeMake(kOffsets, 1, 1)];
        });
        if (!normalized) {
            check(error != nil, @"pixel-coordinate sampler with a moving offset is refused");
            break;
        }
        NSUInteger bad = 0;
        for (int i = 0; i < kOffsets; i++) {
            float want[4];
            texel((uint32_t)(3 + offsets[i][0]), (uint32_t)(1 + offsets[i][1]), 0, want);
            bad += !same((const float *)out.contents + 4 * i, want);
        }
        check(error == nil && bad == 0, [NSString stringWithFormat:@"moving offset: %lu wrong %@", (unsigned long)bad, error ?: @""]);
    }
}

// 조각 함수: 2D 배열·큐브 표본, 프로그램 안의 상수 배열로 만든 사각형, [[depth]] 출력
static void testFragment(id<MTLLibrary> library)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [library newFunctionWithName:@"corner"];
    d.fragmentFunction = [library newFunctionWithName:@"layered"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Float;
    d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    NSError *error = nil;
    id<MTLRenderPipelineState> pipeline = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
    check(pipeline != nil, [NSString stringWithFormat:@"fragment pipeline: %@", error.localizedDescription]);
    if (pipeline == nil) {
        return;
    }
    id<MTLTexture> color = makeTexture(MTLTextureType2D, MTLPixelFormatRGBA32Float, kWidth, kHeight, 1, 1, MTLTextureUsageRenderTarget);
    id<MTLTexture> depth = makeTexture(MTLTextureType2D, MTLPixelFormatDepth32Float, kWidth, kHeight, 1, 1, MTLTextureUsageRenderTarget);
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = color;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.depthAttachment.texture = depth;
    pass.depthAttachment.loadAction = MTLLoadActionClear;
    pass.depthAttachment.clearDepth = 0.5;
    MTLDepthStencilDescriptor *test = [MTLDepthStencilDescriptor new];
    test.depthCompareFunction = MTLCompareFunctionLess;  // 정점의 깊이 0.25면 모두 통과하고, 조각이 쓴 값이면 오른쪽 절반만 통과한다
    id<MTLCommandBuffer> commands = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> e = [commands renderCommandEncoderWithDescriptor:pass];
    [e setRenderPipelineState:pipeline];
    [e setDepthStencilState:[gDevice newDepthStencilStateWithDescriptor:test]];
    [e setFragmentTexture:filledTexture(MTLTextureType2DArray, kWidth, kHeight, kLayers, kLayers) atIndex:0];
    [e setFragmentTexture:filledTexture(MTLTextureTypeCube, kHeight, kHeight, 1, 6) atIndex:1];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    [e endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    readBack(color);
    float got[kWidth * kHeight][4];
    [color getBytes:got bytesPerRow:kWidth * 16 fromRegion:MTLRegionMake2D(0, 0, kWidth, kHeight) mipmapLevel:0];
    NSUInteger bad = 0;
    for (uint32_t i = 0; i < kWidth * kHeight; i++) {
        float want[4] = {0, 0, 0, 1};  // 지운 색(MTLClearColor 기본값)
        if (i % kWidth >= kWidth / 2) {
            float face[4];
            texel(i % kWidth, i / kWidth, 2, want);
            texel(2, 2, 4, face);  // +z 면의 가운데
            want[2] = face[0];
            want[3] = face[1];
        }
        bad += !same(got[i], want);
    }
    check(commands.error == nil && bad == 0, [NSString stringWithFormat:@"fragment: %lu wrong (first %g %g %g %g, last %g %g %g %g) %@", (unsigned long)bad,
                                                                        got[0][0], got[0][1], got[0][2], got[0][3], got[31][0], got[31][1], got[31][2],
                                                                        got[31][3], commands.error ?: @""]);
}

int main(int argc, const char **argv)
{
    @autoreleasepool {
        if (argc != 2) {
            fprintf(stderr, "usage: mtlreach <pointer.metal>\n");
            return 2;
        }
        for (id<MTLDevice> device in MTLCopyAllDevices()) {
            if ([device.name containsString:@(kDeviceName)]) {
                gDevice = device;
            }
        }
        if (gDevice == nil) {
            printf("no %s device\n", kDeviceName);
            return 2;
        }
        gQueue = [gDevice newCommandQueue];
        NSError *error = nil;
        NSString *source = [NSString stringWithContentsOfFile:@(argv[1]) encoding:NSUTF8StringEncoding error:&error];
        id<MTLLibrary> kernels = source == nil ? nil : [gDevice newLibraryWithSource:source options:nil error:&error];
        id<MTLLibrary> textures = [gDevice newLibraryWithSource:kTextureSource options:nil error:&error];
        if (kernels == nil || textures == nil) {
            printf("FAIL library: %s\n", error.description.UTF8String);
            return 1;
        }
        testPointerKernels(kernels);
        if (!validationLayerIsOn()) {  // 레이어는 함수 포인터를 지원하는 장치에서만 연결 함수를 허용한다
            testLinkedFunctions([NSURL fileURLWithPath:@(argv[1])].URLByDeletingLastPathComponent);
        }
        testArrayAndCube(textures);
        testVolume(textures);
        testGather(textures);
        testMovingOffset(textures);
        testFragment(textures);
        printf("mtlreach checks=%d failures=%d\n", gChecks, gFailures);
    }
    return gFailures == 0 ? 0 : 1;
}
