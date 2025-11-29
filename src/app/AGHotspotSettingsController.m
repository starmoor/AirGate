#import "AGHotspotSettingsController.h"
#import "AGAdapterHelper.h"
#import "AGAppDataStore.h"
#import "AGAppTheme.h"
#import "AGRpcClient.h"

@interface AGHotspotSettingsController ()
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIRefreshControl *refreshControl;
@property (nonatomic, strong) UIStackView *stack;

@property (nonatomic, strong) NSDictionary *wireless;
@property (nonatomic, strong) NSDictionary *mdns;
@property (nonatomic, strong) NSDictionary *power;
@property (nonatomic, strong) NSDictionary *cfg;
@end

@implementation AGHotspotSettingsController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = AGL(@"热点与无线", @"Hotspot & Radio");
    self.view.backgroundColor = [AGTheme canvasColor];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.wireless = @{}; self.mdns = @{}; self.power = @{}; self.cfg = @{};

    self.scrollView = [[UIScrollView alloc] init];
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.scrollView.alwaysBounceVertical = YES;
    [self.view addSubview:self.scrollView];

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(reloadData) forControlEvents:UIControlEventValueChanged];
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

    [self reloadData];
}

- (void)reloadData {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *w = AGRpcCall(@"hotspot.wireless", @{}, nil)[@"result"];
        NSDictionary *m = AGRpcCall(@"mdns.status", @{}, nil)[@"result"];
        NSDictionary *p = AGRpcCall(@"power.status", @{}, nil)[@"result"];
        NSDictionary *c = AGRpcCall(@"config.get", @{}, nil)[@"result"];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.wireless = [w isKindOfClass:[NSDictionary class]] ? w : @{};
            self.mdns = [m isKindOfClass:[NSDictionary class]] ? m : @{};
            self.power = [p isKindOfClass:[NSDictionary class]] ? p : @{};
            self.cfg = [c isKindOfClass:[NSDictionary class]] ? c : @{};
            [self.refreshControl endRefreshing];
            [self render];
        });
    });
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

    // 1. Radio & Security
    [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"热点射频与安全", @"HOTSPOT RADIO & SECURITY") actionTitle:nil target:nil action:nil]];
    AGProRow *rPw = [AGProRow rowWithTitle:AGL(@"热点密码", @"Hotspot Password") subtitle:nil symbol:@"key.fill" symbolColor:[AGTheme accentBlue] value:([self.wireless[@"password"] length] ? self.wireless[@"password"] : @"••••••••") showChevron:YES showDivider:YES];
    [rPw addTarget:self action:@selector(promptPassword) forControlEvents:UIControlEventTouchUpInside];

    NSString *band = [self.wireless[@"band"] isEqualToString:@"2.4ghz"] ? @"2.4 GHz" : @"5 GHz";
    AGProRow *rBand = [AGProRow rowWithTitle:AGL(@"热点频段", @"SoftAP Band") subtitle:nil symbol:@"antenna.radiowaves.left.and.right" symbolColor:[AGTheme accentCyan] value:band showChevron:YES showDivider:YES];
    [rBand addTarget:self action:@selector(promptBand) forControlEvents:UIControlEventTouchUpInside];

    NSInteger mh = [self.wireless[@"max_hosts"] integerValue];
    AGProRow *rMax = [AGProRow rowWithTitle:AGL(@"最大接入数", @"Max Clients") subtitle:nil symbol:@"person.3.fill" symbolColor:[AGTheme accentViolet] value:(mh > 0 ? [NSString stringWithFormat:@"%ld", (long)mh] : AGL(@"不限", @"Default")) showChevron:YES showDivider:YES];
    [rMax addTarget:self action:@selector(promptMaxHosts) forControlEvents:UIControlEventTouchUpInside];

    NSInteger sec = [self.wireless[@"auto_off_idle_sec"] integerValue];
    AGProRow *rAuto = [AGProRow rowWithTitle:AGL(@"空闲自动关闭", @"Auto-Off Idle") subtitle:nil symbol:@"timer" symbolColor:[AGTheme accentAmber] value:(sec > 0 ? [NSString stringWithFormat:@"%ld min", (long)(sec / 60)] : AGL(@"关闭", @"Off")) showChevron:YES showDivider:NO];
    [rAuto addTarget:self action:@selector(promptAutoOff) forControlEvents:UIControlEventTouchUpInside];

    [self.stack addArrangedSubview:[self wrapRows:@[rPw, rBand, rMax, rAuto]]];

    // 2. Concurrency & Failover
    [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"并发与容错策略", @"CONCURRENCY & FAILOVER") actionTitle:nil target:nil action:nil]];
    AGProRow *s1 = [AGProRow switchRowWithTitle:AGL(@"开热点保持 Wi-Fi 连接", @"Keep Wi-Fi Connected") subtitle:nil symbol:@"wifi" symbolColor:[AGTheme accentBlue] on:[self.wireless[@"keep_wifi_connected"] boolValue] tag:101 target:self action:@selector(switchChanged:) showDivider:YES];
    AGProRow *s2 = [AGProRow switchRowWithTitle:AGL(@"无蜂窝 / 飞行模式绕过", @"Offline Cellular Bypass") subtitle:nil symbol:@"airplane" symbolColor:[AGTheme accentAmber] on:[self.cfg[@"uplink"][@"allow_offline_cellular"] boolValue] tag:102 target:self action:@selector(switchChanged:) showDivider:YES];
    AGProRow *s3 = [AGProRow switchRowWithTitle:AGL(@"CarPlay 自动礼让", @"Yield to CarPlay") subtitle:nil symbol:@"car.fill" symbolColor:[AGTheme accentEmerald] on:[self.wireless[@"carplay_yield"] boolValue] tag:103 target:self action:@selector(switchChanged:) showDivider:YES];
    AGProRow *s4 = [AGProRow switchRowWithTitle:AGL(@"出口断网自动回落", @"Uplink Auto-Failover") subtitle:nil symbol:@"arrow.triangle.swap" symbolColor:[AGTheme accentViolet] on:[self.cfg[@"uplink"][@"failover_enabled"] boolValue] tag:104 target:self action:@selector(switchChanged:) showDivider:NO];
    [self.stack addArrangedSubview:[self wrapRows:@[s1, s2, s3, s4]]];

    // 3. mDNS & PowerGuard
    [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"广播反射与省电守卫", @"MDNS & POWER GUARD") actionTitle:nil target:nil action:nil]];
    AGProRow *mRow = [AGProRow switchRowWithTitle:AGL(@"mDNS / Bonjour 跨网段反射", @"mDNS Reflector") subtitle:@"224.0.0.251:5353" symbol:@"dot.radiowaves.right" symbolColor:[AGTheme accentCyan] on:[self.mdns[@"enabled"] boolValue] tag:201 target:self action:@selector(switchChanged:) showDivider:YES];
    NSString *pm = [self.power[@"mode"] isEqualToString:@"custom"] ? [NSString stringWithFormat:@"Custom (%@%%)", self.power[@"low_battery_threshold"] ?: @20] : AGL(@"跟随系统", @"System");
    AGProRow *pRow = [AGProRow rowWithTitle:AGL(@"低电量守卫 (PowerGuard)", @"PowerGuard") subtitle:nil symbol:@"battery.25" symbolColor:[AGTheme accentEmerald] value:pm showChevron:YES showDivider:NO];
    [pRow addTarget:self action:@selector(promptPowerGuard) forControlEvents:UIControlEventTouchUpInside];
    [self.stack addArrangedSubview:[self wrapRows:@[mRow, pRow]]];
}

