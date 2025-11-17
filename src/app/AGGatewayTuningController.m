#import "AGGatewayTuningController.h"
#import "AGAdapterHelper.h"
#import "AGRpcClient.h"

typedef NS_ENUM(NSInteger, AGTuningSection) {
    AGTuningSectionKnobs = 0,
    AGTuningSectionStats,
    AGTuningSectionReset,
    AGTuningSectionCount
};

@implementation AGGatewayTuningController {
    NSDictionary *_snap;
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
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_snap = res ?: @{};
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
        case AGTuningSectionKnobs: return AGL(@"XNU 内核转发与 TCP 参数", @"XNU Kernel TCP/IP Parameters");
        case AGTuningSectionStats: return AGL(@"内核协议栈实时状态", @"XNU Stack Telemetry");
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == AGTuningSectionKnobs) {
        return AGL(@"直接读写 XNU 内核 sysctl，重启 daemon 或恢复默认设置时自动还原系统初始值。",
                   @"Reads and writes XNU kernel sysctls directly; original system defaults are restored on reset.");
    }
    return nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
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

@end
