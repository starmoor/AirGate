#import "AGVisualWidgets.h"
#import "AGAppTheme.h"

#pragma mark - AGSparklineView

@interface AGSparklineView ()
@property (nonatomic, strong) NSMutableArray<NSNumber *> *downSamples;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *upSamples;
@property (nonatomic, strong) CAShapeLayer *downLineLayer;
@property (nonatomic, strong) CAGradientLayer *downFillGradient;
@property (nonatomic, strong) CAShapeLayer *downFillMask;
@property (nonatomic, strong) CAShapeLayer *upLineLayer;
@end

@implementation AGSparklineView

static const NSUInteger kMaxSamples = 28;

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.clipsToBounds = YES;
        self.layer.cornerRadius = 10.0;
        self.backgroundColor = [[AGTheme elevatedCardColor] colorWithAlphaComponent:0.65];

        _downSamples = [NSMutableArray array];
        _upSamples = [NSMutableArray array];

        _downFillGradient = [CAGradientLayer layer];
        _downFillMask = [CAShapeLayer layer];
        _downFillGradient.mask = _downFillMask;
        [self.layer addSublayer:_downFillGradient];

        _downLineLayer = [CAShapeLayer layer];
        _downLineLayer.fillColor = [UIColor clearColor].CGColor;
        _downLineLayer.lineWidth = 2.0;
        _downLineLayer.lineJoin = kCALineJoinRound;
        _downLineLayer.lineCap = kCALineCapRound;
        [self.layer addSublayer:_downLineLayer];

        _upLineLayer = [CAShapeLayer layer];
        _upLineLayer.fillColor = [UIColor clearColor].CGColor;
        _upLineLayer.lineWidth = 1.5;
        _upLineLayer.lineJoin = kCALineJoinRound;
        _upLineLayer.lineCap = kCALineCapRound;
        _upLineLayer.lineDashPattern = @[@3, @3];
        [self.layer addSublayer:_upLineLayer];

        [self syncColors];
    }
    return self;
}

- (void)syncColors {
    UIColor *em = [[AGTheme accentEmerald] resolvedColorWithTraitCollection:self.traitCollection];
    UIColor *bl = [[AGTheme accentBlue] resolvedColorWithTraitCollection:self.traitCollection];
    self.downLineLayer.strokeColor = em.CGColor;
    self.upLineLayer.strokeColor = [bl colorWithAlphaComponent:0.85].CGColor;
    self.downFillGradient.colors = @[
        (id)[em colorWithAlphaComponent:0.28].CGColor,
        (id)[em colorWithAlphaComponent:0.0].CGColor,
    ];
    self.downFillGradient.startPoint = CGPointMake(0.5, 0.0);
    self.downFillGradient.endPoint = CGPointMake(0.5, 1.0);
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    [self syncColors];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.downFillGradient.frame = self.bounds;
    [self redrawPaths];
}

- (void)pushDownBps:(uint64_t)downBps upBps:(uint64_t)upBps {
    [self.downSamples addObject:@(downBps)];
    [self.upSamples addObject:@(upBps)];
    while (self.downSamples.count > kMaxSamples) [self.downSamples removeObjectAtIndex:0];
    while (self.upSamples.count > kMaxSamples) [self.upSamples removeObjectAtIndex:0];
    [self redrawPaths];
}

- (void)clearHistory {
    [self.downSamples removeAllObjects];
    [self.upSamples removeAllObjects];
    [self redrawPaths];
}

- (UIBezierPath *)linePathForSamples:(NSArray<NSNumber *> *)samples maxVal:(double)maxVal closed:(BOOL)closed {
    CGRect b = self.bounds;
    UIBezierPath *p = [UIBezierPath bezierPath];
    if (samples.count == 0 || b.size.width <= 4 || b.size.height <= 4) return p;

    CGFloat padTop = 6.0, padBot = 3.0;
    CGFloat usableH = MAX(1.0, b.size.height - padTop - padBot);
    NSUInteger n = samples.count;
    CGFloat stepX = (n > 1) ? (b.size.width / (CGFloat)(kMaxSamples - 1)) : 0;
    CGFloat startX = b.size.width - stepX * (CGFloat)(n - 1);

    CGPoint firstPt = CGPointZero;
    CGPoint lastPt = CGPointZero;
    for (NSUInteger i = 0; i < n; i++) {
        double v = [samples[i] doubleValue];
        CGFloat ratio = (CGFloat)(v / maxVal);
        if (ratio > 1.0) ratio = 1.0;
        CGFloat x = startX + stepX * (CGFloat)i;
        CGFloat y = padTop + usableH * (1.0 - ratio);
        CGPoint pt = CGPointMake(x, y);
        if (i == 0) {
            firstPt = pt;
            [p moveToPoint:pt];
        } else {
            CGPoint prev = lastPt;
            CGFloat midX = (prev.x + pt.x) * 0.5;
            [p addCurveToPoint:pt controlPoint1:CGPointMake(midX, prev.y) controlPoint2:CGPointMake(midX, pt.y)];
        }
        lastPt = pt;
    }

    if (closed && n >= 2) {
        [p addLineToPoint:CGPointMake(lastPt.x, b.size.height)];
        [p addLineToPoint:CGPointMake(firstPt.x, b.size.height)];
        [p closePath];
    }
    return p;
}

