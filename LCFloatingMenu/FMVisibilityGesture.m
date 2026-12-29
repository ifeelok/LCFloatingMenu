#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <LocalAuthentication/LocalAuthentication.h>
#import <os/lock.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <math.h>
#import <unistd.h>

#define LCQS_VERSION @"1.2.0"
#ifndef FM_BUILD_STAMP
#define FM_BUILD_STAMP @"unknown"
#endif

// LCOrbit's structured runtime log (LCOrbit/Core/LCOrbitLog.h). Declared locally
// so this file stays self-contained in the single-translation-unit build.
@interface LCOrbitLog : NSObject
+ (void)appendEvent:(NSString *)event details:(nullable id)details kind:(NSString *)kind;
+ (nullable NSString *)pathForKind:(NSString *)kind;
@end

static NSString *const kLCSwitcherEnabledKey = @"LCGuestFloatingSwitcherEnabled";
static NSString *const kLCSwitcherStartVisibleKey = @"LCGuestFloatingSwitcherStartVisible";
static NSString *const kLCSwitcherTriggerModeKey = @"LCGuestFloatingSwitcherTriggerV2";
static NSString *const kLCSwitcherAutoDimKey = @"LCGuestFloatingSwitcherAutoDim";
static NSString *const kLCSwitcherBallSizeKey = @"LCGuestFloatingSwitcherBallSize";
static NSString *const kLCSwitcherFirstHintKey = @"LCGuestFloatingSwitcherFirstHintShownV1";
static NSString *const kLCSwitcherLaunchHintAlwaysKey = @"LCGuestFloatingSwitcherLaunchHintAlways";
static NSString *const kLCSwitcherDiagKey = @"LCGuestFloatingSwitcherDiag";
static NSString *const kLCSwitcherNormXKey = @"LCGuestFloatingSwitcherNormX";
static NSString *const kLCSwitcherNormYKey = @"LCGuestFloatingSwitcherNormY";
static NSString *const kLCSwitcherCatalogKey = @"LCSwitcherAppsCatalog";
static NSString *const kLCSwitcherMultitaskReqKey = @"LCSwitcherMultitaskRequest";
static NSString *const kLCSwitcherPendingLaunchKey = @"LCPendingSwitcherLaunch";
static NSString *const kLCSwitcherDarwinRequest = @"com.kdt.livecontainer.switcher.request";

typedef NS_ENUM(NSInteger, LCGuestSwitcherTriggerMode) {
    LCGuestSwitcherTriggerModeTwoFingerDoubleTap = 0,
    LCGuestSwitcherTriggerModeEdgeSwipe = 1,
    LCGuestSwitcherTriggerModeBoth = 2,
    LCGuestSwitcherTriggerModeTwoFingerHold = 3,
    LCGuestSwitcherTriggerModeThreeFingerTap = 4,
    LCGuestSwitcherTriggerModeEdgeHold = 5,
};

// Gesture-only bridge: forwards verified LCQuickSwitcher gestures to
// LCFloatingMenu's visibility toggle without creating any overlay UI of its own.
static void (^gHostGestureHandler)(BOOL fromRightEdge, CGFloat suggestedY) = nil;
void FMTriggerVisibilityToggle(void);

static BOOL gSwitcherInstalled = NO;
static BOOL gCachedEnabled = YES;
static BOOL gHandlingAppSendEvent = NO;
static LCGuestSwitcherTriggerMode gCachedTriggerMode = LCGuestSwitcherTriggerModeTwoFingerDoubleTap;
static const void *kLCSwitcherTapGRKey = &kLCSwitcherTapGRKey;
static const void *kLCSwitcherEdgeGRKey = &kLCSwitcherEdgeGRKey;
static const void *kLCSwitcherEdgeHoldGRKey = &kLCSwitcherEdgeHoldGRKey;
static const void *kLCWindowHookStateKey = &kLCWindowHookStateKey; // @1 hooked app window, @(-1) ignored system/switcher window
static UIImage *gCachedHostIcon = nil;
static NSCache<NSString *, UIImage *> *gAppIconCache = nil;
static dispatch_queue_t gPrewarmQueue = nil;
static os_unfair_lock gClassCacheLock = OS_UNFAIR_LOCK_INIT;
static CFMutableDictionaryRef gSafeMultiTouchClassCache = NULL;

@interface NSObject (LCSwitcherSharedUtilsSelectors)
+ (NSURL *)appGroupPath;
+ (NSString *)certificatePassword;
+ (BOOL)launchToGuestAppWithClassicMode:(NSUInteger)classicMode;
+ (NSString *)getContainerUsingLCSchemeWithFolderName:(NSString *)folderName;
@end

static inline id LCQSDefaultsObj(SEL sel) {
    Class cls = NSUserDefaults.class;
    return [cls respondsToSelector:sel] ? ((id (*)(id, SEL))objc_msgSend)(cls, sel) : nil;
}

static inline BOOL LCQSDefaultsBool(SEL sel) {
    Class cls = NSUserDefaults.class;
    return [cls respondsToSelector:sel] ? ((BOOL (*)(id, SEL))objc_msgSend)(cls, sel) : NO;
}

static inline NSUserDefaults *LCQSSharedDefaults(void) {
    return (NSUserDefaults *)LCQSDefaultsObj(@selector(lcSharedDefaults));
}

static inline NSUserDefaults *LCQSUserDefaults(void) {
    return (NSUserDefaults *)LCQSDefaultsObj(@selector(lcUserDefaults));
}

static inline NSBundle *LCQSMainBundle(void) {
    return (NSBundle *)LCQSDefaultsObj(@selector(lcMainBundle));
}

static inline NSString *LCQSGuestAppId(void) {
    return (NSString *)LCQSDefaultsObj(@selector(lcGuestAppId));
}

static inline NSString *LCQSAppUrlScheme(void) {
    return (NSString *)LCQSDefaultsObj(@selector(lcAppUrlScheme));
}

static inline NSString *LCQSAppGroupPath(void) {
    return (NSString *)LCQSDefaultsObj(@selector(lcAppGroupPath));
}

static inline BOOL LCQSIsLiveProcess(void) {
    return LCQSDefaultsBool(@selector(isLiveProcess));
}

static inline BOOL LCQSIsSideStore(void) {
    return LCQSDefaultsBool(@selector(isSideStore));
}

static inline BOOL LCQSIsStikDebug(void) {
    return LCQSDefaultsBool(@selector(isStikDebug));
}

static inline BOOL LCQSSideStoreExist(void) {
    return LCQSDefaultsBool(@selector(sideStoreExist));
}

static inline BOOL LCQSStikDebugExist(void) {
    return LCQSDefaultsBool(@selector(stikDebugExist));
}

static NSString *LCQSLoc(NSString *key) {
    if (!key) return @"";
    SEL locSel = @selector(localized);
    if ([key respondsToSelector:locSel]) {
        NSString *res = ((NSString *(*)(id, SEL))objc_msgSend)(key, locSel);
        if ([res isKindOfClass:NSString.class] && res.length > 0 && ![res isEqualToString:key]) {
            return res;
        }
    }
    NSString *lang = NSLocale.preferredLanguages.firstObject.lowercaseString ?: @"en";
    BOOL isZhHant = [lang hasPrefix:@"zh-hant"] || [lang hasPrefix:@"zh-tw"] || [lang hasPrefix:@"zh-hk"] || [lang hasPrefix:@"zh-mo"];
    BOOL isZhHans = !isZhHant && ([lang hasPrefix:@"zh"] || [lang hasPrefix:@"zh-hans"]);
    NSDictionary<NSString *, NSString *> *zhHans = @{
        @"lc.utils.requireAuthentication": @"需要验证。",
        @"lc.switcher.title": @"快速切换",
        @"lc.switcher.settingsTitle": @"悬浮球设置",
        @"lc.switcher.hideBall": @"隐藏悬浮球",
        @"lc.switcher.returnHome": @"返回 LiveContainer 主界面",
        @"lc.switcher.shownHint": @"悬浮球已显示 · 双指双击可隐藏",
        @"lc.switcher.shownHintEdge": @"悬浮球已显示 · 右侧边缘左滑可隐藏",
        @"lc.switcher.shownHintHold": @"悬浮球已显示 · 双指长按 0.35 秒可隐藏",
        @"lc.switcher.shownHintThree": @"悬浮球已显示 · 三指轻点一下可隐藏",
        @"lc.switcher.readyPrefix": @"快速切换已就绪",
        @"lc.switcher.currentApp %@": @"当前应用: %@",
        @"lc.switcher.otherApps": @"其他应用",
        @"lc.switcher.noOtherApps": @"暂无其他已安装应用",
        @"lc.switcher.builtInTools": @"内置工具",
        @"lc.switcher.trigger.doubleTap": @"双指双击屏幕",
        @"lc.switcher.trigger.edgeSwipe": @"右侧边缘向左轻滑",
        @"lc.switcher.trigger.both": @"双指双击 + 右侧边缘左滑",
        @"lc.switcher.trigger.hold": @"双指长按 0.35 秒（推荐）",
        @"lc.switcher.trigger.threeTap": @"三指轻点一下",
    };
    NSDictionary<NSString *, NSString *> *zhHant = @{
        @"lc.utils.requireAuthentication": @"需要驗證。",
        @"lc.switcher.title": @"快速切換",
        @"lc.switcher.settingsTitle": @"懸浮球設定",
        @"lc.switcher.hideBall": @"隱藏懸浮球",
        @"lc.switcher.returnHome": @"返回 LiveContainer 主畫面",
        @"lc.switcher.shownHint": @"懸浮球已顯示 · 雙指雙擊可隱藏",
        @"lc.switcher.shownHintEdge": @"懸浮球已顯示 · 右側邊緣左滑可隱藏",
        @"lc.switcher.shownHintHold": @"懸浮球已顯示 · 雙指長按 0.35 秒可隱藏",
        @"lc.switcher.shownHintThree": @"懸浮球已顯示 · 三指輕點一下可隱藏",
        @"lc.switcher.readyPrefix": @"快速切換已就緒",
        @"lc.switcher.currentApp %@": @"目前 App: %@",
        @"lc.switcher.otherApps": @"其他 App",
        @"lc.switcher.noOtherApps": @"暫無其他已安裝 App",
        @"lc.switcher.builtInTools": @"內建工具",
        @"lc.switcher.trigger.doubleTap": @"雙指雙擊螢幕",
        @"lc.switcher.trigger.edgeSwipe": @"右側邊緣向左輕滑",
        @"lc.switcher.trigger.both": @"雙指雙擊 + 右側邊緣左滑",
        @"lc.switcher.trigger.hold": @"雙指長按 0.35 秒（推薦）",
        @"lc.switcher.trigger.threeTap": @"三指輕點一下",
    };
    NSDictionary<NSString *, NSString *> *en = @{
        @"lc.utils.requireAuthentication": @"Authentication Required.",
        @"lc.switcher.title": @"Quick Switcher",
        @"lc.switcher.settingsTitle": @"Switcher Settings",
        @"lc.switcher.hideBall": @"Hide Floating Ball",
        @"lc.switcher.returnHome": @"Return to LiveContainer",
        @"lc.switcher.shownHint": @"Floating ball shown · 2-finger double tap to hide",
        @"lc.switcher.shownHintEdge": @"Floating ball shown · Swipe inward from right edge to hide",
        @"lc.switcher.shownHintHold": @"Floating ball shown · 2-finger hold 0.35s to hide",
        @"lc.switcher.shownHintThree": @"Floating ball shown · 3-finger tap to hide",
        @"lc.switcher.readyPrefix": @"Quick Switcher Ready",
        @"lc.switcher.currentApp %@": @"Current: %@",
        @"lc.switcher.otherApps": @"Other Apps",
        @"lc.switcher.noOtherApps": @"No other installed apps",
        @"lc.switcher.builtInTools": @"Built-in Tools",
        @"lc.switcher.trigger.doubleTap": @"Two-Finger Double Tap",
        @"lc.switcher.trigger.edgeSwipe": @"Right-Edge Swipe Left",
        @"lc.switcher.trigger.both": @"2-Finger Double Tap + Edge Swipe",
        @"lc.switcher.trigger.hold": @"Two-Finger Hold 0.35s (Easy)",
        @"lc.switcher.trigger.threeTap": @"Three-Finger Single Tap",
    };
    NSDictionary<NSString *, NSString *> *table = isZhHans ? zhHans : (isZhHant ? zhHant : en);
    return table[key] ?: en[key] ?: key;
}

#pragma mark - Model

@interface LCGuestSwitcherAppItem : NSObject
@property (nonatomic, copy) NSString *relativeBundlePath;
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *containerFolderName;
@property (nonatomic, copy, nullable) NSString *bundlePath;
@property (nonatomic, copy, nullable) NSString *executablePath;
@property (nonatomic, copy, nullable) NSString *iconPath;
@property (nonatomic, assign) BOOL isShared;
@property (nonatomic, assign) BOOL isLocked;
@property (nonatomic, assign) BOOL isJITNeeded;
@property (nonatomic, assign) BOOL is32bit;
@property (nonatomic, assign) BOOL dontSign;
@property (nonatomic, assign) BOOL isBuiltIn;
@property (nonatomic, assign) NSUInteger classicMode;
@property (nonatomic, assign) NSTimeInterval lastLaunched;
@end

@implementation LCGuestSwitcherAppItem
@end

#pragma mark - Helpers

static BOOL LCRefreshSwitcherEnabledFlag(void) {
    NSUserDefaults *shared = LCQSSharedDefaults();
    id raw = shared ? [shared objectForKey:kLCSwitcherEnabledKey] : nil;
    gCachedEnabled = gHostGestureHandler ? YES : (raw ? [raw boolValue] : YES);
    id modeRaw = shared ? [shared objectForKey:kLCSwitcherTriggerModeKey] : nil;
    NSInteger modeVal = modeRaw ? [modeRaw integerValue] : LCGuestSwitcherTriggerModeTwoFingerDoubleTap;
    if (modeVal < LCGuestSwitcherTriggerModeTwoFingerDoubleTap || modeVal > LCGuestSwitcherTriggerModeEdgeHold) {
        modeVal = LCGuestSwitcherTriggerModeTwoFingerDoubleTap;
    }
    gCachedTriggerMode = (LCGuestSwitcherTriggerMode)modeVal;
    return gCachedEnabled;
}

static BOOL LCTriggerAllowsEdgeSwipe(void) {
    return gCachedTriggerMode == LCGuestSwitcherTriggerModeEdgeSwipe || gCachedTriggerMode == LCGuestSwitcherTriggerModeBoth;
}

static BOOL LCTriggerAllowsTwoFingerDoubleTap(void) {
    return gCachedTriggerMode == LCGuestSwitcherTriggerModeTwoFingerDoubleTap || gCachedTriggerMode == LCGuestSwitcherTriggerModeBoth;
}

static BOOL LCTriggerAllowsTwoFingerHold(void) {
    return gCachedTriggerMode == LCGuestSwitcherTriggerModeTwoFingerHold;
}

static BOOL LCTriggerAllowsThreeFingerTap(void) {
    return gCachedTriggerMode == LCGuestSwitcherTriggerModeThreeFingerTap ||
           gCachedTriggerMode == LCGuestSwitcherTriggerModeBoth;
}

static BOOL LCTriggerAllowsEdgeHold(void) {
    return gCachedTriggerMode == LCGuestSwitcherTriggerModeEdgeHold ||
           gCachedTriggerMode == LCGuestSwitcherTriggerModeBoth;
}

static BOOL LCTriggerNeedsMultiTouch(void) {
    return gCachedTriggerMode != LCGuestSwitcherTriggerModeEdgeSwipe &&
           gCachedTriggerMode != LCGuestSwitcherTriggerModeEdgeHold;
}

// ============================ 诊断汇聚器 ============================
// 显隐链路上每一个会“吃掉”手势的分支都必须留下痕迹。之前是分几轮零散加的
// （每类只留 6 条、install 只记第一次），结果每一轮日志都缺一块，只能让用户
// 再装一次包重跑。这里统一成带通道序号的汇聚器：每类各自封顶且**声明截断**
// （静默的上限和“真的没发生”看起来一样），另加定时汇总，使一次复现就能覆盖全部分支。
typedef NS_ENUM(NSInteger, FMDiagChannel) {
    FMDiagAttach = 0,  // K 窗口挂钩 / 跳过原因
    FMDiagBurst,       // B 每次触摸爆发：指数、时长、最大 x、落在哪个窗口
    FMDiagHold,        // H 右缘长按（GR + 被动两条）arm / fire / abort
    FMDiagSwipe,       // S 右滑（GR + 被动两条）
    FMDiagTap,         // T 双指双击状态机
    FMDiagThree,       // 3 三指轻点状态机
    FMDiagRoute,       // R triggerToggleFromWindow 的每道闸门
    FMDiagInstall,     // I installIfPossible 每次尝试与守卫结果
    FMDiagConfig,      // C 启动时的完整配置快照
    FMDiagSummary,     // Z 定时汇总
    FMDiagChannelCount
};
static NSUInteger gDiagSent[FMDiagChannelCount];
static NSUInteger gDiagTotal[FMDiagChannelCount];
// 40 was too small for a real session: a capped channel looks exactly like a silent
// one. The log ceiling was raised to 1.5MB, so detail lines can be more generous.
static const NSUInteger FMDiagCap = 80;
static const char FMDiagTag[FMDiagChannelCount] = {'K','B','H','S','T','3','R','I','C','Z'};

static void FMDiag(FMDiagChannel ch, NSString *name, NSString *detail) {
    if (ch < 0 || ch >= FMDiagChannelCount) return;
    gDiagTotal[ch]++;
    if (gDiagSent[ch] >= FMDiagCap) {
        if (gDiagTotal[ch] == FMDiagCap + 1) {
            [LCOrbitLog appendEvent:name
                             details:[NSString stringWithFormat:@"%c cap-reached-after-%lu",
                                      FMDiagTag[ch], (unsigned long)FMDiagCap]
                                kind:@"runtime"];
        }
        return;
    }
    gDiagSent[ch]++;
    [LCOrbitLog appendEvent:name
                    details:[NSString stringWithFormat:@"%c%lu %@",
                             FMDiagTag[ch], (unsigned long)gDiagSent[ch], detail]
                       kind:@"runtime"];
}
static NSString *FMDiagCounts(void) {
    return [NSString stringWithFormat:@"K=%lu B=%lu H=%lu S=%lu T=%lu 3=%lu R=%lu I=%lu",
            (unsigned long)gDiagTotal[FMDiagAttach], (unsigned long)gDiagTotal[FMDiagBurst],
            (unsigned long)gDiagTotal[FMDiagHold], (unsigned long)gDiagTotal[FMDiagSwipe],
            (unsigned long)gDiagTotal[FMDiagTap], (unsigned long)gDiagTotal[FMDiagThree],
            (unsigned long)gDiagTotal[FMDiagRoute], (unsigned long)gDiagTotal[FMDiagInstall]];
}

// 跨文件入口：install / landing 的判定在 LCFloatingMenu.m，手势管线在本文件。
void FMGestureDiagInstall(NSString *detail) { FMDiag(FMDiagInstall, @"diag-install", detail); }
void FMGestureDiagRoute(NSString *detail)   { FMDiag(FMDiagRoute, @"diag-route", detail); }
void FMGestureDiagConfig(NSString *detail)  { FMDiag(FMDiagConfig, @"diag-config", detail); }
void FMGestureDiagLanding(NSString *detail) { FMDiag(FMDiagRoute, @"diag-landing", detail); }

// Counted inside the swizzle itself, before any enable/type/window filter, so
// "the log recorded fewer gestures than were performed" splits into "events never
// reached this process" versus "they arrived and our own logic dropped them".
static volatile unsigned long gAppEvents=0;
static volatile unsigned long gAppTouchEvents=0;
static volatile unsigned long gAppTouchPeak=0;
static volatile unsigned long gWinTouchEvents=0;
// Defined near the multi-touch swizzle; the burst handler needs it earlier.
static BOOL LCIsSafeMultiTouchContainerView(UIView *view);

static BOOL LCShouldAutoDimBall(void) {
    NSUserDefaults *shared = LCQSSharedDefaults();
    id raw = shared ? [shared objectForKey:kLCSwitcherAutoDimKey] : nil;
    return raw ? [raw boolValue] : YES;
}

static CGFloat LCCurrentBallDiameter(void) {
    NSUserDefaults *shared = LCQSSharedDefaults();
    id raw = shared ? [shared objectForKey:kLCSwitcherBallSizeKey] : nil;
    NSInteger idx = raw ? [raw integerValue] : 1;
    if (idx == 0) return 40.0;
    if (idx == 2) return 54.0;
    return 46.0;
}

static NSString *LCNameForTriggerMode(LCGuestSwitcherTriggerMode mode) {
    switch (mode) {
        case LCGuestSwitcherTriggerModeEdgeSwipe: return LCQSLoc(@"lc.switcher.trigger.edgeSwipe");
        case LCGuestSwitcherTriggerModeBoth: return LCQSLoc(@"lc.switcher.trigger.both");
        case LCGuestSwitcherTriggerModeTwoFingerHold: return LCQSLoc(@"lc.switcher.trigger.hold");
        case LCGuestSwitcherTriggerModeThreeFingerTap: return LCQSLoc(@"lc.switcher.trigger.threeTap");
        case LCGuestSwitcherTriggerModeTwoFingerDoubleTap:
        default: return LCQSLoc(@"lc.switcher.trigger.doubleTap");
    }
}

static NSString *LCShownHintKeyForTriggerMode(LCGuestSwitcherTriggerMode mode) {
    switch (mode) {
        case LCGuestSwitcherTriggerModeEdgeSwipe: return @"lc.switcher.shownHintEdge";
        case LCGuestSwitcherTriggerModeTwoFingerHold: return @"lc.switcher.shownHintHold";
        case LCGuestSwitcherTriggerModeThreeFingerTap: return @"lc.switcher.shownHintThree";
        default: return @"lc.switcher.shownHint";
    }
}

static BOOL LCShouldStartSwitcherVisible(void) {
    NSUserDefaults *shared = LCQSSharedDefaults();
    return shared ? [shared boolForKey:kLCSwitcherStartVisibleKey] : NO;
}

static BOOL LCIsKeyboardOrInternalSystemWindow(UIWindow *window) {
    if (!window) return YES;
    NSString *cls = NSStringFromClass(window.class);
    return [cls hasPrefix:@"UITextEffects"] ||
           [cls hasPrefix:@"UIRemoteKeyboard"] ||
           [cls containsString:@"Keyboard"];
}

static UIWindowScene *LCActiveWindowScene(void) {
    UIWindowScene *fallback = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        if (ws.activationState == UISceneActivationStateForegroundActive) {
            return ws;
        }
        if (!fallback && ws.activationState == UISceneActivationStateForegroundInactive) {
            fallback = ws;
        } else if (!fallback) {
            fallback = ws;
        }
    }
    return fallback;
}

static UIViewController *LCGuestTopHostViewController(UIWindow *excludeWindow) {
    UIWindowScene *ws = excludeWindow.windowScene ?: LCActiveWindowScene();
    if (!ws) return nil;
    UIWindow *candidate = nil;
    for (UIWindow *w in ws.windows) {
        if (w == excludeWindow || w.hidden || !w.rootViewController) continue;
        if (LCIsKeyboardOrInternalSystemWindow(w)) continue;
        if (w.isKeyWindow) {
            candidate = w;
            break;
        }
        if (!candidate || w.windowLevel < candidate.windowLevel) {
            candidate = w;
        }
    }
    UIViewController *vc = candidate.rootViewController;
    while (vc.presentedViewController && !vc.presentedViewController.isBeingDismissed) {
        vc = vc.presentedViewController;
    }
    return vc;
}

