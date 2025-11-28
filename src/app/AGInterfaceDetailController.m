#import "AGInterfaceDetailController.h"
#import "AGAdapterHelper.h"
#import "AGAppDataStore.h"
#import "AGAppTheme.h"
#import "AGAuxControllers.h"
#import "AGIPv4Classifier.h"
#import "AGRpcClient.h"

@interface AGInterfaceDetailController ()
@property (nonatomic, strong) NSDictionary *iface;
@property (nonatomic, strong, nullable) NSDictionary *wifiRadio;
@property (nonatomic, strong, nullable) NSDictionary *cellularRadio;
@property (nonatomic, strong, nullable) NSDictionary *bridgeInfo;
@property (nonatomic, strong, nullable) NSDictionary *dhcpInfo;
@property (nonatomic, strong) NSArray<NSDictionary *> *ndpNeighbors;
@property (nonatomic, copy, nullable) NSString *probeSummary;
@end

@implementation AGInterfaceDetailController

- (instancetype)initWithInterfaceInfo:(NSDictionary *)iface {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _iface = iface ?: @{};
        _ndpNeighbors = @[];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = [NSString stringWithFormat:@"%@ (%@)", AGAdapterDisplayName(self.iface), self.iface[@"name"] ?: @""];
    self.view.backgroundColor = [AGTheme canvasColor];
    self.tableView.backgroundColor = [AGTheme canvasColor];

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"arrow.clockwise"]
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(loadDetails)];

    UIRefreshControl *rc = [[UIRefreshControl alloc] init];
    [rc addTarget:self action:@selector(loadDetails) forControlEvents:UIControlEventValueChanged];
    self.refreshControl = rc;

    [self loadDetails];
}

- (void)loadDetails {
    NSString *name = self.iface[@"name"] ?: @"";
    NSString *kind = self.iface[@"kind"] ?: @"other";

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray *ifs = AGRpcCall(@"network.interfaces", @{}, nil)[@"result"][@"interfaces"];
        NSDictionary *fresh = nil;
        for (NSDictionary *i in ifs) {
            if ([i[@"name"] isEqualToString:name]) { fresh = i; break; }
        }
        NSDictionary *dInfo = ([name isEqualToString:@"en0"] || [kind isEqualToString:@"usb"])
            ? AGRpcCall(@"dhcp.client.info", @{ @"interface": name }, nil)[@"result"] : nil;
        NSDictionary *wInfo = [name isEqualToString:@"en0"]
            ? AGRpcCall(@"wifi.radio", @{}, nil)[@"result"] : nil;
        NSDictionary *cInfo = [name hasPrefix:@"pdp_ip"]
            ? AGRpcCall(@"cellular.radio", @{}, nil)[@"result"] : nil;
        NSDictionary *bInfo = [name isEqualToString:@"bridge100"]
            ? AGRpcCall(@"bridge.info", @{}, nil)[@"result"] : nil;
        NSArray *ndp = AGRpcCall(@"network.ndp", @{ @"interface": name }, nil)[@"result"][@"neighbors"];

        dispatch_async(dispatch_get_main_queue(), ^{
            if (fresh) self.iface = fresh;
            self.dhcpInfo = [dInfo isKindOfClass:[NSDictionary class]] ? dInfo : nil;
            self.wifiRadio = [wInfo isKindOfClass:[NSDictionary class]] ? wInfo : nil;
            self.cellularRadio = [cInfo isKindOfClass:[NSDictionary class]] ? cInfo : nil;
            self.bridgeInfo = [bInfo isKindOfClass:[NSDictionary class]] ? bInfo : nil;
            self.ndpNeighbors = [ndp isKindOfClass:[NSArray class]] ? ndp : @[];
            [self.refreshControl endRefreshing];
            [self.tableView reloadData];
        });
    });
}

#pragma mark - Sections

