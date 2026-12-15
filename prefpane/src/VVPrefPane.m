// VirtioVGA 설정 패널 (WI-25.002, REQ-121).
//
// 시스템 설정에서 WindowServer Metal 합성(시험 기능)의 켬 조건을 켜고 끈다. 패널은 상태를 읽고 보여 주기만 하고,
// 바꾸는 일은 pkg가 설치한 metal-ws.sh(WI-25.001)에 맡긴다. 읽기(status --keys)는 root가 필요 없고, 바꾸기(on·off)는
// macOS 표준 관리자 인증(do shell script … with administrator privileges)으로 부른다. 패널은 암호를 다루지 않는다.
// 화면은 nib 없이 코드로 만든다(빌드를 clang 한 번으로 끝내려고). 문자열은 Localizable.strings(한국어·영어)에 있다.
#import <AppKit/AppKit.h>
#import <PreferencePanes/PreferencePanes.h>

static NSString *const kSwitchScript = @"/Library/Application Support/VirtioVGA/metal-ws.sh";
// 패널 폭. 시스템 설정이 옛 방식 패널을 띄우는 영역의 폭에 맞춘다(System Preferences 시절 표준 668pt).
static const CGFloat kPaneWidth = 668;
static const CGFloat kMargin = 20;
// 스위치 옆 제목과 알림 줄의 폭(스위치 자리 60을 뺌).
static const CGFloat kNarrowTextWidth = kPaneWidth - 2 * kMargin - 60;
static const CGFloat kHelpHeight = 300;
// 라이선스 창의 글 상자 크기
static const CGFloat kLicenseWidth = 620;
static const CGFloat kLicenseHeight = 420;

@interface VVPrefPane : NSPreferencePane
@end

@implementation VVPrefPane {
    NSSwitch *_switch;
    NSTextField *_current;
    NSTextField *_next;
    NSTextField *_bundle;
    NSTextField *_sip;
    NSTextField *_args;
    NSTextField *_build;
    NSTextField *_notice;
    NSStackView *_stack;
    NSButton *_restart;
    NSDictionary<NSString *, NSString *> *_state;
}

static NSString *L(NSString *key)
{
    return [[NSBundle bundleForClass:[VVPrefPane class]] localizedStringForKey:key value:key table:nil];
}

static NSTextField *label(NSString *text, NSFont *font, NSColor *color)
{
    NSTextField *field = [NSTextField wrappingLabelWithString:text];
    field.font = font;
    field.textColor = color;
    field.selectable = YES;
    // 줄바꿈 폭을 패널 안쪽 폭으로 정한다. 정하지 않으면 긴 설명이 한 줄로 늘어나 패널 폭을 넓힌다.
    field.preferredMaxLayoutWidth = kPaneWidth - 2 * kMargin;
    return field;
}

// 상태 표의 칸: 짧은 한 줄 글. 줄바꿈 레이블을 표 칸에 넣으면 행 높이 계산이 흔들려 빈 행이 생겼다.
static NSTextField *cell(NSString *text, NSFont *font, NSColor *color)
{
    NSTextField *field = [NSTextField labelWithString:text];
    field.font = font;
    field.textColor = color;
    return field;
}

