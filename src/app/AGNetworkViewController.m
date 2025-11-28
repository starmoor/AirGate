#import "AGNetworkViewController.h"
#import "AGAdapterHelper.h"
#import "AGAppDataStore.h"
#import "AGAppTheme.h"
#import "AGIPv4Classifier.h"
#import "AGInterfaceDetailController.h"
#import "AGRpcClient.h"

@interface AGNetworkViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UISegmentedControl *segment;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UIRefreshControl *refreshControl;

@property (nonatomic, strong) NSArray<NSDictionary *> *primaryIfaces;
@property (nonatomic, strong) NSArray<NSDictionary *> *systemIfaces;
@property (nonatomic, strong) NSArray<NSDictionary *> *idleIfaces;
@property (nonatomic, assign) BOOL showSystemIfaces;
@end

@implementation AGNetworkViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = AGL(@"网络", @"Network");
    self.view.backgroundColor = [AGTheme canvasColor];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;

    self.segment = [[UISegmentedControl alloc] initWithItems:@[
        AGL(@"设备", @"Clients"),
        AGL(@"接口", @"Interfaces"),
    ]];
    self.segment.selectedSegmentIndex = 0;
    [self.segment addTarget:self action:@selector(segmentChanged) forControlEvents:UIControlEventValueChanged];
    self.navigationItem.titleView = self.segment;

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"arrow.clockwise"]
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(manualRefresh)];

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    self.tableView.backgroundColor = [AGTheme canvasColor];
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 68;
    [self.view addSubview:self.tableView];

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    self.tableView.refreshControl = self.refreshControl;

    [NSLayoutConstraint activateConstraints:@[
        [self.tableView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(onStoreUpdated)
                                                 name:AGDataStoreDidUpdateNotification
                                               object:nil];
    [self rebuildInterfaceBuckets];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [[AGAppDataStore shared] refreshAllWithCompletion:nil];
}

- (void)manualRefresh {
    [[AGAppDataStore shared] refreshAllWithCompletion:nil];
}

- (void)segmentChanged {
    [AGTheme hapticLight];
    [self.tableView reloadData];
}

- (void)onStoreUpdated {
    [self.refreshControl endRefreshing];
    [self rebuildInterfaceBuckets];
    [self.tableView reloadData];
}

- (void)rebuildInterfaceBuckets {
    AGAppDataStore *store = [AGAppDataStore shared];
    NSString *resolved = store.gatewayStatus[@"effective_uplink"] ?: store.gatewayStatus[@"resolved_uplink"];
    NSMutableArray *b0 = [NSMutableArray array];
    NSMutableArray *b1 = [NSMutableArray array];
    NSMutableArray *b2 = [NSMutableArray array];
    for (NSDictionary *iface in store.interfaces) {
        NSInteger bucket = AGAdapterGroupBucket(iface, resolved);
        if (bucket == 0) [b0 addObject:iface];
        else if (bucket == 1) [b1 addObject:iface];
        else [b2 addObject:iface];
    }
    self.primaryIfaces = b0;
    self.systemIfaces = b1;
    self.idleIfaces = b2;
}

#pragma mark - Table Data Source

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    if (self.segment.selectedSegmentIndex == 0) return 1;
    return self.showSystemIfaces ? 3 : 2;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (self.segment.selectedSegmentIndex == 0) {
        NSUInteger cnt = [AGAppDataStore shared].clients.count;
        return [NSString stringWithFormat:AGL(@"已连接设备 (%lu)", @"CONNECTED CLIENTS (%lu)"), (unsigned long)cnt];
    }
    if (section == 0) return AGL(@"主要网络接口", @"PRIMARY INTERFACES");
    if (!self.showSystemIfaces) return AGL(@"更多接口", @"MORE");
    if (section == 1) return [NSString stringWithFormat:AGL(@"系统后台通道 (%lu)", @"SYSTEM CHANNELS (%lu)"), (unsigned long)self.systemIfaces.count];
    return [NSString stringWithFormat:AGL(@"空闲 / 未配置 (%lu)", @"IDLE / UNCONFIGURED (%lu)"), (unsigned long)self.idleIfaces.count];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (self.segment.selectedSegmentIndex == 0) {
        NSUInteger c = [AGAppDataStore shared].clients.count;
        return c > 0 ? (NSInteger)c : 1;
    }
    if (section == 0) return (NSInteger)self.primaryIfaces.count;
    if (!self.showSystemIfaces) return 1;
    if (section == 1) return (NSInteger)self.systemIfaces.count;
    return (NSInteger)self.idleIfaces.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (self.segment.selectedSegmentIndex == 0) {
        return [self clientCellAtIndexPath:indexPath];
    }
    if (!self.showSystemIfaces && indexPath.section == 1) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        cell.backgroundColor = [AGTheme cardColor];
        cell.textLabel.text = AGL(@"展开系统与空闲接口", @"Show System & Idle Interfaces");
        cell.textLabel.textColor = [AGTheme accentBlue];
        cell.textLabel.font = [AGTheme fontRounded:14.5 weight:UIFontWeightSemibold];
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%lu", (unsigned long)(self.systemIfaces.count + self.idleIfaces.count)];
        cell.detailTextLabel.font = [AGTheme fontMono:13.0 weight:UIFontWeightMedium];
        return cell;
    }
    NSArray<NSDictionary *> *list = (indexPath.section == 0) ? self.primaryIfaces
                                  : (indexPath.section == 1 ? self.systemIfaces : self.idleIfaces);
    return [self interfaceCellForInfo:list[(NSUInteger)indexPath.row]];
}

