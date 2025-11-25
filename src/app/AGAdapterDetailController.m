#import "AGAdapterDetailController.h"
#import "AGAdapterHelper.h"
#import "AGRpcClient.h"
#import "AGWiFiScanController.h"

typedef NS_ENUM(NSInteger, AGAdapterDetailSection) {
    AGAdapterDetailSectionInfo = 0,
    AGAdapterDetailSectionWiFiRF,
    AGAdapterDetailSectionCellRF,
    AGAdapterDetailSectionAddressing,
    AGAdapterDetailSectionTraffic,
    AGAdapterDetailSectionBridge,
    AGAdapterDetailSectionNDP,
    AGAdapterDetailSectionActions,
    AGAdapterDetailSectionCount
};

@implementation AGAdapterDetailController {
    NSDictionary *_adapter;
    NSString *_resolvedUplink;
    BOOL _hotspotActive;
    void (^_onModified)(void);
    NSDictionary *_radioInfo;
    NSDictionary *_cellRadioInfo;
    NSDictionary *_bridgeInfo;
    NSDictionary *_dhcpInfo;
    NSArray<NSDictionary *> *_ndpNeighbors;
    BOOL _isBridgeMember;
}

- (instancetype)initWithAdapter:(NSDictionary *)adapter
                 resolvedUplink:(NSString *)resolvedUplink
                  hotspotActive:(BOOL)hotspotActive
                     onModified:(void (^)(void))onModified {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _adapter = adapter ?: @{};
        _resolvedUplink = resolvedUplink ?: @"";
        _hotspotActive = hotspotActive;
        _onModified = [onModified copy];
        self.title = [NSString stringWithFormat:@"%@ (%@)", AGAdapterDisplayName(_adapter), _adapter[@"name"] ?: @""];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    UIRefreshControl *rc = [[UIRefreshControl alloc] init];
    [rc addTarget:self action:@selector(loadExtraInfo) forControlEvents:UIControlEventValueChanged];
    self.refreshControl = rc;
    [self loadExtraInfo];
}

- (BOOL)isWifiInterface {
    return [_adapter[@"name"] isEqualToString:@"en0"] || [_adapter[@"kind"] isEqualToString:@"wifi"];
}

- (BOOL)isCellularInterface {
    NSString *n = _adapter[@"name"] ?: @"";
    return [n hasPrefix:@"pdp_ip"] || [_adapter[@"kind"] isEqualToString:@"cellular"];
}

- (void)loadExtraInfo {
    NSString *name = _adapter[@"name"] ?: @"";
    NSString *kind = _adapter[@"kind"] ?: @"";
    BOOL isBridge = [name isEqualToString:@"bridge100"];
    BOOL isUsb = [kind isEqualToString:@"usb"];
    BOOL isWifi = [self isWifiInterface];
    BOOL isCell = [self isCellularInterface];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *rInfo = nil;
        NSDictionary *cInfo = nil;
        NSDictionary *bInfo = nil;
        NSDictionary *dInfo = nil;
        NSArray *ndp = nil;
        BOOL member = NO;

        if (name.length > 0) {
            dInfo = AGRpcCall(@"dhcp.client.info", @{ @"interface": name }, nil)[@"result"];
        }
        if (isWifi) {
            rInfo = AGRpcCall(@"wifi.radio", @{}, nil)[@"result"];
        }
        if (isCell) {
            cInfo = AGRpcCall(@"cellular.radio", @{}, nil)[@"result"];
        }
        if (isBridge || isUsb) {
            bInfo = AGRpcCall(@"bridge.info", @{}, nil)[@"result"];
            if (isUsb) {
                for (NSDictionary *m in bInfo[@"members"]) {
                    if ([m[@"name"] isEqualToString:name]) {
                        member = YES;
                        break;
                    }
                }
            }
            if (isBridge) {
                ndp = bInfo[@"ipv6_neighbors"];
            }
        }
        if (!isBridge && name.length > 0) {
            ndp = AGRpcCall(@"network.ndp", @{ @"interface": name }, nil)[@"result"][@"neighbors"];
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            self->_radioInfo = [rInfo isKindOfClass:[NSDictionary class]] ? rInfo : nil;
            self->_cellRadioInfo = [cInfo isKindOfClass:[NSDictionary class]] ? cInfo : nil;
            self->_bridgeInfo = bInfo;
            self->_dhcpInfo = [dInfo isKindOfClass:[NSDictionary class]] ? dInfo : nil;
            self->_ndpNeighbors = [ndp isKindOfClass:[NSArray class]] ? ndp : @[];
            self->_isBridgeMember = member;
            [self.refreshControl endRefreshing];
            [self.tableView reloadData];
        });
    });
}

- (BOOL)isBridgeInterface {
    return [_adapter[@"name"] isEqualToString:@"bridge100"];
}

