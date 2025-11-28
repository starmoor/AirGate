#import "AGTopologyController.h"
#import "AGActiveConnectionsController.h"
#import "AGAdapterHelper.h"
#import "AGIPv4Classifier.h"
#import "AGRpcClient.h"

typedef NS_ENUM(NSInteger, AGTopoSection) {
    AGTopoSectionAnomalies = 0,
    AGTopoSectionUplink,
    AGTopoSectionGateway,
    AGTopoSectionBranches,
    AGTopoSectionClients,
    AGTopoSectionCount
};

static NSString *AGFormatRelativeAge(long long cachedAt) {
    if (cachedAt <= 0) return @"";
    long long diff = (long long)time(NULL) - cachedAt;
    if (diff < 60) return AGL(@"刚刚", @"just now");
    if (diff < 3600) return [NSString stringWithFormat:AGL(@"%lld 分钟前", @"%lldm ago"), diff / 60];
    return [NSString stringWithFormat:AGL(@"%lld 小时前", @"%lldh ago"), diff / 3600];
}

@implementation AGTopologyController {
    NSDictionary *_topology;
    UIBarButtonItem *_copyBtn;
    UIBarButtonItem *_egressBtn;
    NSTimer *_refreshTimer;
    BOOL _probingEgress;
    BOOL _reachable;

    // Pre-computed row models for Uplink & Gateway sections (clean, zero index-drift bugs)
    NSArray<NSDictionary *> *_uplinkRows;
    NSArray<NSDictionary *> *_gatewayRows;
}

- (instancetype)initWithTopology:(nullable NSDictionary *)initialTopology {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _topology = initialTopology;
        _reachable = YES;
        [self rebuildSectionRows];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = AGL(@"网络详情与拓扑", @"Network Details");

    UIImage *globeImg = [UIImage systemImageNamed:@"globe"];
    UIImage *copyImg = [UIImage systemImageNamed:@"doc.on.doc"];
    _egressBtn = globeImg
        ? [[UIBarButtonItem alloc] initWithImage:globeImg style:UIBarButtonItemStylePlain target:self action:@selector(probeEgressNow)]
        : [[UIBarButtonItem alloc] initWithTitle:AGL(@"探测", @"Geo") style:UIBarButtonItemStylePlain target:self action:@selector(probeEgressNow)];
    _egressBtn.accessibilityLabel = AGL(@"探测公网归属地", @"Probe WAN Egress");

    _copyBtn = copyImg
        ? [[UIBarButtonItem alloc] initWithImage:copyImg style:UIBarButtonItemStylePlain target:self action:@selector(copyMermaidGraph)]
        : [[UIBarButtonItem alloc] initWithTitle:@"Mermaid" style:UIBarButtonItemStylePlain target:self action:@selector(copyMermaidGraph)];
    _copyBtn.accessibilityLabel = AGL(@"复制 Mermaid 拓扑", @"Copy Mermaid Graph");

    self.navigationItem.rightBarButtonItems = @[_copyBtn, _egressBtn];

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(reloadTopology) forControlEvents:UIControlEventValueChanged];

    [self reloadTopology];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadTopology];
    _refreshTimer = [NSTimer scheduledTimerWithTimeInterval:3.0
                                                     target:self
                                                   selector:@selector(refreshTick)
                                                   userInfo:nil
                                                    repeats:YES];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [_refreshTimer invalidate];
    _refreshTimer = nil;
}

- (void)refreshTick {
    if (_probingEgress) return;
    [self reloadTopology];
}

