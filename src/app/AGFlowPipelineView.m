#import "AGFlowPipelineView.h"
#import "AGAdapterHelper.h"
#import "AGAppTheme.h"
#import "AGIPv4Classifier.h"

@interface AGFlowPipelineView ()
@property (nonatomic, strong, nullable) NSDictionary *topology;

@property (nonatomic, strong) CAShapeLayer *leftTrackLayer;
@property (nonatomic, strong) CAShapeLayer *leftFlowLayer;
@property (nonatomic, strong) CAShapeLayer *rightTrackLayer;
@property (nonatomic, strong) CAShapeLayer *rightFlowLayer;

@property (nonatomic, strong) UIControl *uplinkCard;
@property (nonatomic, strong) UIImageView *uplinkIcon;
@property (nonatomic, strong) UILabel *uplinkTitle;
@property (nonatomic, strong) UILabel *uplinkSub;
@property (nonatomic, strong) AGPillLabel *uplinkBadge;

@property (nonatomic, strong) UIControl *coreCard;
@property (nonatomic, strong) UIImageView *coreIcon;
@property (nonatomic, strong) UILabel *coreTitle;
@property (nonatomic, strong) UILabel *coreSub;

@property (nonatomic, strong) UIControl *clientsCard;
@property (nonatomic, strong) UIImageView *clientsIcon;
@property (nonatomic, strong) UILabel *clientsTitle;
@property (nonatomic, strong) UILabel *clientsSub;

@property (nonatomic, strong) AGPillLabel *modePill;
@property (nonatomic, strong) UIStackView *servicesStrip;
@property (nonatomic, assign) BOOL isFlowActive;
@end

@implementation AGFlowPipelineView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        [self setupLayers];
        [self setupNodes];
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleBgTap)];
        tap.cancelsTouchesInView = NO;
        [self addGestureRecognizer:tap];
    }
    return self;
}

- (void)setupLayers {
    self.leftTrackLayer = [self makeTrackLayer];
    self.rightTrackLayer = [self makeTrackLayer];
    self.leftFlowLayer = [self makeFlowLayer];
    self.rightFlowLayer = [self makeFlowLayer];
    [self.layer addSublayer:self.leftTrackLayer];
    [self.layer addSublayer:self.rightTrackLayer];
    [self.layer addSublayer:self.leftFlowLayer];
    [self.layer addSublayer:self.rightFlowLayer];
}

- (CAShapeLayer *)makeTrackLayer {
    CAShapeLayer *l = [CAShapeLayer layer];
    l.fillColor = [UIColor clearColor].CGColor;
    l.lineWidth = 2.0;
    l.lineCap = kCALineCapRound;
    return l;
}

- (CAShapeLayer *)makeFlowLayer {
    CAShapeLayer *l = [CAShapeLayer layer];
    l.fillColor = [UIColor clearColor].CGColor;
    l.lineWidth = 2.5;
    l.lineCap = kCALineCapRound;
    l.lineDashPattern = @[@5, @7];
    return l;
}

