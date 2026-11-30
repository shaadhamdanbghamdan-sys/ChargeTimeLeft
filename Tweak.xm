// ChargeTimeLeft
// Shows an estimated "time to full" pill at the top of the screen while the
// iPhone is charging. Rootless (Dopamine), iOS 15/16, SpringBoard only.
//
// How the estimate works: while charging, we time how long each 1% step takes
// (public UIDevice battery APIs only), average the last few steps, and
// extrapolate to 100%. Charging slows down near the top, so the part above
// TAPER_START is counted as TAPER_FACTOR times slower. It is an estimate.

#import <UIKit/UIKit.h>
#import <AudioToolbox/AudioToolbox.h>
#import <objc/message.h>

// 1 = buzz once when the tweak loads (use it to check the tweak is running).
// Set to 0 once everything works.
#define DEBUG_VIBRATE   1

// ---- settings (change, rebuild) -------------------------------------------
#define PILL_Y          2.0    // distance from the top of the screen
#define PILL_HEIGHT     16.0
#define FONT_SIZE       11.0
#define TAPER_START     80     // charging slows above this percentage
#define TAPER_FACTOR    2.0    // how much slower the last stretch is
#define MAX_SAMPLES     5      // how many recent 1% steps are averaged
#define STALL_SECONDS   1800.0 // ignore steps slower than this (charger stalled)
// ---------------------------------------------------------------------------

@interface CTWindow : UIWindow
@end

@implementation CTWindow
// Never catch touches, the pill is display-only.
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event { return nil; }
@end

static CTWindow *gWindow;
static UIView *gPill;
static UILabel *gLabel;
static NSMutableArray<NSNumber *> *gSamples;
static int gLastLevel = -1;
static NSTimeInterval gLastStep = 0;
static BOOL gHaveAnchor = NO;

// Optional tweak of the position without rebuilding. Create this file with
// Filza if you want it: keys offsetX and offsetY (numbers, in points).
static CGPoint CTOffset(void) {
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:
        @"/var/jb/var/mobile/Library/Preferences/com.chargetimeleft.plist"];
    if (!d) {
        d = [NSDictionary dictionaryWithContentsOfFile:
            @"/var/mobile/Library/Preferences/com.chargetimeleft.plist"];
    }
    return CGPointMake([d[@"offsetX"] doubleValue], [d[@"offsetY"] doubleValue]);
}

static int CTLevel(void) {
    float l = [UIDevice currentDevice].batteryLevel;
    if (l < 0) return -1;
    return (int)lroundf(l * 100.0f);
}

static BOOL CTCharging(void) {
    return [UIDevice currentDevice].batteryState == UIDeviceBatteryStateCharging;
}

static void CTReset(void) {
    [gSamples removeAllObjects];
    gLastLevel = CTLevel();
    gLastStep = [NSDate timeIntervalSinceReferenceDate];
    gHaveAnchor = NO;
}

static NSString *CTText(int level) {
    if (gSamples.count == 0) return @"Estimating\u2026";

    double sum = 0;
    for (NSNumber *n in gSamples) sum += n.doubleValue;
    double secPerPct = sum / gSamples.count;

    double eta;
    if (level >= TAPER_START) {
        eta = secPerPct * (100 - level);
    } else {
        eta = secPerPct * (TAPER_START - level)
            + secPerPct * TAPER_FACTOR * (100 - TAPER_START);
    }

    int mins = (int)ceil(eta / 60.0);
    if (mins < 1) return @"Almost full";
    if (mins < 60) return [NSString stringWithFormat:@"~%d min to full", mins];
    return [NSString stringWithFormat:@"~%dh %02dm to full", mins / 60, mins % 60];
}

static void CTLayout(void) {
    CGFloat screenW = [UIScreen mainScreen].bounds.size.width;
    CGPoint off = CTOffset();

    [gLabel sizeToFit];
    CGFloat w = gLabel.bounds.size.width + 14.0;
    gPill.frame = CGRectMake((screenW - w) / 2.0 + off.x,
                             PILL_Y + off.y, w, PILL_HEIGHT);
    gLabel.frame = gPill.bounds;
    gWindow.frame = CGRectMake(0, 0, screenW, PILL_Y + off.y + PILL_HEIGHT + 4.0);
}

