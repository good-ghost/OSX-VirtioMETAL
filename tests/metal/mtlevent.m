// 이벤트·fence·간접 명령·깊이 바이어스와 오류 알림 (WI-29.009, REQ-132, METAL-ANALYSIS MA-135).
//   VVMETAL_ENABLE=1 mtlevent
// 종료 코드: 0 = 모두 통과, 1 = 실패 있음, 2 = 장치 없음
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

static const char *const kDeviceName = "Virtio GPU";
static const NSTimeInterval kWaitSeconds = 10;
static int gChecks, gFailures;
static id<MTLDevice> gDevice;
static id<MTLLibrary> gLibrary;

static void check(BOOL ok, const char *what)
{
    gChecks++;
    if (!ok) {
        gFailures++;
        printf("FAIL %s\n", what);
    }
}

// Metal 검증 레이어가 켜졌는지(WI-29.011). 켜져 있으면 일부러 잘못 쓰는 항목은 레이어가 프로세스를 끝내므로 건너뛴다.
static BOOL validationLayerIsOn(void)
{
    const char *value = getenv("MTL_DEBUG_LAYER");
    return value != NULL && strcmp(value, "0") != 0;
}

static NSString *const kSource =
    @"#include <metal_stdlib>\n"
     "using namespace metal;\n"
     "kernel void add(device uint *v [[buffer(0)]], constant uint &n [[buffer(1)]], uint i [[thread_position_in_grid]]) { v[i] = v[i] * 2 + n; }\n"
     "kernel void fill(device uint *v [[buffer(0)]], uint i [[thread_position_in_grid]]) { v[i] = i + 1; }\n"
     "kernel void arguments(device uint *v [[buffer(0)]]) { v[0] = 3; v[1] = 1; v[2] = 1; }\n"
     "struct V { float4 position [[position]]; float4 color [[flat]]; };\n"
     "vertex V quadrant(uint v [[vertex_id]], uint i [[instance_id]]) {\n"
     "  const float2 p[6] = {float2(0, 0), float2(1, 0), float2(0, 1), float2(1, 0), float2(1, 1), float2(0, 1)};\n"
     "  const float2 o = float2(i & 1 ? 0 : -1, i & 2 ? 0 : -1);\n"
     "  return {float4(p[v % 6] + o, 0.5, 1), float4(v / 6 == 1 ? 1 : 0, 1, 0, 1)}; }\n"
     "fragment float4 plain(V in [[stage_in]]) { return in.color; }\n";

static id<MTLComputePipelineState> kernelNamed(NSString *name)
{
    return [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:name] error:NULL];
}

static void encodeAdd(id<MTLCommandBuffer> commands, id<MTLComputePipelineState> pipeline, id<MTLBuffer> values, uint32_t n)
{
    id<MTLComputeCommandEncoder> e = [commands computeCommandEncoder];
    [e setComputePipelineState:pipeline];
    [e setBuffer:values offset:0 atIndex:0];
    [e setBytes:&n length:sizeof n atIndex:1];
    [e dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(4, 1, 1)];
    [e endEncoding];
}

// 완료를 기다리되 멈추지 않게 제한 시간을 둔다.
static BOOL finishes(id<MTLCommandBuffer> commands, NSTimeInterval seconds)
{
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (commands.status != MTLCommandBufferStatusCompleted && commands.status != MTLCommandBufferStatusError) {
        if (end.timeIntervalSinceNow < 0) {
            return NO;
        }
        usleep(2000);
    }
    return YES;
}

