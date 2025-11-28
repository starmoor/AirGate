#import "AGAppTheme.h"
#import "AGAdapterHelper.h"
#import "AGRpcClient.h"

void AGRpcAsync(NSString *method,
                NSDictionary *params,
                void (^completion)(NSDictionary *result, NSDictionary *rawResp, NSString *errorMessage)) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *err = nil;
        NSDictionary *resp = AGRpcCall(method, params ?: @{}, &err);
        NSString *errMsg = AGExtractRpcError(resp, err);
        NSDictionary *res = [resp[@"result"] isKindOfClass:[NSDictionary class]] ? resp[@"result"] : nil;
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(res, resp, errMsg);
            });
        }
    });
}

NSString *AGFormatSpeed(uint64_t bps) {
    if (bps < 1024) return [NSString stringWithFormat:@"%llu B/s", bps];
    if (bps < 1024ULL * 1024) return [NSString stringWithFormat:@"%.1f KB/s", bps / 1024.0];
    if (bps < 1024ULL * 1024 * 1024) return [NSString stringWithFormat:@"%.2f MB/s", bps / (1024.0 * 1024.0)];
    return [NSString stringWithFormat:@"%.2f GB/s", bps / (1024.0 * 1024.0 * 1024.0)];
}

static UIColor *AGDynamicColor(UIColor *light, UIColor *dark) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *tc) {
        return (tc.userInterfaceStyle == UIUserInterfaceStyleDark) ? dark : light;
    }];
}

@implementation AGTheme

+ (UIColor *)canvasColor {
    return AGDynamicColor([UIColor colorWithRed:0.95 green:0.96 blue:0.98 alpha:1.0],
                          [UIColor colorWithRed:0.043 green:0.055 blue:0.078 alpha:1.0]);
}

+ (UIColor *)cardColor {
    return AGDynamicColor([UIColor colorWithWhite:1.0 alpha:1.0],
                          [UIColor colorWithRed:0.086 green:0.106 blue:0.145 alpha:1.0]);
}

+ (UIColor *)elevatedCardColor {
    return AGDynamicColor([UIColor colorWithRed:0.965 green:0.973 blue:0.988 alpha:1.0],
                          [UIColor colorWithRed:0.122 green:0.149 blue:0.204 alpha:1.0]);
}

+ (UIColor *)cardBorderColor {
    return AGDynamicColor([UIColor colorWithRed:0.06 green:0.09 blue:0.16 alpha:0.07],
                          [UIColor colorWithWhite:1.0 alpha:0.08]);
}

+ (UIColor *)separatorColor {
    return AGDynamicColor([UIColor colorWithRed:0.06 green:0.09 blue:0.16 alpha:0.08],
                          [UIColor colorWithWhite:1.0 alpha:0.09]);
}

+ (UIColor *)accentBlue {
    return AGDynamicColor([UIColor colorWithRed:0.145 green:0.388 blue:0.922 alpha:1.0],
                          [UIColor colorWithRed:0.231 green:0.510 blue:0.965 alpha:1.0]);
}

+ (UIColor *)accentEmerald {
    return AGDynamicColor([UIColor colorWithRed:0.020 green:0.588 blue:0.412 alpha:1.0],
                          [UIColor colorWithRed:0.204 green:0.827 blue:0.600 alpha:1.0]);
}

+ (UIColor *)accentViolet {
    return AGDynamicColor([UIColor colorWithRed:0.486 green:0.227 blue:0.929 alpha:1.0],
                          [UIColor colorWithRed:0.655 green:0.545 blue:0.980 alpha:1.0]);
}

+ (UIColor *)accentAmber {
    return AGDynamicColor([UIColor colorWithRed:0.851 green:0.467 blue:0.024 alpha:1.0],
                          [UIColor colorWithRed:0.984 green:0.749 blue:0.141 alpha:1.0]);
}

+ (UIColor *)accentRose {
    return AGDynamicColor([UIColor colorWithRed:0.882 green:0.114 blue:0.282 alpha:1.0],
                          [UIColor colorWithRed:0.984 green:0.443 blue:0.522 alpha:1.0]);
}

+ (UIColor *)accentCyan {
    return AGDynamicColor([UIColor colorWithRed:0.031 green:0.569 blue:0.698 alpha:1.0],
                          [UIColor colorWithRed:0.133 green:0.827 blue:0.933 alpha:1.0]);
}

+ (UIColor *)textPrimary {
    return [UIColor labelColor];
}

+ (UIColor *)textSecondary {
    return [UIColor secondaryLabelColor];
}