static NSString *LCHostDocumentsPath(void) {
    const char *lcHome = getenv("LC_HOME_PATH");
    if (lcHome && lcHome[0]) {
        return [@(lcHome) stringByAppendingPathComponent:@"Documents"];
    }
    const char *home = getenv("HOME");
    if (home && home[0]) {
        return [@(home) stringByAppendingPathComponent:@"Documents"];
    }
    return @"";
}

static NSString *LCAppGroupLiveContainerPath(void) {
    Class sharedCls = NSClassFromString(@"LCSharedUtils");
    NSURL *groupURL = [sharedCls respondsToSelector:@selector(appGroupPath)] ? [sharedCls appGroupPath] : nil;
    if (groupURL.path.length > 0) {
        return [groupURL.path stringByAppendingPathComponent:@"LiveContainer"];
    }
    if (LCQSAppGroupPath().length > 0) {
        return [LCQSAppGroupPath() stringByAppendingPathComponent:@"LiveContainer"];
    }
    return nil;
}

static UIImage *LCLoadBundlePlistIcon(NSString *bundlePath, NSDictionary *infoPlist) {
    if (bundlePath.length == 0 || ![infoPlist isKindOfClass:NSDictionary.class]) return nil;
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSDictionary *iconsDict = infoPlist[@"CFBundleIcons"];
    if ([iconsDict isKindOfClass:NSDictionary.class]) {
        NSDictionary *primary = iconsDict[@"CFBundlePrimaryIcon"];
        if ([primary isKindOfClass:NSDictionary.class]) {
            NSArray *files = primary[@"CFBundleIconFiles"];
            if ([files isKindOfClass:NSArray.class]) {
                [names addObjectsFromArray:files];
            }
            NSString *iconName = primary[@"CFBundleIconName"];
            if ([iconName isKindOfClass:NSString.class] && iconName.length > 0) {
                [names addObject:iconName];
            }
        }
    }
    NSArray *legacyFiles = infoPlist[@"CFBundleIconFiles"];
    if ([legacyFiles isKindOfClass:NSArray.class]) {
        [names addObjectsFromArray:legacyFiles];
    }
    NSString *singleFile = infoPlist[@"CFBundleIconFile"];
    if ([singleFile isKindOfClass:NSString.class] && singleFile.length > 0) {
        [names addObject:singleFile];
    }

    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *raw in [names reverseObjectEnumerator]) {
        if (![raw isKindOfClass:NSString.class] || raw.length == 0) continue;
        NSString *base = [raw stringByDeletingPathExtension];
        NSArray<NSString *> *candidates = @[
            [raw stringByAppendingString:@"@3x.png"],
            [raw stringByAppendingString:@"@2x.png"],
            [raw stringByAppendingString:@".png"],
            [base stringByAppendingString:@"@3x.png"],
            [base stringByAppendingString:@"@2x.png"],
            [base stringByAppendingString:@".png"],
            raw,
        ];
        for (NSString *cand in candidates) {
            NSString *full = [bundlePath stringByAppendingPathComponent:cand];
            if ([fm fileExistsAtPath:full]) {
                UIImage *img = [UIImage imageWithContentsOfFile:full];
                if (img) return img;
            }
        }
    }
    return nil;
}

static UIImage *LCFastCachedHostIcon(void) {
    if (gCachedHostIcon) return gCachedHostIcon;
    return nil;
}

static UIImage *LCLoadHostAppIcon(void) {
    if (gCachedHostIcon) return gCachedHostIcon;
    NSBundle *host = LCQSMainBundle() ?: NSBundle.mainBundle;
    if ([host.bundleURL.pathExtension isEqualToString:@"appex"]) {
        NSURL *appURL = host.bundleURL.URLByDeletingLastPathComponent.URLByDeletingLastPathComponent;
        host = [NSBundle bundleWithURL:appURL] ?: host;
    }
    NSString *groupLC = LCAppGroupLiveContainerPath();
    if (groupLC.length > 0) {
        NSString *cachedHostIcon = [groupLC stringByAppendingPathComponent:@"SwitcherIcons/lchost.png"];
        UIImage *cached = [UIImage imageWithContentsOfFile:cachedHostIcon];
        if (cached) { gCachedHostIcon = cached; return cached; }
    }
    NSArray<NSString *> *candidates = @[@"AppIcon60x60@3x.png", @"AppIcon60x60@2x.png", @"AppIcon76x76@2x~ipad.png", @"DefaultIcon.png"];
    for (NSString *name in candidates) {
        NSString *p = [host.bundlePath stringByAppendingPathComponent:name];
        UIImage *img = [UIImage imageWithContentsOfFile:p];
        if (img) { gCachedHostIcon = img; return img; }
    }
    UIImage *fallback = LCLoadBundlePlistIcon(host.bundlePath, host.infoDictionary);
    if (fallback) gCachedHostIcon = fallback;
    return fallback;
}

static UIImage *LCLoadIconForSwitcherItem(LCGuestSwitcherAppItem *item, BOOL darkModeIcon) {
    NSFileManager *fm = NSFileManager.defaultManager;
    if (item.iconPath.length > 0 && [fm fileExistsAtPath:item.iconPath]) {
        UIImage *img = [UIImage imageWithContentsOfFile:item.iconPath];
        if (img) return img;
    }
    if (item.bundlePath.length > 0) {
        NSString *pref = darkModeIcon ? @"LCAppIconDark.png" : @"LCAppIconLight.png";
        NSString *alt = darkModeIcon ? @"LCAppIconLight.png" : @"LCAppIconDark.png";
        for (NSString *file in @[pref, alt]) {
            NSString *full = [item.bundlePath stringByAppendingPathComponent:file];
            if ([fm fileExistsAtPath:full]) {
                UIImage *img = [UIImage imageWithContentsOfFile:full];
                if (img) return img;
            }
        }
        NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:[item.bundlePath stringByAppendingPathComponent:@"Info.plist"]];
        UIImage *raw = LCLoadBundlePlistIcon(item.bundlePath, plist);
        if (raw) return raw;
    }
    if (item.isBuiltIn) {
        NSBundle *host = LCQSMainBundle() ?: NSBundle.mainBundle;
        if ([host.bundleURL.pathExtension isEqualToString:@"appex"]) {
            NSURL *appURL = host.bundleURL.URLByDeletingLastPathComponent.URLByDeletingLastPathComponent;
            host = [NSBundle bundleWithURL:appURL] ?: host;
        }
        NSString *fwName = [item.relativeBundlePath isEqualToString:@"builtinSideStore"]
            ? @"Frameworks/SideStoreApp.framework"
            : @"Frameworks/StikDebugApp.framework";
        NSString *fwPath = [host.bundlePath stringByAppendingPathComponent:fwName];
        NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:[fwPath stringByAppendingPathComponent:@"Info.plist"]];
        UIImage *fwIcon = LCLoadBundlePlistIcon(fwPath, plist);
        if (fwIcon) return fwIcon;
    }
    return nil;
}

static NSArray<LCGuestSwitcherAppItem *> *LCLoadOtherSwitcherApps(NSString **currentDisplayNameOut) {
    NSUserDefaults *shared = LCQSSharedDefaults();
    BOOL darkModeIcon = [shared boolForKey:@"darkModeIcon"];
    BOOL isSideStore = LCQSIsSideStore();
    BOOL isStikDebug = LCQSIsStikDebug();
    NSString *currentBundleDir = (!isSideStore && !isStikDebug) ? NSBundle.mainBundle.bundlePath.lastPathComponent : nil;

    if (currentDisplayNameOut) {
        if (isSideStore) {
            *currentDisplayNameOut = @"SideStore";
        } else if (isStikDebug) {
            *currentDisplayNameOut = @"StikDebug";
        } else {
            NSDictionary *curInfo = NSBundle.mainBundle.infoDictionary;
            *currentDisplayNameOut = curInfo[@"CFBundleDisplayName"]
                ?: curInfo[@"CFBundleName"]
                ?: curInfo[@"CFBundleExecutable"]
                ?: LCQSGuestAppId()
                ?: @"App";
        }
    }

    NSString *docPath = LCHostDocumentsPath();
    NSString *groupLC = LCAppGroupLiveContainerPath();
    NSString *switcherIconsDir = groupLC.length > 0 ? [groupLC stringByAppendingPathComponent:@"SwitcherIcons"] : nil;
    NSFileManager *fm = NSFileManager.defaultManager;

    NSMutableArray<LCGuestSwitcherAppItem *> *userApps = [NSMutableArray array];
    NSMutableSet<NSString *> *seenKeys = [NSMutableSet set];

    void (^scanAppsFolder)(NSString *, BOOL) = ^(NSString *appsFolder, BOOL isShared) {
        if (appsFolder.length == 0) return;
        NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:appsFolder error:nil];
        for (NSString *entry in entries) {
            if (![entry hasSuffix:@".app"]) continue;
            if (currentBundleDir.length > 0 && [entry isEqualToString:currentBundleDir]) continue;

            NSString *appPath = [appsFolder stringByAppendingPathComponent:entry];
            NSDictionary *infoPlist = [NSDictionary dictionaryWithContentsOfFile:[appPath stringByAppendingPathComponent:@"Info.plist"]];
            if (![infoPlist isKindOfClass:NSDictionary.class]) continue;
            NSDictionary *lcInfo = [NSDictionary dictionaryWithContentsOfFile:[appPath stringByAppendingPathComponent:@"LCAppInfo.plist"]] ?: @{};
            if ([lcInfo[@"isHidden"] boolValue]) continue;
            if ([lcInfo[@"is32bitEmulator"] boolValue]) continue;

            NSString *dedupeKey = [NSString stringWithFormat:@"%@|%@", isShared ? @"1" : @"0", entry];
            if ([seenKeys containsObject:dedupeKey]) continue;
            [seenKeys addObject:dedupeKey];

            LCGuestSwitcherAppItem *item = [LCGuestSwitcherAppItem new];
            item.relativeBundlePath = entry;
            item.displayName = infoPlist[@"CFBundleDisplayName"]
                ?: infoPlist[@"CFBundleName"]
                ?: infoPlist[@"CFBundleExecutable"]
                ?: [entry stringByDeletingPathExtension];
            if ([lcInfo[@"doUseLCBundleId"] boolValue] && [lcInfo[@"LCOrignalBundleIdentifier"] isKindOfClass:NSString.class]) {
                item.bundleIdentifier = lcInfo[@"LCOrignalBundleIdentifier"];
            } else {
                item.bundleIdentifier = infoPlist[@"CFBundleIdentifier"] ?: @"";
            }
            item.containerFolderName = [lcInfo[@"LCDataUUID"] isKindOfClass:NSString.class] ? lcInfo[@"LCDataUUID"] : @"";
            item.bundlePath = appPath;
            NSString *execName = infoPlist[@"CFBundleExecutable"];
            if ([execName isKindOfClass:NSString.class] && execName.length > 0) {
                item.executablePath = [appPath stringByAppendingPathComponent:execName];
            }
            item.isShared = isShared;
            item.isLocked = [lcInfo[@"isLocked"] boolValue];
            item.isJITNeeded = [lcInfo[@"isJITNeeded"] boolValue];
            item.is32bit = [lcInfo[@"is32bit"] boolValue];
            item.dontSign = [lcInfo[@"dontSign"] boolValue];
            if ([lcInfo[@"classicMode"] boolValue]) {
                NSDictionary *cache = lcInfo[@"LCClassicModeCache"];
                if ([cache isKindOfClass:NSDictionary.class]) {
                    item.classicMode = [cache[@"defaultClassicMode"] unsignedIntegerValue];
                }
            }
            NSDate *lastLaunch = lcInfo[@"lastLaunched"];
            item.lastLaunched = [lastLaunch isKindOfClass:NSDate.class] ? [lastLaunch timeIntervalSince1970] : 0;

            if (switcherIconsDir.length > 0) {
                NSString *iconFile = [NSString stringWithFormat:@"%@_%@.png", isShared ? @"shared" : @"private", entry];
                NSString *cached = [switcherIconsDir stringByAppendingPathComponent:iconFile];
                if ([fm fileExistsAtPath:cached]) {
                    item.iconPath = cached;
                }
            }
            [userApps addObject:item];
        }
    };

    if (!LCQSIsLiveProcess()) {
        if (docPath.length > 0) {
            scanAppsFolder([docPath stringByAppendingPathComponent:@"Applications"], NO);
        }
        if (groupLC.length > 0) {
            scanAppsFolder([groupLC stringByAppendingPathComponent:@"Applications"], YES);
        }
    } else {
        NSArray *catalog = [shared arrayForKey:kLCSwitcherCatalogKey];
        if ([catalog isKindOfClass:NSArray.class] && catalog.count > 0) {
            for (NSDictionary *dict in catalog) {
                if (![dict isKindOfClass:NSDictionary.class]) continue;
                NSString *rel = dict[@"relativeBundlePath"];
                if (![rel isKindOfClass:NSString.class] || rel.length == 0) continue;
                if ([dict[@"isBuiltIn"] boolValue]) continue;
                if ([dict[@"isHidden"] boolValue]) continue;
                if (currentBundleDir.length > 0 && [rel isEqualToString:currentBundleDir]) continue;

                LCGuestSwitcherAppItem *item = [LCGuestSwitcherAppItem new];
                item.relativeBundlePath = rel;
                item.displayName = [dict[@"displayName"] isKindOfClass:NSString.class] ? dict[@"displayName"] : [rel stringByDeletingPathExtension];
                item.bundleIdentifier = [dict[@"bundleIdentifier"] isKindOfClass:NSString.class] ? dict[@"bundleIdentifier"] : @"";
                item.containerFolderName = [dict[@"containerFolderName"] isKindOfClass:NSString.class] ? dict[@"containerFolderName"] : @"";
                item.isShared = [dict[@"isShared"] boolValue];
                item.isLocked = [dict[@"isLocked"] boolValue];
                item.isJITNeeded = [dict[@"isJITNeeded"] boolValue];
                item.is32bit = [dict[@"is32bit"] boolValue];
                item.dontSign = [dict[@"dontSign"] boolValue];
                item.classicMode = [dict[@"classicMode"] unsignedIntegerValue];
                item.lastLaunched = [dict[@"lastLaunched"] doubleValue];
                NSString *iconRel = dict[@"iconFilename"];
                if (switcherIconsDir.length > 0 && [iconRel isKindOfClass:NSString.class] && iconRel.length > 0) {
                    item.iconPath = [switcherIconsDir stringByAppendingPathComponent:iconRel];
                }
                if (item.isShared && groupLC.length > 0) {
                    item.bundlePath = [[groupLC stringByAppendingPathComponent:@"Applications"] stringByAppendingPathComponent:rel];
                }
                [userApps addObject:item];
            }
        } else if (groupLC.length > 0) {
            scanAppsFolder([groupLC stringByAppendingPathComponent:@"Applications"], YES);
        }
    }

    [userApps sortUsingComparator:^NSComparisonResult(LCGuestSwitcherAppItem *a, LCGuestSwitcherAppItem *b) {
        if (a.lastLaunched != b.lastLaunched) {
            return (a.lastLaunched > b.lastLaunched) ? NSOrderedAscending : NSOrderedDescending;
        }
        return [a.displayName localizedStandardCompare:b.displayName];
    }];

    if (LCQSSideStoreExist() && !isSideStore) {
        LCGuestSwitcherAppItem *ss = [LCGuestSwitcherAppItem new];
        ss.relativeBundlePath = @"builtinSideStore";
        ss.displayName = @"SideStore";
        ss.bundleIdentifier = @"builtinSideStore";
        ss.isBuiltIn = YES;
        if (!LCQSIsLiveProcess() && docPath.length > 0) {
            NSString *ssCacheDir = [docPath stringByAppendingPathComponent:@"SideStore/Library/Caches/BuiltInSideStoreIconCache"];
            NSString *p = [ssCacheDir stringByAppendingPathComponent:(darkModeIcon ? @"LCAppIconDark.png" : @"LCAppIconLight.png")];
            if ([fm fileExistsAtPath:p]) {
                ss.iconPath = p;
            }
        }
        if (ss.iconPath.length == 0 && switcherIconsDir.length > 0) {
            ss.iconPath = [switcherIconsDir stringByAppendingPathComponent:@"builtinSideStore.png"];
        }
        [userApps addObject:ss];
    }

    if (LCQSStikDebugExist() && !isStikDebug) {
        LCGuestSwitcherAppItem *sd = [LCGuestSwitcherAppItem new];
        sd.relativeBundlePath = @"builtinStikDebug";
        sd.displayName = @"StikDebug";
        sd.bundleIdentifier = @"builtinStikDebug";
        sd.isBuiltIn = YES;
        if (!LCQSIsLiveProcess() && docPath.length > 0) {
            NSString *sdCacheDir = [docPath stringByAppendingPathComponent:@"StikDebugApp/Library/Caches/BuiltInStikDebugIconCache"];
            NSString *p = [sdCacheDir stringByAppendingPathComponent:(darkModeIcon ? @"LCStikDebugIconDark.png" : @"LCStikDebugIconLight.png")];
            if ([fm fileExistsAtPath:p]) {
                sd.iconPath = p;
            }
        }
        if (sd.iconPath.length == 0 && switcherIconsDir.length > 0) {
            sd.iconPath = [switcherIconsDir stringByAppendingPathComponent:@"builtinStikDebug.png"];
        }
        [userApps addObject:sd];
    }

    return userApps;
}

#pragma mark - Launch & Return Actions

static BOOL LCIsTargetSignatureReady(LCGuestSwitcherAppItem *item) {
    if (item.dontSign || [LCQSSharedDefaults() boolForKey:@"LCDontSignApp"]) {
        return YES;
    }
    Class sharedCls = NSClassFromString(@"LCSharedUtils");
    if (![sharedCls respondsToSelector:@selector(certificatePassword)] || ![sharedCls certificatePassword]) {
        return YES;
    }
    if (item.executablePath.length == 0) {
        return NO;
    }
    typedef bool (*CheckSigFn)(const char *);
    CheckSigFn fn = (CheckSigFn)dlsym(RTLD_DEFAULT, "checkCodeSignature");
    if (!fn) {
        return YES;
    }
    return fn(item.executablePath.UTF8String) ? YES : NO;
}

static void LCAuthenticateForLockedApp(void (^completion)(BOOL passed)) {
    LAContext *context = [[LAContext alloc] init];
    NSError *error = nil;
    if ([context canEvaluatePolicy:LAPolicyDeviceOwnerAuthentication error:&error]) {
        [context evaluatePolicy:LAPolicyDeviceOwnerAuthentication
                localizedReason:LCQSLoc(@"lc.utils.requireAuthentication")
                          reply:^(BOOL success, NSError * _Nullable __unused evaluationError) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(success);
            });
        }];
    } else {
        BOOL ok = (error.code == LAErrorPasscodeNotSet);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(ok);
        });
    }
}

static void LCPostMultitaskSwitcherAction(NSString *action, NSString * _Nullable bundleName, NSString * _Nullable containerFolder) {
    NSUserDefaults *shared = LCQSSharedDefaults();
    if (!shared) return;
    NSMutableDictionary *payload = [NSMutableDictionary dictionary];
    payload[@"action"] = action ?: @"";
    payload[@"nonce"] = NSUUID.UUID.UUIDString;
    payload[@"timestamp"] = @(CFAbsoluteTimeGetCurrent());
    if (bundleName.length > 0) {
        payload[@"bundleName"] = bundleName;
    }
    if (containerFolder.length > 0) {
        payload[@"containerFolder"] = containerFolder;
    }
    [shared setObject:payload forKey:kLCSwitcherMultitaskReqKey];
    [shared synchronize];

    CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)kLCSwitcherDarwinRequest,
        NULL,
        NULL,
        true
    );
}

static void LCReturnToLiveContainerUI(void) {
    if (LCQSIsLiveProcess()) {
        LCPostMultitaskSwitcherAction(@"returnToUI", nil, nil);
        return;
    }
    NSUserDefaults *lcDefaults = LCQSUserDefaults();
    [lcDefaults removeObjectForKey:@"selected"];
    [lcDefaults removeObjectForKey:@"selectedContainer"];
    [lcDefaults removeObjectForKey:@"launchAppUrlScheme"];
    [lcDefaults removeObjectForKey:@"LCForceJITForNextLaunch"];
    [lcDefaults removeObjectForKey:@"LCSkipJITForNextLaunch"];
    [lcDefaults removeObjectForKey:@"LCUseBuiltInStikJITForNextLaunch"];
    [lcDefaults removeObjectForKey:kLCSwitcherPendingLaunchKey];
    [lcDefaults setBool:NO forKey:@"LCOpenSideStore"];
    [lcDefaults synchronize];

    Class sharedCls = NSClassFromString(@"LCSharedUtils");
    if ([sharedCls respondsToSelector:@selector(launchToGuestAppWithClassicMode:)]) {
        [sharedCls launchToGuestAppWithClassicMode:0];
    }
}

static void LCLaunchSwitcherItem(LCGuestSwitcherAppItem *item, void (^onWillLeave)(void)) {
    if (!item || item.relativeBundlePath.length == 0) return;

    if (LCQSIsLiveProcess()) {
        if (onWillLeave) onWillLeave();
        LCPostMultitaskSwitcherAction(@"launchApp", item.relativeBundlePath, item.containerFolderName);
        return;
    }

    Class sharedCls = NSClassFromString(@"LCSharedUtils");

    if (!item.isBuiltIn && item.containerFolderName.length > 0 &&
        [sharedCls respondsToSelector:@selector(getContainerUsingLCSchemeWithFolderName:)]) {
        NSString *runningLC = [sharedCls getContainerUsingLCSchemeWithFolderName:item.containerFolderName];
        if (runningLC.length > 0) {
            if ([runningLC hasSuffix:@"liveprocess"]) {
                runningLC = runningLC.stringByDeletingPathExtension;
            }
            NSString *curScheme = LCQSAppUrlScheme() ?: @"";
            if (![runningLC.lowercaseString isEqualToString:curScheme.lowercaseString]) {
                NSURLComponents *comp = [NSURLComponents new];
                comp.scheme = runningLC;
                comp.host = @"livecontainer-launch";
                comp.queryItems = @[
                    [NSURLQueryItem queryItemWithName:@"bundle-name" value:item.relativeBundlePath],
                    [NSURLQueryItem queryItemWithName:@"container-folder-name" value:item.containerFolderName],
                ];
                if (comp.URL) {
                    if (onWillLeave) onWillLeave();
                    [UIApplication.sharedApplication openURL:comp.URL options:@{} completionHandler:nil];
                    return;
                }
            }
        }
    }

    void (^proceed)(void) = ^{
        if (onWillLeave) onWillLeave();
        NSUserDefaults *lcDefaults = LCQSUserDefaults();
        [lcDefaults setBool:NO forKey:@"LCOpenSideStore"];
        [lcDefaults removeObjectForKey:@"launchAppUrlScheme"];
        [lcDefaults removeObjectForKey:@"LCForceJITForNextLaunch"];
        [lcDefaults removeObjectForKey:@"LCSkipJITForNextLaunch"];
        [lcDefaults removeObjectForKey:@"LCUseBuiltInStikJITForNextLaunch"];

        if (item.isBuiltIn) {
            [lcDefaults removeObjectForKey:kLCSwitcherPendingLaunchKey];
            [lcDefaults removeObjectForKey:@"selectedContainer"];
            [lcDefaults setObject:item.relativeBundlePath forKey:@"selected"];
            [lcDefaults synchronize];
            if ([sharedCls respondsToSelector:@selector(launchToGuestAppWithClassicMode:)]) {
                [sharedCls launchToGuestAppWithClassicMode:0];
            }
            return;
        }

        BOOL canDirectFastLaunch = !item.isJITNeeded && !item.is32bit && LCIsTargetSignatureReady(item);
        if (canDirectFastLaunch) {
            [lcDefaults removeObjectForKey:kLCSwitcherPendingLaunchKey];
            [lcDefaults setObject:item.relativeBundlePath forKey:@"selected"];
            if (item.containerFolderName.length > 0) {
                [lcDefaults setObject:item.containerFolderName forKey:@"selectedContainer"];
            } else {
                [lcDefaults removeObjectForKey:@"selectedContainer"];
            }
            [lcDefaults synchronize];
            if ([sharedCls respondsToSelector:@selector(launchToGuestAppWithClassicMode:)]) {
                [sharedCls launchToGuestAppWithClassicMode:item.classicMode];
            }
        } else {
            NSMutableDictionary *pending = [NSMutableDictionary dictionary];
            pending[@"bundleName"] = item.relativeBundlePath;
            if (item.containerFolderName.length > 0) {
                pending[@"containerFolder"] = item.containerFolderName;
            }
            pending[@"timestamp"] = @(CFAbsoluteTimeGetCurrent());
            [lcDefaults setObject:pending forKey:kLCSwitcherPendingLaunchKey];
            [lcDefaults removeObjectForKey:@"selected"];
            [lcDefaults removeObjectForKey:@"selectedContainer"];
            [lcDefaults synchronize];
            if ([sharedCls respondsToSelector:@selector(launchToGuestAppWithClassicMode:)]) {
                [sharedCls launchToGuestAppWithClassicMode:0];
            }
        }
    };

    if (item.isLocked) {
        LCAuthenticateForLockedApp(^(BOOL passed) {
            if (passed) {
                proceed();
            }
        });
    } else {
        proceed();
    }
}

