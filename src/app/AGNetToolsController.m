#import "AGNetToolsController.h"
#import "AGAdapterHelper.h"
#import "AGRpcClient.h"

typedef NS_ENUM(NSInteger, AGToolsSection) {
    AGToolsSectionProbe = 0,
    AGToolsSectionClassicTools,
    AGToolsSectionDnsRoute,
    AGToolsSectionStaticRoutes,
    AGToolsSectionStaticArp,
    AGToolsSectionStaticDhcp,
    AGToolsSectionNeighbors,
    AGToolsSectionRoutes,
    AGToolsSectionCount
};

@implementation AGNetToolsController {
    NSArray<NSDictionary *> *_probes;
    NSDictionary *_dns;
    NSArray<NSDictionary *> *_staticRoutes;
    NSArray<NSDictionary *> *_staticArp;
    NSArray<NSDictionary *> *_staticDhcp;
    NSArray<NSDictionary *> *_neighbors;
    NSArray<NSDictionary *> *_routes;
    BOOL _probing;
    BOOL _showAllRoutes;
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = AGL(@"网络诊断工具箱", @"Network Diagnostics");
    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(reloadAll) forControlEvents:UIControlEventValueChanged];
    [self reloadAll];
}

- (void)reloadAll {
    _probing = YES;
    [self.tableView reloadData];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *dns = AGRpcCall(@"network.dns", @{}, nil)[@"result"];
        NSArray *sr = AGRpcCall(@"route.static.list", @{}, nil)[@"result"][@"routes"];
        NSArray *sa = AGRpcCall(@"arp.static.list", @{}, nil)[@"result"][@"entries"];
        NSArray *sd = AGRpcCall(@"dhcp.static.list", @{}, nil)[@"result"][@"leases"];
        NSArray *nb = AGRpcCall(@"network.neighbors", @{}, nil)[@"result"][@"neighbors"];
        NSArray *rt = AGRpcCall(@"network.routes", @{}, nil)[@"result"][@"routes"];
        NSArray *pr = AGRpcCall(@"network.probe_all", @{ @"host": @"223.5.5.5", @"port": @443 }, nil)[@"result"][@"results"];

        dispatch_async(dispatch_get_main_queue(), ^{
            self->_dns = dns ?: @{};
            self->_staticRoutes = [sr isKindOfClass:[NSArray class]] ? sr : @[];
            self->_staticArp = [sa isKindOfClass:[NSArray class]] ? sa : @[];
            self->_staticDhcp = [sd isKindOfClass:[NSArray class]] ? sd : @[];
            self->_neighbors = nb ?: @[];
            self->_routes = rt ?: @[];
            self->_probes = pr ?: @[];
            self->_probing = NO;
            [self.refreshControl endRefreshing];
            [self.tableView reloadData];
        });
    });
}