static void CTUpdate(void) {
    if (!gWindow) return;

    if (!CTCharging()) {
        gLastLevel = -1;
        gWindow.hidden = YES;
        return;
    }

    int level = CTLevel();
    if (level < 0) { gWindow.hidden = YES; return; }

    if (gLastLevel < 0) CTReset();

    if (level > gLastLevel) {
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        int steps = level - gLastLevel;
        // The first step after plugging in started part-way through a
        // percent, so it is only used as the starting point.
        if (gHaveAnchor) {
            double perPct = (now - gLastStep) / steps;
            if (perPct > 0 && perPct < STALL_SECONDS) {
                [gSamples addObject:@(perPct)];
                while (gSamples.count > MAX_SAMPLES) [gSamples removeObjectAtIndex:0];
            }
        }
        gHaveAnchor = YES;
        gLastStep = now;
        gLastLevel = level;
    } else if (level < gLastLevel) {
        // Draining while plugged in: start the estimate over.
        CTReset();
    }

    gLabel.text = CTText(level);
    CTLayout();
    gWindow.hidden = NO;
}

static void CTSetup(void) {
    if (gWindow) return;

    gSamples = [NSMutableArray array];
    [UIDevice currentDevice].batteryMonitoringEnabled = YES;

    CGFloat screenW = [UIScreen mainScreen].bounds.size.width;
    CGRect frame = CGRectMake(0, 0, screenW, PILL_Y + PILL_HEIGHT + 4.0);

    // On iOS 13+ a window normally needs a scene to be drawn. Use one if
    // SpringBoard has one, otherwise fall back to a plain window.
    UIWindowScene *scene = nil;
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        if ([s isKindOfClass:[UIWindowScene class]]) {
            scene = (UIWindowScene *)s;
            break;
        }
    }
    if (scene) {
        gWindow = [[CTWindow alloc] initWithWindowScene:scene];
        gWindow.frame = frame;
    } else {
        gWindow = [[CTWindow alloc] initWithFrame:frame];
    }
    gWindow.windowLevel = 10000;
    // Private flag that lets SpringBoard windows draw above the lock screen.
    if ([gWindow respondsToSelector:@selector(_setSecure:)]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(gWindow, @selector(_setSecure:), YES);
    }
    gWindow.backgroundColor = [UIColor clearColor];
    gWindow.userInteractionEnabled = NO;

    UIViewController *vc = [[UIViewController alloc] init];
    vc.view.backgroundColor = [UIColor clearColor];
    vc.view.userInteractionEnabled = NO;
    gWindow.rootViewController = vc;

    gPill = [[UIView alloc] init];
    gPill.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.55];
    gPill.layer.cornerRadius = PILL_HEIGHT / 2.0;
    gPill.layer.masksToBounds = YES;
    gPill.userInteractionEnabled = NO;

    gLabel = [[UILabel alloc] init];
    gLabel.textColor = [UIColor whiteColor];
    gLabel.textAlignment = NSTextAlignmentCenter;
    gLabel.font = [UIFont monospacedDigitSystemFontOfSize:FONT_SIZE weight:UIFontWeightMedium];
    [gPill addSubview:gLabel];
    [vc.view addSubview:gPill];

    // Flash a short message after a respring so you can tell the tweak loaded.
    gLabel.text = @"ChargeTimeLeft loaded";
    CTLayout();
    gWindow.hidden = NO;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{ CTUpdate(); });

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    NSOperationQueue *main = [NSOperationQueue mainQueue];
    [nc addObserverForName:UIDeviceBatteryLevelDidChangeNotification
                    object:nil queue:main
                usingBlock:^(NSNotification *n) { CTUpdate(); }];
    [nc addObserverForName:UIDeviceBatteryStateDidChangeNotification
                    object:nil queue:main
                usingBlock:^(NSNotification *n) { CTUpdate(); }];

#if DEBUG_VIBRATE
    AudioServicesPlaySystemSound(kSystemSoundID_Vibrate);
#endif
}

%hook SpringBoard
- (void)applicationDidFinishLaunching:(id)application {
    %orig;
    dispatch_async(dispatch_get_main_queue(), ^{ CTSetup(); });
}
%end

%ctor {
    %init;
    // Fallback in case applicationDidFinishLaunching: was already past.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{ CTSetup(); });
}
