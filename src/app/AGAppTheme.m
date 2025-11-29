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

UIImage *AGProSymbol(NSString *name, CGFloat pointSize, UIImageSymbolWeight weight, UIColor *tint) {
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:pointSize weight:weight];
    if (tint) {
        cfg = [cfg configurationByApplyingConfiguration:[UIImageSymbolConfiguration configurationWithHierarchicalColor:tint]];
    }
    return [UIImage systemImageNamed:name withConfiguration:cfg];
}

static UIColor *AGDynamicColor(UIColor *light, UIColor *dark) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *tc) {
        return (tc.userInterfaceStyle == UIUserInterfaceStyleDark) ? dark : light;
    }];
}

#pragma mark - AGTheme

@implementation AGTheme

+ (UIColor *)canvasColor       { return [UIColor systemGroupedBackgroundColor]; }
+ (UIColor *)cardColor         { return [UIColor secondarySystemGroupedBackgroundColor]; }
+ (UIColor *)elevatedCardColor { return [UIColor tertiarySystemGroupedBackgroundColor]; }
+ (UIColor *)separatorColor    { return [UIColor separatorColor]; }

+ (UIColor *)cardBorderColor {
    return AGDynamicColor([UIColor colorWithWhite:0.0 alpha:0.04],
                          [UIColor colorWithWhite:1.0 alpha:0.09]);
}

+ (UIColor *)accentBlue    { return [UIColor systemBlueColor]; }
+ (UIColor *)accentEmerald { return [UIColor systemGreenColor]; }
+ (UIColor *)accentViolet  { return [UIColor systemIndigoColor]; }
+ (UIColor *)accentAmber   { return [UIColor systemOrangeColor]; }
+ (UIColor *)accentRose    { return [UIColor systemPinkColor]; }
+ (UIColor *)accentCyan    { return [UIColor systemTealColor]; }

+ (UIColor *)textPrimary   { return [UIColor labelColor]; }
+ (UIColor *)textSecondary { return [UIColor secondaryLabelColor]; }
+ (UIColor *)textTertiary  { return [UIColor tertiaryLabelColor]; }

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

+ (UIFont *)fontTabular:(CGFloat)size weight:(UIFontWeight)weight {
    return [UIFont monospacedDigitSystemFontOfSize:size weight:weight];
}

+ (void)hapticLight   { [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred]; }
+ (void)hapticMedium  { [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred]; }
+ (void)hapticSuccess { [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeSuccess]; }
+ (void)hapticWarning { [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeWarning]; }

+ (UIView *)makeIconBadge:(NSString *)symbol color:(UIColor *)color size:(CGFloat)size {
    UIView *box = [[UIView alloc] init];
    box.translatesAutoresizingMaskIntoConstraints = NO;
    box.backgroundColor = [color colorWithAlphaComponent:0.13];
    box.layer.cornerRadius = size * 0.30;
    box.layer.cornerCurve = kCACornerCurveContinuous;
    box.userInteractionEnabled = NO;
    [NSLayoutConstraint activateConstraints:@[
        [box.widthAnchor constraintEqualToConstant:size],
        [box.heightAnchor constraintEqualToConstant:size],
    ]];
    UIImageView *iv = [[UIImageView alloc] initWithImage:AGProSymbol(symbol, size * 0.48, UIImageSymbolWeightSemibold, color)];
    iv.translatesAutoresizingMaskIntoConstraints = NO;
    iv.contentMode = UIViewContentModeScaleAspectFit;
    [box addSubview:iv];
    [NSLayoutConstraint activateConstraints:@[
        [iv.centerXAnchor constraintEqualToAnchor:box.centerXAnchor],
        [iv.centerYAnchor constraintEqualToAnchor:box.centerYAnchor],
    ]];
    return box;
}