#pragma mark - Table Data Source

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return AGToolsSectionCount;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case AGToolsSectionProbe:        return AGL(@"多出口延迟对比 (TCP 223.5.5.5:443)", @"Multi-Uplink Latency");
        case AGToolsSectionClassicTools: return AGL(@"出口透视与经典工具", @"Egress & Classic Tools");
        case AGToolsSectionDnsRoute:     return AGL(@"DNS 与路由查询", @"DNS & Route Lookup");
        case AGToolsSectionStaticRoutes: return [NSString stringWithFormat:@"%@ (%lu)", AGL(@"持久化静态路由", @"Persistent Static Routes"), (unsigned long)_staticRoutes.count];
        case AGToolsSectionStaticArp:    return [NSString stringWithFormat:@"%@ (%lu)", AGL(@"静态 ARP 绑定", @"Static ARP Bindings"), (unsigned long)_staticArp.count];
        case AGToolsSectionStaticDhcp:   return [NSString stringWithFormat:@"%@ (%lu)", AGL(@"热点静态 DHCP 绑定", @"Static DHCP Leases"), (unsigned long)_staticDhcp.count];
        case AGToolsSectionNeighbors:    return [NSString stringWithFormat:@"%@ (%lu)", AGL(@"局域网邻居表 (ARP)", @"ARP Neighbors"), (unsigned long)_neighbors.count];
        case AGToolsSectionRoutes:       return [NSString stringWithFormat:@"%@ (%lu)", AGL(@"系统 IPv4 路由表", @"IPv4 Routing Table"), (unsigned long)_routes.count];
        default: return nil;
    }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case AGToolsSectionProbe:
            return MAX((NSInteger)_probes.count, 1) + 1;
        case AGToolsSectionClassicTools:
            return 7;
        case AGToolsSectionDnsRoute:
            return 3;
        case AGToolsSectionStaticRoutes:
            return (NSInteger)_staticRoutes.count + 1;
        case AGToolsSectionStaticArp:
            return (NSInteger)_staticArp.count + 1;
        case AGToolsSectionStaticDhcp:
            return (NSInteger)_staticDhcp.count + 1;
        case AGToolsSectionNeighbors:
            return MAX((NSInteger)_neighbors.count, 1);
        case AGToolsSectionRoutes:
            if (_routes.count == 0) return 1;
            if (!_showAllRoutes && _routes.count > 8) return 9;
            return (NSInteger)_routes.count;
        default:
            return 0;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == AGToolsSectionProbe) {
        NSInteger actionRow = MAX((NSInteger)_probes.count, 1);
        if (indexPath.row == actionRow) {
            UITableViewCell *btn = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            btn.textLabel.text = _probing ? AGL(@"正在测速...", @"Probing...") : AGL(@"重新对比各出口延迟", @"Re-run Multi-Uplink Probe");
            btn.textLabel.textColor = _probing ? [UIColor secondaryLabelColor] : [UIColor systemBlueColor];
            return btn;
        }
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        if (_probes.count == 0) {
            cell.textLabel.text = _probing ? AGL(@"探测中...", @"Probing...") : AGL(@"暂无可探测出口", @"No active uplinks");
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
            return cell;
        }
        NSDictionary *p = _probes[indexPath.row];
        NSString *ifname = p[@"interface"] ?: @"";
        BOOL ok = [p[@"ok"] boolValue];
        cell.textLabel.text = AGAdapterShortLabel(ifname, nil);
        cell.detailTextLabel.text = ok
            ? [NSString stringWithFormat:@"%@ ms", p[@"rtt_ms"]]
            : (p[@"error"] ?: AGL(@"不可达", @"Failed"));
        cell.detailTextLabel.textColor = ok ? [UIColor systemGreenColor] : [UIColor systemRedColor];
        return cell;
    }

    if (indexPath.section == AGToolsSectionClassicTools) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.textLabel.textColor = [UIColor systemBlueColor];
        if (indexPath.row == 0) {
            cell.textLabel.text = AGL(@"出口公网 IP 与 NAT 类型", @"WAN Egress & NAT Type");
            cell.detailTextLabel.text = @"STUN / ASN";
        } else if (indexPath.row == 1) {
            cell.textLabel.text = AGL(@"ICMP Ping 测速", @"ICMP Ping");
            cell.detailTextLabel.text = @"RTT / Jitter";
        } else if (indexPath.row == 2) {
            cell.textLabel.text = AGL(@"路由追踪 (Traceroute)", @"Traceroute");
            cell.detailTextLabel.text = @"Hop-by-Hop";
        } else if (indexPath.row == 3) {
            cell.textLabel.text = AGL(@"局域网唤醒 (Wake-on-LAN)", @"Wake-on-LAN");
            cell.detailTextLabel.text = @"Magic Packet";
        } else if (indexPath.row == 4) {
            cell.textLabel.text = AGL(@"局域网 Bonjour 服务发现", @"Bonjour Service Browser");
            cell.detailTextLabel.text = @"AirPlay / HomeKit / SMB";
        } else if (indexPath.row == 5) {
            cell.textLabel.text = AGL(@"局域网存活主机扫描", @"LAN Host Scanner");
            cell.detailTextLabel.text = @"ICMP + ARP";
        } else {
            cell.textLabel.text = AGL(@"TCP 端口探测", @"TCP Port Scanner");
            cell.detailTextLabel.text = @"24 Common / Custom";
        }
        return cell;
    }

    if (indexPath.section == AGToolsSectionDnsRoute) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        if (indexPath.row == 0) {
            cell.textLabel.text = AGL(@"当前 DNS", @"Active DNS");
            NSArray *ns = _dns[@"nameservers"];
            cell.detailTextLabel.text = ns.count ? [ns componentsJoinedByString:@", "] : @"-";
            cell.detailTextLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        } else if (indexPath.row == 1) {
            cell.textLabel.text = AGL(@"刷新系统 DNS 缓存", @"Flush DNS Cache");
            cell.textLabel.textColor = [UIColor systemBlueColor];
        } else {
            cell.textLabel.text = AGL(@"查询目标 IP 路由 (route get)", @"Route Lookup (route get)");
            cell.textLabel.textColor = [UIColor systemBlueColor];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        }
        return cell;
    }

    if (indexPath.section == AGToolsSectionStaticRoutes) {
        if (indexPath.row == (NSInteger)_staticRoutes.count) {
            UITableViewCell *add = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            add.textLabel.text = AGL(@"+ 添加静态路由", @"+ Add Static Route");
            add.textLabel.textColor = [UIColor systemBlueColor];
            return add;
        }
        NSDictionary *r = _staticRoutes[indexPath.row];
        UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
        c.textLabel.text = r[@"dst"] ?: @"";
        c.detailTextLabel.text = [NSString stringWithFormat:@"via %@ · dev %@",
                                  [r[@"gateway"] length] ? r[@"gateway"] : @"-",
                                  [r[@"interface"] length] ? r[@"interface"] : @"-"];
        c.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        return c;
    }

    if (indexPath.section == AGToolsSectionStaticArp) {
        if (indexPath.row == (NSInteger)_staticArp.count) {
            UITableViewCell *add = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            add.textLabel.text = AGL(@"+ 添加静态 ARP 绑定", @"+ Add Static ARP");
            add.textLabel.textColor = [UIColor systemBlueColor];
            return add;
        }
        NSDictionary *a = _staticArp[indexPath.row];
        UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
        c.textLabel.text = a[@"ip"] ?: @"";
        c.detailTextLabel.text = [NSString stringWithFormat:@"%@%@",
                                  a[@"mac"] ?: @"",
                                  [a[@"interface"] length] ? [NSString stringWithFormat:@" · %@", a[@"interface"]] : @""];
        c.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        return c;
    }

    if (indexPath.section == AGToolsSectionStaticDhcp) {
        if (indexPath.row == (NSInteger)_staticDhcp.count) {
            UITableViewCell *add = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            add.textLabel.text = AGL(@"+ 添加静态 DHCP 绑定", @"+ Add Static DHCP Lease");
            add.textLabel.textColor = [UIColor systemBlueColor];
            return add;
        }
        NSDictionary *d = _staticDhcp[indexPath.row];
        UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
        NSString *name = [d[@"name"] length] ? [NSString stringWithFormat:@" (%@)", d[@"name"]] : @"";
        c.textLabel.text = [NSString stringWithFormat:@"%@%@", d[@"ip"] ?: @"", name];
        c.detailTextLabel.text = d[@"mac"] ?: @"";
        c.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        return c;
    }

    if (indexPath.section == AGToolsSectionNeighbors) {
        if (_neighbors.count == 0) {
            UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            c.textLabel.text = AGL(@"暂无邻居记录", @"No neighbor entries");
            c.textLabel.textColor = [UIColor secondaryLabelColor];
            c.selectionStyle = UITableViewCellSelectionStyleNone;
            return c;
        }
        NSDictionary *n = _neighbors[indexPath.row];
        UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
        c.textLabel.text = n[@"ip"] ?: @"";
        c.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", n[@"interface"] ?: @"", n[@"mac"] ?: @""];
        c.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        return c;
    }

    // Routes
    if (_routes.count == 0) {
        UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        c.textLabel.text = @"-";
        c.selectionStyle = UITableViewCellSelectionStyleNone;
        return c;
    }
    if (!_showAllRoutes && _routes.count > 8 && indexPath.row == 8) {
        UITableViewCell *more = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        more.textLabel.text = [NSString stringWithFormat:AGL(@"展开全部 %lu 条路由", @"Show all %lu routes"), (unsigned long)_routes.count];
        more.textLabel.textColor = [UIColor systemBlueColor];
        return more;
    }
    NSDictionary *r = _routes[indexPath.row];
    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    c.selectionStyle = UITableViewCellSelectionStyleNone;
    c.textLabel.text = r[@"cidr"] ?: @"";
    NSString *gw = [r[@"gateway"] length] ? r[@"gateway"] : @"direct";
    c.detailTextLabel.text = [NSString stringWithFormat:@"via %@ · dev %@ · %@", gw, r[@"interface"] ?: @"", r[@"flags"] ?: @""];
    c.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    return c;
}