- (BOOL)isUsbInterface {
    return [_adapter[@"kind"] isEqualToString:@"usb"];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return AGAdapterDetailSectionCount;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case AGAdapterDetailSectionInfo:       return AGL(@"适配器状态", @"Adapter Status");
        case AGAdapterDetailSectionWiFiRF:
            return ([self isWifiInterface] && [_radioInfo[@"available"] boolValue])
                ? AGL(@"Wi-Fi 射频遥测", @"Wi-Fi RF Telemetry")
                : nil;
        case AGAdapterDetailSectionCellRF:
            return ([self isCellularInterface] && [_cellRadioInfo[@"primary"] isKindOfClass:[NSDictionary class]])
                ? AGL(@"蜂窝 5G/LTE 射频遥测", @"Cellular 5G/LTE RF Telemetry")
                : nil;
        case AGAdapterDetailSectionAddressing: return AGL(@"网络地址", @"Addressing");
        case AGAdapterDetailSectionTraffic:    return AGL(@"流量与包统计", @"Interface Counters");
        case AGAdapterDetailSectionBridge: {
            if (![self isBridgeInterface]) return nil;
            NSArray *macs = _bridgeInfo[@"mac_table"];
            return [NSString stringWithFormat:@"%@ (%lu)", AGL(@"L2 网桥与 MAC 表", @"L2 Bridge & MAC Table"), (unsigned long)macs.count];
        }
        case AGAdapterDetailSectionNDP: {
            if (_ndpNeighbors.count == 0) return nil;
            return [NSString stringWithFormat:@"%@ (%lu)", AGL(@"IPv6 邻居 (NDP)", @"IPv6 Neighbors (NDP)"), (unsigned long)_ndpNeighbors.count];
        }
        case AGAdapterDetailSectionActions:    return AGL(@"操作与诊断", @"Actions & Diagnostics");
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == AGAdapterDetailSectionAddressing) {
        return AGL(@"点击任意地址行即可复制。", @"Tap any address row to copy.");
    }
    if (section == AGAdapterDetailSectionActions) {
        return AGL(@"连通性测试通过 IP_BOUND_IF 强制绑定此网卡直连探测，不受默认路由干扰。",
                   @"Connectivity probe binds directly to this interface via IP_BOUND_IF.");
    }
    return nil;
}

- (BOOL)hasMacAddress {
    return [_adapter[@"mac"] isKindOfClass:[NSString class]] && [_adapter[@"mac"] length] > 0;
}

- (BOOL)supportsDhcpClient {
    return [self isWifiInterface] || [self isUsbInterface] || [_dhcpInfo[@"managed"] boolValue];
}

- (BOOL)hasDhcpSummary {
    NSString *m = _dhcpInfo[@"method"];
    return ([m isKindOfClass:[NSString class]] && m.length > 0 && ![m isEqualToString:@"unknown"])
        || [_dhcpInfo[@"router"] length] > 0;
}

