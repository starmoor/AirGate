#import "AGUplinkPickerController.h"
#import "AGAdapterHelper.h"
#import "AGAppDataStore.h"
#import "AGAppTheme.h"
#import "AGIPv4Classifier.h"
#import "AGRpcClient.h"

@interface AGUplinkPickerController ()
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIStackView *stack;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *probeByIface;
@property (nonatomic, strong) NSArray<NSDictionary *> *candidateIfaces;
@property (nonatomic, assign) BOOL probingAll;
@end

@implementation AGUplinkPickerController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = AGL(@"出口路由选择", @"Uplink Routing");
    self.view.backgroundColor = [AGTheme canvasColor];
    self.probeByIface = [NSMutableDictionary dictionary];

    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose
                                                                                          target:self
                                                                                          action:@selector(closeTapped)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:AGL(@"全通道测速", @"Probe RTT")
                                                                              style:UIBarButtonItemStyleDone
                                                                             target:self
                                                                             action:@selector(runProbeAll)];

    self.scrollView = [[UIScrollView alloc] init];
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.scrollView.alwaysBounceVertical = YES;
    [self.view addSubview:self.scrollView];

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
        [self.stack.topAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.topAnchor constant:14],
        [self.stack.leadingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.leadingAnchor constant:16],
        [self.stack.trailingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.trailingAnchor constant:-16],
        [self.stack.bottomAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.bottomAnchor constant:-28],
    ]];

    [self render];
}

- (AGCardView *)wrapRows:(NSArray<UIView *> *)rows {
    AGCardView *c = [[AGCardView alloc] init];
    UIStackView *v = [[UIStackView alloc] initWithArrangedSubviews:rows];
    v.translatesAutoresizingMaskIntoConstraints = NO;
    v.axis = UILayoutConstraintAxisVertical;
    [c addSubview:v];
    [NSLayoutConstraint activateConstraints:@[
        [v.topAnchor constraintEqualToAnchor:c.topAnchor constant:4],
        [v.leadingAnchor constraintEqualToAnchor:c.leadingAnchor],
        [v.trailingAnchor constraintEqualToAnchor:c.trailingAnchor],
        [v.bottomAnchor constraintEqualToAnchor:c.bottomAnchor constant:-4],
    ]];
    return c;
}

