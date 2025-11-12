#import "AGDashboardController.h"
#import "AGRpcClient.h"

static BOOL AGAppIsZh(void) {
    NSString *lang = [NSLocale preferredLanguages].firstObject ?: @"en";
    return [lang hasPrefix:@"zh"];
}

static NSString *AGL(NSString *zh, NSString *en) {
    return AGAppIsZh() ? zh : en;
}

typedef NS_ENUM(NSInteger, AGSection) {
    AGSectionStatus = 0,
    AGSectionUplink,
    AGSectionClients,
    AGSectionDebug,
    AGSectionCount
};

@implementation AGDashboardController {
    NSDictionary *_status;
    NSDictionary *_config;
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
        NSArray *cls = AGRpcCall(@"clients.list", @{}, nil)[@"result"][@"clients"];
        NSDictionary *cap = AGRpcCall(@"capture.status", @{}, nil)[@"result"];

        dispatch_async(dispatch_get_main_queue(), ^{
            self->_status = st ?: @{};
            self->_config = cfg ?: @{};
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
        case AGSectionStatus:  return AGL(@"网关状态", @"Gateway");
        case AGSectionUplink:  return AGL(@"上游出口", @"Uplink");
        case AGSectionClients: return [NSString stringWithFormat:@"%@ (%lu)", AGL(@"在线客户端", @"Clients"), (unsigned long)_clients.count];
        case AGSectionDebug:   return AGL(@"开发调试", @"Traffic Inspection");
        default: return nil;
    }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case AGSectionStatus:  return [_config[@"telemetry"][@"enabled"] boolValue] ? 3 : 2;
        case AGSectionUplink:  return 3;
        case AGSectionClients: return MAX((NSInteger)_clients.count, 1);
        case AGSectionDebug:   return 3;
        default: return 0;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;

    if (indexPath.section == AGSectionStatus) {
        if (indexPath.row == 0) {
            cell.textLabel.text = AGL(@"启用 AirGate", @"Enable AirGate");
            UISwitch *sw = [[UISwitch alloc] init];
            sw.on = [_config[@"enabled"] boolValue];
            [sw addTarget:self action:@selector(toggleEnabled:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
        } else if (indexPath.row == 1) {
            cell.textLabel.text = AGL(@"热点网桥", @"Hotspot Bridge");
            BOOL active = [_status[@"hotspot_active"] boolValue];
            cell.detailTextLabel.text = active ? [NSString stringWithFormat:@"%@ (%@)", _status[@"bridge_interface"], _status[@"bridge_ipv4"]] : AGL(@"未开启", @"Inactive");
        } else {
            cell.textLabel.text = AGL(@"实时吞吐", @"Throughput");
            NSDictionary *t = _status[@"traffic"];
            cell.detailTextLabel.text = [NSString stringWithFormat:@"↓%@/s ↑%@/s",
                                         AGFormatBytes([t[@"bridge_rx_bps"] unsignedLongLongValue]),
                                         AGFormatBytes([t[@"bridge_tx_bps"] unsignedLongLongValue])];
        }
        return cell;
    }

    if (indexPath.section == AGSectionUplink) {
        if (indexPath.row == 0) {
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.textLabel.text = AGL(@"出口模式", @"Uplink Mode");
            NSString *mode = _config[@"uplink"][@"mode"] ?: @"wifi";
            NSString *resolved = _status[@"resolved_uplink"] ?: @"";
            cell.detailTextLabel.text = resolved.length ? [NSString stringWithFormat:@"%@ → %@", mode, resolved] : mode;
        } else if (indexPath.row == 1) {
            cell.textLabel.text = AGL(@"无蜂窝中继", @"Offline Cellular Bypass");
            UISwitch *sw = [[UISwitch alloc] init];
            sw.on = [_config[@"uplink"][@"allow_offline_cellular"] boolValue];
            [sw addTarget:self action:@selector(toggleOffline:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
        } else {
            cell.textLabel.text = AGL(@"流量统计（可选）", @"Telemetry (Opt-In)");
            UISwitch *sw = [[UISwitch alloc] init];
            sw.on = [_config[@"telemetry"][@"enabled"] boolValue];
            [sw addTarget:self action:@selector(toggleTelemetry:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
        }
        return cell;
    }

    if (indexPath.section == AGSectionClients) {
        if (_clients.count == 0) {
            cell.textLabel.text = AGL(@"暂无接入设备", @"No connected clients");
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
            return cell;
        }
        NSDictionary *c = _clients[indexPath.row];
        NSString *host = [c[@"hostname"] length] ? c[@"hostname"] : c[@"ip"];
        cell.textLabel.text = host;
        cell.detailTextLabel.text = [c[@"blocked"] boolValue]
            ? [NSString stringWithFormat:@"%@ · %@", c[@"ip"], AGL(@"已封禁", @"Blocked")]
            : c[@"ip"];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        return cell;
    }

    // AGSectionDebug
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    if (indexPath.row == 0) {
        cell.textLabel.text = AGL(@"透明代理重定向 (PF)", @"Transparent Redirect (PF)");
        NSInteger cnt = [_status[@"redirect_count"] integerValue];
        cell.detailTextLabel.text = cnt > 0 ? [NSString stringWithFormat:@"%ld %@", (long)cnt, AGL(@"条规则", @"rules")] : AGL(@"关闭", @"Off");
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    } else if (indexPath.row == 1) {
        BOOL capOn = [_capture[@"active"] boolValue];
        cell.textLabel.text = capOn ? AGL(@"停止抓包 (BPF)", @"Stop Capture (BPF)") : AGL(@"开始抓包 (bridge100 / 60s)", @"Start Capture (bridge100 / 60s)");
        cell.textLabel.textColor = capOn ? [UIColor systemRedColor] : [UIColor systemBlueColor];
        if (capOn) {
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ pkts · %@",
                                         _capture[@"packets"],
                                         AGFormatBytes([_capture[@"bytes"] unsignedLongLongValue])];
        }
    } else {
        cell.textLabel.text = AGL(@"最近抓包文件", @"Last Capture File");
        NSString *path = _capture[@"output_path"] ?: @"";
        cell.detailTextLabel.text = path.length ? path.lastPathComponent : @"-";
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    }
    return cell;
}

#pragma mark - Actions

- (void)toggleEnabled:(UISwitch *)sw {
    [self rpcSetConfig:@{ @"enabled": @(sw.on) }];
}

- (void)toggleOffline:(UISwitch *)sw {
    [self rpcSetConfig:@{ @"uplink": @{ @"allow_offline_cellular": @(sw.on) } }];
}

- (void)toggleTelemetry:(UISwitch *)sw {
    [self rpcSetConfig:@{ @"telemetry": @{ @"enabled": @(sw.on) } }];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];

    if (indexPath.section == AGSectionUplink && indexPath.row == 0) {
        [self presentUplinkPicker];
    } else if (indexPath.section == AGSectionClients && _clients.count > 0) {
        [self presentClientDetail:_clients[indexPath.row]];
    } else if (indexPath.section == AGSectionDebug && indexPath.row == 0) {
        [self presentRedirectPromptForClient:nil];
    } else if (indexPath.section == AGSectionDebug && indexPath.row == 1) {
        BOOL capOn = [_capture[@"active"] boolValue];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            if (capOn) AGRpcCall(@"capture.stop", @{}, nil);
            else AGRpcCall(@"capture.start", @{ @"interface": @"bridge100", @"timeout_sec": @60 }, nil);
            [self refreshData];
        });
    }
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
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"选择上游出口", @"Select Uplink")
                                                                message:nil
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray *modes = @[
        @[@"wifi",   AGL(@"Wi-Fi 中继 (en0)", @"Wi-Fi Repeater (en0)")],
        @[@"vpn",    AGL(@"代理 / VPN (utun)", @"Proxy / VPN (utun)")],
        @[@"usb",    AGL(@"USB 网卡", @"USB Ethernet")],
        @[@"auto",   AGL(@"自动选择", @"Auto")],
        @[@"native", AGL(@"系统默认 (蜂窝)", @"Native (Cellular)")]
    ];
    for (NSArray *m in modes) {
        [ac addAction:[UIAlertAction actionWithTitle:m[1] style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [self rpcSetConfig:@{ @"uplink": @{ @"mode": m[0] } }];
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
