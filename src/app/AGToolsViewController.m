#import "AGToolsViewController.h"
#import "AGAdapterHelper.h"
#import "AGAppDataStore.h"
#import "AGAppTheme.h"
#import "AGRpcClient.h"

@interface AGToolsViewController ()
@property (nonatomic, strong, nullable) NSDictionary *dnsInfo;
@property (nonatomic, strong) NSArray<NSDictionary *> *staticRoutes;
@property (nonatomic, strong) NSArray<NSDictionary *> *staticArp;
@property (nonatomic, strong) NSArray<NSDictionary *> *staticDhcp;
@property (nonatomic, strong) NSArray<NSDictionary *> *routes;
@property (nonatomic, strong) NSArray<NSDictionary *> *neighbors;
@end

@implementation AGToolsViewController

- (instancetype)init {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _staticRoutes = @[];
        _staticArp = @[];
        _staticDhcp = @[];
        _routes = @[];
        _neighbors = @[];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = AGL(@"工具箱", @"Tools");
    self.view.backgroundColor = [AGTheme canvasColor];
    self.tableView.backgroundColor = [AGTheme canvasColor];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"arrow.clockwise"]
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(reloadTables)];
    UIRefreshControl *rc = [[UIRefreshControl alloc] init];
    [rc addTarget:self action:@selector(reloadTables) forControlEvents:UIControlEventValueChanged];
    self.refreshControl = rc;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadTables];
}

- (void)reloadTables {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *dns = AGRpcCall(@"network.dns", @{}, nil)[@"result"];
        NSArray *sr = AGRpcCall(@"route.static.list", @{}, nil)[@"result"][@"routes"];
        NSArray *sa = AGRpcCall(@"arp.static.list", @{}, nil)[@"result"][@"entries"];
        NSArray *sd = AGRpcCall(@"dhcp.static.list", @{}, nil)[@"result"][@"leases"];
        NSArray *rt = AGRpcCall(@"network.routes", @{}, nil)[@"result"][@"routes"];
        NSArray *nb = AGRpcCall(@"network.neighbors", @{}, nil)[@"result"][@"neighbors"];

        dispatch_async(dispatch_get_main_queue(), ^{
            self.dnsInfo = [dns isKindOfClass:[NSDictionary class]] ? dns : @{};
            self.staticRoutes = [sr isKindOfClass:[NSArray class]] ? sr : @[];
            self.staticArp = [sa isKindOfClass:[NSArray class]] ? sa : @[];
            self.staticDhcp = [sd isKindOfClass:[NSArray class]] ? sd : @[];
            self.routes = [rt isKindOfClass:[NSArray class]] ? rt : @[];
            self.neighbors = [nb isKindOfClass:[NSArray class]] ? nb : @[];
            [self.refreshControl endRefreshing];
            [self.tableView reloadData];
        });
    });
}

