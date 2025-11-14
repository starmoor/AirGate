#import "AGDashboardController.h"
#import "AGAdapterDetailController.h"
#import "AGAdapterHelper.h"
#import "AGNetToolsController.h"
#import "AGRpcClient.h"

typedef NS_ENUM(NSInteger, AGSection) {
    AGSectionOverview = 0,
    AGSectionAdapters,
    AGSectionClients,
    AGSectionOptions,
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
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"AirGate";
    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(refreshData) forControlEvents:UIControlEventValueChanged];
    [self refreshData];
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
}

- (void)refreshData {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *st = AGRpcCall(@"gateway.status", @{}, nil)[@"result"];
        NSDictionary *cfg = AGRpcCall(@"config.get", @{}, nil)[@"result"];
        NSArray *ifs = AGRpcCall(@"network.interfaces", @{}, nil)[@"result"][@"interfaces"];
        NSArray *cls = AGRpcCall(@"clients.list", @{}, nil)[@"result"][@"clients"];
        NSDictionary *cap = AGRpcCall(@"capture.status", @{}, nil)[@"result"];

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
            self->_status = st ?: @{};
            self->_config = cfg ?: @{};
            self->_interfaces = ifs ?: @[];
            self->_primaryAdapters = primary;
            self->_clients = cls ?: @[];
            self->_capture = cap ?: @{};
            [self.refreshControl endRefreshing];
            [self.tableView reloadData];
        });
    });
}

- (void)rpcSetConfig:(NSDictionary *)patch {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        AGRpcCall(@"config.set", patch, nil);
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
        case AGSectionOptions:  return 7;
        default: return 0;
    }
}

