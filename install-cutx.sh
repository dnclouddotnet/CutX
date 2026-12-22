#!/bin/bash
# Cài CutX: biên dịch và ký ngay trên máy này, rồi cài vào Applications.
# Chạy:  bash ~/Downloads/install-cutx.sh
set -euo pipefail

ID="net.dncloud.cutx"
say()  { printf '\n==> %s\n' "$1"; }
fail() { printf '\nLỖI: %s\n' "$1" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] || fail "Script này chỉ chạy trên macOS."
[ "$(id -u)" -ne 0 ] || fail "Đừng chạy bằng sudo."
OS_MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
[ "$OS_MAJOR" -ge 13 ] || fail "Cần macOS 13 trở lên."

if ! xcode-select -p >/dev/null 2>&1 || ! xcrun --sdk macosx --find clang >/dev/null 2>&1; then
    xcode-select --install 2>/dev/null || true
    fail "Máy chưa có Command Line Tools. Bấm Install ở cửa sổ vừa hiện, đợi xong rồi chạy lại lệnh này."
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/cutx.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/CutX.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$WORK/CutX.iconset"

cat > "$WORK/CutX.m" <<'CUTX_SOURCE_END'
// CutX - Cmd+X / Cmd+V để cắt và di chuyển file trong Finder.
// Viết lại dựa trên cmdX (https://github.com/YONN2222/cmdX), MIT License, (c) 2025 Yonn.
// Không dùng mạng, không thu thập dữ liệu.

#ifndef CUTX_STUB
#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>
#import <ServiceManagement/ServiceManagement.h>
#endif

#pragma mark - Trạng thái "đang cắt"

// Chỉ di chuyển khi clipboard vẫn đúng là thứ Finder vừa chép lúc bấm Cmd+X.
typedef struct {
    bool armed, settled;
    long start, expected;
    double began;
} CutState;

static void CutBegin(CutState *s, long count, double now) {
    *s = (CutState){ .armed = true, .settled = false, .start = count, .expected = count, .began = now };
}

static void CutCancel(CutState *s) { s->armed = s->settled = false; }

// Finder ghi clipboard sau một lúc nên phải theo dõi. Trả về true đúng lúc vừa chép xong.
static bool CutObserve(CutState *s, long count, bool hasFiles, double now) {
    if (!s->armed) return false;
    double age = now - s->began;
    if (!s->settled) {
        if (count != s->start && hasFiles && age <= 2.0) {
            s->settled = true;
            s->expected = count;
            return true;
        }
        if (age > 2.0) CutCancel(s);           // không chọn file nào
    } else if (count != s->expected && hasFiles && age <= 0.5) {
        s->expected = count;                   // Finder ghi thêm lần nữa
    }
    return false;
}

static bool CutConsume(CutState *s, long count, bool hasFiles, double now) {
    CutObserve(s, count, hasFiles, now);
    bool move = s->armed && s->settled && s->expected == count;
    CutCancel(s);
    return move;
}

#ifndef CUTX_LOGIC_ONLY

static NSString *const kHideIcon = @"hideIcon";
static NSString *const kSound = @"cutSound";
static NSString *const kLoginConfigured = @"loginConfigured";

enum { kKeyX = 7, kKeyC = 8, kKeyV = 9 };

static CGEventRef TapCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *info);

static bool ClipboardHasFiles(void) {
    NSArray *types = NSPasteboard.generalPasteboard.types;
    return [types containsObject:@"public.file-url"] || [types containsObject:@"NSFilenamesPboardType"];
}

static double Now(void) { return NSProcessInfo.processInfo.systemUptime; }

static void PostShortcut(CGKeyCode key, CGEventFlags flags) {
    CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
    for (int down = 1; down >= 0; down--) {
        CGEventRef e = CGEventCreateKeyboardEvent(source, key, down == 1);
        if (!e) continue;
        CGEventSetFlags(e, flags);
        // Gửi vào sau tap của chính mình nên không bị lặp vô hạn.
        CGEventPost(kCGAnnotatedSessionEventTap, e);
        CFRelease(e);
    }
    if (source) CFRelease(source);
}