+ (UILabel *)makeEyebrow:(NSString *)title {
    UILabel *lbl = [[UILabel alloc] init];
    lbl.translatesAutoresizingMaskIntoConstraints = NO;
    lbl.attributedText = [[NSAttributedString alloc] initWithString:title attributes:@{
        NSFontAttributeName: [self fontBody:12.0 weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName: [self textSecondary],
        NSKernAttributeName: @(0.5),
    }];
    return lbl;
}

+ (UIView *)makeSectionHeaderRow:(NSString *)title actionTitle:(NSString *)actionTitle target:(id)target action:(SEL)action {
    UIView *row = [[UIView alloc] init];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *eyebrow = [self makeEyebrow:title];
    [row addSubview:eyebrow];
    [NSLayoutConstraint activateConstraints:@[
        [eyebrow.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:6],
        [eyebrow.topAnchor constraintEqualToAnchor:row.topAnchor constant:2],
        [eyebrow.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:-2],
    ]];
    if (actionTitle.length > 0 && target && action) {
        UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
        cfg.contentInsets = NSDirectionalEdgeInsetsZero;
        cfg.attributedTitle = [[NSAttributedString alloc] initWithString:actionTitle attributes:@{
            NSFontAttributeName: [self fontBody:13.0 weight:UIFontWeightSemibold],
            NSForegroundColorAttributeName: [self accentBlue],
        }];
        UIButton *btn = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
        btn.translatesAutoresizingMaskIntoConstraints = NO;
        [btn addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
        [row addSubview:btn];
        [NSLayoutConstraint activateConstraints:@[
            [btn.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-4],
            [btn.centerYAnchor constraintEqualToAnchor:eyebrow.centerYAnchor],
        ]];
    }
    return row;
}

+ (UIView *)makeDivider {
    UIView *d = [[UIView alloc] init];
    d.translatesAutoresizingMaskIntoConstraints = NO;
    d.backgroundColor = [[self separatorColor] colorWithAlphaComponent:0.55];
    [d.heightAnchor constraintEqualToConstant:0.5].active = YES;
    return d;
}

+ (void)showToast:(NSString *)message inView:(UIView *)view isError:(BOOL)isError {
    if (!view || message.length == 0) return;
    UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial]];
    blur.translatesAutoresizingMaskIntoConstraints = NO;
    blur.layer.cornerRadius = 18.0;
    blur.layer.cornerCurve = kCACornerCurveContinuous;
    blur.clipsToBounds = YES;
    blur.layer.borderWidth = 0.5;
    blur.layer.borderColor = (isError ? [[self accentRose] colorWithAlphaComponent:0.55] : [self cardBorderColor]).CGColor;
    blur.alpha = 0;

    UIImageView *icon = [[UIImageView alloc] initWithImage:AGProSymbol(isError ? @"exclamationmark.circle.fill" : @"checkmark.circle.fill",
                                                                       16, UIImageSymbolWeightSemibold,
                                                                       isError ? [self accentRose] : [self accentEmerald])];
    icon.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *lbl = [[UILabel alloc] init];
    lbl.translatesAutoresizingMaskIntoConstraints = NO;
    lbl.text = message;
    lbl.font = [self fontBody:13.5 weight:UIFontWeightSemibold];
    lbl.textColor = [self textPrimary];
    lbl.numberOfLines = 2;

    [blur.contentView addSubview:icon];
    [blur.contentView addSubview:lbl];
    [view addSubview:blur];

    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:blur.contentView.leadingAnchor constant:14],
        [icon.centerYAnchor constraintEqualToAnchor:blur.contentView.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:18],
        [icon.heightAnchor constraintEqualToConstant:18],
        [lbl.topAnchor constraintEqualToAnchor:blur.contentView.topAnchor constant:11],
        [lbl.bottomAnchor constraintEqualToAnchor:blur.contentView.bottomAnchor constant:-11],
        [lbl.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:8],
        [lbl.trailingAnchor constraintEqualToAnchor:blur.contentView.trailingAnchor constant:-16],
        [blur.centerXAnchor constraintEqualToAnchor:view.centerXAnchor],
        [blur.leadingAnchor constraintGreaterThanOrEqualToAnchor:view.leadingAnchor constant:24],
        [blur.trailingAnchor constraintLessThanOrEqualToAnchor:view.trailingAnchor constant:-24],
        [blur.bottomAnchor constraintEqualToAnchor:view.safeAreaLayoutGuide.bottomAnchor constant:-14],
    ]];

    blur.transform = CGAffineTransformMakeTranslation(0, 12);
    [UIView animateWithDuration:0.26 delay:0 usingSpringWithDamping:0.84 initialSpringVelocity:0.6 options:0 animations:^{
        blur.alpha = 1.0;
        blur.transform = CGAffineTransformIdentity;
    } completion:^(BOOL finished) {
        [UIView animateWithDuration:0.22 delay:2.0 options:UIViewAnimationOptionCurveEaseIn animations:^{
            blur.alpha = 0.0;
            blur.transform = CGAffineTransformMakeTranslation(0, 8);
        } completion:^(BOOL done) {
            [blur removeFromSuperview];
        }];
    }];
}