- (NSView *)loadMainView
{
    NSStackView *stack = [NSStackView stackViewWithViews:@[]];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 10;
    stack.edgeInsets = NSEdgeInsetsMake(kMargin, kMargin, kMargin, kMargin);
    stack.translatesAutoresizingMaskIntoConstraints = NO;

    [stack addView:label(L(@"title"), [NSFont boldSystemFontOfSize:20], NSColor.labelColor) inGravity:NSStackViewGravityTop];
    [stack addView:label(L(@"subtitle"), [NSFont systemFontOfSize:12], NSColor.secondaryLabelColor) inGravity:NSStackViewGravityTop];

    // 스위치 줄
    _switch = [NSSwitch new];
    _switch.target = self;
    _switch.action = @selector(switchChanged:);
    NSTextField *switchTitle = label(L(@"ws.title"), [NSFont boldSystemFontOfSize:14], NSColor.labelColor);
    NSStackView *switchRow = [NSStackView stackViewWithViews:@[ _switch, switchTitle ]];
    switchRow.spacing = 10;
    [stack addView:switchRow inGravity:NSStackViewGravityTop];
    [stack addView:label(L(@"ws.summary"), [NSFont systemFontOfSize:12], NSColor.secondaryLabelColor) inGravity:NSStackViewGravityTop];

    // 상태와 사전 조건
    NSFont *body = [NSFont systemFontOfSize:13];
    _current = cell(@"", body, NSColor.labelColor);
    _next = cell(@"", body, NSColor.labelColor);
    _bundle = cell(@"", body, NSColor.labelColor);
    _sip = cell(@"", body, NSColor.labelColor);
    _args = cell(@"", body, NSColor.labelColor);
    _build = cell(@"", body, NSColor.labelColor);
    NSGridView *grid = [NSGridView gridViewWithViews:@[
        @[ cell(L(@"status.current"), body, NSColor.secondaryLabelColor), _current ],
        @[ cell(L(@"status.next"), body, NSColor.secondaryLabelColor), _next ],
        @[ cell(L(@"prereq.bundle"), body, NSColor.secondaryLabelColor), _bundle ],
        @[ cell(L(@"prereq.sip"), body, NSColor.secondaryLabelColor), _sip ],
        @[ cell(L(@"prereq.args"), body, NSColor.secondaryLabelColor), _args ],
        @[ cell(L(@"prereq.build"), body, NSColor.secondaryLabelColor), _build ],
    ]];
    grid.rowSpacing = 4;
    grid.columnSpacing = 12;
    // 스택이 남는 높이를 표의 행에 나눠 주지 않게(빈 행이 생겼다) 표를 내용 높이에 붙인다.
    [grid setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationVertical];
    [grid setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationVertical];
    // 폭도 내용에 붙인다. 정하지 않으면 남는 폭이 첫 열에 갈 때가 있어 값 열의 위치가 실행마다 달랐다(WI-30.011).
    [grid setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    [stack addView:grid inGravity:NSStackViewGravityTop];

    _notice = label(@"", [NSFont systemFontOfSize:12], NSColor.systemOrangeColor);
    [stack addView:_notice inGravity:NSStackViewGravityTop];

    NSButton *refresh = [NSButton buttonWithTitle:L(@"button.refresh") target:self action:@selector(refresh:)];
    _restart = [NSButton buttonWithTitle:L(@"button.restart") target:self action:@selector(restart:)];
    NSButton *licenses = [NSButton buttonWithTitle:L(@"button.licenses") target:self action:@selector(showLicenses:)];
    NSStackView *buttons = [NSStackView stackViewWithViews:@[ refresh, _restart, licenses ]];
    buttons.spacing = 8;
    [stack addView:buttons inGravity:NSStackViewGravityTop];

    // 자세한 설명과 M7로 되돌리는 방법(REQ-121 v4.6). 길어서 스크롤되는 읽기 전용 글 상자에 둔다.
    [stack addView:label(L(@"help.heading"), [NSFont boldSystemFontOfSize:14], NSColor.labelColor) inGravity:NSStackViewGravityTop];
    NSScrollView *scroll = [NSTextView scrollableTextView];
    NSTextView *help = scroll.documentView;
    help.editable = NO;
    help.selectable = YES;
    help.drawsBackground = NO;
    help.textContainerInset = NSMakeSize(6, 6);
    help.font = [NSFont systemFontOfSize:12];
    help.textColor = NSColor.labelColor;
    help.string = L(@"help.text");
    scroll.borderType = NSBezelBorder;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll.heightAnchor constraintEqualToConstant:kHelpHeight].active = YES;
    [scroll.widthAnchor constraintEqualToConstant:kPaneWidth - 2 * kMargin].active = YES;
    [stack addView:scroll inGravity:NSStackViewGravityTop];

    NSView *root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, kPaneWidth, 10)];
    [root addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:root.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
        [root.widthAnchor constraintEqualToConstant:kPaneWidth],
    ]];
    for (NSTextField *field in @[ switchTitle, _notice ]) {
        [field.widthAnchor constraintLessThanOrEqualToConstant:kNarrowTextWidth].active = YES;
        // 줄바꿈 폭도 같은 값으로 둔다. 더 넓게 두면 한 줄로 배치된 뒤 폭 제한에 잘렸다(알림 끝이 보이지 않음, WI-28.007).
        field.preferredMaxLayoutWidth = kNarrowTextWidth;
    }
    _stack = stack;
    self.mainView = root;
    [self mainViewDidLoad];  // 기본 loadMainView(nib)를 쓰지 않으므로 직접 알린다. 크기는 refresh가 내용에 맞춘다
    return root;
}

- (void)mainViewDidLoad
{
    [self refresh:nil];
}

- (void)didSelect
{
    [self refresh:nil];
}