- (NSArray<NSString *> *)actionItems {
    NSMutableArray<NSString *> *items = [NSMutableArray array];
    if (AGCanBeUplinkAdapter(_adapter)) [items addObject:@"uplink"];
    [items addObject:@"probe"];
    [items addObject:@"mtu"];
    if ([self hasMacAddress]) [items addObject:@"mac"];
    if ([self supportsDhcpClient]) [items addObject:@"dhcp"];
    [items addObject:@"capture"];
    [items addObject:@"link"];
    if ([self isUsbInterface]) [items addObject:@"usb_bridge"];
    [items addObject:@"copy"];
    return items;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case AGAdapterDetailSectionInfo:       return 6;
        case AGAdapterDetailSectionWiFiRF:
            return ([self isWifiInterface] && [_radioInfo[@"available"] boolValue]) ? 7 : 0;
        case AGAdapterDetailSectionCellRF: {
            if (![self isCellularInterface] || ![_cellRadioInfo[@"primary"] isKindOfClass:[NSDictionary class]]) return 0;
            NSArray *sims = [_cellRadioInfo[@"sims"] isKindOfClass:[NSArray class]] ? _cellRadioInfo[@"sims"] : @[];
            return sims.count > 1 ? 6 : 5;
        }
        case AGAdapterDetailSectionAddressing: return [self hasDhcpSummary] ? 4 : 3;
        case AGAdapterDetailSectionTraffic:    return 3;
        case AGAdapterDetailSectionBridge: {
            if (![self isBridgeInterface] || ![_bridgeInfo[@"active"] boolValue]) return 0;
            NSArray *macs = _bridgeInfo[@"mac_table"];
            return 2 + (NSInteger)macs.count;
        }
        case AGAdapterDetailSectionNDP:
            return (NSInteger)MIN(_ndpNeighbors.count, (NSUInteger)20);
        case AGAdapterDetailSectionActions:
            return (NSInteger)[self actionItems].count;
        default: return 0;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;

    NSString *name = _adapter[@"name"] ?: @"";
    NSString *v4 = [_adapter[@"ipv4"] length] ? _adapter[@"ipv4"] : @"-";
    NSInteger prefix = [_adapter[@"ipv4_prefix"] integerValue];
    NSString *v4Display = (![v4 isEqualToString:@"-"] && prefix > 0)
        ? [NSString stringWithFormat:@"%@/%ld", v4, (long)prefix]
        : v4;
    NSString *v6 = [_adapter[@"ipv6"] length] ? _adapter[@"ipv6"] : @"-";
    NSString *mac = [_adapter[@"mac"] length] ? _adapter[@"mac"] : @"-";
    BOOL up = [_adapter[@"up"] boolValue] && [_adapter[@"running"] boolValue];
    BOOL p2p = [_adapter[@"point_to_point"] boolValue];
    NSUInteger mtu = [_adapter[@"mtu"] unsignedIntegerValue];

    if (indexPath.section == AGAdapterDetailSectionInfo) {
        if (indexPath.row == 0) {
            cell.textLabel.text = AGL(@"适配器名称", @"Name");
            cell.detailTextLabel.text = AGAdapterDisplayName(_adapter);
        } else if (indexPath.row == 1) {
            cell.textLabel.text = AGL(@"内核接口", @"Kernel Interface");
            cell.detailTextLabel.text = name;
        } else if (indexPath.row == 2) {
            cell.textLabel.text = AGL(@"用途", @"Purpose");
            cell.detailTextLabel.text = AGAdapterPurpose(_adapter);
        } else if (indexPath.row == 3) {
            cell.textLabel.text = AGL(@"链路状态", @"Link State");
            NSString *mode = p2p ? @"L3 P2P" : @"L2";
            cell.detailTextLabel.text = up
                ? [NSString stringWithFormat:@"%@ (%@)", AGL(@"已连接", @"UP"), mode]
                : AGL(@"未连接", @"DOWN");
            cell.detailTextLabel.textColor = up ? [UIColor systemGreenColor] : [UIColor secondaryLabelColor];
        } else if (indexPath.row == 4) {
            cell.textLabel.text = @"MTU";
            cell.detailTextLabel.text = mtu > 0 ? [NSString stringWithFormat:@"%lu B", (unsigned long)mtu] : @"-";
        } else {
            cell.textLabel.text = AGL(@"当前角色", @"Role");
            cell.detailTextLabel.text = AGAdapterRoleBadge(_adapter, _resolvedUplink, _hotspotActive);
        }
        return cell;
    }

    if (indexPath.section == AGAdapterDetailSectionWiFiRF) {
        NSDictionary *ch = _radioInfo[@"channel"] ?: @{};
        NSDictionary *awdl = _radioInfo[@"awdl"] ?: @{};
        if (indexPath.row == 0) {
            cell.textLabel.text = AGL(@"SSID / 信道", @"SSID / Channel");
            NSString *ssid = [_radioInfo[@"ssid"] length] ? _radioInfo[@"ssid"] : AGL(@"未关联", @"Not Associated");
            NSString *chStr = [ch[@"label"] length] ? ch[@"label"] : @"-";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", ssid, chStr];
        } else if (indexPath.row == 1) {
            cell.textLabel.text = AGL(@"信号 / 噪声 / SNR", @"RSSI / Noise / SNR");
            NSInteger rssi = [_radioInfo[@"rssi"] integerValue];
            NSInteger noise = [_radioInfo[@"noise"] integerValue];
            NSInteger snr = [_radioInfo[@"snr"] integerValue];
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%ld / %ld dBm · %ld dB", (long)rssi, (long)noise, (long)snr];
            if (rssi >= -60) cell.detailTextLabel.textColor = [UIColor systemGreenColor];
            else if (rssi >= -75) cell.detailTextLabel.textColor = [UIColor systemOrangeColor];
            else if (rssi < 0) cell.detailTextLabel.textColor = [UIColor systemRedColor];
        } else if (indexPath.row == 2) {
            cell.textLabel.text = AGL(@"信道负载 / 分天线", @"CCA / Per-Antenna");
            NSArray *ants = _radioInfo[@"per_antenna_rssi"];
            NSString *antStr = @"-";
            if ([ants isKindOfClass:[NSArray class]] && ants.count > 0) {
                NSMutableArray *parts = [NSMutableArray array];
                for (NSNumber *v in ants) [parts addObject:[NSString stringWithFormat:@"%ld", (long)v.integerValue]];
                antStr = [NSString stringWithFormat:@"[%@]", [parts componentsJoinedByString:@", "]];
            }
            cell.detailTextLabel.text = [NSString stringWithFormat:@"CCA %@%% · %@", _radioInfo[@"cca"] ?: @0, antStr];
        } else if (indexPath.row == 3) {
            cell.textLabel.text = AGL(@"速率 / 发射功率", @"Rate / TxPower");
            double tx = [_radioInfo[@"tx_rate_mbps"] doubleValue];
            NSInteger pwr = [_radioInfo[@"tx_power_dbm"] integerValue];
            cell.detailTextLabel.text = [NSString stringWithFormat:@"Tx %.0f Mbps · %ld dBm", tx, (long)pwr];
        } else if (indexPath.row == 4) {
            cell.textLabel.text = AGL(@"协议 / MCS / MIMO", @"PHY / MCS / MIMO");
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · MCS %@ · %@SS",
                                         _radioInfo[@"phy_mode"] ?: @"-",
                                         _radioInfo[@"mcs_index"] ?: @0,
                                         _radioInfo[@"max_nss"] ?: @0];
        } else if (indexPath.row == 5) {
            cell.textLabel.text = AGL(@"加密 / AWDL", @"Security / AWDL");
            NSString *awdlStr = [awdl[@"interface"] length]
                ? [NSString stringWithFormat:@"%@ (%@)", awdl[@"interface"], awdl[@"peer_count"] ?: @0]
                : @"-";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", _radioInfo[@"security"] ?: @"-", awdlStr];
        } else {
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.textLabel.text = AGL(@"扫描周边信道与 Wi-Fi", @"Scan Nearby Channels & APs");
            cell.textLabel.textColor = [UIColor systemBlueColor];
        }
        return cell;
    }

    if (indexPath.section == AGAdapterDetailSectionCellRF) {
        NSDictionary *sim = _cellRadioInfo[@"primary"] ?: @{};
        NSDictionary *sc = [sim[@"serving_cell"] isKindOfClass:[NSDictionary class]] ? sim[@"serving_cell"] : @{};
        if (indexPath.row == 0) {
            cell.textLabel.text = AGL(@"运营商 / PLMN", @"Carrier / PLMN");
            NSString *carrier = [sim[@"carrier"] length] ? sim[@"carrier"] : @"-";
            NSString *plmn = ([sim[@"mcc"] length] && [sim[@"mnc"] length])
                ? [NSString stringWithFormat:@"%@-%@", sim[@"mcc"], sim[@"mnc"]] : @"-";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", carrier, plmn];
        } else if (indexPath.row == 1) {
            cell.textLabel.text = AGL(@"制式 / VoLTE", @"RAT / IMS");
            NSString *rat = [sim[@"rat"] length] ? sim[@"rat"] : (sim[@"indicator"] ?: @"-");
            NSString *ims = [sim[@"ims_voice"] boolValue] ? @"IMS" : @"CS";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", rat, ims];
        } else if (indexPath.row == 2) {
            cell.textLabel.text = AGL(@"信号 / RSRP / SNR", @"Signal / RSRP / SNR");
            NSString *rsrpStr = sim[@"rsrp"] ? [NSString stringWithFormat:@"%@ dBm", sim[@"rsrp"]] : @"-";
            NSString *snrStr = sim[@"snr"] ? [NSString stringWithFormat:@"%@ dB", sim[@"snr"]] : @"-";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@/%@ · %@ · %@",
                                         sim[@"bars"] ?: @0, sim[@"max_bars"] ?: @4, rsrpStr, snrStr];
            if (sim[@"rsrp"]) {
                NSInteger rsrp = [sim[@"rsrp"] integerValue];
                if (rsrp >= -90) cell.detailTextLabel.textColor = [UIColor systemGreenColor];
                else if (rsrp >= -105) cell.detailTextLabel.textColor = [UIColor systemOrangeColor];
                else cell.detailTextLabel.textColor = [UIColor systemRedColor];
            }
        } else if (indexPath.row == 3) {
            cell.textLabel.text = AGL(@"频段 / 频点 / 带宽", @"Band / EARFCN / BW");
            NSString *band = sc[@"band"] ? [NSString stringWithFormat:@"B%@", sc[@"band"]] : @"-";
            NSString *arfcn = sc[@"earfcn"] ? [NSString stringWithFormat:@"%@", sc[@"earfcn"]] : @"-";
            NSString *bw = sc[@"bandwidth_mhz"] ? [NSString stringWithFormat:@"%.0f MHz", [sc[@"bandwidth_mhz"] doubleValue]] : @"-";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@ · %@", band, arfcn, bw];
        } else if (indexPath.row == 4) {
            cell.textLabel.text = @"PCI / TAC / CellID";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ / %@ / %@",
                                         sc[@"pci"] ?: @"-", sc[@"tac"] ?: @"-", sc[@"cell_id"] ?: @"-"];
        } else {
            NSArray *sims = [_cellRadioInfo[@"sims"] isKindOfClass:[NSArray class]] ? _cellRadioInfo[@"sims"] : @[];
            NSDictionary *sec = nil;
            for (NSDictionary *item in sims) {
                if (item != sim && ![item[@"slot"] isEqual:sim[@"slot"]]) { sec = item; break; }
            }
            cell.textLabel.text = AGL(@"副卡状态", @"Secondary SIM");
            NSString *secCarrier = [sec[@"carrier"] length] ? sec[@"carrier"] : @"-";
            NSString *secRat = [sec[@"rat"] length] ? sec[@"rat"] : (sec[@"indicator"] ?: @"-");
            NSString *secRsrp = sec[@"rsrp"] ? [NSString stringWithFormat:@" · %@ dBm", sec[@"rsrp"]] : @"";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@%@", secCarrier, secRat, secRsrp];
        }
        return cell;
    }

    if (indexPath.section == AGAdapterDetailSectionAddressing) {
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        if (indexPath.row == 0) {
            cell.textLabel.text = @"IPv4";
            cell.detailTextLabel.text = v4Display;
        } else if (indexPath.row == 1) {
            cell.textLabel.text = @"IPv6";
            cell.detailTextLabel.text = v6;
            cell.detailTextLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        } else if (indexPath.row == 2) {
            cell.textLabel.text = @"MAC";
            cell.detailTextLabel.text = mac;
        } else {
            cell.textLabel.text = AGL(@"DHCP / 网关", @"DHCP / Router");
            NSString *m = [_dhcpInfo[@"method"] length] ? [_dhcpInfo[@"method"] uppercaseString] : @"-";
            NSString *gw = [_dhcpInfo[@"router"] length] ? _dhcpInfo[@"router"] : @"-";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", m, gw];
        }
        return cell;
    }

    if (indexPath.section == AGAdapterDetailSectionTraffic) {
        if (indexPath.row == 0) {
            cell.textLabel.text = AGL(@"累计接收 (RX)", @"Received (RX)");
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@ pkts",
                                         AGFormatBytes([_adapter[@"rx_bytes"] unsignedLongLongValue]),
                                         _adapter[@"rx_packets"] ?: @0];
        } else if (indexPath.row == 1) {
            cell.textLabel.text = AGL(@"累计发送 (TX)", @"Transmitted (TX)");
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@ pkts",
                                         AGFormatBytes([_adapter[@"tx_bytes"] unsignedLongLongValue]),
                                         _adapter[@"tx_packets"] ?: @0];
        } else {
            cell.textLabel.text = AGL(@"收发错误", @"I/O Errors");
            uint64_t ierr = [_adapter[@"rx_errors"] unsignedLongLongValue];
            uint64_t oerr = [_adapter[@"tx_errors"] unsignedLongLongValue];
            cell.detailTextLabel.text = [NSString stringWithFormat:@"RX %llu / TX %llu", ierr, oerr];
            if (ierr > 0 || oerr > 0) cell.detailTextLabel.textColor = [UIColor systemOrangeColor];
        }
        return cell;
    }

    if (indexPath.section == AGAdapterDetailSectionBridge) {
        if (indexPath.row == 0) {
            cell.textLabel.text = AGL(@"成员端口", @"Member Ports");
            NSMutableArray *names = [NSMutableArray array];
            for (NSDictionary *m in _bridgeInfo[@"members"]) {
                [names addObject:m[@"name"] ?: @""];
            }
            cell.detailTextLabel.text = names.count ? [names componentsJoinedByString:@", "] : @"-";
            return cell;
        }
        if (indexPath.row == 1) {
            cell.textLabel.text = AGL(@"路由模式 / 缓存上限", @"Router Mode / MaxAddr");
            cell.detailTextLabel.text = [NSString stringWithFormat:@"v4:%@ v6:%@ · %@",
                                         [_bridgeInfo[@"routermode4"] boolValue] ? @"ON" : @"OFF",
                                         [_bridgeInfo[@"routermode6"] boolValue] ? @"ON" : @"OFF",
                                         _bridgeInfo[@"maxaddr"] ?: @0];
            return cell;
        }
        NSArray *macs = _bridgeInfo[@"mac_table"];
        NSDictionary *entry = macs[indexPath.row - 2];
        UITableViewCell *subCell = [tableView dequeueReusableCellWithIdentifier:@"AGBridgeMacCell"];
        if (!subCell) {
            subCell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"AGBridgeMacCell"];
            subCell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        }
        subCell.selectionStyle = UITableViewCellSelectionStyleDefault;
        NSString *label = [entry[@"alias"] length] ? entry[@"alias"]
                        : ([entry[@"ipv4"] length] ? entry[@"ipv4"] : entry[@"mac"]);
        subCell.textLabel.text = [NSString stringWithFormat:@"%@  (%@)", label, entry[@"port"] ?: @""];
        NSString *v6 = [entry[@"ipv6"] length] ? [NSString stringWithFormat:@" · %@", entry[@"ipv6"]] : @"";
        subCell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · age %@s%@",
                                        entry[@"mac"] ?: @"", entry[@"age"] ?: @0, v6];
        return subCell;
    }

    if (indexPath.section == AGAdapterDetailSectionNDP) {
        NSDictionary *n = _ndpNeighbors[indexPath.row];
        UITableViewCell *subCell = [tableView dequeueReusableCellWithIdentifier:@"AGNdpCell"];
        if (!subCell) {
            subCell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"AGNdpCell"];
            subCell.textLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
            subCell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        }
        subCell.selectionStyle = UITableViewCellSelectionStyleDefault;
        subCell.textLabel.text = n[@"ipv6"] ?: @"";
        NSString *m = [n[@"mac"] length] ? n[@"mac"] : @"(incomplete)";
        subCell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@ %@",
                                        m, n[@"expire"] ?: @"", n[@"state"] ?: @""];
        return subCell;
    }

    // Actions
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    NSString *act = [self actionItems][indexPath.row];
    if ([act isEqualToString:@"uplink"]) {
        BOOL isCurrent = [name isEqualToString:_resolvedUplink];
        cell.textLabel.text = isCurrent
            ? AGL(@"当前已是热点出口", @"Currently Active Uplink")
            : AGL(@"设为热点出口（指定此网卡）", @"Set as Hotspot Uplink");
        cell.textLabel.textColor = isCurrent ? [UIColor secondaryLabelColor] : [UIColor systemBlueColor];
    } else if ([act isEqualToString:@"probe"]) {
        cell.textLabel.text = AGL(@"测试此接口连通性 (TCP 延迟)", @"Probe Connectivity (TCP RTT)");
        cell.textLabel.textColor = [UIColor systemBlueColor];
    } else if ([act isEqualToString:@"mtu"]) {
        cell.textLabel.text = AGL(@"调整接口 MTU", @"Set Interface MTU");
        cell.textLabel.textColor = [UIColor systemBlueColor];
    } else if ([act isEqualToString:@"mac"]) {
        cell.textLabel.text = AGL(@"修改接口 MAC 地址", @"Modify MAC Address");
        cell.textLabel.textColor = [UIColor systemBlueColor];
    } else if ([act isEqualToString:@"dhcp"]) {
        cell.textLabel.text = AGL(@"DHCP / 静态 IP 配置", @"DHCP / Static IP Config");
        cell.textLabel.textColor = [UIColor systemBlueColor];
    } else if ([act isEqualToString:@"capture"]) {
        cell.textLabel.text = [NSString stringWithFormat:AGL(@"在此接口抓包 (%@ / 60s)", @"Capture on %@ (60s)"), name];
        cell.textLabel.textColor = [UIColor systemBlueColor];
    } else if ([act isEqualToString:@"link"]) {
        cell.textLabel.text = up ? AGL(@"停用此网卡 (link down)", @"Disable Interface (link down)") : AGL(@"启用此网卡 (link up)", @"Enable Interface (link up)");
        cell.textLabel.textColor = up ? [UIColor systemRedColor] : [UIColor systemGreenColor];
    } else if ([act isEqualToString:@"usb_bridge"]) {
        cell.textLabel.text = _isBridgeMember
            ? AGL(@"移出 bridge100 网桥 (停止 L2 透传)", @"Detach from bridge100 (Stop L2 Bridge)")
            : AGL(@"加入 bridge100 网桥 (L2 透传)", @"Attach to bridge100 (L2 Bridge)");
        cell.textLabel.textColor = _isBridgeMember ? [UIColor systemOrangeColor] : [UIColor systemBlueColor];
    } else {
        cell.textLabel.text = AGL(@"复制完整诊断信息", @"Copy Diagnostics");
        cell.textLabel.textColor = [UIColor systemBlueColor];
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSString *name = _adapter[@"name"] ?: @"";

    if (indexPath.section == AGAdapterDetailSectionWiFiRF) {
        if (indexPath.row == 6) {
            AGWiFiScanController *vc = [[AGWiFiScanController alloc] init];
            [self.navigationController pushViewController:vc animated:YES];
        }
        return;
    }

    if (indexPath.section == AGAdapterDetailSectionAddressing) {
        NSString *val = nil;
        if (indexPath.row == 0) val = _adapter[@"ipv4"];
        else if (indexPath.row == 1) val = _adapter[@"ipv6"];
        else if (indexPath.row == 2) val = _adapter[@"mac"];
        else val = _dhcpInfo[@"router"];
        if (val.length > 0) {
            [UIPasteboard generalPasteboard].string = val;
        }
        return;
    }

    if (indexPath.section == AGAdapterDetailSectionBridge && indexPath.row >= 2) {
        NSArray *macs = _bridgeInfo[@"mac_table"];
        NSDictionary *entry = macs[indexPath.row - 2];
        if ([entry[@"mac"] length]) [UIPasteboard generalPasteboard].string = entry[@"mac"];
        return;
    }

    if (indexPath.section == AGAdapterDetailSectionNDP) {
        NSDictionary *n = _ndpNeighbors[indexPath.row];
        if ([n[@"ipv6"] length]) [UIPasteboard generalPasteboard].string = n[@"ipv6"];
        return;
    }

    if (indexPath.section != AGAdapterDetailSectionActions) return;

    NSString *act = [self actionItems][indexPath.row];
    if ([act isEqualToString:@"uplink"]) {
        if ([name isEqualToString:_resolvedUplink]) return;
        NSDictionary *patch = [name isEqualToString:@"pdp_ip0"]
            ? @{ @"uplink": @{ @"mode": @"native", @"interface": @"" } }
            : @{ @"uplink": @{ @"mode": @"interface", @"interface": name } };
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *err = nil;
            NSDictionary *resp = AGRpcCall(@"config.set", patch, &err);
            NSString *errMsg = AGExtractRpcError(resp, err);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (errMsg) {
                    AGPresentErrorAlert(self, AGL(@"指定出口失败", @"Set Uplink Failed"), errMsg);
                } else {
                    if (self->_onModified) self->_onModified();
                    [self.navigationController popViewControllerAnimated:YES];
                }
            });
        });
        return;
    }

    if ([act isEqualToString:@"probe"]) {
        [self runInterfaceProbe:name];
    } else if ([act isEqualToString:@"mtu"]) {
        [self presentMtuPicker:name];
    } else if ([act isEqualToString:@"mac"]) {
        [self presentMacEditor:name];
    } else if ([act isEqualToString:@"dhcp"]) {
        [self presentDhcpControl:name];
    } else if ([act isEqualToString:@"capture"]) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *err = nil;
            NSDictionary *resp = AGRpcCall(@"capture.start", @{ @"interface": name, @"timeout_sec": @60 }, &err);
            NSString *errMsg = AGExtractRpcError(resp, err);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (errMsg) {
                    AGPresentErrorAlert(self, AGL(@"抓包启动失败", @"Capture Failed"), errMsg);
                } else {
                    if (self->_onModified) self->_onModified();
                    [self.navigationController popViewControllerAnimated:YES];
                }
            });
        });
    } else if ([act isEqualToString:@"link"]) {
        BOOL currentlyUp = [_adapter[@"up"] boolValue] && [_adapter[@"running"] boolValue];
        BOOL targetUp = !currentlyUp;
        NSString *msg = targetUp
            ? [NSString stringWithFormat:AGL(@"确认启用网卡 %@？", @"Enable interface %@?"), name]
            : [NSString stringWithFormat:AGL(@"确认停用网卡 %@？若停用 en0 可能断开当前 Wi-Fi 连接。", @"Disable interface %@? Disabling en0 may drop Wi-Fi."), name];
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"网卡状态切换", @"Toggle Interface")
                                                                    message:msg
                                                             preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:(targetUp ? AGL(@"启用", @"Enable") : AGL(@"停用", @"Disable"))
                                               style:(targetUp ? UIAlertActionStyleDefault : UIAlertActionStyleDestructive)
                                             handler:^(UIAlertAction *action) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSError *err = nil;
                NSDictionary *resp = AGRpcCall(@"network.link_set", @{ @"interface": name, @"up": @(targetUp) }, &err);
                NSString *errMsg = AGExtractRpcError(resp, err);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (errMsg) {
                        AGPresentErrorAlert(self, AGL(@"网卡切换失败", @"Interface Toggle Failed"), errMsg);
                    } else {
                        if (self->_onModified) self->_onModified();
                        [self.navigationController popViewControllerAnimated:YES];
                    }
                });
            });
        }]];
        [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:ac animated:YES completion:nil];
    } else if ([act isEqualToString:@"usb_bridge"]) {
        BOOL targetAttach = !_isBridgeMember;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSDictionary *resp = AGRpcCall(@"bridge.attach_usb", @{ @"interface": name, @"attached": @(targetAttach) }, nil);
            NSString *errMsg = resp[@"error"][@"message"];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (errMsg.length > 0) {
                    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"网桥操作失败", @"Bridge Action Failed")
                                                                                message:errMsg
                                                                         preferredStyle:UIAlertControllerStyleAlert];
                    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"确定", @"OK") style:UIAlertActionStyleDefault handler:nil]];
                    [self presentViewController:ac animated:YES completion:nil];
                } else {
                    if (self->_onModified) self->_onModified();
                    [self loadExtraInfo];
                }
            });
        });
    } else {
        NSString *summary = [NSString stringWithFormat:@"%@ (%@) %@ MTU=%@ IPv4=%@/%@ IPv6=%@ MAC=%@ RX=%@ TX=%@",
                             AGAdapterDisplayName(_adapter), name, AGAdapterPurpose(_adapter),
                             _adapter[@"mtu"] ?: @0,
                             _adapter[@"ipv4"] ?: @"-", _adapter[@"ipv4_prefix"] ?: @0,
                             _adapter[@"ipv6"] ?: @"-", _adapter[@"mac"] ?: @"-",
                             AGFormatBytes([_adapter[@"rx_bytes"] unsignedLongLongValue]),
                             AGFormatBytes([_adapter[@"tx_bytes"] unsignedLongLongValue])];
        [UIPasteboard generalPasteboard].string = summary;
    }
}