static void testSignal(void)
{
    id<MTLCommandQueue> queue = [gDevice newCommandQueue];
    id<MTLComputePipelineState> add = kernelNamed(@"add");
    id<MTLBuffer> values = [gDevice newBufferWithLength:16 options:MTLResourceStorageModeShared];
    id<MTLSharedEvent> event = [gDevice newSharedEvent];
    __block uint32_t seen = UINT32_MAX;
    dispatch_semaphore_t notified = dispatch_semaphore_create(0);
    MTLSharedEventListener *listener = [[MTLSharedEventListener alloc] initWithDispatchQueue:dispatch_queue_create("mtlevent", NULL)];
    [event notifyListener:listener atValue:1 block:^(id<MTLSharedEvent> e, uint64_t value) {
        (void)e;
        (void)value;
        seen = ((uint32_t *)values.contents)[0];  // 신호 앞의 작업만 끝나 있어야 한다
        dispatch_semaphore_signal(notified);
    }];
    // 신호 1 → CPU가 2로 올릴 때까지 대기 → 뒤 작업. 한 명령 버퍼 안의 순서를 본다
    id<MTLCommandBuffer> commands = [queue commandBuffer];
    encodeAdd(commands, add, values, 5);
    [commands encodeSignalEvent:event value:1];
    [commands encodeWaitForEvent:event value:2];
    encodeAdd(commands, add, values, 1);
    [commands encodeSignalEvent:event value:3];
    [commands commit];
    // 같은 큐의 뒤 명령 버퍼도 기다려야 하고, 다른 큐는 막히지 않아야 한다
    id<MTLCommandBuffer> after = [queue commandBuffer];
    encodeAdd(after, add, values, 0);
    [after commit];
    id<MTLBuffer> other = [gDevice newBufferWithLength:16 options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> free = [[gDevice newCommandQueue] commandBuffer];
    encodeAdd(free, add, other, 7);
    [free commit];
    check(dispatch_semaphore_wait(notified, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kWaitSeconds * NSEC_PER_SEC))) == 0, "signal: listener called");
    check(seen == 5, "signal: work before the signal is visible, work after it has not run");
    check(finishes(free, kWaitSeconds) && ((uint32_t *)other.contents)[0] == 7, "wait: another queue is not blocked");
    usleep(200000);
    check(commands.status != MTLCommandBufferStatusCompleted && after.status != MTLCommandBufferStatusCompleted, "wait: holds the queue");
    check(((uint32_t *)values.contents)[0] == 5, "wait: later work has not run");
    event.signaledValue = 2;
    check(finishes(after, kWaitSeconds) && commands.status == MTLCommandBufferStatusCompleted, "wait: resumes after the CPU signal");
    check(((uint32_t *)values.contents)[0] == 22 && event.signaledValue == 3, "wait: order within and across command buffers");
}

static void testAcrossQueues(void)
{
    enum { kRounds = 50 };
    id<MTLCommandQueue> first = [gDevice newCommandQueue], second = [gDevice newCommandQueue];
    id<MTLComputePipelineState> add = kernelNamed(@"add");
    id<MTLBuffer> values = [gDevice newBufferWithLength:16 options:MTLResourceStorageModeShared];
    id<MTLEvent> event = [gDevice newEvent];
    check(event != nil, "queues: newEvent");
    id<MTLCommandBuffer> last = nil;
    uint32_t expected = 0;
    for (uint32_t i = 0; i < kRounds; i++) {
        // 기다리는 쪽을 먼저 커밋한다
        id<MTLCommandBuffer> waiter = [second commandBuffer], signaler = [first commandBuffer];
        [waiter encodeWaitForEvent:event value:i * 2 + 1];
        encodeAdd(waiter, add, values, 1);
        [waiter encodeSignalEvent:event value:i * 2 + 2];
        [waiter commit];
        if (i > 0) {
            [signaler encodeWaitForEvent:event value:i * 2];
        }
        encodeAdd(signaler, add, values, 3);
        [signaler encodeSignalEvent:event value:i * 2 + 1];
        [signaler commit];
        expected = (expected * 2 + 3) * 2 + 1;
        last = waiter;
    }
    check(finishes(last, kWaitSeconds) && last.status == MTLCommandBufferStatusCompleted, "queues: ping-pong finishes");
    check(((uint32_t *)values.contents)[0] == expected, "queues: ping-pong order");
}

static void testFailureStillSignals(void)
{
    id<MTLSharedEvent> event = [gDevice newSharedEvent];
    id<MTLCommandBuffer> bad = [[gDevice newCommandQueue] commandBuffer];
    id<MTLComputeCommandEncoder> e = [bad computeCommandEncoder];
    [e dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];  // 파이프라인 없음
    [e endEncoding];
    [bad encodeSignalEvent:event value:1];
    [bad commit];
    check(finishes(bad, kWaitSeconds) && bad.status == MTLCommandBufferStatusError, "failure: command buffer reports the error");
    check(event.signaledValue == 1, "failure: the event is still signaled");
}