#pragma mark - Overlay UI

@class LCGuestSwitcherViewController;

@interface LCGuestSwitcherWindow : UIWindow
@property (nonatomic, weak, nullable) LCGuestSwitcherViewController *switcherVC;
@end

@interface LCGuestSwitcherAppCell : UIControl
@property (nonatomic, strong) LCGuestSwitcherAppItem *item;
@property (nonatomic, strong) UIImageView *iconImageView;
- (instancetype)initWithItem:(LCGuestSwitcherAppItem *)item icon:(nullable UIImage *)icon;
- (void)applyLoadedIconImage:(UIImage *)icon;
@end

@implementation LCGuestSwitcherAppCell {
    CGPoint _touchDownPoint;
    BOOL _didDragCancel;
}

- (instancetype)initWithItem:(LCGuestSwitcherAppItem *)item icon:(nullable UIImage *)icon {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _item = item;

        UIImageView *iconView = [[UIImageView alloc] init];
        iconView.translatesAutoresizingMaskIntoConstraints = NO;
        iconView.contentMode = UIViewContentModeScaleAspectFill;
        iconView.clipsToBounds = YES;
        iconView.layer.cornerRadius = 12.0;
        if (@available(iOS 13.0, *)) {
            iconView.layer.cornerCurve = kCACornerCurveContinuous;
        }
        iconView.layer.borderWidth = 0.5;
        iconView.layer.borderColor = [UIColor.separatorColor colorWithAlphaComponent:0.35].CGColor;
        iconView.userInteractionEnabled = NO;
        _iconImageView = iconView;
        [self applyLoadedIconImage:icon];
        [self addSubview:iconView];

        if (item.isLocked || item.isJITNeeded) {
            UIView *badgeBg = [[UIView alloc] init];
            badgeBg.translatesAutoresizingMaskIntoConstraints = NO;
            badgeBg.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.68];
            badgeBg.layer.cornerRadius = 8.0;
            badgeBg.userInteractionEnabled = NO;
            [self addSubview:badgeBg];

            UIImageView *badgeIcon = [[UIImageView alloc] init];
            badgeIcon.translatesAutoresizingMaskIntoConstraints = NO;
            badgeIcon.tintColor = item.isLocked ? UIColor.systemYellowColor : UIColor.systemCyanColor;
            UIImageSymbolConfiguration *bcfg = [UIImageSymbolConfiguration configurationWithPointSize:9 weight:UIFontWeightBold];
            badgeIcon.image = [UIImage systemImageNamed:(item.isLocked ? @"lock.fill" : @"bolt.fill") withConfiguration:bcfg];
            badgeIcon.contentMode = UIViewContentModeScaleAspectFit;
            [badgeBg addSubview:badgeIcon];

            [NSLayoutConstraint activateConstraints:@[
                [badgeBg.trailingAnchor constraintEqualToAnchor:iconView.trailingAnchor constant:3],
                [badgeBg.topAnchor constraintEqualToAnchor:iconView.topAnchor constant:-3],
                [badgeBg.widthAnchor constraintEqualToConstant:16],
                [badgeBg.heightAnchor constraintEqualToConstant:16],
                [badgeIcon.centerXAnchor constraintEqualToAnchor:badgeBg.centerXAnchor],
                [badgeIcon.centerYAnchor constraintEqualToAnchor:badgeBg.centerYAnchor],
            ]];
        }

        UILabel *label = [[UILabel alloc] init];
        label.translatesAutoresizingMaskIntoConstraints = NO;
        label.text = item.displayName;
        label.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
        label.textColor = UIColor.labelColor;
        label.textAlignment = NSTextAlignmentCenter;
        label.numberOfLines = 2;
        label.lineBreakMode = NSLineBreakByTruncatingTail;
        label.userInteractionEnabled = NO;
        [self addSubview:label];

        [NSLayoutConstraint activateConstraints:@[
            [iconView.topAnchor constraintEqualToAnchor:self.topAnchor constant:2],
            [iconView.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [iconView.widthAnchor constraintEqualToConstant:50],
            [iconView.heightAnchor constraintEqualToConstant:50],
            [label.topAnchor constraintEqualToAnchor:iconView.bottomAnchor constant:5],
            [label.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:2],
            [label.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-2],
            [label.bottomAnchor constraintLessThanOrEqualToAnchor:self.bottomAnchor constant:-2],
        ]];
    }
    return self;
}

- (void)applyLoadedIconImage:(UIImage *)icon {
    if (icon) {
        self.iconImageView.backgroundColor = UIColor.clearColor;
        self.iconImageView.image = icon;
        self.iconImageView.contentMode = UIViewContentModeScaleAspectFill;
    } else {
        self.iconImageView.backgroundColor = [UIColor.tertiarySystemFillColor colorWithAlphaComponent:0.8];
        self.iconImageView.tintColor = UIColor.secondaryLabelColor;
        self.iconImageView.contentMode = UIViewContentModeCenter;
        NSString *symName = self.item.isBuiltIn
            ? ([self.item.relativeBundlePath isEqualToString:@"builtinSideStore"] ? @"arrow.down.app.fill" : @"ladybug.fill")
            : @"app.fill";
        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIFontWeightMedium];
        self.iconImageView.image = [UIImage systemImageNamed:symName withConfiguration:cfg];
    }
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    [UIView animateWithDuration:0.12 animations:^{
        self.transform = highlighted ? CGAffineTransformMakeScale(0.92, 0.92) : CGAffineTransformIdentity;
        self.alpha = highlighted ? 0.72 : 1.0;
    }];
}

// A UIControl inside a UIScrollView can keep tracking touches after scrolling
// begins, so lifting a finger over a different icon fires TouchUpInside and
// switches apps by accident. Cancel tracking as soon as the finger moves far
// enough to be a drag instead of a tap.
- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(nullable UIEvent *)event {
    _touchDownPoint = [touch locationInView:self];
    _didDragCancel = NO;
    return [super beginTrackingWithTouch:touch withEvent:event];
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(nullable UIEvent *)event {
    if (!_didDragCancel) {
        CGPoint p = [touch locationInView:self];
        CGFloat dx = p.x - _touchDownPoint.x;
        CGFloat dy = p.y - _touchDownPoint.y;
        if (fabs(dx) > 8.0 || fabs(dy) > 8.0) {
            _didDragCancel = YES;
            self.highlighted = NO;
            return NO;
        }
    }
    return [super continueTrackingWithTouch:touch withEvent:event];
}

- (void)endTrackingWithTouch:(nullable UITouch *)touch withEvent:(nullable UIEvent *)event {
    if (!_didDragCancel) {
        [super endTrackingWithTouch:touch withEvent:event];
    }
    _didDragCancel = NO;
}

- (void)cancelTrackingWithEvent:(nullable UIEvent *)event {
    _didDragCancel = NO;
    [super cancelTrackingWithEvent:event];
}

@end

// UIScrollView.touchesShouldCancelInContentView: defaults to NO for UIControl
// subclasses. Allow cancellation so scrolling reliably wins over cell taps.
@interface LCPanelScrollView : UIScrollView
@end

@implementation LCPanelScrollView
- (BOOL)touchesShouldCancelInContentView:(UIView *)view {
    if ([view isKindOfClass:[LCGuestSwitcherAppCell class]] ||
        [view isKindOfClass:[UIControl class]]) {
        return YES;
    }
    return [super touchesShouldCancelInContentView:view];
}
@end

@interface LCGuestSwitcherViewController : UIViewController
@property (nonatomic, weak, nullable) LCGuestSwitcherWindow *hostWindow;
@property (nonatomic, strong) UIView *ballContainer;
@property (nonatomic, strong) UIVisualEffectView *ballBlurView;
@property (nonatomic, strong) UIImageView *ballIconView;
@property (nonatomic, strong) UIView *backdropView;
@property (nonatomic, strong) UIVisualEffectView *panelCard;
@property (nonatomic, strong) UIImageView *panelHeaderBadge;
@property (nonatomic, strong) UILabel *panelTitleLabel;
@property (nonatomic, strong) UILabel *panelSubtitleLabel;
@property (nonatomic, strong) UIButton *settingsButton;
@property (nonatomic, strong) UIScrollView *appsScrollView;
@property (nonatomic, strong) UIStackView *appsGridStack;
@property (nonatomic, strong) UIScrollView *settingsScrollView;
@property (nonatomic, strong) UIStackView *settingsStack;
@property (nonatomic, strong) UIView *toastView;
@property (nonatomic, strong) UILabel *toastLabel;
@property (nonatomic, strong) NSLayoutConstraint *panelWidthConstraint;
@property (nonatomic, strong) NSLayoutConstraint *panelMaxHeightConstraint;
@property (nonatomic, strong) NSLayoutConstraint *scrollHeightConstraint;
@property (nonatomic, assign) BOOL isBallVisible;
@property (nonatomic, assign) BOOL isPanelExpanded;
@property (nonatomic, assign) BOOL isShowingSettings;
@property (nonatomic, assign) CGSize lastLayoutSize;
@property (nonatomic, strong, nullable) NSTimer *idleDimTimer;
@property (nonatomic, strong, nullable) NSTimer *toastDismissTimer;
- (void)toggleBallVisibilityAnimated:(BOOL)animated fromRightEdge:(BOOL)fromRightEdge suggestedCenterY:(CGFloat)suggestedY;
- (void)showBallAnimated:(BOOL)animated showHint:(BOOL)showHint fromRightEdge:(BOOL)fromRightEdge suggestedCenterY:(CGFloat)suggestedY;
- (void)hideBallAnimated:(BOOL)animated;
- (void)collapsePanelAnimated:(BOOL)animated;
- (void)applyHostIconIfReady:(nullable UIImage *)icon;
- (void)showToastWithText:(NSString *)text duration:(NSTimeInterval)duration;
@end

@implementation LCGuestSwitcherWindow

- (BOOL)canBecomeKeyWindow {
    return self.switcherVC.isPanelExpanded;
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    LCGuestSwitcherViewController *vc = self.switcherVC;
    if (!vc || self.hidden || !vc.isBallVisible) {
        return nil;
    }
    if (vc.isPanelExpanded) {
        return [super hitTest:point withEvent:event];
    }
    if (!vc.isViewLoaded || vc.ballContainer.hidden) {
        return nil;
    }
    CGPoint localPt = vc.view ? [vc.view convertPoint:point fromView:self] : point;
    CGRect ballHitRect = CGRectInset(vc.ballContainer.frame, -10.0, -10.0);
    if (CGRectContainsPoint(ballHitRect, localPt)) {
        return vc.ballContainer;
    }
    return nil;
}

@end

@implementation LCGuestSwitcherViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;
    [self buildFloatingBall];
    [self buildExpandedPanel];
    [self buildToastPill];
    self.ballContainer.hidden = YES;
    self.backdropView.hidden = YES;
    self.panelCard.hidden = YES;
    self.toastView.hidden = YES;
}

- (void)dealloc {
    [self.idleDimTimer invalidate];
    [self.toastDismissTimer invalidate];
}

#pragma mark - Appearance Forwarding (Do not disturb fullscreen games)

- (nullable UIViewController *)hostAppearanceTarget {
    static BOOL reentrant = NO;
    if (reentrant) return nil;
    reentrant = YES;
    UIViewController *target = LCGuestTopHostViewController(self.view.window);
    if (target == self) target = nil;
    reentrant = NO;
    return target;
}

- (BOOL)prefersStatusBarHidden {
    UIViewController *target = [self hostAppearanceTarget];
    return target ? [target prefersStatusBarHidden] : [super prefersStatusBarHidden];
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    UIViewController *target = [self hostAppearanceTarget];
    return target ? [target preferredStatusBarStyle] : [super preferredStatusBarStyle];
}

- (BOOL)prefersHomeIndicatorAutoHidden {
    UIViewController *target = [self hostAppearanceTarget];
    return target ? [target prefersHomeIndicatorAutoHidden] : [super prefersHomeIndicatorAutoHidden];
}

- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures {
    UIViewController *target = [self hostAppearanceTarget];
    return target ? [target preferredScreenEdgesDeferringSystemGestures] : UIRectEdgeNone;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    UIViewController *target = [self hostAppearanceTarget];
    return target ? [target supportedInterfaceOrientations] : UIInterfaceOrientationMaskAll;
}

#pragma mark - View Construction

- (void)buildFloatingBall {
    CGFloat size = LCCurrentBallDiameter();
    UIView *ball = [[UIView alloc] initWithFrame:CGRectMake(0, 0, size, size)];
    ball.layer.cornerRadius = size * 0.5;
    ball.layer.shadowColor = UIColor.blackColor.CGColor;
    ball.layer.shadowOpacity = 0.28;
    ball.layer.shadowRadius = 8.0;
    ball.layer.shadowOffset = CGSizeMake(0, 3);
    ball.layer.shadowPath = [UIBezierPath bezierPathWithOvalInRect:ball.bounds].CGPath;

    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial];
    UIVisualEffectView *blurView = [[UIVisualEffectView alloc] initWithEffect:blur];
    blurView.frame = ball.bounds;
    blurView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    blurView.layer.cornerRadius = size * 0.5;
    blurView.layer.masksToBounds = YES;
    blurView.layer.borderWidth = 1.0;
    blurView.layer.borderColor = [UIColor.whiteColor colorWithAlphaComponent:0.35].CGColor;
    blurView.userInteractionEnabled = NO;
    [ball addSubview:blurView];

    UIImageView *iconView = [[UIImageView alloc] initWithFrame:CGRectInset(ball.bounds, MAX(6.0, round(size * 0.17)), MAX(6.0, round(size * 0.17)))];
    iconView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    iconView.layer.cornerRadius = 8.0;
    iconView.layer.cornerCurve = kCACornerCurveContinuous;
    iconView.clipsToBounds = YES;
    iconView.userInteractionEnabled = NO;

    UIImage *hostIcon = LCFastCachedHostIcon();
    if (hostIcon) {
        iconView.image = hostIcon;
        iconView.contentMode = UIViewContentModeScaleAspectFill;
    } else {
        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:19 weight:UIFontWeightSemibold];
        iconView.image = [UIImage systemImageNamed:@"square.stack.3d.up.fill" withConfiguration:cfg];
        iconView.tintColor = UIColor.systemBlueColor;
        iconView.contentMode = UIViewContentModeScaleAspectFit;
    }
    [blurView.contentView addSubview:iconView];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleBallTap)];
    tap.numberOfTouchesRequired = 1;
    tap.numberOfTapsRequired = 1;
    [ball addGestureRecognizer:tap];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleBallPan:)];
    pan.minimumNumberOfTouches = 1;
    pan.maximumNumberOfTouches = 1;
    [ball addGestureRecognizer:pan];

    [self.view addSubview:ball];
    self.ballContainer = ball;
    self.ballBlurView = blurView;
    self.ballIconView = iconView;
}