// metal-ws.sh status --keys를 읽는다(root 필요 없음).
- (NSDictionary<NSString *, NSString *> *)readStatus:(NSString **)error
{
    if (![NSFileManager.defaultManager isExecutableFileAtPath:kSwitchScript]) {
        *error = [NSString stringWithFormat:L(@"error.missing"), kSwitchScript];
        return nil;
    }
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:kSwitchScript];
    task.arguments = @[ @"status", @"--keys" ];
    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    task.standardError = [NSFileHandle fileHandleWithNullDevice];
    NSError *launchError = nil;
    if (![task launchAndReturnError:&launchError]) {
        *error = launchError.localizedDescription;
        return nil;
    }
    NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
    NSMutableDictionary *values = [NSMutableDictionary dictionary];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        NSRange equals = [line rangeOfString:@"="];
        if (equals.location != NSNotFound) {
            values[[line substringToIndex:equals.location]] = [line substringFromIndex:equals.location + 1];
        }
    }
    if (task.terminationStatus != 0 || values[@"current"] == nil) {
        *error = [NSString stringWithFormat:L(@"error.status"), task.terminationStatus];
        return nil;
    }
    return values;
}

static NSString *stateText(NSString *value)
{
    if ([value isEqualToString:@"on"]) {
        return L(@"state.on");
    }
    if ([value isEqualToString:@"off"]) {
        return L(@"state.off");
    }
    return L(@"state.unknown");
}

static NSString *checkText(BOOL ok)
{
    return ok ? L(@"check.ok") : L(@"check.no");
}

- (BOOL)prerequisitesMet
{
    return [_state[@"bundle"] isEqualToString:@"yes"] && [_state[@"sip"] isEqualToString:@"0x203"] &&
           [_state[@"required_args"] isEqualToString:@"yes"] && [_state[@"build_allowed"] isEqualToString:@"yes"];
}

- (void)refresh:(id)sender
{
    (void)sender;
    NSString *error = nil;
    _state = [self readStatus:&error];
    if (_state == nil) {
        _switch.enabled = NO;
        _restart.enabled = NO;
        for (NSTextField *field in @[ _current, _next, _bundle, _sip, _args, _build ]) {
            field.stringValue = @"—";
        }
        _notice.stringValue = error ?: @"";
        _notice.hidden = _notice.stringValue.length == 0;
        [self fitToContent];
        return;
    }
    NSString *current = _state[@"current"];
    // 다음 부팅을 모르면(상태 파일이 아직 없음) 이번 부팅과 같다고 본다.
    NSString *next = [_state[@"next"] isEqualToString:@"unknown"] ? current : _state[@"next"];
    _current.stringValue = stateText(current);
    _next.stringValue = stateText(next);
    _bundle.stringValue = checkText([_state[@"bundle"] isEqualToString:@"yes"]);
    _sip.stringValue = checkText([_state[@"sip"] isEqualToString:@"0x203"]);
    _args.stringValue = checkText([_state[@"required_args"] isEqualToString:@"yes"]);
    // 켬 조건을 허용하는 빌드인지(Q-30, WI-28.007). 옛 metal-ws.sh에는 이 키가 없어 맞지 않음으로 보인다.
    _build.stringValue = [NSString stringWithFormat:@"%@ (%@)", checkText([_state[@"build_allowed"] isEqualToString:@"yes"]),
                                                    _state[@"build"] ?: @"?"];
    _switch.state = [next isEqualToString:@"on"] ? NSControlStateValueOn : NSControlStateValueOff;
    // 켜져 있으면 언제든 끌 수 있고, 꺼져 있으면 사전 조건이 맞을 때만 켤 수 있다.
    _switch.enabled = [next isEqualToString:@"on"] || [self prerequisitesMet];
    BOOL pending = ![next isEqualToString:current];
    _restart.enabled = pending;
    if (pending) {
        _notice.stringValue = L(@"notice.pending");
    } else if (![next isEqualToString:@"on"] && ![self prerequisitesMet]) {
        _notice.stringValue = L(@"notice.prereq");
    } else {
        _notice.stringValue = @"";
    }
    _notice.hidden = _notice.stringValue.length == 0;  // 빈 알림 줄이 자리를 차지하지 않게
    [self fitToContent];
}