- (UIControl *)makeNodeCardWithAction:(SEL)action
                              iconOut:(UIImageView **)iconOut
                             titleOut:(UILabel **)titleOut
                               subOut:(UILabel **)subOut {
    UIControl *box = [[UIControl alloc] init];
    box.translatesAutoresizingMaskIntoConstraints = NO;
    box.backgroundColor = [AGTheme elevatedCardColor];
    box.layer.cornerRadius = 14.0;
    box.layer.cornerCurve = kCACornerCurveContinuous;
    box.layer.borderWidth = 1.0;
    [box addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];

    UIImageView *iv = [[UIImageView alloc] init];
    iv.translatesAutoresizingMaskIntoConstraints = NO;
    iv.contentMode = UIViewContentModeScaleAspectFit;

    UILabel *t = [[UILabel alloc] init];
    t.translatesAutoresizingMaskIntoConstraints = NO;
    t.font = [AGTheme fontRounded:12.5 weight:UIFontWeightBold];
    t.textColor = [AGTheme textPrimary];
    t.textAlignment = NSTextAlignmentCenter;
    t.lineBreakMode = NSLineBreakByTruncatingTail;

    UILabel *s = [[UILabel alloc] init];
    s.translatesAutoresizingMaskIntoConstraints = NO;
    s.font = [AGTheme fontMono:10.5 weight:UIFontWeightMedium];
    s.textColor = [AGTheme textSecondary];
    s.textAlignment = NSTextAlignmentCenter;
    s.lineBreakMode = NSLineBreakByTruncatingMiddle;

    [box addSubview:iv];
    [box addSubview:t];
    [box addSubview:s];

    [NSLayoutConstraint activateConstraints:@[
        [iv.topAnchor constraintEqualToAnchor:box.topAnchor constant:10],
        [iv.centerXAnchor constraintEqualToAnchor:box.centerXAnchor],
        [iv.widthAnchor constraintEqualToConstant:22],
        [iv.heightAnchor constraintEqualToConstant:22],

        [t.topAnchor constraintEqualToAnchor:iv.bottomAnchor constant:5],
        [t.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:6],
        [t.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-6],

        [s.topAnchor constraintEqualToAnchor:t.bottomAnchor constant:2],
        [s.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:6],
        [s.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-6],
        [s.bottomAnchor constraintLessThanOrEqualToAnchor:box.bottomAnchor constant:-8],
    ]];

    if (iconOut) *iconOut = iv;
    if (titleOut) *titleOut = t;
    if (subOut) *subOut = s;
    return box;
}