- (void)runInterfaceProbe:(NSString *)ifname {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *res = AGRpcCall(@"network.probe", @{ @"interface": ifname, @"host": @"223.5.5.5", @"port": @443 }, nil)[@"result"];
        BOOL ok = [res[@"ok"] boolValue];
        NSString *msg = ok
            ? [NSString stringWithFormat:AGL(@"经 %@ 直连 223.5.5.5:443 成功\nTCP 握手延迟: %@ ms",
                                             @"Direct probe via %@ to 223.5.5.5:443 succeeded\nTCP RTT: %@ ms"), ifname, res[@"rtt_ms"]]
            : [NSString stringWithFormat:AGL(@"经 %@ 直连 223.5.5.5:443 失败\n原因: %@",
                                             @"Direct probe via %@ failed\nReason: %@"), ifname, res[@"error"] ?: @"unknown"];
        dispatch_async(dispatch_get_main_queue(), ^{
            UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"接口连通性测试", @"Connectivity Probe")
                                                                        message:msg
                                                                 preferredStyle:UIAlertControllerStyleAlert];
            [ac addAction:[UIAlertAction actionWithTitle:AGL(@"确定", @"OK") style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:ac animated:YES completion:nil];
        });
    });
}

- (void)presentMtuPicker:(NSString *)ifname {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"%@ (%@)", AGL(@"调整 MTU", @"Set MTU"), ifname]
                                                                message:AGL(@"共享 VPN 或跨网中继遇部分网页加载卡顿时，可尝试将 MTU 调低至 1420 或 1280。",
                                                                            @"Lower MTU to 1420 or 1280 if tunneled hotspot traffic stalls on some sites.")
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSNumber *mtu in @[@1500, @1450, @1420, @1400, @1280]) {
        [ac addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"%@ bytes", mtu]
                                               style:UIAlertActionStyleDefault
                                             handler:^(UIAlertAction *action) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSError *err = nil;
                NSDictionary *resp = AGRpcCall(@"network.set_mtu", @{ @"interface": ifname, @"mtu": mtu }, &err);
                NSString *errMsg = AGExtractRpcError(resp, err);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (errMsg) {
                        AGPresentErrorAlert(self, AGL(@"MTU 修改失败", @"MTU Update Failed"), errMsg);
                    } else {
                        if (self->_onModified) self->_onModified();
                        [self.navigationController popViewControllerAnimated:YES];
                    }
                });
            });
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentMacEditor:(NSString *)ifname {
    NSString *curMac = _adapter[@"mac"] ?: @"";
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"%@ (%@)", AGL(@"修改 MAC 地址", @"Modify MAC"), ifname]
                                                                message:[NSString stringWithFormat:@"%@: %@", AGL(@"当前 MAC", @"Current MAC"), curMac]
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"随机生成本地 MAC", @"Random Local MAC")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        [self applyMac:@"random" onInterface:ifname persist:NO];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"手动输入 MAC 地址", @"Custom MAC Address")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        UIAlertController *inAc = [UIAlertController alertControllerWithTitle:AGL(@"自定义 MAC 地址", @"Custom MAC")
                                                                      message:AGL(@"格式如 02:aa:bb:cc:dd:ee（首字节须为偶数）", @"Format: 02:aa:bb:cc:dd:ee (unicast)")
                                                               preferredStyle:UIAlertControllerStyleAlert];
        [inAc addTextFieldWithConfigurationHandler:^(UITextField *tf) {
            tf.text = curMac;
            tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
            tf.autocorrectionType = UITextAutocorrectionTypeNo;
        }];
        [inAc addAction:[UIAlertAction actionWithTitle:AGL(@"应用", @"Apply") style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
            NSString *val = inAc.textFields.firstObject.text ?: @"";
            [self applyMac:val onInterface:ifname persist:NO];
        }]];
        [inAc addAction:[UIAlertAction actionWithTitle:AGL(@"应用并持久化", @"Apply & Persist") style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
            NSString *val = inAc.textFields.firstObject.text ?: @"";
            [self applyMac:val onInterface:ifname persist:YES];
        }]];
        [inAc addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:inAc animated:YES completion:nil];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"恢复原始 MAC", @"Restore Original MAC")
                                           style:UIAlertActionStyleDestructive
                                         handler:^(UIAlertAction *a) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *err = nil;
            NSDictionary *resp = AGRpcCall(@"interface.restore_mac", @{ @"interface": ifname }, &err);
            NSString *errMsg = AGExtractRpcError(resp, err);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (errMsg) {
                    AGPresentErrorAlert(self, AGL(@"恢复 MAC 失败", @"Restore MAC Failed"), errMsg);
                } else {
                    if (self->_onModified) self->_onModified();
                    [self.navigationController popViewControllerAnimated:YES];
                }
            });
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)applyMac:(NSString *)mac onInterface:(NSString *)ifname persist:(BOOL)persist {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *err = nil;
        NSDictionary *resp = AGRpcCall(@"interface.set_mac", @{
            @"interface": ifname,
            @"mac": mac,
            @"persist": @(persist)
        }, &err);
        NSString *errMsg = AGExtractRpcError(resp, err);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (errMsg) {
                AGPresentErrorAlert(self, AGL(@"MAC 修改失败", @"MAC Update Failed"), errMsg);
            } else {
                if (self->_onModified) self->_onModified();
                [self.navigationController popViewControllerAnimated:YES];
            }
        });
    });
}