// Đang đổi tên file hoặc gõ ô tìm kiếm thì giữ nguyên cắt/dán chữ bình thường.
static bool IsEditingText(pid_t pid) {
    bool editing = false;
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    AXUIElementSetMessagingTimeout(app, 0.25f);
    CFTypeRef focused = NULL, role = NULL;
    AXError err = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute, &focused);
    if (err == kAXErrorCannotComplete) {
        editing = true;                        // Finder đang bận: không đụng vào phím
    } else if (err == kAXErrorSuccess && focused && CFGetTypeID(focused) == AXUIElementGetTypeID()) {
        AXUIElementRef el = (AXUIElementRef)focused;
        AXUIElementSetMessagingTimeout(el, 0.25f);
        if (AXUIElementCopyAttributeValue(el, kAXRoleAttribute, &role) == kAXErrorSuccess && role &&
            CFGetTypeID(role) == CFStringGetTypeID() &&
            (CFEqual(role, kAXTextFieldRole) || CFEqual(role, kAXTextAreaRole) || CFEqual(role, kAXComboBoxRole))) {
            Boolean settable = false;
            editing = AXUIElementIsAttributeSettable(el, kAXValueAttribute, &settable) == kAXErrorSuccess && settable;
        }
    }
    if (role) CFRelease(role);
    if (focused) CFRelease(focused);
    CFRelease(app);
    return editing;
}

#pragma mark - App

@interface AppDelegate : NSObject <NSApplicationDelegate, NSMenuDelegate> {
    CutState _cut;
    int _swallowRepeatOf;
    CFMachPortRef _tap;
    CFRunLoopSourceRef _tapSource;
    bool _tapFailed;
    NSStatusItem *_item;
    NSTimer *_watchdog, *_poll;
    id _activity;
}
- (CGEventRef)handle:(CGEventType)type event:(CGEventRef)event;
@end

static CGEventRef TapCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *info) {
    return [(__bridge AppDelegate *)info handle:type event:event];
}

@implementation AppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    _swallowRepeatOf = -1;
    // Tránh App Nap làm phím bị trễ.
    _activity = [NSProcessInfo.processInfo
        beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep
                          reason:@"Lắng nghe phím tắt trong Finder"];

    _item = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    NSMenu *menu = [[NSMenu alloc] init];
    menu.delegate = self;
    menu.autoenablesItems = NO;
    _item.menu = menu;

    [self sync];
    if (!_tap) [self askPermission];

    // Chạy suốt: bắt được lúc vừa cấp quyền, vừa thu hồi quyền, hoặc tap bị hệ thống tắt.
    _watchdog = [NSTimer timerWithTimeInterval:2 target:self selector:@selector(sync) userInfo:nil repeats:YES];
    _watchdog.tolerance = 0.5;
    [NSRunLoop.mainRunLoop addTimer:_watchdog forMode:NSRunLoopCommonModes];

    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    if (![d boolForKey:kLoginConfigured]) {
        [d setBool:YES forKey:kLoginConfigured];
        NSError *error = nil;
        if (![SMAppService.mainAppService registerAndReturnError:&error]) NSLog(@"CutX: login item: %@", error);
    }
}

// Mở lại app khi đang ẩn biểu tượng thì hiện biểu tượng ra.
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)flag {
    [NSUserDefaults.standardUserDefaults setBool:NO forKey:kHideIcon];
    [self refreshIcon];
    return NO;
}

- (void)refreshIcon {
    BOOL hide = [NSUserDefaults.standardUserDefaults boolForKey:kHideIcon];
    if (_item.visible == hide) _item.visible = !hide;
    NSString *name = !_tap ? @"exclamationmark.triangle.fill" : _cut.settled ? @"scissors.circle.fill" : @"scissors";
    NSImage *image = [NSImage imageWithSystemSymbolName:name accessibilityDescription:@"CutX"];
    image.template = YES;
    _item.button.image = image;
    if (!image) _item.button.title = @"✂";
}

