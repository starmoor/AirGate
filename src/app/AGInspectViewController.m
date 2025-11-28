#import "AGInspectViewController.h"
#import "AGAdapterHelper.h"
#import "AGAppTheme.h"
#import "AGAuxControllers.h"
#import "AGRpcClient.h"

#pragma mark - Live Snoop Log Sheet (DNS & TLS SNI)

@interface AGSnoopLogController : UITableViewController
- (instancetype)initWithMode:(NSString *)mode; // @"dns" or @"tls"
@end

@interface AGSnoopLogController ()
@property (nonatomic, copy) NSString *mode;
@property (nonatomic, strong) NSArray<NSDictionary *> *logs;
@end

@implementation AGSnoopLogController

- (instancetype)initWithMode:(NSString *)mode {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _mode = mode;
        _logs = @[];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = [self.mode isEqualToString:@"tls"] ? AGL(@"TLS SNI 日志", @"TLS SNI Stream") : AGL(@"DNS 查询日志", @"DNS Query Stream");
    self.view.backgroundColor = [AGTheme canvasColor];
    self.tableView.backgroundColor = [AGTheme canvasColor];

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"arrow.clockwise"]
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(reloadLogs)];
    UIRefreshControl *rc = [[UIRefreshControl alloc] init];
    [rc addTarget:self action:@selector(reloadLogs) forControlEvents:UIControlEventValueChanged];
    self.refreshControl = rc;
    [self reloadLogs];
}

- (void)reloadLogs {
    NSString *method = [self.mode isEqualToString:@"tls"] ? @"tls_snoop.logs" : @"dns_snoop.logs";
    AGRpcAsync(method, @{ @"limit": @150 }, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
        [self.refreshControl endRefreshing];
        NSArray *arr = [res[@"logs"] isKindOfClass:[NSArray class]] ? res[@"logs"] : @[];
        self.logs = [[arr reverseObjectEnumerator] allObjects];
        [self.tableView reloadData];
    });
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return MAX(1, (NSInteger)self.logs.count);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.backgroundColor = [AGTheme cardColor];
    if (self.logs.count == 0) {
        cell.textLabel.text = AGL(@"暂无记录（请先开启监听）", @"No entries yet (start snooper first)");
        cell.textLabel.textColor = [AGTheme textTertiary];
        cell.textLabel.textAlignment = NSTextAlignmentCenter;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    NSDictionary *row = self.logs[(NSUInteger)indexPath.row];
    if ([self.mode isEqualToString:@"tls"]) {
        cell.textLabel.text = row[@"sni"] ?: @"--";
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ → %@:%@ (%@)",
                                     row[@"client_ip"] ?: @"", row[@"dst_ip"] ?: @"",
                                     row[@"dst_port"] ?: @443, row[@"tls_version"] ?: @"TLS"];
    } else {
        cell.textLabel.text = row[@"domain"] ?: (row[@"qname"] ?: @"--");
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@ · %@",
                                     row[@"client_ip"] ?: @"", row[@"qtype"] ?: @"A", row[@"iface"] ?: @"bridge100"];
    }
    cell.textLabel.font = [AGTheme fontMono:13.5 weight:UIFontWeightSemibold];
    cell.detailTextLabel.font = [AGTheme fontMono:11.5 weight:UIFontWeightRegular];
    cell.detailTextLabel.textColor = [AGTheme textSecondary];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.logs.count == 0) return;
    NSDictionary *row = self.logs[(NSUInteger)indexPath.row];
    NSString *val = [self.mode isEqualToString:@"tls"] ? (row[@"sni"] ?: @"") : (row[@"domain"] ?: row[@"qname"] ?: @"");
    if (val.length) {
        [UIPasteboard generalPasteboard].string = val;
        [AGTheme showToast:AGL(@"已复制域名", @"Domain copied") inView:self.view isError:NO];
    }
}

@end

#pragma mark - Inspect Tab Main Controller

@interface AGInspectViewController ()
@property (nonatomic, strong, nullable) NSDictionary *cfg;
@property (nonatomic, strong, nullable) NSDictionary *captureStatus;
@property (nonatomic, strong, nullable) NSDictionary *dnsSnoopStatus;
@property (nonatomic, strong, nullable) NSDictionary *tlsSnoopStatus;
@property (nonatomic, strong) NSArray<NSDictionary *> *pcapFiles;
@end