- (void)redrawPaths {
    double peak = 64.0 * 1024.0; // floor at 64 KB/s so tiny idle noise doesn't look maxed
    for (NSNumber *n in self.downSamples) peak = MAX(peak, n.doubleValue);
    for (NSNumber *n in self.upSamples)   peak = MAX(peak, n.doubleValue);

    self.downLineLayer.path = [self linePathForSamples:self.downSamples maxVal:peak closed:NO].CGPath;
    self.downFillMask.path  = [self linePathForSamples:self.downSamples maxVal:peak closed:YES].CGPath;
    self.upLineLayer.path   = [self linePathForSamples:self.upSamples maxVal:peak closed:NO].CGPath;
}

@end

#pragma mark - AGSignalBarView

@interface AGSignalBarView ()
@property (nonatomic, strong) UILabel *leftLabel;
@property (nonatomic, strong) UILabel *rightLabel;
@property (nonatomic, strong) UIView *trackView;
@property (nonatomic, strong) UIView *fillView;
@property (nonatomic, strong) NSLayoutConstraint *fillWidthConstraint;
@property (nonatomic, assign) CGFloat progress;
@end

@implementation AGSignalBarView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;

        self.leftLabel = [[UILabel alloc] init];
        self.leftLabel.translatesAutoresizingMaskIntoConstraints = NO;
        self.leftLabel.font = [AGTheme fontBody:12.5 weight:UIFontWeightMedium];
        self.leftLabel.textColor = [AGTheme textSecondary];

        self.rightLabel = [[UILabel alloc] init];
        self.rightLabel.translatesAutoresizingMaskIntoConstraints = NO;
        self.rightLabel.font = [AGTheme fontMono:12.0 weight:UIFontWeightSemibold];
        self.rightLabel.textColor = [AGTheme textPrimary];
        self.rightLabel.textAlignment = NSTextAlignmentRight;

        self.trackView = [[UIView alloc] init];
        self.trackView.translatesAutoresizingMaskIntoConstraints = NO;
        self.trackView.backgroundColor = [[AGTheme textTertiary] colorWithAlphaComponent:0.18];
        self.trackView.layer.cornerRadius = 3.5;
        self.trackView.clipsToBounds = YES;

        self.fillView = [[UIView alloc] init];
        self.fillView.translatesAutoresizingMaskIntoConstraints = NO;
        self.fillView.layer.cornerRadius = 3.5;
        [self.trackView addSubview:self.fillView];

        [self addSubview:self.leftLabel];
        [self addSubview:self.rightLabel];
        [self addSubview:self.trackView];

        self.fillWidthConstraint = [self.fillView.widthAnchor constraintEqualToAnchor:self.trackView.widthAnchor multiplier:0.01];
        [NSLayoutConstraint activateConstraints:@[
            [self.leftLabel.topAnchor constraintEqualToAnchor:self.topAnchor],
            [self.leftLabel.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [self.rightLabel.centerYAnchor constraintEqualToAnchor:self.leftLabel.centerYAnchor],
            [self.rightLabel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [self.rightLabel.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.leftLabel.trailingAnchor constant:8],

            [self.trackView.topAnchor constraintEqualToAnchor:self.leftLabel.bottomAnchor constant:6],
            [self.trackView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [self.trackView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [self.trackView.heightAnchor constraintEqualToConstant:7],
            [self.trackView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],

            [self.fillView.topAnchor constraintEqualToAnchor:self.trackView.topAnchor],
            [self.fillView.bottomAnchor constraintEqualToAnchor:self.trackView.bottomAnchor],
            [self.fillView.leadingAnchor constraintEqualToAnchor:self.trackView.leadingAnchor],
            self.fillWidthConstraint,
        ]];
    }
    return self;
}

- (void)configureLabel:(NSString *)label valueText:(NSString *)valueText progress:(CGFloat)progress color:(UIColor *)color {
    self.leftLabel.text = label;
    self.rightLabel.text = valueText;
    self.fillView.backgroundColor = color ?: [AGTheme accentBlue];
    CGFloat clamped = MAX(0.02, MIN(1.0, progress));
    self.progress = clamped;
    self.fillWidthConstraint.active = NO;
    self.fillWidthConstraint = [self.fillView.widthAnchor constraintEqualToAnchor:self.trackView.widthAnchor multiplier:clamped];
    self.fillWidthConstraint.active = YES;
}

@end