// 알림 줄이 나타나거나 두 줄이 되면 내용 높이가 바뀐다. 처음 크기에 고정하면 넘친 만큼 위쪽(제목)이 잘렸다(WI-28.007).
- (void)fitToContent
{
    NSView *root = self.mainView;
    if (root == nil || _stack == nil) {
        return;
    }
    [root layoutSubtreeIfNeeded];
    // 폭은 늘 패널 폭으로 둔다. 스택의 fittingSize에는 오른쪽 여백이 빠져 내용이 오른쪽 끝에 붙었다(WI-30.011).
    const NSSize size = NSMakeSize(kPaneWidth, _stack.fittingSize.height);
    if (!NSEqualSizes(root.frame.size, size)) {
        [root setFrameSize:size];
    }
}

- (BOOL)confirm:(NSString *)title text:(NSString *)text style:(NSAlertStyle)style
{
    NSAlert *alert = [NSAlert new];
    alert.messageText = title;
    alert.informativeText = text;
    alert.alertStyle = style;
    [alert addButtonWithTitle:L(@"button.continue")];
    [alert addButtonWithTitle:L(@"button.cancel")];
    return [alert runModal] == NSAlertFirstButtonReturn;
}

// 관리자 인증으로 명령을 실행한다. 사용자가 취소하면 NO와 빈 오류.
- (BOOL)runPrivileged:(NSString *)command error:(NSString **)error
{
    NSString *escaped = [command stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
    escaped = [escaped stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
    NSString *source = [NSString stringWithFormat:@"do shell script \"%@\" with administrator privileges", escaped];
    NSDictionary *info = nil;
    NSAppleEventDescriptor *result = [[[NSAppleScript alloc] initWithSource:source] executeAndReturnError:&info];
    if (result == nil) {
        NSNumber *code = info[NSAppleScriptErrorNumber];
        *error = code.integerValue == -128 ? nil : (info[NSAppleScriptErrorMessage] ?: @"?");  // -128 = 사용자가 취소
        return NO;
    }
    return YES;
}

static NSString *shellQuote(NSString *text)
{
    return [NSString stringWithFormat:@"'%@'", [text stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
}

- (void)switchChanged:(NSSwitch *)sender
{
    BOOL turnOn = sender.state == NSControlStateValueOn;
    BOOL ok = turnOn ? [self confirm:L(@"confirm.on.title") text:L(@"confirm.on.text") style:NSAlertStyleCritical]
                     : [self confirm:L(@"confirm.off.title") text:L(@"confirm.off.text") style:NSAlertStyleInformational];
    if (ok) {
        NSString *command = [NSString stringWithFormat:@"%@ %@ --yes", shellQuote(kSwitchScript), turnOn ? @"on" : @"off"];
        NSString *error = nil;
        if (![self runPrivileged:command error:&error] && error != nil) {
            NSAlert *alert = [NSAlert new];
            alert.messageText = L(@"error.failed.title");
            alert.informativeText = error;
            alert.alertStyle = NSAlertStyleWarning;
            [alert runModal];
        }
    }
    [self refresh:nil];  // 취소·실패면 스위치가 실제 상태로 돌아간다
}

// 이 프로젝트의 MIT 라이선스와 제3자 고지 전문(Mesa·LLVM 등, scripts/make-notices.sh가 만들어 패널에 넣음)을 보여 준다.
- (void)showLicenses:(id)sender
{
    (void)sender;
    NSString *path = [[NSBundle bundleForClass:[VVPrefPane class]] pathForResource:@"THIRD-PARTY-NOTICES" ofType:@"txt"];
    NSString *text = path != nil ? [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL] : nil;
    NSAlert *alert = [NSAlert new];
    alert.messageText = L(@"licenses.title");
    alert.informativeText = text != nil ? L(@"licenses.text") : L(@"licenses.missing");
    if (text != nil) {
        NSScrollView *scroll = [NSTextView scrollableTextView];
        scroll.frame = NSMakeRect(0, 0, kLicenseWidth, kLicenseHeight);
        scroll.borderType = NSBezelBorder;
        NSTextView *view = scroll.documentView;
        view.editable = NO;
        view.selectable = YES;
        view.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
        view.textColor = NSColor.labelColor;
        view.string = text;
        alert.accessoryView = scroll;
    }
    [alert addButtonWithTitle:L(@"button.close")];
    [alert runModal];
}

- (void)restart:(id)sender
{
    (void)sender;
    if (![self confirm:L(@"confirm.restart.title") text:L(@"confirm.restart.text") style:NSAlertStyleInformational]) {
        return;
    }
    NSString *error = nil;
    if (![self runPrivileged:@"/sbin/shutdown -r now" error:&error] && error != nil) {
        NSAlert *alert = [NSAlert new];
        alert.messageText = L(@"error.failed.title");
        alert.informativeText = error;
        [alert runModal];
    }
}

@end
