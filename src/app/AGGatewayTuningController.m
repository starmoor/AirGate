#import "AGGatewayTuningController.h"
#import "AGAdapterHelper.h"
#import "AGRpcClient.h"

typedef NS_ENUM(NSInteger, AGTuningSection) {
    AGTuningSectionServices = 0,
    AGTuningSectionKnobs,
    AGTuningSectionStats,
    AGTuningSectionReset,
    AGTuningSectionCount
};

@implementation AGGatewayTuningController {
    NSDictionary *_snap;
    NSDictionary *_natpmp;
    NSDictionary *_upnp;
    NSDictionary *_subnetRouter;
    NSDictionary *_usbWan;
    NSDictionary *_localDns;
    NSDictionary *_ipv6Gw;
    NSDictionary *_wifiKeepAlive;
}

- (instancetype)init {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        self.title = AGL(@"内核网关调优", @"Kernel Gateway Tuning");
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(refreshData) forControlEvents:UIControlEventValueChanged];
    [self refreshData];
}

- (void)refreshData {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *res = AGRpcCall(@"gateway.tuning", @{}, nil)[@"result"];
        NSDictionary *np  = AGRpcCall(@"natpmp.status", @{}, nil)[@"result"];
        NSDictionary *up  = AGRpcCall(@"upnp.status", @{}, nil)[@"result"];
        NSDictionary *sr  = AGRpcCall(@"subnet_router.status", @{}, nil)[@"result"];
        NSDictionary *uw  = AGRpcCall(@"usb_wan.status", @{}, nil)[@"result"];
        NSDictionary *ld  = AGRpcCall(@"local_dns.status", @{}, nil)[@"result"];
        NSDictionary *v6  = AGRpcCall(@"ipv6_gateway.status", @{}, nil)[@"result"];
        NSDictionary *ka  = AGRpcCall(@"wifi.keepalive.status", @{}, nil)[@"result"];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_snap = res ?: @{};
            self->_natpmp = np ?: @{};
            self->_upnp = up ?: @{};
            self->_subnetRouter = sr ?: @{};
            self->_usbWan = uw ?: @{};
            self->_localDns = ld ?: @{};
            self->_ipv6Gw = v6 ?: @{};
            self->_wifiKeepAlive = ka ?: @{};
            [self.refreshControl endRefreshing];
            [self.tableView reloadData];
        });
    });
}

- (void)applyPatch:(NSDictionary *)patch {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *resp = AGRpcCall(@"gateway.set_tuning", patch, nil);
        NSDictionary *res = resp[@"result"];
        NSString *errMsg = resp[@"error"][@"message"];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (errMsg.length > 0) {
                UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"设置失败", @"Failed")
                                                                            message:errMsg
                                                                     preferredStyle:UIAlertControllerStyleAlert];
                [ac addAction:[UIAlertAction actionWithTitle:AGL(@"确定", @"OK") style:UIAlertActionStyleDefault handler:nil]];
                [self presentViewController:ac animated:YES completion:nil];
            } else if (res) {
                self->_snap = res;
                [self.tableView reloadData];
            }
        });
    });
}

- (NSString *)ecnLabel:(NSInteger)v {
    if (v == 0) return AGL(@"关闭 (0)", @"Off (0)");
    if (v == 1) return AGL(@"强制启用 (1)", @"Force On (1)");
    if (v == 2) return AGL(@"自动协商 (2)", @"Opportunistic (2)");
    return [NSString stringWithFormat:@"%ld", (long)v];
}

- (NSString *)tfoLabel:(NSInteger)v {
    if (v == 0) return AGL(@"关闭 (0)", @"Off (0)");
    if (v == 1) return AGL(@"仅客户端 (1)", @"Client (1)");
    if (v == 2) return AGL(@"仅服务端 (2)", @"Server (2)");
    if (v == 3) return AGL(@"双向启用 (3)", @"Client+Server (3)");
    return [NSString stringWithFormat:@"%ld", (long)v];
}