#pragma mark Quyền

- (BOOL)trusted { return AXIsProcessTrusted() || CGPreflightPostEventAccess(); }

- (void)sync {
    BOOL trusted = [self trusted];
    if (_tap && !trusted) [self stopTap];
    if (trusted && !_tap) [self startTap];
    if (_tap && !CGEventTapIsEnabled(_tap)) CGEventTapEnable(_tap, true);
    [self refreshIcon];
}

- (void)startTap {
    _tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault,
                            CGEventMaskBit(kCGEventKeyDown), TapCallback, (__bridge void *)self);
    _tapFailed = _tap == NULL;
    if (!_tap) return;
    _tapSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, _tap, 0);
    CFRunLoopAddSource(CFRunLoopGetMain(), _tapSource, kCFRunLoopCommonModes);
    CGEventTapEnable(_tap, true);
}

- (void)stopTap {
    if (_tapSource) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), _tapSource, kCFRunLoopCommonModes);
        CFRelease(_tapSource);
        _tapSource = NULL;
    }
    if (_tap) {
        CFMachPortInvalidate(_tap);
        CFRelease(_tap);
        _tap = NULL;
    }
    CutCancel(&_cut);
}

- (void)askPermission {
    NSDictionary *options = @{ (__bridge NSString *)kAXTrustedCheckOptionPrompt : @YES };
    AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);
}

- (void)openSettings {
    [NSWorkspace.sharedWorkspace openURL:
        [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]];
}

// Công tắc đã bật mà vẫn báo thiếu: xoá bản ghi quyền cũ của riêng CutX rồi mở lại để xin mới.
- (void)repairPermission {
    NSString *path = NSBundle.mainBundle.bundlePath, *bundleID = NSBundle.mainBundle.bundleIdentifier;
    if (!bundleID) return;
    [self stopTap];
    NSError *error = nil;
    NSTask *reset = [NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/usr/bin/tccutil"]
                                               arguments:@[ @"reset", @"Accessibility", bundleID ]
                                                   error:&error terminationHandler:nil];
    [reset waitUntilExit];
    if (!reset || reset.terminationStatus != 0) {
        [self alert:@"Không xoá được quyền cũ"
               text:@"Mở Cài đặt hệ thống → Quyền riêng tư & Bảo mật → Trợ năng, chọn CutX, bấm dấu trừ (−) để xoá, rồi mở lại CutX."];
        [self openSettings];
        return;
    }
    [NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/bin/sh"]
                                arguments:@[ @"-c", @"sleep 1; exec /usr/bin/open \"$0\"", path ]
                                    error:nil terminationHandler:nil];
    [NSApp terminate:nil];
}

- (void)alert:(NSString *)title text:(NSString *)text {
    [NSApp activateIgnoringOtherApps:YES];
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = title;
    alert.informativeText = text;
    [alert runModal];
}

#pragma mark Phím tắt

- (CGEventRef)handle:(CGEventType)type event:(CGEventRef)event {
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (_tap) CGEventTapEnable(_tap, true);
        return event;
    }
    if (type != kCGEventKeyDown) return event;

    int key = (int)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
    bool repeat = CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat) != 0;
    // Giữ phím lâu: chỉ tính một lần, tránh vừa di chuyển vừa dán thêm bản sao.
    if (repeat && key == _swallowRepeatOf) return NULL;
    _swallowRepeatOf = -1;

    // Chỉ nhận Cmd đơn thuần, không kèm Shift/Option/Control.
    CGEventFlags mods = CGEventGetFlags(event) &
        (kCGEventFlagMaskCommand | kCGEventFlagMaskShift | kCGEventFlagMaskAlternate | kCGEventFlagMaskControl);
    if (mods != kCGEventFlagMaskCommand || (key != kKeyX && key != kKeyC && key != kKeyV)) return event;

    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    if (![front.bundleIdentifier isEqualToString:@"com.apple.finder"]) return event;
    if (IsEditingText(front.processIdentifier)) return event;

    long count = NSPasteboard.generalPasteboard.changeCount;
    if (key == kKeyC) {
        CutCancel(&_cut);
        [self refreshIcon];
        return event;
    }
    if (key == kKeyX) {
        CutBegin(&_cut, count, Now());
        [self startPolling];
        PostShortcut(kKeyC, kCGEventFlagMaskCommand);
    } else {
        bool move = CutConsume(&_cut, count, ClipboardHasFiles(), Now());
        [self refreshIcon];
        if (!move) return event;
        PostShortcut(kKeyV, kCGEventFlagMaskCommand | kCGEventFlagMaskAlternate);
    }
    _swallowRepeatOf = key;
    return NULL;
}