#pragma mark - Actions

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];

    if (indexPath.section == AGToolsSectionProbe && indexPath.row == MAX((NSInteger)_probes.count, 1)) {
        if (!_probing) [self reloadAll];
        return;
    }

    if (indexPath.section == AGToolsSectionClassicTools) {
        if (indexPath.row == 0) [self presentEgressPrompt];
        else if (indexPath.row == 1) [self presentPingPrompt];
        else if (indexPath.row == 2) [self presentTraceroutePrompt];
        else if (indexPath.row == 3) [self presentWolPrompt];
        else if (indexPath.row == 4) [self presentBonjourBrowse];
        else if (indexPath.row == 5) [self presentLanScan];
        else [self presentPortScanPromptWithDefaultHost:nil];
        return;
    }

    if (indexPath.section == AGToolsSectionDnsRoute) {
        if (indexPath.row == 0) {
            NSArray *ns = _dns[@"nameservers"];
            if (ns.count) [UIPasteboard generalPasteboard].string = [ns componentsJoinedByString:@", "];
        } else if (indexPath.row == 1) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSDictionary *resp = AGRpcCall(@"network.dns_flush", @{}, nil);
                BOOL ok = [resp[@"result"][@"flushed"] boolValue];
                dispatch_async(dispatch_get_main_queue(), ^{
                    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"DNS 缓存刷新", @"Flush DNS")
                                                                                message:ok ? AGL(@"已向 mDNSResponder 发送刷新信号。", @"DNS cache flushed.") : AGL(@"刷新失败", @"Flush failed")
                                                                         preferredStyle:UIAlertControllerStyleAlert];
                    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"确定", @"OK") style:UIAlertActionStyleDefault handler:nil]];
                    [self presentViewController:ac animated:YES completion:nil];
                });
            });
        } else if (indexPath.row == 2) {
            [self presentRouteLookupPrompt];
        }
        return;
    }

    if (indexPath.section == AGToolsSectionStaticRoutes) {
        if (indexPath.row == (NSInteger)_staticRoutes.count) {
            [self presentAddStaticRoutePrompt];
        } else {
            NSDictionary *r = _staticRoutes[indexPath.row];
            [self confirmDeleteTitle:AGL(@"删除静态路由", @"Delete Static Route")
                             message:r[@"dst"] ?: @""
                              method:@"route.static.delete"
                              params:@{ @"dst": r[@"dst"] ?: @"", @"gateway": r[@"gateway"] ?: @"", @"interface": r[@"interface"] ?: @"" }];
        }
        return;
    }

    if (indexPath.section == AGToolsSectionStaticArp) {
        if (indexPath.row == (NSInteger)_staticArp.count) {
            [self presentAddStaticArpPrompt];
        } else {
            NSDictionary *a = _staticArp[indexPath.row];
            [self confirmDeleteTitle:AGL(@"删除静态 ARP", @"Delete Static ARP")
                             message:[NSString stringWithFormat:@"%@ → %@", a[@"ip"] ?: @"", a[@"mac"] ?: @""]
                              method:@"arp.static.delete"
                              params:@{ @"ip": a[@"ip"] ?: @"" }];
        }
        return;
    }

    if (indexPath.section == AGToolsSectionStaticDhcp) {
        if (indexPath.row == (NSInteger)_staticDhcp.count) {
            [self presentAddStaticDhcpPrompt];
        } else {
            NSDictionary *d = _staticDhcp[indexPath.row];
            [self confirmDeleteTitle:AGL(@"删除静态 DHCP 绑定", @"Delete Static DHCP Lease")
                             message:[NSString stringWithFormat:@"%@ → %@", d[@"mac"] ?: @"", d[@"ip"] ?: @""]
                              method:@"dhcp.static.delete"
                              params:@{ @"mac": d[@"mac"] ?: @"" }];
        }
        return;
    }

    if (indexPath.section == AGToolsSectionNeighbors && _neighbors.count > 0) {
        NSString *ip = _neighbors[indexPath.row][@"ip"];
        if (ip.length) [UIPasteboard generalPasteboard].string = ip;
        return;
    }

    if (indexPath.section == AGToolsSectionRoutes && !_showAllRoutes && _routes.count > 8 && indexPath.row == 8) {
        _showAllRoutes = YES;
        [tableView reloadSections:[NSIndexSet indexSetWithIndex:AGToolsSectionRoutes] withRowAnimation:UITableViewRowAnimationAutomatic];
    }
}

