#import "AGServicesController.h"
#import "AGAdapterHelper.h"
#import "AGAppDataStore.h"
#import "AGAppTheme.h"
#import "AGRpcClient.h"

@interface AGServicesController ()
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIRefreshControl *refreshControl;
@property (nonatomic, strong) UIStackView *stack;

@property (nonatomic, strong) NSDictionary *tuning;
@property (nonatomic, strong) NSDictionary *natpmp;
@property (nonatomic, strong) NSDictionary *upnp;
@property (nonatomic, strong) NSDictionary *subnetRouter;
@property (nonatomic, strong) NSDictionary *usbWan;
@property (nonatomic, strong) NSDictionary *localDns;
@property (nonatomic, strong) NSDictionary *ipv6Gw;
@property (nonatomic, strong) NSDictionary *keepAlive;
@end

@implementation AGServicesController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = AGL(@"服务与内核", @"Services & XNU");
    self.view.backgroundColor = [AGTheme canvasColor];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.tuning = @{}; self.natpmp = @{}; self.upnp = @{}; self.subnetRouter = @{};
    self.usbWan = @{}; self.localDns = @{}; self.ipv6Gw = @{}; self.keepAlive = @{};

    self.scrollView = [[UIScrollView alloc] init];
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.scrollView.alwaysBounceVertical = YES;
    [self.view addSubview:self.scrollView];

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(reloadAll) forControlEvents:UIControlEventValueChanged];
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

    [self reloadAll];
}

