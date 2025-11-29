#import "AGNetworkViewController.h"
#import "AGAdapterHelper.h"
#import "AGAppDataStore.h"
#import "AGAppTheme.h"
#import "AGIPv4Classifier.h"
#import "AGInterfaceDetailController.h"
#import "AGRpcClient.h"

@interface AGNetworkViewController ()
@property (nonatomic, strong) UISegmentedControl *segment;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIRefreshControl *refreshControl;
@property (nonatomic, strong) UIStackView *stack;

@property (nonatomic, strong) NSArray<NSDictionary *> *primaryIfaces;
@property (nonatomic, strong) NSArray<NSDictionary *> *systemIfaces;
@property (nonatomic, strong) NSArray<NSDictionary *> *idleIfaces;
@property (nonatomic, assign) BOOL showMoreIfaces;
@end

@implementation AGNetworkViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = AGL(@"网络", @"Network");
    self.view.backgroundColor = [AGTheme canvasColor];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;

    self.segment = [[UISegmentedControl alloc] initWithItems:@[
        AGL(@"设备", @"Clients"),
        AGL(@"接口", @"Interfaces"),
    ]];
    self.segment.selectedSegmentIndex = 0;
    [self.segment addTarget:self action:@selector(segmentChanged) forControlEvents:UIControlEventValueChanged];
    self.navigationItem.titleView = self.segment;

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:AGProSymbol(@"arrow.clockwise", 16, UIImageSymbolWeightMedium, [AGTheme accentBlue])
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(manualRefresh)];

    self.scrollView = [[UIScrollView alloc] init];
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.scrollView.alwaysBounceVertical = YES;
    self.scrollView.showsVerticalScrollIndicator = NO;
    [self.view addSubview:self.scrollView];

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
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

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(onStoreUpdated)
                                                 name:AGDataStoreDidUpdateNotification
                                               object:nil];
    [self render];
}

- (void)dealloc { [[NSNotificationCenter defaultCenter] removeObserver:self]; }

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [[AGAppDataStore shared] refreshAllWithCompletion:nil];
}

- (void)manualRefresh { [[AGAppDataStore shared] refreshAllWithCompletion:nil]; }

- (void)segmentChanged {
    [AGTheme hapticLight];
    [self render];
}

- (void)onStoreUpdated {
    [self.refreshControl endRefreshing];
    [self render];
}