- (void)rebuildSectionRows {
    if (!_topology) {
        _uplinkRows = @[];
        _gatewayRows = @[];
        return;
    }
    BOOL zh = AGAppIsZh();
    NSDictionary *u = _topology[@"uplink"] ?: @{};
    NSDictionary *eg = u[@"egress"] ?: @{};
    NSDictionary *fb = _topology[@"fallback"] ?: @{};
    NSDictionary *gw = _topology[@"gateway"] ?: @{};

    // --- Uplink Section Rows ---
    NSMutableArray<NSDictionary *> *uRows = [NSMutableArray array];
    NSString *underlay = u[@"underlay_iface"] ?: @"";
    NSString *upDetail = underlay.length
        ? [NSString stringWithFormat:@"%@ (%@ via %@)", zh ? u[@"label_zh"] : u[@"label_en"], u[@"iface"] ?: @"-", underlay]
        : [NSString stringWithFormat:@"%@ (%@)", zh ? u[@"label_zh"] : u[@"label_en"], u[@"iface"] ?: @"-"];
    [uRows addObject:@{
        @"id": @"uplink_adapter",
        @"title": AGL(@"活跃出口网卡", @"Active Uplink"),
        @"detail": upDetail,
        @"color": [u[@"up"] boolValue] ? [UIColor systemGreenColor] : [UIColor systemRedColor],
        @"disclosure": @YES,
    }];

    NSString *cidr = [u[@"ipv4_cidr"] length] ? u[@"ipv4_cidr"] : (u[@"ipv4"] ?: @"-");
    NSString *tag = zh ? (u[@"ipv4_tag_zh"] ?: @"") : (u[@"ipv4_tag_en"] ?: @"");
    [uRows addObject:@{
        @"id": @"uplink_v4",
        @"title": AGL(@"接口 IPv4 网段", @"Interface IPv4"),
        @"detail": tag.length ? [NSString stringWithFormat:@"%@ · %@", cidr, tag] : cidr,
    }];

    if ([u[@"ipv6"] length] > 0) {
        [uRows addObject:@{
            @"id": @"uplink_v6",
            @"title": AGL(@"接口 IPv6", @"Interface IPv6"),
            @"detail": u[@"ipv6"],
        }];
    }

    NSInteger mtu = [u[@"mtu"] integerValue];
    NSString *defGw = u[@"default_gateway"] ?: @"";
    NSString *mtuGw = (mtu > 0 && defGw.length > 0)
        ? [NSString stringWithFormat:@"MTU %ld · GW %@", (long)mtu, defGw]
        : (mtu > 0 ? [NSString stringWithFormat:@"MTU %ld", (long)mtu] : (defGw.length ? [NSString stringWithFormat:@"GW %@", defGw] : @"-"));
    [uRows addObject:@{
        @"id": @"uplink_mtu_gw",
        @"title": AGL(@"MTU / 默认网关", @"MTU / Gateway"),
        @"detail": mtuGw,
    }];

    BOOL hasEgress = [eg[@"public_ip"] length] > 0;
    if (hasEgress) {
        NSString *cc = eg[@"country_badge"] ?: @"";
        NSString *pubDetail = cc.length
            ? [NSString stringWithFormat:@"%@  %@", cc, eg[@"public_ip"]]
            : eg[@"public_ip"];
        [uRows addObject:@{
            @"id": @"egress_ip",
            @"title": [u[@"multi_egress_possible"] boolValue] ? AGL(@"探测公网出口 IP", @"Probed Public IP") : AGL(@"公网出口 IP", @"Public Egress IP"),
            @"detail": pubDetail,
            @"color": [UIColor systemBlueColor],
        }];

        NSString *isp = [eg[@"isp"] length] ? eg[@"isp"] : @"-";
        NSString *nat = [eg[@"nat_type"] length] ? eg[@"nat_type"] : @"-";
        [uRows addObject:@{
            @"id": @"egress_isp_nat",
            @"title": AGL(@"运营商 / NAT", @"ISP / NAT Type"),
            @"detail": [NSString stringWithFormat:@"%@ · %@", isp, nat],
        }];
    }

    if ([fb[@"enabled"] boolValue] || [fb[@"triggered"] boolValue]) {
        BOOL trig = [fb[@"triggered"] boolValue];
        [uRows addObject:@{
            @"id": @"uplink_fallback",
            @"title": AGL(@"故障回落备选", @"Failover Backup"),
            @"detail": [NSString stringWithFormat:@"%@ (%@)", fb[@"iface"] ?: @"-", trig ? AGL(@"已接管", @"Active") : AGL(@"待命", @"Standby")],
            @"color": trig ? [UIColor systemOrangeColor] : [UIColor secondaryLabelColor],
        }];
    }

    [uRows addObject:@{
        @"id": @"probe_egress",
        @"title": hasEgress ? AGL(@"重新探测公网出口与归属地", @"Re-probe WAN Egress & Geo") : AGL(@"探测公网出口与归属地", @"Probe WAN Egress & Geo"),
        @"detail": _probingEgress ? AGL(@"探测中…", @"Probing…") : @"",
        @"action": @YES,
    }];
    _uplinkRows = uRows;

    // --- Gateway Section Rows ---
    NSMutableArray<NSDictionary *> *gRows = [NSMutableArray array];
    NSString *fm = [gw[@"forward_mode"] ?: @"standby" uppercaseString];
    BOOL ipFwd = [gw[@"ip_forwarding"] boolValue];
    NSString *stage = _topology[@"hotspot_stage"] ?: @"off";
    [gRows addObject:@{
        @"id": @"gw_engine",
        @"title": AGL(@"转发引擎与内核状态", @"Engine & Kernel"),
        @"detail": [NSString stringWithFormat:@"%@ · %@ · %@",
                    fm,
                    AGHotspotStageTitle(stage),
                    ipFwd ? AGL(@"IP转发开", @"IP Fwd ON") : AGL(@"IP转发关", @"IP Fwd OFF")],
        @"color": ipFwd ? [UIColor secondaryLabelColor] : [UIColor systemRedColor],
    }];

    NSString *brCidr = [gw[@"bridge_ipv4_cidr"] length] ? gw[@"bridge_ipv4_cidr"] : ([gw[@"bridge_ipv4"] length] ? gw[@"bridge_ipv4"] : @"-");
    [gRows addObject:@{
        @"id": @"gw_bridge_subnet",
        @"title": AGL(@"热点网桥网段", @"Hotspot Subnet"),
        @"detail": [NSString stringWithFormat:@"%@ · %@", gw[@"bridge_if"] ?: @"bridge100", brCidr],
    }];

    if ([gw[@"bridge_ipv6"] length] > 0) {
        [gRows addObject:@{
            @"id": @"gw_bridge_v6",
            @"title": AGL(@"热点 IPv6 前缀", @"Hotspot IPv6"),
            @"detail": gw[@"bridge_ipv6"],
        }];
    }

    NSDictionary *dnsPath = [gw[@"dns_path"] isKindOfClass:[NSDictionary class]] ? gw[@"dns_path"] : nil;
    if (dnsPath) {
        NSString *dnsText = zh ? (dnsPath[@"zh"] ?: @"") : (dnsPath[@"en"] ?: @"");
        if (dnsText.length > 0) {
            [gRows addObject:@{
                @"id": @"gw_dns_path",
                @"title": AGL(@"DNS 解析路径", @"DNS Path"),
                @"detail": dnsText,
            }];
        }
    }

    BOOL hotspotActive = [_topology[@"hotspot_active"] boolValue];
    NSUInteger pfStates = [gw[@"active_pf_states"] unsignedIntegerValue];
    [gRows addObject:@{
        @"id": @"gw_pf_states",
        @"title": hotspotActive ? AGL(@"活跃 PF NAT 连接", @"Active PF NAT States") : AGL(@"本机活跃 PF 连接", @"Host Active PF States"),
        @"detail": [NSString stringWithFormat:AGL(@"%lu 条", @"%lu states"), (unsigned long)pfStates],
        @"color": (pfStates > 0) ? [UIColor systemBlueColor] : [UIColor secondaryLabelColor],
        @"disclosure": @YES,
    }];

    NSArray *members = [gw[@"bridge_members"] isKindOfClass:[NSArray class]] ? gw[@"bridge_members"] : @[];
    if (members.count > 0) {
        [gRows addObject:@{
            @"id": @"gw_members",
            @"title": AGL(@"网桥物理成员口", @"Bridge Members"),
            @"detail": [members componentsJoinedByString:@" · "],
        }];
    }

    NSArray *svcs = [gw[@"services"] isKindOfClass:[NSArray class]] ? gw[@"services"] : @[];
    if (svcs.count > 0) {
        NSMutableArray *names = [NSMutableArray array];
        for (NSDictionary *s in svcs) {
            [names addObject:(zh ? (s[@"zh"] ?: @"") : (s[@"en"] ?: @""))];
        }
        [gRows addObject:@{
            @"id": @"gw_services",
            @"title": AGL(@"已挂接服务", @"Active Services"),
            @"detail": [names componentsJoinedByString:@" · "],
            @"color": [UIColor systemIndigoColor],
        }];
    }
    _gatewayRows = gRows;
}

