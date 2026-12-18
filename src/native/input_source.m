#import "bridge.h"
#import <Carbon/Carbon.h>

// Zero-Lag Cached Carbon HIToolbox Input Source Engine + Anti-Rollback Protection:
// - Caches TISInputSourceRef handles in memory (avoids ~135ms TISCreateInputSourceList overhead!)
// - Direct TISSelectInputSource() -> ~1ms switch with ZERO middle-of-screen macOS HUD animation!
// - Solves the notorious macOS Sonoma/Sequoia/Tahoe bug where non-Latin layouts (Russian, etc.)
//   silently snap back to English on the first keystroke in Electron/Chrome/Telegram.

@interface FastLangSource : NSObject
@property (nonatomic, assign) TISInputSourceRef ref;
@property (nonatomic, copy)   NSString *sourceId;
@property (nonatomic, copy)   NSString *localizedName;
@property (nonatomic, copy)   NSString *shortCode; // e.g. "EN", "RU"
@property (nonatomic, assign) BOOL isAsciiCapable;
@end

@implementation FastLangSource
- (void)setRef:(TISInputSourceRef)newRef {
    if (_ref != newRef) {
        if (_ref) CFRelease(_ref);
        _ref = newRef ? (TISInputSourceRef)CFRetain(newRef) : NULL;
    }
}
- (void)dealloc {
    if (_ref) {
        CFRelease(_ref);
        _ref = NULL;
    }
}
@end

static NSMutableArray<FastLangSource *> *g_sources = nil;
static NSString *g_current_id = @"";
static NSString *g_current_code = @"EN";
static NSString *g_current_name = @"";
static void (^g_on_changed)(NSString *code, NSString *name) = nil;

// Anti-rollback state (all accessed strictly on main thread)
static NSString       *g_desired_id = nil;
static CFAbsoluteTime  g_desired_set_at = 0.0;
static uint64_t        g_switch_gen = 0;
static int             g_rollback_retries = 0;

static NSString *tis_string_prop(TISInputSourceRef src, CFStringRef key) {
    if (!src) return @"";
    CFTypeRef val = TISGetInputSourceProperty(src, key);
    if (val && CFGetTypeID(val) == CFStringGetTypeID()) {
        return (__bridge NSString *)val;
    }
    return @"";
}

static BOOL tis_bool_prop(TISInputSourceRef src, CFStringRef key) {
    if (!src) return NO;
    CFTypeRef val = TISGetInputSourceProperty(src, key);
    if (val && CFGetTypeID(val) == CFBooleanGetTypeID()) {
        return CFBooleanGetValue((CFBooleanRef)val);
    }
    return NO;
}

static NSString *tis_short_code(TISInputSourceRef src, NSString *localizedName) {
    CFTypeRef langsRef = TISGetInputSourceProperty(src, kTISPropertyInputSourceLanguages);
    if (langsRef && CFGetTypeID(langsRef) == CFArrayGetTypeID()) {
        NSArray *langs = (__bridge NSArray *)langsRef;
        if (langs.count > 0 && [langs[0] isKindOfClass:[NSString class]]) {
            NSString *lang = (NSString *)langs[0];
            if (lang.length >= 2) {
                return [[lang substringToIndex:2] uppercaseString];
            }
        }
    }
    if (localizedName.length >= 2) {
        return [[localizedName substringToIndex:2] uppercaseString];
    }
    return @"??";
}

static FastLangSource *find_source_by_id(NSString *sourceId) {
    if (!sourceId.length) return nil;
    for (FastLangSource *s in g_sources) {
        if ([s.sourceId isEqualToString:sourceId]) {
            return s;
        }
    }
    return nil;
}

static NSString *read_live_current_source_id(void) {
    TISInputSourceRef cur = TISCopyCurrentKeyboardInputSource();
    if (!cur) return @"";
    NSString *sid = [tis_string_prop(cur, kTISPropertyInputSourceID) copy];
    CFRelease(cur);
    return sid ?: @"";
}

static void sync_current_from_system(void) {
    NSString *liveId = read_live_current_source_id();
    g_current_id = liveId;
    FastLangSource *matched = find_source_by_id(liveId);
    if (matched) {
        g_current_code = matched.shortCode;
        g_current_name = matched.localizedName;
    } else {
        TISInputSourceRef cur = TISCopyCurrentKeyboardInputSource();
        if (cur) {
            NSString *name = tis_string_prop(cur, kTISPropertyLocalizedName);
            g_current_code = tis_short_code(cur, name);
            g_current_name = name;
            CFRelease(cur);
        }
    }
    if (g_on_changed) {
        g_on_changed(g_current_code, g_current_name);
    }
}

