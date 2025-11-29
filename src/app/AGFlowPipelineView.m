#import "AGFlowPipelineView.h"
#import "AGAdapterHelper.h"
#import "AGAppTheme.h"
#import "AGIPv4Classifier.h"

@interface AGFlowPipelineView ()
@property (nonatomic, strong, nullable) NSDictionary *topology;

@property (nonatomic, strong) CAShapeLayer *leftTrack;
@property (nonatomic, strong) CAShapeLayer *leftFlow;
@property (nonatomic, strong) CAShapeLayer *rightTrack;
@property (nonatomic, strong) CAShapeLayer *rightFlow;

@property (nonatomic, strong) UIControl *uplinkNode;
@property (nonatomic, strong) UIView *uplinkCircle;
@property (nonatomic, strong) UIImageView *uplinkIcon;
@property (nonatomic, strong) UILabel *uplinkTitle;
@property (nonatomic, strong) UILabel *uplinkSub;
@property (nonatomic, strong) AGPillLabel *uplinkBadge;

@property (nonatomic, strong) UIControl *coreNode;
@property (nonatomic, strong) UIView *coreCircle;
@property (nonatomic, strong) UIImageView *coreIcon;
@property (nonatomic, strong) UILabel *coreTitle;
@property (nonatomic, strong) UILabel *coreSub;

@property (nonatomic, strong) UIControl *clientsNode;
@property (nonatomic, strong) UIView *clientsCircle;
@property (nonatomic, strong) UIImageView *clientsIcon;
@property (nonatomic, strong) UILabel *clientsTitle;
@property (nonatomic, strong) UILabel *clientsSub;

@property (nonatomic, strong) AGPillLabel *modePill;
@property (nonatomic, strong) UIStackView *servicesStrip;
@property (nonatomic, assign) BOOL flowActive;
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
    self.leftTrack  = [self makeTrackLayer];
    self.rightTrack = [self makeTrackLayer];
    self.leftFlow   = [self makeFlowLayer];
    self.rightFlow  = [self makeFlowLayer];
    [self.layer addSublayer:self.leftTrack];
    [self.layer addSublayer:self.rightTrack];
    [self.layer addSublayer:self.leftFlow];
    [self.layer addSublayer:self.rightFlow];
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
    l.lineDashPattern = @[@4, @8];
    return l;
}

- (UIControl *)makeNodeWithAction:(SEL)action
                        circleOut:(UIView **)circleOut
                          iconOut:(UIImageView **)iconOut
                         titleOut:(UILabel **)titleOut
                           subOut:(UILabel **)subOut {
    UIControl *wrap = [[UIControl alloc] init];
    wrap.translatesAutoresizingMaskIntoConstraints = NO;
    [wrap addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];

    UIView *circle = [[UIView alloc] init];
    circle.translatesAutoresizingMaskIntoConstraints = NO;
    circle.layer.cornerRadius = 23.0;
    circle.backgroundColor = [AGTheme elevatedCardColor];
    circle.userInteractionEnabled = NO;

    UIImageView *iv = [[UIImageView alloc] init];
    iv.translatesAutoresizingMaskIntoConstraints = NO;
    iv.contentMode = UIViewContentModeScaleAspectFit;
    iv.userInteractionEnabled = NO;
    [circle addSubview:iv];

    UILabel *t = [[UILabel alloc] init];
    t.translatesAutoresizingMaskIntoConstraints = NO;
    t.font = [AGTheme fontRounded:12.5 weight:UIFontWeightBold];
    t.textColor = [AGTheme textPrimary];
    t.textAlignment = NSTextAlignmentCenter;
    t.lineBreakMode = NSLineBreakByTruncatingTail;
    t.userInteractionEnabled = NO;

    UILabel *s = [[UILabel alloc] init];
    s.translatesAutoresizingMaskIntoConstraints = NO;
    s.font = [AGTheme fontMono:10.5 weight:UIFontWeightMedium];
    s.textColor = [AGTheme textSecondary];
    s.textAlignment = NSTextAlignmentCenter;
    s.lineBreakMode = NSLineBreakByTruncatingMiddle;
    s.userInteractionEnabled = NO;

    [wrap addSubview:circle];
    [wrap addSubview:t];
    [wrap addSubview:s];

    [NSLayoutConstraint activateConstraints:@[
        [circle.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:8],
        [circle.centerXAnchor constraintEqualToAnchor:wrap.centerXAnchor],
        [circle.widthAnchor constraintEqualToConstant:46],
        [circle.heightAnchor constraintEqualToConstant:46],
        [iv.centerXAnchor constraintEqualToAnchor:circle.centerXAnchor],
        [iv.centerYAnchor constraintEqualToAnchor:circle.centerYAnchor],

        [t.topAnchor constraintEqualToAnchor:circle.bottomAnchor constant:7],
        [t.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:2],
        [t.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-2],

        [s.topAnchor constraintEqualToAnchor:t.bottomAnchor constant:2],
        [s.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:2],
        [s.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-2],
        [s.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-2],
    ]];

    if (circleOut) *circleOut = circle;
    if (iconOut) *iconOut = iv;
    if (titleOut) *titleOut = t;
    if (subOut) *subOut = s;
    return wrap;
}