- (void)reloadTopology {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *err = nil;
        NSDictionary *resp = AGRpcCall(@"network.topology", @{}, &err);
        NSDictionary *res = [resp[@"result"] isKindOfClass:[NSDictionary class]] ? resp[@"result"] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_reachable = (err == nil && res != nil);
            if (res) self->_topology = res;
            [self rebuildSectionRows];
            [self.refreshControl endRefreshing];
            [self.tableView reloadData];
        });
    });
}

- (void)probeEgressNow {
    if (_probingEgress) return;
    _probingEgress = YES;
    NSString *uplinkIf = _topology[@"uplink"][@"iface"] ?: @"";

    UIActivityIndicatorView *spin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    [spin startAnimating];
    UIBarButtonItem *loadingItem = [[UIBarButtonItem alloc] initWithCustomView:spin];
    self.navigationItem.rightBarButtonItems = @[_copyBtn, loadingItem];
    self.navigationItem.prompt = AGL(@"正在探测公网出口与归属地…", @"Probing WAN egress & geo…");
    [self rebuildSectionRows];
    [self.tableView reloadData];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *params = uplinkIf.length ? @{ @"interface": uplinkIf } : @{};
        NSError *egErr = nil;
        NSDictionary *egResp = AGRpcCall(@"network.egress", params, &egErr);
        NSString *rpcErr = AGExtractRpcError(egResp, egErr);
        NSDictionary *egResult = [egResp[@"result"] isKindOfClass:[NSDictionary class]] ? egResp[@"result"] : nil;
        BOOL egOk = (rpcErr == nil && [egResult[@"ok"] boolValue]);

        NSDictionary *topoResp = AGRpcCall(@"network.topology", @{}, nil);
        NSDictionary *res = [topoResp[@"result"] isKindOfClass:[NSDictionary class]] ? topoResp[@"result"] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_probingEgress = NO;
            self.navigationItem.prompt = nil;
            self.navigationItem.rightBarButtonItems = @[self->_copyBtn, self->_egressBtn];
            if (res) {
                self->_topology = res;
            }
            [self rebuildSectionRows];
            [self.tableView reloadData];
            if (!egOk) {
                NSString *detail = rpcErr ?: (egResult[@"error"] ?: AGL(@"当前出口无法访问公网探测服务或请求超时。", @"Could not reach WAN geo/STUN probe servers via active uplink."));
                AGPresentErrorAlert(self, AGL(@"出口探测失败", @"Egress Probe Failed"), detail);
            }
        });
    });
}

