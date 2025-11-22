#import "AGDashboardController.h"
#import "AGActiveConnectionsController.h"
#import "AGAdapterDetailController.h"
#import "AGAdapterHelper.h"
#import "AGDebugCenterController.h"
#import "AGGatewayTuningController.h"
#import "AGHotspotWirelessController.h"
#import "AGNetToolsController.h"
#import "AGRpcClient.h"

typedef NS_ENUM(NSInteger, AGSection) {
    AGSectionOverview = 0,
    AGSectionAdapters,
    AGSectionClients,
    AGSectionOptions,
    AGSectionReset,
    AGSectionCount
};

@implementation AGDashboardController {
    NSDictionary *_status;
    NSDictionary *_config;
    NSArray<NSDictionary *> *_interfaces;
    NSArray<NSDictionary *> *_primaryAdapters;
    NSArray<NSDictionary *> *_clients;
    NSDictionary *_capture;
    NSTimer *_refreshTimer;
    NSTimer *_hotspotPollTimer;
    NSInteger _hotspotPollRemaining;
    NSNumber *_pendingHotspotTarget;
    BOOL _hasLoadedOnce;
    BOOL _daemonReachable;

    // Surge-style header card views
    UIView *_heroCard;
    UIView *_statusDot;
    UILabel *_heroStateLabel;
    UILabel *_heroRouteLabel;
    UILabel *_heroDownVal;
    UILabel *_heroUpVal;
    UILabel *_heroClientVal;
    UILabel *_heroBadgeLabel;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"AirGate";
    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(refreshData) forControlEvents:UIControlEventValueChanged];
    [self setupHeroHeader];
    [self refreshData];
}

- (void)setupHeroHeader {
    UIView *wrapper = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 134)];
    wrapper.autoresizingMask = UIViewAutoresizingFlexibleWidth;

    _heroCard = [[UIView alloc] init];
    _heroCard.translatesAutoresizingMaskIntoConstraints = NO;
    _heroCard.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    _heroCard.layer.cornerRadius = 14;
    [wrapper addSubview:_heroCard];

    _statusDot = [[UIView alloc] init];
    _statusDot.translatesAutoresizingMaskIntoConstraints = NO;
    _statusDot.layer.cornerRadius = 5;
    _statusDot.backgroundColor = [UIColor systemGrayColor];

    _heroStateLabel = [[UILabel alloc] init];
    _heroStateLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _heroStateLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    _heroStateLabel.text = AGL(@"待机中", @"Idle");

    _heroRouteLabel = [[UILabel alloc] init];
    _heroRouteLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _heroRouteLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightMedium];
    _heroRouteLabel.textColor = [UIColor secondaryLabelColor];
    _heroRouteLabel.textAlignment = NSTextAlignmentRight;

    _heroDownVal = [[UILabel alloc] init];
    _heroUpVal = [[UILabel alloc] init];
    _heroClientVal = [[UILabel alloc] init];

    UIStackView *metrics = [[UIStackView alloc] initWithArrangedSubviews:@[
        [self metricColumnWithTitle:AGL(@"下载", @"DOWN") valueLabel:_heroDownVal color:[UIColor systemGreenColor]],
        [self metricColumnWithTitle:AGL(@"上传", @"UP") valueLabel:_heroUpVal color:[UIColor systemBlueColor]],
        [self metricColumnWithTitle:AGL(@"设备", @"CLIENTS") valueLabel:_heroClientVal color:[UIColor labelColor]]
    ]];
    metrics.translatesAutoresizingMaskIntoConstraints = NO;
    metrics.axis = UILayoutConstraintAxisHorizontal;
    metrics.distribution = UIStackViewDistributionFillEqually;

    _heroBadgeLabel = [[UILabel alloc] init];
    _heroBadgeLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _heroBadgeLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
    _heroBadgeLabel.textColor = [UIColor systemOrangeColor];

    [_heroCard addSubview:_statusDot];
    [_heroCard addSubview:_heroStateLabel];
    [_heroCard addSubview:_heroRouteLabel];
    [_heroCard addSubview:metrics];
    [_heroCard addSubview:_heroBadgeLabel];

    [NSLayoutConstraint activateConstraints:@[
        [_heroCard.topAnchor constraintEqualToAnchor:wrapper.topAnchor constant:12],
        [_heroCard.leadingAnchor constraintEqualToAnchor:wrapper.leadingAnchor constant:20],
        [_heroCard.trailingAnchor constraintEqualToAnchor:wrapper.trailingAnchor constant:-20],
        [_heroCard.bottomAnchor constraintEqualToAnchor:wrapper.bottomAnchor constant:-4],

        [_statusDot.leadingAnchor constraintEqualToAnchor:_heroCard.leadingAnchor constant:14],
        [_statusDot.topAnchor constraintEqualToAnchor:_heroCard.topAnchor constant:17],
        [_statusDot.widthAnchor constraintEqualToConstant:10],
        [_statusDot.heightAnchor constraintEqualToConstant:10],

        [_heroStateLabel.leadingAnchor constraintEqualToAnchor:_statusDot.trailingAnchor constant:8],
        [_heroStateLabel.centerYAnchor constraintEqualToAnchor:_statusDot.centerYAnchor],

        [_heroRouteLabel.trailingAnchor constraintEqualToAnchor:_heroCard.trailingAnchor constant:-14],
        [_heroRouteLabel.centerYAnchor constraintEqualToAnchor:_statusDot.centerYAnchor],
        [_heroRouteLabel.leadingAnchor constraintGreaterThanOrEqualToAnchor:_heroStateLabel.trailingAnchor constant:8],

        [metrics.topAnchor constraintEqualToAnchor:_heroStateLabel.bottomAnchor constant:12],
        [metrics.leadingAnchor constraintEqualToAnchor:_heroCard.leadingAnchor constant:10],
        [metrics.trailingAnchor constraintEqualToAnchor:_heroCard.trailingAnchor constant:-10],

        [_heroBadgeLabel.topAnchor constraintEqualToAnchor:metrics.bottomAnchor constant:8],
        [_heroBadgeLabel.leadingAnchor constraintEqualToAnchor:_heroCard.leadingAnchor constant:14],
        [_heroBadgeLabel.trailingAnchor constraintEqualToAnchor:_heroCard.trailingAnchor constant:-14]
    ]];

    self.tableView.tableHeaderView = wrapper;
}

