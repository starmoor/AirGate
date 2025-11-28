#import "AGTopologyView.h"
#import "AGAdapterHelper.h"
#import "AGIPv4Classifier.h"
#import "AGRpcClient.h"
#import <QuartzCore/QuartzCore.h>

@interface AGTopologyIconNode : UIControl
@property (nonatomic, strong) UIView *haloView;
@property (nonatomic, strong) UIView *iconBox;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *badgeLabel;
@property (nonatomic, strong) UILabel *primaryLabel;
@property (nonatomic, strong) UILabel *secondaryLabel;
@property (nonatomic, assign) CGFloat iconSize;
@end

@implementation AGTopologyIconNode

- (instancetype)initWithIconSize:(CGFloat)size {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _iconSize = size;
        self.clipsToBounds = NO;

        _haloView = [[UIView alloc] init];
        _haloView.userInteractionEnabled = NO;
        _haloView.hidden = YES;

        _iconBox = [[UIView alloc] init];
        _iconBox.userInteractionEnabled = NO;
        _iconBox.layer.cornerRadius = (size >= 48) ? 15.0 : 13.0;
        _iconBox.layer.borderWidth = 1.0;

        _iconView = [[UIImageView alloc] init];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.userInteractionEnabled = NO;

        _badgeLabel = [[UILabel alloc] init];
        _badgeLabel.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightBold];
        _badgeLabel.textAlignment = NSTextAlignmentCenter;
        _badgeLabel.layer.cornerRadius = 9.0;
        _badgeLabel.clipsToBounds = YES;
        _badgeLabel.hidden = YES;
        _badgeLabel.userInteractionEnabled = NO;

        _primaryLabel = [[UILabel alloc] init];
        _primaryLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold];
        _primaryLabel.textColor = [UIColor labelColor];
        _primaryLabel.textAlignment = NSTextAlignmentCenter;
        _primaryLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _primaryLabel.adjustsFontSizeToFitWidth = YES;
        _primaryLabel.minimumScaleFactor = 0.82;
        _primaryLabel.userInteractionEnabled = NO;

        _secondaryLabel = [[UILabel alloc] init];
        _secondaryLabel.font = [UIFont monospacedDigitSystemFontOfSize:10.0 weight:UIFontWeightRegular];
        _secondaryLabel.textColor = [UIColor secondaryLabelColor];
        _secondaryLabel.textAlignment = NSTextAlignmentCenter;
        _secondaryLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        _secondaryLabel.adjustsFontSizeToFitWidth = YES;
        _secondaryLabel.minimumScaleFactor = 0.80;
        _secondaryLabel.userInteractionEnabled = NO;

        [self addSubview:_haloView];
        [self addSubview:_iconBox];
        [_iconBox addSubview:_iconView];
        [self addSubview:_badgeLabel];
        [self addSubview:_primaryLabel];
        [self addSubview:_secondaryLabel];
    }
    return self;
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    [UIView animateWithDuration:0.12 animations:^{
        self.iconBox.transform = highlighted ? CGAffineTransformMakeScale(0.93, 0.93) : CGAffineTransformIdentity;
        self.alpha = highlighted ? 0.78 : 1.0;
    }];
}

- (CGRect)iconFrameInSuperview {
    return [self convertRect:_iconBox.frame toView:self.superview];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat s = _iconSize;
    CGFloat topOffset = (48.0 - s) * 0.5;
    CGFloat ix = round((w - s) * 0.5);
    _iconBox.frame = CGRectMake(ix, topOffset, s, s);

    CGFloat haloPad = 4.0;
    _haloView.frame = CGRectInset(_iconBox.frame, -haloPad, -haloPad);
    _haloView.layer.cornerRadius = _iconBox.layer.cornerRadius + haloPad;

    CGFloat sym = round(s * 0.50);
    _iconView.frame = CGRectMake(round((s - sym) * 0.5), round((s - sym) * 0.5), sym, sym);

    if (!_badgeLabel.hidden) {
        CGSize bs = [_badgeLabel sizeThatFits:CGSizeMake(64, 18)];
        CGFloat bw = MAX(18.0, MIN(56.0, bs.width + 10.0));
        CGFloat bx = MIN(w - bw, CGRectGetMaxX(_iconBox.frame) - bw * 0.55);
        _badgeLabel.frame = CGRectMake(bx, MAX(-2.0, topOffset - 5.0), bw, 18.0);
    }

    CGFloat textY = 48.0 + 6.0;
    _primaryLabel.frame = CGRectMake(0, textY, w, 15.0);
    _secondaryLabel.frame = CGRectMake(0, textY + 16.0, w, 14.0);
}

@end