static void testFence(void)
{
    id<MTLFence> fence = [gDevice newFence];
    check(fence != nil && fence.device == gDevice, "fence: created");
    id<MTLComputePipelineState> add = kernelNamed(@"add");
    id<MTLBuffer> values = [gDevice newBufferWithLength:16 options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> commands = [[gDevice newCommandQueue] commandBuffer];
    for (uint32_t i = 0; i < 3; i++) {
        id<MTLComputeCommandEncoder> e = [commands computeCommandEncoder];
        if (i > 0) {
            [e waitForFence:fence];
        }
        [e setComputePipelineState:add];
        [e setBuffer:values offset:0 atIndex:0];
        [e setBytes:&i length:sizeof i atIndex:1];
        [e dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(4, 1, 1)];
        [e updateFence:fence];
        [e endEncoding];
    }
    [commands commit];
    [commands waitUntilCompleted];
    check(commands.status == MTLCommandBufferStatusCompleted && ((uint32_t *)values.contents)[0] == 4, "fence: order");
}

static void testIndirectDispatch(void)
{
    id<MTLBuffer> arguments = [gDevice newBufferWithLength:64 options:MTLResourceStorageModePrivate];
    id<MTLBuffer> out = [gDevice newBufferWithLength:64 * 4 options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> commands = [[gDevice newCommandQueue] commandBuffer];
    id<MTLComputeCommandEncoder> e = [commands computeCommandEncoder];
    [e setComputePipelineState:kernelNamed(@"arguments")];  // 크기를 GPU가 쓴다: 3x1x1
    [e setBuffer:arguments offset:16 atIndex:0];
    [e dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
    [e setComputePipelineState:kernelNamed(@"fill")];
    [e setBuffer:out offset:0 atIndex:0];
    [e dispatchThreadgroupsWithIndirectBuffer:arguments indirectBufferOffset:16 threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
    [e endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    const uint32_t *v = out.contents;
    check(commands.status == MTLCommandBufferStatusCompleted && v[0] == 1 && v[47] == 48 && v[48] == 0, "indirect dispatch: size written by the GPU");
    if (validationLayerIsOn()) {
        return;  // 아래는 범위를 일부러 넘긴다
    }
    commands = [[gDevice newCommandQueue] commandBuffer];
    e = [commands computeCommandEncoder];
    [e setComputePipelineState:kernelNamed(@"fill")];
    [e setBuffer:out offset:0 atIndex:0];
    [e dispatchThreadgroupsWithIndirectBuffer:arguments indirectBufferOffset:60 threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
    [e endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    check(commands.status == MTLCommandBufferStatusError, "indirect dispatch: out of range is an error");
}

enum { kSide = 16 };

static id<MTLTexture> target(MTLPixelFormat format)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:kSide height:kSide mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = format == MTLPixelFormatBGRA8Unorm ? MTLStorageModeManaged : MTLStorageModePrivate;
    return [gDevice newTextureWithDescriptor:d];
}

// 패스 하나를 그려 네 사분면의 픽셀(왼쪽 아래, 오른쪽 아래, 왼쪽 위, 오른쪽 위)을 준다. 실패하면 NO.
static BOOL render(BOOL depth, void (^encode)(id<MTLRenderCommandEncoder> e), uint32_t pixels[4])
{
    MTLRenderPipelineDescriptor *d = [[MTLRenderPipelineDescriptor alloc] init];
    d.vertexFunction = [gLibrary newFunctionWithName:@"quadrant"];
    d.fragmentFunction = [gLibrary newFunctionWithName:@"plain"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    d.depthAttachmentPixelFormat = depth ? MTLPixelFormatDepth32Float : MTLPixelFormatInvalid;
    id<MTLRenderPipelineState> pipeline = [gDevice newRenderPipelineStateWithDescriptor:d error:NULL];
    id<MTLTexture> color = target(MTLPixelFormatBGRA8Unorm);
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = color;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> commands = [[gDevice newCommandQueue] commandBuffer];
    if (depth) {
        pass.depthAttachment.texture = target(MTLPixelFormatDepth32Float);
        pass.depthAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.clearDepth = 0.5;
    }
    id<MTLRenderCommandEncoder> e = [commands renderCommandEncoderWithDescriptor:pass];
    [e setRenderPipelineState:pipeline];
    encode(e);
    [e endEncoding];
    id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
    [blit synchronizeResource:color];
    [blit endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    const NSUInteger q = kSide / 4;
    const NSUInteger at[4][2] = {{q, 3 * q}, {3 * q, 3 * q}, {q, q}, {3 * q, q}};
    for (int i = 0; i < 4; i++) {
        [color getBytes:&pixels[i] bytesPerRow:4 fromRegion:MTLRegionMake2D(at[i][0], at[i][1], 1, 1) mipmapLevel:0];
    }
    return commands.status == MTLCommandBufferStatusCompleted;
}

static const uint32_t kGreen = 0xff00ff00u, kYellow = 0xffffff00u;

static void testIndirectDraw(void)
{
    uint32_t p[4] = {0};
    id<MTLBuffer> arguments = [gDevice newBufferWithLength:64 options:MTLResourceStorageModeShared];
    // 꼭짓점 6~11(노랑), instance 1~2 = 오른쪽 아래와 왼쪽 위
    const MTLDrawPrimitivesIndirectArguments draw = {.vertexCount = 6, .instanceCount = 2, .vertexStart = 6, .baseInstance = 1};
    memcpy((uint8_t *)arguments.contents + 8, &draw, sizeof draw);
    BOOL ok = render(NO, ^(id<MTLRenderCommandEncoder> e) {
        [e drawPrimitives:MTLPrimitiveTypeTriangle indirectBuffer:arguments indirectBufferOffset:8];
    }, p);
    check(ok && (p[0] & 0xffffff) == 0 && p[1] == kYellow && p[2] == kYellow && (p[3] & 0xffffff) == 0,
          "indirect draw: vertexStart and baseInstance");
    const uint16_t indices[8] = {99, 99, 0, 1, 2, 3, 4, 5};
    id<MTLBuffer> index = [gDevice newBufferWithBytes:indices length:sizeof indices options:MTLResourceStorageModeShared];
    const MTLDrawIndexedPrimitivesIndirectArguments indexed = {
        .indexCount = 6, .instanceCount = 1, .indexStart = 1, .baseVertex = 6, .baseInstance = 3};
    memcpy(arguments.contents, &indexed, sizeof indexed);
    ok = render(NO, ^(id<MTLRenderCommandEncoder> e) {
        [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexType:MTLIndexTypeUInt16 indexBuffer:index indexBufferOffset:2
                  indirectBuffer:arguments indirectBufferOffset:0];
    }, p);
    check(ok && p[3] == kYellow && (p[0] & 0xffffff) == 0, "indirect indexed draw: indexStart, baseVertex, baseInstance");
    if (validationLayerIsOn()) {
        return;  // 아래는 범위를 일부러 넘긴다
    }
    ok = render(NO, ^(id<MTLRenderCommandEncoder> e) {
        [e drawPrimitives:MTLPrimitiveTypeTriangle indirectBuffer:arguments indirectBufferOffset:56];
    }, p);
    check(!ok, "indirect draw: out of range is an error");
}

static void testDepthBias(void)
{
    uint32_t p[4] = {0};
    MTLDepthStencilDescriptor *d = [[MTLDepthStencilDescriptor alloc] init];
    d.depthCompareFunction = MTLCompareFunctionLess;
    id<MTLDepthStencilState> less = [gDevice newDepthStencilStateWithDescriptor:d];
    // 깊이가 지운 값(0.5)과 같아 그대로는 그려지지 않고, 음의 바이어스를 주면 그려진다
    const BOOL ok = render(YES, ^(id<MTLRenderCommandEncoder> e) {
        [e setDepthStencilState:less];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:1 baseInstance:0];
        [e setDepthBias:-16 slopeScale:0 clamp:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:1 baseInstance:1];
        [e setDepthBias:16 slopeScale:0 clamp:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:1 baseInstance:2];
    }, p);
    check(ok && (p[0] & 0xffffff) == 0 && p[1] == kGreen && (p[2] & 0xffffff) == 0, "depth bias: moves the depth test");
}

static void testUnsupportedIsAnError(void)
{
    uint32_t p[4];
    // 뷰포트 여러 개는 WI-32.006부터 지원한다. Metal 한도(16)를 넘는 수는 여전히 오류다.
    check(!render(NO, ^(id<MTLRenderCommandEncoder> e) {
        MTLViewport views[17];
        for (int i = 0; i < 17; i++) {
            views[i] = (MTLViewport){0, 0, 2, 2, 0, 1};
        }
        [e setViewports:views count:17];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    }, p), "unsupported: more viewports than the device supports is an error");
    check(render(NO, ^(id<MTLRenderCommandEncoder> e) {
        [e setTriangleFillMode:MTLTriangleFillModeFill];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    }, p) && p[0] == kGreen, "unsupported: default state still works");
    // 답은 만들 수 있는지와 같아야 한다(WI-30.007)
    MTLTextureDescriptor *d = [[MTLTextureDescriptor alloc] init];
    d.textureType = MTLTextureType2DMultisample;
    d.pixelFormat = MTLPixelFormatRGBA32Float;
    d.width = d.height = 8;
    d.sampleCount = 4;
    d.storageMode = MTLStorageModePrivate;
    d.usage = MTLTextureUsageRenderTarget;
    check(gDevice.supports32BitMSAA == ([gDevice newTextureWithDescriptor:d] != nil), "supports32BitMSAA matches texture creation");
}

int main(void)
{
    @autoreleasepool {
        for (id<MTLDevice> candidate in MTLCopyAllDevices()) {
            if ([candidate.name isEqualToString:@(kDeviceName)]) {
                gDevice = candidate;
            }
        }
        gLibrary = [gDevice newLibraryWithSource:kSource options:nil error:NULL];
        if (gLibrary == nil) {
            fprintf(stderr, "%s 장치가 없습니다(VVMETAL_ENABLE=1, 번들 설치 확인)\n", kDeviceName);
            return 2;
        }
        testSignal();
        testAcrossQueues();
        if (!validationLayerIsOn()) {
            testFailureStillSignals();
        }
        testFence();
        testIndirectDispatch();
        testIndirectDraw();
        testDepthBias();
        if (!validationLayerIsOn()) {
            testUnsupportedIsAnError();
        }
        printf("checks=%d failures=%d\n", gChecks, gFailures);
        return gFailures == 0 ? 0 : 1;
    }
}
