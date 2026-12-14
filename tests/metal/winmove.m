// 창 이동 부하 (WI-29.007): 창을 원을 따라 계속 움직여 WindowServer가 매번 합성하게 한다. 사람이 끄는 것과 달리 같은 움직임을
// 되풀이할 수 있어 전후 비교에 쓴다. GUI 세션에서 실행하고, 화면이 잠겨 있으면 뜻이 없다.
//   winmove [초, 기본 30]
// 출력: 움직인 횟수와 초당 횟수. 종료 코드: 0 = 끝까지 움직임, 2 = 화면 없음·사용법
#import <Cocoa/Cocoa.h>

static const NSTimeInterval kStepSeconds = 1.0 / 60.0;
static const CGFloat kRadius = 150;
static const double kRadiansPerStep = 0.05;

int main(int argc, char **argv)
{
    @autoreleasepool {
        const double seconds = argc > 1 ? strtod(argv[1], NULL) : 30;
        NSApplication *app = [NSApplication sharedApplication];
        NSScreen *screen = NSScreen.mainScreen;
        if (argc > 2 || seconds < 1 || seconds > 600 || screen == nil) {
            fprintf(stderr, "사용: winmove [초 1~600] (GUI 세션에서)\n");
            return 2;
        }
        app.activationPolicy = NSApplicationActivationPolicyAccessory;
        const NSPoint center = NSMakePoint(NSMidX(screen.frame) - 300, NSMidY(screen.frame) - 200);
        NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(center.x, center.y, 600, 400)
                                                      styleMask:NSWindowStyleMaskTitled
                                                        backing:NSBackingStoreBuffered
                                                          defer:NO];
        window.title = @"winmove";
        window.level = NSFloatingWindowLevel;
        NSTextField *label = [NSTextField labelWithString:@"VirtioMETAL window move test"];
        label.frame = NSMakeRect(40, 180, 520, 40);
        label.font = [NSFont systemFontOfSize:28];
        [window.contentView addSubview:label];
        [window orderFrontRegardless];
        __block long steps = 0;
        const NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
        [NSTimer scheduledTimerWithTimeInterval:kStepSeconds repeats:YES block:^(NSTimer *timer) {
            const double angle = (double)steps * kRadiansPerStep;
            [window setFrameOrigin:NSMakePoint(center.x + cos(angle) * kRadius, center.y + sin(angle) * kRadius)];
            steps++;
            const NSTimeInterval elapsed = NSProcessInfo.processInfo.systemUptime - start;
            if (elapsed >= seconds) {
                [timer invalidate];
                printf("winmove: steps=%ld seconds=%.1f per-second=%.1f\n", steps, elapsed, (double)steps / elapsed);
                fflush(stdout);
                exit(0);
            }
        }];
        [app run];
    }
    return 0;
}