- (void)render {
    for (UIView *v in self.stack.arrangedSubviews) {
        [self.stack removeArrangedSubview:v];
        [v removeFromSuperview];
    }

    AGAppDataStore *store = [AGAppDataStore shared];
    NSDictionary *st = store.gatewayStatus ?: @{};
    NSDictionary *cfg = store.config ?: @{};
    NSDictionary *upCfg = cfg[@"uplink"] ?: @{};

    NSString *mode = upCfg[@"mode"] ?: (st[@"uplink_mode"] ?: @"auto");
    NSString *pinnedIf = upCfg[@"interface"] ?: @"";
    NSString *effectiveIf = st[@"effective_uplink"] ?: (st[@"resolved_uplink"] ?: @"");

    // Gather live candidate uplink interfaces
    NSMutableArray<NSDictionary *> *cands = [NSMutableArray array];
    for (NSDictionary *iface in store.interfaces) {
        if (!AGCanBeUplinkAdapter(iface)) continue;
        NSString *v4 = iface[@"ipv4"] ?: @"";
        BOOL up = [iface[@"up"] boolValue] && [iface[@"running"] boolValue];
        NSString *name = iface[@"name"] ?: @"";
        // Include primary physical/cellular/active VPN uplinks (skip empty idle system utuns)
        if ([name isEqualToString:@"en0"] || [name isEqualToString:@"pdp_ip0"] || (up && v4.length > 0)) {
            [cands addObject:iface];
        }
    }
    self.candidateIfaces = cands;

    // 1. Active Uplink Summary Banner
    AGCardView *hero = [[AGCardView alloc] init];
    hero.customBorderColor = [[AGTheme accentBlue] colorWithAlphaComponent:0.35];
    UIView *heroIcon = [AGTheme makeIconBadge:@"arrow.up.right.circle.fill" color:[AGTheme accentBlue] size:40];
    UILabel *hTitle = [[UILabel alloc] init];
    hTitle.translatesAutoresizingMaskIntoConstraints = NO;
    hTitle.text = effectiveIf.length ? AGAdapterShortLabel(effectiveIf, store.interfaces) : AGL(@"系统默认蜂窝", @"Native Cellular");
    hTitle.font = [AGTheme fontRounded:16.0 weight:UIFontWeightBold];
    hTitle.textColor = [AGTheme textPrimary];
    UILabel *hSub = [[UILabel alloc] init];
    hSub.translatesAutoresizingMaskIntoConstraints = NO;
    hSub.text = [NSString stringWithFormat:@"%@ · %@", AGUplinkModeTitle(mode), effectiveIf.length ? effectiveIf : @"native"];
    hSub.font = [AGTheme fontMono:12.0 weight:UIFontWeightMedium];
    hSub.textColor = [AGTheme textSecondary];
    AGPillLabel *hPill = [AGPillLabel pillWithText:AGL(@"当前生效", @"ACTIVE") color:[AGTheme accentEmerald]];

    [hero addSubview:heroIcon]; [hero addSubview:hTitle]; [hero addSubview:hSub]; [hero addSubview:hPill];
    [NSLayoutConstraint activateConstraints:@[
        [heroIcon.leadingAnchor constraintEqualToAnchor:hero.leadingAnchor constant:14],
        [heroIcon.centerYAnchor constraintEqualToAnchor:hero.centerYAnchor],
        [hTitle.topAnchor constraintEqualToAnchor:hero.topAnchor constant:14],
        [hTitle.leadingAnchor constraintEqualToAnchor:heroIcon.trailingAnchor constant:12],
        [hTitle.trailingAnchor constraintLessThanOrEqualToAnchor:hPill.leadingAnchor constant:-8],
        [hSub.topAnchor constraintEqualToAnchor:hTitle.bottomAnchor constant:2],
        [hSub.leadingAnchor constraintEqualToAnchor:hTitle.leadingAnchor],
        [hSub.bottomAnchor constraintEqualToAnchor:hero.bottomAnchor constant:-14],
        [hPill.trailingAnchor constraintEqualToAnchor:hero.trailingAnchor constant:-14],
        [hPill.centerYAnchor constraintEqualToAnchor:hero.centerYAnchor],
    ]];
    [self.stack addArrangedSubview:hero];

    // 2. Smart Strategy Modes
    [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"智能策略", @"ROUTING STRATEGY") actionTitle:nil target:nil action:nil]];
    NSArray<NSArray *> *strategies = @[
        @[@"auto",   AGL(@"自动优选 (Auto)", @"Auto Priority"),      @"USB › VPN › Wi-Fi › Cellular", @"sparkles", [AGTheme accentBlue]],
        @[@"wifi",   AGL(@"Wi-Fi 桥接模式", @"Wi-Fi Repeater"),      @"en0 (Wi-Fi STA)",              @"wifi", [AGTheme accentBlue]],
        @[@"vpn",    AGL(@"VPN / 代理隧道", @"VPN / Proxy Tunnel"),  @"Auto-detect active utun*",     @"lock.shield.fill", [AGTheme accentViolet]],
        @[@"usb",    AGL(@"USB 有线网卡", @"USB Ethernet"),          @"Auto-detect USB NIC",          @"cable.connector", [AGTheme accentCyan]],
        @[@"native", AGL(@"蜂窝数据原生", @"Native Cellular"),       @"iOS default passthrough",      @"antenna.radiowaves.left.and.right", [AGTheme accentEmerald]],
    ];
    NSMutableArray *stratRows = [NSMutableArray array];
    for (NSUInteger i = 0; i < strategies.count; i++) {
        NSArray *s = strategies[i];
        BOOL sel = [mode isEqualToString:s[0]];
        AGProRow *r = [AGProRow rowWithTitle:s[1]
                                    subtitle:s[2]
                                      symbol:s[3]
                                 symbolColor:s[4]
                                       value:(sel ? @"✓" : nil)
                                 showChevron:NO
                                 showDivider:(i + 1 < strategies.count)];
        if (sel) {
            r.valueLabel.textColor = [AGTheme accentBlue];
            r.valueLabel.font = [AGTheme fontRounded:16.0 weight:UIFontWeightBold];
        }
        r.tag = (NSInteger)i;
        [r addTarget:self action:@selector(strategyRowTapped:) forControlEvents:UIControlEventTouchUpInside];
        [stratRows addObject:r];
    }
    [self.stack addArrangedSubview:[self wrapRows:stratRows]];

    // 3. Direct Pinning to Specific Live Interfaces (with inline RTT)
    NSString *probeAction = self.probingAll ? AGL(@"测速中…", @"Probing…") : AGL(@"刷新 RTT", @"Test RTT");
    [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"直选具体网卡 (精确绑定)", @"PIN SPECIFIC INTERFACE")
                                                     actionTitle:probeAction
                                                          target:self
                                                          action:@selector(runProbeAll)]];
    NSMutableArray *ifRows = [NSMutableArray array];
    for (NSUInteger i = 0; i < cands.count; i++) {
        NSDictionary *iface = cands[i];
        NSString *name = iface[@"name"] ?: @"";
        NSString *kind = iface[@"kind"] ?: @"other";
        NSString *v4 = iface[@"ipv4"] ?: @"";
        BOOL up = [iface[@"up"] boolValue] && [iface[@"running"] boolValue];
        BOOL pinned = [mode isEqualToString:@"interface"] && [pinnedIf isEqualToString:name];

        NSString *sym = @"network";
        UIColor *col = up ? [AGTheme accentBlue] : [AGTheme textTertiary];
        if ([kind isEqualToString:@"wifi"]) sym = @"wifi";
        else if ([kind isEqualToString:@"vpn"]) { sym = @"lock.shield.fill"; col = up ? [AGTheme accentViolet] : [AGTheme textTertiary]; }
        else if ([kind isEqualToString:@"usb"]) { sym = @"cable.connector"; col = up ? [AGTheme accentCyan] : [AGTheme textTertiary]; }
        else if ([kind isEqualToString:@"cellular"]) { sym = @"antenna.radiowaves.left.and.right"; col = up ? [AGTheme accentEmerald] : [AGTheme textTertiary]; }

        NSString *ipTag = AGIPv4DiagnosticTag(v4, AGAppIsZh(), NO);
        NSString *sub = [NSString stringWithFormat:@"%@ · %@%@", name, v4.length ? v4 : @"--", ipTag.length ? [NSString stringWithFormat:@" [%@]", ipTag] : @""];

        NSDictionary *pr = self.probeByIface[name];
        NSString *valText = nil;
        UIColor *valCol = [AGTheme textSecondary];
        if (pr) {
            if ([pr[@"reachable"] boolValue]) {
                double rtt = [pr[@"rtt_ms"] doubleValue];
                valText = [NSString stringWithFormat:@"%.0f ms%@", rtt, pinned ? @" ✓" : @""];
                valCol = (rtt < 80) ? [AGTheme accentEmerald] : ((rtt < 200) ? [AGTheme accentAmber] : [AGTheme accentRose]);
            } else {
                valText = pinned ? AGL(@"不可达 ✓", @"Fail ✓") : AGL(@"不可达", @"Fail");
                valCol = [AGTheme accentRose];
            }
        } else if (pinned) {
            valText = AGL(@"已绑定 ✓", @"Pinned ✓");
            valCol = [AGTheme accentBlue];
        } else {
            valText = up ? @"UP" : @"DOWN";
        }

        AGProRow *r = [AGProRow rowWithTitle:AGAdapterDisplayName(iface)
                                    subtitle:sub
                                      symbol:sym
                                 symbolColor:col
                                       value:valText
                                 showChevron:NO
                                 showDivider:(i + 1 < cands.count)];
        r.valueLabel.textColor = valCol;
        r.tag = 100 + (NSInteger)i;
        [r addTarget:self action:@selector(interfacePinTapped:) forControlEvents:UIControlEventTouchUpInside];
        [ifRows addObject:r];
    }
    if (ifRows.count > 0) {
        [self.stack addArrangedSubview:[self wrapRows:ifRows]];
    }

    // 4. Failover & Offline Bypass
    [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"容错回落与离线策略", @"FAILOVER & OFFLINE") actionTitle:nil target:nil action:nil]];
    AGProRow *f1 = [AGProRow switchRowWithTitle:AGL(@"出口断网自动回落", @"Auto-Failover")
                                       subtitle:[NSString stringWithFormat:AGL(@"回落目标: %@", @"Fallback: %@"), upCfg[@"fallback_interface"] ?: @"pdp_ip0"]
                                         symbol:@"arrow.triangle.swap"
                                    symbolColor:[AGTheme accentAmber]
                                             on:[upCfg[@"failover_enabled"] boolValue]
                                            tag:301
                                         target:self
                                         action:@selector(toggleChanged:)
                                    showDivider:YES];
    AGProRow *f2 = [AGProRow rowWithTitle:AGL(@"指定回落备选网卡", @"Fallback Interface")
                                 subtitle:nil
                                   symbol:@"shield.lefthalf.filled"
                              symbolColor:[AGTheme accentBlue]
                                    value:(upCfg[@"fallback_interface"] ?: @"pdp_ip0")
                              showChevron:YES
                              showDivider:YES];
    [f2 addTarget:self action:@selector(pickFallbackInterface) forControlEvents:UIControlEventTouchUpInside];
    AGProRow *f3 = [AGProRow switchRowWithTitle:AGL(@"无蜂窝 / 飞行模式绕过", @"Offline Cellular Bypass")
                                       subtitle:AGL(@"无 SIM 或飞行模式下允许开启热点", @"Allow hotspot without cellular")
                                         symbol:@"airplane"
                                    symbolColor:[AGTheme accentViolet]
                                             on:[upCfg[@"allow_offline_cellular"] boolValue]
                                            tag:302
                                         target:self
                                         action:@selector(toggleChanged:)
                                    showDivider:NO];
    [self.stack addArrangedSubview:[self wrapRows:@[f1, f2, f3]]];
}