- (void)buildExpandedPanel {
    UIView *backdrop = [[UIView alloc] initWithFrame:self.view.bounds];
    backdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    backdrop.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.35];
    backdrop.alpha = 0.0;
    UITapGestureRecognizer *backdropTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleBackdropTap)];
    [backdrop addGestureRecognizer:backdropTap];
    [self.view addSubview:backdrop];
    self.backdropView = backdrop;

    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial];
    UIVisualEffectView *card = [[UIVisualEffectView alloc] initWithEffect:blur];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.layer.cornerRadius = 22.0;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.layer.masksToBounds = YES;
    card.layer.borderWidth = 0.5;
    card.layer.borderColor = [UIColor.separatorColor colorWithAlphaComponent:0.45].CGColor;
    [self.view addSubview:card];
    self.panelCard = card;

    UIView *content = card.contentView;

    UIView *header = [[UIView alloc] init];
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:header];

    UIImageView *lcBadge = [[UIImageView alloc] init];
    lcBadge.translatesAutoresizingMaskIntoConstraints = NO;
    lcBadge.layer.cornerRadius = 7.0;
    lcBadge.layer.cornerCurve = kCACornerCurveContinuous;
    lcBadge.clipsToBounds = YES;
    UIImage *hostIcon = LCFastCachedHostIcon();
    if (hostIcon) {
        lcBadge.image = hostIcon;
        lcBadge.contentMode = UIViewContentModeScaleAspectFill;
    } else {
        lcBadge.image = [UIImage systemImageNamed:@"square.stack.3d.up.fill"];
        lcBadge.tintColor = UIColor.systemBlueColor;
        lcBadge.contentMode = UIViewContentModeScaleAspectFit;
    }
    [header addSubview:lcBadge];
    self.panelHeaderBadge = lcBadge;

    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    titleLabel.text = LCQSLoc(@"lc.switcher.title");
    titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightBold];
    titleLabel.textColor = UIColor.labelColor;
    [header addSubview:titleLabel];
    self.panelTitleLabel = titleLabel;

    UILabel *subtitleLabel = [[UILabel alloc] init];
    subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    subtitleLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightRegular];
    subtitleLabel.textColor = UIColor.secondaryLabelColor;
    subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [header addSubview:subtitleLabel];
    self.panelSubtitleLabel = subtitleLabel;

    UIButton *settingsBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    settingsBtn.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageSymbolConfiguration *gearCfg = [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIFontWeightMedium];
    [settingsBtn setImage:[UIImage systemImageNamed:@"gearshape.fill" withConfiguration:gearCfg] forState:UIControlStateNormal];
    settingsBtn.tintColor = UIColor.secondaryLabelColor;
    settingsBtn.accessibilityLabel = LCQSLoc(@"lc.switcher.settingsTitle");
    [settingsBtn addTarget:self action:@selector(handleSettingsButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:settingsBtn];
    self.settingsButton = settingsBtn;

    UIButton *hideBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    hideBtn.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageSymbolConfiguration *hideCfg = [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIFontWeightMedium];
    [hideBtn setImage:[UIImage systemImageNamed:@"eye.slash.circle.fill" withConfiguration:hideCfg] forState:UIControlStateNormal];
    hideBtn.tintColor = UIColor.secondaryLabelColor;
    hideBtn.accessibilityLabel = LCQSLoc(@"lc.switcher.hideBall");
    [hideBtn addTarget:self action:@selector(handleHideBallButton) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:hideBtn];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    closeBtn.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageSymbolConfiguration *closeCfg = [UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIFontWeightMedium];
    [closeBtn setImage:[UIImage systemImageNamed:@"xmark.circle.fill" withConfiguration:closeCfg] forState:UIControlStateNormal];
    closeBtn.tintColor = UIColor.tertiaryLabelColor;
    [closeBtn addTarget:self action:@selector(handleClosePanelButton) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:closeBtn];

    UIView *div1 = [[UIView alloc] init];
    div1.translatesAutoresizingMaskIntoConstraints = NO;
    div1.backgroundColor = [UIColor.separatorColor colorWithAlphaComponent:0.35];
    [content addSubview:div1];

    UIView *bodyContainer = [[UIView alloc] init];
    bodyContainer.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:bodyContainer];

    LCPanelScrollView *scroll = [[LCPanelScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.showsVerticalScrollIndicator = YES;
    scroll.alwaysBounceVertical = NO;
    scroll.delaysContentTouches = YES;
    scroll.canCancelContentTouches = YES;
    [bodyContainer addSubview:scroll];
    self.appsScrollView = scroll;

    UIStackView *gridStack = [[UIStackView alloc] init];
    gridStack.translatesAutoresizingMaskIntoConstraints = NO;
    gridStack.axis = UILayoutConstraintAxisVertical;
    gridStack.spacing = 10.0;
    gridStack.alignment = UIStackViewAlignmentFill;
    [scroll addSubview:gridStack];
    self.appsGridStack = gridStack;

    LCPanelScrollView *settingsScroll = [[LCPanelScrollView alloc] init];
    settingsScroll.translatesAutoresizingMaskIntoConstraints = NO;
    settingsScroll.showsVerticalScrollIndicator = YES;
    settingsScroll.alwaysBounceVertical = NO;
    settingsScroll.delaysContentTouches = YES;
    settingsScroll.canCancelContentTouches = YES;
    settingsScroll.hidden = YES;
    [bodyContainer addSubview:settingsScroll];
    self.settingsScrollView = settingsScroll;

    UIStackView *settingsStack = [[UIStackView alloc] init];
    settingsStack.translatesAutoresizingMaskIntoConstraints = NO;
    settingsStack.axis = UILayoutConstraintAxisVertical;
    settingsStack.spacing = 8.0;
    settingsStack.alignment = UIStackViewAlignmentFill;
    [settingsScroll addSubview:settingsStack];
    self.settingsStack = settingsStack;

    UIView *div2 = [[UIView alloc] init];
    div2.translatesAutoresizingMaskIntoConstraints = NO;
    div2.backgroundColor = [UIColor.separatorColor colorWithAlphaComponent:0.35];
    [content addSubview:div2];

    UIButton *homeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    homeBtn.translatesAutoresizingMaskIntoConstraints = NO;
    homeBtn.backgroundColor = UIColor.systemBlueColor;
    homeBtn.tintColor = UIColor.whiteColor;
    homeBtn.layer.cornerRadius = 13.0;
    if (@available(iOS 13.0, *)) {
        homeBtn.layer.cornerCurve = kCACornerCurveContinuous;
    }
    UIImageSymbolConfiguration *homeCfg = [UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIFontWeightSemibold];
    [homeBtn setImage:[UIImage systemImageNamed:@"house.fill" withConfiguration:homeCfg] forState:UIControlStateNormal];
    [homeBtn setTitle:[@" " stringByAppendingString:LCQSLoc(@"lc.switcher.returnHome")] forState:UIControlStateNormal];
    homeBtn.titleLabel.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightSemibold];
    [homeBtn addTarget:self action:@selector(handleReturnHomeTapped) forControlEvents:UIControlEventTouchUpInside];
    [content addSubview:homeBtn];

    self.panelWidthConstraint = [card.widthAnchor constraintEqualToConstant:336];
    self.panelMaxHeightConstraint = [card.heightAnchor constraintLessThanOrEqualToConstant:440];
    self.scrollHeightConstraint = [bodyContainer.heightAnchor constraintEqualToConstant:160];
    self.scrollHeightConstraint.priority = UILayoutPriorityDefaultHigh;

    [NSLayoutConstraint activateConstraints:@[
        [card.centerXAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.centerXAnchor],
        [card.centerYAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.centerYAnchor],
        self.panelWidthConstraint,
        self.panelMaxHeightConstraint,

        [header.topAnchor constraintEqualToAnchor:content.topAnchor constant:12],
        [header.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:14],
        [header.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-12],
        [header.heightAnchor constraintEqualToConstant:36],

        [lcBadge.leadingAnchor constraintEqualToAnchor:header.leadingAnchor],
        [lcBadge.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [lcBadge.widthAnchor constraintEqualToConstant:28],
        [lcBadge.heightAnchor constraintEqualToConstant:28],

        [titleLabel.leadingAnchor constraintEqualToAnchor:lcBadge.trailingAnchor constant:9],
        [titleLabel.topAnchor constraintEqualToAnchor:header.topAnchor constant:1],
        [titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:settingsBtn.leadingAnchor constant:-6],

        [subtitleLabel.leadingAnchor constraintEqualToAnchor:titleLabel.leadingAnchor],
        [subtitleLabel.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:1],
        [subtitleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:settingsBtn.leadingAnchor constant:-6],

        [closeBtn.trailingAnchor constraintEqualToAnchor:header.trailingAnchor],
        [closeBtn.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [closeBtn.widthAnchor constraintEqualToConstant:30],
        [closeBtn.heightAnchor constraintEqualToConstant:30],

        [hideBtn.trailingAnchor constraintEqualToAnchor:closeBtn.leadingAnchor constant:-4],
        [hideBtn.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [hideBtn.widthAnchor constraintEqualToConstant:30],
        [hideBtn.heightAnchor constraintEqualToConstant:30],

        [settingsBtn.trailingAnchor constraintEqualToAnchor:hideBtn.leadingAnchor constant:-4],
        [settingsBtn.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [settingsBtn.widthAnchor constraintEqualToConstant:30],
        [settingsBtn.heightAnchor constraintEqualToConstant:30],

        [div1.topAnchor constraintEqualToAnchor:header.bottomAnchor constant:10],
        [div1.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [div1.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [div1.heightAnchor constraintEqualToConstant:0.5],

        [bodyContainer.topAnchor constraintEqualToAnchor:div1.bottomAnchor constant:10],
        [bodyContainer.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:12],
        [bodyContainer.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-12],
        self.scrollHeightConstraint,

        [scroll.topAnchor constraintEqualToAnchor:bodyContainer.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:bodyContainer.bottomAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:bodyContainer.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:bodyContainer.trailingAnchor],

        [gridStack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
        [gridStack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor],
        [gridStack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor],
        [gridStack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor],
        [gridStack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor],

        [settingsScroll.topAnchor constraintEqualToAnchor:bodyContainer.topAnchor],
        [settingsScroll.bottomAnchor constraintEqualToAnchor:bodyContainer.bottomAnchor],
        [settingsScroll.leadingAnchor constraintEqualToAnchor:bodyContainer.leadingAnchor],
        [settingsScroll.trailingAnchor constraintEqualToAnchor:bodyContainer.trailingAnchor],

        [settingsStack.topAnchor constraintEqualToAnchor:settingsScroll.contentLayoutGuide.topAnchor],
        [settingsStack.leadingAnchor constraintEqualToAnchor:settingsScroll.contentLayoutGuide.leadingAnchor],
        [settingsStack.trailingAnchor constraintEqualToAnchor:settingsScroll.contentLayoutGuide.trailingAnchor],
        [settingsStack.bottomAnchor constraintEqualToAnchor:settingsScroll.contentLayoutGuide.bottomAnchor],
        [settingsStack.widthAnchor constraintEqualToAnchor:settingsScroll.frameLayoutGuide.widthAnchor],

        [div2.topAnchor constraintEqualToAnchor:bodyContainer.bottomAnchor constant:10],
        [div2.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [div2.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [div2.heightAnchor constraintEqualToConstant:0.5],

        [homeBtn.topAnchor constraintEqualToAnchor:div2.bottomAnchor constant:12],
        [homeBtn.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:14],
        [homeBtn.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-14],
        [homeBtn.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-14],
        [homeBtn.heightAnchor constraintEqualToConstant:44],
    ]];
}

- (void)buildToastPill {
    UIView *toast = [[UIView alloc] init];
    toast.translatesAutoresizingMaskIntoConstraints = NO;
    toast.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.78];
    toast.layer.cornerRadius = 15.0;
    toast.layer.cornerCurve = kCACornerCurveContinuous;
    toast.userInteractionEnabled = NO;
    toast.alpha = 0.0;
    [self.view addSubview:toast];

    UILabel *label = [[UILabel alloc] init];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    label.textColor = UIColor.whiteColor;
    label.textAlignment = NSTextAlignmentCenter;
    [toast addSubview:label];

    [NSLayoutConstraint activateConstraints:@[
        [toast.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:10],
        [toast.centerXAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.centerXAnchor],
        [toast.widthAnchor constraintLessThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.widthAnchor constant:-32],
        [label.topAnchor constraintEqualToAnchor:toast.topAnchor constant:6],
        [label.bottomAnchor constraintEqualToAnchor:toast.bottomAnchor constant:-6],
        [label.leadingAnchor constraintEqualToAnchor:toast.leadingAnchor constant:12],
        [label.trailingAnchor constraintEqualToAnchor:toast.trailingAnchor constant:-12],
    ]];

    self.toastView = toast;
    self.toastLabel = label;
}

#pragma mark - Positioning & Layout

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (!CGSizeEqualToSize(self.lastLayoutSize, self.view.bounds.size)) {
        BOOL orientationWidthChanged = fabs(self.lastLayoutSize.width - self.view.bounds.size.width) > 1.0;
        self.lastLayoutSize = self.view.bounds.size;
        [self applySavedBallPositionAnimated:NO];
        if (self.isPanelExpanded) {
            if (orientationWidthChanged) {
                [self reloadPanelApps];
            } else {
                [self updatePanelSizingConstraints];
            }
        }
    }
}

- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    [self applySavedBallPositionAnimated:NO];
    if (self.isPanelExpanded) {
        [self updatePanelSizingConstraints];
    }
}

- (void)ballBoundsMinX:(CGFloat *)minXOut maxX:(CGFloat *)maxXOut minY:(CGFloat *)minYOut maxY:(CGFloat *)maxYOut {
    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGSize bounds = self.view.bounds.size;
    CGFloat bw = self.ballContainer.bounds.size.width;
    CGFloat bh = self.ballContainer.bounds.size.height;
    CGFloat minX = safe.left + 8.0 + bw * 0.5;
    CGFloat maxX = MAX(minX, bounds.width - safe.right - 8.0 - bw * 0.5);
    CGFloat minY = safe.top + 12.0 + bh * 0.5;
    CGFloat maxY = MAX(minY, bounds.height - safe.bottom - 12.0 - bh * 0.5);
    if (minXOut) *minXOut = minX;
    if (maxXOut) *maxXOut = maxX;
    if (minYOut) *minYOut = minY;
    if (maxYOut) *maxYOut = maxY;
}

- (void)applySavedBallPositionAnimated:(BOOL)animated {
    if (!self.ballContainer || CGRectIsEmpty(self.view.bounds)) return;
    NSUserDefaults *shared = LCQSSharedDefaults();
    id rawX = [shared objectForKey:kLCSwitcherNormXKey];
    id rawY = [shared objectForKey:kLCSwitcherNormYKey];
    double normX = rawX ? [rawX doubleValue] : 1.0;
    double normY = rawY ? [rawY doubleValue] : 0.36;
    normX = MAX(0.0, MIN(1.0, normX));
    normY = MAX(0.0, MIN(1.0, normY));

    CGFloat minX = 0, maxX = 0, minY = 0, maxY = 0;
    [self ballBoundsMinX:&minX maxX:&maxX minY:&minY maxY:&maxY];
    CGFloat cx = (normX < 0.5) ? minX : maxX;
    CGFloat cy = minY + (maxY - minY) * (CGFloat)normY;
    CGPoint target = CGPointMake(cx, MAX(minY, MIN(maxY, cy)));

    if (animated) {
        [UIView animateWithDuration:0.25 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
            self.ballContainer.center = target;
        } completion:nil];
    } else {
        self.ballContainer.center = target;
    }
}

- (void)applyHostIconIfReady:(nullable UIImage *)icon {
    if (!icon) return;
    if (self.ballIconView) {
        self.ballIconView.image = icon;
        self.ballIconView.contentMode = UIViewContentModeScaleAspectFill;
    }
    if (self.panelHeaderBadge) {
        self.panelHeaderBadge.image = icon;
        self.panelHeaderBadge.contentMode = UIViewContentModeScaleAspectFill;
    }
}

- (void)updateBallSizeAnimated:(BOOL)animated {
    CGFloat size = LCCurrentBallDiameter();
    CGFloat inset = MAX(6.0, round(size * 0.17));
    void (^applySize)(void) = ^{
        CGPoint center = self.ballContainer.center;
        self.ballContainer.bounds = CGRectMake(0, 0, size, size);
        self.ballContainer.layer.cornerRadius = size * 0.5;
        self.ballContainer.layer.shadowPath = [UIBezierPath bezierPathWithOvalInRect:self.ballContainer.bounds].CGPath;
        self.ballBlurView.layer.cornerRadius = size * 0.5;
        self.ballIconView.frame = CGRectInset(self.ballContainer.bounds, inset, inset);
        if (!CGPointEqualToPoint(center, CGPointZero)) {
            self.ballContainer.center = center;
        }
    };
    if (animated) {
        [UIView animateWithDuration:0.22 animations:applySize completion:^(__unused BOOL finished) {
            [self applySavedBallPositionAnimated:YES];
        }];
    } else {
        applySize();
        [self applySavedBallPositionAnimated:NO];
    }
}

- (void)resetIdleDimTimer {
    [self.idleDimTimer invalidate];
    self.idleDimTimer = nil;
    if (!self.isBallVisible || self.isPanelExpanded) return;
    self.ballContainer.alpha = 1.0;
    if (!LCShouldAutoDimBall()) return;
    __weak typeof(self) weakSelf = self;
    self.idleDimTimer = [NSTimer scheduledTimerWithTimeInterval:3.0 repeats:NO block:^(__unused NSTimer *timer) {
        if (weakSelf.isBallVisible && !weakSelf.isPanelExpanded && LCShouldAutoDimBall()) {
            [UIView animateWithDuration:0.35 animations:^{
                weakSelf.ballContainer.alpha = 0.68;
            }];
        }
    }];
}

- (void)showToastWithText:(NSString *)text duration:(NSTimeInterval)duration {
    [self.toastDismissTimer invalidate];
    self.toastDismissTimer = nil;
    self.toastLabel.text = text;
    self.toastView.hidden = NO;
    [self.view bringSubviewToFront:self.toastView];
    [UIView animateWithDuration:0.18 animations:^{
        self.toastView.alpha = 1.0;
    }];
    __weak typeof(self) weakSelf = self;
    self.toastDismissTimer = [NSTimer scheduledTimerWithTimeInterval:MAX(1.0, duration) repeats:NO block:^(__unused NSTimer *timer) {
        [UIView animateWithDuration:0.25 animations:^{
            weakSelf.toastView.alpha = 0.0;
        } completion:^(__unused BOOL finished) {
            weakSelf.toastView.hidden = YES;
            if (!weakSelf.isBallVisible && !weakSelf.isPanelExpanded) {
                weakSelf.view.window.hidden = YES;
            }
        }];
    }];
}

- (void)showToastWithText:(NSString *)text {
    [self showToastWithText:text duration:1.6];
}

#pragma mark - Show / Hide / Expand / Collapse

- (void)toggleBallVisibilityAnimated:(BOOL)animated fromRightEdge:(BOOL)fromRightEdge suggestedCenterY:(CGFloat)suggestedY {
    if (self.isBallVisible) {
        [self hideBallAnimated:animated];
    } else {
        [self showBallAnimated:animated showHint:YES fromRightEdge:fromRightEdge suggestedCenterY:suggestedY];
    }
}

- (void)showBallAnimated:(BOOL)animated showHint:(BOOL)showHint fromRightEdge:(BOOL)fromRightEdge suggestedCenterY:(CGFloat)suggestedY {
    UIWindow *win = self.hostWindow ?: self.view.window;
    if (!win) return;
    UIWindowScene *ws = win.windowScene ?: LCActiveWindowScene();
    if (ws) {
        if (win.windowScene != ws) {
            win.windowScene = ws;
        }
        CGRect sceneBounds = ws.coordinateSpace.bounds;
        if (!CGRectIsEmpty(sceneBounds) && !CGRectEqualToRect(win.frame, sceneBounds)) {
            win.frame = sceneBounds;
        }
    } else if (CGRectIsEmpty(win.bounds)) {
        win.frame = UIScreen.mainScreen.bounds;
    }
    UIWindow *prevKey = nil;
    CGFloat maxAppWindowLevel = UIWindowLevelNormal;
    if (ws) {
        for (UIWindow *w in ws.windows) {
            if (w == win || w.hidden || LCIsKeyboardOrInternalSystemWindow(w)) continue;
            if (w.isKeyWindow && !prevKey) {
                prevKey = w;
            }
            if (w.windowLevel > maxAppWindowLevel) {
                maxAppWindowLevel = w.windowLevel;
            }
        }
    }
    win.windowLevel = MIN(UIWindowLevelStatusBar + 5000.0, MAX(UIWindowLevelAlert + 40.0, maxAppWindowLevel + 10.0));
    win.alpha = 1.0;
    win.hidden = NO;
    if (!self.view.superview) {
        self.view.frame = win.bounds;
        self.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [win addSubview:self.view];
    } else if (!CGRectIsEmpty(win.bounds) && !CGRectEqualToRect(self.view.frame, win.bounds)) {
        self.view.frame = win.bounds;
    }

    self.isBallVisible = YES;
    self.isPanelExpanded = NO;
    self.backdropView.hidden = YES;
    self.backdropView.alpha = 0.0;
    self.panelCard.hidden = YES;
    self.ballContainer.hidden = NO;
    [self.view bringSubviewToFront:self.ballContainer];

    [self.view layoutIfNeeded];
    if (fromRightEdge) {
        CGFloat minX = 0, maxX = 0, minY = 0, maxY = 0;
        [self ballBoundsMinX:&minX maxX:&maxX minY:&minY maxY:&maxY];
        CGFloat targetY = (suggestedY > 0.0)
            ? MAX(minY, MIN(maxY, suggestedY))
            : (minY + (maxY - minY) * 0.36);
        self.ballContainer.center = CGPointMake(maxX, targetY);
        double normY = (maxY > minY) ? (double)((targetY - minY) / (maxY - minY)) : 0.36;
        NSUserDefaults *shared = LCQSSharedDefaults();
        [shared setDouble:1.0 forKey:kLCSwitcherNormXKey];
        [shared setDouble:normY forKey:kLCSwitcherNormYKey];
    } else {
        [self applySavedBallPositionAnimated:NO];
    }

    UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [haptic impactOccurred];

    if (animated) {
        self.ballContainer.alpha = 0.0;
        self.ballContainer.transform = fromRightEdge
            ? CGAffineTransformMakeTranslation(56.0, 0.0)
            : CGAffineTransformMakeScale(0.35, 0.35);
        [UIView animateWithDuration:0.28
                              delay:0
             usingSpringWithDamping:0.78
              initialSpringVelocity:0.45
                            options:UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            self.ballContainer.alpha = 1.0;
            self.ballContainer.transform = CGAffineTransformIdentity;
        } completion:^(__unused BOOL finished) {
            [self resetIdleDimTimer];
        }];
    } else {
        self.ballContainer.alpha = 1.0;
        self.ballContainer.transform = CGAffineTransformIdentity;
        [self resetIdleDimTimer];
    }

    if (showHint) {
        NSString *hintKey = LCShownHintKeyForTriggerMode(gCachedTriggerMode);
        [self showToastWithText:LCQSLoc(hintKey) duration:1.6];
    }
}

- (void)hideBallAnimated:(BOOL)animated {
    [self.idleDimTimer invalidate];
    self.idleDimTimer = nil;
    [self.toastDismissTimer invalidate];
    self.toastDismissTimer = nil;
    self.toastView.hidden = YES;
    self.toastView.alpha = 0.0;

    self.isBallVisible = NO;
    self.isPanelExpanded = NO;

    UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [haptic impactOccurred];

    if (!animated) {
        self.backdropView.hidden = YES;
        self.panelCard.hidden = YES;
        self.ballContainer.hidden = YES;
        self.view.window.hidden = YES;
        return;
    }

    [UIView animateWithDuration:0.18 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
        self.backdropView.alpha = 0.0;
        self.panelCard.alpha = 0.0;
        self.panelCard.transform = CGAffineTransformMakeScale(0.88, 0.88);
        self.ballContainer.alpha = 0.0;
        self.ballContainer.transform = CGAffineTransformMakeScale(0.35, 0.35);
    } completion:^(__unused BOOL finished) {
        if (!self.isBallVisible) {
            self.backdropView.hidden = YES;
            self.panelCard.hidden = YES;
            self.panelCard.transform = CGAffineTransformIdentity;
            self.ballContainer.hidden = YES;
            self.ballContainer.transform = CGAffineTransformIdentity;
            self.view.window.hidden = YES;
        }
    }];
}

- (void)updatePanelSizingConstraints {
    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat safeW = MAX(240.0, self.view.bounds.size.width - safe.left - safe.right);
    CGFloat safeH = MAX(220.0, self.view.bounds.size.height - safe.top - safe.bottom);
    BOOL isWide = safeW >= 540.0;
    CGFloat cardW = MIN(safeW - 28.0, isWide ? 430.0 : 344.0);
    CGFloat maxCardH = MIN(safeH - 24.0, isWide ? 360.0 : 500.0);
    self.panelWidthConstraint.constant = cardW;
    self.panelMaxHeightConstraint.constant = maxCardH;

    CGFloat maxScrollH = MAX(88.0, maxCardH - 134.0);
    UIStackView *activeStack = self.isShowingSettings ? self.settingsStack : self.appsGridStack;
    [activeStack layoutIfNeeded];
    CGFloat contentH = [activeStack systemLayoutSizeFittingSize:CGSizeMake(cardW - 24.0, UILayoutFittingCompressedSize.height)
                                  withHorizontalFittingPriority:UILayoutPriorityRequired
                                        verticalFittingPriority:UILayoutPriorityFittingSizeLevel].height;
    self.scrollHeightConstraint.constant = MIN(MAX(contentH, 56.0), maxScrollH);
}

- (void)reloadPanelApps {
    for (UIView *v in [self.appsGridStack.arrangedSubviews copy]) {
        [self.appsGridStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }

    NSString *currentName = nil;
    NSArray<LCGuestSwitcherAppItem *> *items = LCLoadOtherSwitcherApps(&currentName);
    if (!self.isShowingSettings) {
        self.panelTitleLabel.text = LCQSLoc(@"lc.switcher.title");
        self.panelSubtitleLabel.text = [NSString stringWithFormat:LCQSLoc(@"lc.switcher.currentApp %@"), currentName ?: @"App"];
    }

    NSMutableArray<LCGuestSwitcherAppItem *> *regularItems = [NSMutableArray array];
    NSMutableArray<LCGuestSwitcherAppItem *> *builtInItems = [NSMutableArray array];
    for (LCGuestSwitcherAppItem *item in items) {
        if (item.isBuiltIn) {
            [builtInItems addObject:item];
        } else {
            [regularItems addObject:item];
        }
    }

    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat safeW = MAX(240.0, self.view.bounds.size.width - safe.left - safe.right);
    NSInteger columns = (safeW >= 540.0) ? 5 : 4;
    BOOL darkModeIcon = [LCQSSharedDefaults() boolForKey:@"darkModeIcon"];

    void (^appendSection)(NSString *, NSArray<LCGuestSwitcherAppItem *> *) = ^(NSString *title, NSArray<LCGuestSwitcherAppItem *> *list) {
        if (list.count == 0) return;

        UILabel *sectionLabel = [[UILabel alloc] init];
        sectionLabel.text = title;
        sectionLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
        sectionLabel.textColor = UIColor.secondaryLabelColor;
        [self.appsGridStack addArrangedSubview:sectionLabel];

        for (NSUInteger idx = 0; idx < list.count; idx += (NSUInteger)columns) {
            UIStackView *row = [[UIStackView alloc] init];
            row.axis = UILayoutConstraintAxisHorizontal;
            row.distribution = UIStackViewDistributionFillEqually;
            row.spacing = 6.0;
            row.alignment = UIStackViewAlignmentTop;

            for (NSInteger col = 0; col < columns; col++) {
                NSUInteger itemIndex = idx + (NSUInteger)col;
                if (itemIndex < list.count) {
                    LCGuestSwitcherAppItem *item = list[itemIndex];
                    NSString *cacheKey = [NSString stringWithFormat:@"%@|%d", item.relativeBundlePath, darkModeIcon ? 1 : 0];
                    UIImage *cachedIcon = gAppIconCache ? [gAppIconCache objectForKey:cacheKey] : nil;
                    LCGuestSwitcherAppCell *cell = [[LCGuestSwitcherAppCell alloc] initWithItem:item icon:cachedIcon];
                    if (!cachedIcon) {
                        __weak LCGuestSwitcherAppCell *weakCell = cell;
                        dispatch_queue_t q = gPrewarmQueue ?: dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
                        dispatch_async(q, ^{
                            UIImage *loaded = LCLoadIconForSwitcherItem(item, darkModeIcon);
                            if (loaded) {
                                if (gAppIconCache) [gAppIconCache setObject:loaded forKey:cacheKey];
                                dispatch_async(dispatch_get_main_queue(), ^{
                                    [weakCell applyLoadedIconImage:loaded];
                                });
                            }
                        });
                    }
                    [cell addTarget:self action:@selector(handleAppCellTapped:) forControlEvents:UIControlEventTouchUpInside];
                    [cell.heightAnchor constraintEqualToConstant:84.0].active = YES;
                    [row addArrangedSubview:cell];
                } else {
                    UIView *spacer = [[UIView alloc] init];
                    spacer.userInteractionEnabled = NO;
                    [spacer.heightAnchor constraintEqualToConstant:84.0].active = YES;
                    [row addArrangedSubview:spacer];
                }
            }
            [self.appsGridStack addArrangedSubview:row];
        }
    };

    if (regularItems.count > 0) {
        appendSection(LCQSLoc(@"lc.switcher.otherApps"), regularItems);
    } else {
        UILabel *emptyLabel = [[UILabel alloc] init];
        emptyLabel.text = LCQSLoc(@"lc.switcher.noOtherApps");
        emptyLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
        emptyLabel.textColor = UIColor.secondaryLabelColor;
        emptyLabel.textAlignment = NSTextAlignmentCenter;
        [emptyLabel.heightAnchor constraintEqualToConstant:44.0].active = YES;
        [self.appsGridStack addArrangedSubview:emptyLabel];
    }

    if (builtInItems.count > 0) {
        appendSection(LCQSLoc(@"lc.switcher.builtInTools"), builtInItems);
    }

    [self updatePanelSizingConstraints];
}

- (void)reloadPanelSettings {
    for (UIView *v in [self.settingsStack.arrangedSubviews copy]) {
        [self.settingsStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }

    LCRefreshSwitcherEnabledFlag();
    self.panelTitleLabel.text = LCQSLoc(@"lc.switcher.settingsTitle");
    self.panelSubtitleLabel.text = @"修改后立即生效 · 与宿主设置同步";

    UILabel *trigHdr = [[UILabel alloc] init];
    trigHdr.text = @"呼出 / 隐藏手势（选择更顺手的方式）";
    trigHdr.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    trigHdr.textColor = UIColor.secondaryLabelColor;
    [self.settingsStack addArrangedSubview:trigHdr];

    NSArray<NSDictionary *> *options = @[
        @{@"mode": @(LCGuestSwitcherTriggerModeTwoFingerHold), @"title": @"双指长按 0.35 秒（推荐·不累手）", @"sub": @"两指轻触屏幕静止 0.35 秒即可显示或隐藏"},
        @{@"mode": @(LCGuestSwitcherTriggerModeTwoFingerDoubleTap), @"title": @"双指双击屏幕", @"sub": @"双指快速轻点两下显示或隐藏悬浮球"},
        @{@"mode": @(LCGuestSwitcherTriggerModeThreeFingerTap), @"title": @"三指轻点一下", @"sub": @"三指同时轻点屏幕一下即可显示或隐藏"},
        @{@"mode": @(LCGuestSwitcherTriggerModeEdgeSwipe), @"title": @"右侧边缘向左轻滑", @"sub": @"从屏幕最右侧边缘向左滑出悬浮球"},
        @{@"mode": @(LCGuestSwitcherTriggerModeBoth), @"title": @"双指双击 + 右侧边缘左滑", @"sub": @"同时支持两种方式呼出与隐藏"},
    ];

    for (NSDictionary *opt in options) {
        NSInteger modeVal = [opt[@"mode"] integerValue];
        BOOL selected = (gCachedTriggerMode == modeVal);

        UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.tag = modeVal;
        btn.translatesAutoresizingMaskIntoConstraints = NO;
        btn.layer.cornerRadius = 12.0;
        if (@available(iOS 13.0, *)) btn.layer.cornerCurve = kCACornerCurveContinuous;
        btn.backgroundColor = selected
            ? [UIColor.systemBlueColor colorWithAlphaComponent:0.15]
            : [UIColor.tertiarySystemFillColor colorWithAlphaComponent:0.65];
        btn.layer.borderWidth = selected ? 1.5 : 0.5;
        btn.layer.borderColor = selected
            ? UIColor.systemBlueColor.CGColor
            : [UIColor.separatorColor colorWithAlphaComponent:0.35].CGColor;
        [btn addTarget:self action:@selector(handleTriggerOptionTapped:) forControlEvents:UIControlEventTouchUpInside];

        UILabel *tl = [[UILabel alloc] init];
        tl.translatesAutoresizingMaskIntoConstraints = NO;
        tl.text = opt[@"title"];
        tl.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold];
        tl.textColor = selected ? UIColor.systemBlueColor : UIColor.labelColor;
        tl.userInteractionEnabled = NO;

        UILabel *sl = [[UILabel alloc] init];
        sl.translatesAutoresizingMaskIntoConstraints = NO;
        sl.text = opt[@"sub"];
        sl.font = [UIFont systemFontOfSize:11 weight:UIFontWeightRegular];
        sl.textColor = UIColor.secondaryLabelColor;
        sl.userInteractionEnabled = NO;

        UIImageView *check = [[UIImageView alloc] init];
        check.translatesAutoresizingMaskIntoConstraints = NO;
        UIImageSymbolConfiguration *ic = [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIFontWeightSemibold];
        check.image = [UIImage systemImageNamed:(selected ? @"checkmark.circle.fill" : @"circle") withConfiguration:ic];
        check.tintColor = selected ? UIColor.systemBlueColor : UIColor.tertiaryLabelColor;
        check.userInteractionEnabled = NO;

        [btn addSubview:tl];
        [btn addSubview:sl];
        [btn addSubview:check];
        [NSLayoutConstraint activateConstraints:@[
            [btn.heightAnchor constraintGreaterThanOrEqualToConstant:48],
            [tl.topAnchor constraintEqualToAnchor:btn.topAnchor constant:7],
            [tl.leadingAnchor constraintEqualToAnchor:btn.leadingAnchor constant:12],
            [tl.trailingAnchor constraintLessThanOrEqualToAnchor:check.leadingAnchor constant:-8],
            [sl.topAnchor constraintEqualToAnchor:tl.bottomAnchor constant:2],
            [sl.leadingAnchor constraintEqualToAnchor:tl.leadingAnchor],
            [sl.trailingAnchor constraintLessThanOrEqualToAnchor:check.leadingAnchor constant:-8],
            [sl.bottomAnchor constraintEqualToAnchor:btn.bottomAnchor constant:-7],
            [check.trailingAnchor constraintEqualToAnchor:btn.trailingAnchor constant:-12],
            [check.centerYAnchor constraintEqualToAnchor:btn.centerYAnchor],
            [check.widthAnchor constraintEqualToConstant:20],
            [check.heightAnchor constraintEqualToConstant:20],
        ]];
        [self.settingsStack addArrangedSubview:btn];
    }

    UILabel *optHdr = [[UILabel alloc] init];
    optHdr.text = @"悬浮球与外观设置";
    optHdr.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    optHdr.textColor = UIColor.secondaryLabelColor;
    [self.settingsStack addArrangedSubview:optHdr];

    NSUserDefaults *shared = LCQSSharedDefaults();
    BOOL startVis = [shared boolForKey:kLCSwitcherStartVisibleKey];
    BOOL autoDim = LCShouldAutoDimBall();
    BOOL launchHint = [shared boolForKey:kLCSwitcherLaunchHintAlwaysKey];

    [self.settingsStack addArrangedSubview:[self buildSettingToggleRowTitle:@"进入应用时自动显示悬浮球" isOn:startVis tag:1]];
    [self.settingsStack addArrangedSubview:[self buildSettingToggleRowTitle:@"静置 3 秒后悬浮球半透明" isOn:autoDim tag:2]];
    [self.settingsStack addArrangedSubview:[self buildSettingToggleRowTitle:@"每次进入应用顶部轻提示手势" isOn:launchHint tag:3]];

    // Ball size row
    UIView *sizeRow = [[UIView alloc] init];
    sizeRow.backgroundColor = [UIColor.tertiarySystemFillColor colorWithAlphaComponent:0.65];
    sizeRow.layer.cornerRadius = 12.0;
    if (@available(iOS 13.0, *)) sizeRow.layer.cornerCurve = kCACornerCurveContinuous;
    UILabel *sizeLbl = [[UILabel alloc] init];
    sizeLbl.translatesAutoresizingMaskIntoConstraints = NO;
    sizeLbl.text = @"悬浮球大小";
    sizeLbl.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    sizeLbl.textColor = UIColor.labelColor;
    UISegmentedControl *seg = [[UISegmentedControl alloc] initWithItems:@[@"小", @"标准", @"大"]];
    seg.translatesAutoresizingMaskIntoConstraints = NO;
    id rawSz = [shared objectForKey:kLCSwitcherBallSizeKey];
    NSInteger szIdx = rawSz ? MAX(0, MIN(2, [rawSz integerValue])) : 1;
    seg.selectedSegmentIndex = szIdx;
    [seg addTarget:self action:@selector(handleBallSizeChanged:) forControlEvents:UIControlEventValueChanged];
    [sizeRow addSubview:sizeLbl];
    [sizeRow addSubview:seg];
    [NSLayoutConstraint activateConstraints:@[
        [sizeRow.heightAnchor constraintEqualToConstant:44],
        [sizeLbl.leadingAnchor constraintEqualToAnchor:sizeRow.leadingAnchor constant:12],
        [sizeLbl.centerYAnchor constraintEqualToAnchor:sizeRow.centerYAnchor],
        [seg.trailingAnchor constraintEqualToAnchor:sizeRow.trailingAnchor constant:-10],
        [seg.centerYAnchor constraintEqualToAnchor:sizeRow.centerYAnchor],
        [seg.widthAnchor constraintEqualToConstant:156],
    ]];
    [self.settingsStack addArrangedSubview:sizeRow];

    UIButton *resetPosBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    resetPosBtn.backgroundColor = [UIColor.tertiarySystemFillColor colorWithAlphaComponent:0.65];
    resetPosBtn.layer.cornerRadius = 12.0;
    if (@available(iOS 13.0, *)) resetPosBtn.layer.cornerCurve = kCACornerCurveContinuous;
    [resetPosBtn setTitle:@"重置悬浮球默认贴边位置" forState:UIControlStateNormal];
    resetPosBtn.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    [resetPosBtn addTarget:self action:@selector(handleResetBallPositionTapped) forControlEvents:UIControlEventTouchUpInside];
    [resetPosBtn.heightAnchor constraintEqualToConstant:40].active = YES;
    [self.settingsStack addArrangedSubview:resetPosBtn];

    UILabel *verLbl = [[UILabel alloc] init];
    verLbl.text = [NSString stringWithFormat:@"LCQuickSwitcher v%@ · %@ · %@", LCQS_VERSION, LCQSGuestAppId() ?: @"Guest", LCNameForTriggerMode(gCachedTriggerMode)];
    verLbl.font = [UIFont monospacedSystemFontOfSize:10.5 weight:UIFontWeightRegular];
    verLbl.textColor = UIColor.tertiaryLabelColor;
    verLbl.textAlignment = NSTextAlignmentCenter;
    verLbl.numberOfLines = 2;
    [self.settingsStack addArrangedSubview:verLbl];

    [self updatePanelSizingConstraints];
}

- (UIView *)buildSettingToggleRowTitle:(NSString *)title isOn:(BOOL)isOn tag:(NSInteger)tag {
    UIView *row = [[UIView alloc] init];
    row.backgroundColor = [UIColor.tertiarySystemFillColor colorWithAlphaComponent:0.65];
    row.layer.cornerRadius = 12.0;
    if (@available(iOS 13.0, *)) row.layer.cornerCurve = kCACornerCurveContinuous;

    UILabel *lbl = [[UILabel alloc] init];
    lbl.translatesAutoresizingMaskIntoConstraints = NO;
    lbl.text = title;
    lbl.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    lbl.textColor = UIColor.labelColor;
    lbl.numberOfLines = 1;

    UISwitch *sw = [[UISwitch alloc] init];
    sw.translatesAutoresizingMaskIntoConstraints = NO;
    sw.on = isOn;
    sw.tag = tag;
    sw.transform = CGAffineTransformMakeScale(0.86, 0.86);
    [sw addTarget:self action:@selector(handleSettingSwitchChanged:) forControlEvents:UIControlEventValueChanged];

    [row addSubview:lbl];
    [row addSubview:sw];
    [NSLayoutConstraint activateConstraints:@[
        [row.heightAnchor constraintEqualToConstant:44],
        [lbl.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:12],
        [lbl.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [lbl.trailingAnchor constraintLessThanOrEqualToAnchor:sw.leadingAnchor constant:-6],
        [sw.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-10],
        [sw.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
    ]];
    return row;
}

- (void)handleSettingsButtonTapped {
    self.isShowingSettings = !self.isShowingSettings;
    self.appsScrollView.hidden = self.isShowingSettings;
    self.settingsScrollView.hidden = !self.isShowingSettings;
    self.settingsButton.tintColor = self.isShowingSettings ? UIColor.systemBlueColor : UIColor.secondaryLabelColor;
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIFontWeightMedium];
    [self.settingsButton setImage:[UIImage systemImageNamed:(self.isShowingSettings ? @"square.grid.2x2.fill" : @"gearshape.fill") withConfiguration:cfg] forState:UIControlStateNormal];
    if (self.isShowingSettings) {
        [self reloadPanelSettings];
    } else {
        [self reloadPanelApps];
    }
}

- (void)handleTriggerOptionTapped:(UIButton *)sender {
    NSInteger modeVal = sender.tag;
    NSUserDefaults *shared = LCQSSharedDefaults();
    [shared setInteger:modeVal forKey:kLCSwitcherTriggerModeKey];
    [shared synchronize];
    LCRefreshSwitcherEnabledFlag();
    UISelectionFeedbackGenerator *sel = [[UISelectionFeedbackGenerator alloc] init];
    [sel selectionChanged];
    [self reloadPanelSettings];
}

- (void)handleSettingSwitchChanged:(UISwitch *)sw {
    NSUserDefaults *shared = LCQSSharedDefaults();
    if (sw.tag == 1) {
        [shared setBool:sw.on forKey:kLCSwitcherStartVisibleKey];
    } else if (sw.tag == 2) {
        [shared setBool:sw.on forKey:kLCSwitcherAutoDimKey];
    } else if (sw.tag == 3) {
        [shared setBool:sw.on forKey:kLCSwitcherLaunchHintAlwaysKey];
    }
    [shared synchronize];
}

- (void)handleBallSizeChanged:(UISegmentedControl *)seg {
    NSUserDefaults *shared = LCQSSharedDefaults();
    [shared setInteger:seg.selectedSegmentIndex forKey:kLCSwitcherBallSizeKey];
    [shared synchronize];
    [self updateBallSizeAnimated:YES];
}

- (void)handleResetBallPositionTapped {
    NSUserDefaults *shared = LCQSSharedDefaults();
    [shared setDouble:1.0 forKey:kLCSwitcherNormXKey];
    [shared setDouble:0.36 forKey:kLCSwitcherNormYKey];
    [shared synchronize];
    [self applySavedBallPositionAnimated:YES];
    [self showToastWithText:@"已重置悬浮球默认位置" duration:1.5];
}

- (void)expandPanelAnimated:(BOOL)animated {
    if (!self.isBallVisible) return;
    [self.idleDimTimer invalidate];
    self.idleDimTimer = nil;

    self.isPanelExpanded = YES;
    self.isShowingSettings = NO;
    self.appsScrollView.hidden = NO;
    self.settingsScrollView.hidden = YES;
    self.settingsButton.tintColor = UIColor.secondaryLabelColor;
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIFontWeightMedium];
    [self.settingsButton setImage:[UIImage systemImageNamed:@"gearshape.fill" withConfiguration:cfg] forState:UIControlStateNormal];
    [self reloadPanelApps];

    self.backdropView.hidden = NO;
    self.panelCard.hidden = NO;
    [self.view bringSubviewToFront:self.backdropView];
    [self.view bringSubviewToFront:self.panelCard];
    [self.view bringSubviewToFront:self.toastView];
    [self.view layoutIfNeeded];

    if (animated) {
        self.backdropView.alpha = 0.0;
        self.panelCard.alpha = 0.0;
        self.panelCard.transform = CGAffineTransformMakeScale(0.88, 0.88);
        [UIView animateWithDuration:0.26
                              delay:0
             usingSpringWithDamping:0.84
              initialSpringVelocity:0.35
                            options:UIViewAnimationOptionCurveEaseOut
                         animations:^{
            self.backdropView.alpha = 1.0;
            self.panelCard.alpha = 1.0;
            self.panelCard.transform = CGAffineTransformIdentity;
            self.ballContainer.alpha = 0.0;
        } completion:^(__unused BOOL finished) {
            if (self.isPanelExpanded) {
                self.ballContainer.hidden = YES;
            }
        }];
    } else {
        self.backdropView.alpha = 1.0;
        self.panelCard.alpha = 1.0;
        self.panelCard.transform = CGAffineTransformIdentity;
        self.ballContainer.hidden = YES;
    }
}

- (void)collapsePanelAnimated:(BOOL)animated {
    if (!self.isPanelExpanded) return;
    self.isPanelExpanded = NO;
    self.ballContainer.hidden = !self.isBallVisible;

    if (!animated) {
        self.backdropView.hidden = YES;
        self.panelCard.hidden = YES;
        self.ballContainer.alpha = self.isBallVisible ? 1.0 : 0.0;
        [self resetIdleDimTimer];
        return;
    }

    [UIView animateWithDuration:0.20 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        self.backdropView.alpha = 0.0;
        self.panelCard.alpha = 0.0;
        self.panelCard.transform = CGAffineTransformMakeScale(0.90, 0.90);
        if (self.isBallVisible) {
            self.ballContainer.alpha = 1.0;
        }
    } completion:^(__unused BOOL finished) {
        if (!self.isPanelExpanded) {
            self.backdropView.hidden = YES;
            self.panelCard.hidden = YES;
            self.panelCard.transform = CGAffineTransformIdentity;
            [self resetIdleDimTimer];
        }
    }];
}

#pragma mark - Actions & Gestures

- (void)handleBallTap {
    if (self.isPanelExpanded) {
        [self collapsePanelAnimated:YES];
    } else {
        [self expandPanelAnimated:YES];
    }
}

- (void)handleBallPan:(UIPanGestureRecognizer *)pan {
    if (self.isPanelExpanded) return;
    if (pan.state == UIGestureRecognizerStateBegan) {
        [self.idleDimTimer invalidate];
        self.idleDimTimer = nil;
        [UIView animateWithDuration:0.12 animations:^{
            self.ballContainer.alpha = 1.0;
            self.ballContainer.transform = CGAffineTransformMakeScale(1.06, 1.06);
        }];
    }

    CGPoint delta = [pan translationInView:self.view];
    [pan setTranslation:CGPointZero inView:self.view];

    CGFloat minX = 0, maxX = 0, minY = 0, maxY = 0;
    [self ballBoundsMinX:&minX maxX:&maxX minY:&minY maxY:&maxY];

    CGPoint c = self.ballContainer.center;
    c.x = MAX(minX, MIN(maxX, c.x + delta.x));
    c.y = MAX(minY, MIN(maxY, c.y + delta.y));
    self.ballContainer.center = c;

    if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        CGFloat snapX = (c.x < self.view.bounds.size.width * 0.5) ? minX : maxX;
        [UIView animateWithDuration:0.28
                              delay:0
             usingSpringWithDamping:0.80
              initialSpringVelocity:0.35
                            options:UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            self.ballContainer.center = CGPointMake(snapX, c.y);
            self.ballContainer.transform = CGAffineTransformIdentity;
        } completion:^(__unused BOOL finished) {
            [self resetIdleDimTimer];
        }];

        double normX = (snapX <= minX + 1.0) ? 0.0 : 1.0;
        double normY = (maxY > minY) ? (double)((c.y - minY) / (maxY - minY)) : 0.36;
        NSUserDefaults *shared = LCQSSharedDefaults();
        [shared setDouble:normX forKey:kLCSwitcherNormXKey];
        [shared setDouble:normY forKey:kLCSwitcherNormYKey];
    }
}

- (void)handleBackdropTap {
    [self collapsePanelAnimated:YES];
}

- (void)handleClosePanelButton {
    [self collapsePanelAnimated:YES];
}

- (void)handleHideBallButton {
    [self hideBallAnimated:YES];
}

- (void)handleReturnHomeTapped {
    [self hideBallAnimated:NO];
    LCReturnToLiveContainerUI();
}

- (void)handleAppCellTapped:(LCGuestSwitcherAppCell *)sender {
    LCGuestSwitcherAppItem *item = sender.item;
    if (!item) return;
    __weak typeof(self) weakSelf = self;
    LCLaunchSwitcherItem(item, ^{
        [weakSelf hideBallAnimated:NO];
    });
}

@end

#pragma mark - Passive Non-Blocking Gesture Recognizers

@interface LCPassiveTwoFingerDoubleTapGR : UITapGestureRecognizer
@end

@implementation LCPassiveTwoFingerDoubleTapGR
- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)preventedGestureRecognizer {
    return NO;
}
- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)preventingGestureRecognizer {
    return NO;
}
@end