- (UIView *)metricColumnWithTitle:(NSString *)title valueLabel:(UILabel *)valLabel color:(UIColor *)color {
    UILabel *t = [[UILabel alloc] init];
    t.text = title;
    t.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
    t.textColor = [UIColor secondaryLabelColor];
    t.textAlignment = NSTextAlignmentCenter;

    valLabel.text = @"—";
    valLabel.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightSemibold];
    valLabel.textColor = color;
    valLabel.textAlignment = NSTextAlignmentCenter;

    UIStackView *sv = [[UIStackView alloc] initWithArrangedSubviews:@[valLabel, t]];
    sv.axis = UILayoutConstraintAxisVertical;
    sv.spacing = 2;
    return sv;
}

- (void)updateHeroHeader {
    BOOL enabled = [_config[@"enabled"] boolValue];
    BOOL hotspotActive = [_status[@"hotspot_active"] boolValue];
    NSString *stage = [_status[@"hotspot_stage"] isKindOfClass:[NSString class]] ? _status[@"hotspot_stage"] : (hotspotActive ? @"ready" : @"off");
    NSString *resolved = _status[@"resolved_uplink"] ?: @"";
    NSString *uplinkLabel = AGAdapterShortLabel(resolved, _interfaces);

    if (_hasLoadedOnce && !_daemonReachable) {
        _statusDot.backgroundColor = [UIColor systemRedColor];
        _heroStateLabel.text = AGL(@"守护进程离线", @"Daemon Offline");
        _heroRouteLabel.text = @"airgated";
    } else if (_pendingHotspotTarget != nil) {
        _statusDot.backgroundColor = [UIColor systemOrangeColor];
        _heroStateLabel.text = _pendingHotspotTarget.boolValue ? AGL(@"正在开启热点…", @"Starting Hotspot…") : AGL(@"正在关闭热点…", @"Stopping Hotspot…");
        _heroRouteLabel.text = AGHotspotStageTitle(stage);
    } else if (!enabled) {
        _statusDot.backgroundColor = [UIColor systemGrayColor];
        _heroStateLabel.text = AGL(@"已停用", @"Disabled");
        _heroRouteLabel.text = AGL(@"系统原生模式", @"Native Mode");
    } else if ([stage isEqualToString:@"no_forwarding"] || [stage isEqualToString:@"waiting_bridge"] || [stage isEqualToString:@"starting_ap"]) {
        _statusDot.backgroundColor = [UIColor systemOrangeColor];
        _heroStateLabel.text = AGHotspotStageTitle(stage);
        _heroRouteLabel.text = [NSString stringWithFormat:@"%@ · %@", AGL(@"出口", @"Uplink"), uplinkLabel];
    } else if (hotspotActive) {
        _statusDot.backgroundColor = [UIColor systemGreenColor];
        _heroStateLabel.text = AGL(@"转发运行中", @"Active");
        _heroRouteLabel.text = [NSString stringWithFormat:@"%@ → %@", uplinkLabel, AGL(@"热点", @"AP")];
    } else {
        _statusDot.backgroundColor = [UIColor systemBlueColor];
        _heroStateLabel.text = AGL(@"待机中", @"Standby");
        _heroRouteLabel.text = [NSString stringWithFormat:@"%@ · %@", AGL(@"出口", @"Uplink"), uplinkLabel];
    }

    NSDictionary *t = _status[@"traffic"];
    if ([_config[@"telemetry"][@"enabled"] boolValue] && t) {
        _heroDownVal.text = [NSString stringWithFormat:@"%@/s", AGFormatBytes([t[@"client_down_bps"] unsignedLongLongValue])];
        _heroUpVal.text = [NSString stringWithFormat:@"%@/s", AGFormatBytes([t[@"client_up_bps"] unsignedLongLongValue])];
    } else {
        _heroDownVal.text = @"—";
        _heroUpVal.text = @"—";
    }
    _heroClientVal.text = [NSString stringWithFormat:@"%lu", (unsigned long)_clients.count];

    NSMutableArray<NSString *> *badges = [NSMutableArray array];
    if ([_status[@"redirect_count"] integerValue] > 0) [badges addObject:@"MITM"];
    if ([_status[@"dns_override_count"] integerValue] > 0) [badges addObject:AGL(@"DNS接管", @"DNS")];
    if ([_status[@"port_forward_count"] integerValue] > 0) [badges addObject:AGL(@"端口转发", @"DNAT")];
    if ([_status[@"capture_active"] boolValue]) [badges addObject:AGL(@"抓包中", @"PCAP")];
    if ([_status[@"dns_snoop_active"] boolValue]) [badges addObject:AGL(@"DNS监听", @"SNOOP")];
    if ([_status[@"failover"][@"triggered"] boolValue]) [badges addObject:AGL(@"已故障转移", @"FAILOVER")];
    _heroBadgeLabel.text = badges.count ? [badges componentsJoinedByString:@"  ·  "] : @"";
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshData];
    // Foreground-only lightweight refresh timer (zero background CPU)
    _refreshTimer = [NSTimer scheduledTimerWithTimeInterval:2.5
                                                     target:self
                                                   selector:@selector(refreshData)
                                                   userInfo:nil
                                                    repeats:YES];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [_refreshTimer invalidate];
    _refreshTimer = nil;
    [_hotspotPollTimer invalidate];
    _hotspotPollTimer = nil;
}