static NSString *AGFormatIdlePolicy(NSUInteger sec) {
    if (sec == 0) return AGL(@"永不", @"Never");
    if (sec < 3600) return [NSString stringWithFormat:AGL(@"无设备 %lu 分钟后", @"After %lu min idle"), (unsigned long)(sec / 60)];
    return [NSString stringWithFormat:AGL(@"无设备 %lu 小时后", @"After %lu hr idle"), (unsigned long)(sec / 3600)];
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
            UISwitch *sw = [[UISwitch alloc] init];
            sw.on = [_status[@"hotspot_service_enabled"] boolValue] || hotspotActive;
            [sw addTarget:self action:@selector(toggleHotspot:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
        } else if (indexPath.row == 2) {
            cell.textLabel.text = AGL(@"转发路径", @"Forwarding");
            NSString *uplinkLabel = AGAdapterShortLabel(resolved, _interfaces);
            if (hotspotActive) {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ → %@", uplinkLabel, AGL(@"热点", @"Hotspot")];
                cell.detailTextLabel.textColor = [UIColor systemGreenColor];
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
        NSString *host = [c[@"hostname"] length] ? c[@"hostname"] : c[@"ip"];
        BOOL blocked = [c[@"blocked"] boolValue];
        BOOL telOn = [_config[@"telemetry"][@"enabled"] boolValue];

        if (telOn) {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
            cell.textLabel.text = blocked ? [NSString stringWithFormat:@"%@ · %@", host, AGL(@"已封禁", @"Blocked")] : host;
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
        cell.textLabel.text = host;
        cell.detailTextLabel.text = blocked
            ? [NSString stringWithFormat:@"%@ · %@", c[@"ip"], AGL(@"已封禁", @"Blocked")]
            : c[@"ip"];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }

    // AGSectionOptions
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    if (indexPath.row == 0) {
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.textLabel.text = AGL(@"无设备自动关闭热点", @"Auto-Off When Idle");
        NSUInteger idleSec = [_config[@"hotspot"][@"auto_off_idle_sec"] unsignedIntegerValue];
        cell.detailTextLabel.text = AGFormatIdlePolicy(idleSec);
    } else if (indexPath.row == 1) {
        cell.textLabel.text = AGL(@"无蜂窝时允许开启热点", @"Allow Hotspot Without Cellular");
        UISwitch *sw = [[UISwitch alloc] init];
        sw.on = [_config[@"uplink"][@"allow_offline_cellular"] boolValue];
        [sw addTarget:self action:@selector(toggleOffline:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
    } else if (indexPath.row == 2) {
        cell.textLabel.text = AGL(@"流量与网速统计", @"Traffic & Speed Stats");
        UISwitch *sw = [[UISwitch alloc] init];
        sw.on = [_config[@"telemetry"][@"enabled"] boolValue];
        [sw addTarget:self action:@selector(toggleTelemetry:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
    } else if (indexPath.row == 3) {
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.textLabel.text = AGL(@"透明代理重定向 (PF)", @"Transparent Redirect (PF)");
        NSInteger cnt = [_status[@"redirect_count"] integerValue];
        cell.detailTextLabel.text = cnt > 0 ? [NSString stringWithFormat:@"%ld %@", (long)cnt, AGL(@"条规则", @"rules")] : AGL(@"关闭", @"Off");
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    } else if (indexPath.row == 4) {
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        BOOL capOn = [_capture[@"active"] boolValue];
        cell.textLabel.text = capOn ? AGL(@"停止抓包 (BPF)", @"Stop Capture (BPF)") : AGL(@"开始抓包 (bridge100 / 60s)", @"Start Capture (bridge100 / 60s)");
        cell.textLabel.textColor = capOn ? [UIColor systemRedColor] : [UIColor systemBlueColor];
        if (capOn) {
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ pkts · %@",
                                         _capture[@"packets"],
                                         AGFormatBytes([_capture[@"bytes"] unsignedLongLongValue])];
        }
    } else if (indexPath.row == 5) {
        cell.textLabel.text = AGL(@"最近抓包文件", @"Last Capture File");
        NSString *path = _capture[@"output_path"] ?: @"";
        cell.detailTextLabel.text = path.length ? path.lastPathComponent : @"-";
    } else {
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.textLabel.text = AGL(@"网络诊断工具箱 (路由 / DNS / 测速)", @"Network Diagnostics (Route / DNS / Probe)");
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
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        AGRpcCall(@"hotspot.set", @{ @"enabled": @(target) }, nil);
        [self refreshData];
    });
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
        [self presentAutoOffPicker];
    } else if (indexPath.section == AGSectionOptions && indexPath.row == 3) {
        [self presentRedirectPromptForClient:nil];
    } else if (indexPath.section == AGSectionOptions && indexPath.row == 4) {
        BOOL capOn = [_capture[@"active"] boolValue];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            if (capOn) AGRpcCall(@"capture.stop", @{}, nil);
            else AGRpcCall(@"capture.start", @{ @"interface": @"bridge100", @"timeout_sec": @60 }, nil);
            [self refreshData];
        });
    } else if (indexPath.section == AGSectionOptions && indexPath.row == 6) {
        AGNetToolsController *vc = [[AGNetToolsController alloc] init];
        [self.navigationController pushViewController:vc animated:YES];
    }
}

- (void)presentAutoOffPicker {
    NSString *msg = AGL(@"开启热点后若持续无任何设备连接，超过设定时长将自动关闭个人热点以省电。",
                        @"Automatically disable Personal Hotspot if no clients remain connected for the selected duration.");
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"无设备自动关闭热点", @"Auto-Off When Idle")
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray<NSNumber *> *presets = @[@0, @300, @600, @900, @1800, @3600];
    for (NSNumber *sec in presets) {
        [ac addAction:[UIAlertAction actionWithTitle:AGFormatIdlePolicy(sec.unsignedIntegerValue)
                                               style:UIAlertActionStyleDefault
                                             handler:^(UIAlertAction *action) {
            [self rpcSetConfig:@{ @"hotspot": @{ @"auto_off_idle_sec": sec } }];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentClientDetail:(NSDictionary *)client {
    NSString *ip = client[@"ip"] ?: @"";
    NSString *mac = client[@"mac"] ?: @"-";
    NSString *host = [client[@"hostname"] length] ? client[@"hostname"] : @"-";
    NSString *iface = client[@"interface"] ?: @"bridge100";
    BOOL blocked = [client[@"blocked"] boolValue];

    NSString *info = [NSString stringWithFormat:@"%@: %@\nIP: %@\nMAC: %@\n%@: %@\n%@: %@",
                      AGL(@"主机名", @"Hostname"), host,
                      ip, mac,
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

    UIAlertController *ac = [UIAlertController alertControllerWithTitle:([host isEqualToString:@"-"] ? ip : host)
                                                                message:info
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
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
            AGRpcCall(method, @{ @"ip": ip }, nil);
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
                AGRpcCall(@"redirect.set", @{ @"rules": @[rule] }, nil);
                [self refreshData];
            });
        }
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"清除规则", @"Clear") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            AGRpcCall(@"redirect.clear", @{}, nil);
            [self refreshData];
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end
