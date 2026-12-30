#import "CPClockCell.h"
#import <UIKit/UIKit.h>

// Live date preview cell — equivalent of original AirawClock (height 80).
// Reads the SAME preference domain the tweak reads, so changing the format /
// locale fields updates this preview. Refreshes once per second.
@interface CPClockCell ()
@property (nonatomic, strong) UILabel *previewLabel;
@property (nonatomic, strong) NSTimer *tick;
@end

@implementation CPClockCell

static id CPPref(id key, id def) {
    CFStringRef k = (__bridge CFStringRef)key;
    CFStringRef d = CFSTR("com.123bnb.carplaydate");
    CFPropertyListRef v = CFPreferencesCopyAppValue(k, d);
    if (v) return CFBridgingRelease(v);
    return def;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style
              reuseIdentifier:(NSString *)reuseIdentifier
                    specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier specifier:specifier];
    if (self) {
        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectZero];
        lbl.translatesAutoresizingMaskIntoConstraints = NO;
        lbl.textAlignment = NSTextAlignmentCenter;
        // Fix: never truncate. Show every "@"-separated segment on its own line,
        // no auto-shrink, no ellipsis. Cell height in Root.plist is enlarged to fit.
        lbl.numberOfLines = 0;
        lbl.adjustsFontSizeToFitWidth = NO;
        lbl.lineBreakMode = NSLineBreakByWordWrapping;
        lbl.text = @"—";
        [self.contentView addSubview:lbl];
        self.previewLabel = lbl;
        [NSLayoutConstraint activateConstraints:@[
            [lbl.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:8],
            [lbl.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-8],
            [lbl.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:6],
            [lbl.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-6],
        ]];
        [self refreshPreview];
        self.tick = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                     target:self
                                                   selector:@selector(refreshPreview)
                                                   userInfo:nil
                                                    repeats:YES];
    }
    return self;
}

- (void)refreshPreview {
    NSString *fmt = CPPref(@"kDateFormat", @"HH:mm:ss");
    if (![fmt isKindOfClass:[NSString class]] || fmt.length == 0) fmt = @"HH:mm:ss";
    fmt = [fmt stringByReplacingOccurrencesOfString:@"@" withString:@"\n"];
    NSString *loc = CPPref(@"kLocation", @"zh_CN");
    if (![loc isKindOfClass:[NSString class]] || loc.length == 0) loc = @"zh_CN";
    NSInteger fs = [CPPref(@"kFontSize", @8) integerValue];
    if (fs < 0) fs = 0;
    if (fs > 20) fs = 20;
    // Preview uses a legible fixed size (independent of the tiny status-bar size).
    // Scale down a bit when there are many segments so all lines fit the cell.
    NSUInteger segCount = [[fmt componentsSeparatedByString:@"\n"] count];
    CGFloat previewSize = segCount >= 4 ? 17.0 : (segCount == 3 ? 21.0 : 26.0);

    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    @try {
        df.locale = [[NSLocale alloc] initWithLocaleIdentifier:loc];
        df.dateFormat = fmt;
    } @catch (__unused NSException *e) {
        df.locale = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
        df.dateFormat = @"HH:mm:ss";
    }
    NSString *text = [df stringFromDate:[NSDate date]];
    if (text.length == 0) text = @"—";
    self.previewLabel.text = text;
    self.previewLabel.font = [UIFont systemFontOfSize:previewSize weight:UIFontWeightSemibold];
}

- (void)dealloc {
    [_tick invalidate];
    _tick = nil;
}

@end
