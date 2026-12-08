// mtlmps: compute 텍스처·샘플러(WI-20.007)와 Metal Performance Shaders 이미지 커널을 우리 장치에서 돌려 본다
// (WI-20.006·007, METAL-ANALYSIS MA-81).
// 먼저 직접 쓴 compute 커널로 sampler 인자·constexpr sampler 표본, storage 텍스처 쓰기, read()를 CPU 기준과 비교한다.
// WindowServer는 SkyLight 창 효과(desktop_window_effects_update)에서 MPS를 쓰고, MPS가 우리 객체에 Metal 비공개 메서드를 부른다.
// WindowServer 재시험마다 하나씩 찾지 않도록 허용 앱에서 흔한 이미지 커널을 차례로 만들고 인코딩해, 빠진 선택자(예외 이유)와
// 결과를 보고한다. 결과는 모든 텍셀이 같은 값인 입력에서 같은 값이 나오는지로 판정한다(흐림·크기 바꿈은 상수를 지킨다).
//
// 사용: VVMETAL_ENABLE=1 mtlmps
// 종료 코드: 0 = 모든 커널이 예외 없이 끝나고 결과가 맞음, 1 = 실패 있음, 2 = 장치 없음·MPS 미지원.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const char *const kDeviceName = "Virtio GPU";
enum { kSize = 64, kSmall = 32, kTolerance = 2 };
static const uint8_t kTexel[4] = {40, 120, 200, 255};  // BGRA

static int gChecks, gFailures;

static NSString *const kKernels = @"#include <metal_stdlib>\nusing namespace metal;\n"
    "kernel void sample_arg(texture2d<float, access::sample> src [[texture(0)]], texture2d<float, access::write> dst [[texture(1)]],\n"
    "                       sampler s [[sampler(0)]], constant float2 &size [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {\n"
    "    dst.write(src.sample(s, (float2(gid) + 0.5) / size), gid);\n"
    "}\n"
    "kernel void sample_const(texture2d<float, access::sample> src [[texture(0)]], texture2d<float, access::write> dst [[texture(1)]],\n"
    "                         constant float2 &size [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {\n"
    "    constexpr sampler s(coord::normalized, filter::nearest, address::clamp_to_edge);\n"
    "    dst.write(src.sample(s, (float2(gid) + 0.5) / size), gid);\n"
    "}\n"
    "kernel void sample_1d(texture1d<float> line [[texture(0)]], sampler s [[sampler(0)]], device float4 *out [[buffer(0)]],\n"
    "                      constant float &width [[buffer(1)]], uint gid [[thread_position_in_grid]]) {\n"
    "    out[gid] = line.sample(s, (float(gid) + 0.5) / width);\n"
    "}\n"
    "kernel void read_texels(texture2d<float, access::read> src [[texture(0)]], device float4 *out [[buffer(0)]],\n"
    "                        constant uint &width [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {\n"
    "    out[gid.y * width + gid.x] = src.read(gid);\n"
    "}\n";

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

static id<MTLTexture> makeTexture(id<MTLDevice> device, NSUInteger size, BOOL fill)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:size
                                                                                height:size mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> texture = [device newTextureWithDescriptor:d];
    if (texture != nil && fill) {
        NSMutableData *bytes = [NSMutableData dataWithLength:size * size * 4];
        for (NSUInteger i = 0; i < size * size; i++) {
            memcpy((uint8_t *)bytes.mutableBytes + i * 4, kTexel, 4);
        }
        [texture replaceRegion:MTLRegionMake2D(0, 0, size, size) mipmapLevel:0 withBytes:bytes.bytes bytesPerRow:size * 4];
    }
    return texture;
}

// 모든 텍셀이 kTexel(±허용치)인지. 가장자리는 커널마다 처리가 달라 안쪽만 본다.
static long mismatches(id<MTLTexture> texture)
{
    const NSUInteger size = texture.width;
    NSMutableData *bytes = [NSMutableData dataWithLength:size * size * 4];
    [texture getBytes:bytes.mutableBytes bytesPerRow:size * 4 fromRegion:MTLRegionMake2D(0, 0, size, size) mipmapLevel:0];
    long wrong = 0;
    for (NSUInteger y = 2; y + 2 < size; y++) {
        for (NSUInteger x = 2; x + 2 < size; x++) {
            const uint8_t *t = (const uint8_t *)bytes.bytes + (y * size + x) * 4;
            long here = 0;
            for (int c = 0; c < 4; c++) {
                here += abs((int)t[c] - (int)kTexel[c]) > kTolerance;
            }
            if (here > 0 && wrong == 0) {
                printf("    first mismatch at (%lu,%lu): got %u %u %u %u want %u %u %u %u (BGRA)\n", (unsigned long)x, (unsigned long)y,
                       t[0], t[1], t[2], t[3], kTexel[0], kTexel[1], kTexel[2], kTexel[3]);
            }
            wrong += here;
        }
    }
    return wrong;
}

