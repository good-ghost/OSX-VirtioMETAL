// 설정 패널 화면을 PNG로 그린다 (WI-25.002). 시스템 설정 없이 패널을 불러 그리므로 언어·화면 모드를 바꿔 가며
// 화면 기록 권한 없이 확인할 수 있다.
// 사용: render <VirtioVGA.prefPane> <light|dark> <out.png> [-AppleLanguages '(ko)']
// 빌드: render-Info.plist를 __TEXT,__info_plist로 넣어야 한다(CFBundleAllowMixedLocalizations: 앱이 아닌 도구가 불러온
//       번들도 -AppleLanguages의 언어를 쓰게).
//   버튼도 누른다(WI-30.011): 새로 고침, 재부팅, 라이선스, 켬·끔 스위치. 뜨는 창을 <out>-<이름>.png로 남기고 취소(닫기)를 누른다.
//   '계속'은 관리자 암호를 묻고 설정을 바꾸므로 누르지 않는다. 창이 뜨지 않거나 버튼이 모자라거나 여백·열 위치가
//   어긋나면 종료 코드 1.
//   help 상자는 맨 아래까지 스크롤한 그림도 <out>-help-end.png로 남긴다.
#import <AppKit/AppKit.h>
#import <PreferencePanes/PreferencePanes.h>

static const CGFloat kMargin = 20;  // VVPrefPane.m의 여백과 같은 값

// 창 배경은 WindowServer가 그려 뷰 그림에는 투명하게 남는다. 실제처럼 보이게 창 배경색 위에 그린다.
static BOOL writePNG(NSView *view, NSString *path)
{
    NSBitmapImageRep *drawn = [view bitmapImageRepForCachingDisplayInRect:view.bounds];
    [view cacheDisplayInRect:view.bounds toBitmapImageRep:drawn];
    NSBitmapImageRep *rep = [view bitmapImageRepForCachingDisplayInRect:view.bounds];
    NSGraphicsContext *context = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = context;
    const NSRect area = NSMakeRect(0, 0, view.bounds.size.width, view.bounds.size.height);
    [view.effectiveAppearance performAsCurrentDrawingAppearance:^{
        [NSColor.windowBackgroundColor setFill];
        NSRectFill(area);
    }];
    [drawn drawInRect:area fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:NO hints:nil];
    [NSGraphicsContext restoreGraphicsState];
    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    return [png writeToFile:path atomically:YES];
}

static NSScrollView *findScroll(NSView *view)
{
    if ([view isKindOfClass:[NSScrollView class]]) {
        return (NSScrollView *)view;
    }
    for (NSView *sub in view.subviews) {
        NSScrollView *found = findScroll(sub);
        if (found != nil) {
            return found;
        }
    }
    return nil;
}

static NSGridView *findGrid(NSView *view)
{
    if ([view isKindOfClass:[NSGridView class]]) {
        return (NSGridView *)view;
    }
    for (NSView *sub in view.subviews) {
        NSGridView *found = findGrid(sub);
        if (found != nil) {
            return found;
        }
    }
    return nil;
}

// 설명 상자의 오른쪽 여백과, 값 열이 가장 긴 이름 바로 뒤에서 시작하는지를 본다(WI-30.011에서 고친 두 결함).
static BOOL checkLayout(NSView *view, NSScrollView *scroll)
{
    NSGridView *grid = findGrid(view);
    if (grid == nil || scroll == nil) {
        fprintf(stderr, "grid or help box missing\n");
        return NO;
    }
    const CGFloat right = NSMaxX(view.bounds) - NSMaxX([scroll convertRect:scroll.bounds toView:view]);
    CGFloat nameWidth = 0;
    for (NSInteger row = 0; row < grid.numberOfRows; row++) {
        NSView *name = [grid cellAtColumnIndex:0 rowIndex:row].contentView;
        nameWidth = MAX(nameWidth, name.intrinsicContentSize.width);
    }
    const CGFloat valueX = NSMinX([grid cellAtColumnIndex:1 rowIndex:0].contentView.frame);
    const CGFloat gap = valueX - nameWidth;
    const BOOL ok = fabs(right - kMargin) <= 1 && fabs(gap - grid.columnSpacing) <= 4;
    printf("layout right=%.1f value-x=%.1f gap=%.1f %s\n", right, valueX, gap, ok ? "ok" : "BAD");
    return ok;
}

static NSButton *buttonWithAction(NSView *view, SEL action)
{
    if ([view isKindOfClass:[NSButton class]] && ((NSButton *)view).action == action) {
        return (NSButton *)view;
    }
    for (NSView *sub in view.subviews) {
        NSButton *found = buttonWithAction(sub, action);
        if (found != nil) {
            return found;
        }
    }
    return nil;
}

