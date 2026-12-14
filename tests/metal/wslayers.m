// wslayers: 화면 효과가 있는 창을 하나씩 띄워 WindowServer가 견디는지 본다 (WI-29.004b, REQ-130, MA-142).
// 공개 AppKit·QuartzCore API만 쓴다. Metal은 부르지 않으므로 화면 합성 경로(WindowServer)만 시험한다.
// 사용: wslayers [초] [항목 이름...]   (기본 2초, 모든 항목. GUI 세션에서 실행)
// 항목마다 시작할 때 이름을 바로 써서, WindowServer가 끝나며 이 프로세스도 끝나면 마지막 줄이 그 항목이다.
#import <AppKit/AppKit.h>
#import <CoreImage/CoreImage.h>
#import <QuartzCore/QuartzCore.h>

#include <stdio.h>
#include <stdlib.h>

static const CGFloat kWidth = 420, kHeight = 300;
// 창 전체의 투명도를 1에서 0까지 바꾸는 항목. 26에서 Metal 합성을 켰을 때 WindowServer가 충돌하는 조건이다(MA-142)
static NSString *const kWindowAlpha = @"window-alpha";

// 겹친 하위 레이어가 있는 묶음(묶음 불투명도·마스크·필터가 따로 합성을 요구하게 한다)
static CALayer *group(CGRect frame)
{
    CALayer *layer = [CALayer layer];
    layer.frame = frame;
    layer.backgroundColor = NSColor.systemBlueColor.CGColor;
    for (int i = 0; i < 2; i++) {
        CALayer *child = [CALayer layer];
        child.frame = CGRectMake(20 + 50 * i, 20 + 30 * i, 120, 80);
        child.cornerRadius = 16;
        child.backgroundColor = (i == 0 ? NSColor.systemOrangeColor : NSColor.systemGreenColor).CGColor;
        [layer addSublayer:child];
    }
    return layer;
}

static CALayer *roundMask(CGRect bounds)
{
    CALayer *mask = [CALayer layer];
    mask.frame = bounds;
    mask.cornerRadius = 40;
    mask.backgroundColor = NSColor.blackColor.CGColor;
    return mask;
}

static CIFilter *blur(void)
{
    return [CIFilter filterWithName:@"CIGaussianBlur" withInputParameters:@{kCIInputRadiusKey : @6}];
}

static void addLabel(NSView *view)
{
    NSTextField *label = [NSTextField labelWithString:@"VirtioVGA"];
    label.frame = NSMakeRect(20, 20, 200, 30);
    [view addSubview:label];
}

static NSView *glass(NSRect frame) API_AVAILABLE(macos(26.0))
{
    NSGlassEffectView *view = [[NSGlassEffectView alloc] initWithFrame:frame];
    view.cornerRadius = 20;
    NSView *content = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, frame.size.width, frame.size.height)];
    addLabel(content);
    view.contentView = content;
    return view;
}