#pragma mark - Actions

- (void)strategyRowTapped:(AGProRow *)sender {
    NSArray<NSString *> *modes = @[@"auto", @"wifi", @"vpn", @"usb", @"native"];
    if (sender.tag < 0 || sender.tag >= (NSInteger)modes.count) return;
    [AGTheme hapticMedium];
    AGRpcAsync(@"config.set", @{ @"uplink": @{ @"mode": modes[(NSUInteger)sender.tag] } }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        if (err) { [AGTheme showToast:err inView:self.view isError:YES]; return; }
        [AGTheme hapticSuccess];
        [[AGAppDataStore shared] refreshAllWithCompletion:^{
            [self render];
            if (self.onDidUpdateUplink) self.onDidUpdateUplink();
        }];
    });
}

- (void)interfacePinTapped:(AGProRow *)sender {
    NSInteger idx = sender.tag - 100;
    if (idx < 0 || idx >= (NSInteger)self.candidateIfaces.count) return;
    NSString *name = self.candidateIfaces[(NSUInteger)idx][@"name"] ?: @"";
    if (name.length == 0) return;
    [AGTheme hapticMedium];
    AGRpcAsync(@"config.set", @{ @"uplink": @{ @"mode": @"interface", @"interface": name } }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        if (err) { [AGTheme showToast:err inView:self.view isError:YES]; return; }
        [AGTheme hapticSuccess];
        [AGTheme showToast:[NSString stringWithFormat:AGL(@"已绑定出口: %@", @"Pinned uplink: %@"), name] inView:self.view isError:NO];
        [[AGAppDataStore shared] refreshAllWithCompletion:^{
            [self render];
            if (self.onDidUpdateUplink) self.onDidUpdateUplink();
        }];
    });
}

