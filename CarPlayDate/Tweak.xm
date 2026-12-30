//
//  CarPlayDate 1.0.0 — CarPlay status bar customization.
//  Rewritten from 100% verified reverse-engineering of Airaw 1.6.7.
//
//  Evidence chain:
//   - 70 hook points extracted from Airaw.dylib (REA/Ghidra), see
//     /workspace/airaw_work/Airaw_hook目标验证表.md
//   - every hook verified against iOS 16.4.1 (iPhone15,3) system headers,
//     see /workspace/airaw_work/iOS16041_hook验证表.md
//   - factory layout copied from Airaw ctor 0xc9c0 / setStatusBarViewController
//     0x14648 / inject 0x147b0 (date) 0x14c24 (weather) 0x14a6c (battery).
//
//  Key fixes vs the abandoned AirawDate 3.5.2:
//   - Battery controller: +_sharedPowerSourceController (the ONLY class
//     method on iOS 16.4.1, class-dump verified) — NOT +sharedInstance,
//     which does not exist there and was the 3.5.2 crash root cause.
//     connectedDevices is a property -> direct call, no KVC, no @try.
//   - Date "show seconds": removed the kShowSecond switch; the hand-made
//     date label now owns a 1s NSTimer so a "ss" format really ticks.
//   - X axis added (0 = container-centered); Y axis keeps airaw semantics.
//     Both axes use leftAnchor/topAnchor with automatic bar-orientation
//     switching, exactly like 0x147b0/0x14c24/0x14a6c.
//   - Preferences live in OUR domain com.123bnb.carplaydate (single domain).
//   - Hides are native hooks returning clearColor (no color editor needed).
//

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <sys/syslimits.h>
#include <roothide.h>

// Private class declarations (no private headers imported on purpose).
@interface BCBatteryDeviceController : NSObject
+ (id)_sharedPowerSourceController;   // iOS >= 15 (verified on 16.4.1)
+ (id)sharedInstance;                 // legacy only, kept for completeness
- (NSArray *)connectedDevices;        // property, direct call
@end
// Original 0x1164c uses -batteryWidgetGlyph for the device icon and
// -percentCharge for the number below it. iOS 16.4.1 header exposes the same
// glyph via -glyph; try the original selector first, fall back to -glyph.
@interface BCBatteryDevice : NSObject
- (UIImage *)batteryWidgetGlyph;
- (UIImage *)glyph;
- (NSInteger)percentCharge;
@end
@interface SBUIController : NSObject
- (void)updateBatteryState:(id)arg1;
@end
@interface SBWiFiManager : NSObject
- (void)_primaryInterfaceChanged:(id)arg1;
@end
@interface SBStatusBarStateAggregator : NSObject
- (void)_updateDataNetworkItem;
@end
@interface SpringBoard : UIApplication
- (BOOL)applicationDidFinishLaunching:(id)arg1;
@end
@interface NSDistributedNotificationCenter : NSNotificationCenter
+ (instancetype)defaultCenter;
- (void)postNotificationName:(NSString *)name object:(NSString *)object userInfo:(NSDictionary *)info;
@end

// ---------------------------------------------------------------------------
// Preferences — single domain com.123bnb.carplaydate.
// The PreferenceLoader specifier writes via cfprefsd; read back through
// CFPreferences (symmetric with the write side) plus the on-disk plist.
// Real roothide path resolved with theos official jbroot().
// ---------------------------------------------------------------------------
static NSString *const kPrefsDomain = @"com.123bnb.carplaydate";
static NSString *const kPrefsPathLogical = @"/var/mobile/Library/Preferences/com.123bnb.carplaydate.plist";
static NSString *const kRefreshNotification = @"com.123bnb.carplaydate.refresh";