- (void)copyMermaidGraph {
    if (!_topology) return;
    NSMutableString *m = [NSMutableString stringWithString:@"flowchart LR\n"];
    BOOL zh = AGAppIsZh();
    NSArray<NSDictionary *> *nodes = _topology[@"nodes"];
    NSArray<NSDictionary *> *edges = _topology[@"edges"];
    for (NSDictionary *n in nodes) {
        NSString *nid = n[@"id"] ?: @"n";
        NSString *lbl = zh ? (n[@"label_zh"] ?: nid) : (n[@"label_en"] ?: nid);
        NSString *ip = n[@"ip"] ?: @"";
        NSString *cc = n[@"country_badge"] ?: @"";
        NSString *tag = zh ? (n[@"ip_tag_zh"] ?: @"") : (n[@"ip_tag_en"] ?: @"");
        NSMutableArray *parts = [NSMutableArray arrayWithObject:lbl];
        if ([n[@"iface"] length]) [parts addObject:n[@"iface"]];
        if (ip.length) [parts addObject:ip];
        if (cc.length) [parts addObject:cc];
        else if (tag.length) [parts addObject:tag];
        NSString *safe = [[parts componentsJoinedByString:@" / "] stringByReplacingOccurrencesOfString:@"\"" withString:@"'"];
        [m appendFormat:@"  %@[\"%@\"]\n", nid, safe];
    }
    for (NSDictionary *e in edges) {
        NSString *from = e[@"from"] ?: @"";
        NSString *to = e[@"to"] ?: @"";
        NSString *lbl = [e[@"label"] isKindOfClass:[NSString class]] ? e[@"label"] : @"";
        BOOL dashed = [e[@"kind"] isEqualToString:@"fallback"] || [e[@"status"] isEqualToString:@"standby"] || [e[@"kind"] isEqualToString:@"blocked"];
        if (lbl.length > 0) {
            [m appendFormat:@"  %@ %@|%@| %@\n", from, dashed ? @"-.->" : @"-->", lbl, to];
        } else {
            [m appendFormat:@"  %@ %@ %@\n", from, dashed ? @"-.->" : @"-->", to];
        }
    }
    [UIPasteboard generalPasteboard].string = m;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"已复制 Mermaid 拓扑", @"Mermaid Copied")
                                                                message:AGL(@"可直接粘贴到 Markdown、Notion 或文档中渲染。", @"Paste into Markdown or docs to render.")
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"确定", @"OK") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