- (void)startPolling {
    [_poll invalidate];
    _poll = [NSTimer timerWithTimeInterval:0.05 target:self selector:@selector(pollClipboard) userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:_poll forMode:NSRunLoopCommonModes];
}

- (void)pollClipboard {
    if (CutObserve(&_cut, NSPasteboard.generalPasteboard.changeCount, ClipboardHasFiles(), Now())) {
        [self refreshIcon];
        if ([NSUserDefaults.standardUserDefaults boolForKey:kSound]) [[NSSound soundNamed:@"Pop"] play];
    }
    if (!_cut.armed || (_cut.settled && Now() - _cut.began > 0.5)) {
        [_poll invalidate];
        _poll = nil;
        [self refreshIcon];
    }
}

#pragma mark Menu

- (NSMenuItem *)add:(NSString *)title action:(SEL)action to:(NSMenu *)menu {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:@""];
    item.target = self;
    item.enabled = action != NULL;
    return item;
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    [self sync];
    [menu removeAllItems];
    if (_tap) {
        [self add:@"✓ Đang hoạt động: ⌘X rồi ⌘V trong Finder" action:NULL to:menu];
    } else {
        [self add:_tapFailed ? @"⚠ Có quyền nhưng chưa bắt được phím" : @"⚠ Chưa có quyền Trợ năng" action:NULL to:menu];
        [self add:@"1. Mở Cài đặt và bật CutX…" action:@selector(openSettings) to:menu];
        [self add:@"2. Đã bật mà vẫn báo thiếu? Sửa quyền" action:@selector(repairPermission) to:menu];
    }
    [menu addItem:NSMenuItem.separatorItem];
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    SMAppServiceStatus login = SMAppService.mainAppService.status;
    [self add:@"Mở cùng máy" action:@selector(toggleLogin) to:menu].state =
        login == SMAppServiceStatusEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    [self add:@"Phát âm thanh khi cắt" action:@selector(toggleSound) to:menu].state =
        [d boolForKey:kSound] ? NSControlStateValueOn : NSControlStateValueOff;
    [self add:@"Ẩn biểu tượng (mở lại CutX để hiện)" action:@selector(hideIcon) to:menu];
    [menu addItem:NSMenuItem.separatorItem];
    [self add:@"Thoát CutX" action:@selector(quit) to:menu];
}

- (void)toggleLogin {
    SMAppService *service = SMAppService.mainAppService;
    NSError *error = nil;
    if (service.status == SMAppServiceStatusRequiresApproval) {
        [SMAppService openSystemSettingsLoginItems];
        return;
    }
    BOOL ok = service.status == SMAppServiceStatusEnabled ? [service unregisterAndReturnError:&error]
                                                          : [service registerAndReturnError:&error];
    if (!ok) [self alert:@"Không đổi được cài đặt mở cùng máy" text:error.localizedDescription ?: @""];
}

- (void)toggleSound {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setBool:![d boolForKey:kSound] forKey:kSound];
    if ([d boolForKey:kSound]) [[NSSound soundNamed:@"Pop"] play];
}

- (void)hideIcon {
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:kHideIcon];
    [self refreshIcon];
}

- (void)quit { [NSApp terminate:nil]; }

@end

#pragma mark - Vẽ icon lúc cài đặt