static NSString *AGFormatCompactSpeed(uint64_t bps) {
    if (bps < 1024) return [NSString stringWithFormat:@"%lluB", bps];
    double kb = (double)bps / 1024.0;
    if (kb < 1024.0) return [NSString stringWithFormat:@"%.0fK", kb];
    double mb = kb / 1024.0;
    if (mb < 100.0) return [NSString stringWithFormat:@"%.1fM", mb];
    return [NSString stringWithFormat:@"%.0fM", mb];
}

static NSString *AGLinkMediumBadge(NSString *kind) {
    if ([kind isEqualToString:@"vpn"]) return @"VPN";
    if ([kind isEqualToString:@"wifi"]) return @"Wi-Fi";
    if ([kind isEqualToString:@"usb"]) return @"USB";
    if ([kind isEqualToString:@"cellular"]) return @"5G/LTE";
    return @"WAN";
}

@implementation AGTopologyView {
    NSDictionary *_topology;
    BOOL _reachable;

    UIView *_card;
    UIControl *_headerControl;
    UIView *_headerDot;
    UILabel *_scenarioLabel;
    UILabel *_modePill;
    UIImageView *_chevronView;

    CAShapeLayer *_edgeLeftLayer;
    CAShapeLayer *_edgeRightLayer;
    UILabel *_edgeLeftLabel;
    UILabel *_edgeRightLabel;

    AGTopologyIconNode *_uplinkNode;
    AGTopologyIconNode *_gatewayNode;
    AGTopologyIconNode *_clientsNode;

    // Bottom single-row metric / service / anomaly strip
    UIView *_footerBox;
    UILabel *_footerLeftLabel;
    NSMutableArray<UILabel *> *_servicePills;
}

+ (CGFloat)preferredHeightForTopology:(nullable NSDictionary *)topology {
    (void)topology;
    return 198.0;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _showExpandButton = YES;
        _reachable = YES;
        _servicePills = [NSMutableArray array];
        self.backgroundColor = [UIColor clearColor];
        [self buildViews];
    }
    return self;
}

- (void)buildViews {
    _card = [[UIView alloc] init];
    _card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    _card.layer.cornerRadius = 16.0;
    [self addSubview:_card];

    _headerControl = [[UIControl alloc] init];
    [_headerControl addTarget:self action:@selector(handleExpand) forControlEvents:UIControlEventTouchUpInside];
    [_card addSubview:_headerControl];

    _headerDot = [[UIView alloc] init];
    _headerDot.layer.cornerRadius = 4.0;
    _headerDot.backgroundColor = [UIColor systemGrayColor];
    _headerDot.userInteractionEnabled = NO;
    [_headerControl addSubview:_headerDot];

    _scenarioLabel = [[UILabel alloc] init];
    _scenarioLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightSemibold];
    _scenarioLabel.textColor = [UIColor labelColor];
    _scenarioLabel.text = AGL(@"正在加载拓扑…", @"Loading Topology…");
    _scenarioLabel.adjustsFontSizeToFitWidth = YES;
    _scenarioLabel.minimumScaleFactor = 0.85;
    _scenarioLabel.userInteractionEnabled = NO;
    [_headerControl addSubview:_scenarioLabel];

    _modePill = [[UILabel alloc] init];
    _modePill.font = [UIFont monospacedSystemFontOfSize:9.5 weight:UIFontWeightSemibold];
    _modePill.textAlignment = NSTextAlignmentCenter;
    _modePill.layer.cornerRadius = 6.0;
    _modePill.clipsToBounds = YES;
    _modePill.userInteractionEnabled = NO;
    [_headerControl addSubview:_modePill];

    _chevronView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"]];
    _chevronView.tintColor = [UIColor tertiaryLabelColor];
    _chevronView.contentMode = UIViewContentModeScaleAspectFit;
    _chevronView.userInteractionEnabled = NO;
    [_headerControl addSubview:_chevronView];

    _edgeLeftLayer = [CAShapeLayer layer];
    _edgeLeftLayer.fillColor = [UIColor clearColor].CGColor;
    _edgeLeftLayer.lineWidth = 1.8;
    _edgeLeftLayer.lineCap = kCALineCapRound;
    [_card.layer addSublayer:_edgeLeftLayer];

    _edgeRightLayer = [CAShapeLayer layer];
    _edgeRightLayer.fillColor = [UIColor clearColor].CGColor;
    _edgeRightLayer.lineWidth = 1.8;
    _edgeRightLayer.lineCap = kCALineCapRound;
    [_card.layer addSublayer:_edgeRightLayer];

    _edgeLeftLabel = [[UILabel alloc] init];
    _edgeLeftLabel.font = [UIFont monospacedDigitSystemFontOfSize:9.5 weight:UIFontWeightMedium];
    _edgeLeftLabel.textColor = [UIColor secondaryLabelColor];
    _edgeLeftLabel.textAlignment = NSTextAlignmentCenter;
    _edgeLeftLabel.userInteractionEnabled = NO;
    [_card addSubview:_edgeLeftLabel];

    _edgeRightLabel = [[UILabel alloc] init];
    _edgeRightLabel.font = [UIFont monospacedDigitSystemFontOfSize:9.5 weight:UIFontWeightMedium];
    _edgeRightLabel.textColor = [UIColor secondaryLabelColor];
    _edgeRightLabel.textAlignment = NSTextAlignmentCenter;
    _edgeRightLabel.userInteractionEnabled = NO;
    [_card addSubview:_edgeRightLabel];

    _uplinkNode = [[AGTopologyIconNode alloc] initWithIconSize:44.0];
    [_uplinkNode addTarget:self action:@selector(handleUplinkTap) forControlEvents:UIControlEventTouchUpInside];
    [_card addSubview:_uplinkNode];

    _gatewayNode = [[AGTopologyIconNode alloc] initWithIconSize:48.0];
    [_gatewayNode addTarget:self action:@selector(handleGatewayTap) forControlEvents:UIControlEventTouchUpInside];
    [_card addSubview:_gatewayNode];

    _clientsNode = [[AGTopologyIconNode alloc] initWithIconSize:44.0];
    [_clientsNode addTarget:self action:@selector(handleClientsTap) forControlEvents:UIControlEventTouchUpInside];
    [_card addSubview:_clientsNode];

    _footerBox = [[UIView alloc] init];
    _footerBox.layer.cornerRadius = 9.0;
    [_card addSubview:_footerBox];

    _footerLeftLabel = [[UILabel alloc] init];
    _footerLeftLabel.font = [UIFont monospacedDigitSystemFontOfSize:11.0 weight:UIFontWeightMedium];
    _footerLeftLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [_footerBox addSubview:_footerLeftLabel];

    for (NSInteger i = 0; i < 3; i++) {
        UILabel *pill = [[UILabel alloc] init];
        pill.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightSemibold];
        pill.textAlignment = NSTextAlignmentCenter;
        pill.layer.cornerRadius = 5.0;
        pill.clipsToBounds = YES;
        pill.hidden = YES;
        [_footerBox addSubview:pill];
        [_servicePills addObject:pill];
    }
}