// 직접 쓴 compute 커널의 텍스처·샘플러(WI-20.007). 입력은 무작위 RGBA8 텍스처, 최근접 표본이라 출력이 입력과 같아야 한다.
static void testComputeTextures(id<MTLDevice> device, id<MTLCommandQueue> queue)
{
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithSource:kKernels options:nil error:&error];
    check(library != nil, [NSString stringWithFormat:@"compute texture kernels compiled (%@)", error.localizedDescription]);
    if (library == nil) {
        return;
    }
    const NSUInteger width = 24, height = 16;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:width
                                                                                height:height mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> source = [device newTextureWithDescriptor:d];
    NSMutableData *texels = [NSMutableData dataWithLength:width * height * 4];
    for (NSUInteger i = 0; i < texels.length; i++) {
        ((uint8_t *)texels.mutableBytes)[i] = (uint8_t)((i * 37u + 11u) & 0xff);
    }
    [source replaceRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0 withBytes:texels.bytes bytesPerRow:width * 4];
    MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];  // 최근접, 가장자리 고정, 정규화 좌표
    id<MTLSamplerState> sampler = [device newSamplerStateWithDescriptor:sd];
    const float size[2] = {(float)width, (float)height};
    NSArray<NSString *> *names = @[ @"sample_arg", @"sample_const" ];
    for (NSString *name in names) {
        id<MTLComputePipelineState> pipeline = [device newComputePipelineStateWithFunction:[library newFunctionWithName:name]
                                                                                     error:&error];
        check(pipeline != nil, [NSString stringWithFormat:@"%@ pipeline created (%@)", name, error.localizedDescription]);
        if (pipeline == nil) {
            continue;
        }
        id<MTLTexture> target = [device newTextureWithDescriptor:d];
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        id<MTLComputeCommandEncoder> e = [cb computeCommandEncoder];
        [e setComputePipelineState:pipeline];
        [e setTexture:source atIndex:0];
        [e setTexture:target atIndex:1];
        [e setSamplerState:sampler atIndex:0];
        [e setBytes:size length:sizeof size atIndex:0];
        [e dispatchThreads:MTLSizeMake(width, height, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [e endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        NSMutableData *got = [NSMutableData dataWithLength:texels.length];
        [target getBytes:got.mutableBytes bytesPerRow:width * 4 fromRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0];
        check(cb.status == MTLCommandBufferStatusCompleted && [got isEqualToData:texels],
              [NSString stringWithFormat:@"%@ writes the sampled texels to a storage texture (%@)", name, cb.error.localizedDescription]);
    }
    id<MTLComputePipelineState> reader = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"read_texels"]
                                                                               error:&error];
    check(reader != nil, [NSString stringWithFormat:@"read_texels pipeline created (%@)", error.localizedDescription]);
    if (reader != nil) {
        id<MTLBuffer> out = [device newBufferWithLength:width * height * 16 options:MTLResourceStorageModeShared];
        const uint32_t rowWidth = (uint32_t)width;
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        id<MTLComputeCommandEncoder> e = [cb computeCommandEncoder];
        [e setComputePipelineState:reader];
        [e setTexture:source atIndex:0];
        [e setBuffer:out offset:0 atIndex:0];
        [e setBytes:&rowWidth length:sizeof rowWidth atIndex:1];
        [e dispatchThreads:MTLSizeMake(width, height, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [e endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        long wrong = cb.status == MTLCommandBufferStatusCompleted ? 0 : -1;
        const float *values = out.contents;
        for (NSUInteger i = 0; wrong >= 0 && i < texels.length; i++) {
            wrong += fabsf(values[i] - ((const uint8_t *)texels.bytes)[i] / 255.0f) > 0.002f;
        }
        check(wrong == 0, [NSString stringWithFormat:@"read_texels reads the texels (%ld wrong)", wrong]);
    }
    // 1D 텍스처 표본(WI-22.003): 1D 텍셀을 최근접으로 읽어 버퍼에
    MTLTextureDescriptor *ld = [MTLTextureDescriptor new];
    ld.textureType = MTLTextureType1D;
    ld.pixelFormat = MTLPixelFormatRGBA8Unorm;
    ld.width = 16;
    ld.height = 1;
    ld.storageMode = MTLStorageModeShared;
    ld.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> lineTexture = [device newTextureWithDescriptor:ld];
    id<MTLComputePipelineState> sampler1D = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"sample_1d"]
                                                                                 error:&error];
    check(lineTexture != nil && sampler1D != nil, [NSString stringWithFormat:@"1D sample kernel ready (%@)", error.localizedDescription]);
    if (lineTexture != nil && sampler1D != nil) {
        uint8_t lineTexels[16 * 4];
        for (int i = 0; i < 16 * 4; i++) {
            lineTexels[i] = (uint8_t)(i * 4 + 3);
        }
        [lineTexture replaceRegion:MTLRegionMake1D(0, 16) mipmapLevel:0 withBytes:lineTexels bytesPerRow:16 * 4];
        id<MTLBuffer> out = [device newBufferWithLength:16 * 16 options:MTLResourceStorageModeShared];
        const float lineWidth = 16;
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        id<MTLComputeCommandEncoder> e = [cb computeCommandEncoder];
        [e setComputePipelineState:sampler1D];
        [e setTexture:lineTexture atIndex:0];
        [e setSamplerState:sampler atIndex:0];
        [e setBuffer:out offset:0 atIndex:0];
        [e setBytes:&lineWidth length:sizeof lineWidth atIndex:1];
        [e dispatchThreads:MTLSizeMake(16, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
        [e endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        long wrong = cb.status == MTLCommandBufferStatusCompleted ? 0 : -1;
        const float *values = out.contents;
        for (int i = 0; wrong >= 0 && i < 16 * 4; i++) {
            wrong += fabsf(values[i] - lineTexels[i] / 255.0f) > 0.002f;
        }
        check(wrong == 0, [NSString stringWithFormat:@"sample_1d reads the 1D texels (%ld wrong)", wrong]);
    }
    // 텍스처를 묶지 않으면 명령 버퍼 오류(사용 오류)
    id<MTLComputePipelineState> pipeline = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"sample_arg"]
                                                                                 error:&error];
    if (pipeline != nil) {
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        id<MTLComputeCommandEncoder> e = [cb computeCommandEncoder];
        [e setComputePipelineState:pipeline];
        [e setBytes:size length:sizeof size atIndex:0];
        [e dispatchThreads:MTLSizeMake(width, height, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [e endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        check(cb.status == MTLCommandBufferStatusError, @"a missing texture ends the command buffer with an error");
    }
}

// kernel을 만들고(블록) 인코딩해 끝까지 돌린다. 예외가 나면 그 이유를 보고한다.
static void run(id<MTLDevice> device, id<MTLCommandQueue> queue, NSString *name, NSUInteger outSize,
                MPSUnaryImageKernel * (^make)(id<MTLDevice>))
{
    @autoreleasepool {
        @try {
            MPSUnaryImageKernel *kernel = make(device);
            // 기본 가장자리 처리(Zero)는 가장자리 근처를 어둡게 하므로 상수 판정을 위해 가장자리 값을 늘린다
            kernel.edgeMode = MPSImageEdgeModeClamp;
            id<MTLTexture> source = makeTexture(device, kSize, YES);
            id<MTLTexture> target = makeTexture(device, outSize, NO);
            id<MTLCommandBuffer> cb = [queue commandBuffer];
            [kernel encodeToCommandBuffer:cb sourceTexture:source destinationTexture:target];
            [cb commit];
            [cb waitUntilCompleted];
            const long wrong = cb.status == MTLCommandBufferStatusCompleted ? mismatches(target) : -1;
            printf("  %s: status %ld, %ld channel mismatches\n", name.UTF8String, (long)cb.status, wrong);
            check(cb.status == MTLCommandBufferStatusCompleted, [NSString stringWithFormat:@"%@ command buffer completed (%@)", name,
                                                                                         cb.error.localizedDescription]);
            check(wrong == 0, [NSString stringWithFormat:@"%@ keeps a constant image", name]);
        } @catch (NSException *exception) {
            printf("  %s: exception %s: %s\n", name.UTF8String, exception.name.UTF8String, exception.reason.UTF8String);
            check(NO, [NSString stringWithFormat:@"%@ without exceptions", name]);
        }
    }
}

int main(void)
{
    @autoreleasepool {
        id<MTLDevice> device = findDevice();
        if (device == nil) {
            fprintf(stderr, "mtlmps: no %s device (VVMETAL_ENABLE=1?)\n", kDeviceName);
            return 2;
        }
        id<MTLCommandQueue> queue = [device newCommandQueue];
        testComputeTextures(device, queue);
        const BOOL supported = MPSSupportsMTLDevice(device);
        printf("MPSSupportsMTLDevice: %d\n", supported);
        check(supported, @"MPSSupportsMTLDevice");
        if (!supported) {
            printf("checks=%d failures=%d\n", gChecks, gFailures);
            return 1;
        }
        run(device, queue, @"MPSImageGaussianBlur", kSize, ^MPSUnaryImageKernel *(id<MTLDevice> d) {
            return [[MPSImageGaussianBlur alloc] initWithDevice:d sigma:4.0f];
        });
        run(device, queue, @"MPSImageBox", kSize, ^MPSUnaryImageKernel *(id<MTLDevice> d) {
            return [[MPSImageBox alloc] initWithDevice:d kernelWidth:9 kernelHeight:9];
        });
        run(device, queue, @"MPSImageBilinearScale", kSmall, ^MPSUnaryImageKernel *(id<MTLDevice> d) {
            return [[MPSImageBilinearScale alloc] initWithDevice:d];
        });
        run(device, queue, @"MPSImageLanczosScale", kSmall, ^MPSUnaryImageKernel *(id<MTLDevice> d) {
            return [[MPSImageLanczosScale alloc] initWithDevice:d];
        });
        printf("checks=%d failures=%d\n", gChecks, gFailures);
        return gFailures == 0 ? 0 : 1;
    }
}