static NSDictionary *CPPrefs(void) {
    CFStringRef d = (__bridge CFStringRef)kPrefsDomain;
    NSMutableDictionary *m = [NSMutableDictionary dictionary];
    // on-disk plist (via jbroot, identity on rootless/rootful)
    NSString *resolved = jbroot(kPrefsPathLogical);
    NSDictionary *file = [NSDictionary dictionaryWithContentsOfFile:resolved];
    if (!file && ![resolved isEqualToString:kPrefsPathLogical])
        file = [NSDictionary dictionaryWithContentsOfFile:kPrefsPathLogical];
    if (file) [m addEntriesFromDictionary:file];
    // cfprefsd domain wins (panel writes here first)
    // Force a sync so a just-changed value is visible immediately (fix: edits
    // appearing not to take effect until respring).
    CFPreferencesAppSynchronize(d);
    CFArrayRef keys = CFPreferencesCopyKeyList(d, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    if (keys) {
        for (CFIndex i = 0; i < CFArrayGetCount(keys); i++) {
            CFStringRef k = (CFStringRef)CFArrayGetValueAtIndex(keys, i);
            CFTypeRef v = CFPreferencesCopyAppValue(k, d);
            if (v) m[(__bridge NSString *)k] = (__bridge_transfer id)v;
        }
        CFRelease(keys);
    }
    return m;
}
static id CPPref(NSString *key, id fallback) { id v = CPPrefs()[key]; return v ?: fallback; }
static BOOL CPPrefBool(NSString *key, BOOL fallback) {
    id v = CPPref(key, nil);
    if ([v isKindOfClass:[NSNumber class]]) return [(NSNumber *)v boolValue];
    if ([v isKindOfClass:[NSString class]]) return [(NSString *)v boolValue];
    return fallback;
}
static NSInteger CPPrefInt(NSString *key, NSInteger fallback) {
    id v = CPPref(key, nil);
    if ([v isKindOfClass:[NSNumber class]]) return [(NSNumber *)v integerValue];
    if ([v isKindOfClass:[NSString class]]) return [(NSString *)v integerValue];
    return fallback;
}
// 0.1-step values from the preference steppers need float readback; CPFrepInt
// would truncate 8.3 -> 8 and defeat the fine adjustment.
static CGFloat CPPrefFloat(NSString *key, CGFloat fallback) {
    id v = CPPref(key, nil);
    if ([v isKindOfClass:[NSNumber class]]) return [(NSNumber *)v floatValue];
    if ([v isKindOfClass:[NSString class]]) return [(NSString *)v floatValue];
    return fallback;
}
static NSString *CPPrefStr(NSString *key, NSString *fallback) {
    id v = CPPref(key, nil);
    if ([v isKindOfClass:[NSString class]] && [(NSString *)v length]) return v;
    return fallback;
}

// Master switch: kStatusBar (default NO, like original Root.plist Enabled).
static BOOL CPEnabled(void) {
    BOOL v = CPPrefBool(@"kStatusBar", NO);
    return v;
}

// Host-class check copied from original 0xd508/d5dc: color hooks only apply
// inside CAR/DBRootStatusBarViewController.
static BOOL CPIsRootStatusBarVC(id view) {
    if (![view respondsToSelector:@selector(_viewControllerForAncestor)]) return NO;
    id vc = [view performSelector:@selector(_viewControllerForAncestor)];
    static Class c1, c2;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        c1 = objc_getClass("CARRootStatusBarViewController");
        c2 = objc_getClass("DBRootStatusBarViewController");
    });
    return (c1 && [vc isKindOfClass:c1]) || (c2 && [vc isKindOfClass:c2]);
}
// Every native hide-switch: master on + that switch on + inside status bar VC.
// (Kept for the background-color hook only — original 0xd508/0xd5dc DO check
//  the root status-bar VC for the background.)
static BOOL CPHide(id view, NSString *enableKey) {
    return CPEnabled() && CPPrefBool(enableKey, NO) && CPIsRootStatusBarVC(view);
}
// Process gate: native icon color hooks (WiFi/LTE/time/carrier/DND/battery)
// in the original (0xd7b0/0xd880/0xd950/0xdc9c/0xdd04...) have NO view-kind
// check — only kStatusBar && kEnaXxxColor. To honor "CarPlay only", gate on
// the process instead: com.apple.CarPlayApp renders the CarPlay status bar;
// com.apple.springboard renders the phone's own status bar and must stay intact.
// iOS 16.4.1 has no CARRootStatusBarViewController, so the old view check
// never matched and hid nothing (the 1.0.3 regression).
static BOOL CPInCarPlay(void) {
    static BOOL inCP;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *bid = [[NSBundle mainBundle] bundleIdentifier] ?: @"";
        inCP = [bid isEqualToString:@"com.apple.CarPlayApp"];
    });
    return inCP;
}
// Native icon hide: master + switch + CarPlay process (no view-kind check).
static BOOL CPHideNative(NSString *enableKey) {
    return CPEnabled() && CPPrefBool(enableKey, NO) && CPInCarPlay();
}