@interface LCPassiveRightEdgePanGR : UIScreenEdgePanGestureRecognizer
@end

@implementation LCPassiveRightEdgePanGR
- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)preventedGestureRecognizer {
    return NO;
}
- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)preventingGestureRecognizer {
    return NO;
}
@end

// Single-finger right-edge hold. This is the anti-lock channel: a one-finger
// recognizer survives the SwiftUI-hosted LC home hierarchy, where the second
// finger of a two-finger tap is often consumed by the scroll/drag machinery and
// therefore never reaches the hooked window at all.
@interface LCPassiveRightEdgeHoldGR : UILongPressGestureRecognizer
@end

@implementation LCPassiveRightEdgeHoldGR
- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)preventedGestureRecognizer {
    return NO;
}
- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)preventingGestureRecognizer {
    return NO;
}
@end

#pragma mark - Controller & Right-Edge Swipe / Two-Finger Double Tap State Machine

typedef NS_ENUM(NSInteger, LCGesturePhase) {
    LCGesturePhaseIdle = 0,
    LCGesturePhaseWaitingSecondFinger,
    LCGesturePhaseChordActive,
    LCGesturePhaseWaitingSecondTap,
    LCGesturePhaseCooldownUntilAllLifted,
};

typedef NS_ENUM(NSInteger, LCEdgeSwipePhase) {
    LCEdgeSwipePhaseIdle = 0,
    LCEdgeSwipePhaseTracking,
    LCEdgeSwipePhaseCooldownUntilLift,
};

@interface LCGuestFloatingSwitcherManager : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, strong, nullable) LCGuestSwitcherWindow *overlayWindow;
@property (nonatomic, strong, nullable) LCGuestSwitcherViewController *switcherVC;
+ (instancetype)shared;
- (void)start;
- (void)startForHostBridge;
- (void)attachGestureRecognizerToAllWindows;
- (void)attachGestureRecognizerToWindow:(UIWindow *)win;
- (void)observeAppTouchesEvent:(UIEvent *)event;
- (void)observeTouchesEvent:(UIEvent *)event fromWindow:(UIWindow *)window viaSource:(NSString *)viaSource;
- (NSString *)lastTriggerSource;
@end

// Read by LCFloatingMenu's visibility toggle so every hide/show log line records
// which channel actually produced it (multi-touch vs single-finger fallback).
NSString *FMGestureLastTriggerSource(void);
// True only when the point is on the bead itself. The overlay window covers the
// whole screen, so it must not be treated as "the bead was pressed".
BOOL FMPointHitsBead(CGPoint screenPoint);