void fastlang_tis_reload_sources(void) {
    NSDictionary *filter = @{
        (__bridge id)kTISPropertyInputSourceCategory: (__bridge id)kTISCategoryKeyboardInputSource,
        (__bridge id)kTISPropertyInputSourceIsSelectCapable: @YES,
        (__bridge id)kTISPropertyInputSourceIsEnabled: @YES,
    };
    CFArrayRef listRef = TISCreateInputSourceList((__bridge CFDictionaryRef)filter, false);
    NSArray *raw = listRef ? CFBridgingRelease(listRef) : @[];

    NSMutableArray<FastLangSource *> *asciiList = [NSMutableArray array];
    NSMutableArray<FastLangSource *> *otherList = [NSMutableArray array];

    for (id item in raw) {
        TISInputSourceRef src = (__bridge TISInputSourceRef)item;
        NSString *type = tis_string_prop(src, kTISPropertyInputSourceType);
        if (![type isEqualToString:(__bridge NSString *)kTISTypeKeyboardLayout] &&
            ![type isEqualToString:(__bridge NSString *)kTISTypeKeyboardInputMode]) {
            continue;
        }
        FastLangSource *entry = [FastLangSource new];
        entry.ref = src;
        entry.sourceId = tis_string_prop(src, kTISPropertyInputSourceID);
        entry.localizedName = tis_string_prop(src, kTISPropertyLocalizedName);
        entry.shortCode = tis_short_code(src, entry.localizedName);
        entry.isAsciiCapable = tis_bool_prop(src, kTISPropertyInputSourceIsASCIICapable);

        // Deterministic ordering: ASCII/Latin layout first (index 0 = EN, index 1 = RU/other)
        // so Left Cmd -> EN and Right Cmd -> RU are ALWAYS consistent!
        if (entry.isAsciiCapable) {
            [asciiList addObject:entry];
        } else {
            [otherList addObject:entry];
        }
    }

    g_sources = [NSMutableArray arrayWithCapacity:asciiList.count + otherList.count];
    [g_sources addObjectsFromArray:asciiList];
    [g_sources addObjectsFromArray:otherList];
    sync_current_from_system();
}

static void apply_target_source(FastLangSource *target, BOOL anti_rollback);

static void force_reapply_with_tsm_flush(FastLangSource *target, BOOL use_flush) {
    if (!target || !target.ref) return;
    if (use_flush && g_sources.count >= 2) {
        // Famous macOS TSM stuck-context fix: briefly touch another layout then immediately select target.
        for (FastLangSource *other in g_sources) {
            if (![other.sourceId isEqualToString:target.sourceId] && other.ref) {
                TISSelectInputSource(other.ref);
                break;
            }
        }
    }
    TISSelectInputSource(target.ref);
}

static void schedule_rollback_verify(FastLangSource *target, uint64_t gen, double delaySec, BOOL useFlush) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delaySec * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (gen != g_switch_gen) return; // User switched again — abort stale check.
        if (fastlang_rust_get_anti_rollback() == 0) return;

        NSString *actual = read_live_current_source_id();
        if (![actual isEqualToString:target.sourceId]) {
            force_reapply_with_tsm_flush(target, useFlush);
        }
    });
}

static void apply_target_source(FastLangSource *target, BOOL anti_rollback) {
    if (!target || !target.ref) return;

    g_switch_gen++;
    uint64_t gen = g_switch_gen;
    g_desired_id = [target.sourceId copy];
    g_desired_set_at = CFAbsoluteTimeGetCurrent();
    g_rollback_retries = 0;

    // Direct Carbon HIToolbox call (~1ms, ZERO center-screen HUD animation!)
    TISSelectInputSource(target.ref);

    // Update menu bar instantaneously without waiting for distributed notification lag.
    g_current_id = target.sourceId;
    g_current_code = target.shortCode;
    g_current_name = target.localizedName;
    if (g_on_changed) {
        g_on_changed(g_current_code, g_current_name);
    }

    if (anti_rollback) {
        // Catch Electron/Chrome/Tahoe silent revert back to ABC after 20ms & 85ms.
        schedule_rollback_verify(target, gen, 0.020, NO);
        schedule_rollback_verify(target, gen, 0.085, YES);
    }
}

void fastlang_tis_switch_next(BOOL anti_rollback) {
    if (g_sources.count < 2) {
        fastlang_tis_reload_sources();
        if (g_sources.count < 2) return;
    }

    // Use live current source so manual changes in macOS menu bar stay 100% in sync.
    NSString *liveId = read_live_current_source_id();
    NSInteger curIdx = -1;
    for (NSUInteger i = 0; i < g_sources.count; i++) {
        if ([g_sources[i].sourceId isEqualToString:liveId]) {
            curIdx = (NSInteger)i;
            break;
        }
    }
    NSUInteger nextIdx = (curIdx < 0) ? 0 : ((NSUInteger)(curIdx + 1) % g_sources.count);
    apply_target_source(g_sources[nextIdx], anti_rollback);
}

