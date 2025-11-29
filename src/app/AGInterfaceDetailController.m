#import "AGInterfaceDetailController.h"
#import "AGAdapterHelper.h"
#import "AGAppDataStore.h"
#import "AGAppTheme.h"
#import "AGAuxControllers.h"
#import "AGIPv4Classifier.h"
#import "AGRpcClient.h"
#import "AGVisualWidgets.h"

@interface AGInterfaceDetailController ()
@property (nonatomic, strong) NSDictionary *iface;
@property (nonatomic, strong, nullable) NSDictionary *wifiRadio;
@property (nonatomic, strong, nullable) NSDictionary *cellularRadio;
@property (nonatomic, strong, nullable) NSDictionary *bridgeInfo;
@property (nonatomic, strong, nullable) NSDictionary *dhcpInfo;
@property (nonatomic, strong) NSArray<NSDictionary *> *ndpNeighbors;
@property (nonatomic, copy, nullable) NSString *probeSummary;

@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIRefreshControl *refreshControl;
@property (nonatomic, strong) UIStackView *stack;
@end

@implementation AGInterfaceDetailController

- (instancetype)initWithInterfaceInfo:(NSDictionary *)iface {
    self = [super init];
    if (self) {
        _iface = iface ?: @{};
        _ndpNeighbors = @[];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = [NSString stringWithFormat:@"%@ · %@", AGAdapterDisplayName(self.iface), self.iface[@"name"] ?: @""];
    self.view.backgroundColor = [AGTheme canvasColor];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:AGProSymbol(@"arrow.clockwise", 16, UIImageSymbolWeightMedium, [AGTheme accentBlue])
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(loadDetails)];

    self.scrollView = [[UIScrollView alloc] init];
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.scrollView.alwaysBounceVertical = YES;
    [self.view addSubview:self.scrollView];

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(loadDetails) forControlEvents:UIControlEventValueChanged];
    self.scrollView.refreshControl = self.refreshControl;

    self.stack = [[UIStackView alloc] init];
    self.stack.translatesAutoresizingMaskIntoConstraints = NO;
    self.stack.axis = UILayoutConstraintAxisVertical;
    self.stack.spacing = 16;
    [self.scrollView addSubview:self.stack];

    [NSLayoutConstraint activateConstraints:@[
        [self.scrollView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.scrollView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.scrollView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.scrollView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [self.stack.topAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.topAnchor constant:12],
        [self.stack.leadingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.leadingAnchor constant:16],
        [self.stack.trailingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.trailingAnchor constant:-16],
        [self.stack.bottomAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.bottomAnchor constant:-28],
    ]];

    [self render];
    [self loadDetails];
}

- (void)loadDetails {
    NSString *name = self.iface[@"name"] ?: @"";
    NSString *kind = self.iface[@"kind"] ?: @"other";

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray *ifs = AGRpcCall(@"network.interfaces", @{}, nil)[@"result"][@"interfaces"];
        NSDictionary *fresh = nil;
        for (NSDictionary *i in ifs) {
            if ([i[@"name"] isEqualToString:name]) { fresh = i; break; }
        }
        NSDictionary *dInfo = ([name isEqualToString:@"en0"] || [kind isEqualToString:@"usb"])
            ? AGRpcCall(@"dhcp.client.info", @{ @"interface": name }, nil)[@"result"] : nil;
        NSDictionary *wInfo = [name isEqualToString:@"en0"]
            ? AGRpcCall(@"wifi.radio", @{}, nil)[@"result"] : nil;
        NSDictionary *cInfo = [name hasPrefix:@"pdp_ip"]
            ? AGRpcCall(@"cellular.radio", @{}, nil)[@"result"] : nil;
        NSDictionary *bInfo = [name isEqualToString:@"bridge100"]
            ? AGRpcCall(@"bridge.info", @{}, nil)[@"result"] : nil;
        NSArray *ndp = AGRpcCall(@"network.ndp", @{ @"interface": name }, nil)[@"result"][@"neighbors"];

        dispatch_async(dispatch_get_main_queue(), ^{
            if (fresh) self.iface = fresh;
            self.dhcpInfo = [dInfo isKindOfClass:[NSDictionary class]] ? dInfo : nil;
            self.wifiRadio = [wInfo isKindOfClass:[NSDictionary class]] ? wInfo : nil;
            self.cellularRadio = [cInfo isKindOfClass:[NSDictionary class]] ? cInfo : nil;
            self.bridgeInfo = [bInfo isKindOfClass:[NSDictionary class]] ? bInfo : nil;
            self.ndpNeighbors = [ndp isKindOfClass:[NSArray class]] ? ndp : @[];
            [self.refreshControl endRefreshing];
            [self render];
        });
    });
}