- (void)reloadAll {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *tu = AGRpcCall(@"gateway.tuning", @{}, nil)[@"result"];
        NSDictionary *np = AGRpcCall(@"natpmp.status", @{}, nil)[@"result"];
        NSDictionary *up = AGRpcCall(@"upnp.status", @{}, nil)[@"result"];
        NSDictionary *sr = AGRpcCall(@"subnet_router.status", @{}, nil)[@"result"];
        NSDictionary *uw = AGRpcCall(@"usb_wan.status", @{}, nil)[@"result"];
        NSDictionary *ld = AGRpcCall(@"local_dns.status", @{}, nil)[@"result"];
        NSDictionary *v6 = AGRpcCall(@"ipv6_gateway.status", @{}, nil)[@"result"];
        NSDictionary *ka = AGRpcCall(@"wifi.keepalive.status", @{}, nil)[@"result"];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.tuning = [tu isKindOfClass:[NSDictionary class]] ? tu : @{};
            self.natpmp = [np isKindOfClass:[NSDictionary class]] ? np : @{};
            self.upnp = [up isKindOfClass:[NSDictionary class]] ? up : @{};
            self.subnetRouter = [sr isKindOfClass:[NSDictionary class]] ? sr : @{};
            self.usbWan = [uw isKindOfClass:[NSDictionary class]] ? uw : @{};
            self.localDns = [ld isKindOfClass:[NSDictionary class]] ? ld : @{};
            self.ipv6Gw = [v6 isKindOfClass:[NSDictionary class]] ? v6 : @{};
            self.keepAlive = [ka isKindOfClass:[NSDictionary class]] ? ka : @{};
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

    // 1. Extended Services
    [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"扩展网关服务", @"GATEWAY SERVICES") actionTitle:nil target:nil action:nil]];
    AGProRow *r1 = [AGProRow switchRowWithTitle:@"NAT-PMP / PCP" subtitle:[NSString stringWithFormat:@":5351 · Leases %@", self.natpmp[@"active_leases"] ?: @0] symbol:@"arrow.up.arrow.down.circle.fill" symbolColor:[AGTheme accentBlue] on:[self.natpmp[@"enabled"] boolValue] tag:10 target:self action:@selector(switchChanged:) showDivider:YES];
    AGProRow *r2 = [AGProRow switchRowWithTitle:@"UPnP IGD v1" subtitle:[NSString stringWithFormat:@"SSDP/SOAP · Leases %@", self.upnp[@"lease_count"] ?: @0] symbol:@"network.badge.shield.half.filled" symbolColor:[AGTheme accentCyan] on:[self.upnp[@"enabled"] boolValue] tag:11 target:self action:@selector(switchChanged:) showDivider:YES];
    AGProRow *r3 = [AGProRow switchRowWithTitle:AGL(@"VPN 入站子网路由", @"VPN Subnet Router") subtitle:[NSString stringWithFormat:@"%@ → LAN", self.subnetRouter[@"inbound_if"] ?: @"auto"] symbol:@"lock.shield.fill" symbolColor:[AGTheme accentViolet] on:[self.subnetRouter[@"enabled"] boolValue] tag:12 target:self action:@selector(switchChanged:) showDivider:YES];
    AGProRow *r4 = [AGProRow switchRowWithTitle:AGL(@"USB WAN 便携路由器", @"USB WAN Travel Router") subtitle:[NSString stringWithFormat:@"Mode: %@", self.usbWan[@"mode"] ?: @"nat"] symbol:@"cable.connector" symbolColor:[AGTheme accentAmber] on:[self.usbWan[@"enabled"] boolValue] tag:13 target:self action:@selector(switchChanged:) showDivider:YES];
    AGProRow *r5 = [AGProRow switchRowWithTitle:AGL(@"本地 .lan DNS 解析", @"Local .lan DNS") subtitle:[NSString stringWithFormat:@".%@ · %@ hosts · hits %@", self.localDns[@"domain"] ?: @"lan", self.localDns[@"host_count"] ?: @0, self.localDns[@"local_hits"] ?: @0] symbol:@"server.rack" symbolColor:[AGTheme accentEmerald] on:[self.localDns[@"enabled"] boolValue] tag:14 target:self action:@selector(switchChanged:) showDivider:YES];
    AGProRow *r5b = [AGProRow rowWithTitle:AGL(@"添加 .lan 自定义主机", @"Add .lan Static Host") subtitle:nil symbol:@"plus.circle.fill" symbolColor:[AGTheme accentBlue] value:nil showChevron:YES showDivider:YES];
    [r5b addTarget:self action:@selector(promptLocalDnsHost) forControlEvents:UIControlEventTouchUpInside];
    AGProRow *r6 = [AGProRow switchRowWithTitle:AGL(@"IPv6 网关透传 (SLAAC)", @"IPv6 Gateway Passthrough") subtitle:([self.ipv6Gw[@"prefix"] length] ? self.ipv6Gw[@"prefix"] : @"Auto /64 prefix") symbol:@"globe" symbolColor:[AGTheme accentBlue] on:[self.ipv6Gw[@"enabled"] boolValue] tag:15 target:self action:@selector(switchChanged:) showDivider:NO];
    [self.stack addArrangedSubview:[self wrapRows:@[r1, r2, r3, r4, r5, r5b, r6]]];

    // 2. Lock-Screen Wi-Fi Keep-Alive
    [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"锁屏保活", @"LOCK-SCREEN KEEP-ALIVE") actionTitle:nil target:nil action:nil]];
    AGProRow *kaRow = [AGProRow rowWithTitle:AGL(@"锁屏 Wi-Fi 保活模式", @"Wi-Fi Keep-Alive Mode") subtitle:([self.keepAlive[@"active"] boolValue] ? @"Assertion Active" : @"Idle") symbol:@"moon.stars.fill" symbolColor:[AGTheme accentViolet] value:(self.keepAlive[@"mode"] ?: @"off") showChevron:YES showDivider:NO];
    [kaRow addTarget:self action:@selector(promptKeepAlive) forControlEvents:UIControlEventTouchUpInside];
    [self.stack addArrangedSubview:[self wrapRows:@[kaRow]]];

    // 3. XNU Kernel Tuning
    [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"XNU 内核 TCP/IP 调优", @"XNU KERNEL SYSCTL TUNING") actionTitle:nil target:nil action:nil]];
    NSDictionary *cur = self.tuning[@"current"] ?: @{};
    NSDictionary *st  = self.tuning[@"telemetry"] ?: @{};
    AGProRow *x1 = [AGProRow rowWithTitle:@"IPv4 TTL" subtitle:AGL(@"防运营商热点限速 (常用 65)", @"Custom TTL (0=default)") symbol:@"dial.medium.fill" symbolColor:[AGTheme accentBlue] value:[NSString stringWithFormat:@"%@", cur[@"ip_ttl"] ?: @64] showChevron:YES showDivider:YES];
    [x1 addTarget:self action:@selector(promptTTL) forControlEvents:UIControlEventTouchUpInside];
    AGProRow *x2 = [AGProRow rowWithTitle:@"Bridge MSS Reduce" subtitle:AGL(@"防止隧道 MTU 分片", @"Clamp TCP MSS on bridge") symbol:@"scissors" symbolColor:[AGTheme accentCyan] value:[NSString stringWithFormat:@"%@", cur[@"bridge_mss_reduce"] ?: @0] showChevron:YES showDivider:YES];
    [x2 addTarget:self action:@selector(promptMss) forControlEvents:UIControlEventTouchUpInside];
    AGProRow *x3 = [AGProRow rowWithTitle:@"TCP ECN (Out / In)" subtitle:nil symbol:@"bolt.fill" symbolColor:[AGTheme accentAmber] value:[NSString stringWithFormat:@"%@ / %@", cur[@"tcp_ecn_out"] ?: @0, cur[@"tcp_ecn_in"] ?: @0] showChevron:YES showDivider:YES];
    [x3 addTarget:self action:@selector(toggleEcn) forControlEvents:UIControlEventTouchUpInside];
    AGProRow *x4 = [AGProRow rowWithTitle:@"TCP Fast Open (TFO)" subtitle:nil symbol:@"hare.fill" symbolColor:[AGTheme accentEmerald] value:[NSString stringWithFormat:@"%@", cur[@"tcp_fastopen"] ?: @0] showChevron:YES showDivider:YES];
    [x4 addTarget:self action:@selector(toggleTfo) forControlEvents:UIControlEventTouchUpInside];
    AGProRow *x5 = [AGProRow rowWithTitle:AGL(@"内核转发遥测", @"XNU Stack Telemetry") subtitle:[NSString stringWithFormat:@"v4=%@  v6=%@  CUBIC=%@", st[@"ip_forwarding"] ?: @0, st[@"ip6_forwarding"] ?: @0, st[@"tcp_cubic_sockets"] ?: @0] symbol:@"cpu" symbolColor:[AGTheme textSecondary] value:nil showChevron:NO showDivider:NO];
    [self.stack addArrangedSubview:[self wrapRows:@[x1, x2, x3, x4, x5]]];
}

