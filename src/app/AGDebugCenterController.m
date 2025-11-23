#import "AGDebugCenterController.h"
#import "AGAdapterHelper.h"
#import "AGRpcClient.h"

#pragma mark - Live DNS Query Log Viewer

@interface AGDnsSnoopLogController : UITableViewController
@end

@implementation AGDnsSnoopLogController {
    NSArray<NSDictionary *> *_logs;
    NSDictionary *_status;
    NSTimer *_timer;
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = AGL(@"实时 DNS 日志", @"Live DNS Queries");
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
                                                                                           target:self
                                                                                           action:@selector(refreshData)];
    [self refreshData];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    _timer = [NSTimer scheduledTimerWithTimeInterval:2.0 target:self selector:@selector(refreshData) userInfo:nil repeats:YES];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [_timer invalidate];
    _timer = nil;
}

- (void)refreshData {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *res = AGRpcCall(@"dns_snoop.logs", @{ @"limit": @150 }, nil)[@"result"];
        NSArray *raw = [res[@"logs"] isKindOfClass:[NSArray class]] ? res[@"logs"] : @[];
        NSArray *rev = [[raw reverseObjectEnumerator] allObjects];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_status = res[@"status"] ?: @{};
            self->_logs = rev;
            [self.tableView reloadData];
        });
    });
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 1; }

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    BOOL on = [_status[@"active"] boolValue];
    return [NSString stringWithFormat:@"%@ · %lu %@",
            on ? AGL(@"监听中", @"Active") : AGL(@"已停止", @"Stopped"),
            (unsigned long)_logs.count,
            AGL(@"条记录", @"queries")];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return MAX((NSInteger)_logs.count, 1);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_logs.count == 0) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.textLabel.text = AGL(@"暂无 DNS 查询记录", @"No DNS queries captured yet");
        cell.textLabel.textColor = [UIColor secondaryLabelColor];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    NSDictionary *item = _logs[indexPath.row];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.textLabel.text = item[@"domain"] ?: @"";
    cell.textLabel.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightMedium];
    NSDate *dt = [NSDate dateWithTimeIntervalSince1970:[item[@"ts"] doubleValue]];
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"HH:mm:ss";
    cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@ · %@",
                                 [df stringFromDate:dt], item[@"qtype"] ?: @"A", item[@"client_ip"] ?: @""];
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (_logs.count == 0) return;
    NSString *domain = _logs[indexPath.row][@"domain"];
    if (domain.length) {
        [UIPasteboard generalPasteboard].string = domain;
    }
}

@end

#pragma mark - Live TLS SNI Log Viewer

@interface AGTlsSnoopLogController : UITableViewController
@end

@implementation AGTlsSnoopLogController {
    NSArray<NSDictionary *> *_logs;
    NSDictionary *_status;
    NSTimer *_timer;
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = AGL(@"实时 TLS SNI 日志", @"Live TLS SNI");
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
                                                                                           target:self
                                                                                           action:@selector(refreshData)];
    [self refreshData];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    _timer = [NSTimer scheduledTimerWithTimeInterval:2.0 target:self selector:@selector(refreshData) userInfo:nil repeats:YES];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [_timer invalidate];
    _timer = nil;
}

- (void)refreshData {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *res = AGRpcCall(@"tls_snoop.logs", @{ @"limit": @150 }, nil)[@"result"];
        NSArray *raw = [res[@"logs"] isKindOfClass:[NSArray class]] ? res[@"logs"] : @[];
        NSArray *rev = [[raw reverseObjectEnumerator] allObjects];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_status = res[@"status"] ?: @{};
            self->_logs = rev;
            [self.tableView reloadData];
        });
    });
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 1; }

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    BOOL on = [_status[@"active"] boolValue];
    return [NSString stringWithFormat:@"%@ · %lu %@",
            on ? AGL(@"嗅探中", @"Active") : AGL(@"已停止", @"Stopped"),
            (unsigned long)_logs.count,
            AGL(@"条握手", @"handshakes")];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return MAX((NSInteger)_logs.count, 1);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_logs.count == 0) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.textLabel.text = AGL(@"暂无 TLS 握手记录", @"No TLS ClientHello captured yet");
        cell.textLabel.textColor = [UIColor secondaryLabelColor];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    NSDictionary *item = _logs[indexPath.row];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.textLabel.text = item[@"sni"] ?: @"";
    cell.textLabel.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightMedium];
    NSDate *dt = [NSDate dateWithTimeIntervalSince1970:[item[@"ts"] doubleValue]];
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"HH:mm:ss";
    cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@ · %@ → :%@",
                                 [df stringFromDate:dt],
                                 item[@"tls_version"] ?: @"TLS",
                                 item[@"client_ip"] ?: @"",
                                 item[@"dst_port"] ?: @443];
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (_logs.count == 0) return;
    NSString *sni = _logs[indexPath.row][@"sni"];
    if (sni.length) {
        [UIPasteboard generalPasteboard].string = sni;
    }
}