#pragma mark - Render

- (UIButton *)makeActionPill:(NSString *)title symbol:(NSString *)symbol color:(UIColor *)color action:(SEL)action {
    UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
    cfg.contentInsets = NSDirectionalEdgeInsetsMake(9, 13, 9, 13);
    cfg.imagePadding = 6;
    cfg.image = AGProSymbol(symbol, 13, UIImageSymbolWeightSemibold, color);
    cfg.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{
        NSFontAttributeName: [AGTheme fontRounded:13.0 weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName: color,
    }];
    cfg.background.backgroundColor = [color colorWithAlphaComponent:0.13];
    cfg.background.cornerRadius = 13.0;
    UIButton *b = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)render {
    for (UIView *v in self.stack.arrangedSubviews) {
        [self.stack removeArrangedSubview:v];
        [v removeFromSuperview];
    }

    NSString *name = self.iface[@"name"] ?: @"";
    NSString *kind = self.iface[@"kind"] ?: @"other";
    NSString *v4 = self.iface[@"ipv4"] ?: @"";
    NSString *v6 = self.iface[@"ipv6"] ?: @"";
    NSString *mac = self.iface[@"mac"] ?: @"";
    BOOL up = [self.iface[@"up"] boolValue] && [self.iface[@"running"] boolValue];
    uint64_t rx = [self.iface[@"rx_bytes"] unsignedLongLongValue];
    uint64_t tx = [self.iface[@"tx_bytes"] unsignedLongLongValue];

    // 1. Quick Actions Rail
    UIScrollView *actScroll = [[UIScrollView alloc] init];
    actScroll.translatesAutoresizingMaskIntoConstraints = NO;
    actScroll.showsHorizontalScrollIndicator = NO;
    [actScroll.heightAnchor constraintEqualToConstant:40].active = YES;
    UIStackView *actRow = [[UIStackView alloc] init];
    actRow.translatesAutoresizingMaskIntoConstraints = NO;
    actRow.axis = UILayoutConstraintAxisHorizontal;
    actRow.spacing = 8;
    [actScroll addSubview:actRow];
    [NSLayoutConstraint activateConstraints:@[
        [actRow.topAnchor constraintEqualToAnchor:actScroll.contentLayoutGuide.topAnchor],
        [actRow.bottomAnchor constraintEqualToAnchor:actScroll.contentLayoutGuide.bottomAnchor],
        [actRow.leadingAnchor constraintEqualToAnchor:actScroll.contentLayoutGuide.leadingAnchor],
        [actRow.trailingAnchor constraintEqualToAnchor:actScroll.contentLayoutGuide.trailingAnchor],
        [actRow.heightAnchor constraintEqualToAnchor:actScroll.frameLayoutGuide.heightAnchor],
    ]];
    if (AGCanBeUplinkAdapter(self.iface)) {
        [actRow addArrangedSubview:[self makeActionPill:AGL(@"设为出口", @"Pin Uplink") symbol:@"arrow.up.circle.fill" color:[AGTheme accentEmerald] action:@selector(pinUplink)]];
    }
    [actRow addArrangedSubview:[self makeActionPill:AGL(@"探测 RTT", @"Probe RTT") symbol:@"speedometer" color:[AGTheme accentBlue] action:@selector(probeIface)]];
    [actRow addArrangedSubview:[self makeActionPill:AGL(@"抓包 60s", @"Capture 60s") symbol:@"record.circle" color:[AGTheme accentViolet] action:@selector(capture60s)]];
    [actRow addArrangedSubview:[self makeActionPill:(up ? AGL(@"关闭接口", @"Link Down") : AGL(@"启用接口", @"Link Up"))
                                             symbol:(up ? @"power" : @"play.fill")
                                              color:(up ? [AGTheme accentRose] : [AGTheme accentEmerald])
                                             action:@selector(toggleLink)]];
    if ([kind isEqualToString:@"usb"]) {
        [actRow addArrangedSubview:[self makeActionPill:AGL(@"USB L2 桥接", @"USB L2") symbol:@"cable.connector" color:[AGTheme accentCyan] action:@selector(attachUsb)]];
    }
    [self.stack addArrangedSubview:actScroll];

    // 2. Overview Card
    AGCardView *ovCard = [[AGCardView alloc] init];
    UIStackView *ovList = [[UIStackView alloc] init];
    ovList.translatesAutoresizingMaskIntoConstraints = NO;
    ovList.axis = UILayoutConstraintAxisVertical;
    [ovCard addSubview:ovList];
    [NSLayoutConstraint activateConstraints:@[
        [ovList.topAnchor constraintEqualToAnchor:ovCard.topAnchor constant:4],
        [ovList.leadingAnchor constraintEqualToAnchor:ovCard.leadingAnchor],
        [ovList.trailingAnchor constraintEqualToAnchor:ovCard.trailingAnchor],
        [ovList.bottomAnchor constraintEqualToAnchor:ovCard.bottomAnchor constant:-4],
    ]];
    NSMutableArray<NSArray<NSString *> *> *ovRows = [NSMutableArray array];
    [ovRows addObject:@[AGL(@"状态", @"State"), up ? @"UP · RUNNING" : @"DOWN"]];
    [ovRows addObject:@[@"IPv4", v4.length ? v4 : @"--"]];
    NSString *ipTag = AGIPv4HighSignalTag(v4, AGAppIsZh());
    if (ipTag.length) [ovRows addObject:@[AGL(@"地址属性", @"IPv4 Class"), ipTag]];
    if (v6.length) [ovRows addObject:@[@"IPv6", v6]];
    if (mac.length) [ovRows addObject:@[@"MAC", mac]];
    [ovRows addObject:@[AGL(@"累计流量", @"Traffic"), [NSString stringWithFormat:@"↓ %@  ↑ %@", AGFormatBytes(rx), AGFormatBytes(tx)]]];
    if (self.probeSummary.length) [ovRows addObject:@[AGL(@"RTT 探测", @"Probe RTT"), self.probeSummary]];
    for (NSUInteger i = 0; i < ovRows.count; i++) {
        AGProRow *r = [AGProRow rowWithTitle:ovRows[i][0] subtitle:nil symbol:nil symbolColor:nil value:ovRows[i][1] showChevron:NO showDivider:(i + 1 < ovRows.count)];
        [ovList addArrangedSubview:r];
    }
    [self.stack addArrangedSubview:ovCard];

    // 3. Wi-Fi RF Telemetry Card (en0)
    if ([name isEqualToString:@"en0"] && self.wifiRadio) {
        [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"WI-FI 射频遥测", @"WI-FI RF TELEMETRY")
                                                         actionTitle:AGL(@"频谱雷达 ›", @"Radar ›")
                                                              target:self
                                                              action:@selector(openWiFiRadar)]];
        [self.stack addArrangedSubview:[self buildWiFiRFCard]];
    }

    // 4. Cellular 5G/LTE RF Card (pdp_ip*)
    if ([name hasPrefix:@"pdp_ip"] && self.cellularRadio) {
        [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"5G / LTE 蜂窝射频", @"5G / LTE CELLULAR RF") actionTitle:nil target:nil action:nil]];
        [self.stack addArrangedSubview:[self buildCellularRFCard]];
    }

    // 5. Bridge L2 Card
    if ([name isEqualToString:@"bridge100"] && self.bridgeInfo) {
        [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"二层网桥与 MAC 转发表", @"L2 BRIDGE & MAC TABLE") actionTitle:nil target:nil action:nil]];
        [self.stack addArrangedSubview:[self buildBridgeCard]];
    }

    // 6. DHCP Client Card (en0 / usb)
    if ([name isEqualToString:@"en0"] || [kind isEqualToString:@"usb"]) {
        [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"DHCP 客户端", @"DHCP CLIENT") actionTitle:nil target:nil action:nil]];
        AGCardView *dCard = [[AGCardView alloc] init];
        UIStackView *dList = [[UIStackView alloc] init];
        dList.translatesAutoresizingMaskIntoConstraints = NO;
        dList.axis = UILayoutConstraintAxisVertical;
        [dCard addSubview:dList];
        [NSLayoutConstraint activateConstraints:@[
            [dList.topAnchor constraintEqualToAnchor:dCard.topAnchor constant:4],
            [dList.leadingAnchor constraintEqualToAnchor:dCard.leadingAnchor],
            [dList.trailingAnchor constraintEqualToAnchor:dCard.trailingAnchor],
            [dList.bottomAnchor constraintEqualToAnchor:dCard.bottomAnchor constant:-4],
        ]];
        NSString *router = self.dhcpInfo[@"router"] ?: @"--";
        [dList addArrangedSubview:[AGProRow rowWithTitle:AGL(@"网关 / 模式", @"Router / Mode") subtitle:nil symbol:@"network" symbolColor:[AGTheme accentBlue] value:[NSString stringWithFormat:@"%@ · %@", router, self.dhcpInfo[@"config_method"] ?: @"DHCP"] showChevron:NO showDivider:YES]];
        AGProRow *r1 = [AGProRow rowWithTitle:AGL(@"续租 DHCP (Renew)", @"Renew DHCP Lease") subtitle:nil symbol:@"arrow.clockwise" symbolColor:[AGTheme accentBlue] value:nil showChevron:YES showDivider:YES];
        [r1 addTarget:self action:@selector(dhcpRenew) forControlEvents:UIControlEventTouchUpInside];
        AGProRow *r2 = [AGProRow rowWithTitle:AGL(@"配置静态 IPv4", @"Configure Static IPv4") subtitle:nil symbol:@"slider.horizontal.3" symbolColor:[AGTheme accentViolet] value:nil showChevron:YES showDivider:YES];
        [r2 addTarget:self action:@selector(promptStaticIPv4) forControlEvents:UIControlEventTouchUpInside];
        AGProRow *r3 = [AGProRow rowWithTitle:AGL(@"恢复自动 DHCP", @"Restore Auto DHCP") subtitle:nil symbol:@"arrow.uturn.backward" symbolColor:[AGTheme accentEmerald] value:nil showChevron:YES showDivider:NO];
        [r3 addTarget:self action:@selector(dhcpAuto) forControlEvents:UIControlEventTouchUpInside];
        [dList addArrangedSubview:r1];
        [dList addArrangedSubview:r2];
        [dList addArrangedSubview:r3];
        [self.stack addArrangedSubview:dCard];
    }

    // 7. Layer 2/3 Hardware Config Card
    [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"底层参数", @"HARDWARE CONFIG") actionTitle:nil target:nil action:nil]];
    AGCardView *cfgCard = [[AGCardView alloc] init];
    UIStackView *cfgList = [[UIStackView alloc] init];
    cfgList.translatesAutoresizingMaskIntoConstraints = NO;
    cfgList.axis = UILayoutConstraintAxisVertical;
    [cfgCard addSubview:cfgList];
    [NSLayoutConstraint activateConstraints:@[
        [cfgList.topAnchor constraintEqualToAnchor:cfgCard.topAnchor constant:4],
        [cfgList.leadingAnchor constraintEqualToAnchor:cfgCard.leadingAnchor],
        [cfgList.trailingAnchor constraintEqualToAnchor:cfgCard.trailingAnchor],
        [cfgList.bottomAnchor constraintEqualToAnchor:cfgCard.bottomAnchor constant:-4],
    ]];
    AGProRow *c1 = [AGProRow rowWithTitle:@"MTU" subtitle:nil symbol:@"arrow.left.and.right" symbolColor:[AGTheme accentBlue] value:[NSString stringWithFormat:@"%@", self.iface[@"mtu"] ?: @1500] showChevron:YES showDivider:YES];
    [c1 addTarget:self action:@selector(promptMTU) forControlEvents:UIControlEventTouchUpInside];
    AGProRow *c2 = [AGProRow rowWithTitle:AGL(@"修改 / 随机化 MAC 地址", @"Override / Randomize MAC") subtitle:nil symbol:@"person.badge.key.fill" symbolColor:[AGTheme accentViolet] value:nil showChevron:YES showDivider:YES];
    [c2 addTarget:self action:@selector(promptMAC) forControlEvents:UIControlEventTouchUpInside];
    AGProRow *c3 = [AGProRow rowWithTitle:AGL(@"恢复原始 MAC 地址", @"Restore Original MAC") subtitle:nil symbol:@"arrow.counterclockwise" symbolColor:[AGTheme accentAmber] value:nil showChevron:YES showDivider:NO];
    [c3 addTarget:self action:@selector(restoreMAC) forControlEvents:UIControlEventTouchUpInside];
    [cfgList addArrangedSubview:c1];
    [cfgList addArrangedSubview:c2];
    [cfgList addArrangedSubview:c3];
    [self.stack addArrangedSubview:cfgCard];
}