#pragma mark - Table Data Source

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return AGTuningSectionCount;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case AGTuningSectionServices: return AGL(@"边缘网关服务", @"Edge Gateway Services");
        case AGTuningSectionKnobs: return AGL(@"XNU 内核转发与 TCP 参数", @"XNU Kernel TCP/IP Parameters");
        case AGTuningSectionStats: return AGL(@"内核协议栈实时状态", @"XNU Stack Telemetry");
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == AGTuningSectionServices) {
        return AGL(@"按需开启：NAT-PMP/PCP、UPnP IGD、VPN 入站子网路由、USB 便携路由、本地域名解析、IPv6 透传。",
                   @"Opt-in gateway services: NAT-PMP/PCP, UPnP IGD, VPN subnet router, USB travel router, local DNS, IPv6 passthrough.");
    }
    if (section == AGTuningSectionKnobs) {
        return AGL(@"直接读写 XNU 内核 sysctl，重启 daemon 或恢复默认设置时自动还原系统初始值。",
                   @"Reads and writes XNU kernel sysctls directly; original system defaults are restored on reset.");
    }
    return nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case AGTuningSectionServices: return 7;
        case AGTuningSectionKnobs: return 7;
        case AGTuningSectionStats: return 4;
        case AGTuningSectionReset: return 1;
        default: return 0;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *cur = _snap[@"current"] ?: @{};
    NSDictionary *cfg = _snap[@"config"] ?: @{};
    NSDictionary *st  = _snap[@"stack_stats"] ?: @{};

    if (indexPath.section == AGTuningSectionReset) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.textLabel.text = AGL(@"恢复内核默认参数", @"Restore Kernel Defaults");
        cell.textLabel.textColor = [UIColor systemRedColor];
        cell.textLabel.textAlignment = NSTextAlignmentCenter;
        return cell;
    }

    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];

    if (indexPath.section == AGTuningSectionServices) {
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        if (indexPath.row == 0) {
            cell.textLabel.text = @"NAT-PMP / PCP";
            BOOL on = [_natpmp[@"enabled"] boolValue];
            NSInteger leases = [_natpmp[@"active_leases"] integerValue];
            cell.detailTextLabel.text = on
                ? [NSString stringWithFormat:AGL(@"运行中 · %ld 条映射", @"ON · %ld leases"), (long)leases]
                : AGL(@"已关闭", @"Off");
            if (on) cell.detailTextLabel.textColor = [UIColor systemGreenColor];
        } else if (indexPath.row == 1) {
            cell.textLabel.text = AGL(@"VPN 入站子网路由", @"VPN Subnet Router");
            BOOL on = [_subnetRouter[@"enabled"] boolValue];
            NSString *inIf = [_subnetRouter[@"inbound_if"] length] ? _subnetRouter[@"inbound_if"] : (_subnetRouter[@"configured_inbound_if"] ?: @"auto");
            NSInteger routes = [_subnetRouter[@"active_routes"] integerValue];
            cell.detailTextLabel.text = on
                ? [NSString stringWithFormat:@"%@ · %ld %@", inIf, (long)routes, AGL(@"条", @"routes")]
                : AGL(@"已关闭", @"Off");
            if (on) cell.detailTextLabel.textColor = [UIColor systemGreenColor];
        } else if (indexPath.row == 2) {
            cell.textLabel.text = AGL(@"USB 有线便携路由", @"USB Wired Travel Router");
            BOOL on = [_usbWan[@"enabled"] boolValue];
            BOOL eng = [_usbWan[@"engaged"] boolValue];
            NSString *mode = [_usbWan[@"mode"] isEqualToString:@"bridge"] ? @"L2" : @"NAT";
            if (eng) {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", _usbWan[@"usb_iface"] ?: @"USB", mode];
                cell.detailTextLabel.textColor = [UIColor systemGreenColor];
            } else {
                cell.detailTextLabel.text = on
                    ? [NSString stringWithFormat:AGL(@"待命 (%@)", @"Armed (%@)"), mode]
                    : AGL(@"已关闭", @"Off");
            }
        } else if (indexPath.row == 3) {
            cell.textLabel.text = AGL(@"本地域名解析 (.lan)", @"Local LAN DNS (.lan)");
            BOOL on = [_localDns[@"enabled"] boolValue];
            NSInteger cnt = [_localDns[@"host_count"] integerValue];
            cell.detailTextLabel.text = on
                ? [NSString stringWithFormat:@".%@ · %ld %@", _localDns[@"domain"] ?: @"lan", (long)cnt, AGL(@"条", @"hosts")]
                : AGL(@"已关闭", @"Off");
            if (on) cell.detailTextLabel.textColor = [UIColor systemGreenColor];
        } else if (indexPath.row == 4) {
            cell.textLabel.text = AGL(@"IPv6 网关透传", @"IPv6 Gateway Passthrough");
            BOOL on = [_ipv6Gw[@"enabled"] boolValue];
            BOOL act = [_ipv6Gw[@"active"] boolValue];
            if (act) {
                cell.detailTextLabel.text = [_ipv6Gw[@"prefix"] length] ? _ipv6Gw[@"prefix"] : @"Active";
                cell.detailTextLabel.textColor = [UIColor systemGreenColor];
            } else {
                cell.detailTextLabel.text = on ? AGL(@"等待 IPv6 前缀", @"Waiting Prefix") : AGL(@"已关闭", @"Off");
            }
        } else if (indexPath.row == 5) {
            cell.textLabel.text = @"UPnP IGD";
            BOOL on = [_upnp[@"enabled"] boolValue];
            NSInteger leases = [_upnp[@"lease_count"] integerValue];
            cell.detailTextLabel.text = on
                ? [NSString stringWithFormat:AGL(@"运行中 · %ld 条映射", @"ON · %ld leases"), (long)leases]
                : AGL(@"已关闭", @"Off");
            if (on) cell.detailTextLabel.textColor = [UIColor systemGreenColor];
        } else {
            cell.textLabel.text = AGL(@"锁屏 Wi-Fi 保活", @"Lock-Screen Wi-Fi Keep-Alive");
            NSString *mode = _wifiKeepAlive[@"mode"] ?: @"off";
            BOOL act = [_wifiKeepAlive[@"active"] boolValue];
            if ([mode isEqualToString:@"always"]) {
                cell.detailTextLabel.text = act ? AGL(@"始终保活 · 生效中", @"Always · Active") : AGL(@"始终保活", @"Always");
            } else if ([mode isEqualToString:@"hotspot"]) {
                cell.detailTextLabel.text = act ? AGL(@"热点时保活 · 生效中", @"Hotspot · Active") : AGL(@"热点时保活 · 待命", @"Hotspot · Armed");
            } else {
                cell.detailTextLabel.text = AGL(@"跟随系统", @"Follow System");
            }
            if (act) cell.detailTextLabel.textColor = [UIColor systemGreenColor];
        }
        return cell;
    }

    if (indexPath.section == AGTuningSectionKnobs) {
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        if (indexPath.row == 0) {
            cell.textLabel.text = AGL(@"IPv4 默认 TTL", @"IPv4 Default TTL");
            BOOL isDef = [cfg[@"ip_ttl"] integerValue] == 0;
            cell.detailTextLabel.text = isDef
                ? [NSString stringWithFormat:@"%@ (%@)", cur[@"ip_ttl"] ?: @64, AGL(@"默认", @"Default")]
                : [NSString stringWithFormat:@"%@", cur[@"ip_ttl"] ?: @64];
        } else if (indexPath.row == 1) {
            cell.textLabel.text = AGL(@"网桥 MSS 缩减", @"Bridge MSS Reduction");
            BOOL isDef = [cfg[@"bridge_mss_reduce"] integerValue] < 0;
            cell.detailTextLabel.text = isDef
                ? [NSString stringWithFormat:@"%@ B (%@)", cur[@"bridge_mss_reduce"] ?: @110, AGL(@"默认", @"Default")]
                : [NSString stringWithFormat:@"%@ B", cur[@"bridge_mss_reduce"] ?: @110];
        } else if (indexPath.row == 2) {
            cell.textLabel.text = AGL(@"TCP ECN 出站", @"TCP ECN Outbound");
            cell.detailTextLabel.text = [self ecnLabel:[cur[@"tcp_ecn_out"] integerValue]];
        } else if (indexPath.row == 3) {
            cell.textLabel.text = AGL(@"TCP ECN 入站", @"TCP ECN Inbound");
            cell.detailTextLabel.text = [self ecnLabel:[cur[@"tcp_ecn_in"] integerValue]];
        } else if (indexPath.row == 4) {
            cell.textLabel.text = @"TCP Fast Open";
            cell.detailTextLabel.text = [self tfoLabel:[cur[@"tcp_fastopen"] integerValue]];
        } else if (indexPath.row == 5) {
            cell.textLabel.text = AGL(@"TCP 接收缓冲上限", @"TCP Auto RcvBuf Max");
            cell.detailTextLabel.text = AGFormatBytes([cur[@"tcp_autorcvbufmax"] unsignedLongLongValue]);
        } else {
            cell.textLabel.text = AGL(@"TCP 发送缓冲上限", @"TCP Auto SndBuf Max");
            cell.detailTextLabel.text = AGFormatBytes([cur[@"tcp_autosndbufmax"] unsignedLongLongValue]);
        }
        return cell;
    }

    // AGTuningSectionStats
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    if (indexPath.row == 0) {
        cell.textLabel.text = AGL(@"内核路由转发", @"Kernel Forwarding");
        cell.detailTextLabel.text = [NSString stringWithFormat:@"IPv4 %@ · IPv6 %@",
                                     [st[@"ip_forwarding"] boolValue] ? @"ON" : @"OFF",
                                     [st[@"ip6_forwarding"] boolValue] ? @"ON" : @"OFF"];
    } else if (indexPath.row == 1) {
        cell.textLabel.text = AGL(@"TCP 拥塞算法连接数", @"TCP CC Sockets");
        cell.detailTextLabel.text = [NSString stringWithFormat:@"CUBIC %@ · NewReno %@",
                                     st[@"tcp_cubic_sockets"] ?: @0,
                                     st[@"tcp_newreno_sockets"] ?: @0];
    } else if (indexPath.row == 2) {
        cell.textLabel.text = @"LEDBAT++ / rLEDBAT";
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ / %@",
                                     [st[@"tcp_ledbat_plus_plus"] boolValue] ? @"ON" : @"OFF",
                                     [st[@"tcp_rledbat"] boolValue] ? @"ON" : @"OFF"];
    } else {
        cell.textLabel.text = @"kern.ipc.maxsockbuf";
        cell.detailTextLabel.text = AGFormatBytes([st[@"maxsockbuf"] unsignedLongLongValue]);
    }
    return cell;
}

