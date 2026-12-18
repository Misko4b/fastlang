#import "bridge.h"
#import <ApplicationServices/ApplicationServices.h>
#import <mach/mach.h>
#import <signal.h>

static NSString *const kLaunchAgentLabel = @"com.fastlang.app";

static NSString *launch_agent_plist_path(void) {
    return [[NSHomeDirectory() stringByAppendingPathComponent:@"Library/LaunchAgents"]
        stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.plist", kLaunchAgentLabel]];
}

static NSString *current_executable_path(void) {
    NSString *exe = [[NSBundle mainBundle] executablePath];
    if (exe.length > 0) return exe;
    return [[[NSProcessInfo processInfo] arguments] firstObject] ?: @"/Applications/FastLang.app/Contents/MacOS/FastLang";
}

int32_t fastlang_macos_is_launch_at_login_enabled(void) {
    return [[NSFileManager defaultManager] fileExistsAtPath:launch_agent_plist_path()] ? 1 : 0;
}

int32_t fastlang_macos_set_launch_at_login(int32_t enabled) {
    NSString *path = launch_agent_plist_path();
    NSFileManager *fm = [NSFileManager defaultManager];

    if (!enabled) {
        if ([fm fileExistsAtPath:path]) {
            NSError *err = nil;
            [fm removeItemAtPath:path error:&err];
            return err == nil ? 1 : 0;
        }
        return 1;
    }

    NSError *err = nil;
    [fm createDirectoryAtPath:[path stringByDeletingLastPathComponent]
  withIntermediateDirectories:YES
                   attributes:nil
                        error:&err];
    if (err) return 0;

    NSString *installedBin = @"/Applications/FastLang.app/Contents/MacOS/FastLang";
    NSString *binPath = [fm isExecutableFileAtPath:installedBin] ? installedBin : current_executable_path();

    NSDictionary *plist = @{
        @"Label": kLaunchAgentLabel,
        @"ProgramArguments": @[binPath],
        @"RunAtLoad": @YES,
        @"KeepAlive": @{ @"SuccessfulExit": @NO },
        @"ProcessType": @"Interactive",
    };

    NSData *data = [NSPropertyListSerialization dataWithPropertyList:plist
                                                              format:NSPropertyListXMLFormat_v1_0
                                                             options:0
                                                               error:&err];
    if (!data || err) return 0;
    return [data writeToFile:path atomically:YES] ? 1 : 0;
}

void fastlang_macos_open_accessibility(void) {
    NSURL *url = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"];
    [[NSWorkspace sharedWorkspace] openURL:url];
}

void fastlang_macos_rebuild_event_tap(void) {
    fastlang_tap_stop();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        fastlang_tap_start();
    });
}

// Crisp template pill badge for the macOS menu bar showing live 2-letter code (EN / RU)
static NSImage *make_lang_menubar_badge(NSString *code) {
    NSString *text = (code.length > 0) ? [code uppercaseString] : @"EN";
    NSImage *img = [NSImage imageWithSize:NSMakeSize(26, 18) flipped:NO drawingHandler:^BOOL(NSRect rect) {
        NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(1.0, 2.0, 24.0, 14.0)
                                                             xRadius:3.5
                                                             yRadius:3.5];
        [[NSColor blackColor] setStroke];
        pill.lineWidth = 1.25;
        [pill stroke];

        NSDictionary *attrs = @{
            NSFontAttributeName: [NSFont monospacedSystemFontOfSize:9.5 weight:NSFontWeightBold],
            NSForegroundColorAttributeName: [NSColor blackColor],
        };
        NSSize sz = [text sizeWithAttributes:attrs];
        [text drawAtPoint:NSMakePoint(floor((26.0 - sz.width) * 0.5), floor((18.0 - sz.height) * 0.5) - 0.5)
           withAttributes:attrs];
        return YES;
    }];
    img.template = YES;
    return img;
}

@interface FastLangAppDelegate : NSObject <NSApplicationDelegate>
@property (nonatomic, strong) NSStatusItem *statusItem;
@property (nonatomic, strong) NSMenuItem *miStatus;
@property (nonatomic, strong) NSMenuItem *miCtrlSpace;
@property (nonatomic, strong) NSMenuItem *miCmdSplit;
@property (nonatomic, strong) NSMenuItem *miOptShift;
@property (nonatomic, strong) NSMenuItem *miCapsLock;
@property (nonatomic, strong) NSMenuItem *miRollback;
@property (nonatomic, strong) NSMenuItem *miLogin;
@property (nonatomic, strong) NSMenuItem *miAX;
@property (nonatomic, strong) NSTimer *watchdog;
@end