// press가 띄우는 NSAlert를 그림으로 남기고 마지막 버튼(취소·닫기)을 누른다. 창이 떴으면 YES.
static BOOL captureAlert(NSString *path, NSUInteger buttons, void (^press)(void))
{
    __block BOOL captured = NO;
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.5 repeats:NO block:^(NSTimer *t) {
        (void)t;
        NSWindow *window = NSApp.modalWindow;
        if (window == nil) {
            return;
        }
        NSView *content = window.contentView;
        [content layoutSubtreeIfNeeded];
        NSMutableArray<NSButton *> *found = [NSMutableArray array];
        NSMutableArray<NSView *> *queue = [NSMutableArray arrayWithObject:content];
        while (queue.count > 0) {
            NSView *view = queue.firstObject;
            [queue removeObjectAtIndex:0];
            if ([view isKindOfClass:[NSButton class]] && ((NSButton *)view).title.length > 0 && !view.hidden) {
                [found addObject:(NSButton *)view];
            }
            [queue addObjectsFromArray:view.subviews];
        }
        captured = writePNG(content, path) && found.count == buttons;
        printf("dialog %s (%.0fx%.0f) buttons=%lu\n", path.lastPathComponent.UTF8String, content.frame.size.width, content.frame.size.height,
               (unsigned long)found.count);
        [NSApp stopModalWithCode:buttons == 1 ? NSAlertFirstButtonReturn : NSAlertSecondButtonReturn];
    }];
    [NSRunLoop.currentRunLoop addTimer:timer forMode:NSModalPanelRunLoopMode];
    press();
    [timer invalidate];
    return captured;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc < 4) {
            fprintf(stderr, "usage: render <pane> <light|dark> <out.png>\n");
            return 2;
        }
        [NSApplication sharedApplication];
        NSString *appearance = strcmp(argv[2], "dark") == 0 ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua;
        NSApp.appearance = [NSAppearance appearanceNamed:appearance];
        NSBundle *bundle = [NSBundle bundleWithPath:@(argv[1])];
        if (![bundle load]) {
            fprintf(stderr, "cannot load %s\n", argv[1]);
            return 1;
        }
        NSPreferencePane *pane = [[bundle.principalClass alloc] initWithBundle:bundle];
        NSView *view = [pane loadMainView];
        NSWindow *window = [[NSWindow alloc] initWithContentRect:view.frame styleMask:NSWindowStyleMaskBorderless
                                                         backing:NSBackingStoreBuffered defer:NO];
        window.appearance = NSApp.appearance;
        NSView *background = [[NSView alloc] initWithFrame:view.frame];
        background.wantsLayer = YES;
        [background addSubview:view];
        window.contentView = background;
        [background.effectiveAppearance performAsCurrentDrawingAppearance:^{
            background.layer.backgroundColor = NSColor.windowBackgroundColor.CGColor;
        }];
        [background layoutSubtreeIfNeeded];
        NSString *out = @(argv[3]);
        if (!writePNG(background, out)) {
            return 1;
        }
        NSScrollView *scroll = findScroll(view);
        const BOOL layoutOK = checkLayout(view, scroll);
        if (scroll != nil) {
            NSTextView *doc = scroll.documentView;
            // 글 배치는 보이는 만큼만 되어 있다. 끝까지 배치해야 맨 아래로 간다.
            [doc.layoutManager ensureLayoutForTextContainer:doc.textContainer];
            [doc scrollPoint:NSMakePoint(0, NSMaxY(doc.frame))];
            [background layoutSubtreeIfNeeded];
            writePNG(background, [[out stringByDeletingPathExtension] stringByAppendingString:@"-help-end.png"]);
        }
        printf("wrote %s (%.0fx%.0f)\n", argv[3], view.frame.size.width, view.frame.size.height);
        NSString *base = [out stringByDeletingPathExtension];
        NSString *(^named)(NSString *) = ^(NSString *name) {
            return [NSString stringWithFormat:@"%@-%@.png", base, name];
        };
        NSButton *refresh = buttonWithAction(view, NSSelectorFromString(@"refresh:"));
        NSButton *restart = buttonWithAction(view, NSSelectorFromString(@"restart:"));
        NSButton *licenses = buttonWithAction(view, NSSelectorFromString(@"showLicenses:"));
        if (refresh == nil || restart == nil || licenses == nil) {
            fprintf(stderr, "buttons missing\n");
            return 1;
        }
        [refresh performClick:nil];
        BOOL ok = captureAlert(named(@"licenses"), 1, ^{
            [licenses performClick:nil];
        });
        // 바꿀 것이 없으면 재부팅 버튼은 꺼져 있다. 창은 동작(action)을 바로 불러 확인한다.
        printf("restart enabled=%d\n", restart.enabled);
        ok = captureAlert(named(@"restart"), 2, ^{
            [NSApp sendAction:restart.action to:restart.target from:restart];
        }) && ok;
        for (int on = 1; on >= 0; on--) {
            NSSwitch *toggle = [[NSSwitch alloc] init];
            toggle.state = on ? NSControlStateValueOn : NSControlStateValueOff;
            ok = captureAlert(named(on ? @"switch-on" : @"switch-off"), 2, ^{
                [NSApp sendAction:NSSelectorFromString(@"switchChanged:") to:pane from:toggle];
            }) && ok;
        }
        return ok && layoutOK ? 0 : 1;
    }
}