@implementation LCGuestFloatingSwitcherManager {
    LCGesturePhase _phase;
    __weak UIWindow *_gestureWindow;
    __weak UITouch *_t1;
    __weak UITouch *_t2;
    __weak UITouch *_t3;
    CGPoint _t1StartPos;
    CGPoint _t2StartPos;
    CGPoint _t3StartPos;
    BOOL _t1Ended;
    BOOL _t2Ended;
    BOOL _t3Ended;
    CFTimeInterval _firstFingerDownTime;
    CFTimeInterval _chordStartTime;
    CFTimeInterval _firstLiftTime;
    CFTimeInterval _firstTapEndTime;
    CFTimeInterval _lastToggleTimestamp;
    CGPoint _t1EndPos;
    CGPoint _t2EndPos;
    CGPoint _firstTapCentroid;
    NSInteger _completedTapCount;

    BOOL _holdArmed;
    uint64_t _holdGeneration;
    BOOL _threeActive;

    LCEdgeSwipePhase _edgePhase;
    __weak UIWindow *_edgeWindow;
    __weak UITouch *_edgeTouch;
    CGPoint _edgeStartPos;
    CFTimeInterval _edgeStartTime;

    NSUInteger _diagAttachedWindowCount;
    NSUInteger _diagMaxTouchesSeen;
    NSUInteger _diagTriggerCount;
    NSString *_diagLastVia;
    BOOL _diagMultiTouchLogged;
    // Arrival probe: "no visibility-gesture line" cannot tell a dead gesture
    // apart from a gesture that never reached us. These log the touch bursts the
    // engine actually sees (bounded), plus why the hold recognizer declines.
    NSUInteger _diagBurstMax;
    NSUInteger _diagBurstLogged;
    NSUInteger _diagHoldRejects;
    CFTimeInterval _diagBurstStart;
    CGFloat _diagBurstMaxX;
    CGFloat _diagBurstMaxY;
    NSUInteger _diagBurstEvents;
    NSString *_diagBurstWinName;
    NSString *_diagBurstHitName;
    BOOL _diagBurstHitMT;
    NSUInteger _diagForcedViews;
    BOOL _diagHoldArmed;
    BOOL _diagHoldMovedAbort;
    NSUInteger _diagHoldFired;
    NSUInteger _diagSwipeFired;
    NSUInteger _diagTapFired;
    NSUInteger _diagThreeFired;
    CFTimeInterval _diagStartedAt;
    CFTimeInterval _lastEdgeSwipeToggle;
    CFTimeInterval _lastHoldToggle;
    UITouch *_holdTouch;
    CGPoint _holdStartPos;
    CFTimeInterval _holdDownTime;
    BOOL _holdFired;

    BOOL _didApplyInitialVisibility;
    BOOL _didShowLaunchHint;
}

+ (instancetype)shared {
    static LCGuestFloatingSwitcherManager *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [LCGuestFloatingSwitcherManager new];
    });
    return inst;
}

- (void)writeDiagSnapshotAsyncIfNeeded {
    NSString *appId = [LCQSGuestAppId() copy] ?: @"?";
    NSInteger modeVal = (NSInteger)gCachedTriggerMode;
    NSUInteger wins = _diagAttachedWindowCount;
    NSUInteger maxT = _diagMaxTouchesSeen;
    NSString *via = [_diagLastVia copy] ?: @"none";
    NSUInteger trig = _diagTriggerCount;
    BOOL vis = self.switcherVC.isBallVisible;
    CGRect ovBounds = self.overlayWindow ? self.overlayWindow.frame : CGRectZero;
    dispatch_queue_t q = gPrewarmQueue ?: dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
    dispatch_async(q, ^{
        NSUserDefaults *shared = LCQSSharedDefaults();
        if (!shared) return;
        NSString *diag = [NSString stringWithFormat:@"v%@ | %@ | mt=%d mode=%ld wins=%lu maxTouch=%lu via=%@ trig=%lu vis=%d frame=%.0fx%.0f",
                          LCQS_VERSION,
                          appId,
                          LCQSIsLiveProcess() ? 1 : 0,
                          (long)modeVal,
                          (unsigned long)wins,
                          (unsigned long)maxT,
                          via,
                          (unsigned long)trig,
                          vis ? 1 : 0,
                          ovBounds.size.width,
                          ovBounds.size.height];
        [shared setObject:diag forKey:kLCSwitcherDiagKey];
    });
}

// One-shot runtime diagnosis written into the same log the settings page exports,
// so "gesture never fired" can be told apart from "gesture fired but was skipped"
// without another reproduction round.
// A few fixed checkpoints so one capture covers a whole session even when the
// user cannot tell exactly when something went wrong.
- (void)scheduleGestureSummaries {
    NSTimeInterval marks[3] = {15, 60, 240};
    for (int i = 0; i < 3; i++) {
        NSTimeInterval at = marks[i];
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(at * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) return;
            NSMutableArray<NSString *> *wins = [NSMutableArray array];
            if (@available(iOS 13.0, *)) {
                for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
                    if (![scene isKindOfClass:UIWindowScene.class]) continue;
                    for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                        if (w.hidden) continue;
                        NSNumber *st = objc_getAssociatedObject(w, kLCWindowHookStateKey);
                        [wins addObject:[NSString stringWithFormat:@"%@:%@",
                                         NSStringFromClass(w.class),
                                         !st ? @"raw" : (st.integerValue == 1 ? @"hooked" : @"ignored")]];
                    }
                }
            }
            FMDiag(FMDiagSummary, @"diag-summary",
                   [NSString stringWithFormat:@"t=%.0fs mode=%ld enabled=%d bursts=%lu holdFired=%lu swipeFired=%lu "
                                              @"tapFired=%lu threeFired=%lu trig=%lu maxTouch=%lu attached=%lu "
                                              @"appEv=%lu touchEv=%lu peak=%lu winEv=%lu wins=%@",
                    at, (long)gCachedTriggerMode, gCachedEnabled ? 1 : 0,
                    (unsigned long)strongSelf->_diagBurstLogged,
                    (unsigned long)strongSelf->_diagHoldFired,
                    (unsigned long)strongSelf->_diagSwipeFired,
                    (unsigned long)strongSelf->_diagTapFired,
                    (unsigned long)strongSelf->_diagThreeFired,
                    (unsigned long)strongSelf->_diagTriggerCount,
                    (unsigned long)strongSelf->_diagMaxTouchesSeen,
                    (unsigned long)strongSelf->_diagAttachedWindowCount,
                    (unsigned long)gAppEvents, (unsigned long)gAppTouchEvents,
                    (unsigned long)gAppTouchPeak, (unsigned long)gWinTouchEvents,
                    wins.count ? [wins componentsJoinedByString:@","] : @"none"]);

        });
    }
}

- (NSString *)lastTriggerSource {
    return _diagLastVia ?: @"none";
}

NSString *FMGestureLastTriggerSource(void) {
    return [[LCGuestFloatingSwitcherManager shared] lastTriggerSource];
}

- (void)prewarmAssetsInBackground {
    dispatch_queue_t q = gPrewarmQueue ?: dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
    __weak typeof(self) weakSelf = self;
    dispatch_async(q, ^{
        UIImage *hostIcon = LCLoadHostAppIcon();
        if (hostIcon) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf.switcherVC applyHostIconIfReady:hostIcon];
            });
        }
        BOOL darkModeIcon = [LCQSSharedDefaults() boolForKey:@"darkModeIcon"];
        NSArray<LCGuestSwitcherAppItem *> *items = LCLoadOtherSwitcherApps(NULL);
        for (LCGuestSwitcherAppItem *item in items) {
            NSString *cacheKey = [NSString stringWithFormat:@"%@|%d", item.relativeBundlePath, darkModeIcon ? 1 : 0];
            if (gAppIconCache && ![gAppIconCache objectForKey:cacheKey]) {
                UIImage *icon = LCLoadIconForSwitcherItem(item, darkModeIcon);
                if (icon) {
                    [gAppIconCache setObject:icon forKey:cacheKey];
                }
            }
        }
    });
}

- (void)showReadyHintIfNeeded {
    if (gHostGestureHandler || _didShowLaunchHint || !gCachedEnabled) return;
    UIWindowScene *ws = LCActiveWindowScene();
    if (!ws) return;
    NSUserDefaults *shared = LCQSSharedDefaults();
    BOOL firstSeen = [shared boolForKey:kLCSwitcherFirstHintKey];
    BOOL alwaysHint = [shared boolForKey:kLCSwitcherLaunchHintAlwaysKey];
    if (firstSeen && !alwaysHint) return;
    _didShowLaunchHint = YES;
    if (!firstSeen) {
        [shared setBool:YES forKey:kLCSwitcherFirstHintKey];
    }
    [self ensureOverlayWindowWithPreferredScene:ws];
    LCGuestSwitcherWindow *win = self.overlayWindow;
    if (!win || !self.switcherVC) return;
    if (win.hidden) {
        win.hidden = NO;
        win.alpha = 1.0;
    }
    NSString *msg = [NSString stringWithFormat:@"%@ · %@（点开 ⚙ 可改手势）",
                     LCQSLoc(@"lc.switcher.readyPrefix"),
                     LCNameForTriggerMode(gCachedTriggerMode)];
    [self.switcherVC showToastWithText:msg duration:2.6];
}

- (void)start {
    if (!gAppIconCache) {
        gAppIconCache = [NSCache new];
        gAppIconCache.countLimit = 48;
    }
    if (!gPrewarmQueue) {
        gPrewarmQueue = dispatch_queue_create("com.kdt.livecontainer.switcher.prewarm", DISPATCH_QUEUE_SERIAL);
    }
    LCRefreshSwitcherEnabledFlag();
    _diagLastVia = @"init";

    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserver:self selector:@selector(onSettingsOrAppActive) name:UIApplicationDidBecomeActiveNotification object:nil];
    [nc addObserver:self selector:@selector(onUserDefaultsChanged) name:NSUserDefaultsDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(onSceneActivated:) name:UISceneDidActivateNotification object:nil];
    [nc addObserver:self selector:@selector(onWindowDidBecomeVisibleOrKey:) name:UIWindowDidBecomeVisibleNotification object:nil];
    [nc addObserver:self selector:@selector(onWindowDidBecomeVisibleOrKey:) name:UIWindowDidBecomeKeyNotification object:nil];

    [self prewarmAssetsInBackground];
    [self writeDiagSnapshotAsyncIfNeeded];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self attachGestureRecognizerToAllWindows];
        if (LCActiveWindowScene()) {
            [self ensureOverlayWindowWithPreferredScene:nil];
        }
        [self applyStartVisiblePreferenceIfNeeded];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.95 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self attachGestureRecognizerToAllWindows];
        if (LCActiveWindowScene()) {
            [self ensureOverlayWindowWithPreferredScene:nil];
        }
        [self applyStartVisiblePreferenceIfNeeded];
        [self showReadyHintIfNeeded];
    });
}

// Gesture-only mode: reuse the proven multi-touch state machine without
// creating LCQuickSwitcher's own overlay window or ball.
- (void)startForHostBridge {
    if (!gAppIconCache) {
        gAppIconCache = [NSCache new];
        gAppIconCache.countLimit = 48;
    }
    if (!gPrewarmQueue) {
        gPrewarmQueue = dispatch_queue_create("com.kdt.livecontainer.switcher.prewarm", DISPATCH_QUEUE_SERIAL);
    }
    // Align the gesture engine's default with the settings page (combined mode)
    NSUserDefaults *shared = LCQSSharedDefaults();
    if (shared && [shared objectForKey:kLCSwitcherTriggerModeKey] == nil) {
        [shared setInteger:LCGuestSwitcherTriggerModeBoth forKey:kLCSwitcherTriggerModeKey];
        [shared synchronize];
    }
    LCRefreshSwitcherEnabledFlag();
    gCachedEnabled = YES;
    _diagLastVia = @"fm-bridge";

    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserver:self selector:@selector(onSettingsOrAppActive) name:UIApplicationDidBecomeActiveNotification object:nil];
    [nc addObserver:self selector:@selector(onUserDefaultsChanged) name:NSUserDefaultsDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(onSceneActivated:) name:UISceneDidActivateNotification object:nil];
    [nc addObserver:self selector:@selector(onWindowDidBecomeVisibleOrKey:) name:UIWindowDidBecomeVisibleNotification object:nil];
    [nc addObserver:self selector:@selector(onWindowDidBecomeVisibleOrKey:) name:UIWindowDidBecomeKeyNotification object:nil];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self attachGestureRecognizerToAllWindows];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.95 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self attachGestureRecognizerToAllWindows];
    });
    // LC's home UI can finish its first window setup after both early passes
    // (cold start, add-on tabs), so hook once more before reporting diagnostics.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self attachGestureRecognizerToAllWindows];
    });
    [self scheduleGestureSummaries];
    FMDiag(FMDiagConfig, @"diag-config",
           [NSString stringWithFormat:@"mode=%ld enabled=%d needsMulti=%d live=%d bridge=%d",
            (long)gCachedTriggerMode, gCachedEnabled ? 1 : 0, LCTriggerNeedsMultiTouch() ? 1 : 0,
            ([NSUserDefaults respondsToSelector:NSSelectorFromString(@"isLiveProcess")] ?
                ((BOOL(*)(id,SEL))objc_msgSend)(NSUserDefaults.class,
                 NSSelectorFromString(@"isLiveProcess")) ? 1 : 0 : -1),
            gHostGestureHandler ? 1 : 0]);
}

- (void)applyStartVisiblePreferenceIfNeeded {
    if (gHostGestureHandler || _didApplyInitialVisibility) return;
    if (!LCRefreshSwitcherEnabledFlag() || !LCShouldStartSwitcherVisible()) return;
    UIWindowScene *ws = LCActiveWindowScene();
    if (!ws) return;
    _didApplyInitialVisibility = YES;
    [self ensureOverlayWindowWithPreferredScene:ws];
    if (self.switcherVC && !self.switcherVC.isBallVisible) {
        [self.switcherVC showBallAnimated:YES showHint:NO fromRightEdge:NO suggestedCenterY:0.0];
    }
}

- (void)onUserDefaultsChanged {
    BOOL prevEnabled = gCachedEnabled;
    LCGuestSwitcherTriggerMode prevMode = gCachedTriggerMode;
    BOOL enabled = LCRefreshSwitcherEnabledFlag();
    if (prevEnabled == enabled && prevMode == gCachedTriggerMode) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!enabled && self.switcherVC.isBallVisible) {
            [self.switcherVC hideBallAnimated:NO];
        } else if (enabled) {
            [self applyStartVisiblePreferenceIfNeeded];
        }
    });
}

- (void)onSettingsOrAppActive {
    BOOL enabled = LCRefreshSwitcherEnabledFlag();
    dispatch_async(dispatch_get_main_queue(), ^{
        [self attachGestureRecognizerToAllWindows];
        if (!enabled && self.switcherVC.isBallVisible) {
            [self.switcherVC hideBallAnimated:NO];
        } else if (enabled) {
            [self applyStartVisiblePreferenceIfNeeded];
        }
    });
}

- (void)onSceneActivated:(NSNotification *)note {
    UIWindowScene *ws = [note.object isKindOfClass:UIWindowScene.class] ? (UIWindowScene *)note.object : LCActiveWindowScene();
    dispatch_async(dispatch_get_main_queue(), ^{
        [self attachGestureRecognizerToAllWindows];
        if (ws) [self ensureOverlayWindowWithPreferredScene:ws];
        [self applyStartVisiblePreferenceIfNeeded];
        [self showReadyHintIfNeeded];
        if (self.overlayWindow && ws && self.overlayWindow.windowScene != ws) {
            self.overlayWindow.windowScene = ws;
            CGRect b = ws.coordinateSpace.bounds;
            if (!CGRectIsEmpty(b)) {
                self.overlayWindow.frame = b;
            }
            if (!self.overlayWindow.hidden && self.switcherVC.isBallVisible) {
                [self.switcherVC applySavedBallPositionAnimated:NO];
            }
        }
    });
}

- (void)onWindowDidBecomeVisibleOrKey:(NSNotification *)note {
    UIWindow *win = [note.object isKindOfClass:UIWindow.class] ? (UIWindow *)note.object : nil;
    if (win && !objc_getAssociatedObject(win, kLCWindowHookStateKey)) {
        [self attachGestureRecognizerToWindow:win];
    }
}

- (void)attachGestureRecognizerToAllWindows {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        for (UIWindow *win in ws.windows) {
            if (!objc_getAssociatedObject(win, kLCWindowHookStateKey)) {
                [self attachGestureRecognizerToWindow:win];
            }
        }
    }
}

// Passive right-edge hold: the window's UILongPressGestureRecognizer can be absent
// (a Guest window created after the attach passes) or silently fail over scroll
// views, which leaves the hold channel reporting nothing at all. Detect the same
// gesture from the raw touch stream instead, the way the edge swipe already does.
// `allTouches` is intentionally absent: the caller holds it as an NSSet, and this
// detector only needs the active touches plus the cancellation flag.
- (void)observeRightEdgeHoldWithWindow:(UIWindow *)window
                         activeTouches:(NSArray<UITouch *> *)active
                          anyCancelled:(BOOL)anyCancelled
                                   now:(CFTimeInterval)now {
    if (!LCTriggerAllowsEdgeHold()) {
        _holdTouch = nil; _holdFired = NO;
        return;
    }
    // Only the bead itself (and the switcher's own window) is reserved: skipping
    // every plugin-overlay window made the right-edge band unreachable, because the
    // full-screen overlay receives those touches first.
    BOOL switcherWin = [window isKindOfClass:LCGuestSwitcherWindow.class];
    if (switcherWin) {
        if (_holdTouch) FMDiag(FMDiagHold, @"diag-hold", @"abort=switcher-window");
        _holdTouch = nil; _holdFired = NO;
        return;
    }
    // 40pt was unreachable in practice: presses at x=342 (48pt from the edge) fell
    // outside it, while the bead itself occupies the outermost points.
    CGFloat edge = window.bounds.size.width - 72.0;

    if (!_holdTouch) {
        if (active.count != 1 || anyCancelled) return;
        UITouch *t = active.firstObject;
        if (t.phase != UITouchPhaseBegan) return;
        CGPoint p = LCScreenPointForTouch(t);
        if (FMPointHitsBead(p)) return;   // a press on the bead itself means "open settings"
        if (p.x < edge) {
            // Record the first near-but-outside press per burst only, so the log
            // shows where the finger actually landed without flooding on every tap.
            return;
        }
        _holdTouch = t;
        _holdStartPos = p;
        _holdDownTime = now;
        _holdFired = NO;
        _diagHoldArmed = YES;
        _diagHoldMovedAbort = NO;
        return;
    }

    if (anyCancelled) {
        FMDiag(FMDiagHold, @"diag-hold",
               [NSString stringWithFormat:@"abort=cancelled held=%.2fs", now - _holdDownTime]);
        _holdTouch = nil; _holdFired = NO; _diagHoldMovedAbort = YES;
        return;
    }
    if (_holdTouch.phase == UITouchPhaseEnded || _holdTouch.phase == UITouchPhaseCancelled ||
        ![active containsObject:_holdTouch]) {
        _holdTouch = nil; _holdFired = NO;
        return;
    }
    if (_holdFired) return;
    CGPoint p = LCScreenPointForTouch(_holdTouch);
    if (FMPointHitsBead(p)) {
        FMDiag(FMDiagHold, @"diag-hold", [NSString stringWithFormat:@"abort=drifted-onto-bead x=%.0f", p.x]);
        _holdTouch = nil; _holdFired = NO; _diagHoldMovedAbort = YES;
        return;
    }
    if (fabs(p.x - _holdStartPos.x) > 40.0 || fabs(p.y - _holdStartPos.y) > 40.0) {
        FMDiag(FMDiagHold, @"diag-hold",
               [NSString stringWithFormat:@"abort=moved dx=%.0f dy=%.0f held=%.2fs",
                p.x - _holdStartPos.x, p.y - _holdStartPos.y, now - _holdDownTime]);
        _holdTouch = nil; _holdFired = NO; _diagHoldMovedAbort = YES;
        return;
    }
    if (now - _holdDownTime < 0.8) return;
    _holdFired = YES;
    _diagHoldFired++;
    _diagLastVia = @"edgeHoldPassive";
    FMDiag(FMDiagHold, @"diag-hold",
           [NSString stringWithFormat:@"fire=passive held=%.2fs x=%.0f", now - _holdDownTime, p.x]);
    if (![self claimHoldToggle]) return;
    [self triggerToggleFromWindow:window fromRightEdge:YES suggestedCenterY:p.y];
}