- (void)render {
    for (UIView *v in self.stack.arrangedSubviews) {
        [self.stack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    if (self.segment.selectedSegmentIndex == 0) {
        [self renderClients];
    } else {
        [self renderInterfaces];
    }
}

#pragma mark - Clients View

- (void)renderClients {
    NSArray<NSDictionary *> *clients = [AGAppDataStore shared].clients;
    NSInteger blocked = 0;
    uint64_t totalBps = 0;
    for (NSDictionary *c in clients) {
        if ([c[@"blocked"] boolValue]) blocked++;
        totalBps += [c[@"rx_bps"] unsignedLongLongValue] + [c[@"tx_bps"] unsignedLongLongValue];
    }

    AGMetricTile *m1 = [[AGMetricTile alloc] init];
    [m1 configureEyebrow:AGL(@"在线设备", @"ONLINE") value:[NSString stringWithFormat:@"%lu", (unsigned long)clients.count] subtitle:nil accent:[AGTheme accentBlue]];
    AGMetricTile *m2 = [[AGMetricTile alloc] init];
    [m2 configureEyebrow:AGL(@"已拦截", @"BLOCKED") value:[NSString stringWithFormat:@"%ld", (long)blocked] subtitle:nil accent:(blocked > 0 ? [AGTheme accentRose] : [AGTheme textSecondary])];
    AGMetricTile *m3 = [[AGMetricTile alloc] init];
    [m3 configureEyebrow:AGL(@"合计速率", @"THROUGHPUT") value:(totalBps > 0 ? AGFormatSpeed(totalBps) : @"--") subtitle:nil accent:[AGTheme accentEmerald]];

    UIStackView *kpiRow = [[UIStackView alloc] initWithArrangedSubviews:@[m1, m2, m3]];
    kpiRow.axis = UILayoutConstraintAxisHorizontal;
    kpiRow.distribution = UIStackViewDistributionFillEqually;
    kpiRow.spacing = 10;
    [self.stack addArrangedSubview:kpiRow];

    [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"接入终端", @"HOTSPOT DEVICES") actionTitle:nil target:nil action:nil]];

    AGCardView *card = [[AGCardView alloc] init];
    UIStackView *list = [[UIStackView alloc] init];
    list.translatesAutoresizingMaskIntoConstraints = NO;
    list.axis = UILayoutConstraintAxisVertical;
    [card addSubview:list];
    [NSLayoutConstraint activateConstraints:@[
        [list.topAnchor constraintEqualToAnchor:card.topAnchor constant:4],
        [list.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
        [list.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
        [list.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-4],
    ]];

    if (clients.count == 0) {
        UILabel *empty = [[UILabel alloc] init];
        empty.translatesAutoresizingMaskIntoConstraints = NO;
        empty.text = AGL(@"暂无已连接的热点设备", @"No hotspot clients connected");
        empty.font = [AGTheme fontBody:14.0 weight:UIFontWeightMedium];
        empty.textColor = [AGTheme textTertiary];
        empty.textAlignment = NSTextAlignmentCenter;
        UIView *wrap = [[UIView alloc] init];
        [wrap addSubview:empty];
        [NSLayoutConstraint activateConstraints:@[
            [empty.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:28],
            [empty.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-28],
            [empty.centerXAnchor constraintEqualToAnchor:wrap.centerXAnchor],
        ]];
        [list addArrangedSubview:wrap];
    } else {
        for (NSUInteger i = 0; i < clients.count; i++) {
            NSDictionary *c = clients[i];
            BOOL blk = [c[@"blocked"] boolValue];
            NSString *name = [c[@"alias"] length] ? c[@"alias"] : ([c[@"hostname"] length] ? c[@"hostname"] : ([c[@"vendor"] length] ? c[@"vendor"] : (c[@"ip"] ?: @"")));
            NSString *ip = c[@"ip"] ?: @"";
            NSString *mac = c[@"mac"] ?: @"";
            uint64_t rx = [c[@"rx_bps"] unsignedLongLongValue];
            uint64_t tx = [c[@"tx_bps"] unsignedLongLongValue];
            NSString *sub = mac.length ? [NSString stringWithFormat:@"%@  %@", ip, mac] : ip;
            NSString *val = blk ? AGL(@"已拦截", @"Blocked") : ((rx + tx > 0) ? AGFormatSpeed(rx + tx) : nil);

            AGProRow *row = [AGProRow rowWithTitle:name
                                          subtitle:sub
                                            symbol:(blk ? @"hand.raised.fill" : @"laptopcomputer.and.iphone")
                                       symbolColor:(blk ? [AGTheme accentRose] : [AGTheme accentBlue])
                                             value:val
                                       showChevron:YES
                                       showDivider:(i + 1 < clients.count)];
            if (blk) row.valueLabel.textColor = [AGTheme accentRose];
            row.tag = (NSInteger)i;
            [row addTarget:self action:@selector(clientRowTapped:) forControlEvents:UIControlEventTouchUpInside];
            [list addArrangedSubview:row];
        }
    }
    [self.stack addArrangedSubview:card];
}

#pragma mark - Interfaces View

- (void)rebuildBuckets {
    AGAppDataStore *store = [AGAppDataStore shared];
    NSString *resolved = store.gatewayStatus[@"effective_uplink"] ?: store.gatewayStatus[@"resolved_uplink"];
    NSMutableArray *b0 = [NSMutableArray array], *b1 = [NSMutableArray array], *b2 = [NSMutableArray array];
    for (NSDictionary *iface in store.interfaces) {
        NSInteger b = AGAdapterGroupBucket(iface, resolved);
        if (b == 0) [b0 addObject:iface];
        else if (b == 1) [b1 addObject:iface];
        else [b2 addObject:iface];
    }
    self.primaryIfaces = b0;
    self.systemIfaces = b1;
    self.idleIfaces = b2;
}

- (AGCardView *)makeInterfaceCardForList:(NSArray<NSDictionary *> *)list tagOffset:(NSInteger)tagOffset {
    AGAppDataStore *store = [AGAppDataStore shared];
    NSString *resolved = store.gatewayStatus[@"effective_uplink"] ?: store.gatewayStatus[@"resolved_uplink"];
    BOOL hsActive = [store.gatewayStatus[@"hotspot_active"] boolValue];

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

    for (NSUInteger i = 0; i < list.count; i++) {
        NSDictionary *iface = list[i];
        NSString *name = iface[@"name"] ?: @"";
        NSString *kind = iface[@"kind"] ?: @"other";
        NSString *v4 = iface[@"ipv4"] ?: @"";
        BOOL up = [iface[@"up"] boolValue] && [iface[@"running"] boolValue];
        BOOL isUplink = resolved.length && [name isEqualToString:resolved];

        NSString *sym = @"network";
        UIColor *tint = up ? [AGTheme accentBlue] : [AGTheme textTertiary];
        if ([kind isEqualToString:@"wifi"]) sym = @"wifi";
        else if ([kind isEqualToString:@"vpn"]) { sym = @"lock.shield.fill"; tint = up ? [AGTheme accentViolet] : [AGTheme textTertiary]; }
        else if ([kind isEqualToString:@"usb"]) { sym = @"cable.connector"; tint = up ? [AGTheme accentCyan] : [AGTheme textTertiary]; }
        else if ([kind isEqualToString:@"cellular"]) { sym = @"antenna.radiowaves.left.and.right"; tint = up ? [AGTheme accentEmerald] : [AGTheme textTertiary]; }
        else if ([kind isEqualToString:@"bridge"] || [kind isEqualToString:@"ap"]) { sym = @"personalhotspot"; tint = hsActive ? [AGTheme accentEmerald] : [AGTheme textTertiary]; }

        NSString *tag = AGIPv4DiagnosticTag(v4, AGAppIsZh(), NO);
        NSString *sub = [NSString stringWithFormat:@"%@ · %@%@", name, v4.length ? v4 : @"--", tag.length ? [NSString stringWithFormat:@" [%@]", tag] : @""];
        NSString *rightVal = isUplink ? AGL(@"当前出口", @"Uplink") : (up ? @"UP" : @"DOWN");

        AGProRow *row = [AGProRow rowWithTitle:AGAdapterDisplayName(iface)
                                      subtitle:sub
                                        symbol:sym
                                   symbolColor:tint
                                         value:rightVal
                                   showChevron:YES
                                   showDivider:(i + 1 < list.count)];
        if (isUplink) row.valueLabel.textColor = [AGTheme accentEmerald];
        row.tag = tagOffset + (NSInteger)i;
        [row addTarget:self action:@selector(interfaceRowTapped:) forControlEvents:UIControlEventTouchUpInside];
        [v addArrangedSubview:row];
    }
    return card;
}

- (void)renderInterfaces {
    [self rebuildBuckets];

    [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"主要接口", @"PRIMARY INTERFACES") actionTitle:nil target:nil action:nil]];
    if (self.primaryIfaces.count > 0) {
        [self.stack addArrangedSubview:[self makeInterfaceCardForList:self.primaryIfaces tagOffset:0]];
    }

    if (!self.showMoreIfaces) {
        AGCardView *more = [[AGCardView alloc] init];
        AGProRow *row = [AGProRow rowWithTitle:AGL(@"展开系统与空闲接口", @"Show System & Idle Channels")
                                      subtitle:nil
                                        symbol:@"ellipsis.circle"
                                   symbolColor:[AGTheme textSecondary]
                                         value:[NSString stringWithFormat:@"%lu", (unsigned long)(self.systemIfaces.count + self.idleIfaces.count)]
                                   showChevron:YES
                                   showDivider:NO];
        [row addTarget:self action:@selector(expandMoreInterfaces) forControlEvents:UIControlEventTouchUpInside];
        [more addSubview:row];
        [NSLayoutConstraint activateConstraints:@[
            [row.topAnchor constraintEqualToAnchor:more.topAnchor constant:2],
            [row.leadingAnchor constraintEqualToAnchor:more.leadingAnchor],
            [row.trailingAnchor constraintEqualToAnchor:more.trailingAnchor],
            [row.bottomAnchor constraintEqualToAnchor:more.bottomAnchor constant:-2],
        ]];
        [self.stack addArrangedSubview:more];
    } else {
        if (self.systemIfaces.count > 0) {
            [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"系统后台通道", @"SYSTEM CHANNELS") actionTitle:nil target:nil action:nil]];
            [self.stack addArrangedSubview:[self makeInterfaceCardForList:self.systemIfaces tagOffset:1000]];
        }
        if (self.idleIfaces.count > 0) {
            [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"空闲 / 未配置", @"IDLE / UNCONFIGURED") actionTitle:nil target:nil action:nil]];
            [self.stack addArrangedSubview:[self makeInterfaceCardForList:self.idleIfaces tagOffset:2000]];
        }
    }
}

