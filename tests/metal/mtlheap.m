// mtlheap: 자동 배치 MTLHeap의 크기 계산·할당·한도·해제와 힙 자원의 GPU 동작을 확인한다 (WI-29.004, REQ-130).
// macOS 26 QuartzCore가 WindowServer 시작 때 힙을 만든다(METAL-ANALYSIS MA-128).
// 사용: VVMETAL_ENABLE=1 mtlheap
// 종료 코드: 0 = 모든 검사 통과, 1 = 실패 있음, 2 = 장치 없음.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <stdio.h>
#include <string.h>

static const char *const kDeviceName = "Virtio GPU";
static const NSUInteger kHeapSize = 1024 * 1024;
static const NSUInteger kSide = 128;  // 128×128 RGBA8 = 64 KiB
static const uint32_t kFill = 0xA5A5A5A5u;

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

static MTLTextureDescriptor *textureDescriptor(void)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                 width:kSide
                                                                                height:kSide
                                                                             mipmapped:NO];
    d.storageMode = MTLStorageModePrivate;
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    return d;
}

// 크기 계산: 0이 아니고 정렬의 배수이며, 텍셀 수 × 4바이트 이상.
static void testSizes(id<MTLDevice> device)
{
    const MTLSizeAndAlign t = [device heapTextureSizeAndAlignWithDescriptor:textureDescriptor()];
    check(t.size >= kSide * kSide * 4 && t.align > 0 && t.size % t.align == 0, "texture size and align");
    const MTLSizeAndAlign b = [device heapBufferSizeAndAlignWithLength:1000 options:MTLResourceStorageModePrivate];
    check(b.size >= 1000 && b.align > 0 && b.size % b.align == 0, "buffer size and align");
}

// 할당·한도·해제: 힙이 가득 차면 nil, 자원을 놓으면 다시 들어감.
static void testAllocation(id<MTLDevice> device)
{
    MTLHeapDescriptor *hd = [MTLHeapDescriptor new];
    hd.size = kHeapSize;
    hd.storageMode = MTLStorageModePrivate;
    id<MTLHeap> heap = [device newHeapWithDescriptor:hd];
    check(heap != nil, "heap created");
    if (heap == nil) {
        return;
    }
    check(heap.size == kHeapSize && heap.usedSize == 0 && heap.type == MTLHeapTypeAutomatic, "heap properties");
    const NSUInteger each = [device heapTextureSizeAndAlignWithDescriptor:textureDescriptor()].size;
    NSMutableArray<id<MTLTexture>> *textures = [NSMutableArray array];
    @autoreleasepool {
        for (NSUInteger i = 0; i < kHeapSize / each + 2; i++) {
            id<MTLTexture> texture = [heap newTextureWithDescriptor:textureDescriptor()];
            if (texture == nil) {
                break;
            }
            [textures addObject:texture];
        }
    }
    check(textures.count == kHeapSize / each, "heap holds exactly size/each textures");
    check(textures.firstObject.heap == heap, "texture.heap is the heap");
    check(heap.usedSize == textures.count * each, "usedSize counts the textures");
    check([heap newTextureWithDescriptor:textureDescriptor()] == nil, "full heap returns nil");
    check([heap maxAvailableSizeWithAlignment:256] < each, "maxAvailableSize below one texture when full");
    @autoreleasepool {
        [textures removeLastObject];
    }
    id<MTLTexture> again = [heap newTextureWithDescriptor:textureDescriptor()];
    check(again != nil, "space comes back after releasing a texture");
    id<MTLBuffer> fromHeap = nil;
    @autoreleasepool {
        [textures removeAllObjects];
        again = nil;
        fromHeap = [heap newBufferWithLength:4096 options:MTLResourceStorageModePrivate];
    }
    check(fromHeap != nil && fromHeap.heap == heap && fromHeap.storageMode == MTLStorageModePrivate, "private buffer from heap");
    MTLHeapDescriptor *placement = [MTLHeapDescriptor new];
    placement.size = kHeapSize;
    placement.type = MTLHeapTypePlacement;
    check([device newHeapWithDescriptor:placement] == nil, "placement heap is refused");
}

// 힙 텍스처를 렌더 대상으로 지우고, 힙 버퍼(Shared)로 읽어 값을 확인한다.
static void testGpu(id<MTLDevice> device)
{
    MTLHeapDescriptor *hd = [MTLHeapDescriptor new];
    hd.size = kHeapSize;
    hd.storageMode = MTLStorageModePrivate;
    id<MTLHeap> heap = [device newHeapWithDescriptor:hd];
    MTLHeapDescriptor *sd = [MTLHeapDescriptor new];
    sd.size = kHeapSize;
    sd.storageMode = MTLStorageModeShared;
    id<MTLHeap> sharedHeap = [device newHeapWithDescriptor:sd];
    id<MTLTexture> texture = [heap newTextureWithDescriptor:textureDescriptor()];
    id<MTLBuffer> readback = [sharedHeap newBufferWithLength:kSide * kSide * 4 options:MTLResourceStorageModeShared];
    check(texture != nil && readback != nil && readback.contents != NULL, "gpu: heap texture and shared heap buffer");
    if (texture == nil || readback == nil) {
        return;
    }
    memset(readback.contents, 0, readback.length);
    id<MTLCommandQueue> queue = [device newCommandQueue];
    id<MTLCommandBuffer> commandBuffer = [queue commandBuffer];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = texture;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(165.0 / 255.0, 165.0 / 255.0, 165.0 / 255.0, 165.0 / 255.0);
    [[commandBuffer renderCommandEncoderWithDescriptor:pass] endEncoding];
    id<MTLBlitCommandEncoder> blit = [commandBuffer blitCommandEncoder];
    [blit copyFromTexture:texture
                 sourceSlice:0
                 sourceLevel:0
                sourceOrigin:MTLOriginMake(0, 0, 0)
                  sourceSize:MTLSizeMake(kSide, kSide, 1)
                    toBuffer:readback
           destinationOffset:0
      destinationBytesPerRow:kSide * 4
    destinationBytesPerImage:kSide * kSide * 4];
    [blit endEncoding];
    [commandBuffer commit];
    [commandBuffer waitUntilCompleted];
    check(commandBuffer.status == MTLCommandBufferStatusCompleted, "gpu: command buffer completed");
    const uint32_t *pixels = readback.contents;
    NSUInteger wrong = 0;
    for (NSUInteger i = 0; i < kSide * kSide; i++) {
        wrong += pixels[i] == kFill ? 0 : 1;
    }
    check(wrong == 0, "gpu: cleared heap texture reads back through a heap buffer");
}

int main(void)
{
    @autoreleasepool {
        id<MTLDevice> device = findDevice();
        if (device == nil) {
            printf("no %s device (VVMETAL_ENABLE=1?)\n", kDeviceName);
            return 2;
        }
        testSizes(device);
        testAllocation(device);
        testGpu(device);
        printf("checks=%d failures=%d\n", gChecks, gFailures);
        return gFailures == 0 ? 0 : 1;
    }
}