static int WriteIconset(NSString *dir) {
    for (int points = 16; points <= 512; points *= 2) {
        for (int scale = 1; scale <= 2; scale++) {
            int px = points * scale;
            NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                pixelsWide:px pixelsHigh:px bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
                colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
            [NSGraphicsContext saveGraphicsState];
            NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
            NSRect box = NSInsetRect(NSMakeRect(0, 0, px, px), px * 0.09, px * 0.09);
            [[NSColor colorWithCalibratedRed:0.07 green:0.45 blue:0.42 alpha:1] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:box xRadius:px * 0.19 yRadius:px * 0.19] fill];
            NSDictionary *style = @{ NSFontAttributeName : [NSFont systemFontOfSize:px * 0.36 weight:NSFontWeightBold],
                                     NSForegroundColorAttributeName : NSColor.whiteColor };
            NSSize size = [@"⌘X" sizeWithAttributes:style];
            [@"⌘X" drawAtPoint:NSMakePoint((px - size.width) / 2, (px - size.height) / 2) withAttributes:style];
            [NSGraphicsContext restoreGraphicsState];
            NSString *name = [NSString stringWithFormat:@"icon_%dx%d%@.png", points, points, scale == 2 ? @"@2x" : @""];
            NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
            if (![png writeToFile:[dir stringByAppendingPathComponent:name] atomically:YES]) return 1;
        }
    }
    return 0;
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        if (argc == 3 && strcmp(argv[1], "--iconset") == 0) return WriteIconset(@(argv[2]));
        static AppDelegate *delegate;
        delegate = [[AppDelegate alloc] init];
        app.delegate = delegate;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [app run];
    }
    return 0;
}
#endif
CUTX_SOURCE_END

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>$ID</string>
    <key>CFBundleName</key><string>CutX</string>
    <key>CFBundleExecutable</key><string>CutX</string>
    <key>CFBundleIconFile</key><string>CutX</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

say "Biên dịch"
xcrun --sdk macosx clang -fobjc-arc -O2 -mmacosx-version-min=13.0 \
    -framework Cocoa -framework ApplicationServices -framework ServiceManagement \
    "$WORK/CutX.m" -o "$APP/Contents/MacOS/CutX" || fail "Biên dịch không được. Chụp phần lỗi ở trên gửi lại cho Claude."

if "$APP/Contents/MacOS/CutX" --iconset "$WORK/CutX.iconset" 2>/dev/null; then
    iconutil -c icns "$WORK/CutX.iconset" -o "$APP/Contents/Resources/CutX.icns" || true
fi

say "Ký trên máy này"
codesign --force --sign - --identifier "$ID" "$APP"
codesign --verify --strict "$APP" || fail "Chữ ký không hợp lệ."

DEST="/Applications"
[ -w "$DEST" ] || { DEST="$HOME/Applications"; mkdir -p "$DEST"; }
TARGET="$DEST/CutX.app"
if [ -e "$TARGET" ]; then
    OLD_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$TARGET/Contents/Info.plist" 2>/dev/null || true)"
    [ "$OLD_ID" = "$ID" ] || fail "$TARGET là một app khác, mình không ghi đè."
fi

say "Cài vào $TARGET"
pkill -x CutX 2>/dev/null || true
sleep 1
rm -rf "$TARGET"
ditto "$APP" "$TARGET"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$TARGET" || true

# Mỗi lần build có chữ ký mới, nên xoá quyền cũ của riêng CutX để không bị kẹt "đã bật mà vẫn thiếu".
tccutil reset Accessibility "$ID" >/dev/null 2>&1 || true

if pgrep -x cmdX >/dev/null 2>&1; then
    printf '\nLưu ý: app cmdX cũ vẫn đang chạy. Nên thoát nó và xoá khỏi Applications.\n'
fi

open "$TARGET"
cat <<'DONE'

Xong. Còn một bước:
  1. Ở hộp thoại vừa hiện, bấm "Open System Settings" (Mở Cài đặt hệ thống).
  2. Bật công tắc CutX trong mục Accessibility (Trợ năng).
Biểu tượng tam giác trên thanh menu đổi thành cái kéo là dùng được.
DONE