- (void)presentDhcpControl:(NSString *)ifname {
    NSString *method = [_dhcpInfo[@"method"] length] ? _dhcpInfo[@"method"] : @"unknown";
    NSString *srv = [_dhcpInfo[@"dhcp_server"] length] ? _dhcpInfo[@"dhcp_server"] : @"-";
    NSString *msg = [NSString stringWithFormat:@"%@: %@  |  DHCP: %@", AGL(@"当前模式", @"Mode"), method, srv];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"DHCP / IPv4 (%@)", ifname]
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"续租 DHCP (Renew)", @"Renew DHCP Lease")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *err = nil;
            NSDictionary *resp = AGRpcCall(@"dhcp.client.renew", @{ @"interface": ifname }, &err);
            NSString *errMsg = AGExtractRpcError(resp, err);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (errMsg) AGPresentErrorAlert(self, AGL(@"DHCP 续租失败", @"Renew Failed"), errMsg);
                else [self loadExtraInfo];
            });
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"配置静态 IPv4", @"Set Static IPv4")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        UIAlertController *st = [UIAlertController alertControllerWithTitle:AGL(@"静态 IPv4 配置", @"Static IPv4")
                                                                    message:ifname
                                                             preferredStyle:UIAlertControllerStyleAlert];
        [st addTextFieldWithConfigurationHandler:^(UITextField *tf) {
            tf.placeholder = @"IP (e.g. 192.168.2.50)";
            tf.text = self->_adapter[@"ipv4"] ?: @"";
            tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
        }];
        [st addTextFieldWithConfigurationHandler:^(UITextField *tf) {
            tf.placeholder = @"Netmask (e.g. 255.255.255.0)";
            tf.text = [self->_dhcpInfo[@"netmask"] length] ? self->_dhcpInfo[@"netmask"] : @"255.255.255.0";
            tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
        }];
        [st addTextFieldWithConfigurationHandler:^(UITextField *tf) {
            tf.placeholder = @"Router (optional)";
            tf.text = self->_dhcpInfo[@"router"] ?: @"";
            tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
        }];
        [st addAction:[UIAlertAction actionWithTitle:AGL(@"应用", @"Apply") style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
            NSString *ip = st.textFields[0].text ?: @"";
            NSString *mask = st.textFields[1].text ?: @"255.255.255.0";
            NSString *gw = st.textFields[2].text ?: @"";
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSError *err = nil;
                NSDictionary *resp = AGRpcCall(@"dhcp.client.set_static", @{
                    @"interface": ifname, @"ip": ip, @"netmask": mask, @"router": gw
                }, &err);
                NSString *errMsg = AGExtractRpcError(resp, err);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (errMsg) AGPresentErrorAlert(self, AGL(@"静态 IP 设置失败", @"Static IP Failed"), errMsg);
                    else {
                        if (self->_onModified) self->_onModified();
                        [self loadExtraInfo];
                    }
                });
            });
        }]];
        [st addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:st animated:YES completion:nil];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"恢复自动 DHCP", @"Switch to Auto DHCP")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *err = nil;
            NSDictionary *resp = AGRpcCall(@"dhcp.client.set_auto", @{ @"interface": ifname }, &err);
            NSString *errMsg = AGExtractRpcError(resp, err);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (errMsg) AGPresentErrorAlert(self, AGL(@"切换自动 DHCP 失败", @"Auto DHCP Failed"), errMsg);
                else {
                    if (self->_onModified) self->_onModified();
                    [self loadExtraInfo];
                }
            });
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end