- (void)attachGestureRecognizerToWindow:(UIWindow *)win {
    if (!win) return;
    if (objc_getAssociatedObject(win, kLCWindowHookStateKey)) return;

    if (LCIsKeyboardOrInternalSystemWindow(win) || [win isKindOfClass:LCGuestSwitcherWindow.class]) {
        FMDiag(FMDiagAttach, @"diag-attach",
               [NSString stringWithFormat:@"skip=system-window win=%@ lvl=%ld",
                NSStringFromClass(win.class), (long)win.windowLevel]);
        objc_setAssociatedObject(win, kLCWindowHookStateKey, @(-1), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }

    if (!win.multipleTouchEnabled) {
        win.multipleTouchEnabled = YES;
    }

    if (objc_getAssociatedObject(win, kLCSwitcherTapGRKey) == nil) {
        LCPassiveTwoFingerDoubleTapGR *tap = [[LCPassiveTwoFingerDoubleTapGR alloc] initWithTarget:self action:@selector(handleWindowTwoFingerDoubleTap:)];
        tap.numberOfTouchesRequired = 2;
        tap.numberOfTapsRequired = 2;
        tap.cancelsTouchesInView = NO;
        tap.delaysTouchesBegan = NO;
        tap.delaysTouchesEnded = NO;
        tap.delegate = self;
        [win addGestureRecognizer:tap];
        objc_setAssociatedObject(win, kLCSwitcherTapGRKey, tap, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        _diagAttachedWindowCount++;
    }

    if (objc_getAssociatedObject(win, kLCSwitcherEdgeGRKey) == nil) {
        LCPassiveRightEdgePanGR *edgePan = [[LCPassiveRightEdgePanGR alloc] initWithTarget:self action:@selector(handleWindowRightEdgePan:)];
        edgePan.edges = UIRectEdgeRight;
        edgePan.minimumNumberOfTouches = 1;
        edgePan.maximumNumberOfTouches = 1;
        edgePan.cancelsTouchesInView = NO;
        edgePan.delaysTouchesBegan = NO;
        edgePan.delaysTouchesEnded = NO;
        edgePan.delegate = self;
        [win addGestureRecognizer:edgePan];
        objc_setAssociatedObject(win, kLCSwitcherEdgeGRKey, edgePan, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    if (objc_getAssociatedObject(win, kLCSwitcherEdgeHoldGRKey) == nil) {
        LCPassiveRightEdgeHoldGR *edgeHold = [[LCPassiveRightEdgeHoldGR alloc] initWithTarget:self action:@selector(handleWindowRightEdgeHold:)];
        edgeHold.numberOfTouchesRequired = 1;
        edgeHold.minimumPressDuration = 0.8;
        // 24pt was too tight over scrollable content: a thumb that drifts while
        // holding gets converted into a scroll, the recognizer is cancelled and
        // the channel dies before Began. 40pt still reads as "hold still".
        edgeHold.allowableMovement = 40.0;
        edgeHold.cancelsTouchesInView = NO;
        edgeHold.delaysTouchesBegan = NO;
        edgeHold.delaysTouchesEnded = NO;
        edgeHold.delegate = self;
        [win addGestureRecognizer:edgeHold];
        objc_setAssociatedObject(win, kLCSwitcherEdgeHoldGRKey, edgeHold, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    objc_setAssociatedObject(win, kLCWindowHookStateKey, @(1), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    // Without this, "the hold recognizer never reported anything" cannot be told
    // apart from "it was never attached to this window" - a Guest window created
    // after the refresh passes would silently have no recognizers at all.
    FMDiag(FMDiagAttach, @"diag-attach",
           [NSString stringWithFormat:@"ok win=%@ lvl=%ld gr=tap+edgePan+edgeHold multi=%d scenes=%lu",
            NSStringFromClass(win.class), (long)win.windowLevel, win.multipleTouchEnabled ? 1 : 0,
            (unsigned long)UIApplication.sharedApplication.connectedScenes.count]);
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRequireFailureOfGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return NO;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return NO;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    if (!gCachedEnabled) return NO;
    if ([gestureRecognizer isKindOfClass:LCPassiveRightEdgePanGR.class]) {
        return LCTriggerAllowsEdgeSwipe();
    }
    if ([gestureRecognizer isKindOfClass:LCPassiveTwoFingerDoubleTapGR.class]) {
        return LCTriggerAllowsTwoFingerDoubleTap();
    }
    if ([gestureRecognizer isKindOfClass:LCPassiveRightEdgeHoldGR.class]) {
        // Always allowed to begin; the handler applies the mode gate so the
        // rejection reason can be logged instead of silently swallowing it.
        return YES;
    }
    return NO;
}

- (void)handleWindowRightEdgeHold:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) {
        if (gr.state == UIGestureRecognizerStateCancelled || gr.state == UIGestureRecognizerStateFailed) {
            CGPoint p0 = [gr locationInView:gr.view];
            FMDiag(FMDiagHold, @"diag-hold",
                   [NSString stringWithFormat:@"gr=%@ x=%.0f w=%.0f",
                    gr.state == UIGestureRecognizerStateCancelled ? @"cancelled" : @"failed",
                    p0.x, gr.view.bounds.size.width]);
        }
        return;
    }
    // Same visibility toggle as the other trigger styles, so the hold is a
    // regular mode choice (and part of combined) rather than an always-on
    // extra channel. It is the only style that needs no multi-touch delivery.
    NSString *reject = nil;
    if (!LCTriggerAllowsEdgeHold()) reject = @"mode";
    UIWindow *win = [gr.view isKindOfClass:UIWindow.class] ? (UIWindow *)gr.view : nil;
    // Long-press inside the bead / switcher overlay already means "open settings",
    // so never duplicate it as a visibility toggle.
    CGPoint loc0 = [gr locationInView:gr.view];
    CGPoint screen0 = [gr.view convertPoint:loc0 toCoordinateSpace:UIScreen.mainScreen.coordinateSpace];
    if (!reject && FMPointHitsBead(screen0)) reject = @"on-bead";
    if (!reject && win && [win isKindOfClass:LCGuestSwitcherWindow.class]) reject = @"switcher-window";
    CGPoint loc = loc0;
    CGFloat width = gr.view.bounds.size.width;
    if (!reject && width > 0 && loc.x < width - 32.0) reject = @"outside-band";
    if (reject) {
        FMDiag(FMDiagHold, @"diag-hold",
               [NSString stringWithFormat:@"gr-began reject=%@ x=%.0f w=%.0f mode=%ld",
                reject, loc.x, width, (long)gCachedTriggerMode]);
        return;
    }
    _diagLastVia = @"edgeHoldGR";
    _diagHoldFired++;
    FMDiag(FMDiagHold, @"diag-hold", [NSString stringWithFormat:@"fire=gr x=%.0f y=%.0f", loc.x, loc.y]);
    if (![self claimHoldToggle]) {
        FMDiag(FMDiagHold, @"diag-hold", @"gr-deduped");
        return;
    }
    [self triggerToggleFromWindow:win fromRightEdge:YES suggestedCenterY:loc.y];
}

- (void)handleWindowTwoFingerDoubleTap:(UITapGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateRecognized) return;
    if (!LCTriggerAllowsTwoFingerDoubleTap()) return;
    _diagLastVia = @"tapGR";
    _diagTapFired++;
    FMDiag(FMDiagTap, @"diag-tap", @"fire=tapGR");
    if (_diagMaxTouchesSeen < 2) _diagMaxTouchesSeen = 2;
    UIWindow *win = [gr.view isKindOfClass:UIWindow.class] ? (UIWindow *)gr.view : nil;
    [self triggerToggleFromWindow:win fromRightEdge:NO suggestedCenterY:0.0];
}

// The right-edge swipe has two independent detectors that both see the same
// physical swipe: the passive state machine fed by sendEvent: and the window's
// UIScreenEdgePanGestureRecognizer. Observed gap is ~0.05s, which the general
// 0.45s debounce absorbs, but any slower second detector produced hide+show =
// "it buzzed twice and nothing changed". Both channels now share one dedicated
// 1.2s window because they describe one gesture, not two.
- (BOOL)claimEdgeSwipeToggle {
    CFTimeInterval now = CACurrentMediaTime();
    if (_lastEdgeSwipeToggle > 0 && now - _lastEdgeSwipeToggle < 1.2) {
        FMDiag(FMDiagSwipe, @"diag-swipe",
               [NSString stringWithFormat:@"deduped gap=%.2fs", now - _lastEdgeSwipeToggle]);
        return NO;
    }
    _lastEdgeSwipeToggle = now;
    return YES;
}

// Same reasoning as the edge swipe: the window's long-press recognizer and the
// passive touch-stream detector describe one physical hold, so they must not each
// toggle once (that reads as "it buzzed but the bead never moved").
- (BOOL)claimHoldToggle {
    CFTimeInterval now = CACurrentMediaTime();
    if (_lastHoldToggle > 0 && now - _lastHoldToggle < 1.2) {
        FMDiag(FMDiagHold, @"diag-hold",
               [NSString stringWithFormat:@"deduped gap=%.2fs", now - _lastHoldToggle]);
        return NO;
    }
    _lastHoldToggle = now;
    return YES;
}

- (void)handleWindowRightEdgePan:(UIScreenEdgePanGestureRecognizer *)gr {
    if (!LCTriggerAllowsEdgeSwipe()) return;
    if (gr.state != UIGestureRecognizerStateBegan && gr.state != UIGestureRecognizerStateChanged) return;
    UIWindow *win = [gr.view isKindOfClass:UIWindow.class] ? (UIWindow *)gr.view : nil;
    UIView *coordView = win ?: gr.view;
    CGPoint tx = [gr translationInView:coordView];
    if (tx.x <= -24.0 && fabs(tx.x) > fabs(tx.y) * 1.1) {
        CGPoint loc = [gr locationInView:coordView];
        CGFloat swipeY = loc.y;
        if (win && win.windowScene) {
            CGRect sb = win.windowScene.coordinateSpace.bounds;
            CGPoint sp = [win convertPoint:loc toCoordinateSpace:win.windowScene.coordinateSpace];
            swipeY = sp.y - sb.origin.y;
        }
        gr.enabled = NO;
        gr.enabled = YES;
        _diagLastVia = @"edgeSwipeGR";
        _diagSwipeFired++;
        FMDiag(FMDiagSwipe, @"diag-swipe",
               [NSString stringWithFormat:@"fire=gr dx=%.0f y=%.0f win=%@", tx.x, swipeY,
                win ? NSStringFromClass(win.class) : NSStringFromClass(coordView.class)]);
        if (![self claimEdgeSwipeToggle]) {
            FMDiag(FMDiagSwipe, @"diag-swipe", @"deduped");
            return;
        }
        [self triggerToggleFromWindow:win fromRightEdge:YES suggestedCenterY:swipeY];
    }
}

- (void)ensureOverlayWindowWithPreferredScene:(nullable UIWindowScene *)preferredScene {
    if (gHostGestureHandler) return;
    UIWindowScene *ws = preferredScene ?: LCActiveWindowScene();
    if (!ws) {
        for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
            if ([s isKindOfClass:UIWindowScene.class]) {
                ws = (UIWindowScene *)s;
                break;
            }
        }
    }
    if (self.overlayWindow) {
        if (ws && self.overlayWindow.windowScene != ws) {
            self.overlayWindow.windowScene = ws;
        }
        CGRect bounds = ws ? ws.coordinateSpace.bounds : UIScreen.mainScreen.bounds;
        if (!CGRectIsEmpty(bounds) && !CGRectEqualToRect(self.overlayWindow.frame, bounds)) {
            self.overlayWindow.frame = bounds;
        }
        return;
    }

    LCGuestSwitcherViewController *vc = [LCGuestSwitcherViewController new];
    LCGuestSwitcherWindow *win = nil;
    if (ws) {
        win = [[LCGuestSwitcherWindow alloc] initWithWindowScene:ws];
        CGRect bounds = ws.coordinateSpace.bounds;
        if (!CGRectIsEmpty(bounds)) {
            win.frame = bounds;
        }
    } else {
        win = [[LCGuestSwitcherWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    }
    win.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    win.multipleTouchEnabled = YES;
    win.rootViewController = vc;
    win.switcherVC = vc;
    vc.hostWindow = win;
    win.backgroundColor = UIColor.clearColor;
    win.windowLevel = UIWindowLevelAlert + 40;
    win.hidden = YES;

    [vc loadViewIfNeeded];
    if (!vc.view.superview) {
        vc.view.frame = win.bounds;
        vc.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [win addSubview:vc.view];
    }
    if (gCachedHostIcon) {
        [vc applyHostIconIfReady:gCachedHostIcon];
    }

    self.switcherVC = vc;
    self.overlayWindow = win;
    objc_setAssociatedObject(win, kLCWindowHookStateKey, @(-1), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (void)triggerToggleFromWindow:(nullable UIWindow *)sourceWindow fromRightEdge:(BOOL)fromRightEdge suggestedCenterY:(CGFloat)suggestedY {
    if (!gCachedEnabled && !gHostGestureHandler) return;
    CFTimeInterval now = CACurrentMediaTime();
    if ((now - _lastToggleTimestamp) < 0.45) {
        // A second channel firing the same gesture inside the debounce window is
        // the classic "it buzzed but nothing changed" cause, so record it.
        FMDiag(FMDiagRoute, @"diag-route",
               [NSString stringWithFormat:@"blocked=cooldown via=%@ gap=%.2fs",
                _diagLastVia ?: @"none", now - _lastToggleTimestamp]);
        return;
    }
    _lastToggleTimestamp = now;
    _completedTapCount = 0;
    _holdArmed = NO;
    _holdGeneration++;
    _threeActive = NO;
    _phase = LCGesturePhaseIdle;
    _t1 = nil;
    _t2 = nil;
    _t3 = nil;
    _t1Ended = NO;
    _t2Ended = NO;
    _t3Ended = NO;
    _diagTriggerCount++;

    if (gHostGestureHandler) {
        gHostGestureHandler(fromRightEdge, suggestedY);
        return;
    }
    [self ensureOverlayWindowWithPreferredScene:sourceWindow.windowScene];
    [self.switcherVC toggleBallVisibilityAnimated:YES fromRightEdge:fromRightEdge suggestedCenterY:suggestedY];
}

static CGPoint LCScreenPointForTouch(UITouch *touch) {
    UIWindow *w = touch.window;
    if (w && w.windowScene) {
        return [w convertPoint:[touch locationInView:w] toCoordinateSpace:w.windowScene.coordinateSpace];
    }
    return [touch locationInView:nil];
}

static CGRect LCCoordinateBoundsForWindow(UIWindow *window) {
    if (window.windowScene) {
        CGRect sb = window.windowScene.coordinateSpace.bounds;
        if (!CGRectIsEmpty(sb)) return sb;
    }
    if (!CGRectIsEmpty(window.bounds)) return window.bounds;
    return UIScreen.mainScreen.bounds;
}

static CGFloat LCDistanceBetweenPoints(CGPoint a, CGPoint b) {
    CGFloat dx = a.x - b.x;
    CGFloat dy = a.y - b.y;
    return hypot(dx, dy);
}

- (void)resetToCooldownOrIdleWithActiveCount:(NSUInteger)activeCount {
    _t1 = nil;
    _t2 = nil;
    _t1Ended = NO;
    _t2Ended = NO;
    _firstLiftTime = 0;
    _completedTapCount = 0;
    if (activeCount > 0) {
        _phase = LCGesturePhaseCooldownUntilAllLifted;
    } else {
        _phase = LCGesturePhaseIdle;
        _gestureWindow = nil;
    }
}

- (void)observeRightEdgeSwipeEvent:(UIEvent *)event fromWindow:(UIWindow *)window activeTouches:(NSArray<UITouch *> *)active allTouches:(NSSet<UITouch *> *)allTouches anyCancelled:(BOOL)anyCancelled now:(CFTimeInterval)now {
    if (_edgeWindow && _edgeWindow != window && _edgePhase != LCEdgeSwipePhaseIdle) {
        return;
    }

    if (anyCancelled || active.count > 1) {
        _edgeTouch = nil;
        if (active.count > 0) {
            _edgePhase = LCEdgeSwipePhaseCooldownUntilLift;
            _edgeWindow = window;
        } else {
            _edgePhase = LCEdgeSwipePhaseIdle;
            _edgeWindow = nil;
        }
        return;
    }

    CGRect winBounds = LCCoordinateBoundsForWindow(window);
    if (CGRectIsEmpty(winBounds)) return;

    CGFloat rightSafe = window.safeAreaInsets.right;
    BOOL isLandscape = winBounds.size.width > winBounds.size.height;
    CGFloat edgeZoneWidth = (isLandscape && rightSafe > 20.0)
        ? MAX(34.0, MIN(rightSafe + 12.0, 68.0))
        : 32.0;

    switch (_edgePhase) {
        case LCEdgeSwipePhaseCooldownUntilLift: {
            if (active.count == 0) {
                _edgePhase = LCEdgeSwipePhaseIdle;
                _edgeTouch = nil;
                _edgeWindow = nil;
            }
            break;
        }

        case LCEdgeSwipePhaseIdle: {
            if (active.count == 1) {
                UITouch *t = active.firstObject;
                if (t.phase == UITouchPhaseBegan) {
                    CGPoint pt = LCScreenPointForTouch(t);
                    CGFloat xInWin = pt.x - winBounds.origin.x;
                    CGFloat yInWin = pt.y - winBounds.origin.y;
                    if (xInWin >= (winBounds.size.width - edgeZoneWidth) &&
                        yInWin >= 16.0 &&
                        yInWin <= (winBounds.size.height - 16.0)) {
                        _edgeWindow = window;
                        _edgeTouch = t;
                        _edgeStartPos = pt;
                        _edgeStartTime = now;
                        _edgePhase = LCEdgeSwipePhaseTracking;
                    }
                }
            }
            break;
        }

        case LCEdgeSwipePhaseTracking: {
            UITouch *tracked = _edgeTouch;
            if (!tracked) {
                _edgePhase = (active.count > 0) ? LCEdgeSwipePhaseCooldownUntilLift : LCEdgeSwipePhaseIdle;
                if (_edgePhase == LCEdgeSwipePhaseIdle) _edgeWindow = nil;
                break;
            }

            if ((now - _edgeStartTime) > 0.70) {
                _edgeTouch = nil;
                _edgePhase = (active.count > 0) ? LCEdgeSwipePhaseCooldownUntilLift : LCEdgeSwipePhaseIdle;
                if (_edgePhase == LCEdgeSwipePhaseIdle) _edgeWindow = nil;
                break;
            }

            BOOL foundTracked = NO;
            for (UITouch *t in allTouches) {
                if (t != tracked) continue;
                foundTracked = YES;
                CGPoint pt = LCScreenPointForTouch(t);
                CGFloat dx = pt.x - _edgeStartPos.x;
                CGFloat dy = pt.y - _edgeStartPos.y;

                if (dx <= -26.0 && fabs(dx) > fabs(dy) * 1.1) {
                    CGFloat swipeY = pt.y - winBounds.origin.y;
                    _edgeTouch = nil;
                    _edgePhase = (t.phase == UITouchPhaseEnded) ? LCEdgeSwipePhaseIdle : LCEdgeSwipePhaseCooldownUntilLift;
                    if (_edgePhase == LCEdgeSwipePhaseIdle) _edgeWindow = nil;
                    __weak UIWindow *weakWin = window;
                    _diagSwipeFired++;
                    FMDiag(FMDiagSwipe, @"diag-swipe",
                           [NSString stringWithFormat:@"fire=passive dx=%.0f y=%.0f", dx, swipeY]);
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (![self claimEdgeSwipeToggle]) {
                            FMDiag(FMDiagSwipe, @"diag-swipe", @"deduped");
                            return;
                        }
                        [self triggerToggleFromWindow:weakWin fromRightEdge:YES suggestedCenterY:swipeY];
                    });
                    return;
                }

                if (dx > 16.0 || (fabs(dy) > 28.0 && dx > -12.0)) {
                    _edgeTouch = nil;
                    _edgePhase = (t.phase == UITouchPhaseEnded) ? LCEdgeSwipePhaseIdle : LCEdgeSwipePhaseCooldownUntilLift;
                    if (_edgePhase == LCEdgeSwipePhaseIdle) _edgeWindow = nil;
                    return;
                }

                if (t.phase == UITouchPhaseEnded || t.phase == UITouchPhaseCancelled) {
                    _edgeTouch = nil;
                    _edgePhase = LCEdgeSwipePhaseIdle;
                    _edgeWindow = nil;
                    return;
                }
            }

            if (!foundTracked && active.count == 0) {
                _edgeTouch = nil;
                _edgePhase = LCEdgeSwipePhaseIdle;
                _edgeWindow = nil;
            }
            break;
        }
    }
}

- (void)observeAppTouchesEvent:(UIEvent *)event {
    if (!gCachedEnabled || event.type != UIEventTypeTouches) {
        return;
    }
    UIWindow *targetWin = nil;
    for (UITouch *t in event.allTouches) {
        UIWindow *w = t.window;
        if (w) {
            NSNumber *state = objc_getAssociatedObject(w, kLCWindowHookStateKey);
            if (state && state.integerValue == -1) continue;
            if (!state) {
                [self attachGestureRecognizerToWindow:w];
                state = objc_getAssociatedObject(w, kLCWindowHookStateKey);
                if (state.integerValue == -1) continue;
            }
            targetWin = w;
            break;
        }
    }
    if (!targetWin) {
        for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
            if (![s isKindOfClass:UIWindowScene.class]) continue;
            for (UIWindow *w in ((UIWindowScene *)s).windows) {
                if (w.hidden) continue;
                NSNumber *state = objc_getAssociatedObject(w, kLCWindowHookStateKey);
                if (state && state.integerValue == -1) continue;
                if (!state) {
                    [self attachGestureRecognizerToWindow:w];
                    state = objc_getAssociatedObject(w, kLCWindowHookStateKey);
                    if (state.integerValue == -1) continue;
                }
                targetWin = w;
                if (w.isKeyWindow) break;
            }
            if (targetWin.isKeyWindow) break;
        }
    }
    if (!targetWin) {
        FMDiag(FMDiagRoute, @"diag-route",
               [NSString stringWithFormat:@"blocked=no-target-window touches=%lu",
                (unsigned long)event.allTouches.count]);
        return;
    }
    [self observeTouchesEvent:event fromWindow:targetWin viaSource:@"app"];
}

- (void)cancelPendingHold {
    if (_holdArmed) {
        _holdArmed = NO;
        _holdGeneration++;
    }
}

- (void)observeTwoFingerHoldWithWindow:(UIWindow *)window activeTouches:(NSArray<UITouch *> *)active anyCancelled:(BOOL)anyCancelled now:(CFTimeInterval)now {
    if (_gestureWindow && _gestureWindow != window && _phase != LCGesturePhaseIdle) {
        return;
    }
    if (anyCancelled || active.count > 2) {
        [self cancelPendingHold];
        [self resetToCooldownOrIdleWithActiveCount:active.count];
        return;
    }
    if (_phase == LCGesturePhaseCooldownUntilAllLifted) {
        if (active.count == 0) {
            _phase = LCGesturePhaseIdle;
            _gestureWindow = nil;
        }
        return;
    }
    if (active.count == 2) {
        UITouch *a = active[0];
        UITouch *b = active[1];
        if (!_holdArmed) {
            _gestureWindow = window;
            _t1 = a;
            _t2 = b;
            _t1StartPos = LCScreenPointForTouch(a);
            _t2StartPos = LCScreenPointForTouch(b);
            _chordStartTime = now;
            _holdArmed = YES;
            uint64_t gen = ++_holdGeneration;
            __weak typeof(self) weakSelf = self;
            __weak UIWindow *weakWin = window;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf || !strongSelf->_holdArmed || strongSelf->_holdGeneration != gen) return;
                strongSelf->_holdArmed = NO;
                strongSelf->_phase = LCGesturePhaseCooldownUntilAllLifted;
                [strongSelf triggerToggleFromWindow:weakWin fromRightEdge:NO suggestedCenterY:0.0];
            });
        } else {
            if ((a != _t1 && a != _t2) || (b != _t1 && b != _t2)) {
                [self cancelPendingHold];
                [self resetToCooldownOrIdleWithActiveCount:active.count];
                return;
            }
            CGPoint p1 = LCScreenPointForTouch(_t1);
            CGPoint p2 = LCScreenPointForTouch(_t2);
            if (LCDistanceBetweenPoints(p1, _t1StartPos) > 28.0 || LCDistanceBetweenPoints(p2, _t2StartPos) > 28.0) {
                [self cancelPendingHold];
                [self resetToCooldownOrIdleWithActiveCount:active.count];
            }
        }
    } else {
        [self cancelPendingHold];
        if (active.count == 0) {
            _phase = LCGesturePhaseIdle;
            _gestureWindow = nil;
        }
    }
}

- (void)observeThreeFingerTapWithWindow:(UIWindow *)window activeTouches:(NSArray<UITouch *> *)active allTouches:(NSSet<UITouch *> *)allTouches anyCancelled:(BOOL)anyCancelled now:(CFTimeInterval)now {
    if (anyCancelled || active.count > 3) {
        if (_threeActive) {
            FMDiag(FMDiagThree, @"diag-three",
                   [NSString stringWithFormat:@"abort=cancel-or-4th active=%lu cancelled=%d",
                    (unsigned long)active.count, anyCancelled ? 1 : 0]);
        }
        _threeActive = NO;
        [self resetToCooldownOrIdleWithActiveCount:active.count];
        return;
    }
    if (_phase == LCGesturePhaseCooldownUntilAllLifted) {
        if (active.count == 0) {
            _threeActive = NO;
            _phase = LCGesturePhaseIdle;
            _gestureWindow = nil;
        }
        return;
    }
    if (!_threeActive) {
        if (active.count == 1 && active[0].phase == UITouchPhaseBegan) {
            _firstFingerDownTime = now;
            _gestureWindow = window;
        } else if (active.count == 3 && (_firstFingerDownTime == 0 || (now - _firstFingerDownTime) <= 0.28)) {
            _gestureWindow = window;
            _threeActive = YES;
            _t1 = active[0]; _t2 = active[1]; _t3 = active[2];
            _t1StartPos = LCScreenPointForTouch(_t1);
            _t2StartPos = LCScreenPointForTouch(_t2);
            _t3StartPos = LCScreenPointForTouch(_t3);
            _t1Ended = NO; _t2Ended = NO; _t3Ended = NO;
            _chordStartTime = now;
        } else if (active.count == 0) {
            _firstFingerDownTime = 0;
            _gestureWindow = nil;
        }
        return;
    }

    if ((now - _chordStartTime) > 0.48) {
        _threeActive = NO;
        [self resetToCooldownOrIdleWithActiveCount:active.count];
        return;
    }
    for (UITouch *t in allTouches) {
        CGPoint pt = LCScreenPointForTouch(t);
        if (t == _t1) {
            if (LCDistanceBetweenPoints(pt, _t1StartPos) > 60.0) { _threeActive = NO; [self resetToCooldownOrIdleWithActiveCount:active.count]; return; }
            if (t.phase == UITouchPhaseEnded) _t1Ended = YES;
        } else if (t == _t2) {
            if (LCDistanceBetweenPoints(pt, _t2StartPos) > 60.0) { _threeActive = NO; [self resetToCooldownOrIdleWithActiveCount:active.count]; return; }
            if (t.phase == UITouchPhaseEnded) _t2Ended = YES;
        } else if (t == _t3) {
            if (LCDistanceBetweenPoints(pt, _t3StartPos) > 60.0) { _threeActive = NO; [self resetToCooldownOrIdleWithActiveCount:active.count]; return; }
            if (t.phase == UITouchPhaseEnded) _t3Ended = YES;
        }
    }
    if (_t1Ended && _t2Ended && _t3Ended && active.count == 0) {
        _diagThreeFired++;
        FMDiag(FMDiagThree, @"diag-three", @"fire=threeFingerTap");
        _threeActive = NO;
        _firstFingerDownTime = 0;
        _t1 = nil; _t2 = nil; _t3 = nil;
        // A three-finger tap completed: drop any half-counted double-tap so a
        // quick two-finger tap right after cannot be mistaken for its second half.
        _completedTapCount = 0;
        _phase = LCGesturePhaseIdle;
        __weak UIWindow *weakWin = window;
        dispatch_async(dispatch_get_main_queue(), ^{
            [self triggerToggleFromWindow:weakWin fromRightEdge:NO suggestedCenterY:0.0];
        });
    }
}

- (void)observeTouchesEvent:(UIEvent *)event fromWindow:(UIWindow *)window viaSource:(NSString *)viaSource {
    if (!gCachedEnabled || event.type != UIEventTypeTouches || !window) return;

    NSSet<UITouch *> *allTouches = event.allTouches;
    if (allTouches.count == 0) {
        allTouches = [event touchesForWindow:window];
    }
    if (allTouches.count == 0) return;

    CFTimeInterval now = CACurrentMediaTime();
    NSMutableArray<UITouch *> *active = [NSMutableArray arrayWithCapacity:3];
    BOOL anyCancelled = NO;

    for (UITouch *touch in allTouches) {
        switch (touch.phase) {
            case UITouchPhaseBegan:
            case UITouchPhaseMoved:
            case UITouchPhaseStationary:
                [active addObject:touch];
                break;
            case UITouchPhaseCancelled:
                anyCancelled = YES;
                break;
            case UITouchPhaseEnded:
            default:
                break;
        }
    }

    // Full burst record: how many fingers, how long, how far right the finger went,
    // and which window received it. This is what answers "did the touch even arrive"
    // versus "it arrived but no channel recognised it".
    if (active.count > _diagBurstMax) _diagBurstMax = active.count;
    if (active.count > 0) {
        if (_diagBurstStart == 0) {
            // UIKit drops a second finger when the hit-test view reports
            // multipleTouchEnabled == NO. The UIView getter swizzle only covers views
            // that inherit that getter, so also force it along the chain that actually
            // received the first finger, and record what was there.
            UIView *hit = active.firstObject.view;
            _diagBurstHitName = hit ? NSStringFromClass(hit.class) : @"nil";
            _diagBurstHitMT = hit ? hit.multipleTouchEnabled : NO;
            for (UIView *v = hit; v && _diagForcedViews < 400; v = v.superview) {
                // The plugin's own views are always safe to open up: their class
                // names fall outside LCIsSafeMultiTouchContainerView's control
                // exclusions, which is exactly where the second finger was lost.
                BOOL ours = [NSStringFromClass(v.class) hasPrefix:@"FM"];
                if (!v.multipleTouchEnabled && (ours || LCIsSafeMultiTouchContainerView(v))) {
                    v.multipleTouchEnabled = YES;
                    _diagForcedViews++;
                }
                if (v == window) break;
            }
            _diagBurstStart = now;
        }
        if (!_diagBurstWinName) _diagBurstWinName = NSStringFromClass(window.class);
        _diagBurstEvents++;
        for (UITouch *t in active) {
            CGPoint p = LCScreenPointForTouch(t);
            if (p.x > _diagBurstMaxX) _diagBurstMaxX = p.x;
            if (p.y > _diagBurstMaxY) _diagBurstMaxY = p.y;
        }
    }
    if (active.count == 0 && _diagBurstMax > 0) {
        NSNumber *hookState = objc_getAssociatedObject(window, kLCWindowHookStateKey);
        _diagBurstLogged++;
        // Only noteworthy bursts: a plain single-finger tap carries no information and
        // made up 62 of 368 lines in one session.
        BOOL notable = _diagBurstMax >= 2 || anyCancelled ||
                       (_diagBurstStart > 0 && (now - _diagBurstStart) >= 0.4);
        if (notable) FMDiag(FMDiagBurst, @"diag-burst",
               [NSString stringWithFormat:@"#%lu fingers=%lu ms=%.0f maxX=%.0f events=%lu win=%@ hit=%@/mt%d hook=%@ via=%@ cancelled=%d",
                (unsigned long)_diagBurstLogged, (unsigned long)_diagBurstMax,
                _diagBurstStart > 0 ? (now - _diagBurstStart) * 1000.0 : 0.0,
                _diagBurstMaxX, (unsigned long)_diagBurstEvents,
                _diagBurstWinName ?: NSStringFromClass(window.class),
                _diagBurstHitName ?: @"-", _diagBurstHitMT ? 1 : 0,
                hookState ? (hookState.integerValue == 1 ? @"on" : @"off") : @"none",
                viaSource, anyCancelled ? 1 : 0]);
        _diagBurstMax = 0; _diagBurstStart = 0; _diagBurstMaxX = 0; _diagBurstMaxY = 0;
        _diagBurstEvents = 0; _diagBurstWinName = nil;
    } else if (active.count == 0) {
        _diagBurstStart = 0; _diagBurstMaxX = 0; _diagBurstMaxY = 0; _diagBurstEvents = 0;
    }

    if (active.count > _diagMaxTouchesSeen) {
        _diagMaxTouchesSeen = active.count;
    }
    // One-shot proof that multi-touch delivery works in this app/window at all.
    // Absent in a guest log = the second finger never reached us (delivery
    // problem, not recognition); present but no toggle = recognition problem.
    if (!_diagMultiTouchLogged && active.count >= 2) {
        _diagMultiTouchLogged = YES;
        [LCOrbitLog appendEvent:@"gesture-multitouch-ok"
                         details:[NSString stringWithFormat:@"count=%lu via=%@ win=%@",
                                  (unsigned long)active.count, viaSource,
                                  NSStringFromClass(window.class)]
                            kind:@"runtime"];
    }
    _diagLastVia = viaSource;

    if (LCTriggerAllowsEdgeSwipe()) {
        [self observeRightEdgeSwipeEvent:event fromWindow:window activeTouches:active allTouches:allTouches anyCancelled:anyCancelled now:now];
    }

    // Runs on the raw touch stream, so it keeps working even when this window has
    // no long-press recognizer attached.
    [self observeRightEdgeHoldWithWindow:window activeTouches:active
                          anyCancelled:anyCancelled now:now];

    if (LCTriggerAllowsTwoFingerHold()) {
        [self observeTwoFingerHoldWithWindow:window activeTouches:active anyCancelled:anyCancelled now:now];
        return;
    }

    if (LCTriggerAllowsThreeFingerTap()) {
        [self observeThreeFingerTapWithWindow:window activeTouches:active allTouches:allTouches anyCancelled:anyCancelled now:now];
        // Exclusive three-finger mode stops here, exactly like before.
        if (!LCTriggerAllowsTwoFingerDoubleTap()) return;
        // Combined mode: the two machines share _t1/_t2/_phase, so while a
        // three-finger chord owns this gesture the double-tap machine must
        // not run (its >2-touch reset would wipe the chord tracker).
        if (active.count >= 3 || _threeActive) return;
    }

    if (!LCTriggerAllowsTwoFingerDoubleTap()) {
        return;
    }

    if (_gestureWindow && _gestureWindow != window && _phase != LCGesturePhaseIdle && _phase != LCGesturePhaseWaitingSecondTap) {
        return;
    }

    if (anyCancelled || active.count > 2) {
        [self resetToCooldownOrIdleWithActiveCount:active.count];
        return;
    }

    if (_phase == LCGesturePhaseWaitingSecondTap && (now - _firstTapEndTime) > 0.58) {
        _completedTapCount = 0;
        _phase = LCGesturePhaseIdle;
        _gestureWindow = nil;
    }

    switch (_phase) {
        case LCGesturePhaseCooldownUntilAllLifted: {
            if (active.count == 0) {
                _completedTapCount = 0;
                _phase = LCGesturePhaseIdle;
                _gestureWindow = nil;
            }
            break;
        }

        case LCGesturePhaseIdle:
        case LCGesturePhaseWaitingSecondTap: {
            if (active.count == 1) {
                UITouch *t1 = active.firstObject;
                if (t1.phase == UITouchPhaseBegan) {
                    _gestureWindow = window;
                    _t1 = t1;
                    _t1StartPos = LCScreenPointForTouch(t1);
                    _t2 = nil;
                    _t1Ended = NO;
                    _t2Ended = NO;
                    _firstLiftTime = 0;
                    _firstFingerDownTime = now;
                    _phase = LCGesturePhaseWaitingSecondFinger;
                }
            } else if (active.count == 2) {
                UITouch *t1 = active[0];
                UITouch *t2 = active[1];
                if (t1.phase == UITouchPhaseBegan || t2.phase == UITouchPhaseBegan) {
                    _gestureWindow = window;
                    _t1 = t1;
                    _t2 = t2;
                    _t1StartPos = LCScreenPointForTouch(t1);
                    _t2StartPos = LCScreenPointForTouch(t2);
                    _t1Ended = NO;
                    _t2Ended = NO;
                    _firstLiftTime = 0;
                    _chordStartTime = now;
                    _phase = LCGesturePhaseChordActive;
                }
            }
            break;
        }

        case LCGesturePhaseWaitingSecondFinger: {
            UITouch *t1 = _t1;
            if (!t1) {
                [self resetToCooldownOrIdleWithActiveCount:active.count];
                break;
            }
            if ((now - _firstFingerDownTime) > 0.28) {
                [self resetToCooldownOrIdleWithActiveCount:active.count];
                break;
            }
            if (active.count == 2) {
                UITouch *a = active[0];
                UITouch *b = active[1];
                UITouch *t2 = (a == t1) ? b : ((b == t1) ? a : nil);
                if (!t2 || LCDistanceBetweenPoints(LCScreenPointForTouch(t1), _t1StartPos) > 68.0) {
                    [self resetToCooldownOrIdleWithActiveCount:active.count];
                    break;
                }
                _t2 = t2;
                _t2StartPos = LCScreenPointForTouch(t2);
                _t1Ended = NO;
                _t2Ended = NO;
                _firstLiftTime = 0;
                _chordStartTime = _firstFingerDownTime;
                _phase = LCGesturePhaseChordActive;
            } else if (active.count == 0) {
                [self resetToCooldownOrIdleWithActiveCount:0];
            } else if (active.count == 1) {
                if (LCDistanceBetweenPoints(LCScreenPointForTouch(active[0]), _t1StartPos) > 68.0) {
                    [self resetToCooldownOrIdleWithActiveCount:active.count];
                }
            }
            break;
        }

        case LCGesturePhaseChordActive: {
            if ((now - _chordStartTime) > 0.48) {
                [self resetToCooldownOrIdleWithActiveCount:active.count];
                break;
            }
            if (_firstLiftTime > 0 && (now - _firstLiftTime) > 0.25) {
                FMDiag(FMDiagTap, @"diag-tap",
                       [NSString stringWithFormat:@"abort=lift-gap ms=%.0f", (now - _firstLiftTime) * 1000.0]);
                [self resetToCooldownOrIdleWithActiveCount:active.count];
                break;
            }

            UITouch *t1 = _t1;
            UITouch *t2 = _t2;
            for (UITouch *touch in allTouches) {
                if (touch == t1) {
                    CGPoint pt = LCScreenPointForTouch(touch);
                    if (LCDistanceBetweenPoints(pt, _t1StartPos) > 68.0) {
                        FMDiag(FMDiagTap, @"diag-tap",
                               [NSString stringWithFormat:@"abort=moved1 d=%.0f",
                                LCDistanceBetweenPoints(pt, _t1StartPos)]);
                        [self resetToCooldownOrIdleWithActiveCount:active.count];
                        return;
                    }
                    if (touch.phase == UITouchPhaseEnded) {
                        _t1Ended = YES;
                        _t1EndPos = pt;
                        if (_firstLiftTime == 0) _firstLiftTime = now;
                    }
                } else if (touch == t2) {
                    CGPoint pt = LCScreenPointForTouch(touch);
                    if (LCDistanceBetweenPoints(pt, _t2StartPos) > 68.0) {
                        FMDiag(FMDiagTap, @"diag-tap",
                               [NSString stringWithFormat:@"abort=moved2 d=%.0f",
                                LCDistanceBetweenPoints(pt, _t2StartPos)]);
                        [self resetToCooldownOrIdleWithActiveCount:active.count];
                        return;
                    }
                    if (touch.phase == UITouchPhaseEnded) {
                        _t2Ended = YES;
                        _t2EndPos = pt;
                        if (_firstLiftTime == 0) _firstLiftTime = now;
                    }
                } else if (touch.phase != UITouchPhaseEnded) {
                    FMDiag(FMDiagTap, @"diag-tap",
                           [NSString stringWithFormat:@"abort=extra-finger active=%lu",
                            (unsigned long)active.count]);
                    [self resetToCooldownOrIdleWithActiveCount:active.count];
                    return;
                }
            }

            if (_t1Ended && _t2Ended) {
                CGPoint centroid = CGPointMake((_t1EndPos.x + _t2EndPos.x) * 0.5, (_t1EndPos.y + _t2EndPos.y) * 0.5);
                _t1 = nil;
                _t2 = nil;
                _t1Ended = NO;
                _t2Ended = NO;
                _firstLiftTime = 0;

                if (_completedTapCount == 0) {
                    _completedTapCount = 1;
                    _firstTapEndTime = now;
                    _firstTapCentroid = centroid;
                    _phase = LCGesturePhaseWaitingSecondTap;
                    FMDiag(FMDiagTap, @"diag-tap",
                           [NSString stringWithFormat:@"tap1 c=(%.0f,%.0f)", centroid.x, centroid.y]);
                } else {
                    if (LCDistanceBetweenPoints(centroid, _firstTapCentroid) <= 260.0) {
                        _diagTapFired++;
                        FMDiag(FMDiagTap, @"diag-tap", @"fire=doubleTap");
                        _completedTapCount = 0;
                        _phase = LCGesturePhaseCooldownUntilAllLifted;
                        [self triggerToggleFromWindow:window fromRightEdge:NO suggestedCenterY:0.0];
                    } else {
                        FMDiag(FMDiagTap, @"diag-tap",
                               [NSString stringWithFormat:@"abort=drift d=%.0f",
                                LCDistanceBetweenPoints(centroid, _firstTapCentroid)]);
                        _completedTapCount = 1;
                        _firstTapEndTime = now;
                        _firstTapCentroid = centroid;
                        _phase = LCGesturePhaseWaitingSecondTap;
                    }
                }
            }
            break;
        }
    }
}

@end

#pragma mark - UIView Multi-Touch Pass-Through + UIApplication / UIWindow sendEvent Swizzle

static BOOL LCIsSafeMultiTouchContainerView(UIView *view) {
    if (!view ||
        [view isKindOfClass:LCGuestSwitcherWindow.class] ||
        [view isKindOfClass:UITextView.class] ||
        [view conformsToProtocol:@protocol(UITextInput)]) {
        return NO;
    }
    // A blanket UIControl exclusion used to disable multi-touch for the whole hit
    // chain. UIKit's responder chain inside an app that hosts its home UI in
    // SwiftUI (LiveContainerSwiftUI) runs through UIControl-derived routing views,
    // so the second finger of a two-finger tap was filtered out before it could
    // ever reach a hooked window. Only controls that need exclusive single-finger
    // tracking are excluded now.
    if ([view isKindOfClass:UIControl.class] &&
        ([view isKindOfClass:UIButton.class] ||
         [view isKindOfClass:UISwitch.class] ||
         [view isKindOfClass:UISlider.class] ||
         [view isKindOfClass:UISegmentedControl.class] ||
         [view isKindOfClass:UIStepper.class] ||
         [view isKindOfClass:UIPageControl.class] ||
         [view isKindOfClass:UIRefreshControl.class])) {
        return NO;
    }
    UIWindow *ownerWin = [view isKindOfClass:UIWindow.class] ? (UIWindow *)view : view.window;
    if (ownerWin) {
        NSNumber *state = objc_getAssociatedObject(ownerWin, kLCWindowHookStateKey);
        if (state && state.integerValue == -1) return NO;
    }
    Class cls = view.class;
    if (cls == UIView.class || [view isKindOfClass:UIWindow.class]) {
        return ownerWin ? !LCIsKeyboardOrInternalSystemWindow(ownerWin) : YES;
    }
    os_unfair_lock_lock(&gClassCacheLock);
    if (!gSafeMultiTouchClassCache) {
        gSafeMultiTouchClassCache = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, NULL, NULL);
    }
    void *cached = (void *)CFDictionaryGetValue(gSafeMultiTouchClassCache, (__bridge const void *)cls);
    os_unfair_lock_unlock(&gClassCacheLock);
    if (cached) {
        return ((intptr_t)cached == 1);
    }

    NSString *name = NSStringFromClass(cls);
    BOOL safe = !([name hasPrefix:@"UIKeyboard"] ||
                  [name hasPrefix:@"UIRemoteKeyboard"] ||
                  [name hasPrefix:@"_UISystem"] ||
                  [name hasPrefix:@"UIAlertController"] ||
                  [name containsString:@"Picker"]);
    os_unfair_lock_lock(&gClassCacheLock);
    CFDictionarySetValue(gSafeMultiTouchClassCache, (__bridge const void *)cls, (const void *)(intptr_t)(safe ? 1 : -1));
    os_unfair_lock_unlock(&gClassCacheLock);
    return safe;
}