- (void)setShowExpandButton:(BOOL)showExpandButton {
    _showExpandButton = showExpandButton;
    _chevronView.hidden = !showExpandButton;
    _headerControl.userInteractionEnabled = showExpandButton;
    [self setNeedsLayout];
}

- (void)setOnGatewayTapped:(void (^)(void))onGatewayTapped {
    _onGatewayTapped = [onGatewayTapped copy];
    _gatewayNode.userInteractionEnabled = (_onGatewayTapped != nil);
}

- (void)handleExpand {
    if (self.onExpandTapped) self.onExpandTapped();
}

- (void)handleUplinkTap {
    NSString *iface = _topology[@"uplink"][@"iface"] ?: @"";
    if (self.onUplinkTapped) self.onUplinkTapped(iface);
}

- (void)handleGatewayTap {
    if (self.onGatewayTapped) self.onGatewayTapped();
}

- (void)handleClientsTap {
    NSArray *items = _topology[@"clients"][@"items"];
    NSDictionary *single = ([items isKindOfClass:[NSArray class]] && items.count == 1) ? items.firstObject : nil;
    if (self.onClientTapped) self.onClientTapped(single);
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    [self applyVisualStyling];
}

- (void)updateWithTopology:(nullable NSDictionary *)topology daemonReachable:(BOOL)reachable {
    _topology = topology;
    _reachable = reachable;
    [self applyVisualStyling];
    [self setNeedsLayout];
}

- (void)applyBadgeToLabel:(UILabel *)lbl text:(NSString *)text bg:(UIColor *)bg fg:(UIColor *)fg {
    if (text.length == 0) {
        lbl.hidden = YES;
        return;
    }
    lbl.hidden = NO;
    lbl.text = text;
    lbl.backgroundColor = bg;
    lbl.textColor = fg;
}

- (void)styleIconNode:(AGTopologyIconNode *)node symbol:(NSString *)symName tint:(UIColor *)tint active:(BOOL)active halo:(BOOL)halo {
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightMedium];
    node.iconView.image = [UIImage systemImageNamed:symName withConfiguration:cfg];
    node.iconView.tintColor = tint;
    node.iconBox.backgroundColor = active ? [tint colorWithAlphaComponent:0.13] : [UIColor tertiarySystemGroupedBackgroundColor];
    node.iconBox.layer.borderColor = active ? [tint colorWithAlphaComponent:0.32].CGColor : [UIColor separatorColor].CGColor;
    node.haloView.hidden = !halo;
    if (halo) {
        node.haloView.backgroundColor = [tint colorWithAlphaComponent:0.08];
    }
}