void fastlang_tis_switch_to_index(NSInteger index, BOOL anti_rollback) {
    if (g_sources.count == 0) {
        fastlang_tis_reload_sources();
    }
    if (index < 0 || (NSUInteger)index >= g_sources.count) return;

    FastLangSource *target = g_sources[(NSUInteger)index];
    // Already on target layout? Verify live state once, no redundant flicker.
    NSString *liveId = read_live_current_source_id();
    if ([liveId isEqualToString:target.sourceId]) {
        g_current_id = target.sourceId;
        g_current_code = target.shortCode;
        g_current_name = target.localizedName;
        if (g_on_changed) g_on_changed(g_current_code, g_current_name);
        return;
    }
    apply_target_source(target, anti_rollback);
}

static void on_tis_selected_changed(CFNotificationCenterRef center,
                                    void *observer,
                                    CFNotificationName name,
                                    const void *object,
                                    CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *liveId = read_live_current_source_id();
        CFAbsoluteTime elapsed = CFAbsoluteTimeGetCurrent() - g_desired_set_at;

        // Anti-rollback guard: if macOS spontaneously reverted within 250ms of our switch, snap back!
        if (fastlang_rust_get_anti_rollback() != 0 &&
            g_desired_id.length > 0 &&
            elapsed >= 0.0 && elapsed < 0.250 &&
            ![liveId isEqualToString:g_desired_id] &&
            g_rollback_retries < 2) {
            FastLangSource *target = find_source_by_id(g_desired_id);
            if (target) {
                g_rollback_retries++;
                force_reapply_with_tsm_flush(target, g_rollback_retries >= 2);
                return;
            }
        }

        sync_current_from_system();
    });
}

static void on_tis_enabled_changed(CFNotificationCenterRef center,
                                   void *observer,
                                   CFNotificationName name,
                                   const void *object,
                                   CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        fastlang_tis_reload_sources();
    });
}

void fastlang_tis_init(void (^on_changed)(NSString *code, NSString *name)) {
    g_on_changed = [on_changed copy];
    fastlang_tis_reload_sources();

    CFNotificationCenterRef dist = CFNotificationCenterGetDistributedCenter();
    CFNotificationCenterAddObserver(
        dist,
        NULL,
        on_tis_selected_changed,
        kTISNotifySelectedKeyboardInputSourceChanged,
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately
    );
    CFNotificationCenterAddObserver(
        dist,
        NULL,
        on_tis_enabled_changed,
        kTISNotifyEnabledKeyboardInputSourcesChanged,
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately
    );
}

NSString *fastlang_tis_current_code(void) { return g_current_code ?: @"EN"; }
NSString *fastlang_tis_current_name(void) { return g_current_name ?: @""; }
NSUInteger fastlang_tis_source_count(void) { return g_sources.count; }

void fastlang_tis_run_benchmark(void) {
    fastlang_tis_reload_sources();
    printf("Enabled layouts (%lu):\n", (unsigned long)g_sources.count);
    for (NSUInteger i = 0; i < g_sources.count; i++) {
        FastLangSource *s = g_sources[i];
        printf("  [%lu] %s  %-16s (%s)%s\n",
               (unsigned long)i,
               [s.shortCode UTF8String],
               [s.localizedName UTF8String],
               [s.sourceId UTF8String],
               [s.sourceId isEqualToString:g_current_id] ? "  <-- active" : "");
    }
    if (g_sources.count >= 2) {
        FastLangSource *orig = find_source_by_id(g_current_id) ?: g_sources[0];
        FastLangSource *other = ([orig.sourceId isEqualToString:g_sources[0].sourceId]) ? g_sources[1] : g_sources[0];

        CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
        TISSelectInputSource(other.ref);
        CFAbsoluteTime t1 = CFAbsoluteTimeGetCurrent();
        TISSelectInputSource(orig.ref);
        CFAbsoluteTime t2 = CFAbsoluteTimeGetCurrent();

        printf("Cached TIS switch:  %.2f ms -> %.2f ms (restored to %s)\n",
               (t1 - t0) * 1000.0, (t2 - t1) * 1000.0, [orig.shortCode UTF8String]);
    }
}

void fastlang_macos_switch_next(int32_t anti_rollback) {
    fastlang_tis_switch_next(anti_rollback != 0);
}

void fastlang_macos_switch_index(int32_t index, int32_t anti_rollback) {
    fastlang_tis_switch_to_index(index, anti_rollback != 0);
}