- (NSArray<NSString *> *)activeSections {
    NSMutableArray *secs = [NSMutableArray arrayWithObjects:@"overview", @"actions", nil];
    NSString *name = self.iface[@"name"] ?: @"";
    NSString *kind = self.iface[@"kind"] ?: @"other";
    if ([name isEqualToString:@"en0"] && self.wifiRadio) [secs addObject:@"wifi_rf"];
    if ([name hasPrefix:@"pdp_ip"] && self.cellularRadio) [secs addObject:@"cell_rf"];
    if ([name isEqualToString:@"bridge100"] && self.bridgeInfo) [secs addObject:@"bridge"];
    if ([name isEqualToString:@"en0"] || [kind isEqualToString:@"usb"]) [secs addObject:@"dhcp"];
    [secs addObject:@"config"];
    if (self.ndpNeighbors.count > 0) [secs addObject:@"ndp"];
    return secs;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return (NSInteger)[self activeSections].count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    NSString *key = [self activeSections][(NSUInteger)section];
    if ([key isEqualToString:@"overview"]) return AGL(@"接口概览", @"OVERVIEW");
    if ([key isEqualToString:@"actions"])  return AGL(@"快捷操作", @"QUICK ACTIONS");
    if ([key isEqualToString:@"wifi_rf"])  return AGL(@"Wi-Fi 射频遥测", @"WI-FI RF TELEMETRY");
    if ([key isEqualToString:@"cell_rf"])  return AGL(@"5G / LTE 蜂窝射频", @"5G / LTE CELLULAR RF");
    if ([key isEqualToString:@"bridge"])   return AGL(@"网桥二层转发表", @"L2 BRIDGE TABLE");
    if ([key isEqualToString:@"dhcp"])     return AGL(@"DHCP 客户端", @"DHCP CLIENT");
    if ([key isEqualToString:@"config"])   return AGL(@"底层参数", @"INTERFACE CONFIG");
    if ([key isEqualToString:@"ndp"])      return AGL(@"IPv6 NDP 邻居", @"IPV6 NDP NEIGHBORS");
    return nil;
}

- (NSArray<NSArray<NSString *> *> *)overviewRows {
    NSString *v4 = self.iface[@"ipv4"] ?: @"";
    NSString *v6 = self.iface[@"ipv6"] ?: @"";
    NSString *mac = self.iface[@"mac"] ?: @"";
    BOOL up = [self.iface[@"up"] boolValue] && [self.iface[@"running"] boolValue];
    uint64_t rx = [self.iface[@"rx_bytes"] unsignedLongLongValue];
    uint64_t tx = [self.iface[@"tx_bytes"] unsignedLongLongValue];
    NSMutableArray *r = [NSMutableArray array];
    [r addObject:@[AGL(@"名称", @"BSD Name"), self.iface[@"name"] ?: @"--"]];
    [r addObject:@[AGL(@"用途", @"Purpose"), AGAdapterPurpose(self.iface)]];
    [r addObject:@[AGL(@"状态", @"State"), up ? AGL(@"UP · 运行中", @"UP · RUNNING") : AGL(@"DOWN / 未就绪", @"DOWN")]];
    [r addObject:@[@"IPv4", v4.length ? v4 : @"--"]];
    NSString *tag = AGIPv4HighSignalTag(v4, AGAppIsZh());
    if (tag.length) [r addObject:@[AGL(@"IPv4 分类", @"IPv4 Class"), tag]];
    if (v6.length) [r addObject:@[@"IPv6", v6]];
    if (mac.length) [r addObject:@[@"MAC", mac]];
    [r addObject:@[AGL(@"累计流量", @"Traffic"), [NSString stringWithFormat:@"↓ %@  ↑ %@", AGFormatBytes(rx), AGFormatBytes(tx)]]];
    if (self.probeSummary.length) [r addObject:@[AGL(@"连通性探测", @"Probe RTT"), self.probeSummary]];
    return r;
}