@end

#pragma mark - AGCardView

@implementation AGCardView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.backgroundColor = [AGTheme cardColor];
        self.layer.cornerRadius = 20.0;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        [self updateAppearance];
    }
    return self;
}

- (void)updateAppearance {
    BOOL dark = (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    UIColor *border = self.customBorderColor ?: [AGTheme cardBorderColor];
    self.layer.borderWidth = dark ? 0.75 : (self.customBorderColor ? 1.0 : 0.5);
    self.layer.borderColor = [border resolvedColorWithTraitCollection:self.traitCollection].CGColor;
    self.layer.shadowColor = [UIColor blackColor].CGColor;
    self.layer.shadowOpacity = dark ? 0.0 : 0.045;
    self.layer.shadowRadius = 14.0;
    self.layer.shadowOffset = CGSizeMake(0, 4);
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    [self updateAppearance];
}

- (void)setCustomBorderColor:(UIColor *)customBorderColor {
    _customBorderColor = customBorderColor;
    [self updateAppearance];
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    if (!self.interactive) return;
    [UIView animateWithDuration:0.18 delay:0 usingSpringWithDamping:0.75 initialSpringVelocity:0.5 options:UIViewAnimationOptionAllowUserInteraction animations:^{
        self.transform = highlighted ? CGAffineTransformMakeScale(0.972, 0.972) : CGAffineTransformIdentity;
        self.alpha = highlighted ? 0.92 : 1.0;
    } completion:nil];
}

@end

#pragma mark - AGPillLabel

@implementation AGPillLabel

+ (instancetype)pillWithText:(NSString *)text color:(UIColor *)color {
    AGPillLabel *p = [[AGPillLabel alloc] init];
    p.translatesAutoresizingMaskIntoConstraints = NO;
    p.contentInsets = UIEdgeInsetsMake(3, 8, 3, 8);
    p.font = [AGTheme fontRounded:11.0 weight:UIFontWeightSemibold];
    p.textAlignment = NSTextAlignmentCenter;
    p.clipsToBounds = YES;
    p.layer.cornerRadius = 7.5;
    p.layer.cornerCurve = kCACornerCurveContinuous;
    [p applyText:text color:color];
    return p;
}

- (void)applyText:(NSString *)text color:(UIColor *)color {
    self.text = text;
    self.textColor = color;
    self.backgroundColor = [color colorWithAlphaComponent:0.13];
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

#pragma mark - AGCapsuleToggle (Control-Center Style)

@interface AGCapsuleToggle ()
@property (nonatomic, strong) UIView *iconCircle;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subLabel;
@end

@implementation AGCapsuleToggle

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.layer.cornerRadius = 16.0;
        self.layer.cornerCurve = kCACornerCurveContinuous;

        self.iconCircle = [[UIView alloc] init];
        self.iconCircle.translatesAutoresizingMaskIntoConstraints = NO;
        self.iconCircle.layer.cornerRadius = 17.0;
        self.iconCircle.userInteractionEnabled = NO;

        self.iconView = [[UIImageView alloc] init];
        self.iconView.translatesAutoresizingMaskIntoConstraints = NO;
        self.iconView.contentMode = UIViewContentModeScaleAspectFit;
        [self.iconCircle addSubview:self.iconView];

        self.titleLabel = [[UILabel alloc] init];
        self.titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        self.titleLabel.font = [AGTheme fontRounded:13.5 weight:UIFontWeightBold];
        self.titleLabel.userInteractionEnabled = NO;

        self.subLabel = [[UILabel alloc] init];
        self.subLabel.translatesAutoresizingMaskIntoConstraints = NO;
        self.subLabel.font = [AGTheme fontBody:11.5 weight:UIFontWeightMedium];
        self.subLabel.userInteractionEnabled = NO;

        [self addSubview:self.iconCircle];
        [self addSubview:self.titleLabel];
        [self addSubview:self.subLabel];

        [NSLayoutConstraint activateConstraints:@[
            [self.heightAnchor constraintEqualToConstant:58],
            [self.iconCircle.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:11],
            [self.iconCircle.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [self.iconCircle.widthAnchor constraintEqualToConstant:34],
            [self.iconCircle.heightAnchor constraintEqualToConstant:34],
            [self.iconView.centerXAnchor constraintEqualToAnchor:self.iconCircle.centerXAnchor],
            [self.iconView.centerYAnchor constraintEqualToAnchor:self.iconCircle.centerYAnchor],
            [self.titleLabel.topAnchor constraintEqualToAnchor:self.topAnchor constant:12],
            [self.titleLabel.leadingAnchor constraintEqualToAnchor:self.iconCircle.trailingAnchor constant:10],
            [self.titleLabel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-10],
            [self.subLabel.topAnchor constraintEqualToAnchor:self.titleLabel.bottomAnchor constant:2],
            [self.subLabel.leadingAnchor constraintEqualToAnchor:self.titleLabel.leadingAnchor],
            [self.subLabel.trailingAnchor constraintEqualToAnchor:self.titleLabel.trailingAnchor],
        ]];
    }
    return self;
}

- (void)configureTitle:(NSString *)title subtitle:(NSString *)subtitle symbol:(NSString *)symbol active:(BOOL)active activeColor:(UIColor *)activeColor {
    self.titleLabel.text = title;
    self.subLabel.text = subtitle;
    if (active) {
        self.backgroundColor = [activeColor colorWithAlphaComponent:0.16];
        self.iconCircle.backgroundColor = activeColor;
        self.iconView.image = AGProSymbol(symbol, 16, UIImageSymbolWeightBold, [UIColor whiteColor]);
        self.titleLabel.textColor = [AGTheme textPrimary];
        self.subLabel.textColor = activeColor;
    } else {
        self.backgroundColor = [AGTheme elevatedCardColor];
        self.iconCircle.backgroundColor = [[AGTheme textTertiary] colorWithAlphaComponent:0.20];
        self.iconView.image = AGProSymbol(symbol, 16, UIImageSymbolWeightSemibold, [AGTheme textSecondary]);
        self.titleLabel.textColor = [AGTheme textPrimary];
        self.subLabel.textColor = [AGTheme textSecondary];
    }
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    [UIView animateWithDuration:0.15 animations:^{
        self.transform = highlighted ? CGAffineTransformMakeScale(0.96, 0.96) : CGAffineTransformIdentity;
    }];
}

@end

#pragma mark - AGMetricTile

@interface AGMetricTile ()
@property (nonatomic, strong) UILabel *eyebrowLabel;
@property (nonatomic, strong) UILabel *valueLabel;
@property (nonatomic, strong) UILabel *subLabel;
@end

@implementation AGMetricTile

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.backgroundColor = [AGTheme elevatedCardColor];
        self.layer.cornerRadius = 14.0;
        self.layer.cornerCurve = kCACornerCurveContinuous;

        self.eyebrowLabel = [[UILabel alloc] init];
        self.eyebrowLabel.translatesAutoresizingMaskIntoConstraints = NO;
        self.eyebrowLabel.font = [AGTheme fontBody:11.0 weight:UIFontWeightSemibold];
        self.eyebrowLabel.textColor = [AGTheme textSecondary];

        self.valueLabel = [[UILabel alloc] init];
        self.valueLabel.translatesAutoresizingMaskIntoConstraints = NO;
        self.valueLabel.font = [AGTheme fontTabular:20.0 weight:UIFontWeightBold];
        self.valueLabel.adjustsFontSizeToFitWidth = YES;
        self.valueLabel.minimumScaleFactor = 0.7;

        self.subLabel = [[UILabel alloc] init];
        self.subLabel.translatesAutoresizingMaskIntoConstraints = NO;
        self.subLabel.font = [AGTheme fontMono:10.5 weight:UIFontWeightMedium];
        self.subLabel.textColor = [AGTheme textTertiary];

        [self addSubview:self.eyebrowLabel];
        [self addSubview:self.valueLabel];
        [self addSubview:self.subLabel];

        [NSLayoutConstraint activateConstraints:@[
            [self.eyebrowLabel.topAnchor constraintEqualToAnchor:self.topAnchor constant:10],
            [self.eyebrowLabel.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:12],
            [self.eyebrowLabel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-10],
            [self.valueLabel.topAnchor constraintEqualToAnchor:self.eyebrowLabel.bottomAnchor constant:4],
            [self.valueLabel.leadingAnchor constraintEqualToAnchor:self.eyebrowLabel.leadingAnchor],
            [self.valueLabel.trailingAnchor constraintEqualToAnchor:self.eyebrowLabel.trailingAnchor],
            [self.subLabel.topAnchor constraintEqualToAnchor:self.valueLabel.bottomAnchor constant:2],
            [self.subLabel.leadingAnchor constraintEqualToAnchor:self.eyebrowLabel.leadingAnchor],
            [self.subLabel.trailingAnchor constraintEqualToAnchor:self.eyebrowLabel.trailingAnchor],
            [self.subLabel.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-10],
        ]];
    }
    return self;
}

