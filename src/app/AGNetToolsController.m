#import "AGNetToolsController.h"
#import "AGAdapterHelper.h"
#import "AGRpcClient.h"

typedef NS_ENUM(NSInteger, AGToolsSection) {
    AGToolsSectionProbe = 0,
    AGToolsSectionDnsRoute,
    AGToolsSectionNeighbors,
    AGToolsSectionRoutes,
    AGToolsSectionCount
};

@implementation AGNetToolsController {
    NSArray<NSDictionary *> *_probes;
    NSDictionary *_dns;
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
        NSArray *nb = AGRpcCall(@"network.neighbors", @{}, nil)[@"result"][@"neighbors"];
        NSArray *rt = AGRpcCall(@"network.routes", @{}, nil)[@"result"][@"routes"];
        NSArray *pr = AGRpcCall(@"network.probe_all", @{ @"host": @"223.5.5.5", @"port": @443 }, nil)[@"result"][@"results"];

        dispatch_async(dispatch_get_main_queue(), ^{
            self->_dns = dns ?: @{};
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
        case AGToolsSectionProbe:     return AGL(@"多出口延迟对比 (TCP 223.5.5.5:443)", @"Multi-Uplink Latency");
        case AGToolsSectionDnsRoute:  return AGL(@"DNS 与路由查询", @"DNS & Route Lookup");
        case AGToolsSectionNeighbors: return [NSString stringWithFormat:@"%@ (%lu)", AGL(@"局域网邻居表 (ARP)", @"ARP Neighbors"), (unsigned long)_neighbors.count];
        case AGToolsSectionRoutes:    return [NSString stringWithFormat:@"%@ (%lu)", AGL(@"系统 IPv4 路由表", @"IPv4 Routing Table"), (unsigned long)_routes.count];
        default: return nil;
    }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case AGToolsSectionProbe:
            return MAX((NSInteger)_probes.count, 1) + 1;
        case AGToolsSectionDnsRoute:
            return 3;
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

@end