- (void)switchChanged:(UISwitch *)sw {
    [AGTheme hapticLight];
    if (sw.tag == 201) {
        AGRpcAsync(@"mdns.set", @{ @"enabled": @(sw.on) }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            if (err) { sw.on = !sw.on; [AGTheme showToast:err inView:self.view isError:YES]; }
        });
        return;
    }
    NSDictionary *patch = nil;
    if (sw.tag == 101) patch = @{ @"hotspot": @{ @"keep_wifi_connected": @(sw.on) } };
    else if (sw.tag == 102) patch = @{ @"uplink": @{ @"allow_offline_cellular": @(sw.on) } };
    else if (sw.tag == 103) patch = @{ @"hotspot": @{ @"carplay_yield": @(sw.on) } };
    else if (sw.tag == 104) patch = @{ @"uplink": @{ @"failover_enabled": @(sw.on) } };
    if (!patch) return;
    AGRpcAsync(@"config.set", patch, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        if (err) { sw.on = !sw.on; [AGTheme showToast:err inView:self.view isError:YES]; }
        else [[AGAppDataStore shared] refreshAllWithCompletion:nil];
    });
}

- (void)promptPassword {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"热点密码", @"Hotspot Password") message:AGL(@"8–63 位字符", @"8–63 characters") preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.text = self.wireless[@"password"] ?: @""; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"保存", @"Save") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        if (ac.textFields.firstObject.text.length < 8) return;
        AGRpcAsync(@"hotspot.set_password", @{ @"password": ac.textFields.firstObject.text }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadData]; });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptBand {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"热点频段", @"SoftAP Band") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:@"5 GHz (High Speed)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        AGRpcAsync(@"hotspot.set_band", @{ @"band": @"5ghz" }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadData]; });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"2.4 GHz (Max Compatibility)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        AGRpcAsync(@"hotspot.set_band", @{ @"band": @"2.4ghz" }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadData]; });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptMaxHosts {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"最大连接数", @"Max Clients") message:@"0 = Default" preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.keyboardType = UIKeyboardTypeNumberPad; tf.text = [NSString stringWithFormat:@"%@", self.wireless[@"max_hosts"] ?: @0]; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"保存", @"Save") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        AGRpcAsync(@"config.set", @{ @"hotspot": @{ @"max_hosts": @(MAX(0, [ac.textFields.firstObject.text integerValue])) } }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadData]; });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptAutoOff {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"空闲自动关闭", @"Idle Auto-Off") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSNumber *m in @[@0, @5, @10, @30]) {
        NSString *t = m.integerValue == 0 ? AGL(@"关闭", @"Off") : [NSString stringWithFormat:AGL(@"%ld 分钟", @"%ld min"), (long)m.integerValue];
        [ac addAction:[UIAlertAction actionWithTitle:t style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            AGRpcAsync(@"config.set", @{ @"hotspot": @{ @"auto_off_idle_sec": @(m.integerValue * 60) } }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadData]; });
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptPowerGuard {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"PowerGuard" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"跟随系统 (默认)", @"Follow System") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        AGRpcAsync(@"power.set", @{ @"mode": @"system" }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadData]; });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"低电量 20% 暂停重模块", @"Pause heavy modules < 20%") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        AGRpcAsync(@"power.set", @{ @"mode": @"custom", @"low_battery_threshold": @20, @"pause_heavy_on_lpm": @YES }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadData]; });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end
