// mtlsurfaceseq: 같은 IOSurface 텍스처를 쓰는 명령 버퍼를 기다리지 않고 잇달아 커밋할 때 앞 결과가 남는지 본다
// (WI-19.003, 잔상·끊김 조사, METAL-DESIGN §10.4 알려진 한계).
//
// 번들은 IOSurface 텍스처를 명령 버퍼가 처음 쓸 때(인코딩 시점) IOSurface 메모리에서 이미지로 올리고, GPU가 쓴 결과는 완료 때
// IOSurface로 되돌린다. 앞 명령 버퍼가 끝나기 전에 다음 명령 버퍼를 인코딩하면, 다음 것은 앞 결과가 없는 IOSurface 내용을 올리고
// 끝날 때 그것을 되돌려 앞 결과를 덮어쓸 수 있다. WindowServer처럼 앞 프레임 위에 바뀐 부분만 그리는 합성기라면 잔상으로 보인다.
//
// 시험: IOSurface를 CPU로 파랑으로 채운 뒤
//   (1) 명령 버퍼 A: 렌더 패스를 빨강으로 지움. 커밋.
//   (2) 명령 버퍼 B: 불러오기(load) 렌더 패스에서 왼쪽 위 1/4만 초록으로 그림. 커밋. (기다림은 모드에 따름)
//   기대: IOSurface = 빨강 바탕 + 왼쪽 위 초록. 앞 결과가 사라지면 바탕이 파랑이다.
//   모드 wait는 A가 끝난 뒤 B를 인코딩(대조군), nowait는 A를 커밋한 직후 B를 인코딩, twotex는 nowait와 같되 B가 같은 IOSurface를
//   감싼 다른 텍스처를 씀(WI-20.001: 같은 IOSurface의 텍스처는 이미지 하나를 나눔).
//   모드 cpuedit(WI-26.005)는 A가 끝난 뒤 CPU가 IOSurface 아래 절반을 노랑으로 칠하고 B를 인코딩한다. 번들은 IOSurface seed가
//   그대로면 올리기를 건너뛰므로, CPU가 고친 뒤에는 반드시 다시 올려야 노랑이 남는다(기대: 왼쪽 위 초록, 아래 절반 노랑, 나머지 빨강).
//
// 사용: VVMETAL_ENABLE=1 mtlsurfaceseq [반복 수]   (기본 20)
// 종료 코드: 0 = 모든 모드가 기대와 같음, 1 = 어긋난 회차 있음, 2 = 장치 없음·사용법 오류.
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const char *const kDeviceName = "Virtio GPU";
static const long kDefaultRounds = 20;
static const long kMaxRounds = 10000;
enum { kSize = 64 };
static const uint32_t kBGRAPixelFormat = 0x42475241;  // 'BGRA'

typedef struct {
    uint8_t b, g, r, a;
} Pixel;

static NSString *const kShaders = @"#include <metal_stdlib>\n"
                                   "using namespace metal;\n"
                                   "vertex float4 fullscreen_vertex(uint vid [[vertex_id]]) {\n"
                                   "    return float4(vid == 1 ? 3.0 : -1.0, vid == 2 ? 3.0 : -1.0, 0.5, 1.0);\n"
                                   "}\n"
                                   "fragment float4 green_fragment() { return float4(0.0, 1.0, 0.0, 1.0); }\n";

static id<MTLDevice> findDevice(void)
{
    for (id<MTLDevice> device in MTLCopyAllDevices()) {
        if (strcmp(device.name.UTF8String, kDeviceName) == 0) {
            return device;
        }
    }
    return nil;
}

static void fillSurface(IOSurfaceRef surface, Pixel value)
{
    IOSurfaceLock(surface, 0, NULL);
    const size_t row = IOSurfaceGetBytesPerRow(surface);
    for (int y = 0; y < kSize; y++) {
        Pixel *line = (Pixel *)((uint8_t *)IOSurfaceGetBaseAddress(surface) + y * row);
        for (int x = 0; x < kSize; x++) {
            line[x] = value;
        }
    }
    IOSurfaceUnlock(surface, 0, NULL);
}