@implementation AGInspectViewController

- (instancetype)init {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _pcapFiles = @[];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = AGL(@"审计与抓包", @"Inspect");
    self.view.backgroundColor = [AGTheme canvasColor];
    self.tableView.backgroundColor = [AGTheme canvasColor];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"arrow.clockwise"]
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(reloadAll)];
    UIRefreshControl *rc = [[UIRefreshControl alloc] init];
    [rc addTarget:self action:@selector(reloadAll) forControlEvents:UIControlEventValueChanged];
    self.refreshControl = rc;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadAll];
}

- (void)reloadAll {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *cfg = AGRpcCall(@"config.get", @{}, nil)[@"result"];
        NSDictionary *cap = AGRpcCall(@"capture.status", @{}, nil)[@"result"];
        NSDictionary *dns = AGRpcCall(@"dns_snoop.status", @{}, nil)[@"result"];
        NSDictionary *tls = AGRpcCall(@"tls_snoop.status", @{}, nil)[@"result"];
        NSArray *files    = AGRpcCall(@"capture.files", @{}, nil)[@"result"][@"files"];

        dispatch_async(dispatch_get_main_queue(), ^{
            self.cfg = [cfg isKindOfClass:[NSDictionary class]] ? cfg : @{};
            self.captureStatus = [cap isKindOfClass:[NSDictionary class]] ? cap : @{};
            self.dnsSnoopStatus = [dns isKindOfClass:[NSDictionary class]] ? dns : @{};
            self.tlsSnoopStatus = [tls isKindOfClass:[NSDictionary class]] ? tls : @{};
            self.pcapFiles = [files isKindOfClass:[NSArray class]] ? files : @[];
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
    if (section == 0) return AGL(@"实时采集与监听", @"LIVE CAPTURE & SNOOPING");
    if (section == 1) return AGL(@"流量拦截与转发规则", @"INTERCEPTION & FORWARDING");
    if (section == 2) return AGL(@"内核连接追踪", @"KERNEL STATE TABLE");
    return [NSString stringWithFormat:AGL(@"PCAP 抓包文件 (%lu)", @"SAVED PCAP FILES (%lu)"), (unsigned long)self.pcapFiles.count];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 5;
    if (section == 1) return 3;
    if (section == 2) return 1;
    return MAX(1, (NSInteger)self.pcapFiles.count);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.backgroundColor = [AGTheme cardColor];
    cell.textLabel.font = [AGTheme fontBody:15.0 weight:UIFontWeightSemibold];
    cell.detailTextLabel.font = [AGTheme fontMono:11.5 weight:UIFontWeightRegular];
    cell.detailTextLabel.textColor = [AGTheme textSecondary];

    if (indexPath.section == 0) {
        BOOL capOn = [self.captureStatus[@"active"] boolValue];
        BOOL dnsOn = [self.dnsSnoopStatus[@"active"] boolValue];
        BOOL tlsOn = [self.tlsSnoopStatus[@"active"] boolValue];

        if (indexPath.row == 0) {
            cell.imageView.image = [UIImage systemImageNamed:(capOn ? @"record.circle.fill" : @"record.circle")];
            cell.imageView.tintColor = capOn ? [AGTheme accentRose] : [AGTheme accentBlue];
            cell.textLabel.text = capOn ? AGL(@"停止 PCAP 抓包", @"Stop PCAP Capture") : AGL(@"启动 PCAP 抓包 (bridge100 · 60s)", @"Start PCAP Capture (bridge100 · 60s)");
            cell.detailTextLabel.text = capOn
                ? [NSString stringWithFormat:@"%@ · %@ pkts · %@",
                   self.captureStatus[@"interface"] ?: @"bridge100",
                   self.captureStatus[@"packets"] ?: @0,
                   AGFormatBytes([self.captureStatus[@"bytes"] unsignedLongLongValue])]
                : AGL(@"点击开始录制 .pcap 文件", @"Tap to record .pcap file");
        } else if (indexPath.row == 1) {
            cell.imageView.image = [UIImage systemImageNamed:@"waveform.path.ecg"];
            cell.imageView.tintColor = dnsOn ? [AGTheme accentEmerald] : [AGTheme textSecondary];
            cell.textLabel.text = dnsOn ? AGL(@"停止 DNS 监听", @"Stop DNS Snooper") : AGL(@"启动 DNS 查询监听 (UDP/53)", @"Start DNS Snooper (UDP/53)");
            cell.detailTextLabel.text = dnsOn ? AGL(@"正在监听 bridge100 DNS 请求", @"Monitoring bridge100 DNS queries") : AGL(@"零空闲开销，按需开启", @"Zero idle overhead");
        } else if (indexPath.row == 2) {
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.imageView.image = [UIImage systemImageNamed:@"list.bullet.rectangle"];
            cell.imageView.tintColor = [AGTheme accentBlue];
            cell.textLabel.text = AGL(@"查看实时 DNS 查询流", @"View DNS Query Stream");
        } else if (indexPath.row == 3) {
            cell.imageView.image = [UIImage systemImageNamed:@"lock.doc.fill"];
            cell.imageView.tintColor = tlsOn ? [AGTheme accentViolet] : [AGTheme textSecondary];
            cell.textLabel.text = tlsOn ? AGL(@"停止 TLS SNI 监听", @"Stop TLS SNI Snooper") : AGL(@"启动 TLS SNI 监听 (DoH/DoT 透视)", @"Start TLS SNI Snooper");
            cell.detailTextLabel.text = tlsOn ? AGL(@"正在解析 ClientHello SNI", @"Inspecting TLS ClientHello SNI") : AGL(@"支持 IPv4/IPv6 与加密 DNS 场景", @"Works even with DoH / DoT");
        } else {
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.imageView.image = [UIImage systemImageNamed:@"doc.text.magnifyingglass"];
            cell.imageView.tintColor = [AGTheme accentViolet];
            cell.textLabel.text = AGL(@"查看实时 TLS SNI 流", @"View TLS SNI Stream");
        }
        return cell;
    }

    if (indexPath.section == 1) {
        if (indexPath.row == 0) {
            BOOL on = [self.cfg[@"redirect"][@"enabled"] boolValue];
            NSArray *rules = self.cfg[@"redirect"][@"rules"] ?: @[];
            cell.imageView.image = [UIImage systemImageNamed:@"arrow.triangle.branch"];
            cell.imageView.tintColor = on ? [AGTheme accentAmber] : [AGTheme textSecondary];
            cell.textLabel.text = AGL(@"MITM 透明转发 (PF rdr)", @"MITM Transparent Redirect");
            cell.detailTextLabel.text = on && rules.count > 0
                ? [NSString stringWithFormat:@"%lu rules active", (unsigned long)rules.count]
                : AGL(@"未启用", @"Disabled");
        } else if (indexPath.row == 1) {
            BOOL on = [self.cfg[@"dns_override"][@"enabled"] boolValue];
            NSString *srv = self.cfg[@"dns_override"][@"server"] ?: @"";
            cell.imageView.image = [UIImage systemImageNamed:@"server.rack"];
            cell.imageView.tintColor = on ? [AGTheme accentCyan] : [AGTheme textSecondary];
            cell.textLabel.text = AGL(@"强制 DNS 劫持 / 重定向", @"DNS Override (PF rdr :53)");
            cell.detailTextLabel.text = on && srv.length ? srv : AGL(@"未启用", @"Disabled");
        } else {
            NSArray *fwds = self.cfg[@"port_forwards"] ?: @[];
            cell.imageView.image = [UIImage systemImageNamed:@"arrow.uturn.forward.circle"];
            cell.imageView.tintColor = fwds.count > 0 ? [AGTheme accentEmerald] : [AGTheme textSecondary];
            cell.textLabel.text = AGL(@"静态端口映射 (DNAT)", @"Static Port Forwards (DNAT)");
            cell.detailTextLabel.text = fwds.count > 0
                ? [NSString stringWithFormat:AGL(@"%lu 条映射规则", @"%lu forwarding rules"), (unsigned long)fwds.count]
                : AGL(@"暂无规则", @"No rules");
        }
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }

    if (indexPath.section == 2) {
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.imageView.image = [UIImage systemImageNamed:@"arrow.left.arrow.right.circle.fill"];
        cell.imageView.tintColor = [AGTheme accentBlue];
        cell.textLabel.text = AGL(@"活跃连接 / NAT 状态表", @"Active PF NAT Connections");
        cell.detailTextLabel.text = @"XNU /dev/pf DIOCGETSTATES";
        return cell;
    }

    // Section 3: PCAP files
    if (self.pcapFiles.count == 0) {
        cell.textLabel.text = AGL(@"暂无抓包文件", @"No saved PCAP files");
        cell.textLabel.textColor = [AGTheme textTertiary];
        cell.textLabel.textAlignment = NSTextAlignmentCenter;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    NSDictionary *f = self.pcapFiles[(NSUInteger)indexPath.row];
    cell.imageView.image = [UIImage systemImageNamed:@"doc.zipper"];
    cell.imageView.tintColor = [AGTheme accentBlue];
    cell.textLabel.text = [f[@"path"] lastPathComponent] ?: @"capture.pcap";
    cell.textLabel.font = [AGTheme fontMono:13.0 weight:UIFontWeightMedium];
    cell.detailTextLabel.text = AGFormatBytes([f[@"size"] unsignedLongLongValue]);
    return cell;
}

#pragma mark - Actions

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [AGTheme hapticLight];

    if (indexPath.section == 0) {
        if (indexPath.row == 0) {
            BOOL on = [self.captureStatus[@"active"] boolValue];
            NSString *m = on ? @"capture.stop" : @"capture.start";
            NSDictionary *p = on ? @{} : @{ @"interface": @"bridge100", @"timeout_sec": @60 };
            AGRpcAsync(m, p, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
                [AGTheme showToast:(err ?: (on ? AGL(@"抓包已停止", @"Capture stopped") : AGL(@"抓包已启动", @"Capture started"))) inView:self.view isError:(err != nil)];
                [self reloadAll];
            });
        } else if (indexPath.row == 1) {
            BOOL on = [self.dnsSnoopStatus[@"active"] boolValue];
            NSString *m = on ? @"dns_snoop.stop" : @"dns_snoop.start";
            NSDictionary *p = on ? @{} : @{ @"interface": @"bridge100", @"timeout_sec": @300 };
            AGRpcAsync(m, p, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
                if (err) [AGTheme showToast:err inView:self.view isError:YES];
                [self reloadAll];
            });
        } else if (indexPath.row == 2) {
            [self.navigationController pushViewController:[[AGSnoopLogController alloc] initWithMode:@"dns"] animated:YES];
        } else if (indexPath.row == 3) {
            BOOL on = [self.tlsSnoopStatus[@"active"] boolValue];
            NSString *m = on ? @"tls_snoop.stop" : @"tls_snoop.start";
            NSDictionary *p = on ? @{} : @{ @"interface": @"bridge100", @"timeout_sec": @300 };
            AGRpcAsync(m, p, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
                if (err) [AGTheme showToast:err inView:self.view isError:YES];
                [self reloadAll];
            });
        } else {
            [self.navigationController pushViewController:[[AGSnoopLogController alloc] initWithMode:@"tls"] animated:YES];
        }
        return;
    }

    if (indexPath.section == 1) {
        if (indexPath.row == 0) [self promptMitmRule];
        else if (indexPath.row == 1) [self promptDnsOverride];
        else [self promptPortForward];
        return;
    }

    if (indexPath.section == 2) {
        [self.navigationController pushViewController:[[AGSessionsController alloc] initWithStyle:UITableViewStyleInsetGrouped] animated:YES];
        return;
    }

    if (indexPath.section == 3 && self.pcapFiles.count > 0) {
        NSString *path = self.pcapFiles[(NSUInteger)indexPath.row][@"path"];
        if (path.length) {
            NSURL *url = [NSURL fileURLWithPath:path];
            UIActivityViewController *avc = [[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
            [self presentViewController:avc animated:YES completion:nil];
        }
    }
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    return (indexPath.section == 3 && self.pcapFiles.count > 0);
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle == UITableViewCellEditingStyleDelete && indexPath.section == 3) {
        NSString *path = self.pcapFiles[(NSUInteger)indexPath.row][@"path"] ?: @"";
        AGRpcAsync(@"capture.delete", @{ @"path": path }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            if (err) [AGTheme showToast:err inView:self.view isError:YES];
            [self reloadAll];
        });
    }
}