// ---------------------------------------------------------------------------
// WEATHER VIEW — original 0x14c24 / AirawStatusWeather. Source: XenInfo
// distributed notification jp.dcsyhi.junesiphone.xeninfo (same as original).
// ---------------------------------------------------------------------------
@interface CPWeatherView : UIView
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *tempLabel;
@property (nonatomic, strong) id observer;
@property (nonatomic, strong) id weatherWidget;        // WALockscreenWidgetViewController instance
@property (nonatomic, strong) UIImage *lastIcon;
@property (nonatomic, strong) NSString *lastTemp;
@property (nonatomic, strong) NSTimer *weatherTimer;   // 600s active refresh (original 0x19e44)
@property (nonatomic) BOOL firstGet;
@property (nonatomic) BOOL kWeather_icon;
@property (nonatomic) BOOL kWeather_temperature;
- (void)buildSubviews;
- (void)setInfos;
- (void)setWeatherInstance;
- (void)refreshWeatherData;
- (void)setUpWeather;
- (void)applyWeatherInfo:(NSDictionary *)info;
@end
@implementation CPWeatherView
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.firstGet = YES;                 // original 0x11c40: skip the first xeninfo notice
        [self buildSubviews];
        [self setWeatherInstance];
        [self refreshWeatherData];
        // Weather service fills the live instance asynchronously after inject.
        // A few early retries make "--" turn into real data quickly instead of
        // waiting for the 600s timer. Cheap (read-only) and self-limited.
        __weak CPWeatherView *weakInit = self;
        for (NSNumber *delay in @[@0.5, @2.0, @6.0]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                CPWeatherView *s = weakInit; if (s) [s refreshWeatherData];
            });
        }
        // Original 0x19e44: periodic active refresh. Verified 0x4082c00000000000 == 600.0s.
        self.weatherTimer = [NSTimer scheduledTimerWithTimeInterval:600.0
            target:self selector:@selector(refreshWeatherData) userInfo:nil repeats:YES];
        // Original 0x11c40: XenInfo distributed notification, object kReceiving.
        __weak CPWeatherView *weakSelf = self;
        NSOperationQueue *q = [NSOperationQueue mainQueue];
        self.observer = [[NSDistributedNotificationCenter defaultCenter]
            addObserverForName:@"jp.dcsyhi.junesiphone.xeninfo"
                        object:@"kReceiving" queue:q usingBlock:^(NSNotification *note) {
            CPWeatherView *s = weakSelf;
            if (!s) return;
            // Original 0x11d24: drop the first notice; then only react to weather updates.
            if (s.firstGet) { s.firstGet = NO; return; }
            NSString *js = note.userInfo[@"js"];
            if ([js isKindOfClass:[NSString class]] &&
                [js rangeOfString:@"mainUpdate__weather__"].location != NSNotFound) {
                [s refreshWeatherData];
                // Some XenInfo builds push the data dict alongside js — use it as fallback.
                [s applyWeatherInfo:note.userInfo];
            }
        }];
    }
    return self;
}
- (void)buildSubviews {
    [[self.subviews copy] makeObjectsPerformSelector:@selector(removeFromSuperview)];
    if (self.kWeather_icon) {
        UIImageView *iv = [[UIImageView alloc] init];
        iv.contentMode = UIViewContentModeScaleAspectFit;
        iv.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:iv]; self.iconView = iv;
        [NSLayoutConstraint activateConstraints:@[
            [iv.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [iv.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [iv.widthAnchor constraintEqualToConstant:20],
            [iv.heightAnchor constraintEqualToConstant:20]]];
    }
    if (self.kWeather_temperature) {
        UILabel *lbl = [[UILabel alloc] init];
        lbl.font = [UIFont boldSystemFontOfSize:9];
        lbl.textColor = [UIColor whiteColor];
        lbl.text = @"N/A";
        lbl.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:lbl]; self.tempLabel = lbl;
        [NSLayoutConstraint activateConstraints:@[
            [lbl.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [lbl.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:(self.kWeather_icon?22:0)],
            [lbl.widthAnchor constraintLessThanOrEqualToConstant:44]]];
    }
    // Re-apply the last-known values so a rebuild (toggle switch) doesn't blank them.
    if (self.iconView && self.lastIcon) self.iconView.image = self.lastIcon;
    if (self.tempLabel && self.lastTemp) self.tempLabel.text = self.lastTemp;
}
- (void)setKWeather_icon:(BOOL)v { _kWeather_icon = v; [self buildSubviews]; }
- (void)setKWeather_temperature:(BOOL)v { _kWeather_temperature = v; [self buildSubviews]; }
- (void)setInfos { [self buildSubviews]; }

// Original 0x11b84 / 0x181f0 setWeatherInstance:
//   1) [WALockscreenWidgetViewController sharedInstanceIfExists] — reuse the
//      LIVE SpringBoard weather instance that already holds weather data.
//      This is why Airaw shows weather WITHOUT XenInfo; a fresh alloc/init is
//      empty and is the root cause of our "--"/N/A.
//   2) fallback: alloc/init -> updateWeather; then a fresh instance gets
//      _setupWeatherModel (0x11b84 tail).
// Every private call is respondsToSelector-guarded (no bad-pointer retain).
- (void)setWeatherInstance {
    Class wc = objc_getClass("WALockscreenWidgetViewController");
    if (!wc) return;
    id inst = nil;
    if ([wc respondsToSelector:@selector(sharedInstanceIfExists)])
        inst = [wc performSelector:@selector(sharedInstanceIfExists)];
    if (inst) {
        self.weatherWidget = inst;             // live instance, has cached data
        if ([inst respondsToSelector:@selector(updateWeather)])
            [inst performSelector:@selector(updateWeather)];
        return;
    }
    // Fallback: build a fresh instance and set up its weather model.
    inst = [[wc alloc] init];
    if (!inst) return;
    self.weatherWidget = inst;
    if ([inst respondsToSelector:@selector(updateWeather)])
        [inst performSelector:@selector(updateWeather)];
    // 0x11b84 also builds a fresh instance and calls _setupWeatherModel on it.
    id model = [[wc alloc] init];
    if (model && [model respondsToSelector:@selector(_setupWeatherModel)])
        [model performSelector:@selector(_setupWeatherModel)];
}
// Original 0x1204c refreshWeatherData: updateWeather + _updateTodayView + setUpWeather.
- (void)refreshWeatherData {
    if (!self.weatherWidget) [self setWeatherInstance];
    id w = self.weatherWidget;
    if (w) {
        if ([w respondsToSelector:@selector(updateWeather)])
            [w performSelector:@selector(updateWeather)];
        if ([w respondsToSelector:@selector(_updateTodayView)])
            [w performSelector:@selector(_updateTodayView)];
    }
    [self setUpWeather];
}
// Original 0x120bc setUpWeather: read _conditionsImage / _temperature from the
// weather widget instance (respondsToSelector guarded), NOT from the notice dict.
- (void)setUpWeather {
    id w = self.weatherWidget;
    UIImage *img = nil;
    if (w && [w respondsToSelector:@selector(_conditionsImage)])
        img = [w performSelector:@selector(_conditionsImage)];
    if ([img isKindOfClass:[UIImage class]]) {
        self.lastIcon = img;
        if (self.iconView) self.iconView.image = img;
    }
    id temp = nil;
    if (w && [w respondsToSelector:@selector(_temperature)])
        temp = [w performSelector:@selector(_temperature)];
    if ([temp isKindOfClass:[NSString class]] || [temp isKindOfClass:[NSNumber class]]) {
        NSString *t = [temp isKindOfClass:[NSString class]] ? temp : [temp stringValue];
        self.lastTemp = t;
        if (self.tempLabel) { self.tempLabel.text = t; [self.tempLabel sizeToFit]; }
    } else if (self.tempLabel && !self.lastTemp) {
        self.tempLabel.text = @"N/A";
    }
}
// Fallback: some XenInfo builds push a weather dict in userInfo directly.
- (void)applyWeatherInfo:(NSDictionary *)info {
    id img = info[@"weatherIcon"] ?: info[@"icon"] ?: info[@"conditionsImage"] ?: info[@"_conditionsImage"];
    if ([img isKindOfClass:[UIImage class]]) {
        self.lastIcon = img;
        if (self.iconView) self.iconView.image = img;
    } else if ([img isKindOfClass:[NSString class]] && self.iconView) {
        UIImage *ui = [UIImage imageNamed:img];
        if (ui) { self.lastIcon = ui; self.iconView.image = ui; }
    }
    id temp = info[@"temperature"] ?: info[@"temp"] ?: info[@"weatherTemperature"] ?: info[@"_temperature"];
    if (temp && (self.tempLabel)) {
        NSString *t = [temp isKindOfClass:[NSString class]] ? temp : [temp description];
        if (t.length) { self.lastTemp = t; self.tempLabel.text = t; [self.tempLabel sizeToFit]; }
    }
}
- (void)dealloc {
    if (_observer) [[NSDistributedNotificationCenter defaultCenter] removeObserver:_observer];
    if (_weatherTimer) { [_weatherTimer invalidate]; _weatherTimer = nil; }
}
@end

// ---------------------------------------------------------------------------
// BATTERY/DEVICE VIEW — original 0x14a6c / AirawStatusBattery.
// CORRECT API for iOS 16.4.1: +_sharedPowerSourceController (class-dump
// verified as the only class method) + connectedDevices direct property.
// ---------------------------------------------------------------------------
@interface CPBatteryView : UIView
@property (nonatomic, strong) NSMutableArray<UIImageView *> *iconViews;
@property (nonatomic, strong) NSMutableArray<UILabel *> *pctLabels;
@end
@implementation CPBatteryView
static NSArray *CPConnectedDevices(void) {
    Class bc = objc_getClass("BCBatteryDeviceController");
    if (!bc) return @[];
    // iOS >= 15 branch, copied from original 0x1164c. NO sharedInstance.
    id ctrl = [bc _sharedPowerSourceController];
    NSArray *devices = [ctrl connectedDevices];   // direct property call
    return devices ?: @[];
}
// Original 0x1164c: icon = -batteryWidgetGlyph (fallback -glyph), tinted with
// +UIColor.labelColor. Below it a UILabel shows "-percentCharge" formatted as
// "%d%", top anchored to the icon bottom, centered. One column per device.
static UIImage *CPDeviceGlyph(id dev) {
    UIImage *img = nil;
    if ([dev respondsToSelector:@selector(batteryWidgetGlyph)]) img = [dev batteryWidgetGlyph];
    if (!img && [dev respondsToSelector:@selector(glyph)]) img = [dev glyph];
    return img;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        _iconViews = [NSMutableArray array];
        _pctLabels = [NSMutableArray array];
        dlopen("/System/Library/PrivateFrameworks/BatteryCenter.framework/BatteryCenter", RTLD_LAZY);
        NSArray *devices = CPConnectedDevices();
        NSInteger count = [devices count];
        if (count < 1) count = 1;
        if (count > 5) count = 5;
        // kBatteryFontSize (0-20) = icon size in pt; 0 falls back to 10.
        CGFloat fs = CPPrefFloat(@"kBatteryFontSize", 10);
        CGFloat side = (fs > 0) ? fs : 10;
        CGFloat gap = 4;
        // Device icon + percent are fixed white (per request); labelColor was
        // dark on light wallpapers and looked black.
        UIColor *label = [UIColor whiteColor];
        for (NSInteger i = 0; i < count; i++) {
            UIView *col = [[UIView alloc] initWithFrame:CGRectZero];
            col.backgroundColor = [UIColor clearColor];
            col.translatesAutoresizingMaskIntoConstraints = NO;
            [self addSubview:col];

            UIImageView *iv = [[UIImageView alloc] init];
            iv.contentMode = UIViewContentModeScaleAspectFit;
            iv.tintColor = label;
            id dev = i < (NSInteger)devices.count ? devices[i] : nil;
            iv.image = CPDeviceGlyph(dev);
            iv.translatesAutoresizingMaskIntoConstraints = NO;
            [col addSubview:iv]; [self.iconViews addObject:iv];

            UILabel *pct = [[UILabel alloc] init];
            pct.font = [UIFont systemFontOfSize:MAX(6, side * 0.6)];
            pct.textColor = label;
            pct.textAlignment = NSTextAlignmentCenter;
            pct.numberOfLines = 1;
            // Width grows to fit the full "100%" (4 chars); never show an ellipsis.
            pct.lineBreakMode = NSLineBreakByClipping;
            pct.text = [NSString stringWithFormat:@"%ld%%", (long)(dev ? [dev percentCharge] : 0)];
            pct.translatesAutoresizingMaskIntoConstraints = NO;
            [col addSubview:pct]; [self.pctLabels addObject:pct];

            // Column: icon on top, percent below (original 0x1164c).
            // The percent label must be able to show the full "100%" (4 chars).
            // A fixed <= side+8 cap truncated it to "10..." — use a minimum
            // width instead and let the label grow to its intrinsic text width,
            // with no truncation. Clipping mode is a final guard against "...".
            [NSLayoutConstraint activateConstraints:@[
                [col.widthAnchor constraintGreaterThanOrEqualToConstant:side + 8],
                [iv.topAnchor constraintEqualToAnchor:col.topAnchor],
                [iv.centerXAnchor constraintEqualToAnchor:col.centerXAnchor],
                [iv.widthAnchor constraintEqualToConstant:side],
                [iv.heightAnchor constraintEqualToConstant:side],
                [pct.topAnchor constraintEqualToAnchor:iv.bottomAnchor constant:1],
                [pct.centerXAnchor constraintEqualToAnchor:col.centerXAnchor],
                [pct.widthAnchor constraintGreaterThanOrEqualToConstant:side + 8],
                [pct.bottomAnchor constraintEqualToAnchor:col.bottomAnchor]]];
            if (i == 0) {
                [NSLayoutConstraint activateConstraints:@[
                    [col.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
                    [col.topAnchor constraintEqualToAnchor:self.topAnchor]]];
            } else {
                UIView *prev = [col.superview.subviews objectAtIndex:i-1];
                [NSLayoutConstraint activateConstraints:@[
                    [col.leadingAnchor constraintEqualToAnchor:prev.trailingAnchor constant:gap],
                    [col.topAnchor constraintEqualToAnchor:self.topAnchor]]];
            }
        }
        __weak CPBatteryView *weakSelf = self;
        [[NSNotificationCenter defaultCenter] addObserverForName:UIDeviceBatteryLevelDidChangeNotification
            object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
            CPBatteryView *s = weakSelf; if (s) [s refresh];
        }];
        // SpringBoard-side refresh group posts this distributed notification.
        [[NSDistributedNotificationCenter defaultCenter]
            addObserverForName:kRefreshNotification object:nil queue:[NSOperationQueue mainQueue]
            usingBlock:^(NSNotification *n) { CPBatteryView *s = weakSelf; if (s) [s refresh]; }];
    }
    return self;
}
- (void)refresh {
    NSArray *devices = CPConnectedDevices();
    NSUInteger i = 0;
    for (id dev in devices) {
        if (i >= self.iconViews.count) break;
        UIImageView *iv = self.iconViews[i];
        UIImage *img = CPDeviceGlyph(dev);
        if (img && img != iv.image) iv.image = img;
        if (i < self.pctLabels.count)
            self.pctLabels[i].text = [NSString stringWithFormat:@"%ld%%", (long)[dev percentCharge]];
        i++;
    }
}
- (void)dealloc { [[NSNotificationCenter defaultCenter] removeObserver:self]; }
@end