- (NSArray<NSArray<NSString *> *> *)wifiRows {
    NSDictionary *w = self.wifiRadio ?: @{};
    NSMutableArray *r = [NSMutableArray array];
    if ([w[@"ssid"] length]) [r addObject:@[@"SSID", w[@"ssid"]]];
    NSString *ch = [NSString stringWithFormat:@"CH %@ (%@ / %@ MHz)", w[@"channel"] ?: @"--", w[@"band"] ?: @"--", w[@"width_mhz"] ?: @"--"];
    [r addObject:@[AGL(@"信道 / 频宽", @"Channel"), ch]];
    [r addObject:@[AGL(@"信号 / 噪声 / SNR", @"RSSI / Noise / SNR"),
                   [NSString stringWithFormat:@"%@ / %@ dBm · SNR %@ dB", w[@"rssi"] ?: @"--", w[@"noise"] ?: @"--", w[@"snr"] ?: @"--"]]];
    if (w[@"tx_rate_mbps"]) {
        [r addObject:@[AGL(@"协商速率", @"Link Rate"),
                       [NSString stringWithFormat:@"Tx %@ Mbps · MCS %@ · NSS %@", w[@"tx_rate_mbps"], w[@"mcs"] ?: @"--", w[@"nss"] ?: @"--"]]];
    }
    if (w[@"cca"]) [r addObject:@[AGL(@"信道占用率 (CCA)", @"Channel Util (CCA)"), [NSString stringWithFormat:@"%@%%", w[@"cca"]]]];
    if ([w[@"phy_mode"] length]) [r addObject:@[@"PHY / Security", [NSString stringWithFormat:@"%@ · %@", w[@"phy_mode"], w[@"security"] ?: @""]]];
    return r;
}