- (void)applyVisualStyling {
    BOOL zh = AGAppIsZh();
    UIColor *neutralBg = [UIColor tertiarySystemGroupedBackgroundColor];

    for (UILabel *p in _servicePills) p.hidden = YES;

    if (!_reachable) {
        _headerDot.backgroundColor = [UIColor systemRedColor];
        _scenarioLabel.text = AGL(@"守护进程离线", @"Daemon Offline");
        [self applyBadgeToLabel:_modePill text:@"OFFLINE"
                             bg:[[UIColor systemRedColor] colorWithAlphaComponent:0.14]
                             fg:[UIColor systemRedColor]];

        [self styleIconNode:_uplinkNode symbol:@"wifi.exclamationmark" tint:[UIColor systemGrayColor] active:NO halo:NO];
        _uplinkNode.primaryLabel.text = AGL(@"出口未知", @"Uplink");
        _uplinkNode.secondaryLabel.text = @"—";
        _uplinkNode.badgeLabel.hidden = YES;

        [self styleIconNode:_gatewayNode symbol:@"iphone" tint:[UIColor systemRedColor] active:YES halo:NO];
        _gatewayNode.primaryLabel.text = AGL(@"本机网络", @"Host");
        _gatewayNode.secondaryLabel.text = @"airgated";
        _gatewayNode.badgeLabel.hidden = YES;

        [self styleIconNode:_clientsNode symbol:@"personalhotspot" tint:[UIColor systemGrayColor] active:NO halo:NO];
        _clientsNode.primaryLabel.text = AGL(@"个人热点", @"Hotspot");
        _clientsNode.secondaryLabel.text = @"—";
        _clientsNode.badgeLabel.hidden = YES;

        _edgeLeftLabel.text = @"";
        _edgeRightLabel.text = @"";
        _footerBox.backgroundColor = [[UIColor systemRedColor] colorWithAlphaComponent:0.12];
        _footerLeftLabel.textColor = [UIColor systemRedColor];
        _footerLeftLabel.text = AGL(@"⚠ 无法连接 airgated 守护进程", @"⚠ Cannot connect to airgated");
        [self updateEdgeColors];
        return;
    }

    if (!_topology) return;

    BOOL enabled = [_topology[@"enabled"] boolValue];
    BOOL hotspotActive = [_topology[@"hotspot_active"] boolValue];
    NSString *stage = _topology[@"hotspot_stage"] ?: @"off";
    NSString *fwdMode = _topology[@"forward_mode"] ?: @"host";
    NSDictionary *uplink = _topology[@"uplink"] ?: @{};
    NSDictionary *fallback = _topology[@"fallback"] ?: @{};
    NSDictionary *gw = _topology[@"gateway"] ?: @{};
    NSDictionary *clientsObj = _topology[@"clients"] ?: @{};
    NSArray<NSDictionary *> *clientItems = [clientsObj[@"items"] isKindOfClass:[NSArray class]] ? clientsObj[@"items"] : @[];
    NSArray<NSDictionary *> *services = [gw[@"services"] isKindOfClass:[NSArray class]] ? gw[@"services"] : @[];
    NSArray<NSDictionary *> *anomalies = [_topology[@"anomalies"] isKindOfClass:[NSArray class]] ? _topology[@"anomalies"] : @[];

    // Header status dot + scenario
    BOOL hasError = NO, hasWarn = NO;
    for (NSDictionary *a in anomalies) {
        if ([a[@"severity"] isEqualToString:@"error"]) hasError = YES;
        else if ([a[@"severity"] isEqualToString:@"warn"]) hasWarn = YES;
    }
    if (!enabled) _headerDot.backgroundColor = [UIColor systemGrayColor];
    else if (hasError) _headerDot.backgroundColor = [UIColor systemRedColor];
    else if (hasWarn) _headerDot.backgroundColor = [UIColor systemOrangeColor];
    else if (hotspotActive) _headerDot.backgroundColor = [UIColor systemGreenColor];
    else _headerDot.backgroundColor = [UIColor systemBlueColor];

    _scenarioLabel.text = zh ? (_topology[@"scenario_zh"] ?: @"AirGate") : (_topology[@"scenario_en"] ?: @"AirGate");

    NSString *modeText = @"HOST";
    UIColor *modeColor = [UIColor systemBlueColor];
    if ([fwdMode isEqualToString:@"l2_bridge"]) { modeText = @"L2 BRIDGE"; modeColor = [UIColor systemTealColor]; }
    else if ([fwdMode isEqualToString:@"nat"])   { modeText = @"PF NAT";    modeColor = [UIColor systemGreenColor]; }
    else if ([fwdMode isEqualToString:@"native"]){ modeText = @"NATIVE";    modeColor = [UIColor systemGrayColor]; }
    else if ([fwdMode isEqualToString:@"standby"]){ modeText = @"HOST";     modeColor = [UIColor systemBlueColor]; }
    [self applyBadgeToLabel:_modePill text:modeText bg:[modeColor colorWithAlphaComponent:0.14] fg:modeColor];

    // 1. Left Icon Node: Uplink
    BOOL upOk = [uplink[@"up"] boolValue];
    BOOL fbTriggered = [fallback[@"triggered"] boolValue];
    NSString *upKind = uplink[@"kind"] ?: @"other";
    NSString *upIface = uplink[@"iface"] ?: @"";
    NSString *underlayIf = uplink[@"underlay_iface"] ?: @"";
    NSString *upLabel = zh ? (uplink[@"label_zh"] ?: @"出口") : (uplink[@"label_en"] ?: @"Uplink");
    NSString *upCidr = [uplink[@"ipv4_cidr"] length] ? uplink[@"ipv4_cidr"] : (uplink[@"ipv4"] ?: @"");
    NSDictionary *egress = [uplink[@"egress"] isKindOfClass:[NSArray class]] ? @{} : (uplink[@"egress"] ?: @{});
    NSString *cc = egress[@"country_code"] ?: @"";
    NSString *flagOnly = AGCountryFlagEmoji(cc.length ? cc : egress[@"country"]);
    NSString *ipTag = zh ? (uplink[@"ipv4_tag_zh"] ?: @"") : (uplink[@"ipv4_tag_en"] ?: @"");
    NSString *ipKind = uplink[@"ipv4_kind"] ?: @"";

    NSString *upSym = @"network";
    if ([upKind isEqualToString:@"wifi"]) upSym = @"wifi";
    else if ([upKind isEqualToString:@"vpn"]) upSym = @"lock.shield.fill";
    else if ([upKind isEqualToString:@"usb"]) upSym = @"cable.connector";
    else if ([upKind isEqualToString:@"cellular"]) upSym = @"antenna.radiowaves.left.and.right";

    UIColor *upTint = !upOk ? [UIColor systemRedColor]
                    : (fbTriggered ? [UIColor systemOrangeColor]
                                   : ([upKind isEqualToString:@"vpn"] ? [UIColor systemPurpleColor] : [UIColor systemBlueColor]));
    [self styleIconNode:_uplinkNode symbol:upSym tint:upTint active:upOk halo:NO];
    _uplinkNode.primaryLabel.text = upIface.length ? upIface : upLabel;
    if (underlayIf.length > 0) {
        _uplinkNode.secondaryLabel.text = [NSString stringWithFormat:@"via %@", underlayIf];
    } else {
        _uplinkNode.secondaryLabel.text = upLabel;
    }

    // Priority single micro-badge on Uplink: Country Flag > High-Signal IPv4 Tag > Failover
    if (flagOnly.length > 0) {
        [self applyBadgeToLabel:_uplinkNode.badgeLabel text:flagOnly
                             bg:[UIColor systemBackgroundColor]
                             fg:[UIColor labelColor]];
        _uplinkNode.badgeLabel.layer.borderWidth = 0.5;
        _uplinkNode.badgeLabel.layer.borderColor = [UIColor separatorColor].CGColor;
    } else if (ipTag.length > 0) {
        UIColor *tc = [UIColor systemBlueColor];
        if ([ipKind isEqualToString:@"fake_ip"]) tc = [UIColor systemPurpleColor];
        else if ([ipKind isEqualToString:@"cgnat"] || [ipKind isEqualToString:@"link_local"]) tc = [UIColor systemOrangeColor];
        else if ([ipKind isEqualToString:@"public"]) tc = [UIColor systemGreenColor];
        [self applyBadgeToLabel:_uplinkNode.badgeLabel text:ipTag bg:tc fg:[UIColor whiteColor]];
        _uplinkNode.badgeLabel.layer.borderWidth = 0;
    } else if (fbTriggered) {
        [self applyBadgeToLabel:_uplinkNode.badgeLabel text:@"FB" bg:[UIColor systemOrangeColor] fg:[UIColor whiteColor]];
        _uplinkNode.badgeLabel.layer.borderWidth = 0;
    } else {
        _uplinkNode.badgeLabel.hidden = YES;
    }

    // 2. Center Icon Node: Host Network (hotspot off) vs iPhone Gateway (hotspot on)
    if (hotspotActive) {
        NSString *brCidr = [gw[@"bridge_ipv4_cidr"] length] ? gw[@"bridge_ipv4_cidr"] : (gw[@"bridge_ipv4"] ?: @"");
        UIColor *gwTint = !enabled ? [UIColor systemGrayColor]
                        : ([stage isEqualToString:@"ready"] ? [UIColor systemBlueColor] : [UIColor systemOrangeColor]);
        [self styleIconNode:_gatewayNode symbol:@"iphone" tint:gwTint active:enabled halo:enabled];
        _gatewayNode.primaryLabel.text = AGL(@"iPhone 网关", @"Gateway");
        _gatewayNode.secondaryLabel.text = brCidr.length ? brCidr : AGHotspotStageTitle(stage);
    } else {
        UIColor *hostTint = enabled ? [UIColor systemBlueColor] : [UIColor systemGrayColor];
        [self styleIconNode:_gatewayNode symbol:@"iphone" tint:hostTint active:enabled halo:NO];
        _gatewayNode.primaryLabel.text = AGL(@"本机网络", @"Host");
        _gatewayNode.secondaryLabel.text = upCidr.length ? upCidr : (upIface.length ? upIface : @"iPhone");
    }
    _gatewayNode.badgeLabel.hidden = YES;

    // 3. Right Icon Node: Personal Hotspot (off) vs Downstream Clients (on)
    NSInteger totalClients = [clientsObj[@"total"] integerValue];
    NSInteger blockedClients = [clientsObj[@"blocked_count"] integerValue];
    NSInteger usbCnt = 0;
    for (NSDictionary *c in clientItems) {
        if ([c[@"link_kind"] isEqualToString:@"usb"]) usbCnt++;
    }

    if (hotspotActive) {
        UIColor *cliTint = (totalClients > 0)
                         ? (blockedClients > 0 ? [UIColor systemOrangeColor] : [UIColor systemGreenColor])
                         : [UIColor systemBlueColor];
        [self styleIconNode:_clientsNode symbol:@"laptopcomputer.and.iphone" tint:cliTint active:(totalClients > 0) halo:NO];
        _clientsNode.primaryLabel.text = (totalClients > 0)
            ? [NSString stringWithFormat:AGL(@"%ld 台在线", @"%ld online"), (long)totalClients]
            : AGL(@"接入终端", @"Clients");
        if (clientItems.count > 0) {
            NSDictionary *top = clientItems.firstObject;
            _clientsNode.secondaryLabel.text = top[@"name"] ?: top[@"ip"] ?: @"";
        } else {
            _clientsNode.secondaryLabel.text = AGL(@"等待连接", @"Waiting");
        }
        if (totalClients > 0) {
            UIColor *bColor = (blockedClients > 0) ? [UIColor systemRedColor] : [UIColor systemGreenColor];
            [self applyBadgeToLabel:_clientsNode.badgeLabel
                               text:[NSString stringWithFormat:@"%ld", (long)totalClients]
                                 bg:bColor
                                 fg:[UIColor whiteColor]];
            _clientsNode.badgeLabel.layer.borderWidth = 0;
        } else {
            _clientsNode.badgeLabel.hidden = YES;
        }
    } else {
        BOOL starting = [stage isEqualToString:@"starting_ap"] || [stage isEqualToString:@"waiting_bridge"];
        UIColor *hsTint = starting ? [UIColor systemOrangeColor] : [UIColor systemGrayColor];
        [self styleIconNode:_clientsNode symbol:@"personalhotspot" tint:hsTint active:starting halo:NO];
        _clientsNode.primaryLabel.text = AGL(@"个人热点", @"Hotspot");
        _clientsNode.secondaryLabel.text = starting ? AGHotspotStageTitle(stage) : AGL(@"未开启", @"Off");
        _clientsNode.badgeLabel.hidden = YES;
    }

    // Long Edge Captions (pure visual status indicators, never empty)
    NSUInteger pfStates = [gw[@"active_pf_states"] unsignedIntegerValue];
    if ([fwdMode isEqualToString:@"l2_bridge"]) {
        _edgeLeftLabel.text = @"L2";
    } else if (pfStates > 0) {
        _edgeLeftLabel.text = [NSString stringWithFormat:@"%lu conn", (unsigned long)pfStates];
    } else if (hotspotActive && enabled) {
        _edgeLeftLabel.text = @"NAT";
    } else {
        _edgeLeftLabel.text = AGLinkMediumBadge(upKind);
    }

    if (totalClients > 0) {
        if (usbCnt > 0 && usbCnt < totalClients) _edgeRightLabel.text = @"Wi-Fi·USB";
        else if (usbCnt > 0) _edgeRightLabel.text = @"USB";
        else _edgeRightLabel.text = @"Wi-Fi";
    } else if (hotspotActive) {
        _edgeRightLabel.text = @"AP";
    } else {
        _edgeRightLabel.text = @"OFF";
    }

    // Bottom single-row strip: Anomaly takes precedence; otherwise Speed/WAN left + max 2 service pills right
    if (anomalies.count > 0) {
        NSDictionary *top = anomalies.firstObject;
        NSString *sev = top[@"severity"] ?: @"info";
        UIColor *c = [sev isEqualToString:@"error"] ? [UIColor systemRedColor]
                   : ([sev isEqualToString:@"warn"] ? [UIColor systemOrangeColor] : [UIColor secondaryLabelColor]);
        _footerBox.backgroundColor = [c colorWithAlphaComponent:0.12];
        _footerLeftLabel.textColor = c;
        _footerLeftLabel.text = [NSString stringWithFormat:@"⚠ %@", zh ? (top[@"zh"] ?: @"") : (top[@"en"] ?: @"")];
    } else {
        _footerBox.backgroundColor = neutralBg;
        _footerLeftLabel.textColor = [UIColor secondaryLabelColor];

        NSDictionary *traffic = gw[@"traffic"] ?: @{};
        if ([traffic[@"enabled"] boolValue]) {
            uint64_t downBps = [traffic[@"down_bps"] unsignedLongLongValue];
            uint64_t upBps = [traffic[@"up_bps"] unsignedLongLongValue];
            _footerLeftLabel.text = [NSString stringWithFormat:@"↓ %@/s   ↑ %@/s",
                                     AGFormatCompactSpeed(downBps), AGFormatCompactSpeed(upBps)];
        } else if ([egress[@"public_ip"] length] > 0) {
            NSString *nat = [egress[@"nat_type"] length] ? egress[@"nat_type"] : @"";
            NSString *shortNat = ([nat containsString:@"Cone"]) ? @"Cone"
                               : (([nat containsString:@"Symmetric"]) ? @"Sym NAT"
                               : (([nat containsString:@"Open"]) ? @"Open" : @""));
            _footerLeftLabel.text = shortNat.length
                ? [NSString stringWithFormat:@"%@ %@ · %@", AGL(@"公网", @"WAN"), egress[@"public_ip"], shortNat]
                : [NSString stringWithFormat:@"%@ %@", AGL(@"公网", @"WAN"), egress[@"public_ip"]];
        } else {
            NSString *modeTitle = AGUplinkModeTitle(uplink[@"mode"] ?: @"auto");
            _footerLeftLabel.text = [NSString stringWithFormat:@"%@: %@", AGL(@"策略", @"Policy"), modeTitle];
        }

        // Up to 2 concise service pills + "+N"
        NSUInteger maxVisible = MIN((NSUInteger)2, services.count);
        for (NSUInteger i = 0; i < maxVisible; i++) {
            NSDictionary *s = services[i];
            NSString *shortTitle = zh ? (s[@"zh"] ?: @"") : (s[@"en"] ?: @"");
            if (shortTitle.length > 8) shortTitle = [[shortTitle substringToIndex:6] stringByAppendingString:@"…"];
            [self applyBadgeToLabel:_servicePills[i]
                               text:shortTitle
                                 bg:[[UIColor systemIndigoColor] colorWithAlphaComponent:0.14]
                                 fg:[UIColor systemIndigoColor]];
        }
        if (services.count > 2) {
            [self applyBadgeToLabel:_servicePills[2]
                               text:[NSString stringWithFormat:@"+%lu", (unsigned long)(services.count - 2)]
                                 bg:[[UIColor systemIndigoColor] colorWithAlphaComponent:0.10]
                                 fg:[UIColor systemIndigoColor]];
        }
    }

    [self updateEdgeColors];
}