#pragma mark - Table Data Source

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 4;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return AGL(@"主动诊断与探测", @"DIAGNOSTICS & PROBES");
    if (section == 1) return AGL(@"局域网扫描与发现", @"LAN DISCOVERY");
    if (section == 2) return AGL(@"内核表与静态配置", @"KERNEL & STATIC TABLES");
    return AGL(@"系统与维护", @"SYSTEM");
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 6;
    if (section == 1) return 3;
    if (section == 2) return 5;
    return 2;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.backgroundColor = [AGTheme cardColor];
    cell.textLabel.font = [AGTheme fontBody:15.0 weight:UIFontWeightMedium];
    cell.detailTextLabel.font = [AGTheme fontMono:12.5 weight:UIFontWeightRegular];
    cell.detailTextLabel.textColor = [AGTheme textSecondary];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;

    if (indexPath.section == 0) {
        NSArray<NSArray *> *items = @[
            @[AGL(@"公网出口与 NAT 类型 (STUN)", @"WAN Egress & NAT Type"), @"globe", [AGTheme accentBlue]],
            @[AGL(@"全出口并发测速 (Probe All)", @"Multi-Uplink Probe"), @"speedometer", [AGTheme accentEmerald]],
            @[AGL(@"ICMP Ping (支持指定接口)", @"ICMP Ping"), @"waveform.path", [AGTheme accentCyan]],
            @[AGL(@"路由追踪 (Traceroute)", @"Traceroute"), @"point.topleft.down.curvedto.point.bottomright.up", [AGTheme accentViolet]],
            @[AGL(@"路由查询 (route get)", @"Route Lookup (route get)"), @"signpost.right.fill", [AGTheme accentBlue]],
            @[AGL(@"查看 / 刷新系统 DNS 缓存", @"System DNS & Flush Cache"), @"arrow.triangle.2.circlepath", [AGTheme accentAmber]],
        ];
        NSArray *it = items[(NSUInteger)indexPath.row];
        cell.textLabel.text = it[0];
        cell.imageView.image = [UIImage systemImageNamed:it[1]];
        cell.imageView.tintColor = it[2];
        if (indexPath.row == 5) {
            NSArray *srvs = self.dnsInfo[@"servers"] ?: @[];
            cell.detailTextLabel.text = srvs.count ? srvs.firstObject : @"--";
        }
        return cell;
    }

    if (indexPath.section == 1) {
        NSArray<NSArray *> *items = @[
            @[AGL(@"局域网存活主机扫描 (LAN Scan)", @"LAN Host Scanner"), @"magnifyingglass.circle.fill", [AGTheme accentBlue]],
            @[AGL(@"TCP 端口扫描 (Port Scan)", @"TCP Port Scanner"), @"door.left.hand.open", [AGTheme accentViolet]],
            @[AGL(@"Bonjour / mDNS 服务发现", @"Bonjour / mDNS Browser"), @"dot.radiowaves.right", [AGTheme accentEmerald]],
        ];
        NSArray *it = items[(NSUInteger)indexPath.row];
        cell.textLabel.text = it[0];
        cell.imageView.image = [UIImage systemImageNamed:it[1]];
        cell.imageView.tintColor = it[2];
        return cell;
    }

    if (indexPath.section == 2) {
        if (indexPath.row == 0) {
            cell.textLabel.text = AGL(@"IPv4 路由表 & 静态路由", @"IPv4 Routes & Static");
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%lu / +%lu", (unsigned long)self.routes.count, (unsigned long)self.staticRoutes.count];
            cell.imageView.image = [UIImage systemImageNamed:@"map"];
            cell.imageView.tintColor = [AGTheme accentBlue];
        } else if (indexPath.row == 1) {
            cell.textLabel.text = AGL(@"ARP 邻居表 & 静态 ARP", @"ARP Neighbors & Static");
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%lu / +%lu", (unsigned long)self.neighbors.count, (unsigned long)self.staticArp.count];
            cell.imageView.image = [UIImage systemImageNamed:@"network"];
            cell.imageView.tintColor = [AGTheme accentCyan];
        } else if (indexPath.row == 2) {
            cell.textLabel.text = AGL(@"热点静态 DHCP 保留", @"Static DHCP Leases");
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%lu", (unsigned long)self.staticDhcp.count];
            cell.imageView.image = [UIImage systemImageNamed:@"pin.fill"];
            cell.imageView.tintColor = [AGTheme accentEmerald];
        } else if (indexPath.row == 3) {
            cell.textLabel.text = AGL(@"发送 Wake-on-LAN 唤醒包", @"Wake-on-LAN Magic Packet");
            cell.imageView.image = [UIImage systemImageNamed:@"bolt.fill"];
            cell.imageView.tintColor = [AGTheme accentAmber];
        } else {
            cell.textLabel.text = AGL(@"添加静态路由 / ARP / DHCP", @"Add Static Entry…");
            cell.textLabel.textColor = [AGTheme accentBlue];
            cell.imageView.image = [UIImage systemImageNamed:@"plus.circle.fill"];
            cell.imageView.tintColor = [AGTheme accentBlue];
        }
        return cell;
    }

    // Section 3: System
    cell.accessoryType = UITableViewCellAccessoryNone;
    if (indexPath.row == 0) {
        NSDictionary *ping = [AGAppDataStore shared].daemonPing ?: @{};
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.imageView.image = [UIImage systemImageNamed:@"cpu"];
        cell.imageView.tintColor = [AGAppDataStore shared].daemonReachable ? [AGTheme accentEmerald] : [AGTheme accentRose];
        cell.textLabel.text = @"airgated";
        cell.detailTextLabel.text = ping[@"pid"]
            ? [NSString stringWithFormat:@"v%@ · PID %@ · %@s", ping[@"version"] ?: @"0.1", ping[@"pid"], ping[@"uptime_sec"] ?: @0]
            : AGL(@"未连接", @"Offline");
    } else {
        cell.imageView.image = [UIImage systemImageNamed:@"arrow.counterclockwise.circle.fill"];
        cell.imageView.tintColor = [AGTheme accentRose];
        cell.textLabel.text = AGL(@"恢复出厂默认并交还系统控制", @"Factory Reset & Release Control");
        cell.textLabel.textColor = [AGTheme accentRose];
    }
    return cell;
}

