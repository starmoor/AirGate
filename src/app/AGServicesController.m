#import "AGServicesController.h"
#import "AGAdapterHelper.h"
#import "AGAppDataStore.h"
#import "AGAppTheme.h"
#import "AGRpcClient.h"

@interface AGServicesController ()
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
    self.title = AGL(@"网关服务与内核", @"Services & XNU");
    self.view.backgroundColor = [AGTheme canvasColor];
    self.tableView.backgroundColor = [AGTheme canvasColor];

    self.tuning = @{}; self.natpmp = @{}; self.upnp = @{}; self.subnetRouter = @{};
    self.usbWan = @{}; self.localDns = @{}; self.ipv6Gw = @{}; self.keepAlive = @{};

    UIRefreshControl *rc = [[UIRefreshControl alloc] init];
    [rc addTarget:self action:@selector(reloadAll) forControlEvents:UIControlEventValueChanged];
    self.refreshControl = rc;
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
            [self.tableView reloadData];
        });
    });
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 3;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return AGL(@"扩展网关服务", @"GATEWAY SERVICES");
    if (section == 1) return AGL(@"锁屏 Wi-Fi 保活", @"LOCK-SCREEN KEEP-ALIVE");
    return AGL(@"XNU 内核 TCP/IP 调优", @"XNU KERNEL TUNING");
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 7;
    if (section == 1) return 1;
    return 5;
}

- (UISwitch *)makeSwitchTag:(NSInteger)tag on:(BOOL)on {
    UISwitch *sw = [[UISwitch alloc] init];
    sw.tag = tag;
    sw.on = on;
    sw.onTintColor = [AGTheme accentEmerald];
    [sw addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
    return sw;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.backgroundColor = [AGTheme cardColor];
    cell.textLabel.font = [AGTheme fontBody:15.0 weight:UIFontWeightMedium];
    cell.detailTextLabel.font = [AGTheme fontMono:11.5 weight:UIFontWeightRegular];
    cell.detailTextLabel.textColor = [AGTheme textSecondary];

    if (indexPath.section == 0) {
        if (indexPath.row == 0) {
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = @"NAT-PMP / PCP (:5351)";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"Leases: %@ · Ext: %@", self.natpmp[@"active_leases"] ?: @0, self.natpmp[@"external_if"] ?: @"auto"];
            cell.accessoryView = [self makeSwitchTag:10 on:[self.natpmp[@"enabled"] boolValue]];
        } else if (indexPath.row == 1) {
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = @"UPnP IGD v1 (SSDP/SOAP)";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"Leases: %@ · Port: %@", self.upnp[@"lease_count"] ?: @0, self.upnp[@"http_port"] ?: @5352];
            cell.accessoryView = [self makeSwitchTag:11 on:[self.upnp[@"enabled"] boolValue]];
        } else if (indexPath.row == 2) {
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = AGL(@"VPN 入站子网路由", @"VPN Inbound Subnet Router");
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ → LAN", self.subnetRouter[@"inbound_if"] ?: @"auto"];
            cell.accessoryView = [self makeSwitchTag:12 on:[self.subnetRouter[@"enabled"] boolValue]];
        } else if (indexPath.row == 3) {
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = AGL(@"USB WAN 便携路由器", @"USB WAN Travel Router");
            cell.detailTextLabel.text = [NSString stringWithFormat:@"Mode: %@ · %@", self.usbWan[@"mode"] ?: @"nat", [self.usbWan[@"engaged"] boolValue] ? @"Engaged" : @"Standby"];
            cell.accessoryView = [self makeSwitchTag:13 on:[self.usbWan[@"enabled"] boolValue]];
        } else if (indexPath.row == 4) {
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = AGL(@"本地 .lan DNS 解析", @"Local .lan DNS Resolver");
            cell.detailTextLabel.text = [NSString stringWithFormat:@".%@ · %@ hosts · hits %@", self.localDns[@"domain"] ?: @"lan", self.localDns[@"host_count"] ?: @0, self.localDns[@"local_hits"] ?: @0];
            cell.accessoryView = [self makeSwitchTag:14 on:[self.localDns[@"enabled"] boolValue]];
        } else if (indexPath.row == 5) {
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.textLabel.text = AGL(@"管理 .lan 自定义主机记录", @"Manage .lan Static Hosts");
            cell.textLabel.textColor = [AGTheme accentBlue];
        } else {
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = AGL(@"IPv6 网关透传 (SLAAC / NDP)", @"IPv6 Gateway Passthrough");
            cell.detailTextLabel.text = [self.ipv6Gw[@"prefix"] length] ? self.ipv6Gw[@"prefix"] : AGL(@"自动追踪上游 /64 前缀", @"Auto upstream /64 prefix");
            cell.accessoryView = [self makeSwitchTag:15 on:[self.ipv6Gw[@"enabled"] boolValue]];
        }
        return cell;
    }

    if (indexPath.section == 1) {
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        NSString *mode = self.keepAlive[@"mode"] ?: @"off";
        cell.textLabel.text = AGL(@"锁屏 Wi-Fi 保活模式", @"Keep-Alive Mode");
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", mode, [self.keepAlive[@"active"] boolValue] ? @"Active" : @"Idle"];
        return cell;
    }

    // Section 2: XNU Tuning
    NSDictionary *cur = self.tuning[@"current"] ?: @{};
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    if (indexPath.row == 0) {
        cell.textLabel.text = AGL(@"自定义 IPv4 TTL (防热点限速)", @"Custom IPv4 TTL");
        cell.detailTextLabel.text = [NSString stringWithFormat:@"TTL = %@", cur[@"ip_ttl"] ?: @64];
    } else if (indexPath.row == 1) {
        cell.textLabel.text = AGL(@"网桥 MSS 扣减 (防分片)", @"Bridge MSS Clamp");
        cell.detailTextLabel.text = [NSString stringWithFormat:@"reduce = %@", cur[@"bridge_mss_reduce"] ?: @0];
    } else if (indexPath.row == 2) {
        cell.textLabel.text = @"TCP ECN (Out / In)";
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ / %@", cur[@"tcp_ecn_out"] ?: @0, cur[@"tcp_ecn_in"] ?: @0];
    } else if (indexPath.row == 3) {
        cell.textLabel.text = @"TCP Fast Open (TFO)";
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%@", cur[@"tcp_fastopen"] ?: @0];
    } else {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.accessoryType = UITableViewCellAccessoryNone;
        NSDictionary *st = self.tuning[@"telemetry"] ?: @{};
        cell.textLabel.text = AGL(@"内核转发状态", @"XNU Forwarding");
        cell.detailTextLabel.text = [NSString stringWithFormat:@"v4=%@  v6=%@  CUBIC=%@",
                                     st[@"ip_forwarding"] ?: @0, st[@"ip6_forwarding"] ?: @0, st[@"tcp_cubic_sockets"] ?: @0];
    }
    return cell;
}