- (void)setupNodes {
    UIImageView *uIcon, *cIcon, *dIcon;
    UILabel *uTitle, *uSub, *cTitle, *cSub, *dTitle, *dSub;

    self.uplinkCard = [self makeNodeCardWithAction:@selector(tapUplink) iconOut:&uIcon titleOut:&uTitle subOut:&uSub];
    self.uplinkIcon = uIcon; self.uplinkTitle = uTitle; self.uplinkSub = uSub;

    self.coreCard = [self makeNodeCardWithAction:@selector(tapCore) iconOut:&cIcon titleOut:&cTitle subOut:&cSub];
    self.coreIcon = cIcon; self.coreTitle = cTitle; self.coreSub = cSub;

    self.clientsCard = [self makeNodeCardWithAction:@selector(tapClients) iconOut:&dIcon titleOut:&dTitle subOut:&dSub];
    self.clientsIcon = dIcon; self.clientsTitle = dTitle; self.clientsSub = dSub;

    self.uplinkBadge = [AGPillLabel pillWithText:@"" color:[AGTheme accentBlue]];
    self.uplinkBadge.font = [AGTheme fontRounded:9.5 weight:UIFontWeightBold];
    self.uplinkBadge.contentInsets = UIEdgeInsetsMake(2, 5, 2, 5);
    self.uplinkBadge.layer.cornerRadius = 6.0;
    self.uplinkBadge.hidden = YES;

    self.modePill = [AGPillLabel pillWithText:@"PF NAT" color:[AGTheme accentEmerald]];
    self.modePill.font = [AGTheme fontMono:9.5 weight:UIFontWeightBold];
    self.modePill.contentInsets = UIEdgeInsetsMake(2, 6, 2, 6);
    self.modePill.layer.cornerRadius = 6.0;

    self.servicesStrip = [[UIStackView alloc] init];
    self.servicesStrip.translatesAutoresizingMaskIntoConstraints = NO;
    self.servicesStrip.axis = UILayoutConstraintAxisHorizontal;
    self.servicesStrip.spacing = 6;
    self.servicesStrip.alignment = UIStackViewAlignmentCenter;

    [self addSubview:self.uplinkCard];
    [self addSubview:self.coreCard];
    [self addSubview:self.clientsCard];
    [self addSubview:self.uplinkBadge];
    [self addSubview:self.modePill];
    [self addSubview:self.servicesStrip];

    [NSLayoutConstraint activateConstraints:@[
        [self.uplinkCard.topAnchor constraintEqualToAnchor:self.topAnchor constant:8],
        [self.uplinkCard.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [self.uplinkCard.heightAnchor constraintEqualToConstant:82],

        [self.coreCard.topAnchor constraintEqualToAnchor:self.topAnchor constant:8],
        [self.coreCard.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        [self.coreCard.heightAnchor constraintEqualToConstant:82],

        [self.clientsCard.topAnchor constraintEqualToAnchor:self.topAnchor constant:8],
        [self.clientsCard.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [self.clientsCard.heightAnchor constraintEqualToConstant:82],

        [self.uplinkCard.widthAnchor constraintEqualToAnchor:self.widthAnchor multiplier:0.295],
        [self.coreCard.widthAnchor constraintEqualToAnchor:self.widthAnchor multiplier:0.295],
        [self.clientsCard.widthAnchor constraintEqualToAnchor:self.widthAnchor multiplier:0.295],

        [self.uplinkBadge.centerXAnchor constraintEqualToAnchor:self.uplinkCard.centerXAnchor],
        [self.uplinkBadge.topAnchor constraintEqualToAnchor:self.uplinkCard.topAnchor constant:-7],

        [self.modePill.centerXAnchor constraintEqualToAnchor:self.coreCard.centerXAnchor],
        [self.modePill.topAnchor constraintEqualToAnchor:self.coreCard.bottomAnchor constant:8],

        [self.servicesStrip.topAnchor constraintEqualToAnchor:self.modePill.bottomAnchor constant:8],
        [self.servicesStrip.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        [self.servicesStrip.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.leadingAnchor],
        [self.servicesStrip.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor],
        [self.servicesStrip.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-4],
    ]];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self updateConnectorPaths];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    [self refreshColors];
}

- (void)updateConnectorPaths {
    CGFloat midY = CGRectGetMidY(self.coreCard.frame);

    UIBezierPath *leftPath = [UIBezierPath bezierPath];
    [leftPath moveToPoint:CGPointMake(CGRectGetMaxX(self.uplinkCard.frame) + 2, midY)];
    [leftPath addLineToPoint:CGPointMake(CGRectGetMinX(self.coreCard.frame) - 2, midY)];
    self.leftTrackLayer.path = leftPath.CGPath;
    self.leftFlowLayer.path = leftPath.CGPath;

    UIBezierPath *rightPath = [UIBezierPath bezierPath];
    [rightPath moveToPoint:CGPointMake(CGRectGetMaxX(self.coreCard.frame) + 2, midY)];
    [rightPath addLineToPoint:CGPointMake(CGRectGetMinX(self.clientsCard.frame) - 2, midY)];
    self.rightTrackLayer.path = rightPath.CGPath;
    self.rightFlowLayer.path = rightPath.CGPath;
}

- (void)applyTopology:(NSDictionary *)topology {
    self.topology = topology;
    BOOL zh = AGAppIsZh();

    if (!topology) {
        self.uplinkIcon.image = [UIImage systemImageNamed:@"network.slash"];
        self.uplinkTitle.text = AGL(@"离线", @"Offline");
        self.uplinkSub.text = @"--";
        self.coreIcon.image = [UIImage systemImageNamed:@"cpu"];
        self.coreTitle.text = @"AirGate";
        self.coreSub.text = AGL(@"等待连接", @"Waiting");
        self.clientsIcon.image = [UIImage systemImageNamed:@"laptopcomputer.and.iphone"];
        self.clientsTitle.text = AGL(@"0 台设备", @"0 Clients");
        self.clientsSub.text = @"--";
        self.uplinkBadge.hidden = YES;
        self.isFlowActive = NO;
        [self refreshColors];
        return;
    }

    BOOL enabled = [topology[@"enabled"] boolValue];
    BOOL hsActive = [topology[@"hotspot_active"] boolValue];
    NSDictionary *uplink = topology[@"uplink"] ?: @{};
    NSDictionary *gw = topology[@"gateway"] ?: @{};
    NSDictionary *clients = topology[@"clients"] ?: @{};
    NSString *fwdMode = topology[@"forward_mode"] ?: @"nat";

    // Uplink node
    NSString *uKind = uplink[@"kind"] ?: @"other";
    NSString *uIf = uplink[@"interface"] ?: @"";
    NSString *uIP = uplink[@"ipv4"] ?: @"";
    NSString *uLabel = zh ? (uplink[@"label_zh"] ?: uIf) : (uplink[@"label_en"] ?: uIf);
    NSDictionary *egress = uplink[@"egress"] ?: @{};
    NSString *flagBadge = egress[@"country_badge"] ?: @"";
    NSString *ipTag = AGIPv4DiagnosticTag(uIP, zh, NO);

    NSString *uSymbol = @"network";
    UIColor *uColor = [AGTheme accentBlue];
    if ([uKind isEqualToString:@"wifi"]) { uSymbol = @"wifi"; uColor = [AGTheme accentBlue]; }
    else if ([uKind isEqualToString:@"vpn"]) { uSymbol = @"lock.shield.fill"; uColor = [AGTheme accentViolet]; }
    else if ([uKind isEqualToString:@"usb"]) { uSymbol = @"cable.connector"; uColor = [AGTheme accentCyan]; }
    else if ([uKind isEqualToString:@"cellular"]) { uSymbol = @"antenna.radiowaves.left.and.right"; uColor = [AGTheme accentEmerald]; }

    self.uplinkIcon.image = [UIImage systemImageNamed:uSymbol];
    self.uplinkIcon.tintColor = enabled ? uColor : [AGTheme textTertiary];
    self.uplinkTitle.text = uLabel.length ? uLabel : AGL(@"系统默认", @"Default");
    self.uplinkSub.text = uIP.length ? uIP : (uIf.length ? uIf : @"--");

    NSString *topTag = flagBadge.length ? flagBadge : ipTag;
    if (topTag.length > 0) {
        self.uplinkBadge.hidden = NO;
        [self.uplinkBadge applyText:topTag color:(flagBadge.length ? [AGTheme accentEmerald] : [AGTheme accentViolet])];
    } else {
        self.uplinkBadge.hidden = YES;
    }

    // Core node
    self.coreIcon.image = [UIImage systemImageNamed:(enabled ? @"bolt.horizontal.circle.fill" : @"pause.circle")];
    self.coreIcon.tintColor = enabled ? (hsActive ? [AGTheme accentEmerald] : [AGTheme accentBlue]) : [AGTheme textTertiary];
    self.coreTitle.text = @"AirGate";
    self.coreSub.text = [gw[@"bridge_ipv4"] length] ? gw[@"bridge_ipv4"] : (enabled ? AGL(@"就绪", @"Ready") : AGL(@"已停用", @"Off"));

    // Clients node
    NSInteger totalClients = [clients[@"total"] integerValue];
    NSInteger blockedCount = [clients[@"blocked_count"] integerValue];
    self.clientsIcon.image = [UIImage systemImageNamed:@"laptopcomputer.and.iphone"];
    self.clientsIcon.tintColor = totalClients > 0 ? [AGTheme accentBlue] : [AGTheme textTertiary];
    self.clientsTitle.text = [NSString stringWithFormat:AGL(@"%ld 台设备", @"%ld Clients"), (long)totalClients];
    if (blockedCount > 0) {
        self.clientsSub.text = [NSString stringWithFormat:AGL(@"%ld 已拦截", @"%ld Blocked"), (long)blockedCount];
    } else if (hsActive) {
        self.clientsSub.text = @"bridge100";
    } else {
        self.clientsSub.text = AGL(@"热点未开", @"AP Off");
    }

    // Mode pill
    NSString *modeText = [fwdMode isEqualToString:@"l2_bridge"] ? @"L2 BRIDGE"
                       : ([fwdMode isEqualToString:@"native"] ? @"NATIVE" : @"PF NAT");
    UIColor *modeColor = enabled ? (hsActive ? [AGTheme accentEmerald] : [AGTheme accentBlue]) : [AGTheme textTertiary];
    [self.modePill applyText:modeText color:modeColor];

    // Active services chips (max 4 to keep compact)
    for (UIView *sub in self.servicesStrip.arrangedSubviews) {
        [self.servicesStrip removeArrangedSubview:sub];
        [sub removeFromSuperview];
    }
    NSArray *services = [gw[@"services"] isKindOfClass:[NSArray class]] ? gw[@"services"] : @[];
    NSUInteger count = 0;
    for (NSDictionary *svc in services) {
        if (count >= 4) break;
        NSString *label = zh ? (svc[@"zh"] ?: svc[@"key"]) : (svc[@"en"] ?: svc[@"key"]);
        if (label.length == 0) continue;
        AGPillLabel *chip = [AGPillLabel pillWithText:label color:[AGTheme accentCyan]];
        chip.font = [AGTheme fontRounded:10.0 weight:UIFontWeightSemibold];
        chip.contentInsets = UIEdgeInsetsMake(2, 6, 2, 6);
        chip.layer.cornerRadius = 6.0;
        [self.servicesStrip addArrangedSubview:chip];
        count++;
    }

    self.isFlowActive = enabled && hsActive;
    [self refreshColors];
}

- (void)refreshColors {
    UIColor *border = [[AGTheme cardBorderColor] resolvedColorWithTraitCollection:self.traitCollection];
    self.uplinkCard.layer.borderColor = border.CGColor;
    self.coreCard.layer.borderColor = self.isFlowActive
        ? [[[AGTheme accentEmerald] colorWithAlphaComponent:0.45] resolvedColorWithTraitCollection:self.traitCollection].CGColor
        : border.CGColor;
    self.clientsCard.layer.borderColor = border.CGColor;

    UIColor *trackColor = [[AGTheme separatorColor] resolvedColorWithTraitCollection:self.traitCollection];
    self.leftTrackLayer.strokeColor = trackColor.CGColor;
    self.rightTrackLayer.strokeColor = trackColor.CGColor;

    UIColor *flowColor = self.isFlowActive
        ? [[AGTheme accentEmerald] resolvedColorWithTraitCollection:self.traitCollection]
        : [UIColor clearColor];
    self.leftFlowLayer.strokeColor = flowColor.CGColor;
    self.rightFlowLayer.strokeColor = flowColor.CGColor;

    [self.leftFlowLayer removeAnimationForKey:@"flow"];
    [self.rightFlowLayer removeAnimationForKey:@"flow"];
    if (self.isFlowActive) {
        CABasicAnimation *anim = [CABasicAnimation animationWithKeyPath:@"lineDashPhase"];
        anim.fromValue = @24;
        anim.toValue = @0;
        anim.duration = 1.1;
        anim.repeatCount = HUGE_VALF;
        [self.leftFlowLayer addAnimation:anim forKey:@"flow"];
        [self.rightFlowLayer addAnimation:anim forKey:@"flow"];
    }
}

- (void)tapUplink  { [AGTheme hapticLight]; if (self.onTapNode) self.onTapNode(@"uplink"); }
- (void)tapCore    { [AGTheme hapticLight]; if (self.onTapNode) self.onTapNode(@"gateway"); }
- (void)tapClients { [AGTheme hapticLight]; if (self.onTapNode) self.onTapNode(@"clients"); }
- (void)handleBgTap { if (self.onTapPipeline) self.onTapPipeline(); }

@end