- (AGCardView *)buildWiFiRFCard {
    NSDictionary *w = self.wifiRadio ?: @{};
    AGCardView *card = [[AGCardView alloc] init];
    UIStackView *v = [[UIStackView alloc] init];
    v.translatesAutoresizingMaskIntoConstraints = NO;
    v.axis = UILayoutConstraintAxisVertical;
    v.spacing = 12;
    [card addSubview:v];
    [NSLayoutConstraint activateConstraints:@[
        [v.topAnchor constraintEqualToAnchor:card.topAnchor constant:14],
        [v.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
        [v.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
        [v.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-14],
    ]];

    NSInteger rssi = [w[@"rssi"] integerValue];
    NSInteger snr  = [w[@"snr"] integerValue];
    NSInteger cca  = [w[@"cca"] integerValue];

    AGMetricTile *t1 = [[AGMetricTile alloc] init];
    [t1 configureEyebrow:@"RSSI" value:[NSString stringWithFormat:@"%ld dBm", (long)rssi] subtitle:w[@"ssid"] accent:(rssi >= -62 ? [AGTheme accentEmerald] : (rssi >= -75 ? [AGTheme accentAmber] : [AGTheme accentRose]))];
    AGMetricTile *t2 = [[AGMetricTile alloc] init];
    [t2 configureEyebrow:@"SNR" value:[NSString stringWithFormat:@"%ld dB", (long)snr] subtitle:[NSString stringWithFormat:@"Noise %@", w[@"noise"] ?: @"--"] accent:[AGTheme accentBlue]];
    AGMetricTile *t3 = [[AGMetricTile alloc] init];
    [t3 configureEyebrow:@"TX RATE" value:[NSString stringWithFormat:@"%@ Mbps", w[@"tx_rate_mbps"] ?: @"--"] subtitle:[NSString stringWithFormat:@"MCS %@ · %@×%@", w[@"mcs"] ?: @"-", w[@"nss"] ?: @"-", w[@"nss"] ?: @"-"] accent:[AGTheme accentCyan]];

    UIStackView *kpis = [[UIStackView alloc] initWithArrangedSubviews:@[t1, t2, t3]];
    kpis.axis = UILayoutConstraintAxisHorizontal; kpis.distribution = UIStackViewDistributionFillEqually; kpis.spacing = 8;
    [v addArrangedSubview:kpis];

    AGSignalBarView *sigBar = [[AGSignalBarView alloc] init];
    CGFloat sigPct = MAX(0.05, MIN(1.0, (rssi + 95.0) / 55.0));
    [sigBar configureLabel:AGL(@"信号强度", @"Signal Quality")
                 valueText:[NSString stringWithFormat:@"CH %@ · %@ · %@ MHz", w[@"channel"] ?: @"--", w[@"band"] ?: @"", w[@"width_mhz"] ?: @"--"]
                  progress:sigPct
                     color:(rssi >= -62 ? [AGTheme accentEmerald] : (rssi >= -75 ? [AGTheme accentAmber] : [AGTheme accentRose]))];
    [v addArrangedSubview:sigBar];

    AGSignalBarView *ccaBar = [[AGSignalBarView alloc] init];
    [ccaBar configureLabel:AGL(@"信道占用率 (CCA)", @"Channel Utilization (CCA)")
                 valueText:[NSString stringWithFormat:@"%ld%% · %@", (long)cca, w[@"phy_mode"] ?: @""]
                  progress:MAX(0.03, MIN(1.0, cca / 100.0))
                     color:(cca >= 60 ? [AGTheme accentRose] : (cca >= 35 ? [AGTheme accentAmber] : [AGTheme accentEmerald]))];
    [v addArrangedSubview:ccaBar];

    return card;
}

- (AGCardView *)buildCellularRFCard {
    NSArray *sims = [self.cellularRadio[@"sims"] isKindOfClass:[NSArray class]] ? self.cellularRadio[@"sims"] : @[];
    AGCardView *card = [[AGCardView alloc] init];
    UIStackView *v = [[UIStackView alloc] init];
    v.translatesAutoresizingMaskIntoConstraints = NO;
    v.axis = UILayoutConstraintAxisVertical;
    v.spacing = 12;
    [card addSubview:v];
    [NSLayoutConstraint activateConstraints:@[
        [v.topAnchor constraintEqualToAnchor:card.topAnchor constant:14],
        [v.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
        [v.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
        [v.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-14],
    ]];
    for (NSDictionary *s in sims) {
        NSInteger rsrp = [s[@"rsrp"] integerValue];
        NSString *carrier = [s[@"carrier"] length] ? s[@"carrier"] : (s[@"label"] ?: @"SIM");
        NSString *rat = s[@"rat"] ?: @"--";
        NSDictionary *sc = [s[@"serving_cell"] isKindOfClass:[NSDictionary class]] ? s[@"serving_cell"] : @{};
        AGSignalBarView *bar = [[AGSignalBarView alloc] init];
        CGFloat pct = MAX(0.05, MIN(1.0, (rsrp + 125.0) / 55.0));
        [bar configureLabel:[NSString stringWithFormat:@"%@ · %@", carrier, rat]
                  valueText:[NSString stringWithFormat:@"RSRP %ld dBm · SNR %@", (long)rsrp, s[@"snr"] ?: @"--"]
                   progress:pct
                      color:(rsrp >= -90 ? [AGTheme accentEmerald] : (rsrp >= -108 ? [AGTheme accentAmber] : [AGTheme accentRose]))];
        [v addArrangedSubview:bar];
        if (sc[@"band"]) {
            UILabel *meta = [[UILabel alloc] init];
            meta.font = [AGTheme fontMono:11.5 weight:UIFontWeightRegular];
            meta.textColor = [AGTheme textSecondary];
            meta.text = [NSString stringWithFormat:@"Band %@ · %@ MHz · PCI %@ · EARFCN %@ · CID %@",
                         sc[@"band"], sc[@"bandwidth_mhz"] ?: @"--", sc[@"pci"] ?: @"--", sc[@"earfcn"] ?: @"--", sc[@"cell_id"] ?: @"--"];
            meta.numberOfLines = 0;
            [v addArrangedSubview:meta];
        }
    }
    return card;
}

- (AGCardView *)buildBridgeCard {
    AGCardView *card = [[AGCardView alloc] init];
    UIStackView *v = [[UIStackView alloc] init];
    v.translatesAutoresizingMaskIntoConstraints = NO;
    v.axis = UILayoutConstraintAxisVertical;
    [card addSubview:v];
    [NSLayoutConstraint activateConstraints:@[
        [v.topAnchor constraintEqualToAnchor:card.topAnchor constant:4],
        [v.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
        [v.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
        [v.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-4],
    ]];
    NSArray *members = self.bridgeInfo[@"members"] ?: @[];
    NSArray *macs = self.bridgeInfo[@"mac_table"] ?: @[];
    [v addArrangedSubview:[AGProRow rowWithTitle:AGL(@"网桥成员端口", @"Member Ports") subtitle:nil symbol:@"rectangle.connected.to.line.below" symbolColor:[AGTheme accentBlue] value:(members.count ? [members componentsJoinedByString:@", "] : @"--") showChevron:NO showDivider:(macs.count > 0)]];
    for (NSUInteger i = 0; i < macs.count; i++) {
        NSDictionary *m = macs[i];
        [v addArrangedSubview:[AGProRow rowWithTitle:(m[@"mac"] ?: @"--") subtitle:(m[@"ip"] ?: @"") symbol:nil symbolColor:nil value:(m[@"port"] ?: @"") showChevron:NO showDivider:(i + 1 < macs.count)]];
    }
    return card;
}

#pragma mark - Actions

- (void)pinUplink {
    [AGTheme hapticMedium];
    AGRpcAsync(@"config.set", @{ @"uplink": @{ @"mode": @"interface", @"interface": self.iface[@"name"] ?: @"" } }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        [AGTheme showToast:(err ?: AGL(@"已设为固定出口", @"Pinned as uplink")) inView:self.view isError:(err != nil)];
        [[AGAppDataStore shared] refreshAllWithCompletion:nil];
    });
}

- (void)probeIface {
    [AGTheme hapticLight];
    [AGTheme showToast:AGL(@"探测中…", @"Probing…") inView:self.view isError:NO];
    AGRpcAsync(@"network.probe", @{ @"interface": self.iface[@"name"] ?: @"", @"host": @"223.5.5.5", @"port": @443 }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        if (err) { [AGTheme showToast:err inView:self.view isError:YES]; return; }
        self.probeSummary = [r[@"reachable"] boolValue] ? [NSString stringWithFormat:@"%@ ms", r[@"rtt_ms"] ?: @"--"] : AGL(@"不可达", @"Unreachable");
        [self render];
    });
}

- (void)capture60s {
    [AGTheme hapticMedium];
    AGRpcAsync(@"capture.start", @{ @"interface": self.iface[@"name"] ?: @"", @"timeout_sec": @60 }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        [AGTheme showToast:(err ?: AGL(@"已启动 60 秒 PCAP 抓包", @"60s PCAP started")) inView:self.view isError:(err != nil)];
    });
}

- (void)toggleLink {
    [AGTheme hapticMedium];
    BOOL targetUp = ![self.iface[@"up"] boolValue];
    AGRpcAsync(@"network.link_set", @{ @"interface": self.iface[@"name"] ?: @"", @"up": @(targetUp) }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        if (err) [AGTheme showToast:err inView:self.view isError:YES];
        else [self loadDetails];
    });
}

- (void)attachUsb {
    AGRpcAsync(@"bridge.attach_usb", @{ @"interface": self.iface[@"name"] ?: @"", @"attached": @YES }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        [AGTheme showToast:(err ?: AGL(@"已更新 USB 二层桥接", @"USB L2 bridge updated")) inView:self.view isError:(err != nil)];
    });
}

- (void)openWiFiRadar { [self.navigationController pushViewController:[[AGWiFiRadarController alloc] init] animated:YES]; }

- (void)dhcpRenew {
    AGRpcAsync(@"dhcp.client.renew", @{ @"interface": self.iface[@"name"] ?: @"" }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        [AGTheme showToast:(err ?: AGL(@"已发送 DHCP 续租", @"DHCP renew sent")) inView:self.view isError:(err != nil)];
        [self loadDetails];
    });
}

