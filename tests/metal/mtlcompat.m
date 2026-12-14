// 일반 앱이 쓰는 Metal 기능의 호환성 조사 (WI-29.008, REQ-132, METAL-ANALYSIS MA-134).
//
// 기능 하나를 프로세스 하나로 실행해, 예외나 충돌이 나도 나머지를 계속 본다. 합격·불합격 시험이 아니라 무엇이 되고 무엇이 어떻게
// 안 되는지 나누는 도구다.
//   VVMETAL_ENABLE=1 mtlcompat            모든 기능을 차례로 실행하고 표로 출력
//   VVMETAL_ENABLE=1 mtlcompat <이름>     기능 하나만
//   VVMETAL_ENABLE=1 mtlcompat --device   장치가 답하는 이름·패밀리·한계값·공개 속성
// 분류: ok(결과가 맞음) refused(nil·오류로 거절) wrong(결과가 틀림) exception(예외) crash(신호) timeout(20초)
// 종료 코드: 전체 실행은 0, 하나만 실행하면 위 분류의 번호, 2 = 장치 없음·사용법
#import <CoreImage/CoreImage.h>
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <MetalKit/MetalKit.h>
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>
#import <MetalPerformanceShadersGraph/MetalPerformanceShadersGraph.h>
#include <spawn.h>
#include <sys/wait.h>

extern char **environ;

static const char *const kDeviceName = "Virtio GPU";
static const int kTimeoutSeconds = 20;

typedef NS_ENUM(int, Outcome) { kOK = 0, kNoDevice = 2, kRefused = 10, kWrong = 11, kException = 12 };

static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;

static Outcome refused(NSString *why)
{
    printf("%s", why.UTF8String);
    return kRefused;
}

static Outcome wrong(NSString *why)
{
    printf("%s", why.UTF8String);
    return kWrong;
}

static NSString *describe(NSError *error)
{
    NSString *text = error.localizedDescription ?: @"(오류 정보 없음)";
    text = [text stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    return text.length > 150 ? [text substringToIndex:150] : text;
}

static NSString *const kSource =
    @"#include <metal_stdlib>\n"
     "using namespace metal;\n"
     "constant int kScale [[function_constant(0)]];\n"
     "kernel void fill(device uint *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { out[i] = i * 3 + 1; }\n"
     "kernel void scaled(device int *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { out[i] = int(i) * kScale; }\n"
     "kernel void sizes(device uint4 *out [[buffer(0)]], uint i [[thread_position_in_grid]], uint n [[threads_per_threadgroup]],\n"
     "                  uint g [[threadgroup_position_in_grid]], uint l [[thread_position_in_threadgroup]]) { out[i] = uint4(i, n, g, l); }\n"
     "struct Args { device uint *out [[id(0)]]; constant uint &add [[id(1)]]; };\n"
     "kernel void indirect(constant Args &a [[buffer(0)]], uint i [[thread_position_in_grid]]) { a.out[i] = i + a.add; }\n"
     "kernel void writeTexture(texture2d<float, access::write> t [[texture(0)]], uint2 p [[thread_position_in_grid]]) {\n"
     "  t.write(float4(p.x / 255.0, p.y / 255.0, 0, 1), p); }\n"
     "kernel void readWrite(texture2d<float, access::read_write> t [[texture(0)]], uint2 p [[thread_position_in_grid]]) {\n"
     "  t.write(t.read(p) + float4(1), p); }\n"
     "struct V { float4 position [[position]]; float4 color; };\n"
     "vertex V corner(uint i [[vertex_id]], constant float4 &color [[buffer(0)]]) {\n"
     "  const float2 p[3] = {float2(-1, -1), float2(3, -1), float2(-1, 3)}; return {float4(p[i], 0, 1), color}; }\n"
     "fragment float4 plain(V in [[stage_in]]) { return in.color; }\n";

static id<MTLLibrary> library(NSError **error)
{
    return [gDevice newLibraryWithSource:kSource options:nil error:error];
}

static id<MTLFunction> function(NSString *name)
{
    return [library(NULL) newFunctionWithName:name];
}

static id<MTLBuffer> shared(NSUInteger length)
{
    return [gDevice newBufferWithLength:length options:MTLResourceStorageModeShared];
}

// 커맨드 버퍼 하나를 채워 실행한다. 끝났으면 nil, 아니면 이유.
static NSString *run(void (^encode)(id<MTLCommandBuffer> commands))
{
    id<MTLCommandBuffer> commands = [gQueue commandBuffer];
    if (commands == nil) {
        return @"commandBuffer nil";
    }
    encode(commands);
    [commands commit];
    [commands waitUntilCompleted];
    return commands.status == MTLCommandBufferStatusCompleted ? nil : describe(commands.error);
}

static MTLRenderPassDescriptor *clearPass(id<MTLTexture> target)
{
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = target;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    return pass;
}

static id<MTLTexture> texture(MTLPixelFormat format, NSUInteger side, MTLTextureUsage usage)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:side height:side mipmapped:NO];
    d.usage = usage;
    d.storageMode = MTLStorageModeManaged;
    return [gDevice newTextureWithDescriptor:d];
}