#pragma mark - Actions

- (void)expandMoreInterfaces {
    [AGTheme hapticLight];
    self.showMoreIfaces = YES;
    [self render];
}

- (void)interfaceRowTapped:(AGProRow *)sender {
    [AGTheme hapticLight];
    NSDictionary *iface = nil;
    if (sender.tag < 1000 && sender.tag < (NSInteger)self.primaryIfaces.count) {
        iface = self.primaryIfaces[(NSUInteger)sender.tag];
    } else if (sender.tag >= 1000 && sender.tag < 2000 && (sender.tag - 1000) < (NSInteger)self.systemIfaces.count) {
        iface = self.systemIfaces[(NSUInteger)(sender.tag - 1000)];
    } else if (sender.tag >= 2000 && (sender.tag - 2000) < (NSInteger)self.idleIfaces.count) {
        iface = self.idleIfaces[(NSUInteger)(sender.tag - 2000)];
    }
    if (!iface) return;
    [self.navigationController pushViewController:[[AGInterfaceDetailController alloc] initWithInterfaceInfo:iface] animated:YES];
}

- (void)clientRowTapped:(AGProRow *)sender {
    NSArray<NSDictionary *> *clients = [AGAppDataStore shared].clients;
    if (sender.tag < 0 || sender.tag >= (NSInteger)clients.count) return;
    [AGTheme hapticLight];
    NSDictionary *client = clients[(NSUInteger)sender.tag];
    NSString *ip = client[@"ip"] ?: @"";
    NSString *mac = client[@"mac"] ?: @"";
    NSString *alias = client[@"alias"] ?: @"";
    NSString *host = client[@"hostname"] ?: @"";
    NSString *name = alias.length ? alias : (host.length ? host : ip);
    BOOL blocked = [client[@"blocked"] boolValue];

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:name
                                                                   message:[NSString stringWithFormat:@"%@\n%@", ip, mac]
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    if (mac.length > 0) {
        [sheet addAction:[UIAlertAction actionWithTitle:AGL(@"设置设备备注", @"Rename Alias") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"设备备注", @"Alias") message:mac preferredStyle:UIAlertControllerStyleAlert];
            [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.text = alias; tf.placeholder = AGL(@"留空清除", @"Empty to clear"); }];
            [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
            [ac addAction:[UIAlertAction actionWithTitle:AGL(@"保存", @"Save") style:UIAlertActionStyleDefault handler:^(UIAlertAction *b) {
                AGRpcAsync(@"clients.rename", @{ @"mac": mac, @"alias": ac.textFields.firstObject.text ?: @"" }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
                    if (err) [AGTheme showToast:err inView:self.view isError:YES];
                    else [[AGAppDataStore shared] refreshAllWithCompletion:nil];
                });
            }]];
            [self presentViewController:ac animated:YES completion:nil];
        }]];
        [sheet addAction:[UIAlertAction actionWithTitle:AGL(@"绑定静态 DHCP IP", @"Pin Static DHCP IP") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            AGRpcAsync(@"dhcp.static.add", @{ @"mac": mac, @"ip": ip, @"name": name }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
                [AGTheme showToast:(err ?: AGL(@"已绑定静态 DHCP", @"Static DHCP pinned")) inView:self.view isError:(err != nil)];
            });
        }]];
        [sheet addAction:[UIAlertAction actionWithTitle:AGL(@"发送 Wake-on-LAN", @"Send Wake-on-LAN") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            AGRpcAsync(@"network.wol", @{ @"mac": mac, @"interface": @"bridge100" }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
                [AGTheme showToast:(err ?: AGL(@"魔术包已发送", @"Magic packet sent")) inView:self.view isError:(err != nil)];
            });
        }]];
    }
    if (ip.length > 0) {
        [sheet addAction:[UIAlertAction actionWithTitle:AGL(@"复制 IP 地址", @"Copy IP") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [UIPasteboard generalPasteboard].string = ip;
            [AGTheme showToast:AGL(@"已复制 IP", @"IP Copied") inView:self.view isError:NO];
        }]];
        [sheet addAction:[UIAlertAction actionWithTitle:(blocked ? AGL(@"解除拦截", @"Unblock") : AGL(@"拦截该设备", @"Block Client"))
                                                  style:(blocked ? UIAlertActionStyleDefault : UIAlertActionStyleDestructive)
                                                handler:^(UIAlertAction *a) {
            AGRpcAsync(blocked ? @"clients.unblock" : @"clients.block", @{ @"ip": ip }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
                if (err) [AGTheme showToast:err inView:self.view isError:YES];
                else { [AGTheme hapticSuccess]; [[AGAppDataStore shared] refreshAllWithCompletion:nil]; }
            });
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:sheet animated:YES completion:nil];
}

@end