// ---------------------------------------------------------------------------
// Injection helpers — 1:1 port of 0x147b0 / 0x14c24 / 0x14a6c, with X axis.
// ---------------------------------------------------------------------------
static NSString *CPDateFormat(void) {
    // Fallback aligned with Root.plist default (was English "EE,MMM d").
    NSString *fmt = CPPrefStr(@"kDateFormat", @"HH:mm:ss");
    return [fmt stringByReplacingOccurrencesOfString:@"@" withString:@"\n"];
}
static NSDateFormatter *CPDateFormatter(void) {
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    // Fallback aligned with Root.plist default (was "en_US_POSIX" -> English).
    df.locale = [[NSLocale alloc] initWithLocaleIdentifier:CPPrefStr(@"kLocation", @"zh_CN")];
    df.timeZone = [NSTimeZone systemTimeZone];
    df.dateFormat = CPDateFormat();
    return df;
}
static char kDateTimerKey;
// Called from dispatch_async(main_queue), like original 0x14648.
static void CPInjectDate(UIView *bar, CGFloat width, CGFloat height) {
    UILabel *lbl = [[UILabel alloc] init];
    lbl.font = [UIFont boldSystemFontOfSize:CPPrefFloat(@"kFontSize", 8)];
    lbl.numberOfLines = [[CPDateFormat() componentsSeparatedByString:@"\n"] count];
    lbl.textAlignment = NSTextAlignmentCenter;
    // Fixed white (per request): without this the label inherits labelColor,
    // which turns black under light wallpapers and makes the time unreadable.
    lbl.textColor = [UIColor whiteColor];
    lbl.translatesAutoresizingMaskIntoConstraints = NO;
    [bar addSubview:lbl];
    lbl.text = [CPDateFormatter() stringFromDate:[NSDate date]];
    [lbl sizeToFit];

    // 1-second ticker: makes an "ss" format really count (airaw has no fix).
    __weak UILabel *weakLbl = lbl;
    NSTimer *t = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *tm) {
        UILabel *s = weakLbl;
        if (!s) { [tm invalidate]; return; }
        s.text = [CPDateFormatter() stringFromDate:[NSDate date]];
        [s sizeToFit];
    }];
    [[NSRunLoop mainRunLoop] addTimer:t forMode:NSRunLoopCommonModes];
    objc_setAssociatedObject(lbl, &kDateTimerKey, t, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    // X axis: 0 = container-centered; Y axis: 0 = container edge.
    // Bar orientation auto-switch, copied from 0x147b0 (leftAnchor/topAnchor).
    CGFloat x = CPPrefFloat(@"kPosDateX", 0);
    CGFloat y = CPPrefFloat(@"kPosDate", 15);
    if (height <= width) {           // horizontal bar: X from left, Y centered
        [NSLayoutConstraint activateConstraints:@[
            [lbl.leftAnchor constraintEqualToAnchor:bar.leftAnchor constant:y],
            [lbl.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor constant:x]]];
    } else {                         // vertical bar (CarPlay): Y from top, X centered
        [NSLayoutConstraint activateConstraints:@[
            [lbl.topAnchor constraintEqualToAnchor:bar.topAnchor constant:y],
            [lbl.centerXAnchor constraintEqualToAnchor:bar.centerXAnchor constant:x]]];
    }
}
static void CPInjectWeather(UIView *bar, CGFloat width, CGFloat height) {
    CGFloat x = CPPrefFloat(@"kPosWeatherX", 0);
    CGFloat y = CPPrefFloat(@"kPosWeather", 36);
    CPWeatherView *w = [[CPWeatherView alloc] initWithFrame:CGRectZero];
    w.kWeather_icon = CPPrefBool(@"kWeather_icon", NO);
    w.kWeather_temperature = CPPrefBool(@"kWeather_temperature", NO);
    [w setInfos];
    [bar addSubview:w];
    w.translatesAutoresizingMaskIntoConstraints = NO;
    if (height <= width) {
        [NSLayoutConstraint activateConstraints:@[
            [w.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor constant:y],
            [w.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor constant:x]]];
    } else {
        [NSLayoutConstraint activateConstraints:@[
            [w.topAnchor constraintEqualToAnchor:bar.topAnchor constant:y],
            [w.centerXAnchor constraintEqualToAnchor:bar.centerXAnchor constant:x]]];
    }
}
static void CPInjectBattery(UIView *bar, CGFloat width, CGFloat height) {
    CGFloat x = CPPrefFloat(@"kBatteryX", 0);
    CGFloat y = CPPrefFloat(@"kBattery", 180);
    CPBatteryView *v = [[CPBatteryView alloc] initWithFrame:CGRectZero];
    [bar addSubview:v];
    v.translatesAutoresizingMaskIntoConstraints = NO;
    if (height <= width) {
        [NSLayoutConstraint activateConstraints:@[
            [v.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor constant:y],
            [v.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor constant:x]]];
    } else {
        [NSLayoutConstraint activateConstraints:@[
            [v.topAnchor constraintEqualToAnchor:bar.topAnchor constant:y],
            [v.centerXAnchor constraintEqualToAnchor:bar.centerXAnchor constant:x]]];
    }
}
// setStatusBarViewController: body (0x14648): three independent dispatch_async.
static void CPSetStatusBarViewController(UIView *bar) {
    if (!CPEnabled()) { return; }
    CGFloat width = bar.bounds.size.width, height = bar.bounds.size.height;
    BOOL showDate = CPPrefBool(@"kShowDate", NO);
    BOOL showDev  = CPPrefBool(@"kdevice_icon", NO);
    BOOL showWx   = CPPrefBool(@"kWeather_icon", NO) || CPPrefBool(@"kWeather_temperature", NO);
    if (showDate) dispatch_async(dispatch_get_main_queue(), ^{ CPInjectDate(bar, width, height); });
    if (showDev)  dispatch_async(dispatch_get_main_queue(), ^{ CPInjectBattery(bar, width, height); });
    if (showWx)   dispatch_async(dispatch_get_main_queue(), ^{ CPInjectWeather(bar, width, height); });
}