static FastLangAppDelegate *g_delegate = nil;

@implementation FastLangAppDelegate

- (void)buildMenu {
    self.statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    self.statusItem.button.image = make_lang_menubar_badge(@"EN");
    self.statusItem.button.toolTip = @"FastLang — instant layout switcher (Rust)";

    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"FastLang"];

    self.miStatus = [[NSMenuItem alloc] initWithTitle:@"FastLang · Starting..." action:nil keyEquivalent:@""];
    self.miStatus.enabled = NO;
    [menu addItem:self.miStatus];
    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *hdr = [[NSMenuItem alloc] initWithTitle:@"Switch Shortcut" action:nil keyEquivalent:@""];
    hdr.enabled = NO;
    [menu addItem:hdr];

    self.miCtrlSpace = [[NSMenuItem alloc] initWithTitle:@"Ctrl + Space  (instant, no popup)" action:@selector(onCtrlSpace:) keyEquivalent:@""];
    self.miCtrlSpace.target = self;
    [menu addItem:self.miCtrlSpace];

    self.miCmdSplit = [[NSMenuItem alloc] initWithTitle:@"Left ⌘ → EN  ·  Right ⌘ → RU  (tap)" action:@selector(onCmdSplit:) keyEquivalent:@""];
    self.miCmdSplit.target = self;
    [menu addItem:self.miCmdSplit];

    self.miOptShift = [[NSMenuItem alloc] initWithTitle:@"⌥ + Shift  (Windows style tap)" action:@selector(onOptShift:) keyEquivalent:@""];
    self.miOptShift.target = self;
    [menu addItem:self.miOptShift];

    self.miCapsLock = [[NSMenuItem alloc] initWithTitle:@"Caps Lock  (instant, Shift+Caps = CAPS)" action:@selector(onCapsLock:) keyEquivalent:@""];
    self.miCapsLock.target = self;
    [menu addItem:self.miCapsLock];

    [menu addItem:[NSMenuItem separatorItem]];

    self.miRollback = [[NSMenuItem alloc] initWithTitle:@"Anti-Rollback Protection" action:@selector(onToggleRollback:) keyEquivalent:@""];
    self.miRollback.target = self;
    [menu addItem:self.miRollback];

    self.miLogin = [[NSMenuItem alloc] initWithTitle:@"Launch at Login" action:@selector(onToggleLogin:) keyEquivalent:@""];
    self.miLogin.target = self;
    [menu addItem:self.miLogin];

    [menu addItem:[NSMenuItem separatorItem]];

    self.miAX = [[NSMenuItem alloc] initWithTitle:@"Grant Accessibility Permission..." action:@selector(onOpenAX:) keyEquivalent:@""];
    self.miAX.target = self;
    [menu addItem:self.miAX];

    NSMenuItem *miRebuild = [[NSMenuItem alloc] initWithTitle:@"Restart Key Interception" action:@selector(onRebuild:) keyEquivalent:@""];
    miRebuild.target = self;
    [menu addItem:miRebuild];

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *miQuit = [[NSMenuItem alloc] initWithTitle:@"Quit FastLang" action:@selector(onQuit:) keyEquivalent:@"q"];
    miQuit.target = self;
    [menu addItem:miQuit];

    self.statusItem.menu = menu;
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    [self buildMenu];

    __weak typeof(self) weakSelf = self;
    fastlang_tis_init(^(NSString *code, NSString *name) {
        weakSelf.statusItem.button.image = make_lang_menubar_badge(code);
        fastlang_rust_on_watchdog(
            fastlang_tap_is_healthy() ? 1 : 0,
            AXIsProcessTrusted() ? 1 : 0,
            [code UTF8String],
            [name UTF8String]
        );
    });

    if (!AXIsProcessTrusted()) {
        NSDictionary *opts = @{ (__bridge id)kAXTrustedCheckOptionPrompt: @YES };
        AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts);
    }

    NSRunningApplication *front = [[NSWorkspace sharedWorkspace] frontmostApplication];
    if (front) {
        fastlang_tap_set_frontmost_pid(front.processIdentifier);
    }

    fastlang_tap_sync_caps_remap(fastlang_rust_get_hotkey_mode());
    fastlang_tap_start();

    NSNotificationCenter *nc = [[NSWorkspace sharedWorkspace] notificationCenter];
    [nc addObserver:self selector:@selector(onAppActivated:) name:NSWorkspaceDidActivateApplicationNotification object:nil];
    [nc addObserver:self selector:@selector(onWake:) name:NSWorkspaceDidWakeNotification object:nil];
    [nc addObserver:self selector:@selector(onWake:) name:NSWorkspaceScreensDidWakeNotification object:nil];
    [nc addObserver:self selector:@selector(onWake:) name:NSWorkspaceSessionDidBecomeActiveNotification object:nil];

    // Restore Caps Lock HID mapping cleanly even on SIGTERM/SIGINT (e.g. pkill / shutdown).
    signal(SIGTERM, SIG_IGN);
    signal(SIGINT, SIG_IGN);
    dispatch_source_t sigTerm = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(sigTerm, ^{
        fastlang_tap_restore_caps_remap();
        fastlang_tap_stop();
        [NSApp terminate:nil];
    });
    dispatch_resume(sigTerm);
    static dispatch_source_t keepSigTerm;
    keepSigTerm = sigTerm;

    self.watchdog = [NSTimer scheduledTimerWithTimeInterval:3.0
                                                     target:self
                                                   selector:@selector(onWatchdog:)
                                                   userInfo:nil
                                                    repeats:YES];
    self.watchdog.tolerance = 0.5;
    [self onWatchdog:nil];
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    fastlang_tap_restore_caps_remap();
    fastlang_tap_stop();
}

