#import "AGNetworkViewController.h"
#import "AGAdapterHelper.h"
#import "AGAppDataStore.h"
#import "AGAppTheme.h"
#import "AGIPv4Classifier.h"
#import "AGInterfaceDetailController.h"
#import "AGRpcClient.h"
#import "AGUplinkPickerController.h"

#pragma mark - Client Pro Inspector Sheet

@interface AGClientDetailSheet : UIViewController
@property (nonatomic, strong) NSDictionary *client;
@property (nonatomic, copy, nullable) void (^onDidMutate)(void);
@end

@implementation AGClientDetailSheet

- (void)viewDidLoad {
    [super viewDidLoad];
    NSString *alias = self.client[@"alias"] ?: @"";
    NSString *host = self.client[@"hostname"] ?: @"";
    NSString *ip = self.client[@"ip"] ?: @"";
    self.title = alias.length ? alias : (host.length ? host : ip);
    self.view.backgroundColor = [AGTheme canvasColor];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose target:self action:@selector(closeSelf)];

    UIScrollView *sv = [[UIScrollView alloc] init];
    sv.translatesAutoresizingMaskIntoConstraints = NO;
    sv.alwaysBounceVertical = YES;
    [self.view addSubview:sv];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 16;
    [sv addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [sv.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [sv.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [sv.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [sv.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [stack.topAnchor constraintEqualToAnchor:sv.contentLayoutGuide.topAnchor constant:14],
        [stack.leadingAnchor constraintEqualToAnchor:sv.frameLayoutGuide.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:sv.frameLayoutGuide.trailingAnchor constant:-16],
        [stack.bottomAnchor constraintEqualToAnchor:sv.contentLayoutGuide.bottomAnchor constant:-28],
    ]];

    uint64_t rxBps = [self.client[@"rx_bps"] unsignedLongLongValue];
    uint64_t txBps = [self.client[@"tx_bps"] unsignedLongLongValue];
    uint64_t rxBytes = [self.client[@"rx_bytes"] unsignedLongLongValue];
    uint64_t txBytes = [self.client[@"tx_bytes"] unsignedLongLongValue];

    AGMetricTile *m1 = [[AGMetricTile alloc] init];
    [m1 configureEyebrow:AGL(@"实时速率", @"LIVE RATE") value:(rxBps + txBps > 0 ? AGFormatSpeed(rxBps + txBps) : @"--") subtitle:nil accent:[AGTheme accentBlue]];
    AGMetricTile *m2 = [[AGMetricTile alloc] init];
    [m2 configureEyebrow:AGL(@"累计下行", @"RX TOTAL") value:AGFormatBytes(rxBytes) subtitle:nil accent:[AGTheme accentEmerald]];
    AGMetricTile *m3 = [[AGMetricTile alloc] init];
    [m3 configureEyebrow:AGL(@"累计上行", @"TX TOTAL") value:AGFormatBytes(txBytes) subtitle:nil accent:[AGTheme accentCyan]];
    UIStackView *kpi = [[UIStackView alloc] initWithArrangedSubviews:@[m1, m2, m3]];
    kpi.axis = UILayoutConstraintAxisHorizontal; kpi.distribution = UIStackViewDistributionFillEqually; kpi.spacing = 8;
    [stack addArrangedSubview:kpi];

    // Info Card
    AGCardView *infoCard = [[AGCardView alloc] init];
    UIStackView *iList = [[UIStackView alloc] init];
    iList.translatesAutoresizingMaskIntoConstraints = NO; iList.axis = UILayoutConstraintAxisVertical;
    [infoCard addSubview:iList];
    [NSLayoutConstraint activateConstraints:@[
        [iList.topAnchor constraintEqualToAnchor:infoCard.topAnchor constant:4],
        [iList.leadingAnchor constraintEqualToAnchor:infoCard.leadingAnchor],
        [iList.trailingAnchor constraintEqualToAnchor:infoCard.trailingAnchor],
        [iList.bottomAnchor constraintEqualToAnchor:infoCard.bottomAnchor constant:-4],
    ]];
    NSString *mac = self.client[@"mac"] ?: @"--";
    NSString *vendor = self.client[@"vendor"] ?: @"";
    [iList addArrangedSubview:[AGProRow rowWithTitle:@"IPv4" subtitle:nil symbol:nil symbolColor:nil value:ip showChevron:NO showDivider:YES]];
    [iList addArrangedSubview:[AGProRow rowWithTitle:@"MAC" subtitle:nil symbol:nil symbolColor:nil value:mac showChevron:NO showDivider:(vendor.length > 0 || host.length > 0)]];
    if (host.length) [iList addArrangedSubview:[AGProRow rowWithTitle:@"Hostname" subtitle:nil symbol:nil symbolColor:nil value:host showChevron:NO showDivider:(vendor.length > 0)]];
    if (vendor.length) [iList addArrangedSubview:[AGProRow rowWithTitle:@"Vendor" subtitle:nil symbol:nil symbolColor:nil value:vendor showChevron:NO showDivider:NO]];
    [stack addArrangedSubview:infoCard];

    // Controls Card
    AGCardView *actCard = [[AGCardView alloc] init];
    UIStackView *aList = [[UIStackView alloc] init];
    aList.translatesAutoresizingMaskIntoConstraints = NO; aList.axis = UILayoutConstraintAxisVertical;
    [actCard addSubview:aList];
    [NSLayoutConstraint activateConstraints:@[
        [aList.topAnchor constraintEqualToAnchor:actCard.topAnchor constant:4],
        [aList.leadingAnchor constraintEqualToAnchor:actCard.leadingAnchor],
        [aList.trailingAnchor constraintEqualToAnchor:actCard.trailingAnchor],
        [aList.bottomAnchor constraintEqualToAnchor:actCard.bottomAnchor constant:-4],
    ]];

    BOOL blocked = [self.client[@"blocked"] boolValue];
    AGProRow *blkSw = [AGProRow switchRowWithTitle:AGL(@"防火墙拦截该设备", @"Block Device Traffic")
                                          subtitle:AGL(@"通过 XNU PF 丢弃此 IP 全部数据包", @"Drop all packets via XNU PF")
                                            symbol:@"hand.raised.fill"
                                       symbolColor:[AGTheme accentRose]
                                                on:blocked
                                               tag:1
                                            target:self
                                            action:@selector(blockSwitchChanged:)
                                       showDivider:YES];
    blkSw.toggleSwitch.onTintColor = [AGTheme accentRose];

    AGProRow *rRen = [AGProRow rowWithTitle:AGL(@"设置设备备注", @"Rename Alias") subtitle:nil symbol:@"pencil" symbolColor:[AGTheme accentBlue] value:alias showChevron:YES showDivider:YES];
    [rRen addTarget:self action:@selector(renameClient) forControlEvents:UIControlEventTouchUpInside];

    AGProRow *rPin = [AGProRow rowWithTitle:AGL(@"绑定静态 DHCP IP", @"Pin Static DHCP IP") subtitle:nil symbol:@"pin.fill" symbolColor:[AGTheme accentEmerald] value:nil showChevron:YES showDivider:YES];
    [rPin addTarget:self action:@selector(pinStaticDhcp) forControlEvents:UIControlEventTouchUpInside];

    AGProRow *rMitm = [AGProRow rowWithTitle:AGL(@"配置 MITM 透明转发", @"MITM Transparent Redirect") subtitle:@"TCP 80, 443 -> Proxy" symbol:@"arrow.triangle.branch" symbolColor:[AGTheme accentAmber] value:nil showChevron:YES showDivider:YES];
    [rMitm addTarget:self action:@selector(promptMitm) forControlEvents:UIControlEventTouchUpInside];

    AGProRow *rWol = [AGProRow rowWithTitle:AGL(@"发送 Wake-on-LAN 唤醒", @"Send Wake-on-LAN") subtitle:nil symbol:@"bolt.fill" symbolColor:[AGTheme accentViolet] value:nil showChevron:YES showDivider:NO];
    [rWol addTarget:self action:@selector(sendWol) forControlEvents:UIControlEventTouchUpInside];

    [aList addArrangedSubview:blkSw];
    [aList addArrangedSubview:rRen];
    [aList addArrangedSubview:rPin];
    [aList addArrangedSubview:rMitm];
    [aList addArrangedSubview:rWol];
    [stack addArrangedSubview:actCard];
}

- (void)blockSwitchChanged:(UISwitch *)sw {
    NSString *ip = self.client[@"ip"] ?: @"";
    if (ip.length == 0) return;
    [AGTheme hapticMedium];
    AGRpcAsync(sw.on ? @"clients.block" : @"clients.unblock", @{ @"ip": ip }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        if (err) { sw.on = !sw.on; [AGTheme showToast:err inView:self.view isError:YES]; }
        else { [AGTheme hapticSuccess]; [[AGAppDataStore shared] refreshAllWithCompletion:nil]; if (self.onDidMutate) self.onDidMutate(); }
    });
}

- (void)renameClient {
    NSString *mac = self.client[@"mac"] ?: @"";
    if (mac.length == 0) return;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"设备备注", @"Alias") message:mac preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.text = self.client[@"alias"] ?: @""; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"保存", @"Save") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *val = ac.textFields.firstObject.text ?: @"";
        AGRpcAsync(@"clients.rename", @{ @"mac": mac, @"alias": val }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            if (err) [AGTheme showToast:err inView:self.view isError:YES];
            else {
                self.title = val.length ? val : (self.client[@"ip"] ?: @"");
                [[AGAppDataStore shared] refreshAllWithCompletion:nil];
                if (self.onDidMutate) self.onDidMutate();
            }
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)pinStaticDhcp {
    NSString *mac = self.client[@"mac"] ?: @"", *ip = self.client[@"ip"] ?: @"";
    if (mac.length == 0 || ip.length == 0) return;
    AGRpcAsync(@"dhcp.static.add", @{ @"mac": mac, @"ip": ip, @"name": self.title ?: @"" }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        [AGTheme showToast:(err ?: AGL(@"已绑定静态 DHCP IP", @"Static DHCP pinned")) inView:self.view isError:(err != nil)];
    });
}