- (void)refreshData {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *stErr = nil;
        NSDictionary *stResp = AGRpcCall(@"gateway.status", @{}, &stErr);
        NSDictionary *st = stResp[@"result"];
        BOOL reachable = (stErr == nil && [st isKindOfClass:[NSDictionary class]]);
        NSDictionary *cfg = reachable ? AGRpcCall(@"config.get", @{}, nil)[@"result"] : nil;
        NSArray *ifs = reachable ? AGRpcCall(@"network.interfaces", @{}, nil)[@"result"][@"interfaces"] : nil;
        NSArray *cls = reachable ? AGRpcCall(@"clients.list", @{}, nil)[@"result"][@"clients"] : nil;
        NSDictionary *cap = reachable ? AGRpcCall(@"capture.status", @{}, nil)[@"result"] : nil;

        NSString *resolved = st[@"resolved_uplink"] ?: @"";
        NSMutableArray<NSDictionary *> *primary = [NSMutableArray array];
        for (NSDictionary *iface in ifs) {
            if (AGIsPrimaryAdapter(iface, resolved)) {
                [primary addObject:iface];
            }
        }
        // Sort primary adapters: Wi-Fi -> VPN -> USB -> Cellular -> Bridge
        NSDictionary<NSString *, NSNumber *> *order = @{
            @"wifi": @0, @"vpn": @1, @"usb": @2, @"cellular": @3, @"bridge": @4
        };
        [primary sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            NSInteger oa = order[a[@"kind"]] ? [order[a[@"kind"]] integerValue] : 9;
            NSInteger ob = order[b[@"kind"]] ? [order[b[@"kind"]] integerValue] : 9;
            if (oa != ob) return oa < ob ? NSOrderedAscending : NSOrderedDescending;
            return [a[@"name"] compare:b[@"name"]];
        }];

        dispatch_async(dispatch_get_main_queue(), ^{
            self->_hasLoadedOnce = YES;
            self->_daemonReachable = reachable;
            if (reachable) {
                self->_status = st ?: @{};
                self->_config = cfg ?: @{};
                self->_interfaces = ifs ?: @[];
                self->_primaryAdapters = primary;
                self->_clients = cls ?: @[];
                self->_capture = cap ?: @{};
            }
            [self updateHeroHeader];
            [self.refreshControl endRefreshing];
            [self.tableView reloadData];
        });
    });
}

- (void)rpcSetConfig:(NSDictionary *)patch {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *err = nil;
        NSDictionary *resp = AGRpcCall(@"config.set", patch, &err);
        NSString *errMsg = AGExtractRpcError(resp, err);
        if (errMsg) {
            AGPresentErrorAlert(self, AGL(@"设置未生效", @"Update Failed"), errMsg);
        }
        [self refreshData];
    });
}

