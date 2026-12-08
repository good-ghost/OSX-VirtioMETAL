// WI-14.003: 허용 프로세스에서 QuartzCore(CALayer, CAMetalLayer, IOSurface contents)가 우리 Metal 장치에 무엇을
// 부르는지 관찰하는 창 앱(REQ-115·111~113·119). 관찰 기록은 번들(VVMETAL_OBSERVE=1)이 남기고, 이 앱은 자기가 한 일과
// 결과(만든 객체가 nil인지 등)를 결과 파일에 적는다. 장치가 없거나 실패해도 앱은 끝까지 돌고 결과를 남긴다.
//
// 모드:
//   layer      층 트리만 쓰는 창(배경색, 둥근 모서리, 그림자, 애니메이션, NSVisualEffectView 흐림). 합성은 WindowServer
//   metal      CAMetalLayer에 우리 장치를 주고 프레임마다 nextDrawable → clear 렌더 패스·blit → present
//   iosurface  IOSurface를 CPU로 채워 layer.contents로 쓰고, 장치의 IOSurface 텍스처 생성을 시도
//
// 사용(창이 필요하므로 사용자 세션에서 실행): open -W -n --env VVMETAL_ENABLE=1 --env VVMETAL_OBSERVE=1 \
//          build/metal-tools/MtlCALayer.app --args <모드> <초> <결과 파일>
#import <AppKit/AppKit.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>

static const CGFloat kWindowWidth = 480;
static const CGFloat kWindowHeight = 320;
static const double kFrameInterval = 1.0 / 30.0;
static const double kDefaultSeconds = 5.0;
static const size_t kSurfaceBytesPerPixel = 4;

@interface VVProbe : NSObject <NSApplicationDelegate>
@property(nonatomic, copy) NSString *mode;
@property(nonatomic) double seconds;
@property(nonatomic, copy) NSString *resultPath;
@end

@implementation VVProbe {
    NSWindow *_window;
    NSMutableArray<NSString *> *_lines;
    id<MTLDevice> _device;
    id<MTLCommandQueue> _queue;
    CAMetalLayer *_metalLayer;
    NSTimer *_timer;
    NSUInteger _frames;
    NSUInteger _nilDrawables;
    NSUInteger _nilRenderEncoders;
    NSUInteger _nilBlitEncoders;
    NSUInteger _commandErrors;
}

- (void)note:(NSString *)format, ... NS_FORMAT_FUNCTION(1, 2)
{
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    [_lines addObject:line];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification
{
    (void)notification;
    _lines = [NSMutableArray array];
    [self note:@"mode=%@ seconds=%.1f pid=%d", self.mode, self.seconds, getpid()];
    NSArray<id<MTLDevice>> *devices = MTLCopyAllDevices();
    _device = MTLCreateSystemDefaultDevice();
    [self note:@"devices=%lu default=%@", (unsigned long)devices.count, _device.name ?: @"(nil)"];

    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(100, 100, kWindowWidth, kWindowHeight)
                                          styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    _window.title = [NSString stringWithFormat:@"mtlcalayer %@", self.mode];
    NSView *content = _window.contentView;
    content.wantsLayer = YES;

    if ([self.mode isEqualToString:@"layer"]) {
        [self setUpLayerMode:content];
    } else if ([self.mode isEqualToString:@"metal"]) {
        [self setUpMetalMode:content];
    } else if ([self.mode isEqualToString:@"iosurface"]) {
        [self setUpSurfaceMode:content];
    } else {
        [self note:@"unknown mode"];
        [self finish];
        return;
    }
    [_window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [self performSelector:@selector(finish) withObject:nil afterDelay:self.seconds];
}

- (void)setUpLayerMode:(NSView *)content
{
    content.layer.backgroundColor = NSColor.systemTealColor.CGColor;
    CALayer *box = [CALayer layer];
    box.frame = CGRectMake(40, 40, 160, 100);
    box.backgroundColor = NSColor.systemOrangeColor.CGColor;
    box.cornerRadius = 16;
    box.shadowOpacity = 0.6f;
    box.shadowRadius = 8;
    [content.layer addSublayer:box];
    CABasicAnimation *move = [CABasicAnimation animationWithKeyPath:@"position.x"];
    move.fromValue = @120;
    move.toValue = @360;
    move.duration = 1.0;
    move.autoreverses = YES;
    move.repeatCount = HUGE_VALF;
    [box addAnimation:move forKey:@"move"];
    // 흐림(투명 효과)은 WindowServer 쪽 합성이 Metal을 쓰는 대표 경우다(REQUIREMENT §2.5).
    NSVisualEffectView *blur = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(220, 120, 220, 160)];
    blur.material = NSVisualEffectMaterialHUDWindow;
    blur.blendingMode = NSVisualEffectBlendingModeWithinWindow;
    blur.state = NSVisualEffectStateActive;
    [content addSubview:blur];
    [self note:@"layer: sublayer, animation, NSVisualEffectView added"];
}

- (void)setUpMetalMode:(NSView *)content
{
    _metalLayer = [CAMetalLayer layer];
    _metalLayer.frame = content.bounds;
    _metalLayer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    _metalLayer.framebufferOnly = NO;  // blit 대상으로도 쓴다
    _metalLayer.device = _device;
    [content.layer addSublayer:_metalLayer];
    _queue = [_device newCommandQueue];
    [self note:@"metal: layer.device=%@ queue=%@", _metalLayer.device.name ?: @"(nil)", _queue ? @"ok" : @"nil"];
    _timer = [NSTimer scheduledTimerWithTimeInterval:kFrameInterval
                                              target:self
                                            selector:@selector(drawFrame)
                                            userInfo:nil
                                             repeats:YES];
}

- (void)drawFrame
{
    _frames++;
    id<CAMetalDrawable> drawable = [_metalLayer nextDrawable];
    if (drawable == nil) {
        _nilDrawables++;
        return;
    }
    if (_frames == 1) {
        id<MTLTexture> texture = drawable.texture;
        [self note:@"metal: first drawable texture=%@ %lux%lu", NSStringFromClass([texture class]),
                   (unsigned long)texture.width, (unsigned long)texture.height];
    }
    id<MTLCommandBuffer> commandBuffer = [_queue commandBuffer];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = drawable.texture;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0.2, 0.4, (double)(_frames % 30) / 30.0, 1.0);
    id<MTLRenderCommandEncoder> render = [commandBuffer renderCommandEncoderWithDescriptor:pass];
    if (render == nil) {
        _nilRenderEncoders++;
    } else {
        [render endEncoding];
    }
    id<MTLBlitCommandEncoder> blit = [commandBuffer blitCommandEncoder];
    if (blit == nil) {
        _nilBlitEncoders++;
    } else {
        [blit endEncoding];
    }
    [commandBuffer presentDrawable:drawable];
    [commandBuffer commit];
    [commandBuffer waitUntilCompleted];
    if (commandBuffer.status == MTLCommandBufferStatusError) {
        _commandErrors++;
        if (_commandErrors == 1) {
            [self note:@"metal: command buffer error %@", commandBuffer.error.localizedDescription];
        }
    }
}