- (NSArray<NSArray<NSString *> *> *)cellularRows {
    NSArray *sims = [self.cellularRadio[@"sims"] isKindOfClass:[NSArray class]] ? self.cellularRadio[@"sims"] : @[];
    NSMutableArray *r = [NSMutableArray array];
    for (NSDictionary *s in sims) {
        NSString *carrier = [s[@"carrier"] length] ? s[@"carrier"] : (s[@"label"] ?: @"SIM");
        NSString *rat = s[@"rat"] ?: @"--";
        [r addObject:@[carrier, [NSString stringWithFormat:@"%@ · RSRP %@ dBm · SNR %@", rat, s[@"rsrp"] ?: @"--", s[@"snr"] ?: @"--"]]];
        NSDictionary *sc = s[@"serving_cell"];
        if ([sc isKindOfClass:[NSDictionary class]] && sc[@"band"]) {
            [r addObject:@[AGL(@"服务小区", @"Serving Cell"),
                           [NSString stringWithFormat:@"Band %@ · %@ MHz · PCI %@ · CID %@", sc[@"band"], sc[@"bandwidth_mhz"] ?: @"--", sc[@"pci"] ?: @"--", sc[@"cell_id"] ?: @"--"]]];
        }
    }
    if (r.count == 0) [r addObject:@[AGL(@"状态", @"Status"), AGL(@"无活跃蜂窝数据", @"No active cellular RF")]];
    return r;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    NSString *key = [self activeSections][(NSUInteger)section];
    if ([key isEqualToString:@"overview"]) return (NSInteger)[self overviewRows].count;
    if ([key isEqualToString:@"actions"]) {
        NSString *kind = self.iface[@"kind"] ?: @"other";
        return [kind isEqualToString:@"usb"] ? 5 : 4;
    }
    if ([key isEqualToString:@"wifi_rf"]) return (NSInteger)[self wifiRows].count + 1;
    if ([key isEqualToString:@"cell_rf"]) return (NSInteger)[self cellularRows].count;
    if ([key isEqualToString:@"bridge"]) {
        NSArray *macs = self.bridgeInfo[@"mac_table"] ?: @[];
        return MAX(1, (NSInteger)macs.count + 1);
    }
    if ([key isEqualToString:@"dhcp"]) return 4;
    if ([key isEqualToString:@"config"]) return 3;
    if ([key isEqualToString:@"ndp"]) return (NSInteger)self.ndpNeighbors.count;
    return 0;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSString *key = [self activeSections][(NSUInteger)indexPath.section];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.backgroundColor = [AGTheme cardColor];
    cell.textLabel.font = [AGTheme fontBody:14.5 weight:UIFontWeightMedium];
    cell.detailTextLabel.font = [AGTheme fontMono:12.5 weight:UIFontWeightRegular];
    cell.detailTextLabel.textColor = [AGTheme textSecondary];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;

    if ([key isEqualToString:@"overview"]) {
        NSArray *pair = [self overviewRows][(NSUInteger)indexPath.row];
        cell.textLabel.text = pair[0];
        cell.detailTextLabel.text = pair[1];
        return cell;
    }

    if ([key isEqualToString:@"actions"]) {
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.textLabel.textColor = [AGTheme accentBlue];
        cell.textLabel.font = [AGTheme fontRounded:14.5 weight:UIFontWeightSemibold];
        BOOL up = [self.iface[@"up"] boolValue];
        if (indexPath.row == 0) {
            cell.textLabel.text = AGL(@"设为固定出口网卡", @"Pin as Gateway Uplink");
            cell.textLabel.textColor = AGCanBeUplinkAdapter(self.iface) ? [AGTheme accentEmerald] : [AGTheme textTertiary];
        } else if (indexPath.row == 1) {
            cell.textLabel.text = AGL(@"测试此接口连通性 (TCP Probe)", @"Probe Interface RTT");
        } else if (indexPath.row == 2) {
            cell.textLabel.text = AGL(@"在此接口启动 60 秒 PCAP 抓包", @"Start 60s PCAP Capture");
        } else if (indexPath.row == 3) {
            cell.textLabel.text = up ? AGL(@"关闭接口 (Link Down)", @"Bring Link Down") : AGL(@"启用接口 (Link Up)", @"Bring Link Up");
            cell.textLabel.textColor = up ? [AGTheme accentRose] : [AGTheme accentEmerald];
        } else if (indexPath.row == 4) {
            cell.textLabel.text = AGL(@"桥接到 bridge100 (USB L2 透传)", @"Attach / Detach USB L2 Bridge");
        }
        return cell;
    }

    if ([key isEqualToString:@"wifi_rf"]) {
        NSArray *rows = [self wifiRows];
        if (indexPath.row < (NSInteger)rows.count) {
            cell.textLabel.text = rows[(NSUInteger)indexPath.row][0];
            cell.detailTextLabel.text = rows[(NSUInteger)indexPath.row][1];
        } else {
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.textLabel.text = AGL(@"扫描附近 Wi-Fi 与信道拥挤度", @"Scan Nearby APs & Channels");
            cell.textLabel.textColor = [AGTheme accentBlue];
        }
        return cell;
    }

    if ([key isEqualToString:@"cell_rf"]) {
        NSArray *pair = [self cellularRows][(NSUInteger)indexPath.row];
        cell.textLabel.text = pair[0];
        cell.detailTextLabel.text = pair[1];
        return cell;
    }

    if ([key isEqualToString:@"bridge"]) {
        if (indexPath.row == 0) {
            NSArray *members = self.bridgeInfo[@"members"] ?: @[];
            cell.textLabel.text = AGL(@"成员端口", @"Member Ports");
            cell.detailTextLabel.text = members.count ? [members componentsJoinedByString:@", "] : @"--";
        } else {
            NSArray *macs = self.bridgeInfo[@"mac_table"] ?: @[];
            NSDictionary *m = macs[(NSUInteger)(indexPath.row - 1)];
            cell.textLabel.text = m[@"mac"] ?: @"--";
            cell.textLabel.font = [AGTheme fontMono:12.5 weight:UIFontWeightMedium];
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", m[@"port"] ?: @"", m[@"ip"] ?: @""];
        }
        return cell;
    }

    if ([key isEqualToString:@"dhcp"]) {
        if (indexPath.row == 0) {
            cell.textLabel.text = AGL(@"配置模式 / 路由器", @"Mode / Router");
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", self.dhcpInfo[@"config_method"] ?: @"DHCP", self.dhcpInfo[@"router"] ?: @"--"];
        } else if (indexPath.row == 1) {
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.textLabel.text = AGL(@"续租 DHCP (Renew)", @"Renew DHCP Lease");
            cell.textLabel.textColor = [AGTheme accentBlue];
        } else if (indexPath.row == 2) {
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.textLabel.text = AGL(@"设置静态 IPv4", @"Configure Static IPv4");
            cell.textLabel.textColor = [AGTheme accentBlue];
        } else {
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.textLabel.text = AGL(@"恢复自动 DHCP", @"Restore Auto DHCP");
            cell.textLabel.textColor = [AGTheme accentEmerald];
        }
        return cell;
    }

    if ([key isEqualToString:@"config"]) {
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        if (indexPath.row == 0) {
            cell.textLabel.text = AGL(@"修改 MTU", @"Set Interface MTU");
            cell.detailTextLabel.text = self.iface[@"mtu"] ? [NSString stringWithFormat:@"%@", self.iface[@"mtu"]] : @"1500";
        } else if (indexPath.row == 1) {
            cell.textLabel.text = AGL(@"修改 / 随机化 MAC 地址", @"Override / Randomize MAC");
            cell.textLabel.textColor = [AGTheme accentBlue];
        } else {
            cell.textLabel.text = AGL(@"恢复原始 MAC 地址", @"Restore Original MAC");
            cell.textLabel.textColor = [AGTheme accentAmber];
        }
        return cell;
    }

    if ([key isEqualToString:@"ndp"]) {
        NSDictionary *n = self.ndpNeighbors[(NSUInteger)indexPath.row];
        cell.textLabel.text = n[@"ip"] ?: @"--";
        cell.textLabel.font = [AGTheme fontMono:12.0 weight:UIFontWeightMedium];
        cell.detailTextLabel.text = n[@"mac"] ?: @"--";
        return cell;
    }

    return cell;
}