// ===========================================================================
// HOOKS — 1:1 from original ctor 0xc9c0, verified on iOS 16.4.1.
// ===========================================================================

// UIView backgroundColor / setBackgroundColor: (0xd508/0xd5dc) — hide background
%hook UIView
- (UIColor *)backgroundColor {
    UIColor *r = %orig;
    if (CPHide(self, @"kEnaStatusbarColor")) return [UIColor clearColor];
    return r;
}
- (void)setBackgroundColor:(UIColor *)color {
    if (CPHide(self, @"kEnaStatusbarColor")) color = [UIColor clearColor];
    %orig;
}
%end
%hook UIVisualEffectView
- (void)layoutSubviews { %orig; if (CPHide(self, @"kEnaStatusbarColor")) [self setHidden:YES]; }
%end

// WiFi (0xd7b0/0xd818) — process-gated, no view-kind check (like original)
%hook _UIStatusBarWifiSignalView
- (UIColor *)activeColor { if (CPHideNative(@"kEnaWifiColor")) return [UIColor clearColor]; return %orig; }
- (UIColor *)inactiveColor { if (CPHideNative(@"kEnaWifiColor")) return [UIColor clearColor]; return %orig; }
%end
// LTE / cellular (0xd880/0xd8e8)
%hook _UIStatusBarCellularSignalView
- (UIColor *)activeColor { if (CPHideNative(@"kEnaLteColor")) return [UIColor clearColor]; return %orig; }
- (UIColor *)inactiveColor { if (CPHideNative(@"kEnaLteColor")) return [UIColor clearColor]; return %orig; }
%end
// Time / carrier (0xd950/0xd9b8). fontStyle is scalar -> KVC boxes it safely.
// Original uses ONE kEnaTimeColor switch and picks kTimeColor/kCarrierColor by
// fontStyle==1. Per v5 design we split into two independent hide switches:
//   fontStyle==1 (time)     -> kEnaTimeColor
//   fontStyle!=1 (carrier)  -> kEnaCarrierColor
static BOOL CPIsTimeStringView(id self) {
    id fs = [self valueForKey:@"fontStyle"];
    NSInteger v = [fs respondsToSelector:@selector(integerValue)] ? [fs integerValue] : 0;
    return v == 1;
}
%hook _UIStatusBarStringView
- (BOOL)_textColorFollowsTintColor {
    if (CPInCarPlay()) {
        if (CPIsTimeStringView(self) && CPHideNative(@"kEnaTimeColor")) return YES;
        if (!CPIsTimeStringView(self) && CPHideNative(@"kEnaCarrierColor")) return YES;
    }
    return %orig;
}
- (UIColor *)tintColor {
    if (CPInCarPlay()) {
        if (CPIsTimeStringView(self) && CPHideNative(@"kEnaTimeColor")) return [UIColor clearColor];
        if (!CPIsTimeStringView(self) && CPHideNative(@"kEnaCarrierColor")) return [UIColor clearColor];
    }
    return %orig;
}
%end
// DND (0xdc9c)
%hook _UIStatusBarImageView
- (UIColor *)tintColor { if (CPHideNative(@"kEnaDndColor")) return [UIColor clearColor]; return %orig; }
%end
// Battery four colors (0xdd04/0xdd6c/0xddd4/0xde3c) — single hide switch
%hook _UIBatteryView
- (UIColor *)bodyColor { if (CPHideNative(@"kEnaBatteryColor")) return [UIColor clearColor]; return %orig; }
- (UIColor *)_batteryFillColor { if (CPHideNative(@"kEnaBatteryColor")) return [UIColor clearColor]; return %orig; }
- (UIColor *)pinColor { if (CPHideNative(@"kEnaBatteryColor")) return [UIColor clearColor]; return %orig; }
- (UIColor *)boltColor { if (CPHideNative(@"kEnaBatteryColor")) return [UIColor clearColor]; return %orig; }
%end