- (void)dhcpAuto {
    AGRpcAsync(@"dhcp.client.set_auto", @{ @"interface": self.iface[@"name"] ?: @"" }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        [AGTheme showToast:(err ?: AGL(@"已恢复自动 DHCP", @"Auto DHCP restored")) inView:self.view isError:(err != nil)];
        [self loadDetails];
    });
}

- (void)promptStaticIPv4 {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"静态 IPv4", @"Static IPv4") message:self.iface[@"name"] preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"192.168.1.50"; }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.text = @"255.255.255.0"; }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"192.168.1.1"; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"应用", @"Apply") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        if (ac.textFields[0].text.length == 0) return;
        AGRpcAsync(@"dhcp.client.set_static", @{ @"interface": self.iface[@"name"] ?: @"", @"ip": ac.textFields[0].text, @"netmask": ac.textFields[1].text ?: @"255.255.255.0", @"router": ac.textFields[2].text ?: @"" }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            [AGTheme showToast:(err ?: AGL(@"静态 IP 已应用", @"Static IP applied")) inView:self.view isError:(err != nil)];
            [self loadDetails];
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptMTU {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"MTU" message:self.iface[@"name"] preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"1280 - 1500"; tf.keyboardType = UIKeyboardTypeNumberPad; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"应用", @"Apply") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSInteger mtu = [ac.textFields.firstObject.text integerValue];
        if (mtu < 576) return;
        AGRpcAsync(@"network.set_mtu", @{ @"interface": self.iface[@"name"] ?: @"", @"mtu": @(mtu) }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            [AGTheme showToast:(err ?: AGL(@"MTU 已更新", @"MTU updated")) inView:self.view isError:(err != nil)];
            [self loadDetails];
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptMAC {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"修改 MAC 地址", @"Override MAC") message:self.iface[@"name"] preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.text = @"random"; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"应用", @"Apply") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        AGRpcAsync(@"interface.set_mac", @{ @"interface": self.iface[@"name"] ?: @"", @"mac": ac.textFields.firstObject.text ?: @"random", @"persist": @NO }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            [AGTheme showToast:(err ?: AGL(@"MAC 已更新", @"MAC updated")) inView:self.view isError:(err != nil)];
            [self loadDetails];
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)restoreMAC {
    AGRpcAsync(@"interface.restore_mac", @{ @"interface": self.iface[@"name"] ?: @"" }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        [AGTheme showToast:(err ?: AGL(@"MAC 已恢复", @"MAC restored")) inView:self.view isError:(err != nil)];
        [self loadDetails];
    });
}

@end