#pragma mark - Actions

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSString *key = [self activeSections][(NSUInteger)indexPath.section];
    NSString *name = self.iface[@"name"] ?: @"";

    if ([key isEqualToString:@"actions"]) {
        if (indexPath.row == 0 && AGCanBeUplinkAdapter(self.iface)) {
            AGRpcAsync(@"config.set", @{ @"uplink": @{ @"mode": @"interface", @"interface": name } }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
                [AGTheme showToast:(err ?: AGL(@"已固定出口网卡", @"Uplink pinned")) inView:self.view isError:(err != nil)];
                [[AGAppDataStore shared] refreshAllWithCompletion:nil];
            });
        } else if (indexPath.row == 1) {
            [AGTheme showToast:AGL(@"探测中…", @"Probing…") inView:self.view isError:NO];
            AGRpcAsync(@"network.probe", @{ @"interface": name, @"host": @"223.5.5.5", @"port": @443 }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
                if (err) {
                    [AGTheme showToast:err inView:self.view isError:YES];
                } else {
                    BOOL ok = [r[@"reachable"] boolValue];
                    self.probeSummary = ok ? [NSString stringWithFormat:@"%@ ms", r[@"rtt_ms"] ?: @"--"] : AGL(@"不可达", @"Unreachable");
                    [self.tableView reloadData];
                }
            });
        } else if (indexPath.row == 2) {
            AGRpcAsync(@"capture.start", @{ @"interface": name, @"timeout_sec": @60 }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
                [AGTheme showToast:(err ?: AGL(@"已开始 60 秒抓包", @"60s PCAP started")) inView:self.view isError:(err != nil)];
            });
        } else if (indexPath.row == 3) {
            BOOL targetUp = ![self.iface[@"up"] boolValue];
            AGRpcAsync(@"network.link_set", @{ @"interface": name, @"up": @(targetUp) }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
                if (err) [AGTheme showToast:err inView:self.view isError:YES];
                else [self loadDetails];
            });
        } else if (indexPath.row == 4) {
            AGRpcAsync(@"bridge.attach_usb", @{ @"interface": name, @"attached": @YES }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
                [AGTheme showToast:(err ?: AGL(@"已更新 USB 二层桥接", @"USB L2 bridge updated")) inView:self.view isError:(err != nil)];
            });
        }
        return;
    }

    if ([key isEqualToString:@"wifi_rf"] && indexPath.row == (NSInteger)[self wifiRows].count) {
        [self.navigationController pushViewController:[[AGWiFiRadarController alloc] initWithStyle:UITableViewStyleInsetGrouped] animated:YES];
        return;
    }

    if ([key isEqualToString:@"dhcp"]) {
        if (indexPath.row == 1) {
            AGRpcAsync(@"dhcp.client.renew", @{ @"interface": name }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
                [AGTheme showToast:(err ?: AGL(@"已发送 DHCP 续租", @"DHCP renew triggered")) inView:self.view isError:(err != nil)];
                [self loadDetails];
            });
        } else if (indexPath.row == 2) {
            [self promptStaticIPv4:name];
        } else if (indexPath.row == 3) {
            AGRpcAsync(@"dhcp.client.set_auto", @{ @"interface": name }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
                [AGTheme showToast:(err ?: AGL(@"已恢复自动 DHCP", @"Auto DHCP restored")) inView:self.view isError:(err != nil)];
                [self loadDetails];
            });
        }
        return;
    }

    if ([key isEqualToString:@"config"]) {
        if (indexPath.row == 0) [self promptSetMTU:name];
        else if (indexPath.row == 1) [self promptSetMAC:name];
        else if (indexPath.row == 2) {
            AGRpcAsync(@"interface.restore_mac", @{ @"interface": name }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
                [AGTheme showToast:(err ?: AGL(@"已恢复原始 MAC", @"MAC restored")) inView:self.view isError:(err != nil)];
                [self loadDetails];
            });
        }
    }
}