@end

#pragma mark - Debug Center Controller

typedef NS_ENUM(NSInteger, AGDbgSection) {
    AGDbgSectionRouting = 0,
    AGDbgSectionDnsSnoop,
    AGDbgSectionTlsSnoop,
    AGDbgSectionCapture,
    AGDbgSectionFiles,
    AGDbgSectionCount
};

@implementation AGDebugCenterController {
    NSDictionary *_config;
    NSDictionary *_status;
    NSDictionary *_capture;
    NSDictionary *_dnsSnoop;
    NSDictionary *_tlsSnoop;
    NSArray<NSDictionary *> *_files;
    NSTimer *_timer;
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = AGL(@"流量调试与抓包", @"Traffic & Capture");
    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(refreshData) forControlEvents:UIControlEventValueChanged];
    [self refreshData];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshData];
    _timer = [NSTimer scheduledTimerWithTimeInterval:2.5 target:self selector:@selector(refreshData) userInfo:nil repeats:YES];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [_timer invalidate];
    _timer = nil;
}

- (void)refreshData {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *cfg = AGRpcCall(@"config.get", @{}, nil)[@"result"];
        NSDictionary *st = AGRpcCall(@"gateway.status", @{}, nil)[@"result"];
        NSDictionary *cap = AGRpcCall(@"capture.status", @{}, nil)[@"result"];
        NSDictionary *snoop = AGRpcCall(@"dns_snoop.status", @{}, nil)[@"result"];
        NSDictionary *tls = AGRpcCall(@"tls_snoop.status", @{}, nil)[@"result"];
        NSArray *files = AGRpcCall(@"capture.files", @{}, nil)[@"result"][@"files"];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_config = cfg ?: @{};
            self->_status = st ?: @{};
            self->_capture = cap ?: @{};
            self->_dnsSnoop = snoop ?: @{};
            self->_tlsSnoop = tls ?: @{};
            self->_files = files ?: @[];
            [self.refreshControl endRefreshing];
            [self.tableView reloadData];
        });
    });
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return AGDbgSectionCount; }

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case AGDbgSectionRouting:  return AGL(@"透明转发与接管 (PF)", @"Transparent Forwarding (PF)");
        case AGDbgSectionDnsSnoop: return AGL(@"实时 DNS 查询监听", @"Live DNS Snooping");
        case AGDbgSectionTlsSnoop: return AGL(@"实时 TLS SNI 嗅探", @"Live TLS SNI Snooping");
        case AGDbgSectionCapture:  return AGL(@"内核 BPF 抓包", @"BPF Packet Capture");
        case AGDbgSectionFiles:    return [NSString stringWithFormat:@"%@ (%lu)", AGL(@"抓包文件", @"Capture Files"), (unsigned long)_files.count];
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == AGDbgSectionRouting) {
        return AGL(@"全部通过 XNU PF 内核引擎零拷贝转发，关闭时不占用任何资源。",
                   @"All rules run in XNU PF kernel data plane with zero overhead when off.");
    }
    if (section == AGDbgSectionTlsSnoop) {
        return AGL(@"直接从 TLS ClientHello 握手包提取域名，即便客户端启用了 DoH/DoT 仍可观测。",
                   @"Extracts SNI directly from TLS ClientHello even when clients use DoH/DoT.");
    }
    if (section == AGDbgSectionFiles && _files.count > 0) {
        return AGL(@"点击文件可通过 AirDrop 或系统分享导出到电脑用 Wireshark 分析，左滑可删除。",
                   @"Tap a file to share/AirDrop to Wireshark; swipe left to delete.");
    }
    return nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case AGDbgSectionRouting:  return 3;
        case AGDbgSectionDnsSnoop: return 2;
        case AGDbgSectionTlsSnoop: return 2;
        case AGDbgSectionCapture:  return 2;
        case AGDbgSectionFiles:    return MAX((NSInteger)_files.count, 1);
        default: return 0;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == AGDbgSectionRouting) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        if (indexPath.row == 0) {
            cell.textLabel.text = AGL(@"透明代理重定向 (MITM)", @"Transparent MITM Redirect");
            NSArray *rules = _config[@"redirect"][@"rules"];
            if ([_config[@"redirect"][@"enabled"] boolValue] && rules.count > 0) {
                NSDictionary *r = rules[0];
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%@:%@", r[@"target_host"], r[@"target_port"]];
                cell.detailTextLabel.textColor = [UIColor systemGreenColor];
            } else {
                cell.detailTextLabel.text = AGL(@"关闭", @"Off");
            }
        } else if (indexPath.row == 1) {
            cell.textLabel.text = AGL(@"透明 DNS 接管", @"Transparent DNS Hijack");
            NSDictionary *d = _config[@"dns_override"];
            if ([d[@"enabled"] boolValue] && [d[@"server"] length] > 0) {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%@:%@", d[@"server"], d[@"port"] ?: @53];
                cell.detailTextLabel.textColor = [UIColor systemGreenColor];
            } else {
                cell.detailTextLabel.text = AGL(@"关闭", @"Off");
            }
        } else {
            cell.textLabel.text = AGL(@"端口转发 (DNAT)", @"Port Forwarding");
            NSArray *fwds = _config[@"port_forwards"];
            if (fwds.count > 0) {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%lu %@", (unsigned long)fwds.count, AGL(@"条规则", @"rules")];
                cell.detailTextLabel.textColor = [UIColor systemGreenColor];
            } else {
                cell.detailTextLabel.text = AGL(@"关闭", @"Off");
            }
        }
        return cell;
    }

    if (indexPath.section == AGDbgSectionDnsSnoop) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        BOOL on = [_dnsSnoop[@"active"] boolValue];
        if (indexPath.row == 0) {
            cell.textLabel.text = on ? AGL(@"停止 DNS 监听", @"Stop DNS Snooping") : AGL(@"开启 DNS 监听 (bridge100)", @"Start DNS Snooping (bridge100)");
            cell.textLabel.textColor = on ? [UIColor systemRedColor] : [UIColor systemBlueColor];
            if (on) {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ %@", _dnsSnoop[@"total_queries"], AGL(@"条", @"reqs")];
            }
        } else {
            cell.textLabel.text = AGL(@"查看实时域名流", @"View Live Query Stream");
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@", _dnsSnoop[@"buffered"] ?: @0];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        }
        return cell;
    }

    if (indexPath.section == AGDbgSectionTlsSnoop) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        BOOL on = [_tlsSnoop[@"active"] boolValue];
        if (indexPath.row == 0) {
            cell.textLabel.text = on ? AGL(@"停止 TLS SNI 嗅探", @"Stop TLS SNI Snooping") : AGL(@"开启 TLS SNI 嗅探 (bridge100)", @"Start TLS SNI Snooping (bridge100)");
            cell.textLabel.textColor = on ? [UIColor systemRedColor] : [UIColor systemBlueColor];
            if (on) {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ %@", _tlsSnoop[@"total_hellos"], AGL(@"条", @"reqs")];
            }
        } else {
            cell.textLabel.text = AGL(@"查看实时 SNI 流", @"View Live SNI Stream");
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@", _tlsSnoop[@"buffered"] ?: @0];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        }
        return cell;
    }

    if (indexPath.section == AGDbgSectionCapture) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        BOOL capOn = [_capture[@"active"] boolValue];
        if (indexPath.row == 0) {
            cell.textLabel.text = capOn ? AGL(@"停止抓包", @"Stop Capture") : AGL(@"开始抓包 (bridge100 / 60s)", @"Start Capture (bridge100 / 60s)");
            cell.textLabel.textColor = capOn ? [UIColor systemRedColor] : [UIColor systemBlueColor];
            if (capOn) {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ pkts · %@",
                                             _capture[@"packets"], AGFormatBytes([_capture[@"bytes"] unsignedLongLongValue])];
            }
        } else {
            cell.textLabel.text = AGL(@"抓包网卡 (en0 / 60s)", @"Capture on Wi-Fi (en0 / 60s)");
            cell.textLabel.textColor = capOn ? [UIColor secondaryLabelColor] : [UIColor systemBlueColor];
            cell.detailTextLabel.text = capOn ? (_capture[@"interface"] ?: @"") : @"";
        }
        return cell;
    }

    // AGDbgSectionFiles
    if (_files.count == 0) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.textLabel.text = AGL(@"暂无抓包文件", @"No capture files");
        cell.textLabel.textColor = [UIColor secondaryLabelColor];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    NSDictionary *f = _files[indexPath.row];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.textLabel.text = f[@"name"];
    cell.textLabel.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
    cell.detailTextLabel.text = AGFormatBytes([f[@"bytes"] unsignedLongLongValue]);
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    return (indexPath.section == AGDbgSectionFiles && _files.count > 0);
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle == UITableViewCellEditingStyleDelete && indexPath.section == AGDbgSectionFiles && indexPath.row < (NSInteger)_files.count) {
        NSString *path = _files[indexPath.row][@"path"];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *err = nil;
            NSDictionary *resp = AGRpcCall(@"capture.delete", @{ @"path": path ?: @"" }, &err);
            NSString *errMsg = AGExtractRpcError(resp, err);
            if (errMsg) AGPresentErrorAlert(self, AGL(@"删除失败", @"Delete Failed"), errMsg);
            [self refreshData];
        });
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == AGDbgSectionRouting) {
        if (indexPath.row == 0) [self promptRedirect];
        else if (indexPath.row == 1) [self promptDnsHijack];
        else [self promptPortForward];
    } else if (indexPath.section == AGDbgSectionDnsSnoop) {
        if (indexPath.row == 0) {
            BOOL on = [_dnsSnoop[@"active"] boolValue];
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSError *err = nil;
                NSDictionary *resp = on
                    ? AGRpcCall(@"dns_snoop.stop", @{}, &err)
                    : AGRpcCall(@"dns_snoop.start", @{ @"interface": @"bridge100", @"timeout_sec": @300 }, &err);
                NSString *errMsg = AGExtractRpcError(resp, err);
                if (errMsg) AGPresentErrorAlert(self, AGL(@"DNS 监听失败", @"DNS Snoop Failed"), errMsg);
                [self refreshData];
            });
        } else {
            AGDnsSnoopLogController *vc = [[AGDnsSnoopLogController alloc] init];
            [self.navigationController pushViewController:vc animated:YES];
        }
    } else if (indexPath.section == AGDbgSectionTlsSnoop) {
        if (indexPath.row == 0) {
            BOOL on = [_tlsSnoop[@"active"] boolValue];
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSError *err = nil;
                NSDictionary *resp = on
                    ? AGRpcCall(@"tls_snoop.stop", @{}, &err)
                    : AGRpcCall(@"tls_snoop.start", @{ @"interface": @"bridge100", @"timeout_sec": @300 }, &err);
                NSString *errMsg = AGExtractRpcError(resp, err);
                if (errMsg) AGPresentErrorAlert(self, AGL(@"TLS SNI 嗅探失败", @"TLS Snoop Failed"), errMsg);
                [self refreshData];
            });
        } else {
            AGTlsSnoopLogController *vc = [[AGTlsSnoopLogController alloc] init];
            [self.navigationController pushViewController:vc animated:YES];
        }
    } else if (indexPath.section == AGDbgSectionCapture) {
        BOOL capOn = [_capture[@"active"] boolValue];
        if (indexPath.row == 0) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSError *err = nil;
                NSDictionary *resp = capOn
                    ? AGRpcCall(@"capture.stop", @{}, &err)
                    : AGRpcCall(@"capture.start", @{ @"interface": @"bridge100", @"timeout_sec": @60 }, &err);
                NSString *errMsg = AGExtractRpcError(resp, err);
                if (errMsg) AGPresentErrorAlert(self, AGL(@"抓包操作失败", @"Capture Failed"), errMsg);
                [self refreshData];
            });
        } else if (!capOn) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSError *err = nil;
                NSDictionary *resp = AGRpcCall(@"capture.start", @{ @"interface": @"en0", @"timeout_sec": @60 }, &err);
                NSString *errMsg = AGExtractRpcError(resp, err);
                if (errMsg) AGPresentErrorAlert(self, AGL(@"抓包启动失败", @"Capture Failed"), errMsg);
                [self refreshData];
            });
        }
    } else if (indexPath.section == AGDbgSectionFiles && _files.count > 0) {
        NSString *path = _files[indexPath.row][@"path"];
        if (path.length) {
            NSURL *url = [NSURL fileURLWithPath:path];
            UIActivityViewController *av = [[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
            [self presentViewController:av animated:YES completion:nil];
        }
    }
}

#pragma mark - Prompts

- (void)promptRedirect {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"透明代理重定向 (MITM)", @"Transparent MITM Redirect")
                                                                message:AGL(@"将热点客户端 80/443 流量重定向到 Charles / mitmproxy", @"Redirect bridge100 ports 80/443 to proxy")
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"192.168.2.10";
        tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"8888";
        tf.keyboardType = UIKeyboardTypeNumberPad;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"启用", @"Enable") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *host = ac.textFields[0].text;
        NSInteger port = ac.textFields[1].text.integerValue;
        if (host.length > 0 && port > 0) {
            NSDictionary *rule = @{ @"proto": @"tcp", @"target_host": host, @"target_port": @(port), @"dst_ports": @[@80, @443] };
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSError *err = nil;
                NSDictionary *resp = AGRpcCall(@"redirect.set", @{ @"rules": @[rule] }, &err);
                NSString *errMsg = AGExtractRpcError(resp, err);
                if (errMsg) AGPresentErrorAlert(self, AGL(@"重定向失败", @"Redirect Failed"), errMsg);
                [self refreshData];
            });
        }
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"清除规则", @"Clear") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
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