- (void)updateEdgeColors {
    BOOL enabled = [_topology[@"enabled"] boolValue];
    BOOL hotspotActive = [_topology[@"hotspot_active"] boolValue];
    BOOL upOk = [_topology[@"uplink"][@"up"] boolValue];
    BOOL fbTriggered = [_topology[@"fallback"][@"triggered"] boolValue];
    NSInteger clients = [_topology[@"clients"][@"total"] integerValue];

    UIColor *leftColor = (!_reachable) ? [UIColor systemGray3Color]
                       : (!upOk ? [UIColor systemRedColor]
                                : (fbTriggered ? [UIColor systemOrangeColor]
                                               : (hotspotActive ? [UIColor systemGreenColor] : [UIColor systemBlueColor])));
    UIColor *rightColor = (!_reachable || !enabled || !hotspotActive) ? [UIColor systemGray3Color]
                        : (clients > 0 ? [UIColor systemGreenColor] : [UIColor systemBlueColor]);

    _edgeLeftLayer.strokeColor = leftColor.CGColor;
    _edgeRightLayer.strokeColor = rightColor.CGColor;

    // Left edge is solid whenever the active uplink is up (both Host mode and Gateway mode)
    BOOL leftSolid = (_reachable && upOk);
    BOOL rightSolid = (_reachable && enabled && hotspotActive && clients > 0);
    _edgeLeftLayer.lineDashPattern = leftSolid ? nil : @[@3, @3];
    _edgeRightLayer.lineDashPattern = rightSolid ? nil : @[@3, @3];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    CGFloat outerX = 16.0;
    CGFloat cardW = MAX(0, w - outerX * 2);
    CGFloat cardH = MAX(0, h - 14.0);
    _card.frame = CGRectMake(outerX, 10.0, cardW, cardH);

    CGFloat pad = 14.0;
    CGFloat innerW = MAX(0, cardW - pad * 2);

    // Row 1: Header (24pt)
    _headerControl.frame = CGRectMake(pad, 10.0, innerW, 24.0);
    _headerDot.frame = CGRectMake(0, 8.0, 8.0, 8.0);

    CGFloat rightX = innerW;
    if (!_chevronView.hidden) {
        _chevronView.frame = CGRectMake(rightX - 10.0, 6.0, 10.0, 12.0);
        rightX -= 16.0;
    }
    CGSize ps = [_modePill sizeThatFits:CGSizeMake(90, 18)];
    CGFloat pw = _modePill.hidden ? 0 : (ps.width + 12.0);
    if (pw > 0) {
        _modePill.frame = CGRectMake(rightX - pw, 3.0, pw, 18.0);
        rightX -= (pw + 8.0);
    }
    _scenarioLabel.frame = CGRectMake(14.0, 2.0, MAX(0, rightX - 14.0), 20.0);

    // Row 2 + 3: Icon-first 3 nodes
    CGFloat nodeY = 46.0;
    CGFloat nodeH = 84.0;
    CGFloat sideSlotW = MIN(104.0, floor(innerW * 0.28));
    CGFloat midSlotW = MIN(112.0, floor(innerW * 0.305));

    _uplinkNode.frame = CGRectMake(pad, nodeY, sideSlotW, nodeH);
    _gatewayNode.frame = CGRectMake(round(pad + (innerW - midSlotW) * 0.5), nodeY, midSlotW, nodeH);
    _clientsNode.frame = CGRectMake(pad + innerW - sideSlotW, nodeY, sideSlotW, nodeH);

    [_uplinkNode layoutIfNeeded];
    [_gatewayNode layoutIfNeeded];
    [_clientsNode layoutIfNeeded];

    CGRect upIcon = [_uplinkNode iconFrameInSuperview];
    CGRect gwIcon = [_gatewayNode iconFrameInSuperview];
    CGRect clIcon = [_clientsNode iconFrameInSuperview];
    CGFloat midY = CGRectGetMidY(gwIcon);

    CGFloat leftStart = CGRectGetMaxX(upIcon) + 6.0;
    CGFloat leftEnd = CGRectGetMinX(gwIcon) - 6.0;
    CGFloat rightStart = CGRectGetMaxX(gwIcon) + 6.0;
    CGFloat rightEnd = CGRectGetMinX(clIcon) - 6.0;

    [self drawArrowLayer:_edgeLeftLayer fromX:leftStart toX:leftEnd y:midY];
    [self drawArrowLayer:_edgeRightLayer fromX:rightStart toX:rightEnd y:midY];

    _edgeLeftLabel.frame = CGRectMake(leftStart - 4.0, midY - 17.0, MAX(0, (leftEnd - leftStart) + 8.0), 13.0);
    _edgeRightLabel.frame = CGRectMake(rightStart - 4.0, midY - 17.0, MAX(0, (rightEnd - rightStart) + 8.0), 13.0);

    // Row 4: Bottom Single-Row Capsule Strip (28pt)
    CGFloat footerY = nodeY + nodeH + 12.0;
    _footerBox.frame = CGRectMake(pad, footerY, innerW, 28.0);

    CGFloat pillRight = innerW - 8.0;
    for (NSInteger i = (NSInteger)_servicePills.count - 1; i >= 0; i--) {
        UILabel *pill = _servicePills[i];
        if (pill.hidden) continue;
        CGSize s = [pill sizeThatFits:CGSizeMake(72, 18)];
        CGFloat wPill = MIN(66.0, s.width + 10.0);
        pill.frame = CGRectMake(pillRight - wPill, 5.0, wPill, 18.0);
        pillRight -= (wPill + 4.0);
    }
    _footerLeftLabel.frame = CGRectMake(10.0, 0, MAX(0, pillRight - 14.0), 28.0);
}

- (void)drawArrowLayer:(CAShapeLayer *)layer fromX:(CGFloat)x1 toX:(CGFloat)x2 y:(CGFloat)y {
    if (x2 <= x1 + 6) {
        layer.path = NULL;
        return;
    }
    UIBezierPath *p = [UIBezierPath bezierPath];
    [p moveToPoint:CGPointMake(x1, y)];
    [p addLineToPoint:CGPointMake(x2, y)];
    [p moveToPoint:CGPointMake(x2 - 4.5, y - 3.5)];
    [p addLineToPoint:CGPointMake(x2, y)];
    [p addLineToPoint:CGPointMake(x2 - 4.5, y + 3.5)];
    layer.path = p.CGPath;
}

@end