- (void)promptMitm {
    NSString *ip = self.client[@"ip"] ?: @"";
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"MITM 透明转发", @"MITM Redirect") message:ip preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = AGL(@"代理主机 IP (如 192.168.2.10)", @"Proxy host IP"); }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.text = @"8888"; tf.keyboardType = UIKeyboardTypeNumberPad; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"应用", @"Apply") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        if (ac.textFields[0].text.length == 0) return;
        NSDictionary *rule = @{ @"client_ip": ip, @"proto": @"tcp", @"dst_ports": @[@80, @443], @"target_host": ac.textFields[0].text, @"target_port": @([ac.textFields[1].text integerValue] ?: 8888) };
        AGRpcAsync(@"redirect.set", @{ @"rules": @[rule] }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            [AGTheme showToast:(err ?: AGL(@"MITM 转发已生效", @"MITM active")) inView:self.view isError:(err != nil)];
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)sendWol {
    NSString *mac = self.client[@"mac"] ?: @"";
    if (mac.length == 0) return;
    AGRpcAsync(@"network.wol", @{ @"mac": mac, @"interface": @"bridge100" }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        [AGTheme showToast:(err ?: AGL(@"已发送魔术包", @"Magic packet sent")) inView:self.view isError:(err != nil)];
    });
}

