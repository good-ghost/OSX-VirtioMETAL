// 설정 패널 화면을 PNG로 그린다 (WI-25.002). 시스템 설정 없이 패널을 불러 그리므로 언어·화면 모드를 바꿔 가며
// 화면 기록 권한 없이 확인할 수 있다.
// 사용: render <VirtioVGA.prefPane> <light|dark> <out.png> [-AppleLanguages '(ko)']
// 빌드: render-Info.plist를 __TEXT,__info_plist로 넣어야 한다(CFBundleAllowMixedLocalizations: 앱이 아닌 도구가 불러온
//       번들도 -AppleLanguages의 언어를 쓰게).
//   help 상자는 맨 아래까지 스크롤한 그림도 <out>-help-end.png로 남긴다.
#import <AppKit/AppKit.h>
#import <PreferencePanes/PreferencePanes.h>

static BOOL writePNG(NSView *view, NSString *path)
{
    NSBitmapImageRep *rep = [view bitmapImageRepForCachingDisplayInRect:view.bounds];
    [view cacheDisplayInRect:view.bounds toBitmapImageRep:rep];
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
        if (scroll != nil) {
            NSView *doc = scroll.documentView;
            [doc scrollPoint:NSMakePoint(0, NSMaxY(doc.frame))];
            [background layoutSubtreeIfNeeded];
            writePNG(background, [[out stringByDeletingPathExtension] stringByAppendingString:@"-help-end.png"]);
        }
        printf("wrote %s (%.0fx%.0f)\n", argv[3], view.frame.size.width, view.frame.size.height);
        return 0;
    }
}