- (void)runProbeAll {
    if (self.probingAll) return;
    self.probingAll = YES;
    [AGTheme hapticLight];
    [self render];
    AGRpcAsync(@"network.probe_all", @{ @"host": @"223.5.5.5", @"port": @443 }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        self.probingAll = NO;
        if (err) { [AGTheme showToast:err inView:self.view isError:YES]; [self render]; return; }
        for (NSDictionary *it in (r[@"results"] ?: @[])) {
            NSString *ifn = it[@"interface"];
            if (ifn.length) self.probeByIface[ifn] = it;
        }
        [AGTheme hapticSuccess];
        [self render];
    });
}

- (void)toggleChanged:(UISwitch *)sw {
    [AGTheme hapticLight];
    NSDictionary *patch = (sw.tag == 301)
        ? @{ @"uplink": @{ @"failover_enabled": @(sw.on) } }
        : @{ @"uplink": @{ @"allow_offline_cellular": @(sw.on) } };
    AGRpcAsync(@"config.set", patch, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        if (err) { sw.on = !sw.on; [AGTheme showToast:err inView:self.view isError:YES]; }
        else { [[AGAppDataStore shared] refreshAllWithCompletion:^{ [self render]; if (self.onDidUpdateUplink) self.onDidUpdateUplink(); }]; }
    });
}

- (void)pickFallbackInterface {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"选择回落备选网卡", @"Fallback Interface") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSDictionary *iface in self.candidateIfaces) {
        NSString *name = iface[@"name"] ?: @"";
        [ac addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"%@ (%@)", AGAdapterDisplayName(iface), name]
                                               style:UIAlertActionStyleDefault
                                             handler:^(UIAlertAction *a) {
            AGRpcAsync(@"config.set", @{ @"uplink": @{ @"fallback_interface": name } }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
                [[AGAppDataStore shared] refreshAllWithCompletion:^{ [self render]; if (self.onDidUpdateUplink) self.onDidUpdateUplink(); }];
            });
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)closeTapped { [self dismissViewControllerAnimated:YES completion:nil]; }

@end