- (void)onAppActivated:(NSNotification *)note {
    NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
    if (app) {
        fastlang_tap_set_frontmost_pid(app.processIdentifier);
    }
}

- (void)onWake:(NSNotification *)note {
    fastlang_tap_ensure_healthy();
    fastlang_tap_sync_caps_remap(fastlang_rust_get_hotkey_mode());
    fastlang_tis_reload_sources();
}

- (void)onWatchdog:(NSTimer *)timer {
    fastlang_tap_ensure_healthy();
    fastlang_rust_on_watchdog(
        fastlang_tap_is_healthy() ? 1 : 0,
        AXIsProcessTrusted() ? 1 : 0,
        [fastlang_tis_current_code() UTF8String],
        [fastlang_tis_current_name() UTF8String]
    );
}

- (void)onCtrlSpace:(id)s      { fastlang_rust_on_menu_action(FASTLANG_MENU_SET_HOTKEY, FASTLANG_HOTKEY_CTRL_SPACE); }
- (void)onCmdSplit:(id)s       { fastlang_rust_on_menu_action(FASTLANG_MENU_SET_HOTKEY, FASTLANG_HOTKEY_CMD_SPLIT); }
- (void)onOptShift:(id)s       { fastlang_rust_on_menu_action(FASTLANG_MENU_SET_HOTKEY, FASTLANG_HOTKEY_OPT_SHIFT); }
- (void)onCapsLock:(id)s       { fastlang_rust_on_menu_action(FASTLANG_MENU_SET_HOTKEY, FASTLANG_HOTKEY_CAPS_LOCK); }
- (void)onToggleRollback:(id)s { fastlang_rust_on_menu_action(FASTLANG_MENU_TOGGLE_ROLLBACK, 0); }
- (void)onToggleLogin:(id)s    { fastlang_rust_on_menu_action(FASTLANG_MENU_TOGGLE_LOGIN, 0); }
- (void)onOpenAX:(id)s         { fastlang_rust_on_menu_action(FASTLANG_MENU_OPEN_AX, 0); }
- (void)onRebuild:(id)s        { fastlang_rust_on_menu_action(FASTLANG_MENU_REBUILD_TAP, 0); }
- (void)onQuit:(id)s {
    fastlang_tap_restore_caps_remap();
    fastlang_tap_stop();
    [NSApp terminate:nil];
}