#pragma mark - Actions

- (void)showOutputTitle:(NSString *)title body:(NSString *)body {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:body preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"复制", @"Copy") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [UIPasteboard generalPasteboard].string = body ?: @"";
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"关闭", @"Close") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [AGTheme hapticLight];

    if (indexPath.section == 0) {
        if (indexPath.row == 0) [self runWanEgress];
        else if (indexPath.row == 1) [self runProbeAll];
        else if (indexPath.row == 2) [self promptPing];
        else if (indexPath.row == 3) [self promptTraceroute];
        else if (indexPath.row == 4) [self promptRouteGet];
        else if (indexPath.row == 5) [self promptDnsFlush];
        return;
    }

    if (indexPath.section == 1) {
        if (indexPath.row == 0) [self runLanScan];
        else if (indexPath.row == 1) [self promptPortScan];
        else if (indexPath.row == 2) [self runBonjourBrowse];
        return;
    }

    if (indexPath.section == 2) {
        if (indexPath.row == 0) {
            NSMutableString *out = [NSMutableString string];
            for (NSUInteger i = 0; i < MIN(self.routes.count, (NSUInteger)25); i++) {
                NSDictionary *r = self.routes[i];
                [out appendFormat:@"%@ -> %@ (%@)\n", r[@"dst"] ?: @"", r[@"gateway"] ?: @"", r[@"interface"] ?: @""];
            }
            [self showOutputTitle:AGL(@"IPv4 路由表", @"IPv4 Routing Table") body:out.length ? out : @"--"];
        } else if (indexPath.row == 1) {
            NSMutableString *out = [NSMutableString string];
            for (NSDictionary *n in self.neighbors) {
                [out appendFormat:@"%@  %@  (%@)\n", n[@"ip"] ?: @"", n[@"mac"] ?: @"", n[@"interface"] ?: @""];
            }
            [self showOutputTitle:AGL(@"ARP 邻居表", @"ARP Neighbors") body:out.length ? out : @"--"];
        } else if (indexPath.row == 2) {
            NSMutableString *out = [NSMutableString string];
            for (NSDictionary *l in self.staticDhcp) {
                [out appendFormat:@"%@ -> %@ (%@)\n", l[@"mac"] ?: @"", l[@"ip"] ?: @"", l[@"name"] ?: @""];
            }
            [self showOutputTitle:AGL(@"静态 DHCP 保留", @"Static DHCP Leases") body:out.length ? out : AGL(@"暂无记录", @"None")];
        } else if (indexPath.row == 3) {
            [self promptWoL];
        } else {
            [self promptAddStaticEntry];
        }
        return;
    }

    if (indexPath.section == 3 && indexPath.row == 1) {
        [self confirmFactoryReset];
    }
}