#pragma mark - Table Data Source

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return AGSectionCount;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case AGSectionOverview: return AGL(@"网关总览", @"Gateway Overview");
        case AGSectionAdapters: return AGL(@"网络适配器", @"Network Adapters");
        case AGSectionClients:  return [NSString stringWithFormat:@"%@ (%lu)", AGL(@"在线客户端", @"Connected Clients"), (unsigned long)_clients.count];
        case AGSectionOptions:  return AGL(@"高级选项与调试", @"Options & Diagnostics");
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == AGSectionOverview) {
        NSString *mode = _config[@"uplink"][@"mode"] ?: @"wifi";
        if ([mode isEqualToString:@"auto"]) {
            return AGL(@"自动切换优先级：USB 网卡 → VPN 隧道 → Wi-Fi → 蜂窝数据。",
                       @"Auto priority: USB Ethernet → VPN Tunnel → Wi-Fi → Cellular.");
        }
        return nil;
    }
    if (section == AGSectionAdapters) {
        return AGL(@"点击任意适配器可查看详情、流量统计或直接指定为热点出口。",
                   @"Tap any adapter to inspect addresses, counters, or pin it as hotspot uplink.");
    }
    if (section == AGSectionClients) {
        if (_clients.count > 0 && ![_config[@"telemetry"][@"enabled"] boolValue]) {
            return AGL(@"开启下方「流量与网速统计」后，可显示每台设备的实时网速与累计流量。",
                       @"Enable \"Traffic & Speed Stats\" below to view per-client live speed and total usage.");
        }
        return nil;
    }
    if (section == AGSectionOptions) {
        return AGL(@"「无蜂窝时允许开启热点」用于在关闭蜂窝数据或无 SIM 卡时开启个人热点。流量统计默认关闭以节省电量。",
                   @"\"Allow Hotspot Without Cellular\" permits starting Personal Hotspot when cellular data is off or no SIM is present.");
    }
    return nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case AGSectionOverview: return [_config[@"telemetry"][@"enabled"] boolValue] ? 6 : 4;
        case AGSectionAdapters: return (NSInteger)_primaryAdapters.count + 1;
        case AGSectionClients:  return MAX((NSInteger)_clients.count, 1);
        case AGSectionOptions:  return 8;
        case AGSectionReset:    return 1;
        default: return 0;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSString *resolved = _status[@"resolved_uplink"] ?: @"";
    BOOL hotspotActive = [_status[@"hotspot_active"] boolValue];

    if (indexPath.section == AGSectionOverview) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;

        if (indexPath.row == 0) {
            cell.textLabel.text = AGL(@"启用 AirGate", @"Enable AirGate");
            UISwitch *sw = [[UISwitch alloc] init];
            sw.on = [_config[@"enabled"] boolValue];
            [sw addTarget:self action:@selector(toggleEnabled:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
        } else if (indexPath.row == 1) {
            cell.textLabel.text = AGL(@"个人热点", @"Personal Hotspot");
            if (_pendingHotspotTarget != nil) {
                UIActivityIndicatorView *spin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
                [spin startAnimating];
                cell.accessoryView = spin;
            } else {
                UISwitch *sw = [[UISwitch alloc] init];
                BOOL actualOn = [_status[@"hotspot_service_enabled"] boolValue] || hotspotActive;
                sw.on = actualOn;
                [sw addTarget:self action:@selector(toggleHotspot:) forControlEvents:UIControlEventValueChanged];
                cell.accessoryView = sw;
            }
        } else if (indexPath.row == 2) {
            cell.textLabel.text = AGL(@"转发路径", @"Forwarding");
            NSString *uplinkLabel = AGAdapterShortLabel(resolved, _interfaces);
            NSString *stage = [_status[@"hotspot_stage"] isKindOfClass:[NSString class]] ? _status[@"hotspot_stage"] : (hotspotActive ? @"ready" : @"off");
            if ([stage isEqualToString:@"ready"]) {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ → %@", uplinkLabel, AGL(@"热点", @"Hotspot")];
                cell.detailTextLabel.textColor = [UIColor systemGreenColor];
            } else if ([stage isEqualToString:@"starting_ap"] || [stage isEqualToString:@"waiting_bridge"] || [stage isEqualToString:@"no_forwarding"]) {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", AGHotspotStageTitle(stage), uplinkLabel];
                cell.detailTextLabel.textColor = [UIColor systemOrangeColor];
            } else {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", AGL(@"热点未开", @"Idle"), uplinkLabel];
            }
        } else if (indexPath.row == 3) {
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.textLabel.text = AGL(@"出口策略", @"Uplink Policy");
            NSString *mode = _config[@"uplink"][@"mode"] ?: @"wifi";
            cell.detailTextLabel.text = [mode isEqualToString:@"interface"]
                ? [NSString stringWithFormat:@"%@ (%@)", AGUplinkModeTitle(mode), _config[@"uplink"][@"interface"] ?: @""]
                : AGUplinkModeTitle(mode);
        } else if (indexPath.row == 4) {
            cell.textLabel.text = AGL(@"热点共享网速", @"Hotspot Speed");
            NSDictionary *t = _status[@"traffic"];
            uint64_t downBps = [t[@"client_down_bps"] unsignedLongLongValue];
            uint64_t upBps = [t[@"client_up_bps"] unsignedLongLongValue];
            cell.detailTextLabel.text = [NSString stringWithFormat:@"↓%@/s  ↑%@/s",
                                         AGFormatBytes(downBps), AGFormatBytes(upBps)];
        } else {
            cell.textLabel.text = AGL(@"本次热点总流量", @"Hotspot Session Total");
            NSDictionary *t = _status[@"traffic"];
            uint64_t downTot = [t[@"session_down_bytes"] unsignedLongLongValue];
            uint64_t upTot = [t[@"session_up_bytes"] unsignedLongLongValue];
            cell.detailTextLabel.text = [NSString stringWithFormat:@"↓%@  ↑%@",
                                         AGFormatBytes(downTot), AGFormatBytes(upTot)];
        }
        return cell;
    }

    if (indexPath.section == AGSectionAdapters) {
        if (indexPath.row < (NSInteger)_primaryAdapters.count) {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
            NSDictionary *iface = _primaryAdapters[indexPath.row];
            NSString *name = iface[@"name"] ?: @"";
            BOOL isActiveUplink = resolved.length > 0 && [name isEqualToString:resolved];
            BOOL isActiveBridge = [name isEqualToString:@"bridge100"] && hotspotActive;

            cell.textLabel.text = AGAdapterDisplayName(iface);
            cell.detailTextLabel.text = AGAdapterSubtitle(iface, resolved, hotspotActive);
            cell.detailTextLabel.textColor = (isActiveUplink || isActiveBridge)
                ? [UIColor systemGreenColor]
                : [UIColor secondaryLabelColor];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }

        NSUInteger activeCount = 0;
        for (NSDictionary *iface in _interfaces) {
            if (AGAdapterGroupBucket(iface, resolved) == 0) activeCount++;
        }
        UITableViewCell *allCell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        allCell.textLabel.text = AGL(@"全部系统网络接口", @"All System Interfaces");
        allCell.textLabel.textColor = [UIColor systemBlueColor];
        allCell.detailTextLabel.text = [NSString stringWithFormat:AGL(@"活跃 %lu / 共 %lu", @"%lu active / %lu"),
                                        (unsigned long)activeCount, (unsigned long)_interfaces.count];
        allCell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return allCell;
    }

    if (indexPath.section == AGSectionClients) {
        if (_clients.count == 0) {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
            cell.textLabel.text = AGL(@"暂无接入设备", @"No connected clients");
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        NSDictionary *c = _clients[indexPath.row];
        NSString *alias = c[@"alias"] ?: @"";
        NSString *rawHost = c[@"hostname"] ?: @"";
        NSString *vendor = c[@"vendor"] ?: @"";
        NSString *displayName = alias.length ? alias : (rawHost.length ? rawHost : (vendor.length ? vendor : c[@"ip"]));
        BOOL blocked = [c[@"blocked"] boolValue];
        BOOL telOn = [_config[@"telemetry"][@"enabled"] boolValue];

        if (telOn) {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
            cell.textLabel.text = blocked ? [NSString stringWithFormat:@"%@ · %@", displayName, AGL(@"已封禁", @"Blocked")] : displayName;
            if (blocked) cell.textLabel.textColor = [UIColor systemRedColor];
            NSString *speed = [NSString stringWithFormat:@"↓%@/s ↑%@/s",
                               AGFormatBytes([c[@"rx_bps"] unsignedLongLongValue]),
                               AGFormatBytes([c[@"tx_bps"] unsignedLongLongValue])];
            NSString *total = [NSString stringWithFormat:@"↓%@ ↑%@",
                               AGFormatBytes([c[@"rx_bytes"] unsignedLongLongValue]),
                               AGFormatBytes([c[@"tx_bytes"] unsignedLongLongValue])];
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@ · %@ %@", c[@"ip"], speed, AGL(@"总计", @"Total"), total];
            cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }

        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        cell.textLabel.text = displayName;
        cell.detailTextLabel.text = blocked
            ? [NSString stringWithFormat:@"%@ · %@", c[@"ip"], AGL(@"已封禁", @"Blocked")]
            : c[@"ip"];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }

    if (indexPath.section == AGSectionReset) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.textLabel.text = AGL(@"恢复默认设置", @"Reset to Defaults");
        cell.textLabel.textColor = [UIColor systemRedColor];
        cell.textLabel.textAlignment = NSTextAlignmentCenter;
        return cell;
    }

    // AGSectionOptions
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    if (indexPath.row == 0) {
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.textLabel.text = AGL(@"热点无线设置", @"Hotspot Wireless");
        NSString *band = [_config[@"hotspot"][@"band"] isEqualToString:@"2.4ghz"] ? @"2.4 GHz" : @"5 GHz";
        NSInteger mh = [_config[@"hotspot"][@"max_hosts"] integerValue];
        cell.detailTextLabel.text = mh > 0
            ? [NSString stringWithFormat:@"%@ · %@ %ld", band, AGL(@"上限", @"Max"), (long)mh]
            : [NSString stringWithFormat:@"%@ · %@", band, AGL(@"密码 / 频段", @"Pass / Band")];
    } else if (indexPath.row == 1) {
        cell.textLabel.text = AGL(@"出口断网自动切换", @"Uplink Auto-Failover");
        UISwitch *sw = [[UISwitch alloc] init];
        sw.on = [_config[@"uplink"][@"failover_enabled"] boolValue];
        [sw addTarget:self action:@selector(toggleFailover:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
    } else if (indexPath.row == 2) {
        cell.textLabel.text = AGL(@"无蜂窝时允许开启热点", @"Allow Hotspot Without Cellular");
        UISwitch *sw = [[UISwitch alloc] init];
        sw.on = [_config[@"uplink"][@"allow_offline_cellular"] boolValue];
        [sw addTarget:self action:@selector(toggleOffline:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
    } else if (indexPath.row == 3) {
        cell.textLabel.text = AGL(@"流量与网速统计", @"Traffic & Speed Stats");
        UISwitch *sw = [[UISwitch alloc] init];
        sw.on = [_config[@"telemetry"][@"enabled"] boolValue];
        [sw addTarget:self action:@selector(toggleTelemetry:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
    } else if (indexPath.row == 4) {
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.textLabel.text = AGL(@"活跃连接表", @"Active Connections");
        cell.textLabel.textColor = [UIColor systemBlueColor];
        cell.detailTextLabel.text = AGL(@"内核 PF / NAT 会话", @"Kernel PF / NAT");
    } else if (indexPath.row == 5) {
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.textLabel.text = AGL(@"内核网关调优", @"Kernel Gateway Tuning");
        cell.textLabel.textColor = [UIColor systemBlueColor];
        cell.detailTextLabel.text = @"TTL / MSS / ECN / TFO";
    } else if (indexPath.row == 6) {
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.textLabel.text = AGL(@"流量调试与抓包", @"Traffic & Capture");
        cell.textLabel.textColor = [UIColor systemBlueColor];
        NSInteger activeMods = ([_status[@"redirect_count"] integerValue] > 0 ? 1 : 0)
                             + ([_status[@"dns_override_count"] integerValue] > 0 ? 1 : 0)
                             + ([_status[@"port_forward_count"] integerValue] > 0 ? 1 : 0)
                             + ([_status[@"capture_active"] boolValue] ? 1 : 0)
                             + ([_status[@"dns_snoop_active"] boolValue] ? 1 : 0);
        cell.detailTextLabel.text = activeMods > 0
            ? [NSString stringWithFormat:AGL(@"%ld 项运行中", @"%ld active"), (long)activeMods]
            : AGL(@"MITM / DNS / 抓包", @"MITM / DNS / PCAP");
        if (activeMods > 0) cell.detailTextLabel.textColor = [UIColor systemGreenColor];
    } else {
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.textLabel.text = AGL(@"网络诊断工具箱", @"Network Diagnostics");
        cell.detailTextLabel.text = AGL(@"路由 / DNS / 测速", @"Route / DNS / Probe");
        cell.textLabel.textColor = [UIColor systemBlueColor];
    }
    return cell;
}

#pragma mark - Actions

- (void)toggleEnabled:(UISwitch *)sw {
    [self rpcSetConfig:@{ @"enabled": @(sw.on) }];
}

- (void)toggleHotspot:(UISwitch *)sw {
    BOOL target = sw.on;
    _pendingHotspotTarget = @(target);
    [_hotspotPollTimer invalidate];
    _hotspotPollTimer = nil;
    [self updateHeroHeader];
    [self.tableView reloadData];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *err = nil;
        NSDictionary *resp = AGRpcCall(@"hotspot.set", @{ @"enabled": @(target) }, &err);
        NSString *errMsg = AGExtractRpcError(resp, err);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (errMsg) {
                self->_pendingHotspotTarget = nil;
                [self refreshData];
                AGPresentErrorAlert(self, AGL(@"个人热点切换失败", @"Hotspot Toggle Failed"), errMsg);
                return;
            }
            NSDictionary *res = [resp[@"result"] isKindOfClass:[NSDictionary class]] ? resp[@"result"] : nil;
            NSString *stage = [res[@"stage"] isKindOfClass:[NSString class]] ? res[@"stage"] : nil;
            if ((target && [stage isEqualToString:@"ready"]) || (!target && [stage isEqualToString:@"off"])) {
                self->_pendingHotspotTarget = nil;
                [self refreshData];
                return;
            }
            [self startHotspotStagePolling];
        });
    });
}

- (void)startHotspotStagePolling {
    [_hotspotPollTimer invalidate];
    _hotspotPollRemaining = 12; // ~4.8s
    _hotspotPollTimer = [NSTimer scheduledTimerWithTimeInterval:0.4
                                                         target:self
                                                       selector:@selector(pollHotspotStageTick)
                                                       userInfo:nil
                                                        repeats:YES];
}

- (void)pollHotspotStageTick {
    if (_pendingHotspotTarget == nil) {
        [_hotspotPollTimer invalidate];
        _hotspotPollTimer = nil;
        return;
    }
    BOOL target = _pendingHotspotTarget.boolValue;
    _hotspotPollRemaining--;
    BOOL isLast = (_hotspotPollRemaining <= 0);

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *err = nil;
        NSDictionary *resp = AGRpcCall(@"gateway.status", @{}, &err);
        NSDictionary *st = [resp[@"result"] isKindOfClass:[NSDictionary class]] ? resp[@"result"] : nil;
        NSString *stage = [st[@"hotspot_stage"] isKindOfClass:[NSString class]] ? st[@"hotspot_stage"] : @"off";
        BOOL reached = target ? [stage isEqualToString:@"ready"] : [stage isEqualToString:@"off"];

        dispatch_async(dispatch_get_main_queue(), ^{
            if (st) {
                self->_status = st;
            }
            if (reached || isLast) {
                [self->_hotspotPollTimer invalidate];
                self->_hotspotPollTimer = nil;
                self->_pendingHotspotTarget = nil;
                [self refreshData];
                if (!reached) {
                    NSString *msg = err ? (err.localizedDescription ?: AGL(@"无法连接 airgated", @"Cannot reach airgated"))
                                        : AGHotspotStageStallMessage(stage, target);
                    AGPresentErrorAlert(self, AGL(@"个人热点未就绪", @"Hotspot Not Ready"), msg);
                }
            } else {
                [self updateHeroHeader];
                [self.tableView reloadData];
            }
        });
    });
}