- (void)presentRouteLookupPrompt {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"查询目标 IP 路由", @"Route Lookup")
                                                                message:AGL(@"输入目标 IPv4 地址，查看实际出口网卡与网关", @"Enter destination IPv4 to inspect exit interface and gateway")
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = @"8.8.8.8";
        tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"查询", @"Lookup") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *dst = ac.textFields.firstObject.text ?: @"8.8.8.8";
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSDictionary *r = AGRpcCall(@"network.route_get", @{ @"dst": dst }, nil)[@"result"];
            NSString *msg = [r[@"ok"] boolValue]
                ? [NSString stringWithFormat:@"%@\n%@: %@\n%@: %@\n%@: %@",
                   dst,
                   AGL(@"出口网卡", @"Interface"), AGAdapterShortLabel(r[@"interface"], nil),
                   AGL(@"下一跳网关", @"Gateway"), [r[@"gateway"] length] ? r[@"gateway"] : @"direct",
                   AGL(@"匹配路由", @"Matched"), r[@"matched_cidr"]]
                : (r[@"error"] ?: @"Lookup failed");
            dispatch_async(dispatch_get_main_queue(), ^{
                UIAlertController *res = [UIAlertController alertControllerWithTitle:AGL(@"路由查询结果", @"Route Result")
                                                                             message:msg
                                                                      preferredStyle:UIAlertControllerStyleAlert];
                [res addAction:[UIAlertAction actionWithTitle:AGL(@"确定", @"OK") style:UIAlertActionStyleDefault handler:nil]];
                [self presentViewController:res animated:YES completion:nil];
            });
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)confirmDeleteTitle:(NSString *)title message:(NSString *)msg method:(NSString *)method params:(NSDictionary *)params {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"删除", @"Delete") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *err = nil;
            NSDictionary *resp = AGRpcCall(method, params, &err);
            NSString *errMsg = AGExtractRpcError(resp, err);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (errMsg) AGPresentErrorAlert(self, AGL(@"删除失败", @"Delete Failed"), errMsg);
                [self reloadAll];
            });
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentAddStaticRoutePrompt {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"添加持久化静态路由", @"Add Static Route")
                                                                message:AGL(@"填写目标网段 (CIDR) 及下一跳网关或出口网卡", @"Destination CIDR and gateway or interface")
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Dst CIDR (e.g. 10.8.0.0/16)";
        tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Gateway IP (optional)";
        tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Interface (e.g. en0 / utun11)";
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"添加", @"Add") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *dst = ac.textFields[0].text ?: @"";
        NSString *gw = ac.textFields[1].text ?: @"";
        NSString *iface = ac.textFields[2].text ?: @"";
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *err = nil;
            NSDictionary *resp = AGRpcCall(@"route.static.add", @{ @"dst": dst, @"gateway": gw, @"interface": iface }, &err);
            NSString *errMsg = AGExtractRpcError(resp, err);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (errMsg) AGPresentErrorAlert(self, AGL(@"添加失败", @"Add Failed"), errMsg);
                [self reloadAll];
            });
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentAddStaticArpPrompt {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"添加静态 ARP 绑定", @"Add Static ARP")
                                                                message:nil
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"IPv4 (e.g. 172.20.10.5)";
        tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"MAC (e.g. 4c:49:e3:d7:f1:8b)";
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Interface (optional, e.g. bridge100)";
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"添加", @"Add") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *ip = ac.textFields[0].text ?: @"";
        NSString *mac = ac.textFields[1].text ?: @"";
        NSString *iface = ac.textFields[2].text ?: @"";
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *err = nil;
            NSDictionary *resp = AGRpcCall(@"arp.static.add", @{ @"ip": ip, @"mac": mac, @"interface": iface }, &err);
            NSString *errMsg = AGExtractRpcError(resp, err);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (errMsg) AGPresentErrorAlert(self, AGL(@"添加失败", @"Add Failed"), errMsg);
                [self reloadAll];
            });
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentAddStaticDhcpPrompt {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"添加热点静态 DHCP 绑定", @"Add Static DHCP Lease")
                                                                message:AGL(@"热点网段为 172.20.10.2–172.20.10.14", @"Hotspot pool: 172.20.10.2–172.20.10.14")
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"MAC (e.g. 4c:49:e3:d7:f1:8b)";
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"IPv4 (e.g. 172.20.10.6)";
        tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = AGL(@"设备名（可选）", @"Hostname (optional)");
    }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"添加", @"Add") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *mac = ac.textFields[0].text ?: @"";
        NSString *ip = ac.textFields[1].text ?: @"";
        NSString *name = ac.textFields[2].text ?: @"";
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *err = nil;
            NSDictionary *resp = AGRpcCall(@"dhcp.static.add", @{ @"mac": mac, @"ip": ip, @"name": name }, &err);
            NSString *errMsg = AGExtractRpcError(resp, err);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (errMsg) AGPresentErrorAlert(self, AGL(@"添加失败", @"Add Failed"), errMsg);
                [self reloadAll];
            });
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentResultAlertTitle:(NSString *)title message:(NSString *)msg {
    UIAlertController *res = [UIAlertController alertControllerWithTitle:title
                                                                 message:msg
                                                          preferredStyle:UIAlertControllerStyleAlert];
    [res addAction:[UIAlertAction actionWithTitle:AGL(@"复制", @"Copy") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [UIPasteboard generalPasteboard].string = msg ?: @"";
    }]];
    [res addAction:[UIAlertAction actionWithTitle:AGL(@"确定", @"OK") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:res animated:YES completion:nil];
}