static MTLRenderPipelineDescriptor *renderDescriptor(void)
{
    MTLRenderPipelineDescriptor *d = [[MTLRenderPipelineDescriptor alloc] init];
    d.vertexFunction = function(@"corner");
    d.fragmentFunction = function(@"plain");
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    return d;
}

#pragma mark - 기능

static Outcome testDefaultDevice(void)
{
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (device == nil) {
        return refused(@"MTLCreateSystemDefaultDevice nil");
    }
    return [device.name isEqualToString:@(kDeviceName)] ? kOK : wrong(device.name);
}

static Outcome testSource(void)
{
    NSError *error = nil;
    return library(&error) != nil ? kOK : refused(describe(error));
}

static Outcome testCompute(void)
{
    NSError *error = nil;
    id<MTLComputePipelineState> pipeline = [gDevice newComputePipelineStateWithFunction:function(@"fill") error:&error];
    if (pipeline == nil) {
        return refused(describe(error));
    }
    id<MTLBuffer> out = shared(64 * 4);
    NSString *failure = run(^(id<MTLCommandBuffer> commands) {
        id<MTLComputeCommandEncoder> e = [commands computeCommandEncoder];
        [e setComputePipelineState:pipeline];
        [e setBuffer:out offset:0 atIndex:0];
        [e dispatchThreadgroups:MTLSizeMake(4, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
        [e endEncoding];
    });
    if (failure != nil) {
        return refused(failure);
    }
    for (uint32_t i = 0; i < 64; i++) {
        if (((uint32_t *)out.contents)[i] != i * 3 + 1) {
            return wrong([NSString stringWithFormat:@"[%u]", i]);
        }
    }
    return kOK;
}

static Outcome testNonUniform(void)
{
    NSError *error = nil;
    id<MTLComputePipelineState> pipeline = [gDevice newComputePipelineStateWithFunction:function(@"sizes") error:&error];
    if (pipeline == nil) {
        return refused(describe(error));
    }
    const uint32_t count = 100, group = 16;
    id<MTLBuffer> out = shared(count * 16);
    NSString *failure = run(^(id<MTLCommandBuffer> commands) {
        id<MTLComputeCommandEncoder> e = [commands computeCommandEncoder];
        [e setComputePipelineState:pipeline];
        [e setBuffer:out offset:0 atIndex:0];
        [e dispatchThreads:MTLSizeMake(count, 1, 1) threadsPerThreadgroup:MTLSizeMake(group, 1, 1)];
        [e endEncoding];
    });
    if (failure != nil) {
        return refused(failure);
    }
    const uint32_t *v = out.contents;
    for (uint32_t i = 0; i < count; i++) {
        const uint32_t size = i / group == count / group ? count % group : group;
        if (v[i * 4] != i || v[i * 4 + 1] != size || v[i * 4 + 2] != i / group || v[i * 4 + 3] != i % group) {
            return wrong([NSString stringWithFormat:@"[%u] = %u %u %u %u", i, v[i * 4], v[i * 4 + 1], v[i * 4 + 2], v[i * 4 + 3]]);
        }
    }
    return kOK;
}

static Outcome testComputeReflection(void)
{
    NSError *error = nil;
    MTLComputePipelineReflection *reflection = nil;
    id<MTLComputePipelineState> pipeline =
        [gDevice newComputePipelineStateWithFunction:function(@"fill")
                                             options:MTLPipelineOptionBindingInfo | MTLPipelineOptionBufferTypeInfo
                                          reflection:&reflection
                                               error:&error];
    if (pipeline == nil) {
        return refused(describe(error));
    }
    if (reflection == nil) {
        return refused(@"파이프라인은 되지만 reflection nil");
    }
    return reflection.bindings.count == 1 && [reflection.bindings[0].name isEqualToString:@"out"] ? kOK : wrong(reflection.description);
}

static Outcome testRenderReflection(void)
{
    NSError *error = nil;
    MTLRenderPipelineReflection *reflection = nil;
    id<MTLRenderPipelineState> pipeline = [gDevice newRenderPipelineStateWithDescriptor:renderDescriptor()
                                                                                options:MTLPipelineOptionBindingInfo
                                                                             reflection:&reflection
                                                                                  error:&error];
    if (pipeline == nil) {
        return refused(describe(error));
    }
    if (reflection == nil) {
        return refused(@"파이프라인은 되지만 reflection nil");
    }
    return reflection.vertexBindings.count >= 1 ? kOK : wrong(reflection.description);
}

static Outcome testFunctionConstants(void)
{
    NSError *error = nil;
    MTLFunctionConstantValues *values = [[MTLFunctionConstantValues alloc] init];
    const int scale = 7;
    [values setConstantValue:&scale type:MTLDataTypeInt atIndex:0];
    id<MTLFunction> f = [library(NULL) newFunctionWithName:@"scaled" constantValues:values error:&error];
    id<MTLComputePipelineState> pipeline = f != nil ? [gDevice newComputePipelineStateWithFunction:f error:&error] : nil;
    if (pipeline == nil) {
        return refused(describe(error));
    }
    id<MTLBuffer> out = shared(64);
    NSString *failure = run(^(id<MTLCommandBuffer> commands) {
        id<MTLComputeCommandEncoder> e = [commands computeCommandEncoder];
        [e setComputePipelineState:pipeline];
        [e setBuffer:out offset:0 atIndex:0];
        [e dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
        [e endEncoding];
    });
    return failure != nil ? refused(failure) : ((int *)out.contents)[5] == 35 ? kOK : wrong(@"[5]");
}

static Outcome testArgumentBuffer(void)
{
    NSError *error = nil;
    id<MTLFunction> f = function(@"indirect");
    id<MTLComputePipelineState> pipeline = [gDevice newComputePipelineStateWithFunction:f error:&error];
    if (pipeline == nil) {
        return refused(describe(error));
    }
    id<MTLArgumentEncoder> encoder = [f newArgumentEncoderWithBufferIndex:0];
    if (encoder == nil) {
        return refused(@"newArgumentEncoderWithBufferIndex nil");
    }
    id<MTLBuffer> arguments = shared(encoder.encodedLength), out = shared(64), add = shared(4);
    *(uint32_t *)add.contents = 9;
    [encoder setArgumentBuffer:arguments offset:0];
    [encoder setBuffer:out offset:0 atIndex:0];
    [encoder setBuffer:add offset:0 atIndex:1];
    NSString *failure = run(^(id<MTLCommandBuffer> commands) {
        id<MTLComputeCommandEncoder> e = [commands computeCommandEncoder];
        [e setComputePipelineState:pipeline];
        [e setBuffer:arguments offset:0 atIndex:0];
        [e useResource:out usage:MTLResourceUsageWrite];
        [e useResource:add usage:MTLResourceUsageRead];
        [e dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
        [e endEncoding];
    });
    return failure != nil ? refused(failure) : ((uint32_t *)out.contents)[5] == 14 ? kOK : wrong(@"[5]");
}

static Outcome testIndirectDispatch(void)
{
    id<MTLComputePipelineState> pipeline = [gDevice newComputePipelineStateWithFunction:function(@"fill") error:NULL];
    id<MTLBuffer> out = shared(64 * 4), size = shared(12);
    const uint32_t groups[3] = {4, 1, 1};
    memcpy(size.contents, groups, sizeof groups);
    NSString *failure = run(^(id<MTLCommandBuffer> commands) {
        id<MTLComputeCommandEncoder> e = [commands computeCommandEncoder];
        [e setComputePipelineState:pipeline];
        [e setBuffer:out offset:0 atIndex:0];
        [e dispatchThreadgroupsWithIndirectBuffer:size indirectBufferOffset:0 threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
        [e endEncoding];
    });
    return failure != nil ? refused(failure) : ((uint32_t *)out.contents)[63] == 190 ? kOK : wrong(@"[63]");
}

static Outcome renderAndCheck(id<MTLRenderPipelineState> pipeline, NSUInteger samples, BOOL indirect)
{
    id<MTLTexture> target = texture(MTLPixelFormatBGRA8Unorm, 32, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    id<MTLTexture> multi = nil;
    if (samples > 1) {
        MTLTextureDescriptor *d = [[MTLTextureDescriptor alloc] init];
        d.textureType = MTLTextureType2DMultisample;
        d.pixelFormat = MTLPixelFormatBGRA8Unorm;
        d.width = d.height = 32;
        d.sampleCount = samples;
        d.usage = MTLTextureUsageRenderTarget;
        d.storageMode = MTLStorageModePrivate;
        multi = [gDevice newTextureWithDescriptor:d];
        if (multi == nil) {
            return refused(@"multisample 텍스처 nil");
        }
    }
    id<MTLBuffer> draw = shared(16);
    const uint32_t arguments[4] = {3, 1, 0, 0};
    memcpy(draw.contents, arguments, sizeof arguments);
    NSString *failure = run(^(id<MTLCommandBuffer> commands) {
        MTLRenderPassDescriptor *pass = clearPass(multi ?: target);
        if (multi != nil) {
            pass.colorAttachments[0].resolveTexture = target;
            pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
        }
        id<MTLRenderCommandEncoder> e = [commands renderCommandEncoderWithDescriptor:pass];
        const float color[4] = {1, 0, 1, 1};
        [e setRenderPipelineState:pipeline];
        [e setVertexBytes:color length:sizeof color atIndex:0];
        if (indirect) {
            [e drawPrimitives:MTLPrimitiveTypeTriangle indirectBuffer:draw indirectBufferOffset:0];
        } else {
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        }
        [e endEncoding];
        id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
        [blit synchronizeResource:target];
        [blit endEncoding];
    });
    if (failure != nil) {
        return refused(failure);
    }
    uint32_t pixel = 0;
    [target getBytes:&pixel bytesPerRow:4 fromRegion:MTLRegionMake2D(16, 16, 1, 1) mipmapLevel:0];
    return pixel == 0xffff00ffu ? kOK : wrong([NSString stringWithFormat:@"%08x", pixel]);
}

static Outcome testRender(void)
{
    NSError *error = nil;
    id<MTLRenderPipelineState> pipeline = [gDevice newRenderPipelineStateWithDescriptor:renderDescriptor() error:&error];
    return pipeline == nil ? refused(describe(error)) : renderAndCheck(pipeline, 1, NO);
}

static Outcome testIndirectDraw(void)
{
    NSError *error = nil;
    id<MTLRenderPipelineState> pipeline = [gDevice newRenderPipelineStateWithDescriptor:renderDescriptor() error:&error];
    return pipeline == nil ? refused(describe(error)) : renderAndCheck(pipeline, 1, YES);
}

static Outcome testMSAA(void)
{
    NSError *error = nil;
    MTLRenderPipelineDescriptor *d = renderDescriptor();
    d.rasterSampleCount = 4;
    id<MTLRenderPipelineState> pipeline = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
    return pipeline == nil ? refused(describe(error)) : renderAndCheck(pipeline, 4, NO);
}

static Outcome testDepth(void)
{
    NSMutableArray<NSString *> *bad = [NSMutableArray array];
    const struct { MTLPixelFormat format; const char *name; } formats[] = {
        {MTLPixelFormatDepth32Float, "Depth32Float"}, {MTLPixelFormatDepth16Unorm, "Depth16Unorm"},
        {MTLPixelFormatDepth32Float_Stencil8, "Depth32Float_Stencil8"},
        {MTLPixelFormatDepth24Unorm_Stencil8, "Depth24Unorm_Stencil8"}, {MTLPixelFormatStencil8, "Stencil8"}};
    for (size_t i = 0; i < sizeof formats / sizeof formats[0]; i++) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:formats[i].format width:32 height:32 mipmapped:NO];
        d.usage = MTLTextureUsageRenderTarget;
        d.storageMode = MTLStorageModePrivate;
        if ([gDevice newTextureWithDescriptor:d] == nil) {
            [bad addObject:@(formats[i].name)];
        }
    }
    return bad.count == 0 ? kOK : refused([bad componentsJoinedByString:@" "]);
}

static Outcome testFormats(void)
{
    const struct { MTLPixelFormat format; const char *name; } formats[] = {
        {MTLPixelFormatR8Unorm, "R8"}, {MTLPixelFormatRG8Unorm, "RG8"}, {MTLPixelFormatRGBA8Unorm, "RGBA8"},
        {MTLPixelFormatRGBA8Unorm_sRGB, "RGBA8_sRGB"}, {MTLPixelFormatBGRA8Unorm_sRGB, "BGRA8_sRGB"},
        {MTLPixelFormatRGB10A2Unorm, "RGB10A2"}, {MTLPixelFormatBGR10A2Unorm, "BGR10A2"}, {MTLPixelFormatRG11B10Float, "RG11B10F"},
        {MTLPixelFormatRGB9E5Float, "RGB9E5"}, {MTLPixelFormatR16Float, "R16F"}, {MTLPixelFormatRGBA16Float, "RGBA16F"},
        {MTLPixelFormatR32Float, "R32F"}, {MTLPixelFormatRG32Float, "RG32F"}, {MTLPixelFormatRGBA32Float, "RGBA32F"},
        {MTLPixelFormatR32Uint, "R32Ui"}, {MTLPixelFormatRGBA16Unorm, "RGBA16"}, {MTLPixelFormatR8Uint, "R8Ui"},
        {MTLPixelFormatBC1_RGBA, "BC1"}, {MTLPixelFormatBC3_RGBA, "BC3"}, {MTLPixelFormatBC7_RGBAUnorm, "BC7"}};
    NSMutableArray<NSString *> *bad = [NSMutableArray array];
    for (size_t i = 0; i < sizeof formats / sizeof formats[0]; i++) {
        if (texture(formats[i].format, 32, MTLTextureUsageShaderRead) == nil) {
            [bad addObject:@(formats[i].name)];
        }
    }
    return bad.count == 0 ? kOK : refused([bad componentsJoinedByString:@" "]);
}

static Outcome testTextureTypes(void)
{
    NSMutableArray<NSString *> *bad = [NSMutableArray array];
    const struct { MTLTextureType type; const char *name; } types[] = {
        {MTLTextureType1D, "1D"}, {MTLTextureType2DArray, "2DArray"}, {MTLTextureTypeCube, "Cube"},
        {MTLTextureTypeCubeArray, "CubeArray"}, {MTLTextureType3D, "3D"}, {MTLTextureTypeTextureBuffer, "TextureBuffer"}};
    for (size_t i = 0; i < sizeof types / sizeof types[0]; i++) {
        MTLTextureDescriptor *d = [[MTLTextureDescriptor alloc] init];
        d.textureType = types[i].type;
        d.pixelFormat = MTLPixelFormatRGBA8Unorm;
        d.width = 16;
        d.height = types[i].type == MTLTextureType1D || types[i].type == MTLTextureTypeTextureBuffer ? 1 : 16;
        d.depth = types[i].type == MTLTextureType3D ? 4 : 1;
        d.arrayLength = types[i].type == MTLTextureType2DArray || types[i].type == MTLTextureTypeCubeArray ? 2 : 1;
        d.storageMode = MTLStorageModePrivate;
        d.usage = MTLTextureUsageShaderRead;
        if ([gDevice newTextureWithDescriptor:d] == nil) {
            [bad addObject:@(types[i].name)];
        }
    }
    return bad.count == 0 ? kOK : refused([bad componentsJoinedByString:@" "]);
}

static Outcome kernelOnTexture(NSString *name, MTLPixelFormat format, NSUInteger pixelBytes)
{
    NSError *error = nil;
    id<MTLComputePipelineState> pipeline = [gDevice newComputePipelineStateWithFunction:function(name) error:&error];
    if (pipeline == nil) {
        return refused(describe(error));
    }
    id<MTLTexture> t = texture(format, 16, MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite);
    uint8_t zero[16 * 16 * 16] = {0};
    [t replaceRegion:MTLRegionMake2D(0, 0, 16, 16) mipmapLevel:0 withBytes:zero bytesPerRow:16 * pixelBytes];
    NSString *failure = run(^(id<MTLCommandBuffer> commands) {
        id<MTLComputeCommandEncoder> e = [commands computeCommandEncoder];
        [e setComputePipelineState:pipeline];
        [e setTexture:t atIndex:0];
        [e dispatchThreadgroups:MTLSizeMake(2, 2, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [e endEncoding];
        id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
        [blit synchronizeResource:t];
        [blit endEncoding];
    });
    if (failure != nil) {
        return refused(failure);
    }
    uint8_t got[16] = {0};
    [t getBytes:got bytesPerRow:pixelBytes fromRegion:MTLRegionMake2D(5, 9, 1, 1) mipmapLevel:0];
    const uint8_t expected[4] = {5, 9, 0, 255};
    const float one = 1;
    return memcmp(got, format == MTLPixelFormatRGBA8Unorm ? (const void *)expected : (const void *)&one, 4) == 0 ? kOK : wrong(@"(5,9)");
}

static Outcome testTextureWrite(void) { return kernelOnTexture(@"writeTexture", MTLPixelFormatRGBA8Unorm, 4); }
static Outcome testTextureReadWrite(void) { return kernelOnTexture(@"readWrite", MTLPixelFormatR32Float, 4); }

static Outcome testMipmaps(void)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:16 height:16 mipmapped:YES];
    d.storageMode = MTLStorageModeManaged;
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
    if (t == nil) {
        return refused(@"텍스처 nil");
    }
    uint32_t pixels[256];
    for (int i = 0; i < 256; i++) {
        pixels[i] = 0xff204060u;
    }
    [t replaceRegion:MTLRegionMake2D(0, 0, 16, 16) mipmapLevel:0 withBytes:pixels bytesPerRow:64];
    NSString *failure = run(^(id<MTLCommandBuffer> commands) {
        id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
        [blit generateMipmapsForTexture:t];
        [blit synchronizeResource:t];
        [blit endEncoding];
    });
    if (failure != nil) {
        return refused(failure);
    }
    uint32_t got = 0;
    [t getBytes:&got bytesPerRow:4 fromRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:4];
    return got == 0xff204060u ? kOK : wrong([NSString stringWithFormat:@"%08x", got]);
}

static Outcome testSharedEvent(void)
{
    id<MTLSharedEvent> event = [gDevice newSharedEvent];
    if (event == nil) {
        return refused(@"newSharedEvent nil");
    }
    NSString *failure = run(^(id<MTLCommandBuffer> commands) {
        [commands encodeSignalEvent:event value:5];
    });
    return failure != nil ? refused(failure) : event.signaledValue == 5 ? kOK : wrong(@"signaledValue");
}

static Outcome testEventFence(void)
{
    NSMutableArray<NSString *> *bad = [NSMutableArray array];
    if ([gDevice newEvent] == nil) {
        [bad addObject:@"newEvent"];
    }
    if ([gDevice newFence] == nil) {
        [bad addObject:@"newFence"];
    }
    return bad.count == 0 ? kOK : refused([bad componentsJoinedByString:@" "]);
}

static Outcome testIndirectCommandBuffer(void)
{
    MTLIndirectCommandBufferDescriptor *d = [[MTLIndirectCommandBufferDescriptor alloc] init];
    d.commandTypes = MTLIndirectCommandTypeDraw;
    d.inheritPipelineState = YES;
    d.maxVertexBufferBindCount = 1;
    return [gDevice newIndirectCommandBufferWithDescriptor:d maxCommandCount:4 options:0] != nil ? kOK : refused(@"nil");
}

static Outcome testHeap(void)
{
    MTLHeapDescriptor *d = [[MTLHeapDescriptor alloc] init];
    d.size = 1 << 20;
    d.storageMode = MTLStorageModePrivate;
    id<MTLHeap> heap = [gDevice newHeapWithDescriptor:d];
    return [heap newBufferWithLength:4096 options:MTLResourceStorageModePrivate] != nil ? kOK : refused(@"nil");
}

static Outcome testBinaryArchive(void)
{
    NSError *error = nil;
    id<MTLBinaryArchive> archive = [gDevice newBinaryArchiveWithDescriptor:[[MTLBinaryArchiveDescriptor alloc] init] error:&error];
    return archive != nil ? kOK : refused(describe(error));
}

static Outcome testCounters(void)
{
    return gDevice.counterSets.count > 0 ? kOK : refused(@"counterSets 없음");
}

static Outcome testGPUTimes(void)
{
    id<MTLCommandBuffer> commands = [gQueue commandBuffer];
    [commands commit];
    [commands waitUntilCompleted];
    return commands.GPUEndTime > 0 && commands.GPUEndTime >= commands.GPUStartTime ? kOK : wrong(@"GPUStartTime/GPUEndTime");
}

static Outcome testParallelRender(void)
{
    __block BOOL made = NO;
    id<MTLTexture> target = texture(MTLPixelFormatBGRA8Unorm, 32, MTLTextureUsageRenderTarget);
    NSString *failure = run(^(id<MTLCommandBuffer> commands) {
        id<MTLParallelRenderCommandEncoder> parallel = [commands parallelRenderCommandEncoderWithDescriptor:clearPass(target)];
        made = parallel != nil;
        [[parallel renderCommandEncoder] endEncoding];
        [parallel endEncoding];
    });
    return failure != nil ? refused(failure) : made ? kOK : refused(@"nil");
}

static Outcome testTextureLoader(void)
{
    NSError *error = nil;
    MTKTextureLoader *loader = [[MTKTextureLoader alloc] initWithDevice:gDevice];
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(NULL, 16, 16, 8, 64, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextSetRGBFillColor(context, 1, 0, 0, 1);
    CGContextFillRect(context, CGRectMake(0, 0, 16, 16));
    CGImageRef image = CGBitmapContextCreateImage(context);
    id<MTLTexture> t = [loader newTextureWithCGImage:image options:@{MTKTextureLoaderOptionGenerateMipmaps : @YES} error:&error];
    CGImageRelease(image);
    CGContextRelease(context);
    CGColorSpaceRelease(space);
    return t != nil ? kOK : refused(describe(error));
}

static Outcome testCoreImage(void)
{
    CIContext *context = [CIContext contextWithMTLDevice:gDevice];
    if (context == nil) {
        return refused(@"contextWithMTLDevice nil");
    }
    CIImage *image = [[CIImage imageWithColor:[CIColor colorWithRed:1 green:0 blue:0]] imageByCroppingToRect:CGRectMake(0, 0, 64, 64)];
    image = [image imageByApplyingFilter:@"CIColorInvert"];
    uint8_t pixels[64 * 64 * 4] = {0};
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    [context render:image toBitmap:pixels rowBytes:256 bounds:CGRectMake(0, 0, 64, 64) format:kCIFormatRGBA8 colorSpace:space];
    CGColorSpaceRelease(space);
    return pixels[0] < 5 && pixels[1] > 250 && pixels[2] > 250 ? kOK
                                                              : wrong([NSString stringWithFormat:@"%d %d %d", pixels[0], pixels[1], pixels[2]]);
}

static Outcome testMPS(void)
{
    if (!MPSSupportsMTLDevice(gDevice)) {
        return refused(@"MPSSupportsMTLDevice NO");
    }
    MPSImageGaussianBlur *blur = [[MPSImageGaussianBlur alloc] initWithDevice:gDevice sigma:2];
    id<MTLTexture> from = texture(MTLPixelFormatRGBA8Unorm, 32, MTLTextureUsageShaderRead);
    id<MTLTexture> to = texture(MTLPixelFormatRGBA8Unorm, 32, MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite);
    uint32_t pixels[32 * 32];
    memset(pixels, 0x80, sizeof pixels);
    [from replaceRegion:MTLRegionMake2D(0, 0, 32, 32) mipmapLevel:0 withBytes:pixels bytesPerRow:128];
    NSString *failure = run(^(id<MTLCommandBuffer> commands) {
        [blur encodeToCommandBuffer:commands sourceTexture:from destinationTexture:to];
        id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
        [blit synchronizeResource:to];
        [blit endEncoding];
    });
    if (failure != nil) {
        return refused(failure);
    }
    uint32_t got = 0;
    [to getBytes:&got bytesPerRow:4 fromRegion:MTLRegionMake2D(16, 16, 1, 1) mipmapLevel:0];
    return got == 0x80808080u ? kOK : wrong([NSString stringWithFormat:@"%08x", got]);
}

static Outcome testMPSGraph(void)
{
    MPSGraph *graph = [[MPSGraph alloc] init];
    MPSGraphTensor *a = [graph placeholderWithShape:@[ @4 ] dataType:MPSDataTypeFloat32 name:nil];
    MPSGraphTensor *sum = [graph additionWithPrimaryTensor:a secondaryTensor:a name:nil];
    const float values[4] = {1, 2, 3, 4};
    MPSGraphTensorData *data = [[MPSGraphTensorData alloc] initWithDevice:[MPSGraphDevice deviceWithMTLDevice:gDevice]
                                                                     data:[NSData dataWithBytes:values length:sizeof values]
                                                                    shape:@[ @4 ]
                                                                 dataType:MPSDataTypeFloat32];
    NSDictionary *results = [graph runWithMTLCommandQueue:gQueue feeds:@{a : data} targetTensors:@[ sum ] targetOperations:nil];
    float got[4] = {0};
    [[results[sum] mpsndarray] readBytes:got strideBytes:nil];
    return got[0] == 2 && got[3] == 8 ? kOK : wrong([NSString stringWithFormat:@"%g %g %g %g", got[0], got[1], got[2], got[3]]);
}

static const struct {
    const char *name;
    Outcome (*run)(void);
} kTests[] = {
    {"default-device", testDefaultDevice}, {"library-source", testSource}, {"compute", testCompute},
    {"function-constants", testFunctionConstants}, {"dispatchThreads-nonuniform", testNonUniform},
    {"dispatch-indirect", testIndirectDispatch}, {"reflection-compute", testComputeReflection},
    {"reflection-render", testRenderReflection}, {"argument-buffer", testArgumentBuffer}, {"render", testRender},
    {"draw-indirect", testIndirectDraw}, {"msaa-4x", testMSAA}, {"render-parallel", testParallelRender},
    {"depth-stencil-formats", testDepth}, {"color-formats", testFormats}, {"texture-types", testTextureTypes},
    {"texture-write", testTextureWrite}, {"texture-read-write", testTextureReadWrite}, {"mipmaps", testMipmaps},
    {"heap", testHeap}, {"event-fence", testEventFence}, {"shared-event", testSharedEvent},
    {"indirect-command-buffer", testIndirectCommandBuffer}, {"binary-archive", testBinaryArchive},
    {"counter-sets", testCounters}, {"gpu-times", testGPUTimes}, {"metalkit-texture-loader", testTextureLoader},
    {"coreimage", testCoreImage}, {"mps-blur", testMPS}, {"mpsgraph-add", testMPSGraph},
};

#pragma mark - 실행

static BOOL openDevice(void)
{
    for (id<MTLDevice> candidate in MTLCopyAllDevices()) {
        if ([candidate.name isEqualToString:@(kDeviceName)]) {
            gDevice = candidate;
        }
    }
    gQueue = [gDevice newCommandQueue];
    return gQueue != nil;
}

static int runOne(const char *name)
{
    for (size_t i = 0; i < sizeof kTests / sizeof kTests[0]; i++) {
        if (strcmp(kTests[i].name, name) == 0) {
            if (!openDevice()) {
                return kNoDevice;
            }
            @try {
                return kTests[i].run();
            } @catch (NSException *exception) {
                NSString *reason = [exception.reason stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
                printf("%s", (reason.length > 170 ? [reason substringToIndex:170] : reason).UTF8String);
                return kException;
            }
        }
    }
    fprintf(stderr, "모르는 이름: %s\n", name);
    return kNoDevice;
}

static void runChild(const char *self, const char *name)
{
    int output[2];
    if (pipe(output) != 0) {
        return;
    }
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_adddup2(&actions, output[1], STDOUT_FILENO);
    posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_addclose(&actions, output[0]);
    char *const arguments[] = {(char *)self, (char *)name, NULL};
    pid_t child = 0;
    const int spawned = posix_spawn(&child, self, &actions, NULL, arguments, environ);
    posix_spawn_file_actions_destroy(&actions);
    close(output[1]);
    int status = 0;
    const char *kind = "spawn-failed";
    if (spawned == 0) {
        int waited = 0;
        while (waitpid(child, &status, WNOHANG) == 0 && waited < kTimeoutSeconds * 20) {
            usleep(50000);
            waited++;
        }
        if (waited >= kTimeoutSeconds * 20) {
            kill(child, SIGKILL);
            waitpid(child, &status, 0);
            kind = "timeout";
        } else if (WIFSIGNALED(status)) {
            kind = "crash";
        } else {
            const int code = WEXITSTATUS(status);
            kind = code == kOK ? "ok" : code == kRefused ? "refused" : code == kWrong ? "wrong" : code == kException ? "exception" : "no-device";
        }
    }
    char text[600] = "";
    const ssize_t length = read(output[0], text, sizeof text - 1);
    text[length > 0 ? length : 0] = '\0';
    close(output[0]);
    printf("%-28s %-10s %s%s\n", name, kind, WIFSIGNALED(status) ? strsignal(WTERMSIG(status)) : "", text);
    fflush(stdout);
}

static void printDevice(void)
{
    printf("name=%s registryID=0x%llx headless=%d lowPower=%d removable=%d unified=%d\n", gDevice.name.UTF8String, gDevice.registryID,
           gDevice.isHeadless, gDevice.isLowPower, gDevice.isRemovable, gDevice.hasUnifiedMemory);
    const struct { MTLGPUFamily family; const char *name; } families[] = {
        {MTLGPUFamilyCommon1, "Common1"}, {MTLGPUFamilyCommon2, "Common2"}, {MTLGPUFamilyCommon3, "Common3"},
        {MTLGPUFamilyMac2, "Mac2"}, {MTLGPUFamilyMetal3, "Metal3"}, {MTLGPUFamilyApple1, "Apple1"}, {MTLGPUFamilyApple7, "Apple7"}};
    printf("families:");
    for (size_t i = 0; i < sizeof families / sizeof families[0]; i++) {
        printf(" %s=%d", families[i].name, [gDevice supportsFamily:families[i].family]);
    }
    const MTLSize threads = gDevice.maxThreadsPerThreadgroup;
    printf("\nlimits: threads=%lux%lux%lu tgmem=%lu buffer=%lu workingSet=%llu transfer=%llu argSamplers=%lu\n",
           (unsigned long)threads.width, (unsigned long)threads.height, (unsigned long)threads.depth,
           (unsigned long)gDevice.maxThreadgroupMemoryLength, (unsigned long)gDevice.maxBufferLength,
           gDevice.recommendedMaxWorkingSetSize, gDevice.maxTransferRate, (unsigned long)gDevice.maxArgumentBufferSamplerCount);
    printf("tiers: readWriteTexture=%lu argumentBuffers=%lu\n", (unsigned long)gDevice.readWriteTextureSupport,
           (unsigned long)gDevice.argumentBuffersSupport);
    printf("samples:");
    for (NSUInteger n = 1; n <= 8; n *= 2) {
        printf(" %lu=%d", (unsigned long)n, [gDevice supportsTextureSampleCount:n]);
    }
    printf("\nsupports: bc=%d raytracing=%d functionPointers=%d dynamicLibraries=%d 32msaa=%d 32filter=%d lod=%d pull=%d barycentric=%d "
           "d24s8=%d\n", gDevice.supportsBCTextureCompression, gDevice.supportsRaytracing, gDevice.supportsFunctionPointers,
           gDevice.supportsDynamicLibraries, gDevice.supports32BitMSAA, gDevice.supports32BitFloatFiltering, gDevice.supportsQueryTextureLOD,
           gDevice.supportsPullModelInterpolation, gDevice.supportsShaderBarycentricCoordinates, gDevice.isDepth24Stencil8PixelFormatSupported);
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (id<MTLDevice> device in MTLCopyAllDevices()) {
        [names addObject:device.name];
    }
    printf("all: %s | default: %s\n", [names componentsJoinedByString:@", "].UTF8String,
           (MTLCreateSystemDefaultDevice().name ?: @"(nil)").UTF8String);
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc == 2 && strcmp(argv[1], "--device") != 0) {
            return runOne(argv[1]);
        }
        if (argc > 2 || !openDevice()) {
            fprintf(stderr, "사용: VVMETAL_ENABLE=1 mtlcompat [이름 | --device] (번들 설치 확인)\n");
            return kNoDevice;
        }
        if (argc == 2) {
            printDevice();
            return 0;
        }
        for (size_t i = 0; i < sizeof kTests / sizeof kTests[0]; i++) {
            runChild(argv[0], kTests[i].name);
        }
    }
    return 0;
}