// Status bar edge / right-hand / remove-native-battery (0xe8a0/e92c/e9a8)
static NSInteger CPIsRightHandDrive(void) {
    NSInteger pos = CPPrefInt(@"kPositionStatusBar", 0);
    if (pos != 0) return (pos == 2) ? 1 : CPPrefBool(@"kHandle", NO);
    return 0;
}
static NSInteger CPStatusBarEdge(void) {
    NSInteger pos = CPPrefInt(@"kPositionStatusBar", 0);
    return (pos != 0) ? pos : 2;
}
%hook CAREnvironmentConfiguration
- (BOOL)isRightHandDrive { if (CPEnabled()) return CPIsRightHandDrive(); return %orig; }
- (NSInteger)currentStatusBarEdge { if (CPEnabled()) return CPStatusBarEdge(); return %orig; }
- (BOOL)isConnectedWirelessly { if (CPEnabled()) return !CPPrefBool(@"kRemoveBattery", NO); return %orig; }
%end
%hook DBEnvironmentConfiguration
- (BOOL)isRightHandDrive { if (CPEnabled()) return CPIsRightHandDrive(); return %orig; }
- (NSInteger)currentStatusBarEdge { if (CPEnabled()) return CPStatusBarEdge(); return %orig; }
- (BOOL)isConnectedWirelessly { if (CPEnabled()) return !CPPrefBool(@"kRemoveBattery", NO); return %orig; }
%end