- (void)closeSelf { [self dismissViewControllerAnimated:YES completion:nil]; }

@end

#pragma mark - AGNetworkViewController

@interface AGNetworkViewController ()
@property (nonatomic, strong) UISegmentedControl *segment;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIRefreshControl *refreshControl;
@property (nonatomic, strong) UIStackView *stack;

@property (nonatomic, strong) NSArray<NSDictionary *> *primaryIfaces;
@property (nonatomic, strong) NSArray<NSDictionary *> *systemIfaces;
@property (nonatomic, strong) NSArray<NSDictionary *> *idleIfaces;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *probeByIface;
@property (nonatomic, assign) BOOL showMoreIfaces;
@property (nonatomic, assign) BOOL probingAll;
@end

@implementation AGNetworkViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = AGL(@"网络", @"Network");
    self.view.backgroundColor = [AGTheme canvasColor];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.probeByIface = [NSMutableDictionary dictionary];

    self.segment = [[UISegmentedControl alloc] initWithItems:@[
        AGL(@"设备", @"Clients"),
        AGL(@"接口", @"Interfaces"),
    ]];
    self.segment.selectedSegmentIndex = 0;
    [self.segment addTarget:self action:@selector(segmentChanged) forControlEvents:UIControlEventValueChanged];
    self.navigationItem.titleView = self.segment;

    UIBarButtonItem *uplinkBtn = [[UIBarButtonItem alloc] initWithImage:AGProSymbol(@"arrow.up.right.circle", 16, UIImageSymbolWeightMedium, [AGTheme accentBlue])
                                                                  style:UIBarButtonItemStylePlain
                                                                 target:self
                                                                 action:@selector(openUplinkPicker)];
    UIBarButtonItem *refBtn = [[UIBarButtonItem alloc] initWithImage:AGProSymbol(@"arrow.clockwise", 16, UIImageSymbolWeightMedium, [AGTheme accentBlue])
                                                               style:UIBarButtonItemStylePlain
                                                              target:self
                                                              action:@selector(manualRefresh)];
    self.navigationItem.rightBarButtonItems = @[refBtn, uplinkBtn];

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

