#import "AGTopologyCanvasView.h"
#import "AGAdapterHelper.h"
#import "AGAppTheme.h"
#import "AGIPv4Classifier.h"
#import "AGRpcClient.h"

@implementation AGTopoNodeItem
@end

#pragma mark - Node Card Subview

@interface AGTopoNodeView : UIControl
@property (nonatomic, strong) AGTopoNodeItem *item;
@property (nonatomic, strong) UIView *iconCircle;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subLabel;
@property (nonatomic, strong) AGPillLabel *badgePill;
@property (nonatomic, assign) BOOL nodeSelected;
@end

@implementation AGTopoNodeView

- (instancetype)initWithItem:(AGTopoNodeItem *)item {
    self = [super initWithFrame:item.frame];
    if (self) {
        _item = item;
        self.backgroundColor = [AGTheme cardColor];
        self.layer.cornerRadius = 16.0;
        self.layer.cornerCurve = kCACornerCurveContinuous;

        BOOL isCore = [item.role isEqualToString:@"gateway"];
        CGFloat iconSz = isCore ? 38.0 : 32.0;

        _iconCircle = [[UIView alloc] init];
        _iconCircle.translatesAutoresizingMaskIntoConstraints = NO;
        _iconCircle.layer.cornerRadius = iconSz * 0.5;
        _iconCircle.backgroundColor = [item.accent colorWithAlphaComponent:0.15];
        _iconCircle.userInteractionEnabled = NO;

        _iconView = [[UIImageView alloc] initWithImage:AGProSymbol(item.symbol, isCore ? 18 : 15, UIImageSymbolWeightSemibold, item.accent)];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.userInteractionEnabled = NO;
        [_iconCircle addSubview:_iconView];

        _titleLabel = [[UILabel alloc] init];
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _titleLabel.text = item.title;
        _titleLabel.font = [AGTheme fontRounded:(isCore ? 13.5 : 12.5) weight:UIFontWeightBold];
        _titleLabel.textColor = [AGTheme textPrimary];
        _titleLabel.textAlignment = NSTextAlignmentCenter;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.userInteractionEnabled = NO;

        _subLabel = [[UILabel alloc] init];
        _subLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _subLabel.text = item.subtitle;
        _subLabel.font = [AGTheme fontMono:10.5 weight:UIFontWeightMedium];
        _subLabel.textColor = [AGTheme textSecondary];
        _subLabel.textAlignment = NSTextAlignmentCenter;
        _subLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        _subLabel.userInteractionEnabled = NO;

        [self addSubview:_iconCircle];
        [self addSubview:_titleLabel];
        [self addSubview:_subLabel];

        [NSLayoutConstraint activateConstraints:@[
            [_iconCircle.topAnchor constraintEqualToAnchor:self.topAnchor constant:10],
            [_iconCircle.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_iconCircle.widthAnchor constraintEqualToConstant:iconSz],
            [_iconCircle.heightAnchor constraintEqualToConstant:iconSz],
            [_iconView.centerXAnchor constraintEqualToAnchor:_iconCircle.centerXAnchor],
            [_iconView.centerYAnchor constraintEqualToAnchor:_iconCircle.centerYAnchor],
            [_titleLabel.topAnchor constraintEqualToAnchor:_iconCircle.bottomAnchor constant:6],
            [_titleLabel.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:8],
            [_titleLabel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-8],
            [_subLabel.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:2],
            [_subLabel.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:8],
            [_subLabel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-8],
        ]];

        if (item.badge.length > 0) {
            _badgePill = [AGPillLabel pillWithText:item.badge color:item.accent];
            _badgePill.font = [AGTheme fontRounded:9.5 weight:UIFontWeightBold];
            _badgePill.contentInsets = UIEdgeInsetsMake(2, 6, 2, 6);
            _badgePill.userInteractionEnabled = NO;
            [self addSubview:_badgePill];
            [NSLayoutConstraint activateConstraints:@[
                [_badgePill.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
                [_badgePill.topAnchor constraintEqualToAnchor:self.topAnchor constant:-9],
            ]];
        }

        [self syncBorder];
    }
    return self;
}

- (void)setNodeSelected:(BOOL)nodeSelected {
    _nodeSelected = nodeSelected;
    [self syncBorder];
    [UIView animateWithDuration:0.22 delay:0 usingSpringWithDamping:0.75 initialSpringVelocity:0.6 options:0 animations:^{
        self.transform = nodeSelected ? CGAffineTransformMakeScale(1.045, 1.045) : CGAffineTransformIdentity;
    } completion:nil];
}

- (void)syncBorder {
    BOOL dark = (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    if (self.nodeSelected) {
        self.layer.borderWidth = 2.0;
        self.layer.borderColor = [self.item.accent resolvedColorWithTraitCollection:self.traitCollection].CGColor;
        self.layer.shadowColor = [self.item.accent resolvedColorWithTraitCollection:self.traitCollection].CGColor;
        self.layer.shadowOpacity = dark ? 0.45 : 0.25;
        self.layer.shadowRadius = 12.0;
        self.layer.shadowOffset = CGSizeZero;
    } else {
        self.layer.borderWidth = dark ? 0.75 : 0.5;
        self.layer.borderColor = [[AGTheme cardBorderColor] resolvedColorWithTraitCollection:self.traitCollection].CGColor;
        self.layer.shadowColor = [UIColor blackColor].CGColor;
        self.layer.shadowOpacity = dark ? 0.0 : 0.06;
        self.layer.shadowRadius = 10.0;
        self.layer.shadowOffset = CGSizeMake(0, 3);
    }
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    [self syncBorder];
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    [UIView animateWithDuration:0.14 animations:^{
        CGFloat s = highlighted ? 0.96 : (self.nodeSelected ? 1.045 : 1.0);
        self.transform = CGAffineTransformMakeScale(s, s);
    }];
}

@end

#pragma mark - Edge Descriptor

@interface AGTopoEdgeSpec : NSObject
@property (nonatomic, assign) CGPoint from;
@property (nonatomic, assign) CGPoint to;
@property (nonatomic, strong) UIColor *color;
@property (nonatomic, assign) BOOL animated;
@property (nonatomic, assign) BOOL dashed;
@property (nonatomic, assign) BOOL horizontal;
@property (nonatomic, copy, nullable) NSString *label;
@end
@implementation AGTopoEdgeSpec
@end

#pragma mark - AGTopologyCanvasView

@interface AGTopologyCanvasView ()
@property (nonatomic, strong) NSMutableArray<AGTopoNodeItem *> *nodeItems;
@property (nonatomic, strong) NSMutableDictionary<NSString *, AGTopoNodeView *> *nodeViews;
@property (nonatomic, strong) NSMutableArray<AGTopoEdgeSpec *> *edges;
@property (nonatomic, strong) NSMutableArray<CALayer *> *edgeLayers;
@property (nonatomic, strong) NSMutableArray<UIView *> *edgeLabelViews;
@end

@implementation AGTopologyCanvasView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [AGTheme canvasColor];
        self.clipsToBounds = NO;
        _nodeItems = [NSMutableArray array];
        _nodeViews = [NSMutableDictionary dictionary];
        _edges = [NSMutableArray array];
        _edgeLayers = [NSMutableArray array];
        _edgeLabelViews = [NSMutableArray array];
    }
    return self;
}