- (UITableViewCell *)clientCellAtIndexPath:(NSIndexPath *)indexPath {
    NSArray<NSDictionary *> *clients = [AGAppDataStore shared].clients;
    if (clients.count == 0) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.backgroundColor = [AGTheme cardColor];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = AGL(@"暂无已连接的热点设备", @"No hotspot clients connected");
        cell.textLabel.textAlignment = NSTextAlignmentCenter;
        cell.textLabel.textColor = [AGTheme textTertiary];
        cell.textLabel.font = [AGTheme fontBody:14.0 weight:UIFontWeightMedium];
        return cell;
    }

    NSDictionary *c = clients[(NSUInteger)indexPath.row];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.backgroundColor = [AGTheme cardColor];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;

    BOOL blocked = [c[@"blocked"] boolValue];
    NSString *alias = c[@"alias"] ?: @"";
    NSString *host = c[@"hostname"] ?: @"";
    NSString *vendor = c[@"vendor"] ?: @"";
    NSString *ip = c[@"ip"] ?: @"";
    NSString *mac = c[@"mac"] ?: @"";
    NSString *name = alias.length ? alias : (host.length ? host : (vendor.length ? vendor : ip));

    UIImageSymbolConfiguration *icfg = [UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightSemibold];
    cell.imageView.image = [UIImage systemImageNamed:(blocked ? @"hand.raised.fill" : @"laptopcomputer.and.iphone") withConfiguration:icfg];
    cell.imageView.tintColor = blocked ? [AGTheme accentRose] : [AGTheme accentBlue];

    cell.textLabel.text = blocked ? [NSString stringWithFormat:@"%@ · %@", name, AGL(@"已拦截", @"Blocked")] : name;
    cell.textLabel.font = [AGTheme fontBody:15.0 weight:UIFontWeightSemibold];
    cell.textLabel.textColor = blocked ? [AGTheme accentRose] : [AGTheme textPrimary];

    uint64_t rxBps = [c[@"rx_bps"] unsignedLongLongValue];
    uint64_t txBps = [c[@"tx_bps"] unsignedLongLongValue];
    NSMutableString *sub = [NSMutableString stringWithFormat:@"%@  %@", ip, mac.length ? mac : @""];
    if (rxBps + txBps > 0) {
        [sub appendFormat:@"\n↓ %@  ↑ %@", AGFormatSpeed(rxBps), AGFormatSpeed(txBps)];
    }
    cell.detailTextLabel.text = sub;
    cell.detailTextLabel.font = [AGTheme fontMono:11.5 weight:UIFontWeightRegular];
    cell.detailTextLabel.textColor = [AGTheme textSecondary];
    cell.detailTextLabel.numberOfLines = 2;
    return cell;
}