#pragma mark - Selection

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == AGTuningSectionReset) {
        [self applyPatch:@{
            @"ip_ttl": @0,
            @"bridge_mss_reduce": @(-1),
            @"tcp_ecn_out": @(-1),
            @"tcp_ecn_in": @(-1),
            @"tcp_fastopen": @(-1),
            @"tcp_autorcvbufmax": @0,
            @"tcp_autosndbufmax": @0
        }];
        return;
    }
    if (indexPath.section == AGTuningSectionServices) {
        if (indexPath.row == 0) [self presentNatPmpSheet];
        else if (indexPath.row == 1) [self presentSubnetRouterSheet];
        else if (indexPath.row == 2) [self presentUsbWanSheet];
        else if (indexPath.row == 3) [self presentLocalDnsSheet];
        else if (indexPath.row == 4) [self presentIpv6GwSheet];
        else if (indexPath.row == 5) [self presentUpnpSheet];
        else [self presentWifiKeepAliveSheet];
        return;
    }
    if (indexPath.section != AGTuningSectionKnobs) return;

    if (indexPath.row == 0) [self presentTTLPicker];
    else if (indexPath.row == 1) [self presentMSSPicker];
    else if (indexPath.row == 2) [self presentECNPickerForKey:@"tcp_ecn_out" title:AGL(@"TCP ECN 出站", @"TCP ECN Outbound")];
    else if (indexPath.row == 3) [self presentECNPickerForKey:@"tcp_ecn_in" title:AGL(@"TCP ECN 入站", @"TCP ECN Inbound")];
    else if (indexPath.row == 4) [self presentTFOPicker];
    else if (indexPath.row == 5) [self presentBufPickerForKey:@"tcp_autorcvbufmax" title:AGL(@"TCP 接收缓冲上限", @"TCP Auto RcvBuf Max")];
    else [self presentBufPickerForKey:@"tcp_autosndbufmax" title:AGL(@"TCP 发送缓冲上限", @"TCP Auto SndBuf Max")];
}