#pragma mark - AGAllAdaptersController

@implementation AGAllAdaptersController {
    NSArray<NSDictionary *> *_activeIfaces;
    NSArray<NSDictionary *> *_systemIfaces;
    NSArray<NSDictionary *> *_idleIfaces;
    BOOL _showIdle;
    NSString *_resolvedUplink;
    BOOL _hotspotActive;
    void (^_onModified)(void);
}

- (instancetype)initWithInterfaces:(NSArray<NSDictionary *> *)interfaces
                    resolvedUplink:(NSString *)resolvedUplink
                     hotspotActive:(BOOL)hotspotActive
                        onModified:(void (^)(void))onModified {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _resolvedUplink = resolvedUplink ?: @"";
        _hotspotActive = hotspotActive;
        _onModified = [onModified copy];
        _showIdle = NO;

        NSMutableArray *active = [NSMutableArray array];
        NSMutableArray *system = [NSMutableArray array];
        NSMutableArray *idle = [NSMutableArray array];
        for (NSDictionary *iface in interfaces ?: @[]) {
            NSInteger bucket = AGAdapterGroupBucket(iface, _resolvedUplink);
            if (bucket == 0) [active addObject:iface];
            else if (bucket == 1) [system addObject:iface];
            else [idle addObject:iface];
        }
        _activeIfaces = active;
        _systemIfaces = system;
        _idleIfaces = idle;
        self.title = AGL(@"全部系统网络接口", @"All System Interfaces");
    }
    return self;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 3;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return [NSString stringWithFormat:@"%@ (%lu)", AGL(@"活跃接口", @"Active"), (unsigned long)_activeIfaces.count];
    if (section == 1) return [NSString stringWithFormat:@"%@ (%lu)", AGL(@"系统与后台通道", @"System & Background"), (unsigned long)_systemIfaces.count];
    return [NSString stringWithFormat:@"%@ (%lu)", AGL(@"空闲 / 未配置接口", @"Idle / Unconfigured"), (unsigned long)_idleIfaces.count];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return _activeIfaces.count;
    if (section == 1) return _systemIfaces.count;
    if (_idleIfaces.count == 0) return 0;
    return _showIdle ? (_idleIfaces.count + 1) : 1;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 2 && indexPath.row == 0) {
        UITableViewCell *toggleCell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        toggleCell.textLabel.text = _showIdle
            ? AGL(@"收起空闲接口", @"Hide Idle Interfaces")
            : [NSString stringWithFormat:AGL(@"展开 %lu 个空闲 / 未配置接口", @"Show %lu Idle Interfaces"), (unsigned long)_idleIfaces.count];
        toggleCell.textLabel.textColor = [UIColor systemBlueColor];
        return toggleCell;
    }

    NSDictionary *iface = nil;
    if (indexPath.section == 0) iface = _activeIfaces[indexPath.row];
    else if (indexPath.section == 1) iface = _systemIfaces[indexPath.row];
    else iface = _idleIfaces[indexPath.row - 1];

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"AGAllAdapterCell"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"AGAllAdapterCell"];
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    cell.textLabel.text = [NSString stringWithFormat:@"%@ (%@)", AGAdapterDisplayName(iface), iface[@"name"] ?: @""];
    cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", AGAdapterPurpose(iface), AGAdapterSubtitle(iface, _resolvedUplink, _hotspotActive)];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 2 && indexPath.row == 0) {
        _showIdle = !_showIdle;
        [tableView reloadSections:[NSIndexSet indexSetWithIndex:2] withRowAnimation:UITableViewRowAnimationAutomatic];
        return;
    }

    NSDictionary *iface = nil;
    if (indexPath.section == 0) iface = _activeIfaces[indexPath.row];
    else if (indexPath.section == 1) iface = _systemIfaces[indexPath.row];
    else iface = _idleIfaces[indexPath.row - 1];

    AGAdapterDetailController *vc = [[AGAdapterDetailController alloc] initWithAdapter:iface
                                                                        resolvedUplink:_resolvedUplink
                                                                         hotspotActive:_hotspotActive
                                                                            onModified:_onModified];
    [self.navigationController pushViewController:vc animated:YES];
}

@end