- (void)runWanEgress {
    [AGTheme showToast:AGL(@"正在检测公网出口与 NAT…", @"Probing WAN egress…") inView:self.view isError:NO];
    AGRpcAsync(@"network.egress", @{}, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        if (err) { [AGTheme showToast:err inView:self.view isError:YES]; return; }
        NSString *msg = [NSString stringWithFormat:@"IP: %@\nISP: %@ (%@)\nGeo: %@ %@ %@\nNAT: %@\nRTT: %@ ms",
                         r[@"public_ip"] ?: @"--", r[@"isp"] ?: @"--", r[@"asn"] ?: @"",
                         r[@"country"] ?: @"", r[@"region"] ?: @"", r[@"city"] ?: @"",
                         r[@"nat_type"] ?: @"--", r[@"elapsed_ms"] ?: @"--"];
        [self showOutputTitle:AGL(@"公网出口与 NAT", @"WAN Egress & NAT") body:msg];
    });
}

- (void)runProbeAll {
    [AGTheme showToast:AGL(@"正在并发探测所有出口…", @"Probing all uplinks…") inView:self.view isError:NO];
    AGRpcAsync(@"network.probe_all", @{ @"host": @"223.5.5.5", @"port": @443 }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        if (err) { [AGTheme showToast:err inView:self.view isError:YES]; return; }
        NSMutableString *out = [NSMutableString string];
        for (NSDictionary *item in (r[@"results"] ?: @[])) {
            BOOL ok = [item[@"reachable"] boolValue];
            [out appendFormat:@"%@: %@\n", item[@"interface"] ?: @"",
             ok ? [NSString stringWithFormat:@"%@ ms", item[@"rtt_ms"] ?: @"--"] : AGL(@"不可达", @"Failed")];
        }
        [self showOutputTitle:AGL(@"多出口探测结果", @"Multi-Uplink Probe") body:out.length ? out : @"--"];
    });
}