+ (UIColor *)textTertiary {
    return [UIColor tertiaryLabelColor];
}

+ (UIFont *)fontTitle:(CGFloat)size {
    return [self fontRounded:size weight:UIFontWeightBold];
}

+ (UIFont *)fontRounded:(CGFloat)size weight:(UIFontWeight)weight {
    UIFont *base = [UIFont systemFontOfSize:size weight:weight];
    UIFontDescriptor *desc = [base.fontDescriptor fontDescriptorWithDesign:UIFontDescriptorSystemDesignRounded];
    return desc ? [UIFont fontWithDescriptor:desc size:size] : base;
}

+ (UIFont *)fontBody:(CGFloat)size weight:(UIFontWeight)weight {
    return [UIFont systemFontOfSize:size weight:weight];
}

+ (UIFont *)fontMono:(CGFloat)size weight:(UIFontWeight)weight {
    return [UIFont monospacedSystemFontOfSize:size weight:weight];
}

+ (void)hapticLight {
    UIImpactFeedbackGenerator *g = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [g impactOccurred];
}

+ (void)hapticMedium {
    UIImpactFeedbackGenerator *g = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [g impactOccurred];
}

+ (void)hapticSuccess {
    UINotificationFeedbackGenerator *g = [[UINotificationFeedbackGenerator alloc] init];
    [g notificationOccurred:UINotificationFeedbackTypeSuccess];
}

+ (void)hapticWarning {
    UINotificationFeedbackGenerator *g = [[UINotificationFeedbackGenerator alloc] init];
    [g notificationOccurred:UINotificationFeedbackTypeWarning];
}

+ (UIView *)makeCardView {
    AGCardView *v = [[AGCardView alloc] init];
    v.translatesAutoresizingMaskIntoConstraints = NO;
    return v;
}

+ (void)styleCardLayer:(UIView *)view {
    view.backgroundColor = [self cardColor];
    view.layer.cornerRadius = 18.0;
    view.layer.cornerCurve = kCACornerCurveContinuous;
    view.layer.borderWidth = 0.75;
    view.layer.borderColor = [[self cardBorderColor] resolvedColorWithTraitCollection:view.traitCollection].CGColor;
}

+ (UIView *)makePillBadgeWithText:(NSString *)text color:(UIColor *)color {
    return [AGPillLabel pillWithText:text color:color];
}

+ (UIView *)makeIconTile:(NSString *)symbolName color:(UIColor *)color size:(CGFloat)size {
    UIView *tile = [[UIView alloc] init];
    tile.translatesAutoresizingMaskIntoConstraints = NO;
    tile.backgroundColor = [color colorWithAlphaComponent:0.14];
    tile.layer.cornerRadius = size * 0.28;
    tile.layer.cornerCurve = kCACornerCurveContinuous;
    [NSLayoutConstraint activateConstraints:@[
        [tile.widthAnchor constraintEqualToConstant:size],
        [tile.heightAnchor constraintEqualToConstant:size],
    ]];
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:size * 0.48 weight:UIImageSymbolWeightSemibold];
    UIImageView *iv = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbolName withConfiguration:cfg]];
    iv.translatesAutoresizingMaskIntoConstraints = NO;
    iv.tintColor = color;
    iv.contentMode = UIViewContentModeScaleAspectFit;
    [tile addSubview:iv];
    [NSLayoutConstraint activateConstraints:@[
        [iv.centerXAnchor constraintEqualToAnchor:tile.centerXAnchor],
        [iv.centerYAnchor constraintEqualToAnchor:tile.centerYAnchor],
    ]];
    return tile;
}

+ (UILabel *)makeSectionHeader:(NSString *)title {
    UILabel *lbl = [[UILabel alloc] init];
    lbl.translatesAutoresizingMaskIntoConstraints = NO;
    lbl.text = title;
    lbl.font = [self fontRounded:13.0 weight:UIFontWeightBold];
    lbl.textColor = [self textSecondary];
    return lbl;
}