- (void)configureEyebrow:(NSString *)eyebrow value:(NSString *)value subtitle:(NSString *)subtitle accent:(UIColor *)accent {
    self.eyebrowLabel.text = eyebrow;
    self.valueLabel.text = value;
    self.valueLabel.textColor = accent ?: [AGTheme textPrimary];
    self.subLabel.text = subtitle ?: @"";
    self.subLabel.hidden = (subtitle.length == 0);
}

@end

#pragma mark - AGProRow

@interface AGProRow ()
@property (nonatomic, strong, readwrite) UILabel *titleLabel;
@property (nonatomic, strong, readwrite) UILabel *subtitleLabel;
@property (nonatomic, strong, readwrite) UILabel *valueLabel;
@property (nonatomic, strong, readwrite) UISwitch *toggleSwitch;
@property (nonatomic, strong, readwrite) UIImageView *chevronView;
@end

@implementation AGProRow

+ (instancetype)rowWithTitle:(NSString *)title
                    subtitle:(NSString *)subtitle
                      symbol:(NSString *)symbol
                 symbolColor:(UIColor *)symbolColor
                       value:(NSString *)value
                 showChevron:(BOOL)showChevron
                 showDivider:(BOOL)showDivider {
    AGProRow *row = [[AGProRow alloc] init];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [row setupWithTitle:title subtitle:subtitle symbol:symbol symbolColor:symbolColor value:value showChevron:showChevron showSwitch:NO on:NO tag:0 target:nil action:nil showDivider:showDivider];
    return row;
}