// Status bar VC viewDidLoad -> inject (0xe560/0x14648)
%hook CARStatusBarViewController
- (void)viewDidLoad { %orig; CPSetStatusBarViewController(((UIViewController *)self).view); }
%end
%hook DBStatusBarViewController
- (void)viewDidLoad { %orig; CPSetStatusBarViewController(((UIViewController *)self).view); }
%end

// Home button hide (new plugin behavior: return transparent icon)
static UIImage *CPHomeImage(BOOL isUp, UIImage *original) {
    if (!CPEnabled() || !CPPrefBool(@"kEnaHomeButton", NO)) return original;
    // Return a fully transparent image of the original size (hide the button).
    CGSize s = original.size;
    if (s.width < 1) s = CGSizeMake(20, 20);
    UIGraphicsBeginImageContextWithOptions(s, NO, 0);
    UIImage *clear = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return clear ?: original;
}
%hook CARStatusBarHomeButton
- (UIImage *)iconsImage { return CPHomeImage(NO, %orig); }
- (UIImage *)dashboardImage { return CPHomeImage(YES, %orig); }
%end
%hook DBStatusBarHomeButton
- (UIImage *)iconsImage { return CPHomeImage(NO, %orig); }
- (UIImage *)dashboardImage { return CPHomeImage(YES, %orig); }
%end