+ (void)showToast:(NSString *)message inView:(UIView *)view isError:(BOOL)isError {
    if (!view || message.length == 0) return;
    UIView *toast = [[UIView alloc] init];
    toast.translatesAutoresizingMaskIntoConstraints = NO;
    toast.backgroundColor = isError
        ? [[self accentRose] colorWithAlphaComponent:0.95]
        : AGDynamicColor([UIColor colorWithRed:0.10 green:0.12 blue:0.16 alpha:0.94],
                         [UIColor colorWithRed:0.18 green:0.22 blue:0.30 alpha:0.96]);
    toast.layer.cornerRadius = 14.0;
    toast.layer.cornerCurve = kCACornerCurveContinuous;
    toast.layer.shadowColor = [UIColor blackColor].CGColor;
    toast.layer.shadowOpacity = 0.18;
    toast.layer.shadowRadius = 12.0;
    toast.layer.shadowOffset = CGSizeMake(0, 4);
    toast.alpha = 0;

    UILabel *lbl = [[UILabel alloc] init];
    lbl.translatesAutoresizingMaskIntoConstraints = NO;
    lbl.text = message;
    lbl.font = [self fontBody:13.5 weight:UIFontWeightSemibold];
    lbl.textColor = [UIColor whiteColor];
    lbl.numberOfLines = 2;
    lbl.textAlignment = NSTextAlignmentCenter;
    [toast addSubview:lbl];

    [view addSubview:toast];
    [NSLayoutConstraint activateConstraints:@[
        [lbl.topAnchor constraintEqualToAnchor:toast.topAnchor constant:10],
        [lbl.bottomAnchor constraintEqualToAnchor:toast.bottomAnchor constant:-10],
        [lbl.leadingAnchor constraintEqualToAnchor:toast.leadingAnchor constant:16],
        [lbl.trailingAnchor constraintEqualToAnchor:toast.trailingAnchor constant:-16],
        [toast.centerXAnchor constraintEqualToAnchor:view.centerXAnchor],
        [toast.leadingAnchor constraintGreaterThanOrEqualToAnchor:view.leadingAnchor constant:24],
        [toast.trailingAnchor constraintLessThanOrEqualToAnchor:view.trailingAnchor constant:-24],
        [toast.bottomAnchor constraintEqualToAnchor:view.safeAreaLayoutGuide.bottomAnchor constant:-16],
    ]];

    toast.transform = CGAffineTransformMakeTranslation(0, 14);
    [UIView animateWithDuration:0.24 delay:0 usingSpringWithDamping:0.85 initialSpringVelocity:0.6 options:0 animations:^{
        toast.alpha = 1.0;
        toast.transform = CGAffineTransformIdentity;
    } completion:^(BOOL finished) {
        [UIView animateWithDuration:0.25 delay:2.1 options:UIViewAnimationOptionCurveEaseIn animations:^{
            toast.alpha = 0.0;
            toast.transform = CGAffineTransformMakeTranslation(0, 8);
        } completion:^(BOOL done) {
            [toast removeFromSuperview];
        }];
    }];
}

@end

@implementation AGCardView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        [AGTheme styleCardLayer:self];
    }
    return self;
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    UIColor *border = self.customBorderColor ?: [AGTheme cardBorderColor];
    self.layer.borderColor = [border resolvedColorWithTraitCollection:self.traitCollection].CGColor;
}

- (void)setCustomBorderColor:(UIColor *)customBorderColor {
    _customBorderColor = customBorderColor;
    UIColor *border = customBorderColor ?: [AGTheme cardBorderColor];
    self.layer.borderColor = [border resolvedColorWithTraitCollection:self.traitCollection].CGColor;
}

@end

@implementation AGPillLabel

+ (instancetype)pillWithText:(NSString *)text color:(UIColor *)color {
    AGPillLabel *p = [[AGPillLabel alloc] init];
    p.translatesAutoresizingMaskIntoConstraints = NO;
    p.contentInsets = UIEdgeInsetsMake(3, 8, 3, 8);
    p.font = [AGTheme fontRounded:11.5 weight:UIFontWeightSemibold];
    p.textAlignment = NSTextAlignmentCenter;
    p.clipsToBounds = YES;
    p.layer.cornerRadius = 8.0;
    p.layer.cornerCurve = kCACornerCurveContinuous;
    [p applyText:text color:color];
    return p;
}

- (void)applyText:(NSString *)text color:(UIColor *)color {
    self.text = text;
    self.textColor = color;
    self.backgroundColor = [color colorWithAlphaComponent:0.14];
    [self invalidateIntrinsicContentSize];
}

- (void)drawTextInRect:(CGRect)rect {
    [super drawTextInRect:UIEdgeInsetsInsetRect(rect, self.contentInsets)];
}

- (CGSize)intrinsicContentSize {
    CGSize s = [super intrinsicContentSize];
    if (self.text.length == 0) return CGSizeZero;
    return CGSizeMake(s.width + self.contentInsets.left + self.contentInsets.right,
                      s.height + self.contentInsets.top + self.contentInsets.bottom);
}

@end