- (void)promptPing {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"ICMP Ping" message:nil preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"223.5.5.5 / 1.1.1.1"; tf.text = @"223.5.5.5"; }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = AGL(@"接口 (留空=默认，如 en0)", @"Interface (optional, e.g. en0)"); }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"开始", @"Run") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *host = ac.textFields[0].text ?: @"223.5.5.5";
        NSString *iface = ac.textFields[1].text ?: @"";
        NSMutableDictionary *p = [@{ @"host": host, @"count": @4 } mutableCopy];
        if (iface.length) p[@"interface"] = iface;
        [AGTheme showToast:@"Ping…" inView:self.view isError:NO];
        AGRpcAsync(@"network.ping", p, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            if (err) { [AGTheme showToast:err inView:self.view isError:YES]; return; }
            NSString *msg = [NSString stringWithFormat:@"Sent: %@  Recv: %@  Loss: %@%%\nMin / Avg / Max: %@ / %@ / %@ ms\nJitter: %@ ms",
                             r[@"sent"] ?: @0, r[@"received"] ?: @0, r[@"loss_pct"] ?: @0,
                             r[@"min_ms"] ?: @"--", r[@"avg_ms"] ?: @"--", r[@"max_ms"] ?: @"--", r[@"jitter_ms"] ?: @"--"];
            [self showOutputTitle:[NSString stringWithFormat:@"Ping %@", host] body:msg];
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptTraceroute {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Traceroute" message:nil preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"223.5.5.5"; tf.text = @"223.5.5.5"; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"开始", @"Run") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *host = ac.textFields.firstObject.text ?: @"223.5.5.5";
        [AGTheme showToast:@"Traceroute…" inView:self.view isError:NO];
        AGRpcAsync(@"network.traceroute", @{ @"host": host, @"max_hops": @15 }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            if (err) { [AGTheme showToast:err inView:self.view isError:YES]; return; }
            NSMutableString *out = [NSMutableString string];
            for (NSDictionary *h in (r[@"hops"] ?: @[])) {
                BOOL to = [h[@"timeout"] boolValue];
                [out appendFormat:@"%2@  %@\n", h[@"hop"], to ? @"*" : [NSString stringWithFormat:@"%@ (%@ ms)", h[@"ip"] ?: @"", h[@"rtt_ms"] ?: @"--"]];
            }
            [self showOutputTitle:[NSString stringWithFormat:@"Traceroute %@", host] body:out.length ? out : @"--"];
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptRouteGet {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"route get" message:nil preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"1.1.1.1"; tf.text = @"1.1.1.1"; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"查询", @"Lookup") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *dst = ac.textFields.firstObject.text ?: @"1.1.1.1";
        AGRpcAsync(@"network.route_get", @{ @"dst": dst }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            if (err) { [AGTheme showToast:err inView:self.view isError:YES]; return; }
            NSString *msg = [NSString stringWithFormat:@"Interface: %@\nGateway: %@\nFlags: %@",
                             r[@"interface"] ?: @"--", r[@"gateway"] ?: @"--", r[@"flags"] ?: @"--"];
            [self showOutputTitle:[NSString stringWithFormat:@"route get %@", dst] body:msg];
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptDnsFlush {
    NSArray *srvs = self.dnsInfo[@"servers"] ?: @[];
    NSString *msg = [NSString stringWithFormat:@"DNS: %@", srvs.count ? [srvs componentsJoinedByString:@", "] : @"--"];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"系统 DNS", @"System DNS") message:msg preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"刷新 mDNSResponder 缓存", @"Flush DNS Cache") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        AGRpcAsync(@"network.dns_flush", @{}, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            [AGTheme showToast:(err ?: AGL(@"DNS 缓存已刷新", @"DNS cache flushed")) inView:self.view isError:(err != nil)];
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"关闭", @"Close") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)runLanScan {
    [AGTheme showToast:AGL(@"正在扫描局域网主机…", @"Scanning LAN hosts…") inView:self.view isError:NO];
    AGRpcAsync(@"lan.scan", @{ @"timeout_ms": @1500 }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        if (err) { [AGTheme showToast:err inView:self.view isError:YES]; return; }
        NSMutableString *out = [NSMutableString stringWithFormat:@"%@ (%@ alive)\n\n", r[@"cidr"] ?: @"", r[@"alive_count"] ?: @0];
        for (NSDictionary *h in (r[@"hosts"] ?: @[])) {
            [out appendFormat:@"%@  %@  %@\n", h[@"ip"] ?: @"", h[@"mac"] ?: @"", h[@"hostname"] ?: @""];
        }
        [self showOutputTitle:AGL(@"局域网存活主机", @"LAN Alive Hosts") body:out];
    });
}

- (void)promptPortScan {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"TCP 端口扫描", @"TCP Port Scan") message:nil preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"192.168.1.1"; }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = AGL(@"端口 (留空=常用24端口)", @"Ports (empty=common 24)"); }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"扫描", @"Scan") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *host = ac.textFields[0].text ?: @"";
        if (host.length == 0) return;
        NSMutableDictionary *p = [@{ @"host": host, @"timeout_ms": @800 } mutableCopy];
        if (ac.textFields[1].text.length) p[@"ports"] = ac.textFields[1].text;
        [AGTheme showToast:AGL(@"扫描端口中…", @"Scanning ports…") inView:self.view isError:NO];
        AGRpcAsync(@"lan.ports", p, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            if (err) { [AGTheme showToast:err inView:self.view isError:YES]; return; }
            NSMutableString *out = [NSMutableString stringWithFormat:@"Open: %@ / Scanned: %@\n\n", r[@"open_count"] ?: @0, r[@"scanned_count"] ?: @0];
            for (NSDictionary *op in (r[@"open_ports"] ?: @[])) {
                [out appendFormat:@"%@/tcp  %@  (%@ ms)\n", op[@"port"], op[@"service"] ?: @"", op[@"rtt_ms"] ?: @"--"];
            }
            [self showOutputTitle:[NSString stringWithFormat:@"Ports · %@", host] body:out];
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)runBonjourBrowse {
    [AGTheme showToast:AGL(@"正在发现 Bonjour 服务…", @"Browsing Bonjour services…") inView:self.view isError:NO];
    AGRpcAsync(@"mdns.browse", @{ @"timeout_ms": @1500 }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        if (err) { [AGTheme showToast:err inView:self.view isError:YES]; return; }
        NSMutableString *out = [NSMutableString string];
        for (NSDictionary *s in (r[@"services"] ?: @[])) {
            [out appendFormat:@"%@ (%@)\n  %@:%@ [%@]\n", s[@"name"] ?: @"", s[@"type"] ?: @"", s[@"ipv4"] ?: @"", s[@"port"] ?: @"", s[@"interface"] ?: @""];
        }
        [self showOutputTitle:AGL(@"Bonjour / mDNS 服务", @"Bonjour Services") body:out.length ? out : AGL(@"未发现局域网服务", @"No services found")];
    });
}

