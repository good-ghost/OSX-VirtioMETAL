// mtlsample: 깊이 텍스처(비교 표본·표본·읽기)와 기울기 표본을 compute 커널로 시험한다 (WI-27.008, REQ-118).
// 커널은 converter/tests/fixtures/depth.metal. 8×8 Depth32Float(값 (x + 8y) / 64)와 8×8 RGBA8Unorm(R = 32x/255, G = 32y/255)을
// 최근접·LOD 0으로 읽어 CPU 값과 비교한다.
// 사용: VVMETAL_ENABLE=1 mtlsample <저장소>
// 종료 코드: 0 = 모든 검사 통과, 1 = 실패 있음, 2 = 장치 없음·사용법 오류.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <math.h>

static const char *const kDeviceName = "Virtio GPU";
enum { kSize = 8, kTexels = kSize * kSize, kOutputs = 4 * kTexels };
static const float kTolerance = 1e-6f;
static int gChecks, gFailures;

static void check(BOOL condition, NSString *what)
{
    gChecks++;
    if (!condition) {
        gFailures++;
        printf("FAIL %s\n", what.UTF8String);
    }
}

static float depthAt(uint32_t texel)
{
    return (float)texel / (float)kTexels;
}

static BOOL run(id<MTLDevice> device, id<MTLCommandQueue> queue, id<MTLLibrary> library, NSString *name, id<MTLTexture> texture,
                id<MTLSamplerState> sampler, id<MTLBuffer> out)
{
    NSError *error = nil;
    id<MTLComputePipelineState> pipeline = [device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&error];
    check(pipeline != nil, [NSString stringWithFormat:@"%@ pipeline (%@)", name, error.localizedDescription]);
    if (pipeline == nil) {
        return NO;
    }
    memset(out.contents, 0, out.length);
    id<MTLCommandBuffer> commandBuffer = [queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [commandBuffer computeCommandEncoder];
    [encoder setComputePipelineState:pipeline];
    [encoder setTexture:texture atIndex:0];
    if (sampler != nil) {
        [encoder setSamplerState:sampler atIndex:0];
    }
    [encoder setBuffer:out offset:0 atIndex:0];
    [encoder dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(kTexels, 1, 1)];
    [encoder endEncoding];
    [commandBuffer commit];
    [commandBuffer waitUntilCompleted];
    check(commandBuffer.status == MTLCommandBufferStatusCompleted, [NSString stringWithFormat:@"%@ completed", name]);
    return commandBuffer.status == MTLCommandBufferStatusCompleted;
}

static uint32_t mismatches(const float *got, const float *want, uint32_t count)
{
    uint32_t bad = 0;
    for (uint32_t i = 0; i < count; i++) {
        bad += fabsf(got[i] - want[i]) <= kTolerance ? 0 : 1;
    }
    return bad;
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        if (argc != 2) {
            fprintf(stderr, "usage: mtlsample <repository>\n");
            return 2;
        }
        id<MTLDevice> device = nil;
        for (id<MTLDevice> candidate in MTLCopyAllDevices()) {
            if ([candidate.name isEqualToString:@(kDeviceName)]) {
                device = candidate;
            }
        }
        if (device == nil) {
            fprintf(stderr, "no %s device (VVMETAL_ENABLE=1?)\n", kDeviceName);
            return 2;
        }
        NSString *file = [@(argv[1]) stringByAppendingPathComponent:@"converter/tests/fixtures/depth.metal"];
        NSString *source = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:NULL];
        NSError *error = nil;
        id<MTLLibrary> library = source != nil ? [device newLibraryWithSource:source options:nil error:&error] : nil;
        check(library != nil, [NSString stringWithFormat:@"depth.metal library (%@)", error.localizedDescription]);
        if (library == nil) {
            printf("checks=%d failures=%d\n", gChecks, gFailures);
            return 1;
        }
        id<MTLCommandQueue> queue = [device newCommandQueue];
        id<MTLBuffer> out = [device newBufferWithLength:kOutputs * sizeof(float) options:MTLResourceStorageModeShared];

        // 깊이 텍스처(Private)를 버퍼에서 blit으로 채운다
        float depths[kTexels];
        for (uint32_t i = 0; i < kTexels; i++) {
            depths[i] = depthAt(i);
        }
        MTLTextureDescriptor *depthDescriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float
                                                                                                   width:kSize
                                                                                                  height:kSize
                                                                                               mipmapped:NO];
        depthDescriptor.storageMode = MTLStorageModePrivate;
        depthDescriptor.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> depth = [device newTextureWithDescriptor:depthDescriptor];
        check(depth != nil, @"Depth32Float texture");
        id<MTLBuffer> staging = [device newBufferWithBytes:depths length:sizeof depths options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> upload = [queue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [upload blitCommandEncoder];
        [blit copyFromBuffer:staging sourceOffset:0 sourceBytesPerRow:kSize * sizeof(float) sourceBytesPerImage:sizeof depths
                  sourceSize:MTLSizeMake(kSize, kSize, 1) toTexture:depth destinationSlice:0 destinationLevel:0
           destinationOrigin:MTLOriginMake(0, 0, 0)];
        [blit endEncoding];
        [upload commit];
        [upload waitUntilCompleted];
        check(upload.status == MTLCommandBufferStatusCompleted, @"depth upload");

        // 비교 표본·표본·읽기(셰이더 안 상수 샘플러, compare_func::less)
        float want[kOutputs];
        for (uint32_t i = 0; i < kTexels; i++) {
            want[i] = 0.5f < depthAt(i) ? 1.0f : 0.0f;
            want[kTexels + i] = depthAt(i);
            want[2 * kTexels + i] = depthAt(i);
            want[3 * kTexels + i] = 1.0f;
        }
        if (run(device, queue, library, @"depth_compare", depth, nil, out)) {
            const float *got = out.contents;
            check(mismatches(got, want, kTexels) == 0, @"depth_compare sample_compare(less, 0.5)");
            check(mismatches(got + kTexels, want + kTexels, kTexels) == 0, @"depth_compare sample");
            check(mismatches(got + 2 * kTexels, want + 2 * kTexels, kTexels) == 0, @"depth_compare read");
            check(mismatches(got + 3 * kTexels, want + 3 * kTexels, kTexels) == 0, @"depth_compare sample_compare(less, just below)");
        }

        // 인자로 받은 샘플러의 비교 함수(MTLSamplerDescriptor.compareFunction = Greater)
        MTLSamplerDescriptor *samplerDescriptor = [MTLSamplerDescriptor new];
        samplerDescriptor.minFilter = MTLSamplerMinMagFilterNearest;
        samplerDescriptor.magFilter = MTLSamplerMinMagFilterNearest;
        samplerDescriptor.compareFunction = MTLCompareFunctionGreater;
        id<MTLSamplerState> greater = [device newSamplerStateWithDescriptor:samplerDescriptor];
        for (uint32_t i = 0; i < kTexels; i++) {
            want[i] = 0.25f > depthAt(i) ? 1.0f : 0.0f;
        }
        if (run(device, queue, library, @"depth_sampler_argument", depth, greater, out)) {
            check(mismatches(out.contents, want, kTexels) == 0, @"depth_sampler_argument sample_compare(greater, 0.25)");
        }

        // 기울기 표본(gradient2d): 최근접·밉 하나라 텍셀 값
        uint8_t texels[kTexels * 4];
        for (uint32_t i = 0; i < kTexels; i++) {
            texels[i * 4 + 0] = (uint8_t)((i % kSize) * 32);
            texels[i * 4 + 1] = (uint8_t)((i / kSize) * 32);
            texels[i * 4 + 2] = 0;
            texels[i * 4 + 3] = 255;
            want[i] = (float)texels[i * 4 + 0] / 255.0f;
            want[kTexels + i] = (float)texels[i * 4 + 1] / 255.0f;
        }
        MTLTextureDescriptor *colorDescriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                                   width:kSize
                                                                                                  height:kSize
                                                                                               mipmapped:NO];
        id<MTLTexture> color = [device newTextureWithDescriptor:colorDescriptor];
        [color replaceRegion:MTLRegionMake2D(0, 0, kSize, kSize) mipmapLevel:0 withBytes:texels bytesPerRow:kSize * 4];
        MTLSamplerDescriptor *nearestDescriptor = [MTLSamplerDescriptor new];
        id<MTLSamplerState> nearest = [device newSamplerStateWithDescriptor:nearestDescriptor];
        if (run(device, queue, library, @"sample_gradient", color, nearest, out)) {
            check(mismatches(out.contents, want, 2 * kTexels) == 0, @"sample_gradient gradient2d");
        }
        printf("checks=%d failures=%d\n", gChecks, gFailures);
        return gFailures == 0 ? 0 : 1;
    }
}