- (void)presentEgressPrompt {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"出口公网 IP 与 NAT 类型", @"WAN Egress & NAT Type")
                                                                message:AGL(@"留空使用当前默认路由，或填写网卡名如 en0 / pdp_ip0", @"Leave blank for default route, or specify interface (e.g. en0 / pdp_ip0)")
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = AGL(@"网卡名（可选，默认当前出口）", @"Interface (optional)");
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"检测", @"Inspect") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *iface = ac.textFields.firstObject.text ?: @"";
        NSDictionary *p = iface.length ? @{ @"interface": iface } : @{};
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSDictionary *r = AGRpcCall(@"network.egress", p, nil)[@"result"];
            NSMutableArray *lines = [NSMutableArray array];
            [lines addObject:[NSString stringWithFormat:@"%@: %@ (%@)", AGL(@"接口", @"Interface"), r[@"interface"] ?: @"-", [r[@"local_ip"] length] ? r[@"local_ip"] : @"-"]];
            [lines addObject:[NSString stringWithFormat:@"%@: %@", AGL(@"公网 IP", @"Public IP"), [r[@"public_ip"] length] ? r[@"public_ip"] : @"-"]];
            if ([r[@"isp"] length] || [r[@"asn"] length]) {
                [lines addObject:[NSString stringWithFormat:@"ISP: %@ (%@)", r[@"isp"] ?: @"-", r[@"asn"] ?: @"-"]];
            }
            if ([r[@"country"] length] || [r[@"city"] length]) {
                [lines addObject:[NSString stringWithFormat:@"%@: %@ %@ %@", AGL(@"归属", @"Geo"), r[@"country"] ?: @"", r[@"region"] ?: @"", r[@"city"] ?: @""]];
            }
            [lines addObject:[NSString stringWithFormat:@"NAT: %@", r[@"nat_type"] ?: @"-"]];
            if ([r[@"stun_mapped_ip"] length]) {
                [lines addObject:[NSString stringWithFormat:@"STUN: %@:%@", r[@"stun_mapped_ip"], r[@"stun_mapped_port"] ?: @0]];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self presentResultAlertTitle:AGL(@"出口透视结果", @"Egress Result") message:[lines componentsJoinedByString:@"\n"]];
            });
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentPingPrompt {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"ICMP Ping"
                                                                message:nil
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = @"223.5.5.5";
        tf.placeholder = @"Host / IP";
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = AGL(@"绑定网卡（可选，如 en0 / pdp_ip0）", @"Interface (optional)");
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"Ping" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *host = ac.textFields[0].text ?: @"223.5.5.5";
        NSString *iface = ac.textFields[1].text ?: @"";
        NSMutableDictionary *p = [NSMutableDictionary dictionaryWithDictionary:@{ @"host": host, @"count": @4 }];
        if (iface.length) p[@"interface"] = iface;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSDictionary *r = AGRpcCall(@"network.ping", p, nil)[@"result"];
            NSString *msg = nil;
            if (![r[@"ok"] boolValue] && [r[@"error"] length]) {
                msg = r[@"error"];
            } else {
                msg = [NSString stringWithFormat:@"%@ (%@) via %@\n%@: %@/%@ (%.1f%% loss)\nMin/Avg/Max: %.2f / %.2f / %.2f ms\nJitter: %.2f ms",
                       r[@"host"] ?: host, r[@"resolved_ip"] ?: @"-", r[@"interface"] ?: @"default",
                       AGL(@"收发", @"Recv/Sent"), r[@"received"] ?: @0, r[@"sent"] ?: @0, [r[@"loss_pct"] doubleValue],
                       [r[@"min_ms"] doubleValue], [r[@"avg_ms"] doubleValue], [r[@"max_ms"] doubleValue],
                       [r[@"jitter_ms"] doubleValue]];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self presentResultAlertTitle:@"ICMP Ping" message:msg];
            });
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentTraceroutePrompt {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"路由追踪 (Traceroute)", @"Traceroute")
                                                                message:nil
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = @"223.5.5.5";
        tf.placeholder = @"Host / IP";
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = AGL(@"绑定网卡（可选，如 en0 / pdp_ip0）", @"Interface (optional)");
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"开始追踪", @"Trace") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *host = ac.textFields[0].text ?: @"223.5.5.5";
        NSString *iface = ac.textFields[1].text ?: @"";
        NSMutableDictionary *p = [NSMutableDictionary dictionaryWithDictionary:@{ @"host": host, @"max_hops": @16 }];
        if (iface.length) p[@"interface"] = iface;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSDictionary *r = AGRpcCall(@"network.traceroute", p, nil)[@"result"];
            NSMutableArray *lines = [NSMutableArray array];
            if (![r[@"ok"] boolValue] && [r[@"error"] length]) {
                [lines addObject:r[@"error"]];
            } else {
                [lines addObject:[NSString stringWithFormat:@"%@ (%@)", r[@"host"] ?: host, r[@"resolved_ip"] ?: @"-"]];
                for (NSDictionary *h in r[@"hops"]) {
                    if ([h[@"timeout"] boolValue]) {
                        [lines addObject:[NSString stringWithFormat:@"%2ld  *", (long)[h[@"hop"] integerValue]]];
                    } else {
                        [lines addObject:[NSString stringWithFormat:@"%2ld  %@  %.1f ms", (long)[h[@"hop"] integerValue], h[@"ip"] ?: @"-", [h[@"rtt_ms"] doubleValue]]];
                    }
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self presentResultAlertTitle:@"Traceroute" message:[lines componentsJoinedByString:@"\n"]];
            });
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentWolPrompt {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Wake-on-LAN"
                                                                message:AGL(@"发送 102 字节魔术包唤醒局域网设备", @"Send 102-byte UDP magic packet")
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"MAC (e.g. AA:BB:CC:DD:EE:FF)";
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = @"en0";
        tf.placeholder = @"Interface (e.g. en0 / bridge100)";
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"发送", @"Send") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *mac = ac.textFields[0].text ?: @"";
        NSString *iface = ac.textFields[1].text ?: @"";
        NSMutableDictionary *p = [NSMutableDictionary dictionaryWithObject:mac forKey:@"mac"];
        if (iface.length) p[@"interface"] = iface;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSDictionary *r = AGRpcCall(@"network.wol", p, nil)[@"result"];
            NSString *msg = [r[@"ok"] boolValue]
                ? [NSString stringWithFormat:@"%@ %@\n%@:%@ (%@)", AGL(@"已发送魔术包至", @"Magic packet sent to"), r[@"mac"], r[@"broadcast"], r[@"port"], r[@"interface"]]
                : (r[@"error"] ?: @"Failed");
            dispatch_async(dispatch_get_main_queue(), ^{
                [self presentResultAlertTitle:@"Wake-on-LAN" message:msg];
            });
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentBonjourBrowse {
    UIAlertController *loading = [UIAlertController alertControllerWithTitle:AGL(@"正在扫描局域网服务...", @"Scanning Bonjour Services...")
                                                                     message:AGL(@"探测 AirPlay / HomeKit / Matter / SMB / SSH", @"Probing AirPlay / HomeKit / Matter / SMB / SSH")
                                                              preferredStyle:UIAlertControllerStyleAlert];
    [self presentViewController:loading animated:YES completion:^{
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSDictionary *res = AGRpcCall(@"mdns.browse", @{ @"timeout_ms": @1500 }, nil)[@"result"];
            NSArray *svcs = [res[@"services"] isKindOfClass:[NSArray class]] ? res[@"services"] : @[];
            NSMutableString *lines = [NSMutableString string];
            if (svcs.count == 0) {
                [lines appendString:AGL(@"未发现局域网 Bonjour 服务。", @"No Bonjour services discovered.")];
            } else {
                for (NSDictionary *s in svcs) {
                    NSString *ip = [s[@"ipv4"] length] ? s[@"ipv4"] : ([s[@"ipv6"] length] ? s[@"ipv6"] : @"-");
                    [lines appendFormat:@"• %@ (%@)\n  %@:%@\n",
                     s[@"name"] ?: @"-", s[@"type"] ?: @"", ip, s[@"port"] ?: @0];
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [loading dismissViewControllerAnimated:YES completion:^{
                    NSString *title = [NSString stringWithFormat:@"%@ (%lu)", AGL(@"Bonjour 服务", @"Bonjour Services"), (unsigned long)svcs.count];
                    [self presentResultAlertTitle:title message:lines];
                }];
            });
        });
    }];
}