@implementation UIView (LCGuestFloatingSwitcherMultiTouchHook)

- (BOOL)lc_switcher_isMultipleTouchEnabled {
    BOOL orig = [self lc_switcher_isMultipleTouchEnabled];
    if (orig) return YES;
    if (gCachedEnabled && LCTriggerNeedsMultiTouch() && LCIsSafeMultiTouchContainerView(self)) {
        return YES;
    }
    return NO;
}

@end

@implementation UIApplication (LCGuestFloatingSwitcherHook)

- (void)lc_switcher_appSendEvent:(UIEvent *)event {
    BOOL wasHandling = gHandlingAppSendEvent;
    gHandlingAppSendEvent = YES;
    @try {
        gAppEvents++;
        if (event.type == UIEventTypeTouches) {
            gAppTouchEvents++;
            unsigned long n = (unsigned long)event.allTouches.count;
            if (n > gAppTouchPeak) gAppTouchPeak = n;
        }
        if (gCachedEnabled && event.type == UIEventTypeTouches) {
            [[LCGuestFloatingSwitcherManager shared] observeAppTouchesEvent:event];
        }
        [self lc_switcher_appSendEvent:event];
    } @finally {
        gHandlingAppSendEvent = wasHandling;
    }
}

@end

@implementation UIWindow (LCGuestFloatingSwitcherHook)

- (void)lc_switcher_windowSendEvent:(UIEvent *)event {
    if (event.type == UIEventTypeTouches) gWinTouchEvents++;
    if (gCachedEnabled && event.type == UIEventTypeTouches) {
        NSNumber *state = objc_getAssociatedObject(self, kLCWindowHookStateKey);
        if (!state) {
            [[LCGuestFloatingSwitcherManager shared] attachGestureRecognizerToWindow:self];
            state = objc_getAssociatedObject(self, kLCWindowHookStateKey);
        }
        if ((!state || state.integerValue == 1) && !gHandlingAppSendEvent) {
            [[LCGuestFloatingSwitcherManager shared] observeTouchesEvent:event fromWindow:self viaSource:@"win"];
        }
    }
    [self lc_switcher_windowSendEvent:event];
}

@end

static void LCQuickSwitcherInstallEventHooks(void) {
    if (gSwitcherInstalled) return;
    gSwitcherInstalled = YES;

    Class appCls = UIApplication.class;
    Method appOrig = class_getInstanceMethod(appCls, @selector(sendEvent:));
    Method appHook = class_getInstanceMethod(appCls, @selector(lc_switcher_appSendEvent:));
    if (appOrig && appHook) {
        method_exchangeImplementations(appOrig, appHook);
    }

    Class winCls = UIWindow.class;
    Method origM = class_getInstanceMethod(winCls, @selector(sendEvent:));
    Method hookM = class_getInstanceMethod(winCls, @selector(lc_switcher_windowSendEvent:));
    if (origM && hookM) {
        method_exchangeImplementations(origM, hookM);
    }

    Class viewCls = UIView.class;
    Method mtOrig = class_getInstanceMethod(viewCls, @selector(isMultipleTouchEnabled));
    Method mtHook = class_getInstanceMethod(viewCls, @selector(lc_switcher_isMultipleTouchEnabled));
    if (mtOrig && mtHook) {
        method_exchangeImplementations(mtOrig, mtHook);
    }
}

// Re-attach the passive recognizers after the overlay hierarchy changes
// (bead shown/hidden, settings window mounted, scene switch). Safe to call
// repeatedly: attachGestureRecognizerToWindow: is idempotent.
void FMRefreshVisibilityGestureWindows(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[LCGuestFloatingSwitcherManager shared] attachGestureRecognizerToAllWindows];
    });
}

// Gesture-only entry: no LCQuickSwitcher UI is ever created. Verified gestures
// simply toggle LCFloatingMenu's bead visibility in both Guest and LC host.
extern void FMGuestNativeBeadBootstrap(void);
__attribute__((constructor))
static void FMVisibilityGestureEntry(void) {
    @autoreleasepool {
        if (gHostGestureHandler) return;
        gHostGestureHandler = ^(BOOL fromRightEdge, CGFloat suggestedY) {
            (void)fromRightEdge;
            (void)suggestedY;
            FMTriggerVisibilityToggle();
        };
        [[LCGuestFloatingSwitcherManager shared] startForHostBridge];
        LCQuickSwitcherInstallEventHooks();
        FMGuestNativeBeadBootstrap();
        // `dylib-loaded` is emitted from the module start path, which LiveProcess
        // guests never reach (LCOrbitCore's bootstrap early-returns), so its absence
        // proves nothing about injection. This line is written from the constructor:
        // one process that loaded the dylib = exactly one `process-loaded` record,
        // and it names the log file that process actually writes to.
        SEL sideSel=NSSelectorFromString(@"isSideStore");
        SEL procSel=NSSelectorFromString(@"isLiveProcess");
        BOOL live=[NSUserDefaults respondsToSelector:procSel] &&
                  ((BOOL(*)(id,SEL))objc_msgSend)(NSUserDefaults.class,procSel);
        BOOL side=[NSUserDefaults respondsToSelector:sideSel] &&
                  ((BOOL(*)(id,SEL))objc_msgSend)(NSUserDefaults.class,sideSel);
        [LCOrbitLog appendEvent:@"process-loaded"
                         details:[NSString stringWithFormat:@"build=%@ pid=%d live=%d side=%d log=%@",
                                  FM_BUILD_STAMP, (int)getpid(), live, side,
                                  [LCOrbitLog pathForKind:@"runtime"] ?: @"unknown"]
                            kind:@"runtime"];
    }
}