- (void)promptDnsHijack {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"透明 DNS 接管", @"Transparent DNS Hijack")
                                                                message:AGL(@"强制将热点客户端的 53 端口 DNS 请求转发至指定服务器", @"Force bridge100 DNS queries to target server")
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"223.5.5.5 / 198.18.0.4";
        tf.text = _config[@"dns_override"][@"server"] ?: @"";
        tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"应用", @"Apply") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *srv = [ac.textFields[0].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (srv.length > 0) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSError *err = nil;
                NSDictionary *resp = AGRpcCall(@"dns_override.set", @{ @"server": srv, @"port": @53 }, &err);
                NSString *errMsg = AGExtractRpcError(resp, err);
                if (errMsg) AGPresentErrorAlert(self, AGL(@"DNS 接管失败", @"DNS Override Failed"), errMsg);
                [self refreshData];
            });
        }
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"关闭接管", @"Disable") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *err = nil;
            NSDictionary *resp = AGRpcCall(@"dns_override.clear", @{}, &err);
            NSString *errMsg = AGExtractRpcError(resp, err);
            if (errMsg) AGPresentErrorAlert(self, AGL(@"关闭失败", @"Disable Failed"), errMsg);
            [self refreshData];
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptPortForward {
    NSArray *existing = _config[@"port_forwards"];
    NSMutableString *msg = [NSMutableString stringWithString:AGL(@"将上行接口端口转发到热点内网设备", @"Forward uplink port to a LAN client")];
    for (NSDictionary *f in existing) {
        [msg appendFormat:@"\n%@:%@ (%@) → %@:%@", f[@"in_iface"], f[@"listen_port"], f[@"proto"] ?: @"tcp", f[@"target_ip"], f[@"target_port"]];
    }
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"端口转发 (DNAT)", @"Port Forwarding")
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"en0";
        tf.text = @"en0";
    }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = AGL(@"监听端口 (如 8080)", @"Listen Port (e.g. 8080)");
        tf.keyboardType = UIKeyboardTypeNumberPad;
    }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = AGL(@"目标内网 IP (如 172.20.10.2)", @"Target IP (e.g. 172.20.10.2)");
        tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = AGL(@"目标端口 (如 8080)", @"Target Port (e.g. 8080)");
        tf.keyboardType = UIKeyboardTypeNumberPad;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"添加规则", @"Add Rule") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *inIf = ac.textFields[0].text.length ? ac.textFields[0].text : @"en0";
        NSInteger lp = ac.textFields[1].text.integerValue;
        NSString *tip = ac.textFields[2].text;
        NSInteger tp = ac.textFields[3].text.integerValue;
        if (lp > 0 && tip.length > 0 && tp > 0) {
            NSMutableArray *rules = [existing isKindOfClass:[NSArray class]] ? [existing mutableCopy] : [NSMutableArray array];
            [rules addObject:@{ @"in_iface": inIf, @"listen_port": @(lp), @"target_ip": tip, @"target_port": @(tp), @"proto": @"tcp", @"enabled": @YES }];
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSError *err = nil;
                NSDictionary *resp = AGRpcCall(@"forward.set", @{ @"rules": rules }, &err);
                NSString *errMsg = AGExtractRpcError(resp, err);
                if (errMsg) AGPresentErrorAlert(self, AGL(@"端口转发失败", @"Port Forward Failed"), errMsg);
                [self refreshData];
            });
        }
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"清空全部", @"Clear All") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *err = nil;
            NSDictionary *resp = AGRpcCall(@"forward.clear", @{}, &err);
            NSString *errMsg = AGExtractRpcError(resp, err);
            if (errMsg) AGPresentErrorAlert(self, AGL(@"清空失败", @"Clear Failed"), errMsg);
            [self refreshData];
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end