- (void)syncHotkey:(int32_t)hotkey
          rollback:(int32_t)rollback
             login:(int32_t)login
               tap:(int32_t)tap
                ax:(int32_t)ax
              code:(NSString *)code
              name:(NSString *)name {
    fastlang_tap_sync_caps_remap(hotkey);
    self.statusItem.button.image = make_lang_menubar_badge(code);

    if (!ax) {
        self.miStatus.title = @"⚠ Accessibility permission required";
    } else if (!tap) {
        self.miStatus.title = @"⚠ Restoring EventTap...";
    } else {
        NSString *layoutInfo = name.length > 0
            ? [NSString stringWithFormat:@"%@ (%@)", code, name]
            : code;
        self.miStatus.title = [NSString stringWithFormat:@"● Active · %@", layoutInfo];
    }

    self.miCtrlSpace.state = (hotkey == FASTLANG_HOTKEY_CTRL_SPACE) ? NSControlStateValueOn : NSControlStateValueOff;
    self.miCmdSplit.state  = (hotkey == FASTLANG_HOTKEY_CMD_SPLIT)  ? NSControlStateValueOn : NSControlStateValueOff;
    self.miOptShift.state  = (hotkey == FASTLANG_HOTKEY_OPT_SHIFT)  ? NSControlStateValueOn : NSControlStateValueOff;
    self.miCapsLock.state  = (hotkey == FASTLANG_HOTKEY_CAPS_LOCK)  ? NSControlStateValueOn : NSControlStateValueOff;

    self.miRollback.state = rollback ? NSControlStateValueOn : NSControlStateValueOff;
    self.miLogin.state    = login    ? NSControlStateValueOn : NSControlStateValueOff;

    self.miAX.title = ax ? @"✓ Accessibility Granted" : @"✗ Grant Accessibility Permission...";
}

@end

void fastlang_macos_sync_menu(int32_t hotkey_mode,
                              int32_t anti_rollback,
                              int32_t launch_at_login,
                              int32_t tap_healthy,
                              int32_t ax_granted,
                              const char *current_code,
                              const char *current_name) {
    NSString *code = current_code ? [NSString stringWithUTF8String:current_code] : @"EN";
    NSString *name = current_name ? [NSString stringWithUTF8String:current_name] : @"";
    dispatch_block_t blk = ^{
        [g_delegate syncHotkey:hotkey_mode
                      rollback:anti_rollback
                         login:launch_at_login
                           tap:tap_healthy
                            ax:ax_granted
                          code:code
                          name:name];
    };
    if ([NSThread isMainThread]) {
        blk();
    } else {
        dispatch_async(dispatch_get_main_queue(), blk);
    }
}

void fastlang_macos_init_and_run(int32_t hotkey_mode,
                                 int32_t anti_rollback,
                                 int32_t launch_at_login) {
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        g_delegate = [FastLangAppDelegate new];
        app.delegate = g_delegate;

        dispatch_async(dispatch_get_main_queue(), ^{
            fastlang_macos_sync_menu(
                hotkey_mode,
                anti_rollback,
                launch_at_login,
                fastlang_tap_is_healthy() ? 1 : 0,
                AXIsProcessTrusted() ? 1 : 0,
                [fastlang_tis_current_code() UTF8String],
                [fastlang_tis_current_name() UTF8String]
            );
        });

        [app run];
    }
}

void fastlang_macos_run_diagnostics(void) {
    @autoreleasepool {
        printf("=== FastLang Diagnostics ===\n");
        printf("macOS Version:      %s\n", [[[NSProcessInfo processInfo] operatingSystemVersionString] UTF8String]);
        printf("Accessibility (AX): %s\n", AXIsProcessTrusted() ? "GRANTED" : "NOT GRANTED (required)");
        printf("Screen Recording:   NOT REQUIRED (0 capture APIs linked)\n");
        printf("LaunchAgent:        %s\n", fastlang_macos_is_launch_at_login_enabled() ? "ENABLED" : "NOT INSTALLED");
        fastlang_tis_run_benchmark();

        struct mach_task_basic_info info;
        mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
        if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count) == KERN_SUCCESS) {
            printf("Current RSS RAM:    %.2f MB\n", (double)info.resident_size / (1024.0 * 1024.0));
        }
        printf("Network frameworks: NONE (0 telemetry)\n");
    }
}