- (UITableViewCell *)interfaceCellForInfo:(NSDictionary *)iface {
    AGAppDataStore *store = [AGAppDataStore shared];
    NSString *resolved = store.gatewayStatus[@"effective_uplink"] ?: store.gatewayStatus[@"resolved_uplink"];
    BOOL hsActive = [store.gatewayStatus[@"hotspot_active"] boolValue];

    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.backgroundColor = [AGTheme cardColor];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;

    NSString *name = iface[@"name"] ?: @"";
    NSString *kind = iface[@"kind"] ?: @"other";
    NSString *v4 = iface[@"ipv4"] ?: @"";
    BOOL up = [iface[@"up"] boolValue] && [iface[@"running"] boolValue];
    BOOL isUplink = resolved.length && [name isEqualToString:resolved];

    NSString *sym = @"network";
    UIColor *tint = up ? [AGTheme accentBlue] : [AGTheme textTertiary];
    if ([kind isEqualToString:@"wifi"]) sym = @"wifi";
    else if ([kind isEqualToString:@"vpn"]) { sym = @"lock.shield.fill"; tint = up ? [AGTheme accentViolet] : [AGTheme textTertiary]; }
    else if ([kind isEqualToString:@"usb"]) { sym = @"cable.connector"; tint = up ? [AGTheme accentCyan] : [AGTheme textTertiary]; }
    else if ([kind isEqualToString:@"cellular"]) { sym = @"antenna.radiowaves.left.and.right"; tint = up ? [AGTheme accentEmerald] : [AGTheme textTertiary]; }
    else if ([kind isEqualToString:@"bridge"] || [kind isEqualToString:@"ap"]) { sym = @"personalhotspot"; tint = hsActive ? [AGTheme accentEmerald] : [AGTheme textTertiary]; }

    UIImageSymbolConfiguration *icfg = [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold];
    cell.imageView.image = [UIImage systemImageNamed:sym withConfiguration:icfg];
    cell.imageView.tintColor = tint;

    NSString *role = AGAdapterRoleBadge(iface, resolved, hsActive);
    cell.textLabel.text = isUplink
        ? [NSString stringWithFormat:@"%@ · %@", AGAdapterDisplayName(iface), AGL(@"当前出口", @"Uplink")]
        : AGAdapterDisplayName(iface);
    cell.textLabel.font = [AGTheme fontBody:15.0 weight:UIFontWeightSemibold];
    cell.textLabel.textColor = isUplink ? [AGTheme accentEmerald] : [AGTheme textPrimary];

    NSString *tag = AGIPv4DiagnosticTag(v4, AGAppIsZh(), NO);
    NSMutableString *sub = [NSMutableString stringWithFormat:@"%@  %@", name, v4.length ? v4 : @"--"];
    if (tag.length) [sub appendFormat:@" [%@]", tag];
    if (role.length) [sub appendFormat:@" · %@", role];
    uint64_t rx = [iface[@"rx_bytes"] unsignedLongLongValue];
    uint64_t tx = [iface[@"tx_bytes"] unsignedLongLongValue];
    if (rx + tx > 0) {
        [sub appendFormat:@"\n↓ %@  ↑ %@", AGFormatBytes(rx), AGFormatBytes(tx)];
    }
    cell.detailTextLabel.text = sub;
    cell.detailTextLabel.font = [AGTheme fontMono:11.5 weight:UIFontWeightRegular];
    cell.detailTextLabel.textColor = [AGTheme textSecondary];
    cell.detailTextLabel.numberOfLines = 2;
    return cell;
}