- (void)setUpSurfaceMode:(NSView *)content
{
    const size_t width = (size_t)kWindowWidth;
    const size_t height = (size_t)kWindowHeight;
    NSDictionary *properties = @{
        (id)kIOSurfaceWidth : @(width),
        (id)kIOSurfaceHeight : @(height),
        (id)kIOSurfaceBytesPerElement : @(kSurfaceBytesPerPixel),
        (id)kIOSurfacePixelFormat : @((uint32_t)'BGRA'),
    };
    IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)properties);
    if (surface == NULL) {
        [self note:@"iosurface: IOSurfaceCreate failed"];
        return;
    }
    IOSurfaceLock(surface, 0, NULL);
    uint8_t *base = IOSurfaceGetBaseAddress(surface);
    const size_t stride = IOSurfaceGetBytesPerRow(surface);
    for (size_t y = 0; y < height; y++) {
        for (size_t x = 0; x < width; x++) {
            uint8_t *pixel = base + y * stride + x * kSurfaceBytesPerPixel;
            pixel[0] = (uint8_t)(x * 255 / width);
            pixel[1] = (uint8_t)(y * 255 / height);
            pixel[2] = 128;
            pixel[3] = 255;
        }
    }
    IOSurfaceUnlock(surface, 0, NULL);
    content.layer.contents = (__bridge id)surface;
    [self note:@"iosurface: contents set id=%u", IOSurfaceGetID(surface)];
    MTLTextureDescriptor *descriptor =
        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:width height:height mipmapped:NO];
    id<MTLTexture> texture = [_device newTextureWithDescriptor:descriptor iosurface:surface plane:0];
    [self note:@"iosurface: device texture from surface=%@", texture ? NSStringFromClass([texture class]) : @"nil"];
    id<MTLTexture> plain = [_device newTextureWithDescriptor:descriptor];
    [self note:@"iosurface: device plain texture=%@", plain ? NSStringFromClass([plain class]) : @"nil"];
    CFRelease(surface);
}

- (void)finish
{
    [_timer invalidate];
    if (_metalLayer != nil) {
        [self note:@"metal: frames=%lu nilDrawables=%lu nilRender=%lu nilBlit=%lu commandErrors=%lu", (unsigned long)_frames,
                   (unsigned long)_nilDrawables, (unsigned long)_nilRenderEncoders, (unsigned long)_nilBlitEncoders,
                   (unsigned long)_commandErrors];
    }
    [self note:@"done"];
    NSString *text = [[_lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"];
    NSError *error = nil;
    if (![text writeToFile:self.resultPath atomically:YES encoding:NSUTF8StringEncoding error:&error]) {
        fprintf(stderr, "cannot write %s: %s\n", self.resultPath.UTF8String, error.localizedDescription.UTF8String);
    }
    [NSApp terminate:nil];
}

@end

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        if (argc < 4) {
            fprintf(stderr, "usage: %s <layer|metal|iosurface> <seconds> <result file>\n", argv[0]);
            return 2;
        }
        NSApplication *app = [NSApplication sharedApplication];
        app.activationPolicy = NSApplicationActivationPolicyRegular;
        VVProbe *probe = [[VVProbe alloc] init];
        probe.mode = @(argv[1]);
        probe.seconds = atof(argv[2]) > 0 ? atof(argv[2]) : kDefaultSeconds;
        probe.resultPath = @(argv[3]);
        app.delegate = probe;
        [app run];
    }
    return 0;
}