#pragma mark - Table Data Source

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return AGTopoSectionCount;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case AGTopoSectionAnomalies: {
            NSArray *a = _topology[@"anomalies"];
            return a.count ? AGL(@"链路诊断提醒", @"Diagnostics") : nil;
        }
        case AGTopoSectionUplink:   return AGL(@"上游出口与归属地", @"Uplink & Egress");
        case AGTopoSectionGateway:  return AGL(@"本机转发与核心参数", @"Gateway & Data Plane");
        case AGTopoSectionBranches: {
            NSArray *b = _topology[@"side_branches"];
            return b.count ? AGL(@"条件侧链与规则", @"Side Branches & Rules") : nil;
        }
        case AGTopoSectionClients: {
            NSInteger cnt = [_topology[@"clients"][@"total"] integerValue];
            return [NSString stringWithFormat:@"%@ (%ld)", AGL(@"下游接入终端", @"Downstream Clients"), (long)cnt];
        }
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == AGTopoSectionUplink && _topology) {
        NSDictionary *u = _topology[@"uplink"] ?: @{};
        NSDictionary *eg = u[@"egress"] ?: @{};
        BOOL hasEgress = [eg[@"public_ip"] length] > 0;
        BOOL multiEgress = [u[@"multi_egress_possible"] boolValue];
        if (hasEgress) {
            NSString *age = AGFormatRelativeAge([eg[@"cached_at"] longLongValue]);
            NSString *iface = [eg[@"interface"] length] ? eg[@"interface"] : (u[@"iface"] ?: @"default");
            if (multiEgress) {
                return [NSString stringWithFormat:AGL(@"公网出口经由 %@ 探测（%@）。代理/VPN 规则分流下不同目标可能走不同公网出口。",
                                                      @"Public IP probed via %@ (%@). Under rule-based VPN/proxy routing, different destinations may exit via different public IPs."),
                        iface, age];
            }
            return [NSString stringWithFormat:AGL(@"公网出口经由 %@ 探测（%@），切换网卡后不会混用缓存。",
                                                  @"Public IP probed via %@ (%@); cached strictly per interface."),
                    iface, age];
        }
        if (multiEgress) {
            return AGL(@"代理/VPN 隧道在规则分流下可能存在多个公网出口，点上方按钮可按需探测当前默认出口与 NAT 类型。",
                       @"Rule-based proxy/VPN tunnels may have multiple public exits; probe on demand to inspect the active egress & NAT type.");
        }
    }
    return nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (!_topology) return 0;
    switch (section) {
        case AGTopoSectionAnomalies: return [_topology[@"anomalies"] count];
        case AGTopoSectionUplink:    return (NSInteger)_uplinkRows.count;
        case AGTopoSectionGateway:   return (NSInteger)_gatewayRows.count;
        case AGTopoSectionBranches:  return [_topology[@"side_branches"] count];
        case AGTopoSectionClients:   return MAX((NSInteger)[_topology[@"clients"][@"items"] count], 1);
        default:                     return 0;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    BOOL zh = AGAppIsZh();
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;

    if (indexPath.section == AGTopoSectionAnomalies) {
        NSDictionary *a = _topology[@"anomalies"][indexPath.row];
        cell.textLabel.text = zh ? a[@"zh"] : a[@"en"];
        cell.textLabel.numberOfLines = 0;
        cell.textLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
        NSString *sev = a[@"severity"] ?: @"info";
        cell.textLabel.textColor = [sev isEqualToString:@"error"] ? [UIColor systemRedColor]
                                 : ([sev isEqualToString:@"warn"] ? [UIColor systemOrangeColor] : [UIColor secondaryLabelColor]);
        return cell;
    }

    if (indexPath.section == AGTopoSectionUplink || indexPath.section == AGTopoSectionGateway) {
        NSArray<NSDictionary *> *rows = (indexPath.section == AGTopoSectionUplink) ? _uplinkRows : _gatewayRows;
        NSDictionary *row = rows[indexPath.row];
        cell.textLabel.text = row[@"title"];
        cell.detailTextLabel.text = row[@"detail"];
        if ([row[@"action"] boolValue]) {
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.textLabel.textColor = [UIColor systemBlueColor];
        } else if ([row[@"disclosure"] boolValue]) {
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        }
        if ([row[@"color"] isKindOfClass:[UIColor class]]) {
            cell.detailTextLabel.textColor = row[@"color"];
        }
        return cell;
    }

    if (indexPath.section == AGTopoSectionBranches) {
        NSDictionary *br = _topology[@"side_branches"][indexPath.row];
        NSString *kind = br[@"kind"] ?: @"";
        BOOL canBypass = [kind isEqualToString:@"mitm"] || [kind isEqualToString:@"dns_override"];
        cell.selectionStyle = canBypass ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
        cell.accessoryType = canBypass ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
        cell.textLabel.text = zh ? br[@"zh"] : br[@"en"];
        cell.detailTextLabel.text = br[@"detail"] ?: @"";
        cell.detailTextLabel.textColor = [UIColor systemBlueColor];
        return cell;
    }

    // Clients section
    NSArray *items = _topology[@"clients"][@"items"];
    if (items.count == 0) {
        cell.textLabel.text = AGL(@"暂无接入设备", @"No connected clients");
        cell.textLabel.textColor = [UIColor secondaryLabelColor];
        return cell;
    }
    NSDictionary *c = items[indexPath.row];
    UITableViewCell *sub = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    BOOL blocked = [c[@"blocked"] boolValue];
    sub.textLabel.text = blocked ? [NSString stringWithFormat:@"%@ · %@", c[@"name"], AGL(@"已封禁", @"Blocked")] : c[@"name"];
    if (blocked) sub.textLabel.textColor = [UIColor systemRedColor];
    NSString *link = [c[@"link_kind"] isEqualToString:@"usb"] ? @"USB" : @"Wi-Fi";
    sub.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@ (%@) · ↓%@/s ↑%@/s",
                                c[@"ip"], link, c[@"port"] ?: @"ap1",
                                AGFormatBytes([c[@"rx_bps"] unsignedLongLongValue]),
                                AGFormatBytes([c[@"tx_bps"] unsignedLongLongValue])];
    sub.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    sub.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return sub;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == AGTopoSectionUplink && indexPath.row < (NSInteger)_uplinkRows.count) {
        NSString *rid = _uplinkRows[indexPath.row][@"id"];
        if ([rid isEqualToString:@"probe_egress"]) {
            [self probeEgressNow];
        } else if ([rid isEqualToString:@"uplink_adapter"]) {
            NSString *iface = _topology[@"uplink"][@"iface"] ?: @"";
            if (self.onOpenAdapter && iface.length > 0) self.onOpenAdapter(iface, self);
        }
    } else if (indexPath.section == AGTopoSectionGateway && indexPath.row < (NSInteger)_gatewayRows.count) {
        NSString *rid = _gatewayRows[indexPath.row][@"id"];
        if ([rid isEqualToString:@"gw_pf_states"]) {
            AGActiveConnectionsController *vc = [[AGActiveConnectionsController alloc] init];
            [self.navigationController pushViewController:vc animated:YES];
        }
    } else if (indexPath.section == AGTopoSectionBranches) {
        NSArray *branches = _topology[@"side_branches"];
        if (indexPath.row < (NSInteger)branches.count) {
            NSDictionary *br = branches[indexPath.row];
            NSString *kind = br[@"kind"] ?: @"";
            if ([kind isEqualToString:@"mitm"] || [kind isEqualToString:@"dns_override"]) {
                BOOL isMitm = [kind isEqualToString:@"mitm"];
                NSString *title = isMitm ? AGL(@"停用透明代理重定向？", @"Bypass MITM Redirect?") : AGL(@"停用 DNS 强制重定向？", @"Bypass DNS Override?");
                UIAlertController *ac = [UIAlertController alertControllerWithTitle:title
                                                                            message:AGL(@"将立即清除对应 PF 重定向规则以便排查对比。", @"Clears the active PF redirect rule immediately for A/B troubleshooting.")
                                                                     preferredStyle:UIAlertControllerStyleActionSheet];
                [ac addAction:[UIAlertAction actionWithTitle:AGL(@"立即停用 (Bypass)", @"Disable Now (Bypass)")
                                                       style:UIAlertActionStyleDestructive
                                                     handler:^(UIAlertAction *a) {
                    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                        NSError *err = nil;
                        NSDictionary *resp = AGRpcCall(isMitm ? @"redirect.clear" : @"dns_override.clear", @{}, &err);
                        NSString *msg = AGExtractRpcError(resp, err);
                        dispatch_async(dispatch_get_main_queue(), ^{
                            if (msg) AGPresentErrorAlert(self, AGL(@"操作失败", @"Action Failed"), msg);
                            [self reloadTopology];
                        });
                    });
                }]];
                [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
                [self presentViewController:ac animated:YES completion:nil];
            }
        }
    } else if (indexPath.section == AGTopoSectionClients) {
        NSArray *items = _topology[@"clients"][@"items"];
        if (indexPath.row < (NSInteger)items.count && self.onOpenClient) {
            self.onOpenClient(items[indexPath.row], self);
        }
    }
}

@end