- (void)drawRect:(CGRect)rect {
    // Subtle architectural dot grid (Apple Freeform / UniFi Topology aesthetic)
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    UIColor *dotColor = [[AGTheme textTertiary] colorWithAlphaComponent:0.22];
    CGContextSetFillColorWithColor(ctx, dotColor.CGColor);
    CGFloat spacing = 22.0;
    for (CGFloat y = 11.0; y < rect.size.height; y += spacing) {
        for (CGFloat x = 11.0; x < rect.size.width; x += spacing) {
            CGContextFillEllipseInRect(ctx, CGRectMake(x - 0.9, y - 0.9, 1.8, 1.8));
        }
    }
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    [self setNeedsDisplay];
    [self rebuildEdgeLayers];
}

- (CGSize)applyTopology:(NSDictionary *)topology canvasWidth:(CGFloat)minWidth {
    for (UIView *v in self.nodeViews.allValues) [v removeFromSuperview];
    [self.nodeViews removeAllObjects];
    [self.nodeItems removeAllObjects];
    [self.edges removeAllObjects];

    BOOL zh = AGAppIsZh();
    BOOL enabled = [topology[@"enabled"] boolValue];
    BOOL hsActive = [topology[@"hotspot_active"] boolValue];
    NSDictionary *uplink = topology[@"uplink"] ?: @{};
    NSDictionary *egress = [uplink[@"egress"] isKindOfClass:[NSDictionary class]] ? uplink[@"egress"] : @{};
    NSDictionary *fallback = [topology[@"fallback"] isKindOfClass:[NSDictionary class]] ? topology[@"fallback"] : @{};
    NSDictionary *gw = topology[@"gateway"] ?: @{};
    NSArray *branches = [topology[@"side_branches"] isKindOfClass:[NSArray class]] ? topology[@"side_branches"] : @[];
    NSArray *clients = [topology[@"clients"][@"items"] isKindOfClass:[NSArray class]] ? topology[@"clients"][@"items"] : @[];
    NSString *fwdMode = topology[@"forward_mode"] ?: @"nat";

    NSUInteger shownClients = MIN(clients.count, (NSUInteger)5);
    BOOL hasOverflowClient = clients.count > 5;
    NSUInteger clientSlots = MAX((NSUInteger)1, shownClients + (hasOverflowClient ? 1 : 0));

    CGFloat clientW = 118.0, clientGap = 14.0;
    CGFloat neededClientsW = clientSlots * clientW + (clientSlots - 1) * clientGap + 48.0;
    CGFloat neededBranchW = branches.count > 0 ? 430.0 : 0.0;
    CGFloat canvasW = MAX(minWidth, MAX(neededClientsW, neededBranchW));
    CGFloat cx = canvasW * 0.5;

    // --- Tier 0: WAN / Internet Cloud ---
    CGFloat yWan = 28.0;
    CGFloat wanW = 186.0, wanH = 82.0;
    BOOL hasEgress = ([egress[@"public_ip"] length] > 0);
    AGTopoNodeItem *wanItem = [[AGTopoNodeItem alloc] init];
    wanItem.nodeId = @"wan";
    wanItem.role = @"wan";
    wanItem.title = hasEgress ? [NSString stringWithFormat:@"%@ %@", egress[@"country_badge"] ?: @"🌐", egress[@"public_ip"]]
                              : AGL(@"公网 / Internet", @"Internet / WAN");
    wanItem.subtitle = hasEgress ? ([egress[@"isp"] length] ? egress[@"isp"] : (egress[@"nat_type"] ?: @"WAN"))
                                 : AGL(@"点击探测公网 IP", @"Tap to Probe WAN");
    wanItem.badge = [egress[@"nat_type"] length] ? egress[@"nat_type"] : nil;
    wanItem.symbol = @"globe.asia.australia.fill";
    wanItem.accent = hasEgress ? [AGTheme accentBlue] : [AGTheme textSecondary];
    wanItem.payload = egress;
    wanItem.frame = CGRectMake(cx - wanW * 0.5, yWan, wanW, wanH);
    [self.nodeItems addObject:wanItem];

    // --- Tier 1: Primary Uplink (+ Optional Failover) ---
    CGFloat yUp = yWan + wanH + 54.0;
    CGFloat upW = 166.0, upH = 84.0;
    BOOL hasFailover = [fallback[@"enabled"] boolValue] && [fallback[@"interface"] length] > 0 && ![fallback[@"interface"] isEqualToString:(uplink[@"interface"] ?: @"")];
    CGFloat upX = hasFailover ? (cx - upW - 16.0) : (cx - upW * 0.5);

    NSString *uKind = uplink[@"kind"] ?: @"other";
    NSString *uIf = uplink[@"interface"] ?: @"";
    NSString *uIP = uplink[@"ipv4"] ?: @"";
    NSString *uLabel = zh ? (uplink[@"label_zh"] ?: uIf) : (uplink[@"label_en"] ?: uIf);
    NSString *uSym = @"network";
    UIColor *uCol = [AGTheme accentBlue];
    if ([uKind isEqualToString:@"wifi"]) { uSym = @"wifi"; uCol = [AGTheme accentBlue]; }
    else if ([uKind isEqualToString:@"vpn"]) { uSym = @"lock.shield.fill"; uCol = [AGTheme accentViolet]; }
    else if ([uKind isEqualToString:@"usb"]) { uSym = @"cable.connector"; uCol = [AGTheme accentCyan]; }
    else if ([uKind isEqualToString:@"cellular"]) { uSym = @"antenna.radiowaves.left.and.right"; uCol = [AGTheme accentEmerald]; }

    AGTopoNodeItem *upItem = [[AGTopoNodeItem alloc] init];
    upItem.nodeId = @"uplink";
    upItem.role = @"uplink";
    upItem.title = uLabel.length ? [NSString stringWithFormat:@"%@ (%@)", uLabel, uIf] : AGL(@"系统默认出口", @"Native Uplink");
    upItem.subtitle = uIP.length ? uIP : @"--";
    upItem.badge = AGIPv4DiagnosticTag(uIP, zh, NO);
    upItem.symbol = uSym;
    upItem.accent = enabled ? uCol : [AGTheme textTertiary];
    upItem.payload = uplink;
    upItem.frame = CGRectMake(upX, yUp, upW, upH);
    [self.nodeItems addObject:upItem];

    // Edge: WAN -> Uplink
    AGTopoEdgeSpec *eWanUp = [[AGTopoEdgeSpec alloc] init];
    eWanUp.from = CGPointMake(CGRectGetMidX(wanItem.frame), CGRectGetMaxY(wanItem.frame));
    eWanUp.to   = CGPointMake(CGRectGetMidX(upItem.frame), CGRectGetMinY(upItem.frame));
    eWanUp.color = enabled ? uCol : [AGTheme textTertiary];
    eWanUp.animated = enabled;
    [self.edges addObject:eWanUp];

    // Optional Failover Standby Node
    AGTopoNodeItem *fbItem = nil;
    if (hasFailover) {
        CGFloat fbW = 134.0, fbH = 84.0;
        fbItem = [[AGTopoNodeItem alloc] init];
        fbItem.nodeId = @"fallback";
        fbItem.role = @"fallback";
        fbItem.title = [NSString stringWithFormat:@"%@ · %@", AGL(@"备选", @"Failover"), fallback[@"interface"]];
        fbItem.subtitle = [fallback[@"ipv4"] length] ? fallback[@"ipv4"] : AGL(@"待命", @"Standby");
        fbItem.badge = AGL(@"回落通道", @"Standby");
        fbItem.symbol = @"arrow.triangle.swap";
        fbItem.accent = [AGTheme accentAmber];
        fbItem.payload = fallback;
        fbItem.frame = CGRectMake(cx + 16.0, yUp, fbW, fbH);
        [self.nodeItems addObject:fbItem];
    }

    // --- Tier 2: AirGate Gateway Core (+ Side Branches) ---
    CGFloat yGw = yUp + upH + 66.0;
    CGFloat gwW = 178.0, gwH = 92.0;
    UIColor *gwCol = enabled ? (hsActive ? [AGTheme accentEmerald] : [AGTheme accentBlue]) : [AGTheme textTertiary];

    AGTopoNodeItem *gwItem = [[AGTopoNodeItem alloc] init];
    gwItem.nodeId = @"gateway";
    gwItem.role = @"gateway";
    gwItem.title = @"AirGate Core";
    gwItem.subtitle = [gw[@"bridge_ipv4"] length] ? [NSString stringWithFormat:@"bridge100 · %@", gw[@"bridge_ipv4"]]
                                                  : (enabled ? AGL(@"待命就绪", @"Standby") : AGL(@"已停用", @"Disabled"));
    gwItem.badge = [fwdMode isEqualToString:@"l2_bridge"] ? @"L2 BRIDGE" : ([fwdMode isEqualToString:@"native"] ? @"NATIVE" : @"PF NAT");
    gwItem.symbol = enabled ? @"bolt.horizontal.circle.fill" : @"pause.circle.fill";
    gwItem.accent = gwCol;
    gwItem.payload = topology;
    gwItem.frame = CGRectMake(cx - gwW * 0.5, yGw, gwW, gwH);
    [self.nodeItems addObject:gwItem];

    // Edge: Uplink -> Core
    NSDictionary *traffic = gw[@"traffic"] ?: @{};
    uint64_t downBps = [traffic[@"down_bps"] unsignedLongLongValue];
    uint64_t upBps = [traffic[@"up_bps"] unsignedLongLongValue];
    AGTopoEdgeSpec *eUpGw = [[AGTopoEdgeSpec alloc] init];
    eUpGw.from = CGPointMake(CGRectGetMidX(upItem.frame), CGRectGetMaxY(upItem.frame));
    eUpGw.to   = CGPointMake(CGRectGetMidX(gwItem.frame), CGRectGetMinY(gwItem.frame));
    eUpGw.color = gwCol;
    eUpGw.animated = enabled && hsActive;
    if ([traffic[@"enabled"] boolValue] && (downBps + upBps > 0)) {
        eUpGw.label = [NSString stringWithFormat:@"↓%@ ↑%@", AGFormatSpeed(downBps), AGFormatSpeed(upBps)];
    } else {
        eUpGw.label = gwItem.badge;
    }
    [self.edges addObject:eUpGw];

    if (fbItem) {
        AGTopoEdgeSpec *eFbGw = [[AGTopoEdgeSpec alloc] init];
        eFbGw.from = CGPointMake(CGRectGetMidX(fbItem.frame), CGRectGetMaxY(fbItem.frame));
        eFbGw.to   = CGPointMake(CGRectGetMaxX(gwItem.frame) - 24.0, CGRectGetMinY(gwItem.frame));
        eFbGw.color = [AGTheme accentAmber];
        eFbGw.dashed = YES;
        [self.edges addObject:eFbGw];
    }

    // Side Branches (Left & Right of Gateway Core)
    for (NSUInteger bi = 0; bi < MIN(branches.count, (NSUInteger)2); bi++) {
        NSDictionary *br = branches[bi];
        BOOL leftSide = (bi == 0);
        CGFloat brW = 112.0, brH = 74.0;
        CGFloat brX = leftSide ? MAX(10.0, CGRectGetMinX(gwItem.frame) - brW - 22.0)
                               : MIN(canvasW - brW - 10.0, CGRectGetMaxX(gwItem.frame) + 22.0);
        AGTopoNodeItem *brItem = [[AGTopoNodeItem alloc] init];
        brItem.nodeId = br[@"id"] ?: [NSString stringWithFormat:@"branch_%lu", (unsigned long)bi];
        brItem.role = @"branch";
        brItem.title = zh ? (br[@"zh"] ?: @"旁路") : (br[@"en"] ?: @"Branch");
        brItem.subtitle = br[@"detail"] ?: @"";
        brItem.symbol = [br[@"kind"] isEqualToString:@"usb_l2_member"] ? @"cable.connector" : @"arrow.triangle.branch";
        brItem.accent = [AGTheme accentViolet];
        brItem.payload = br;
        brItem.frame = CGRectMake(brX, yGw + (gwH - brH) * 0.5, brW, brH);
        [self.nodeItems addObject:brItem];

        AGTopoEdgeSpec *eBr = [[AGTopoEdgeSpec alloc] init];
        eBr.from = CGPointMake(leftSide ? CGRectGetMinX(gwItem.frame) : CGRectGetMaxX(gwItem.frame), CGRectGetMidY(gwItem.frame));
        eBr.to   = CGPointMake(leftSide ? CGRectGetMaxX(brItem.frame) : CGRectGetMinX(brItem.frame), CGRectGetMidY(brItem.frame));
        eBr.color = [AGTheme accentViolet];
        eBr.horizontal = YES;
        eBr.animated = YES;
        [self.edges addObject:eBr];
    }

    // --- Tier 3: Individual Clients Fan-Out ---
    CGFloat yCli = yGw + gwH + 68.0;
    CGFloat cliH = 82.0;

    if (clients.count == 0) {
        CGFloat eW = 166.0;
        AGTopoNodeItem *emptyItem = [[AGTopoNodeItem alloc] init];
        emptyItem.nodeId = @"client_empty";
        emptyItem.role = @"client_empty";
        emptyItem.title = AGL(@"等待设备接入", @"No Clients Yet");
        emptyItem.subtitle = hsActive ? @"Wi-Fi / USB" : AGL(@"个人热点未开启", @"Hotspot Off");
        emptyItem.symbol = @"laptopcomputer.and.iphone";
        emptyItem.accent = [AGTheme textTertiary];
        emptyItem.payload = @{};
        emptyItem.frame = CGRectMake(cx - eW * 0.5, yCli, eW, cliH);
        [self.nodeItems addObject:emptyItem];

        AGTopoEdgeSpec *e = [[AGTopoEdgeSpec alloc] init];
        e.from = CGPointMake(CGRectGetMidX(gwItem.frame), CGRectGetMaxY(gwItem.frame));
        e.to   = CGPointMake(CGRectGetMidX(emptyItem.frame), CGRectGetMinY(emptyItem.frame));
        e.color = [AGTheme textTertiary];
        e.dashed = YES;
        [self.edges addObject:e];
    } else {
        CGFloat rowW = clientSlots * clientW + (clientSlots - 1) * clientGap;
        CGFloat startX = cx - rowW * 0.5;
        for (NSUInteger i = 0; i < shownClients; i++) {
            NSDictionary *c = clients[i];
            BOOL blocked = [c[@"blocked"] boolValue];
            BOOL isUsb = [c[@"link_kind"] isEqualToString:@"usb"];
            uint64_t spd = [c[@"rx_bps"] unsignedLongLongValue] + [c[@"tx_bps"] unsignedLongLongValue];

            AGTopoNodeItem *ci = [[AGTopoNodeItem alloc] init];
            ci.nodeId = [NSString stringWithFormat:@"client_%lu", (unsigned long)i];
            ci.role = @"client";
            ci.title = [c[@"name"] length] ? c[@"name"] : (c[@"ip"] ?: @"Client");
            ci.subtitle = spd > 0 ? AGFormatSpeed(spd) : (c[@"ip"] ?: @"");
            ci.badge = blocked ? AGL(@"已拦截", @"Blocked") : (isUsb ? @"USB" : @"Wi-Fi");
            ci.symbol = blocked ? @"hand.raised.fill" : (isUsb ? @"cable.connector" : @"iphone");
            ci.accent = blocked ? [AGTheme accentRose] : (isUsb ? [AGTheme accentCyan] : [AGTheme accentBlue]);
            ci.payload = c;
            ci.frame = CGRectMake(startX + i * (clientW + clientGap), yCli, clientW, cliH);
            [self.nodeItems addObject:ci];

            AGTopoEdgeSpec *e = [[AGTopoEdgeSpec alloc] init];
            e.from = CGPointMake(CGRectGetMidX(gwItem.frame), CGRectGetMaxY(gwItem.frame));
            e.to   = CGPointMake(CGRectGetMidX(ci.frame), CGRectGetMinY(ci.frame));
            e.color = ci.accent;
            e.dashed = blocked;
            e.animated = (!blocked && enabled && hsActive);
            [self.edges addObject:e];
        }
        if (hasOverflowClient) {
            AGTopoNodeItem *more = [[AGTopoNodeItem alloc] init];
            more.nodeId = @"client_more";
            more.role = @"client_more";
            more.title = [NSString stringWithFormat:@"+%lu", (unsigned long)(clients.count - shownClients)];
            more.subtitle = AGL(@"更多设备", @"More Clients");
            more.symbol = @"ellipsis.circle.fill";
            more.accent = [AGTheme accentBlue];
            more.payload = @{ @"count": @(clients.count) };
            more.frame = CGRectMake(startX + shownClients * (clientW + clientGap), yCli, clientW, cliH);
            [self.nodeItems addObject:more];

            AGTopoEdgeSpec *e = [[AGTopoEdgeSpec alloc] init];
            e.from = CGPointMake(CGRectGetMidX(gwItem.frame), CGRectGetMaxY(gwItem.frame));
            e.to   = CGPointMake(CGRectGetMidX(more.frame), CGRectGetMinY(more.frame));
            e.color = [AGTheme textSecondary];
            e.dashed = YES;
            [self.edges addObject:e];
        }
    }

    CGFloat canvasH = yCli + cliH + 34.0;
    self.frame = CGRectMake(0, 0, canvasW, canvasH);

    // Build edge layers first (behind nodes)
    [self rebuildEdgeLayers];

    // Add node subviews
    for (AGTopoNodeItem *item in self.nodeItems) {
        AGTopoNodeView *nv = [[AGTopoNodeView alloc] initWithItem:item];
        nv.nodeSelected = [item.nodeId isEqualToString:self.selectedNodeId];
        [nv addTarget:self action:@selector(nodeTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:nv];
        self.nodeViews[item.nodeId] = nv;
    }

    [self setNeedsDisplay];
    return CGSizeMake(canvasW, canvasH);
}

- (void)rebuildEdgeLayers {
    for (CALayer *l in self.edgeLayers) [l removeFromSuperlayer];
    [self.edgeLayers removeAllObjects];
    for (UIView *v in self.edgeLabelViews) [v removeFromSuperview];
    [self.edgeLabelViews removeAllObjects];

    for (AGTopoEdgeSpec *e in self.edges) {
        UIBezierPath *path = [UIBezierPath bezierPath];
        [path moveToPoint:e.from];
        if (e.horizontal) {
            CGFloat midX = (e.from.x + e.to.x) * 0.5;
            [path addCurveToPoint:e.to controlPoint1:CGPointMake(midX, e.from.y) controlPoint2:CGPointMake(midX, e.to.y)];
        } else {
            CGFloat midY = (e.from.y + e.to.y) * 0.5;
            [path addCurveToPoint:e.to controlPoint1:CGPointMake(e.from.x, midY) controlPoint2:CGPointMake(e.to.x, midY)];
        }

        UIColor *resolved = [e.color resolvedColorWithTraitCollection:self.traitCollection];

        CAShapeLayer *track = [CAShapeLayer layer];
        track.path = path.CGPath;
        track.fillColor = [UIColor clearColor].CGColor;
        track.strokeColor = [resolved colorWithAlphaComponent:(e.dashed ? 0.45 : 0.25)].CGColor;
        track.lineWidth = 2.0;
        track.lineCap = kCALineCapRound;
        if (e.dashed) track.lineDashPattern = @[@5, @5];
        [self.layer insertSublayer:track atIndex:0];
        [self.edgeLayers addObject:track];

        if (e.animated) {
            CAShapeLayer *pulse = [CAShapeLayer layer];
            pulse.path = path.CGPath;
            pulse.fillColor = [UIColor clearColor].CGColor;
            pulse.strokeColor = resolved.CGColor;
            pulse.lineWidth = 2.5;
            pulse.lineCap = kCALineCapRound;
            pulse.lineDashPattern = @[@5, @11];
            CABasicAnimation *anim = [CABasicAnimation animationWithKeyPath:@"lineDashPhase"];
            anim.fromValue = @32;
            anim.toValue = @0;
            anim.duration = 1.15;
            anim.repeatCount = HUGE_VALF;
            [pulse addAnimation:anim forKey:@"flow"];
            [self.layer insertSublayer:pulse above:track];
            [self.edgeLayers addObject:pulse];
        }

        if (e.label.length > 0) {
            AGPillLabel *lbl = [AGPillLabel pillWithText:e.label color:e.color];
            lbl.font = [AGTheme fontMono:9.5 weight:UIFontWeightBold];
            lbl.contentInsets = UIEdgeInsetsMake(2, 7, 2, 7);
            lbl.backgroundColor = [AGTheme cardColor];
            lbl.layer.borderWidth = 0.75;
            lbl.layer.borderColor = [resolved colorWithAlphaComponent:0.4].CGColor;
            [lbl sizeToFit];
            CGSize sz = lbl.intrinsicContentSize;
            lbl.frame = CGRectMake((e.from.x + e.to.x) * 0.5 - sz.width * 0.5,
                                   (e.from.y + e.to.y) * 0.5 - sz.height * 0.5,
                                   sz.width, sz.height);
            [self addSubview:lbl];
            [self.edgeLabelViews addObject:lbl];
        }
    }
}

- (void)nodeTapped:(AGTopoNodeView *)sender {
    [AGTheme hapticLight];
    [self selectNodeWithId:sender.item.nodeId notify:YES];
}

- (void)selectNodeWithId:(NSString *)nodeId notify:(BOOL)notify {
    self.selectedNodeId = nodeId;
    AGTopoNodeItem *matched = nil;
    for (AGTopoNodeView *nv in self.nodeViews.allValues) {
        BOOL sel = [nv.item.nodeId isEqualToString:nodeId];
        nv.nodeSelected = sel;
        if (sel) matched = nv.item;
    }
    if (notify && self.onSelectNode) {
        self.onSelectNode(matched);
    }
}

@end