- (void)switchChanged:(UISwitch *)sw {
    [AGTheme hapticLight];
    NSString *method = nil;
    NSDictionary *params = @{ @"enabled": @(sw.on) };
    if (sw.tag == 10) method = @"natpmp.set";
    else if (sw.tag == 11) method = @"upnp.set";
    else if (sw.tag == 12) method = @"subnet_router.set";
    else if (sw.tag == 13) method = @"usb_wan.set";
    else if (sw.tag == 14) method = @"local_dns.set";
    else if (sw.tag == 15) method = @"ipv6_gateway.set";
    if (!method) return;

    AGRpcAsync(method, params, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        if (err) {
            sw.on = !sw.on;
            [AGTheme showToast:err inView:self.view isError:YES];
        } else {
            [self reloadAll];
            [[AGAppDataStore shared] refreshAllWithCompletion:nil];
        }
    });
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0 && indexPath.row == 5) {
        [self promptAddLocalDnsHost];
    } else if (indexPath.section == 1) {
        [self promptKeepAliveMode];
    } else if (indexPath.section == 2) {
        if (indexPath.row == 0) [self promptTTL];
        else if (indexPath.row == 1) [self promptMss];
        else if (indexPath.row == 2) [self toggleEcn];
        else if (indexPath.row == 3) [self toggleTfo];
    }
}

- (void)promptAddLocalDnsHost {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"添加 .lan 主机记录", @"Add .lan Host") message:nil preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"nas"; }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"192.168.1.10"; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"保存", @"Save") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *h = ac.textFields[0].text ?: @"";
        NSString *ip = ac.textFields[1].text ?: @"";
        if (h.length == 0 || ip.length == 0) return;
        AGRpcAsync(@"local_dns.host_set", @{ @"host": h, @"ip": ip }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            [AGTheme showToast:(err ?: AGL(@"已添加主机记录", @"Host saved")) inView:self.view isError:(err != nil)];
            [self reloadAll];
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptKeepAliveMode {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"锁屏 Wi-Fi 保活", @"Lock-Screen Wi-Fi Keep-Alive") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray<NSArray<NSString *> *> *opts = @[
        @[@"off",     AGL(@"关闭 (跟随系统)", @"Off (Follow System)")],
        @[@"hotspot", AGL(@"仅热点开启时保活", @"Active Only While Hotspot On")],
        @[@"always",  AGL(@"始终保持 Wi-Fi 活跃", @"Always Keep Wi-Fi Awake")],
    ];
    for (NSArray *o in opts) {
        [ac addAction:[UIAlertAction actionWithTitle:o[1] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            AGRpcAsync(@"wifi.keepalive.set", @{ @"mode": o[0] }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
                [AGTheme showToast:(err ?: AGL(@"保活模式已更新", @"Keep-alive updated")) inView:self.view isError:(err != nil)];
                [self reloadAll];
            });
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptTTL {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"IPv4 TTL" message:AGL(@"0 = 恢复默认，65 常用于规避运营商热点检测", @"0 = System Default, 65 for tethering TTL") preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.keyboardType = UIKeyboardTypeNumberPad; tf.placeholder = @"65"; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"应用", @"Apply") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSInteger ttl = [ac.textFields.firstObject.text integerValue];
        AGRpcAsync(@"gateway.set_tuning", @{ @"ip_ttl": @(ttl) }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadAll]; });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptMss {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Bridge MSS Reduce" message:AGL(@"-1 = 系统默认，常见值 40 / 80", @"-1 = Default, e.g. 40 / 80") preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation; tf.placeholder = @"40"; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"应用", @"Apply") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSInteger v = [ac.textFields.firstObject.text integerValue];
        AGRpcAsync(@"gateway.set_tuning", @{ @"bridge_mss_reduce": @(v) }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadAll]; });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)toggleEcn {
    NSInteger cur = [self.tuning[@"current"][@"tcp_ecn_out"] integerValue];
    NSInteger next = (cur == 1) ? 0 : 1;
    AGRpcAsync(@"gateway.set_tuning", @{ @"tcp_ecn_out": @(next), @"tcp_ecn_in": @(next) }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadAll]; });
}

- (void)toggleTfo {
    NSInteger cur = [self.tuning[@"current"][@"tcp_fastopen"] integerValue];
    NSInteger next = (cur == 3) ? 0 : 3;
    AGRpcAsync(@"gateway.set_tuning", @{ @"tcp_fastopen": @(next) }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadAll]; });
}

@end