- (void)segmentChanged { [AGTheme hapticLight]; [self render]; }

- (void)onStoreUpdated { [self.refreshControl endRefreshing]; [self render]; }

- (void)openUplinkPicker {
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[[AGUplinkPickerController alloc] init]];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)render {
    for (UIView *v in self.stack.arrangedSubviews) {
        [self.stack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    if (self.segment.selectedSegmentIndex == 0) [self renderClients];
    else [self renderInterfaces];
}

#pragma mark - Clients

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
    [m3 configureEyebrow:AGL(@"实时速率", @"LIVE RATE") value:(totalBps > 0 ? AGFormatSpeed(totalBps) : @"--") subtitle:nil accent:[AGTheme accentEmerald]];

    UIStackView *kpiRow = [[UIStackView alloc] initWithArrangedSubviews:@[m1, m2, m3]];
    kpiRow.axis = UILayoutConstraintAxisHorizontal; kpiRow.distribution = UIStackViewDistributionFillEqually; kpiRow.spacing = 10;
    [self.stack addArrangedSubview:kpiRow];

    [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"接入终端 (点击管理)", @"HOTSPOT DEVICES") actionTitle:nil target:nil action:nil]];

    AGCardView *card = [[AGCardView alloc] init];
    UIStackView *list = [[UIStackView alloc] init];
    list.translatesAutoresizingMaskIntoConstraints = NO; list.axis = UILayoutConstraintAxisVertical;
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
            uint64_t spd = [c[@"rx_bps"] unsignedLongLongValue] + [c[@"tx_bps"] unsignedLongLongValue];
            NSString *sub = mac.length ? [NSString stringWithFormat:@"%@  %@", ip, mac] : ip;
            NSString *val = blk ? AGL(@"已拦截", @"Blocked") : (spd > 0 ? AGFormatSpeed(spd) : nil);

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

#pragma mark - Interfaces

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
    self.primaryIfaces = b0; self.systemIfaces = b1; self.idleIfaces = b2;
}