// ===========================================================================
// SPRINGBOARD refresh group (0x19660, 7 hooks) — broadcast our refresh
// notification so CarPlay battery/weather views re-read their data.
// ===========================================================================
static void CPBroadcastRefresh(void) {
    [[NSDistributedNotificationCenter defaultCenter]
        postNotificationName:kRefreshNotification object:nil userInfo:nil];
}
// ---------------------------------------------------------------------------
// 1:1 port of original 0x19660 (FUN_00019bdc/19f38/1a080/1a124).
// ROOT-CAUSE FIX (v1.0.1): the previous version used Logos %hook with an
// `(id)arg1` parameter. Logos auto-generates objc_retain(arg1) in %orig; on
// iOS 16.4.1 the system passes a scalar (observed 0x1) into
// _primaryInterfaceChanged:, so objc_retain(0x1) -> EXC_BAD_ACCESS -> safe
// mode. The original Airaw hooks are declared `void f(void)` / `void f(ID)`
// and call orig with NO extra args, retaining nothing — exactly what we do
// here via MSHookMessageEx with plain C functions. All three SB refresh
// hooks and their functionality are preserved; only the broken signature
// is removed.
// ---------------------------------------------------------------------------
static void (*orig_SB_updateBatteryState)(void);
static void (*orig_SB_primaryInterfaceChanged)(void);
static void (*orig_SB_updateDataNetworkItem)(void);

static void CP_SB_updateBatteryState(void) {
    if (orig_SB_updateBatteryState) orig_SB_updateBatteryState();
    if (CPEnabled()) CPBroadcastRefresh();
}
static void CP_SB_primaryInterfaceChanged(void) {
    if (orig_SB_primaryInterfaceChanged) orig_SB_primaryInterfaceChanged();
    if (CPEnabled()) CPBroadcastRefresh();
}
static void CP_SB_updateDataNetworkItem(void) {
    if (orig_SB_updateDataNetworkItem) orig_SB_updateDataNetworkItem();
    if (CPEnabled()) CPBroadcastRefresh();
}

// ---------------------------------------------------------------------------
// Remove CarPlay splash screen — 1:1 port of Airaw 0x8bac (install) + 0x8cbc
// (hook). Verified strings in Airaw.dylib @ 0x25ed1/0x25efa/0x25f28:
//   SBSRemoteAlertDefinition / CARSplashScreenViewController /
//   com.apple.CarPlaySplashScreen
// 0x8bac: install only in SpringBoard (bundle id com.apple.springboard), and
//   only when kEnabled && kRemoveSplash (original default = 1/YES).
// 0x8cbc: hook -[SBSRemoteAlertDefinition initWithXPCDictionary:]; render the
//   XPC dict to a string, and if it describes the CarPlay splash (BOTH tokens
//   present) return nil so the splash alert is never created. Otherwise call
//   the original. Plain C function (no Logos %hook) — avoids the objc_retain
//   safe-mode regression from 1.0.0.
// ---------------------------------------------------------------------------
static id (*orig_SBSRemoteAlert_initWithXPC)(id, SEL, id);

static BOOL CPInSpringBoard(void) {
    static BOOL inSB;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *bid = [[NSBundle mainBundle] bundleIdentifier] ?: @"";
        inSB = [bid isEqualToString:@"com.apple.springboard"];
    });
    return inSB;
}

static id CP_SBSRemoteAlert_initWithXPC(id self, SEL _cmd, id xpcDict) {
    NSString *desc = [NSString stringWithFormat:@"%@", xpcDict];
    NSRange r1 = [desc rangeOfString:@"CARSplashScreenViewController"];
    NSRange r2 = [desc rangeOfString:@"com.apple.CarPlaySplashScreen"];
    if (r1.location == NSNotFound || r2.location == NSNotFound) {
        // Not the CarPlay splash — pass through to the original initializer.
        if (orig_SBSRemoteAlert_initWithXPC)
            return orig_SBSRemoteAlert_initWithXPC(self, _cmd, xpcDict);
        return nil;
    }
    // CarPlay splash — suppress it by returning nil (Airaw 0x8cbc `return 0`).
    return nil;
}

%hook SpringBoard
- (BOOL)applicationDidFinishLaunching:(id)arg1 {
    BOOL r = %orig;
    return r;
}
%end

%ctor {
    Class sbuc = objc_getClass("SBUIController");
    Class wifi = objc_getClass("SBWiFiManager");
    Class sbsa = objc_getClass("SBStatusBarStateAggregator");
    if (sbuc) MSHookMessageEx(sbuc, @selector(updateBatteryState:), (IMP)CP_SB_updateBatteryState, (IMP *)&orig_SB_updateBatteryState);
    if (wifi) MSHookMessageEx(wifi, @selector(_primaryInterfaceChanged:), (IMP)CP_SB_primaryInterfaceChanged, (IMP *)&orig_SB_primaryInterfaceChanged);
    if (sbsa) MSHookMessageEx(sbsa, @selector(_updateDataNetworkItem), (IMP)CP_SB_updateDataNetworkItem, (IMP *)&orig_SB_updateDataNetworkItem);
    // Airaw 0x8bac: install splash-removal hook only in SpringBoard when
    // kEnabled && kRemoveSplash (default YES, matching original).
    if (CPInSpringBoard() && CPEnabled() && CPPrefBool(@"kRemoveSplash", YES)) {
        Class sbsra = objc_getClass("SBSRemoteAlertDefinition");
        if (sbsra) MSHookMessageEx(sbsra, @selector(initWithXPCDictionary:),
                    (IMP)CP_SBSRemoteAlert_initWithXPC,
                    (IMP *)&orig_SBSRemoteAlert_initWithXPC);
    }
}