- (void)toggleFailover:(UISwitch *)sw {
    [self rpcSetConfig:@{ @"uplink": @{ @"failover_enabled": @(sw.on) } }];
}

- (void)toggleOffline:(UISwitch *)sw {
    [self rpcSetConfig:@{ @"uplink": @{ @"allow_offline_cellular": @(sw.on) } }];
}

- (void)toggleTelemetry:(UISwitch *)sw {
    [self rpcSetConfig:@{ @"telemetry": @{ @"enabled": @(sw.on) } }];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSString *resolved = _status[@"resolved_uplink"] ?: @"";
    BOOL hotspotActive = [_status[@"hotspot_active"] boolValue];

    if (indexPath.section == AGSectionOverview && indexPath.row == 3) {
        [self presentUplinkPicker];
    } else if (indexPath.section == AGSectionAdapters) {
        __weak typeof(self) weakSelf = self;
        if (indexPath.row < (NSInteger)_primaryAdapters.count) {
            AGAdapterDetailController *vc = [[AGAdapterDetailController alloc] initWithAdapter:_primaryAdapters[indexPath.row]
                                                                                resolvedUplink:resolved
                                                                                 hotspotActive:hotspotActive
                                                                                    onModified:^{ [weakSelf refreshData]; }];
            [self.navigationController pushViewController:vc animated:YES];
        } else {
            AGAllAdaptersController *vc = [[AGAllAdaptersController alloc] initWithInterfaces:_interfaces
                                                                               resolvedUplink:resolved
                                                                                hotspotActive:hotspotActive
                                                                                   onModified:^{ [weakSelf refreshData]; }];
            [self.navigationController pushViewController:vc animated:YES];
        }
    } else if (indexPath.section == AGSectionClients && _clients.count > 0) {
        [self presentClientDetail:_clients[indexPath.row]];
    } else if (indexPath.section == AGSectionOptions && indexPath.row == 0) {
        __weak typeof(self) weakSelf = self;
        AGHotspotWirelessController *vc = [[AGHotspotWirelessController alloc] initWithOnModified:^{
            [weakSelf refreshData];
        }];
        [self.navigationController pushViewController:vc animated:YES];
    } else if (indexPath.section == AGSectionOptions && indexPath.row == 4) {
        AGActiveConnectionsController *vc = [[AGActiveConnectionsController alloc] init];
        [self.navigationController pushViewController:vc animated:YES];
    } else if (indexPath.section == AGSectionOptions && indexPath.row == 5) {
        AGGatewayTuningController *vc = [[AGGatewayTuningController alloc] init];
        [self.navigationController pushViewController:vc animated:YES];
    } else if (indexPath.section == AGSectionOptions && indexPath.row == 6) {
        AGDebugCenterController *vc = [[AGDebugCenterController alloc] init];
        [self.navigationController pushViewController:vc animated:YES];
    } else if (indexPath.section == AGSectionOptions && indexPath.row == 7) {
        AGNetToolsController *vc = [[AGNetToolsController alloc] init];
        [self.navigationController pushViewController:vc animated:YES];
    } else if (indexPath.section == AGSectionReset) {
        [self confirmSystemReset];
    }
}