- (void)promptMitmRule {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"MITM 透明转发", @"MITM Redirect")
                                                                message:AGL(@"将客户端 80/443 流量重定向到调试代理", @"Redirect client 80/443 traffic to proxy")
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = AGL(@"客户端 IP (留空=全部)", @"Client IP (empty=all)"); }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = AGL(@"代理主机 IP (如 192.168.1.10)", @"Target host IP"); }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"8888"; tf.text = @"8888"; tf.keyboardType = UIKeyboardTypeNumberPad; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"清除全部规则", @"Clear All") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        AGRpcAsync(@"redirect.clear", @{}, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadAll]; });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"应用", @"Apply") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *host = ac.textFields[1].text ?: @"";
        NSInteger port = [ac.textFields[2].text integerValue];
        if (host.length == 0 || port <= 0) return;
        NSDictionary *rule = @{
            @"client_ip": ac.textFields[0].text ?: @"",
            @"proto": @"tcp",
            @"dst_ports": @[@80, @443],
            @"target_host": host,
            @"target_port": @(port),
        };
        AGRpcAsync(@"redirect.set", @{ @"rules": @[rule] }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            [AGTheme showToast:(err ?: AGL(@"MITM 规则已生效", @"MITM rule active")) inView:self.view isError:(err != nil)];
            [self reloadAll];
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptDnsOverride {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"DNS 重定向", @"DNS Override")
                                                                message:AGL(@"拦截 bridge100:53 并转发至指定 DNS", @"Redirect bridge100:53 to target DNS")
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"223.5.5.5";
        tf.text = self.cfg[@"dns_override"][@"server"] ?: @"223.5.5.5";
    }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"关闭", @"Clear") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        AGRpcAsync(@"dns_override.clear", @{}, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadAll]; });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"应用", @"Apply") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *srv = ac.textFields.firstObject.text ?: @"";
        if (srv.length == 0) return;
        AGRpcAsync(@"dns_override.set", @{ @"server": srv, @"port": @53 }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            [AGTheme showToast:(err ?: AGL(@"DNS 重定向已启用", @"DNS override active")) inView:self.view isError:(err != nil)];
            [self reloadAll];
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptPortForward {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"静态端口映射 (DNAT)", @"Port Forward (DNAT)")
                                                                message:nil
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = AGL(@"监听端口 (如 8080)", @"Listen port (e.g. 8080)"); tf.keyboardType = UIKeyboardTypeNumberPad; }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = AGL(@"内网目标 IP (如 172.20.10.2)", @"Target IP (e.g. 172.20.10.2)"); }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = AGL(@"目标端口 (如 80)", @"Target port (e.g. 80)"); tf.keyboardType = UIKeyboardTypeNumberPad; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"清空规则", @"Clear All") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        AGRpcAsync(@"forward.clear", @{}, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadAll]; });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"添加", @"Add") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSInteger lp = [ac.textFields[0].text integerValue];
        NSString *tip = ac.textFields[1].text ?: @"";
        NSInteger tp = [ac.textFields[2].text integerValue];
        if (lp <= 0 || tip.length == 0 || tp <= 0) return;
        NSMutableArray *rules = [NSMutableArray arrayWithArray:(self.cfg[@"port_forwards"] ?: @[])];
        [rules addObject:@{ @"in_iface": @"en0", @"listen_port": @(lp), @"target_ip": tip, @"target_port": @(tp), @"proto": @"tcp" }];
        AGRpcAsync(@"forward.set", @{ @"rules": rules }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            [AGTheme showToast:(err ?: AGL(@"端口映射已添加", @"Port forward added")) inView:self.view isError:(err != nil)];
            [self reloadAll];
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end