// 바탕이 빨강인 픽셀 수와 파랑인 픽셀 수, 초록 사분면이 맞는지.
static BOOL inspect(IOSurfaceRef surface, long *redBackground, long *blueBackground)
{
    IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL);
    const size_t row = IOSurfaceGetBytesPerRow(surface);
    BOOL greenOK = YES;
    *redBackground = 0;
    *blueBackground = 0;
    for (int y = 0; y < kSize; y++) {
        const Pixel *line = (const Pixel *)((const uint8_t *)IOSurfaceGetBaseAddress(surface) + y * row);
        for (int x = 0; x < kSize; x++) {
            const Pixel p = line[x];
            if (x < kSize / 2 && y < kSize / 2) {
                greenOK = greenOK && p.g == 255 && p.r == 0 && p.b == 0;
            } else if (p.r == 255 && p.g == 0 && p.b == 0) {
                (*redBackground)++;
            } else if (p.b == 255 && p.r == 0 && p.g == 0) {
                (*blueBackground)++;
            }
        }
    }
    IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
    return greenOK;
}

// 아래 절반(y >= kSize/2)을 노랑으로 칠한다(CPU 쓰기, 쓰기 잠금).
static void paintBottomYellow(IOSurfaceRef surface)
{
    IOSurfaceLock(surface, 0, NULL);
    const size_t row = IOSurfaceGetBytesPerRow(surface);
    for (int y = kSize / 2; y < kSize; y++) {
        Pixel *line = (Pixel *)((uint8_t *)IOSurfaceGetBaseAddress(surface) + y * row);
        for (int x = 0; x < kSize; x++) {
            line[x] = (Pixel){0, 255, 255, 255};  // BGRA 노랑
        }
    }
    IOSurfaceUnlock(surface, 0, NULL);
}

// cpuedit 기대값: 왼쪽 위 초록, 아래 절반 노랑, 오른쪽 위 빨강.
static BOOL inspectCPUEdit(IOSurfaceRef surface)
{
    IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL);
    const size_t row = IOSurfaceGetBytesPerRow(surface);
    BOOL ok = YES;
    for (int y = 0; ok && y < kSize; y++) {
        const Pixel *line = (const Pixel *)((const uint8_t *)IOSurfaceGetBaseAddress(surface) + y * row);
        for (int x = 0; ok && x < kSize; x++) {
            const Pixel p = line[x];
            if (y >= kSize / 2) {
                ok = p.r == 255 && p.g == 255 && p.b == 0;
            } else if (x < kSize / 2) {
                ok = p.g == 255 && p.r == 0 && p.b == 0;
            } else {
                ok = p.r == 255 && p.g == 0 && p.b == 0;
            }
        }
    }
    IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
    return ok;
}

static MTLRenderPassDescriptor *pass(id<MTLTexture> texture, MTLLoadAction load)
{
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = texture;
    p.colorAttachments[0].loadAction = load;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    p.colorAttachments[0].clearColor = MTLClearColorMake(1, 0, 0, 1);
    return p;
}