- (void)promptWoL {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Wake-on-LAN" message:nil preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"aa:bb:cc:dd:ee:ff"; }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"en0 / bridge100"; tf.text = @"en0"; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"发送", @"Send") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *mac = ac.textFields[0].text ?: @"";
        NSString *iface = ac.textFields[1].text ?: @"en0";
        if (mac.length == 0) return;
        AGRpcAsync(@"network.wol", @{ @"mac": mac, @"interface": iface }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            [AGTheme showToast:(err ?: AGL(@"魔术包已发送", @"Magic packet sent")) inView:self.view isError:(err != nil)];
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptAddStaticEntry {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:AGL(@"添加静态记录", @"Add Static Entry") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:AGL(@"添加静态路由", @"Add Static Route") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"静态路由", @"Static Route") message:nil preferredStyle:UIAlertControllerStyleAlert];
        [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"10.8.0.0/16"; }];
        [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"192.168.1.1"; }];
        [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"en0"; tf.text = @"en0"; }];
        [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
        [ac addAction:[UIAlertAction actionWithTitle:AGL(@"添加", @"Add") style:UIAlertActionStyleDefault handler:^(UIAlertAction *b) {
            AGRpcAsync(@"route.static.add", @{ @"dst": ac.textFields[0].text ?: @"", @"gateway": ac.textFields[1].text ?: @"", @"interface": ac.textFields[2].text ?: @"" }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
                [AGTheme showToast:(err ?: AGL(@"静态路由已添加", @"Route added")) inView:self.view isError:(err != nil)];
                [self reloadTables];
            });
        }]];
        [self presentViewController:ac animated:YES completion:nil];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:AGL(@"添加静态 ARP", @"Add Static ARP") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"静态 ARP", @"Static ARP") message:nil preferredStyle:UIAlertControllerStyleAlert];
        [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"172.20.10.5"; }];
        [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"aa:bb:cc:dd:ee:ff"; }];
        [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"bridge100"; tf.text = @"bridge100"; }];
        [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
        [ac addAction:[UIAlertAction actionWithTitle:AGL(@"添加", @"Add") style:UIAlertActionStyleDefault handler:^(UIAlertAction *b) {
            AGRpcAsync(@"arp.static.add", @{ @"ip": ac.textFields[0].text ?: @"", @"mac": ac.textFields[1].text ?: @"", @"interface": ac.textFields[2].text ?: @"" }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
                [AGTheme showToast:(err ?: AGL(@"静态 ARP 已添加", @"ARP added")) inView:self.view isError:(err != nil)];
                [self reloadTables];
            });
        }]];
        [self presentViewController:ac animated:YES completion:nil];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)confirmFactoryReset {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"恢复出厂默认", @"Factory Reset")
                                                                message:AGL(@"将重置所有 AirGate 配置、清空 PF 规则并交还系统原生网络控制。", @"Reset all AirGate settings, clear PF anchors, and restore system defaults.")
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"确认重置", @"Reset") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        AGRpcAsync(@"system.reset", @{}, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            [AGTheme showToast:(err ?: AGL(@"已恢复默认", @"Reset complete")) inView:self.view isError:(err != nil)];
            [[AGAppDataStore shared] refreshAllWithCompletion:nil];
            [self reloadTables];
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end