- (void)switchChanged:(UISwitch *)sw {
    [AGTheme hapticLight];
    NSString *method = nil;
    if (sw.tag == 10) method = @"natpmp.set";
    else if (sw.tag == 11) method = @"upnp.set";
    else if (sw.tag == 12) method = @"subnet_router.set";
    else if (sw.tag == 13) method = @"usb_wan.set";
    else if (sw.tag == 14) method = @"local_dns.set";
    else if (sw.tag == 15) method = @"ipv6_gateway.set";
    if (!method) return;
    AGRpcAsync(method, @{ @"enabled": @(sw.on) }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        if (err) { sw.on = !sw.on; [AGTheme showToast:err inView:self.view isError:YES]; }
        else { [self reloadAll]; [[AGAppDataStore shared] refreshAllWithCompletion:nil]; }
    });
}

- (void)promptLocalDnsHost {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"添加 .lan 主机", @"Add .lan Host") message:nil preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"nas"; }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"192.168.1.10"; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"保存", @"Save") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        if (ac.textFields[0].text.length == 0 || ac.textFields[1].text.length == 0) return;
        AGRpcAsync(@"local_dns.host_set", @{ @"host": ac.textFields[0].text, @"ip": ac.textFields[1].text }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadAll]; });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptKeepAlive {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"锁屏 Wi-Fi 保活", @"Wi-Fi Keep-Alive") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSArray *o in @[@[@"off", AGL(@"关闭 (跟随系统)", @"Off")], @[@"hotspot", AGL(@"仅热点开启时", @"Hotspot Only")], @[@"always", AGL(@"始终保活", @"Always")]]) {
        [ac addAction:[UIAlertAction actionWithTitle:o[1] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            AGRpcAsync(@"wifi.keepalive.set", @{ @"mode": o[0] }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadAll]; });
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptTTL {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"IPv4 TTL" message:@"0 = Default, 65 = Tethering" preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.keyboardType = UIKeyboardTypeNumberPad; tf.placeholder = @"65"; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"应用", @"Apply") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        AGRpcAsync(@"gateway.set_tuning", @{ @"ip_ttl": @([ac.textFields.firstObject.text integerValue]) }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadAll]; });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptMss {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Bridge MSS Reduce" message:@"-1 = Default, 40 / 80" preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation; tf.placeholder = @"40"; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"应用", @"Apply") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        AGRpcAsync(@"gateway.set_tuning", @{ @"bridge_mss_reduce": @([ac.textFields.firstObject.text integerValue]) }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadAll]; });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)toggleEcn {
    NSInteger next = ([self.tuning[@"current"][@"tcp_ecn_out"] integerValue] == 1) ? 0 : 1;
    AGRpcAsync(@"gateway.set_tuning", @{ @"tcp_ecn_out": @(next), @"tcp_ecn_in": @(next) }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadAll]; });
}

- (void)toggleTfo {
    NSInteger next = ([self.tuning[@"current"][@"tcp_fastopen"] integerValue] == 3) ? 0 : 3;
    AGRpcAsync(@"gateway.set_tuning", @{ @"tcp_fastopen": @(next) }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadAll]; });
}

@end