- (void)confirmSystemReset {
    NSString *msg = AGL(@"将重置所有 AirGate 设置为默认值，清除透明重定向、DNS 接管、端口转发与设备封禁规则，并停止抓包和监听。个人热点及系统网络将恢复由 iOS 系统默认控制。",
                        @"Reset all AirGate settings to defaults, clear PF rules, stop capture/snooping, and hand Personal Hotspot and networking back to iOS default control.");
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"恢复默认设置", @"Reset to Defaults")
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"确认重置", @"Reset") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *err = nil;
            NSDictionary *resp = AGRpcCall(@"system.reset", @{}, &err);
            NSString *errMsg = AGExtractRpcError(resp, err);
            if (errMsg) AGPresentErrorAlert(self, AGL(@"重置失败", @"Reset Failed"), errMsg);
            [self refreshData];
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentClientDetail:(NSDictionary *)client {
    NSString *ip = client[@"ip"] ?: @"";
    NSString *mac = client[@"mac"] ?: @"";
    NSString *alias = client[@"alias"] ?: @"";
    NSString *host = [client[@"hostname"] length] ? client[@"hostname"] : @"-";
    NSString *vendor = [client[@"vendor"] length] ? client[@"vendor"] : @"-";
    NSString *iface = client[@"interface"] ?: @"bridge100";
    BOOL blocked = [client[@"blocked"] boolValue];

    NSString *info = [NSString stringWithFormat:@"%@: %@\n%@: %@\nIP: %@\nMAC: %@\n%@: %@\n%@: %@",
                      AGL(@"主机名", @"Hostname"), host,
                      AGL(@"厂商", @"Vendor"), vendor,
                      ip, mac.length ? mac : @"-",
                      AGL(@"网卡", @"Interface"), iface,
                      AGL(@"状态", @"Status"), blocked ? AGL(@"已封禁", @"Blocked") : AGL(@"正常", @"Active")];
    unsigned long long leaseExp = [client[@"lease_expiry"] unsignedLongLongValue];
    if (leaseExp > 0) {
        NSDate *expDate = [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)leaseExp];
        NSDateFormatter *df = [[NSDateFormatter alloc] init];
        df.dateFormat = @"MM-dd HH:mm";
        info = [info stringByAppendingFormat:@"\n%@: %@", AGL(@"DHCP 租约到期", @"DHCP Lease Until"), [df stringFromDate:expDate]];
    }
    if ([_config[@"telemetry"][@"enabled"] boolValue]) {
        info = [info stringByAppendingFormat:@"\n%@: ↓%@/s ↑%@/s\n%@: ↓%@ ↑%@",
                AGL(@"实时网速", @"Live Speed"),
                AGFormatBytes([client[@"rx_bps"] unsignedLongLongValue]),
                AGFormatBytes([client[@"tx_bps"] unsignedLongLongValue]),
                AGL(@"累计流量", @"Total Usage"),
                AGFormatBytes([client[@"rx_bytes"] unsignedLongLongValue]),
                AGFormatBytes([client[@"tx_bytes"] unsignedLongLongValue])];
    }

    NSString *title = alias.length ? alias : ([host isEqualToString:@"-"] ? ip : host);
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title
                                                                message:info
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    if (mac.length > 0) {
        [ac addAction:[UIAlertAction actionWithTitle:AGL(@"修改设备备注", @"Rename Client")
                                               style:UIAlertActionStyleDefault
                                             handler:^(UIAlertAction *action) {
            [self promptRenameClientMac:mac currentAlias:alias];
        }]];
    }
    if (mac.length > 0 && ip.length > 0) {
        [ac addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:AGL(@"固定内网 IP (%@)", @"Pin Static IP (%@)"), ip]
                                               style:UIAlertActionStyleDefault
                                             handler:^(UIAlertAction *action) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSError *err = nil;
                NSDictionary *resp = AGRpcCall(@"dhcp.static.add", @{
                    @"mac": mac,
                    @"ip": ip,
                    @"name": (alias.length ? alias : (client[@"hostname"] ?: @""))
                }, &err);
                NSString *errMsg = AGExtractRpcError(resp, err);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (errMsg) {
                        AGPresentErrorAlert(self, AGL(@"固定 IP 失败", @"Pin IP Failed"), errMsg);
                    } else {
                        UIAlertController *ok = [UIAlertController alertControllerWithTitle:AGL(@"已固定内网 IP", @"Static IP Pinned")
                                                                                    message:[NSString stringWithFormat:@"%@ → %@", mac, ip]
                                                                             preferredStyle:UIAlertControllerStyleAlert];
                        [ok addAction:[UIAlertAction actionWithTitle:AGL(@"确定", @"OK") style:UIAlertActionStyleDefault handler:nil]];
                        [self presentViewController:ok animated:YES completion:nil];
                    }
                });
            });
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"复制 IP", @"Copy IP")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *action) {
        [UIPasteboard generalPasteboard].string = ip;
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"为此设备配置透明重定向", @"Redirect Traffic for Client")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *action) {
        [self presentRedirectPromptForClient:ip];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:(blocked ? AGL(@"解除封禁", @"Unblock Client") : AGL(@"封禁此设备", @"Block Client"))
                                           style:(blocked ? UIAlertActionStyleDefault : UIAlertActionStyleDestructive)
                                         handler:^(UIAlertAction *action) {
        NSString *method = blocked ? @"clients.unblock" : @"clients.block";
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *err = nil;
            NSDictionary *resp = AGRpcCall(method, @{ @"ip": ip }, &err);
            NSString *errMsg = AGExtractRpcError(resp, err);
            if (errMsg) AGPresentErrorAlert(self, AGL(@"操作失败", @"Action Failed"), errMsg);
            [self refreshData];
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptRenameClientMac:(NSString *)mac currentAlias:(NSString *)currentAlias {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"设备备注", @"Client Alias")
                                                                message:[NSString stringWithFormat:@"MAC: %@", mac]
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = AGL(@"留空则清除备注", @"Leave empty to clear");
        tf.text = currentAlias;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"保存", @"Save") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *val = ac.textFields[0].text ?: @"";
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *err = nil;
            NSDictionary *resp = AGRpcCall(@"clients.rename", @{ @"mac": mac, @"alias": val }, &err);
            NSString *errMsg = AGExtractRpcError(resp, err);
            if (errMsg) AGPresentErrorAlert(self, AGL(@"保存失败", @"Save Failed"), errMsg);
            [self refreshData];
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentUplinkPicker {
    NSString *activeVpn = nil;
    for (NSDictionary *iface in _interfaces) {
        if ([iface[@"name"] hasPrefix:@"utun"] && [iface[@"up"] boolValue] && [iface[@"running"] boolValue] && [iface[@"ipv4"] length] > 0) {
            activeVpn = iface[@"name"];
            break;
        }
    }
    NSString *vpnTitle = activeVpn
        ? [NSString stringWithFormat:AGL(@"VPN / 代理隧道 (当前: %@)", @"VPN / Proxy (Active: %@)"), activeVpn]
        : AGL(@"VPN / 代理隧道 (utun)", @"VPN / Proxy (utun)");

    NSString *msg = AGL(@"自动切换按优先级选择可用出口：USB 网卡 → VPN 隧道 → Wi-Fi → 蜂窝数据。也可在下方「网络适配器」中直接指定任意网卡。",
                        @"Auto priority: USB Ethernet → VPN Tunnel → Wi-Fi → Cellular. You can also pin any specific adapter below.");
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"选择热点出口策略", @"Select Uplink Policy")
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray *modes = @[
        @[@"auto",   AGL(@"自动切换 (USB → VPN → Wi-Fi → 蜂窝)", @"Auto (USB → VPN → Wi-Fi → Cellular)")],
        @[@"wifi",   AGL(@"Wi-Fi (en0)", @"Wi-Fi (en0)")],
        @[@"vpn",    vpnTitle],
        @[@"usb",    AGL(@"USB 网卡", @"USB Ethernet")],
        @[@"native", AGL(@"蜂窝数据 (系统默认)", @"Cellular (Native)")]
    ];
    for (NSArray *m in modes) {
        [ac addAction:[UIAlertAction actionWithTitle:m[1] style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [self rpcSetConfig:@{ @"uplink": @{ @"mode": m[0], @"interface": @"" } }];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentRedirectPromptForClient:(NSString *)clientIp {
    NSString *msg = clientIp.length
        ? [NSString stringWithFormat:AGL(@"将 %@ 的 80/443 流量重定向至目标代理", @"Redirect %@ ports 80/443 to proxy"), clientIp]
        : AGL(@"将热点 80/443 流量重定向至目标代理", @"Redirect bridge100 ports 80/443 to proxy");
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"透明代理重定向", @"Transparent Redirect")
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"192.168.2.10";
        tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"8888";
        tf.keyboardType = UIKeyboardTypeNumberPad;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"启用重定向", @"Enable") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *host = ac.textFields[0].text;
        NSInteger port = ac.textFields[1].text.integerValue;
        if (host.length > 0 && port > 0) {
            NSMutableDictionary *rule = [@{ @"proto": @"tcp", @"target_host": host, @"target_port": @(port), @"dst_ports": @[@80, @443] } mutableCopy];
            if (clientIp.length > 0) rule[@"client_ip"] = clientIp;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSError *err = nil;
                NSDictionary *resp = AGRpcCall(@"redirect.set", @{ @"rules": @[rule] }, &err);
                NSString *errMsg = AGExtractRpcError(resp, err);
                if (errMsg) AGPresentErrorAlert(self, AGL(@"重定向失败", @"Redirect Failed"), errMsg);
                [self refreshData];
            });
        }
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"清除规则", @"Clear") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *err = nil;
            NSDictionary *resp = AGRpcCall(@"redirect.clear", @{}, &err);
            NSString *errMsg = AGExtractRpcError(resp, err);
            if (errMsg) AGPresentErrorAlert(self, AGL(@"清除失败", @"Clear Failed"), errMsg);
            [self refreshData];
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end