- (void)presentLanScan {
    UIAlertController *loading = [UIAlertController alertControllerWithTitle:AGL(@"正在扫描局域网主机...", @"Scanning LAN Hosts...")
                                                                     message:AGL(@"ICMP 并发探测 + 内核 ARP 表采集", @"ICMP sweep + kernel ARP harvest")
                                                              preferredStyle:UIAlertControllerStyleAlert];
    [self presentViewController:loading animated:YES completion:^{
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSDictionary *resp = AGRpcCall(@"lan.scan", @{ @"timeout_ms": @1500 }, nil);
            NSDictionary *res = resp[@"result"];
            NSString *err = resp[@"error"][@"message"];
            NSArray *hosts = [res[@"hosts"] isKindOfClass:[NSArray class]] ? res[@"hosts"] : @[];
            NSMutableString *lines = [NSMutableString string];
            if (err.length > 0) {
                [lines appendString:err];
            } else if (hosts.count == 0) {
                [lines appendString:AGL(@"未发现存活主机。", @"No alive hosts found.")];
            } else {
                [lines appendFormat:@"%@ (%@) · %.0f ms\n\n", res[@"cidr"] ?: @"", res[@"interface"] ?: @"", [res[@"duration_ms"] doubleValue]];
                for (NSDictionary *h in hosts) {
                    NSString *rtt = h[@"rtt_ms"] ? [NSString stringWithFormat:@"%.1fms", [h[@"rtt_ms"] doubleValue]] : @"ARP";
                    NSString *name = [h[@"hostname"] length] ? [NSString stringWithFormat:@" [%@]", h[@"hostname"]] : @"";
                    NSString *mac = [h[@"mac"] length] ? h[@"mac"] : @"-";
                    [lines appendFormat:@"• %@%@ (%@)\n  %@\n", h[@"ip"] ?: @"", name, rtt, mac];
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [loading dismissViewControllerAnimated:YES completion:^{
                    NSString *title = [NSString stringWithFormat:@"%@ (%lu)", AGL(@"局域网存活主机", @"LAN Alive Hosts"), (unsigned long)hosts.count];
                    [self presentResultAlertTitle:title message:lines];
                }];
            });
        });
    }];
}

