#import "CPStepperCell.h"
#import <UIKit/UIKit.h>
#import <Preferences/PSSpecifier.h>

// NSDistributedNotificationCenter is private on iOS; declare it locally (same
// pattern the tweak uses) so the settings change reaches the tweak's observer.
@interface NSDistributedNotificationCenter : NSNotificationCenter
+ (instancetype)defaultCenter;
- (void)postNotificationName:(NSString *)name object:(NSString *)object userInfo:(NSDictionary *)info;
@end

// Unified fine-adjust cell: a UISlider + numeric label + UIStepper (step 0.1)
// that all share ONE value. Dragging the slider moves the stepper and the
// number; tapping/holding +/- moves the slider and the number. There is only
// one value, so they can never drift apart (fixes the 1.0.7 "each writes its
// own" bug where a system PSSliderCell and a separate CPStepperCell both
// wrote the same key without talking to each other).
@interface CPStepperCell ()
@property (nonatomic, strong) UISlider *slider;
@property (nonatomic, strong) UIStepper *stepper;
@property (nonatomic, strong) UILabel *valueLabel;
@property (nonatomic, assign) double minVal;
@property (nonatomic, assign) double maxVal;
@property (nonatomic, copy) NSString *prefKey;
@end

@implementation CPStepperCell

static id CPPref(id key, id def) {
    CFStringRef k = (__bridge CFStringRef)key;
    CFStringRef d = CFSTR("com.123bnb.carplaydate");
    CFPropertyListRef v = CFPreferencesCopyAppValue(k, d);
    if (v) return CFBridgingRelease(v);
    return def;
}
static void CPSet(id key, id value) {
    CFStringRef k = (__bridge CFStringRef)key;
    CFStringRef d = CFSTR("com.123bnb.carplaydate");
    CFPreferencesSetAppValue(k, (__bridge CFPropertyListRef)value, d);
    CFPreferencesAppSynchronize(d);
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style
              reuseIdentifier:(NSString *)reuseIdentifier
                    specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier specifier:specifier];
    if (self) {
        id keyObj = [specifier propertyForKey:@"key"];
        NSString *key = [keyObj isKindOfClass:[NSString class]] ? keyObj : nil;
        self.prefKey = key;
        id minObj = [specifier propertyForKey:@"min"];
        id maxObj = [specifier propertyForKey:@"max"];
        id defObj = [specifier propertyForKey:@"default"];
        double mn = minObj ? [minObj doubleValue] : (defObj ? [defObj doubleValue] - 100 : 0);
        double mx = maxObj ? [maxObj doubleValue] : (defObj ? [defObj doubleValue] + 100 : 20);
        self.minVal = mn;
        self.maxVal = mx;
        double cur = defObj ? [defObj doubleValue] : mn;
        id stored = key ? CPPref(key, nil) : nil;
        if ([stored isKindOfClass:[NSNumber class]]) cur = [stored doubleValue];
        else if ([stored isKindOfClass:[NSString class]]) cur = [stored doubleValue];
        cur = round(cur * 10.0) / 10.0;
        if (cur < mn) cur = mn;
        if (cur > mx) cur = mx;

        // Slider (drag for coarse/fast changes).
        UISlider *sl = [[UISlider alloc] init];
        sl.minimumValue = mn;
        sl.maximumValue = mx;
        sl.value = cur;
        sl.continuous = YES;
        sl.translatesAutoresizingMaskIntoConstraints = NO;
        [sl addTarget:self action:@selector(sliderChanged:) forControlEvents:UIControlEventValueChanged];
        [self.contentView addSubview:sl];
        self.slider = sl;

        // Stepper (tap / hold for ±0.1 fine adjustments, native autorepeat).
        UIStepper *st = [[UIStepper alloc] init];
        st.minimumValue = mn;
        st.maximumValue = mx;
        st.stepValue = 0.1;
        st.value = cur;
        st.continuous = YES;
        st.autorepeat = YES;
        st.wraps = NO;
        st.translatesAutoresizingMaskIntoConstraints = NO;
        [st addTarget:self action:@selector(stepped:) forControlEvents:UIControlEventValueChanged];
        [self.contentView addSubview:st];
        self.stepper = st;

        // Numeric readout.
        UILabel *val = [[UILabel alloc] init];
        val.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        val.textColor = [UIColor colorWithRed:0.0 green:0.478 blue:1.0 alpha:1.0];
        val.textAlignment = NSTextAlignmentRight;
        val.minimumScaleFactor = 0.7;
        val.adjustsFontSizeToFitWidth = YES;
        val.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:val];
        self.valueLabel = val;

        // Layout: leave ~120pt on the left for the specifier's title label.
        [NSLayoutConstraint activateConstraints:@[
            [st.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-12],
            [st.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [val.trailingAnchor constraintEqualToAnchor:st.leadingAnchor constant:-8],
            [val.centerYAnchor constraintEqualToAnchor:st.centerYAnchor],
            [val.widthAnchor constraintGreaterThanOrEqualToConstant:44],
            [sl.trailingAnchor constraintEqualToAnchor:val.leadingAnchor constant:-8],
            [sl.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:120],
            [sl.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
        ]];

        // Initial state: sync all three, do NOT write (avoid clobbering stored pref).
        [self commitValue:cur syncSlider:YES syncStepper:YES write:NO];
    }
    return self;
}

// Round to 0.1, clamp to [min,max], sync the controls that didn't originate the
// change, update the readout, and (when write=YES) persist + notify the tweak.
- (void)commitValue:(double)raw syncSlider:(BOOL)syncSlider syncStepper:(BOOL)syncStepper write:(BOOL)write {
    double v = round(raw * 10.0) / 10.0;
    if (v < self.minVal) v = self.minVal;
    if (v > self.maxVal) v = self.maxVal;
    if (syncSlider) self.slider.value = v;
    if (syncStepper) self.stepper.value = v;
    if (fabs(v - round(v)) < 0.0001)
        self.valueLabel.text = [NSString stringWithFormat:@"%ld", (long)round(v)];
    else
        self.valueLabel.text = [NSString stringWithFormat:@"%.1f", v];
    if (write) {
        if (self.prefKey) CPSet(self.prefKey, @(v));
        [[NSDistributedNotificationCenter defaultCenter]
            postNotificationName:@"com.123bnb.carplaydate.refresh" object:nil userInfo:nil];
    }
}

- (void)sliderChanged:(UISlider *)sender {
    // Slider is the source; sync stepper + readout, don't re-set the slider
    // under the user's finger.
    [self commitValue:sender.value syncSlider:NO syncStepper:YES write:YES];
}

- (void)stepped:(UIStepper *)sender {
    // Stepper is the source; sync slider + readout.
    [self commitValue:sender.value syncSlider:YES syncStepper:NO write:YES];
}

@end