- (AGCardView *)makeInterfaceCardForList:(NSArray<NSDictionary *> *)list tagOffset:(NSInteger)tagOffset {
    AGAppDataStore *store = [AGAppDataStore shared];
    NSString *resolved = store.gatewayStatus[@"effective_uplink"] ?: store.gatewayStatus[@"resolved_uplink"];
    BOOL hsActive = [store.gatewayStatus[@"hotspot_active"] boolValue];

    AGCardView *card = [[AGCardView alloc] init];
    UIStackView *v = [[UIStackView alloc] init];
    v.translatesAutoresizingMaskIntoConstraints = NO; v.axis = UILayoutConstraintAxisVertical;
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

        NSDictionary *pr = self.probeByIface[name];
        NSString *rightVal = isUplink ? AGL(@"当前出口", @"Uplink") : (up ? @"UP" : @"DOWN");
        UIColor *rightCol = isUplink ? [AGTheme accentEmerald] : [AGTheme textSecondary];
        if (pr) {
            if ([pr[@"reachable"] boolValue]) {
                double rtt = [pr[@"rtt_ms"] doubleValue];
                rightVal = [NSString stringWithFormat:@"%.0f ms", rtt];
                rightCol = (rtt < 80) ? [AGTheme accentEmerald] : ((rtt < 200) ? [AGTheme accentAmber] : [AGTheme accentRose]);
            } else {
                rightVal = AGL(@"不可达", @"Fail");
                rightCol = [AGTheme accentRose];
            }
        }

        AGProRow *row = [AGProRow rowWithTitle:AGAdapterDisplayName(iface)
                                      subtitle:sub
                                        symbol:sym
                                   symbolColor:tint
                                         value:rightVal
                                   showChevron:YES
                                   showDivider:(i + 1 < list.count)];
        row.valueLabel.textColor = rightCol;
        row.tag = tagOffset + (NSInteger)i;
        [row addTarget:self action:@selector(interfaceRowTapped:) forControlEvents:UIControlEventTouchUpInside];
        [v addArrangedSubview:row];
    }
    return card;
}

- (void)renderInterfaces {
    [self rebuildBuckets];

    [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"主要接口", @"PRIMARY INTERFACES")
                                                     actionTitle:(self.probingAll ? AGL(@"测速中…", @"Probing…") : AGL(@"全通道测速", @"Probe RTT"))
                                                          target:self
                                                          action:@selector(runProbeAll)]];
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

- (void)expandMoreInterfaces { [AGTheme hapticLight]; self.showMoreIfaces = YES; [self render]; }

- (void)interfaceRowTapped:(AGProRow *)sender {
    [AGTheme hapticLight];
    NSDictionary *iface = nil;
    if (sender.tag < 1000 && sender.tag < (NSInteger)self.primaryIfaces.count) iface = self.primaryIfaces[(NSUInteger)sender.tag];
    else if (sender.tag >= 1000 && sender.tag < 2000 && (sender.tag - 1000) < (NSInteger)self.systemIfaces.count) iface = self.systemIfaces[(NSUInteger)(sender.tag - 1000)];
    else if (sender.tag >= 2000 && (sender.tag - 2000) < (NSInteger)self.idleIfaces.count) iface = self.idleIfaces[(NSUInteger)(sender.tag - 2000)];
    if (!iface) return;
    [self.navigationController pushViewController:[[AGInterfaceDetailController alloc] initWithInterfaceInfo:iface] animated:YES];
}

- (void)clientRowTapped:(AGProRow *)sender {
    NSArray<NSDictionary *> *clients = [AGAppDataStore shared].clients;
    if (sender.tag < 0 || sender.tag >= (NSInteger)clients.count) return;
    [AGTheme hapticLight];
    AGClientDetailSheet *sheet = [[AGClientDetailSheet alloc] init];
    sheet.client = clients[(NSUInteger)sender.tag];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:sheet];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

@end