// 항목을 view에 넣는다. 이 macOS에 없는 기능이면 NO.
static BOOL build(NSString *name, NSView *view)
{
    const CGRect frame = CGRectMake(40, 40, 300, 200);
    CALayer *root = view.layer;
    CALayer *layer = group(frame);
    if ([name isEqualToString:@"plain"] || [name isEqualToString:kWindowAlpha]) {
    } else if ([name isEqualToString:@"group-opacity"]) {
        layer.opacity = 0.6F;
    } else if ([name isEqualToString:@"mask"]) {
        layer.mask = roundMask(layer.bounds);
    } else if ([name isEqualToString:@"rounded-clip"]) {
        layer.cornerRadius = 40;
        layer.masksToBounds = YES;
    } else if ([name isEqualToString:@"shadow"]) {
        layer.shadowOpacity = 0.8F;
        layer.shadowRadius = 12;
    } else if ([name isEqualToString:@"filter-blur"]) {
        layer.filters = @[ blur() ];
    } else if ([name isEqualToString:@"background-filter"]) {
        layer.backgroundColor = NULL;
        layer.backgroundFilters = @[ blur() ];
        [root addSublayer:group(CGRectMake(0, 0, 200, 150))];
    } else if ([name isEqualToString:@"compositing-filter"]) {
        layer.compositingFilter = [CIFilter filterWithName:@"CIMultiplyBlendMode"];
    } else if ([name isEqualToString:@"nested"]) {
        CALayer *inner = group(CGRectMake(60, 40, 200, 140));
        inner.opacity = 0.7F;
        inner.mask = roundMask(inner.bounds);
        CALayer *middle = group(CGRectMake(20, 10, 270, 180));
        middle.opacity = 0.8F;
        middle.filters = @[ blur() ];
        [middle addSublayer:inner];
        layer.opacity = 0.9F;
        layer.mask = roundMask(layer.bounds);
        [layer addSublayer:middle];
    } else if ([name isEqualToString:@"effect-within"] || [name isEqualToString:@"effect-behind"]) {
        NSVisualEffectView *effect = [[NSVisualEffectView alloc] initWithFrame:frame];
        effect.material = NSVisualEffectMaterialHUDWindow;
        effect.state = NSVisualEffectStateActive;
        effect.blendingMode = [name isEqualToString:@"effect-within"] ? NSVisualEffectBlendingModeWithinWindow
                                                                      : NSVisualEffectBlendingModeBehindWindow;
        addLabel(effect);
        [view addSubview:effect];
        return YES;
    } else if ([name hasPrefix:@"glass"]) {
        if (@available(macOS 26.0, *)) {
            [root addSublayer:layer];
            if ([name isEqualToString:@"glass"]) {
                [view addSubview:glass(frame)];
            } else {
                NSGlassEffectContainerView *container = [[NSGlassEffectContainerView alloc] initWithFrame:view.bounds];
                NSView *content = [[NSView alloc] initWithFrame:view.bounds];
                [content addSubview:glass(NSMakeRect(40, 60, 140, 80))];
                [content addSubview:glass(NSMakeRect(190, 60, 140, 80))];
                container.contentView = content;
                container.spacing = 30;
                [view addSubview:container];
            }
            return YES;
        }
        return NO;
    } else {
        return NO;
    }
    [root addSublayer:layer];
    return YES;
}

int main(int argc, const char **argv)
{
    @autoreleasepool {
        const double seconds = argc > 1 ? atof(argv[1]) : 2.0;
        NSArray<NSString *> *names = @[
            @"plain", @"group-opacity", @"mask", @"rounded-clip", @"shadow", @"filter-blur", @"background-filter",
            @"compositing-filter", @"nested", @"effect-within", @"effect-behind", @"glass", @"glass-container", kWindowAlpha
        ];
        if (argc > 2) {
            NSMutableArray *chosen = [NSMutableArray array];
            for (int i = 2; i < argc; i++) {
                [chosen addObject:@(argv[i])];
            }
            names = chosen;
        }
        setvbuf(stdout, NULL, _IOLBF, 0);
        [NSApplication sharedApplication];
        NSApp.activationPolicy = NSApplicationActivationPolicyRegular;
        [NSApp finishLaunching];
        printf("reduceTransparency=%d displays=%lu\n", NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency,
               (unsigned long)NSScreen.screens.count);
        for (NSString *name in names) {
            @autoreleasepool {
                NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(200, 200, kWidth, kHeight)
                                                              styleMask:NSWindowStyleMaskTitled
                                                                backing:NSBackingStoreBuffered
                                                                  defer:NO];
                window.releasedWhenClosed = NO;
                window.title = name;
                window.contentView.wantsLayer = YES;
                window.contentView.layerUsesCoreImageFilters = YES;
                printf("%s ", name.UTF8String);
                fflush(stdout);
                if (!build(name, window.contentView)) {
                    printf("not available\n");
                    continue;
                }
                [window orderFrontRegardless];
                const BOOL fade = [name isEqualToString:kWindowAlpha];
                NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
                while (end.timeIntervalSinceNow > 0) {
                    if (fade) {
                        window.alphaValue = end.timeIntervalSinceNow / seconds;
                    }
                    NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny
                                                        untilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]
                                                           inMode:NSDefaultRunLoopMode
                                                          dequeue:YES];
                    if (event != nil) {
                        [NSApp sendEvent:event];
                    }
                }
                [window close];
                printf("shown\n");
            }
        }
        printf("end\n");
    }
    return 0;
}