+ (instancetype)switchRowWithTitle:(NSString *)title
                          subtitle:(NSString *)subtitle
                            symbol:(NSString *)symbol
                       symbolColor:(UIColor *)symbolColor
                                on:(BOOL)on
                               tag:(NSInteger)tag
                            target:(id)target
                            action:(SEL)action
                       showDivider:(BOOL)showDivider {
    AGProRow *row = [[AGProRow alloc] init];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [row setupWithTitle:title subtitle:subtitle symbol:symbol symbolColor:symbolColor value:nil showChevron:NO showSwitch:YES on:on tag:tag target:target action:action showDivider:showDivider];
    return row;
}

- (void)setupWithTitle:(NSString *)title
              subtitle:(NSString *)subtitle
                symbol:(NSString *)symbol
           symbolColor:(UIColor *)symbolColor
                 value:(NSString *)value
           showChevron:(BOOL)showChevron
            showSwitch:(BOOL)showSwitch
                    on:(BOOL)on
                   tag:(NSInteger)tag
                target:(id)target
                action:(SEL)action
           showDivider:(BOOL)showDivider {
    UIView *leftAnchorView = nil;
    if (symbol.length > 0) {
        UIView *badge = [AGTheme makeIconBadge:symbol color:(symbolColor ?: [AGTheme accentBlue]) size:32];
        [self addSubview:badge];
        [NSLayoutConstraint activateConstraints:@[
            [badge.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:14],
            [badge.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        ]];
        leftAnchorView = badge;
    }

    UIStackView *textStack = [[UIStackView alloc] init];
    textStack.translatesAutoresizingMaskIntoConstraints = NO;
    textStack.axis = UILayoutConstraintAxisVertical;
    textStack.spacing = 2;
    textStack.userInteractionEnabled = NO;

    self.titleLabel = [[UILabel alloc] init];
    self.titleLabel.text = title;
    self.titleLabel.font = [AGTheme fontBody:15.0 weight:UIFontWeightMedium];
    self.titleLabel.textColor = [AGTheme textPrimary];
    self.titleLabel.numberOfLines = 1;
    [textStack addArrangedSubview:self.titleLabel];

    self.subtitleLabel = [[UILabel alloc] init];
    self.subtitleLabel.text = subtitle;
    self.subtitleLabel.font = [AGTheme fontMono:11.5 weight:UIFontWeightRegular];
    self.subtitleLabel.textColor = [AGTheme textSecondary];
    self.subtitleLabel.numberOfLines = 2;
    self.subtitleLabel.hidden = (subtitle.length == 0);
    [textStack addArrangedSubview:self.subtitleLabel];
    [self addSubview:textStack];

    UIView *rightAnchorView = nil;
    if (showSwitch) {
        self.toggleSwitch = [[UISwitch alloc] init];
        self.toggleSwitch.translatesAutoresizingMaskIntoConstraints = NO;
        self.toggleSwitch.on = on;
        self.toggleSwitch.tag = tag;
        self.toggleSwitch.onTintColor = [AGTheme accentEmerald];
        if (target && action) [self.toggleSwitch addTarget:target action:action forControlEvents:UIControlEventValueChanged];
        [self addSubview:self.toggleSwitch];
        [NSLayoutConstraint activateConstraints:@[
            [self.toggleSwitch.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14],
            [self.toggleSwitch.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        ]];
        rightAnchorView = self.toggleSwitch;
    } else {
        if (showChevron) {
            self.chevronView = [[UIImageView alloc] initWithImage:AGProSymbol(@"chevron.right", 12, UIImageSymbolWeightSemibold, [AGTheme textTertiary])];
            self.chevronView.translatesAutoresizingMaskIntoConstraints = NO;
            self.chevronView.userInteractionEnabled = NO;
            [self addSubview:self.chevronView];
            [NSLayoutConstraint activateConstraints:@[
                [self.chevronView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14],
                [self.chevronView.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            ]];
            rightAnchorView = self.chevronView;
        }
        if (value.length > 0) {
            self.valueLabel = [[UILabel alloc] init];
            self.valueLabel.translatesAutoresizingMaskIntoConstraints = NO;
            self.valueLabel.text = value;
            self.valueLabel.font = [AGTheme fontMono:12.5 weight:UIFontWeightMedium];
            self.valueLabel.textColor = [AGTheme textSecondary];
            self.valueLabel.textAlignment = NSTextAlignmentRight;
            self.valueLabel.userInteractionEnabled = NO;
            [self.valueLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            [self addSubview:self.valueLabel];
            [NSLayoutConstraint activateConstraints:@[
                [self.valueLabel.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
                rightAnchorView
                    ? [self.valueLabel.trailingAnchor constraintEqualToAnchor:rightAnchorView.leadingAnchor constant:-6]
                    : [self.valueLabel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14],
            ]];
            rightAnchorView = self.valueLabel;
        }
    }

    NSLayoutXAxisAnchor *leadAnchor = leftAnchorView ? leftAnchorView.trailingAnchor : self.leadingAnchor;
    CGFloat leadPad = leftAnchorView ? 12.0 : 16.0;
    NSLayoutXAxisAnchor *trailAnchor = rightAnchorView ? rightAnchorView.leadingAnchor : self.trailingAnchor;
    CGFloat trailPad = rightAnchorView ? -10.0 : -16.0;

    [NSLayoutConstraint activateConstraints:@[
        [self.heightAnchor constraintGreaterThanOrEqualToConstant:50],
        [textStack.topAnchor constraintEqualToAnchor:self.topAnchor constant:11],
        [textStack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-11],
        [textStack.leadingAnchor constraintEqualToAnchor:leadAnchor constant:leadPad],
        [textStack.trailingAnchor constraintLessThanOrEqualToAnchor:trailAnchor constant:trailPad],
    ]];

    if (showDivider) {
        UIView *div = [AGTheme makeDivider];
        [self addSubview:div];
        [NSLayoutConstraint activateConstraints:@[
            [div.leadingAnchor constraintEqualToAnchor:leadAnchor constant:leadPad],
            [div.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14],
            [div.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        ]];
    }
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    if (self.toggleSwitch) return;
    self.backgroundColor = highlighted ? [[AGTheme textPrimary] colorWithAlphaComponent:0.05] : [UIColor clearColor];
}

@end