- (void)presentTTLPicker {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"IPv4 默认 TTL", @"IPv4 Default TTL")
                                                                message:AGL(@"对应 net.inet.ip.ttl，设为 65 可使本机发包 TTL 区别于默认 64。", @"Maps to net.inet.ip.ttl.")
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray *opts = @[
        @[AGL(@"系统默认 (64)", @"System Default (64)"), @0],
        @[@"65", @65],
        @[@"128", @128]
    ];
    for (NSArray *o in opts) {
        [ac addAction:[UIAlertAction actionWithTitle:o[0] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [self applyPatch:@{ @"ip_ttl": o[1] }];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"自定义数值...", @"Custom...") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self promptIntForKey:@"ip_ttl" title:@"IPv4 TTL (1–255)" placeholder:@"65"];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentMSSPicker {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"网桥 MSS 缩减", @"Bridge MSS Reduction")
                                                                message:AGL(@"对应 net.link.bridge.tso_reduce_mss_forwarding，跨 VPN/隧道转发卡顿时可调大此值。", @"Maps to net.link.bridge.tso_reduce_mss_forwarding.")
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray *opts = @[
        @[AGL(@"系统默认 (110 B)", @"System Default (110 B)"), @(-1)],
        @[@"0 B", @0],
        @[@"80 B", @80],
        @[@"140 B", @140],
        @[@"220 B", @220]
    ];
    for (NSArray *o in opts) {
        [ac addAction:[UIAlertAction actionWithTitle:o[0] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [self applyPatch:@{ @"bridge_mss_reduce": o[1] }];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"自定义数值...", @"Custom...") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self promptIntForKey:@"bridge_mss_reduce" title:@"Bridge MSS Reduce (0–512)" placeholder:@"140"];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentECNPickerForKey:(NSString *)key title:(NSString *)title {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray *opts = @[
        @[AGL(@"系统默认", @"System Default"), @(-1)],
        @[AGL(@"关闭 (0)", @"Off (0)"), @0],
        @[AGL(@"强制启用 (1)", @"Force On (1)"), @1],
        @[AGL(@"自动协商 (2)", @"Opportunistic (2)"), @2]
    ];
    for (NSArray *o in opts) {
        [ac addAction:[UIAlertAction actionWithTitle:o[0] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [self applyPatch:@{ key: o[1] }];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentTFOPicker {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"TCP Fast Open" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray *opts = @[
        @[AGL(@"系统默认", @"System Default"), @(-1)],
        @[AGL(@"关闭 (0)", @"Off (0)"), @0],
        @[AGL(@"仅客户端 (1)", @"Client Only (1)"), @1],
        @[AGL(@"仅服务端 (2)", @"Server Only (2)"), @2],
        @[AGL(@"双向启用 (3)", @"Client + Server (3)"), @3]
    ];
    for (NSArray *o in opts) {
        [ac addAction:[UIAlertAction actionWithTitle:o[0] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [self applyPatch:@{ @"tcp_fastopen": o[1] }];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentBufPickerForKey:(NSString *)key title:(NSString *)title {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray *opts = @[
        @[AGL(@"系统默认 (4 MB)", @"System Default (4 MB)"), @0],
        @[@"2 MB", @(2 * 1024 * 1024)],
        @[@"4 MB", @(4 * 1024 * 1024)],
        @[@"8 MB", @(8 * 1024 * 1024)],
        @[@"16 MB", @(16 * 1024 * 1024)]
    ];
    for (NSArray *o in opts) {
        [ac addAction:[UIAlertAction actionWithTitle:o[0] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [self applyPatch:@{ key: o[1] }];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptIntForKey:(NSString *)key title:(NSString *)title placeholder:(NSString *)ph {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = ph;
        tf.keyboardType = UIKeyboardTypeNumberPad;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"应用", @"Apply") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *txt = ac.textFields.firstObject.text ?: @"";
        if (txt.length > 0) {
            [self applyPatch:@{ key: @(txt.integerValue) }];
        }
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)callServiceRpc:(NSString *)method params:(NSDictionary *)params {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        AGRpcCall(method, params, nil);
        [self refreshData];
    });
}

- (void)presentNatPmpSheet {
    BOOL on = [_natpmp[@"enabled"] boolValue];
    NSArray *leases = [_natpmp[@"leases"] isKindOfClass:[NSArray class]] ? _natpmp[@"leases"] : @[];
    NSString *msg = [NSString stringWithFormat:@"UDP :5351 · %@ (%@) · %lu %@",
                     _natpmp[@"external_if"] ?: @"auto",
                     _natpmp[@"external_ip"] ?: @"-",
                     (unsigned long)leases.count,
                     AGL(@"条动态映射", @"active leases")];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"NAT-PMP / PCP"
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:(on ? AGL(@"关闭服务", @"Disable") : AGL(@"开启服务", @"Enable"))
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        [self callServiceRpc:@"natpmp.set" params:@{ @"enabled": @(!on) }];
    }]];
    if (leases.count > 0) {
        [ac addAction:[UIAlertAction actionWithTitle:AGL(@"清空动态映射", @"Clear Dynamic Leases")
                                               style:UIAlertActionStyleDestructive
                                             handler:^(UIAlertAction *a) {
            [self callServiceRpc:@"natpmp.clear" params:@{}];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentSubnetRouterSheet {
    BOOL on = [_subnetRouter[@"enabled"] boolValue];
    BOOL masq = !_subnetRouter[@"masquerade"] || [_subnetRouter[@"masquerade"] boolValue];
    NSString *msg = [NSString stringWithFormat:@"Inbound: %@ · Masquerade: %@ · ip.forwarding=%@",
                     [_subnetRouter[@"inbound_if"] length] ? _subnetRouter[@"inbound_if"] : (_subnetRouter[@"configured_inbound_if"] ?: @"auto"),
                     masq ? @"ON" : @"OFF",
                     [_subnetRouter[@"ip_forwarding"] boolValue] ? @"1" : @"0"];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"VPN 入站子网路由", @"VPN Subnet Router")
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:(on ? AGL(@"关闭子网路由", @"Disable") : AGL(@"开启子网路由", @"Enable"))
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        [self callServiceRpc:@"subnet_router.set" params:@{ @"enabled": @(!on) }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"目标网段：仅 Wi-Fi (en0)", @"Target: Wi-Fi LAN (en0)")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        [self callServiceRpc:@"subnet_router.set" params:@{ @"targets": @[@"en0"] }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"目标网段：Wi-Fi + 热点 (en0, bridge100)", @"Target: en0 + bridge100")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        [self callServiceRpc:@"subnet_router.set" params:@{ @"targets": @[@"en0", @"bridge100"] }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:(masq ? AGL(@"关闭源地址伪装 (NAT)", @"Disable Masquerade") : AGL(@"开启源地址伪装 (NAT)", @"Enable Masquerade"))
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        [self callServiceRpc:@"subnet_router.set" params:@{ @"masquerade": @(!masq) }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentUsbWanSheet {
    BOOL on = [_usbWan[@"enabled"] boolValue];
    BOOL isBridge = [_usbWan[@"mode"] isEqualToString:@"bridge"];
    BOOL autoHs = !_usbWan[@"auto_hotspot"] || [_usbWan[@"auto_hotspot"] boolValue];
    NSString *msg = [NSString stringWithFormat:AGL(@"插入 USB 网卡自动切为上联。模式: %@ · 自动开热点: %@", @"Auto-takeover USB Ethernet as WAN. Mode: %@ · Auto-Hotspot: %@"),
                     isBridge ? @"L2 Bridge" : @"NAT", autoHs ? @"ON" : @"OFF"];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"USB 有线便携路由", @"USB Wired Travel Router")
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:(on ? AGL(@"关闭自动接管", @"Disable") : AGL(@"开启自动接管", @"Enable"))
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        [self callServiceRpc:@"usb_wan.set" params:@{ @"enabled": @(!on) }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"NAT 路由模式", @"NAT Router Mode")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        [self callServiceRpc:@"usb_wan.set" params:@{ @"mode": @"nat" }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"L2 透明桥接模式", @"L2 Transparent Bridge")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        [self callServiceRpc:@"usb_wan.set" params:@{ @"mode": @"bridge" }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:(autoHs ? AGL(@"关闭插线自动开热点", @"Disable Auto-Hotspot") : AGL(@"开启插线自动开热点", @"Enable Auto-Hotspot"))
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        [self callServiceRpc:@"usb_wan.set" params:@{ @"auto_hotspot": @(!autoHs) }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentLocalDnsSheet {
    BOOL on = [_localDns[@"enabled"] boolValue];
    NSString *dom = _localDns[@"domain"] ?: @"lan";
    NSString *up = _localDns[@"upstream"] ?: @"223.5.5.5";
    NSString *msg = [NSString stringWithFormat:AGL(@"后缀: .%@ · 上游: %@ · 命中: %@ 次", @"Domain: .%@ · Upstream: %@ · Local hits: %@"),
                     dom, up, _localDns[@"local_hits"] ?: @0];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"本地域名解析", @"Local LAN DNS")
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:(on ? AGL(@"关闭本地 DNS", @"Disable") : AGL(@"开启本地 DNS", @"Enable"))
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        [self callServiceRpc:@"local_dns.set" params:@{ @"enabled": @(!on) }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"添加主机记录...", @"Add Host Record...")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        UIAlertController *p = [UIAlertController alertControllerWithTitle:AGL(@"添加本地域名记录", @"Add Local DNS Record")
                                                                   message:AGL(@"例如 nas -> 192.168.2.10", @"e.g. nas -> 192.168.2.10")
                                                            preferredStyle:UIAlertControllerStyleAlert];
        [p addTextFieldWithConfigurationHandler:^(UITextField *tf) {
            tf.placeholder = @"hostname (e.g. nas)";
            tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        }];
        [p addTextFieldWithConfigurationHandler:^(UITextField *tf) {
            tf.placeholder = @"IPv4 / IPv6";
            tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
        }];
        [p addAction:[UIAlertAction actionWithTitle:AGL(@"保存", @"Save") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a2) {
            NSString *h = p.textFields[0].text ?: @"";
            NSString *ip = p.textFields[1].text ?: @"";
            if (h.length && ip.length) {
                [self callServiceRpc:@"local_dns.host_set" params:@{ @"host": h, @"ip": ip }];
            }
        }]];
        [p addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:p animated:YES completion:nil];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentIpv6GwSheet {
    BOOL on = [_ipv6Gw[@"enabled"] boolValue];
    NSString *prefix = [_ipv6Gw[@"prefix"] length] ? _ipv6Gw[@"prefix"] : AGL(@"无公网前缀", @"No global prefix");
    NSString *msg = [NSString stringWithFormat:AGL(@"前缀: %@ · RA: %@ · NDP 代理: %@", @"Prefix: %@ · RA: %@ · NDP Proxied: %@"),
                     prefix, _ipv6Gw[@"ra_sent"] ?: @0, _ipv6Gw[@"ndp_proxied"] ?: @0];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"IPv6 网关透传", @"IPv6 Gateway Passthrough")
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:(on ? AGL(@"关闭 IPv6 透传", @"Disable") : AGL(@"开启 IPv6 透传", @"Enable"))
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        [self callServiceRpc:@"ipv6_gateway.set" params:@{ @"enabled": @(!on) }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"上游：自动探测 (auto)", @"Upstream: auto")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        [self callServiceRpc:@"ipv6_gateway.set" params:@{ @"upstream_if": @"auto" }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"上游：仅 Wi-Fi (en0)", @"Upstream: en0")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        [self callServiceRpc:@"ipv6_gateway.set" params:@{ @"upstream_if": @"en0" }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"上游：仅蜂窝 (pdp_ip0)", @"Upstream: pdp_ip0")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        [self callServiceRpc:@"ipv6_gateway.set" params:@{ @"upstream_if": @"pdp_ip0" }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentUpnpSheet {
    BOOL on = [_upnp[@"enabled"] boolValue];
    NSInteger leases = [_upnp[@"lease_count"] integerValue];
    NSString *msg = [NSString stringWithFormat:@"SSDP :1900 · HTTP :%@ · %ld %@\nSSDP: %@ · SOAP: %@",
                     _upnp[@"http_port"] ?: @5352, (long)leases, AGL(@"条映射", @"leases"),
                     _upnp[@"ssdp_replies"] ?: @0, _upnp[@"soap_requests"] ?: @0];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"UPnP IGD"
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:(on ? AGL(@"关闭 UPnP IGD", @"Disable UPnP IGD") : AGL(@"开启 UPnP IGD", @"Enable UPnP IGD"))
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        [self callServiceRpc:@"upnp.set" params:@{ @"enabled": @(!on) }];
    }]];
    if (leases > 0) {
        [ac addAction:[UIAlertAction actionWithTitle:AGL(@"清空当前映射", @"Clear Active Leases")
                                               style:UIAlertActionStyleDestructive
                                             handler:^(UIAlertAction *a) {
            [self callServiceRpc:@"upnp.clear" params:@{}];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentWifiKeepAliveSheet {
    BOOL act = [_wifiKeepAlive[@"active"] boolValue];
    BOOL sysA = [_wifiKeepAlive[@"sys_assertion_active"] boolValue];
    BOOL wow = [_wifiKeepAlive[@"wow_enabled"] boolValue];
    NSString *msg = [NSString stringWithFormat:AGL(@"状态: %@ · 系统防休眠: %@ · WoW: %@\n低电量守卫触发时自动释放。",
                                                   @"Active: %@ · Sleep Assert: %@ · WoW: %@\nAuto-releases on PowerGuard."),
                     act ? @"ON" : @"OFF", sysA ? @"ON" : @"OFF", wow ? @"ON" : @"OFF"];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"锁屏 Wi-Fi 保活", @"Lock-Screen Wi-Fi Keep-Alive")
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"跟随系统（关闭）", @"Follow System (Off)")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        [self callServiceRpc:@"wifi.keepalive.set" params:@{ @"mode": @"off" }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"仅热点活跃时保活", @"Only While Hotspot Active")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        [self callServiceRpc:@"wifi.keepalive.set" params:@{ @"mode": @"hotspot" }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"始终保活（纯 Wi-Fi 网关 / SSH）", @"Always Keep Alive")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        [self callServiceRpc:@"wifi.keepalive.set" params:@{ @"mode": @"always" }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end