#pragma mark - Selection & Actions

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.segment.selectedSegmentIndex == 0) {
        NSArray<NSDictionary *> *clients = [AGAppDataStore shared].clients;
        if (clients.count == 0) return;
        [self presentClientActions:clients[(NSUInteger)indexPath.row]];
        return;
    }
    if (!self.showSystemIfaces && indexPath.section == 1) {
        self.showSystemIfaces = YES;
        [self.tableView reloadData];
        return;
    }
    NSArray<NSDictionary *> *list = (indexPath.section == 0) ? self.primaryIfaces
                                  : (indexPath.section == 1 ? self.systemIfaces : self.idleIfaces);
    NSDictionary *iface = list[(NSUInteger)indexPath.row];
    AGInterfaceDetailController *vc = [[AGInterfaceDetailController alloc] initWithInterfaceInfo:iface];
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)presentClientActions:(NSDictionary *)client {
    NSString *ip = client[@"ip"] ?: @"";
    NSString *mac = client[@"mac"] ?: @"";
    NSString *alias = client[@"alias"] ?: @"";
    NSString *host = client[@"hostname"] ?: @"";
    NSString *name = alias.length ? alias : (host.length ? host : ip);
    BOOL blocked = [client[@"blocked"] boolValue];

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:name
                                                                   message:[NSString stringWithFormat:@"%@\n%@", ip, mac]
                                                            preferredStyle:UIAlertControllerStyleActionSheet];

    if (mac.length > 0) {
        [sheet addAction:[UIAlertAction actionWithTitle:AGL(@"设置设备备注", @"Rename Alias") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [self promptRenameClient:mac currentAlias:alias];
        }]];
        [sheet addAction:[UIAlertAction actionWithTitle:AGL(@"绑定静态 DHCP IP", @"Pin Static DHCP IP") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [self pinStaticDhcpForMac:mac ip:ip name:name];
        }]];
        [sheet addAction:[UIAlertAction actionWithTitle:AGL(@"发送 Wake-on-LAN 唤醒", @"Send Wake-on-LAN") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            AGRpcAsync(@"network.wol", @{ @"mac": mac, @"interface": @"bridge100" }, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
                [AGTheme showToast:(err ?: AGL(@"已发送魔术包", @"Magic packet sent")) inView:self.view isError:(err != nil)];
            });
        }]];
    }

    if (ip.length > 0) {
        [sheet addAction:[UIAlertAction actionWithTitle:AGL(@"配置 MITM 透明转发", @"MITM Transparent Redirect") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [self promptMitmForClientIP:ip];
        }]];
        [sheet addAction:[UIAlertAction actionWithTitle:AGL(@"复制 IP 地址", @"Copy IP Address") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [UIPasteboard generalPasteboard].string = ip;
            [AGTheme showToast:AGL(@"已复制 IP", @"IP Copied") inView:self.view isError:NO];
        }]];
        NSString *blkTitle = blocked ? AGL(@"解除拦截", @"Unblock Client") : AGL(@"拦截此设备流量", @"Block Client");
        [sheet addAction:[UIAlertAction actionWithTitle:blkTitle
                                                  style:(blocked ? UIAlertActionStyleDefault : UIAlertActionStyleDestructive)
                                                handler:^(UIAlertAction *a) {
            NSString *method = blocked ? @"clients.unblock" : @"clients.block";
            AGRpcAsync(method, @{ @"ip": ip }, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
                if (err) [AGTheme showToast:err inView:self.view isError:YES];
                else {
                    [AGTheme hapticSuccess];
                    [[AGAppDataStore shared] refreshAllWithCompletion:nil];
                }
            });
        }]];
    }

    [sheet addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)promptRenameClient:(NSString *)mac currentAlias:(NSString *)currentAlias {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"设备备注", @"Client Alias")
                                                                message:mac
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = currentAlias;
        tf.placeholder = AGL(@"留空则清除备注", @"Leave empty to clear");
    }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"保存", @"Save") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *val = [ac.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        AGRpcAsync(@"clients.rename", @{ @"mac": mac, @"alias": val }, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
            if (err) [AGTheme showToast:err inView:self.view isError:YES];
            else [[AGAppDataStore shared] refreshAllWithCompletion:nil];
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)pinStaticDhcpForMac:(NSString *)mac ip:(NSString *)ip name:(NSString *)name {
    AGRpcAsync(@"dhcp.static.add", @{ @"mac": mac, @"ip": ip, @"name": name ?: @"" }, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
        [AGTheme showToast:(err ?: AGL(@"已绑定静态 DHCP IP", @"Static DHCP lease pinned")) inView:self.view isError:(err != nil)];
    });
}

- (void)promptMitmForClientIP:(NSString *)clientIP {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"MITM 透明转发", @"MITM Redirect")
                                                                message:[NSString stringWithFormat:@"%@ (80, 443)", clientIP]
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = AGL(@"目标代理主机 IP (如 192.168.1.10)", @"Target host IP (e.g. 192.168.1.10)");
        tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = AGL(@"目标端口 (如 8888)", @"Target port (e.g. 8888)");
        tf.text = @"8888";
        tf.keyboardType = UIKeyboardTypeNumberPad;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"应用", @"Apply") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *host = ac.textFields[0].text ?: @"";
        NSInteger port = [ac.textFields[1].text integerValue];
        if (host.length == 0 || port <= 0) return;
        NSDictionary *rule = @{
            @"client_ip": clientIP,
            @"proto": @"tcp",
            @"dst_ports": @[@80, @443],
            @"target_host": host,
            @"target_port": @(port),
        };
        AGRpcAsync(@"redirect.set", @{ @"rules": @[rule] }, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
            [AGTheme showToast:(err ?: AGL(@"已启用透明转发", @"MITM redirect active")) inView:self.view isError:(err != nil)];
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end