- (void)setupNodes {
    UIView *uC, *cC, *dC;
    UIImageView *uI, *cI, *dI;
    UILabel *uT, *uS, *cT, *cS, *dT, *dS;

    self.uplinkNode  = [self makeNodeWithAction:@selector(tapUplink)  circleOut:&uC iconOut:&uI titleOut:&uT subOut:&uS];
    self.coreNode    = [self makeNodeWithAction:@selector(tapCore)    circleOut:&cC iconOut:&cI titleOut:&cT subOut:&cS];
    self.clientsNode = [self makeNodeWithAction:@selector(tapClients) circleOut:&dC iconOut:&dI titleOut:&dT subOut:&dS];

    self.uplinkCircle = uC; self.uplinkIcon = uI; self.uplinkTitle = uT; self.uplinkSub = uS;
    self.coreCircle = cC;   self.coreIcon = cI;   self.coreTitle = cT;   self.coreSub = cS;
    self.clientsCircle = dC; self.clientsIcon = dI; self.clientsTitle = dT; self.clientsSub = dS;

    self.uplinkBadge = [AGPillLabel pillWithText:@"" color:[AGTheme accentBlue]];
    self.uplinkBadge.font = [AGTheme fontRounded:9.5 weight:UIFontWeightBold];
    self.uplinkBadge.contentInsets = UIEdgeInsetsMake(2, 5, 2, 5);
    self.uplinkBadge.hidden = YES;

    self.modePill = [AGPillLabel pillWithText:@"PF NAT" color:[AGTheme accentEmerald]];
    self.modePill.font = [AGTheme fontMono:9.5 weight:UIFontWeightBold];
    self.modePill.contentInsets = UIEdgeInsetsMake(2, 7, 2, 7);

    self.servicesStrip = [[UIStackView alloc] init];
    self.servicesStrip.translatesAutoresizingMaskIntoConstraints = NO;
    self.servicesStrip.axis = UILayoutConstraintAxisHorizontal;
    self.servicesStrip.spacing = 6;

    [self addSubview:self.uplinkNode];
    [self addSubview:self.coreNode];
    [self addSubview:self.clientsNode];
    [self addSubview:self.uplinkBadge];
    [self addSubview:self.modePill];
    [self addSubview:self.servicesStrip];

    [NSLayoutConstraint activateConstraints:@[
        [self.uplinkNode.topAnchor constraintEqualToAnchor:self.topAnchor constant:4],
        [self.uplinkNode.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [self.uplinkNode.widthAnchor constraintEqualToAnchor:self.widthAnchor multiplier:0.32],

        [self.coreNode.topAnchor constraintEqualToAnchor:self.topAnchor constant:4],
        [self.coreNode.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        [self.coreNode.widthAnchor constraintEqualToAnchor:self.widthAnchor multiplier:0.32],

        [self.clientsNode.topAnchor constraintEqualToAnchor:self.topAnchor constant:4],
        [self.clientsNode.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [self.clientsNode.widthAnchor constraintEqualToAnchor:self.widthAnchor multiplier:0.32],

        [self.uplinkBadge.centerXAnchor constraintEqualToAnchor:self.uplinkCircle.centerXAnchor],
        [self.uplinkBadge.bottomAnchor constraintEqualToAnchor:self.uplinkCircle.topAnchor constant:5],

        [self.modePill.topAnchor constraintEqualToAnchor:self.coreNode.bottomAnchor constant:10],
        [self.modePill.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],

        [self.servicesStrip.topAnchor constraintEqualToAnchor:self.modePill.bottomAnchor constant:8],
        [self.servicesStrip.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        [self.servicesStrip.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.leadingAnchor],
        [self.servicesStrip.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor],
        [self.servicesStrip.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-2],
    ]];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect uF = [self.uplinkCircle convertRect:self.uplinkCircle.bounds toView:self];
    CGRect cF = [self.coreCircle convertRect:self.coreCircle.bounds toView:self];
    CGRect dF = [self.clientsCircle convertRect:self.clientsCircle.bounds toView:self];
    CGFloat y = CGRectGetMidY(cF);

    UIBezierPath *lp = [UIBezierPath bezierPath];
    [lp moveToPoint:CGPointMake(CGRectGetMaxX(uF) + 6, y)];
    [lp addLineToPoint:CGPointMake(CGRectGetMinX(cF) - 6, y)];
    self.leftTrack.path = lp.CGPath;
    self.leftFlow.path  = lp.CGPath;

    UIBezierPath *rp = [UIBezierPath bezierPath];
    [rp moveToPoint:CGPointMake(CGRectGetMaxX(cF) + 6, y)];
    [rp addLineToPoint:CGPointMake(CGRectGetMinX(dF) - 6, y)];
    self.rightTrack.path = rp.CGPath;
    self.rightFlow.path  = rp.CGPath;
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    [self refreshLayers];
}

- (void)applyTopology:(NSDictionary *)topology {
    self.topology = topology;
    BOOL zh = AGAppIsZh();

    if (!topology) {
        self.uplinkIcon.image = AGProSymbol(@"network.slash", 20, UIImageSymbolWeightSemibold, [AGTheme textTertiary]);
        self.uplinkTitle.text = AGL(@"离线", @"Offline");
        self.uplinkSub.text = @"--";
        self.coreIcon.image = AGProSymbol(@"cpu", 20, UIImageSymbolWeightSemibold, [AGTheme textTertiary]);
        self.coreTitle.text = @"AirGate";
        self.coreSub.text = AGL(@"等待连接", @"Waiting");
        self.clientsIcon.image = AGProSymbol(@"laptopcomputer.and.iphone", 19, UIImageSymbolWeightSemibold, [AGTheme textTertiary]);
        self.clientsTitle.text = AGL(@"0 台设备", @"0 Clients");
        self.clientsSub.text = @"--";
        self.uplinkBadge.hidden = YES;
        self.flowActive = NO;
        [self refreshLayers];
        return;
    }

    BOOL enabled = [topology[@"enabled"] boolValue];
    BOOL hsActive = [topology[@"hotspot_active"] boolValue];
    NSDictionary *uplink = topology[@"uplink"] ?: @{};
    NSDictionary *gw = topology[@"gateway"] ?: @{};
    NSDictionary *clients = topology[@"clients"] ?: @{};
    NSString *fwdMode = topology[@"forward_mode"] ?: @"nat";

    NSString *uKind = uplink[@"kind"] ?: @"other";
    NSString *uIf = uplink[@"interface"] ?: @"";
    NSString *uIP = uplink[@"ipv4"] ?: @"";
    NSString *uLabel = zh ? (uplink[@"label_zh"] ?: uIf) : (uplink[@"label_en"] ?: uIf);
    NSDictionary *egress = uplink[@"egress"] ?: @{};
    NSString *flagBadge = egress[@"country_badge"] ?: @"";
    NSString *ipTag = AGIPv4DiagnosticTag(uIP, zh, NO);

    NSString *uSym = @"network";
    UIColor *uCol = [AGTheme accentBlue];
    if ([uKind isEqualToString:@"wifi"]) { uSym = @"wifi"; uCol = [AGTheme accentBlue]; }
    else if ([uKind isEqualToString:@"vpn"]) { uSym = @"lock.shield.fill"; uCol = [AGTheme accentViolet]; }
    else if ([uKind isEqualToString:@"usb"]) { uSym = @"cable.connector"; uCol = [AGTheme accentCyan]; }
    else if ([uKind isEqualToString:@"cellular"]) { uSym = @"antenna.radiowaves.left.and.right"; uCol = [AGTheme accentEmerald]; }

    UIColor *activeUCol = enabled ? uCol : [AGTheme textTertiary];
    self.uplinkCircle.backgroundColor = [activeUCol colorWithAlphaComponent:0.14];
    self.uplinkIcon.image = AGProSymbol(uSym, 20, UIImageSymbolWeightSemibold, activeUCol);
    self.uplinkTitle.text = uLabel.length ? uLabel : AGL(@"系统默认", @"Default");
    self.uplinkSub.text = uIP.length ? uIP : (uIf.length ? uIf : @"--");

    NSString *topTag = flagBadge.length ? flagBadge : ipTag;
    if (topTag.length > 0) {
        self.uplinkBadge.hidden = NO;
        [self.uplinkBadge applyText:topTag color:(flagBadge.length ? [AGTheme accentEmerald] : [AGTheme accentViolet])];
    } else {
        self.uplinkBadge.hidden = YES;
    }

    UIColor *cCol = enabled ? (hsActive ? [AGTheme accentEmerald] : [AGTheme accentBlue]) : [AGTheme textTertiary];
    self.coreCircle.backgroundColor = [cCol colorWithAlphaComponent:0.16];
    self.coreIcon.image = AGProSymbol(enabled ? @"bolt.horizontal.circle.fill" : @"pause.circle.fill", 22, UIImageSymbolWeightSemibold, cCol);
    self.coreTitle.text = @"AirGate";
    self.coreSub.text = [gw[@"bridge_ipv4"] length] ? gw[@"bridge_ipv4"] : (enabled ? AGL(@"就绪", @"Ready") : AGL(@"已停用", @"Standby"));

    NSInteger totalClients = [clients[@"total"] integerValue];
    NSInteger blockedCount = [clients[@"blocked_count"] integerValue];
    UIColor *dCol = totalClients > 0 ? [AGTheme accentBlue] : [AGTheme textTertiary];
    self.clientsCircle.backgroundColor = [dCol colorWithAlphaComponent:0.14];
    self.clientsIcon.image = AGProSymbol(@"laptopcomputer.and.iphone", 19, UIImageSymbolWeightSemibold, dCol);
    self.clientsTitle.text = [NSString stringWithFormat:AGL(@"%ld 台设备", @"%ld Clients"), (long)totalClients];
    self.clientsSub.text = blockedCount > 0
        ? [NSString stringWithFormat:AGL(@"%ld 已拦截", @"%ld Blocked"), (long)blockedCount]
        : (hsActive ? @"bridge100" : AGL(@"热点未开", @"AP Off"));

    NSString *modeText = [fwdMode isEqualToString:@"l2_bridge"] ? @"L2 BRIDGE"
                       : ([fwdMode isEqualToString:@"native"] ? @"NATIVE" : @"PF NAT");
    [self.modePill applyText:modeText color:cCol];

    for (UIView *sub in self.servicesStrip.arrangedSubviews) {
        [self.servicesStrip removeArrangedSubview:sub];
        [sub removeFromSuperview];
    }
    NSArray *services = [gw[@"services"] isKindOfClass:[NSArray class]] ? gw[@"services"] : @[];
    NSUInteger shown = 0;
    for (NSDictionary *svc in services) {
        if (shown >= 4) break;
        NSString *lbl = zh ? (svc[@"zh"] ?: svc[@"key"]) : (svc[@"en"] ?: svc[@"key"]);
        if (lbl.length == 0) continue;
        AGPillLabel *chip = [AGPillLabel pillWithText:lbl color:[AGTheme accentCyan]];
        chip.font = [AGTheme fontRounded:10.0 weight:UIFontWeightSemibold];
        chip.contentInsets = UIEdgeInsetsMake(2, 6, 2, 6);
        [self.servicesStrip addArrangedSubview:chip];
        shown++;
    }

    self.flowActive = enabled && hsActive;
    [self refreshLayers];
}

- (void)refreshLayers {
    UIColor *track = [[[AGTheme separatorColor] colorWithAlphaComponent:0.45] resolvedColorWithTraitCollection:self.traitCollection];
    self.leftTrack.strokeColor = track.CGColor;
    self.rightTrack.strokeColor = track.CGColor;

    UIColor *flow = self.flowActive ? [[AGTheme accentEmerald] resolvedColorWithTraitCollection:self.traitCollection] : [UIColor clearColor];
    self.leftFlow.strokeColor = flow.CGColor;
    self.rightFlow.strokeColor = flow.CGColor;

    [self.leftFlow removeAnimationForKey:@"flow"];
    [self.rightFlow removeAnimationForKey:@"flow"];
    if (self.flowActive) {
        CABasicAnimation *anim = [CABasicAnimation animationWithKeyPath:@"lineDashPhase"];
        anim.fromValue = @24;
        anim.toValue = @0;
        anim.duration = 1.0;
        anim.repeatCount = HUGE_VALF;
        [self.leftFlow addAnimation:anim forKey:@"flow"];
        [self.rightFlow addAnimation:anim forKey:@"flow"];
    }
}

- (void)tapUplink   { [AGTheme hapticLight]; if (self.onTapNode) self.onTapNode(@"uplink"); }
- (void)tapCore     { [AGTheme hapticLight]; if (self.onTapNode) self.onTapNode(@"gateway"); }
- (void)tapClients  { [AGTheme hapticLight]; if (self.onTapNode) self.onTapNode(@"clients"); }
- (void)handleBgTap { if (self.onTapPipeline) self.onTapPipeline(); }

@end