// 한 회차. 기대와 같으면 YES.
static BOOL round_(id<MTLCommandQueue> queue, id<MTLRenderPipelineState> green, id<MTLTexture> texture, id<MTLTexture> second,
                   IOSurfaceRef surface, BOOL waitBetween, long *blue)
{
    fillSurface(surface, (Pixel){255, 0, 0, 255});  // 파랑
    id<MTLCommandBuffer> a = [queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [a renderCommandEncoderWithDescriptor:pass(texture, MTLLoadActionClear)];
    [e endEncoding];
    [a commit];
    if (waitBetween) {
        [a waitUntilCompleted];
    }
    id<MTLCommandBuffer> b = [queue commandBuffer];
    e = [b renderCommandEncoderWithDescriptor:pass(second, MTLLoadActionLoad)];
    [e setRenderPipelineState:green];
    [e setScissorRect:(MTLScissorRect){0, 0, kSize / 2, kSize / 2}];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    [b commit];
    [b waitUntilCompleted];
    [a waitUntilCompleted];
    long red = 0;
    const BOOL greenOK = inspect(surface, &red, blue);
    const long background = kSize * kSize - (kSize / 2) * (kSize / 2);
    return a.status == MTLCommandBufferStatusCompleted && b.status == MTLCommandBufferStatusCompleted && greenOK && red == background;
}

// cpuedit 한 회차(WI-26.005). 기대와 같으면 YES.
static BOOL cpuEditRound(id<MTLCommandQueue> queue, id<MTLRenderPipelineState> green, id<MTLTexture> texture, IOSurfaceRef surface)
{
    fillSurface(surface, (Pixel){255, 0, 0, 255});  // 파랑
    id<MTLCommandBuffer> a = [queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [a renderCommandEncoderWithDescriptor:pass(texture, MTLLoadActionClear)];
    [e endEncoding];
    [a commit];
    [a waitUntilCompleted];
    paintBottomYellow(surface);
    id<MTLCommandBuffer> b = [queue commandBuffer];
    e = [b renderCommandEncoderWithDescriptor:pass(texture, MTLLoadActionLoad)];
    [e setRenderPipelineState:green];
    [e setScissorRect:(MTLScissorRect){0, 0, kSize / 2, kSize / 2}];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    [b commit];
    [b waitUntilCompleted];
    return a.status == MTLCommandBufferStatusCompleted && b.status == MTLCommandBufferStatusCompleted && inspectCPUEdit(surface);
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        long rounds = kDefaultRounds;
        if (argc > 2 || (argc == 2 && ((rounds = strtol(argv[1], NULL, 10)) < 1 || rounds > kMaxRounds))) {
            fprintf(stderr, "usage: VVMETAL_ENABLE=1 mtlsurfaceseq [rounds 1..%ld]\n", kMaxRounds);
            return 2;
        }
        id<MTLDevice> device = findDevice();
        if (device == nil) {
            fprintf(stderr, "mtlsurfaceseq: no %s device (VVMETAL_ENABLE=1?)\n", kDeviceName);
            return 2;
        }
        NSError *error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:kShaders options:nil error:&error];
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [library newFunctionWithName:@"fullscreen_vertex"];
        d.fragmentFunction = [library newFunctionWithName:@"green_fragment"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        id<MTLRenderPipelineState> green = [device newRenderPipelineStateWithDescriptor:d error:&error];
        NSDictionary *properties = @{
            (id)kIOSurfaceWidth : @(kSize), (id)kIOSurfaceHeight : @(kSize), (id)kIOSurfaceBytesPerElement : @4,
            (id)kIOSurfacePixelFormat : @(kBGRAPixelFormat)
        };
        IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)properties);
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:kSize
                                                                                     height:kSize mipmapped:NO];
        td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        td.storageMode = MTLStorageModeManaged;
        id<MTLTexture> texture = surface != NULL ? [device newTextureWithDescriptor:td iosurface:surface plane:0] : nil;
        id<MTLTexture> other = surface != NULL ? [device newTextureWithDescriptor:td iosurface:surface plane:0] : nil;
        if (green == nil || texture == nil || other == nil) {
            fprintf(stderr, "mtlsurfaceseq: setup failed (%s)\n", error.localizedDescription.UTF8String);
            if (surface != NULL) {
                CFRelease(surface);
            }
            return 1;
        }
        id<MTLCommandQueue> queue = [device newCommandQueue];
        int failures = 0;
        static const char *const kModes[] = {"wait", "nowait", "twotex"};
        for (int mode = 0; mode < 3; mode++) {
            const BOOL waitBetween = mode == 0;
            id<MTLTexture> second = mode == 2 ? other : texture;
            long wrong = 0, blueRounds = 0;
            for (long r = 0; r < rounds; r++) {
                long blue = 0;
                if (!round_(queue, green, texture, second, surface, waitBetween, &blue)) {
                    wrong++;
                }
                blueRounds += blue > 0;
            }
            printf("%s: %ld of %ld rounds wrong (%ld with the first command buffer's result lost: blue background)\n", kModes[mode],
                   wrong, rounds, blueRounds);
            failures += wrong > 0;
        }
        long wrongEdit = 0;
        for (long r = 0; r < rounds; r++) {
            wrongEdit += !cpuEditRound(queue, green, texture, surface);
        }
        printf("cpuedit: %ld of %ld rounds wrong (a CPU write between command buffers must be uploaded)\n", wrongEdit, rounds);
        failures += wrongEdit > 0;
        CFRelease(surface);
        printf("failures=%d\n", failures);
        return failures == 0 ? 0 : 1;
    }
}