- (void)promptSetMTU:(NSString *)name {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"MTU" message:name preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"1280 - 1500";
        tf.keyboardType = UIKeyboardTypeNumberPad;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"应用", @"Apply") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSInteger mtu = [ac.textFields.firstObject.text integerValue];
        if (mtu < 576) return;
        AGRpcAsync(@"network.set_mtu", @{ @"interface": name, @"mtu": @(mtu) }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            [AGTheme showToast:(err ?: AGL(@"MTU 已更新", @"MTU updated")) inView:self.view isError:(err != nil)];
            [self loadDetails];
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptSetMAC:(NSString *)name {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"修改 MAC 地址", @"Override MAC") message:name preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"random / 02:aa:bb:cc:dd:ee";
        tf.text = @"random";
    }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"应用", @"Apply") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *mac = ac.textFields.firstObject.text ?: @"random";
        AGRpcAsync(@"interface.set_mac", @{ @"interface": name, @"mac": mac, @"persist": @NO }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            [AGTheme showToast:(err ?: AGL(@"MAC 已更新", @"MAC updated")) inView:self.view isError:(err != nil)];
            [self loadDetails];
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptStaticIPv4:(NSString *)name {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"静态 IPv4", @"Static IPv4") message:name preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"IP (e.g. 192.168.1.50)"; }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"Netmask"; tf.text = @"255.255.255.0"; }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"Router (e.g. 192.168.1.1)"; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"保存", @"Save") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *ip = ac.textFields[0].text ?: @"";
        NSString *mask = ac.textFields[1].text ?: @"255.255.255.0";
        NSString *gw = ac.textFields[2].text ?: @"";
        if (ip.length == 0) return;
        AGRpcAsync(@"dhcp.client.set_static", @{ @"interface": name, @"ip": ip, @"netmask": mask, @"router": gw }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            [AGTheme showToast:(err ?: AGL(@"静态 IPv4 已应用", @"Static IPv4 applied")) inView:self.view isError:(err != nil)];
            [self loadDetails];
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end