- (void)presentPortScanPromptWithDefaultHost:(NSString *)defaultHost {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"TCP 端口探测", @"TCP Port Scanner")
                                                                message:AGL(@"端口留空默认扫描 24 个常用端口，支持逗号与范围（如 22,80,443,8000-8010）", @"Leave ports blank for 24 common ports, or enter e.g. 22,80,443,8000-8010")
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = AGL(@"目标 IP 或主机名 (如 192.168.1.1)", @"Target IP or host");
        tf.text = defaultHost ?: @"192.168.1.1";
        tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = AGL(@"端口范围 (可选，默认 24 个常用端口)", @"Ports (optional, default 24 common)");
        tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"开始扫描", @"Scan") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *host = [ac.textFields[0].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *ports = [ac.textFields[1].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (host.length == 0) return;
        UIAlertController *loading = [UIAlertController alertControllerWithTitle:AGL(@"正在探测端口...", @"Scanning Ports...")
                                                                         message:host
                                                                  preferredStyle:UIAlertControllerStyleAlert];
        [self presentViewController:loading animated:YES completion:^{
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSMutableDictionary *p = [NSMutableDictionary dictionaryWithObject:host forKey:@"host"];
                if (ports.length > 0) p[@"ports"] = ports;
                NSDictionary *resp = AGRpcCall(@"lan.ports", p, nil);
                NSDictionary *res = resp[@"result"];
                NSString *err = resp[@"error"][@"message"];
                NSArray *open = [res[@"open_ports"] isKindOfClass:[NSArray class]] ? res[@"open_ports"] : @[];
                NSMutableString *lines = [NSMutableString string];
                if (err.length > 0) {
                    [lines appendString:err];
                } else {
                    [lines appendFormat:@"%@ (%@)\n%@: %@ / %@ · %.0f ms\n\n",
                     res[@"host"] ?: host, res[@"resolved_ip"] ?: @"-",
                     AGL(@"开放端口", @"Open"), @(open.count), res[@"scanned_count"] ?: @0,
                     [res[@"duration_ms"] doubleValue]];
                    if (open.count == 0) {
                        [lines appendString:AGL(@"未检测到开放端口。", @"No open ports detected.")];
                    } else {
                        for (NSDictionary *o in open) {
                            NSString *svc = [o[@"service"] length] ? o[@"service"] : @"-";
                            [lines appendFormat:@"• %@/tcp  (%@)  %.1f ms\n", o[@"port"], svc, [o[@"rtt_ms"] doubleValue]];
                        }
                    }
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    [loading dismissViewControllerAnimated:YES completion:^{
                        [self presentResultAlertTitle:AGL(@"端口探测结果", @"Port Scan Result") message:lines];
                    }];
                });
            });
        }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end
