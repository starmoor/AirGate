#import "AGAdapterDetailController.h"
#import "AGAdapterHelper.h"
#import "AGRpcClient.h"

typedef NS_ENUM(NSInteger, AGAdapterDetailSection) {
    AGAdapterDetailSectionInfo = 0,
    AGAdapterDetailSectionAddressing,
    AGAdapterDetailSectionTraffic,
    AGAdapterDetailSectionActions,
    AGAdapterDetailSectionCount
};

@implementation AGAdapterDetailController {
    NSDictionary *_adapter;
    NSString *_resolvedUplink;
    BOOL _hotspotActive;
    void (^_onModified)(void);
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

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return AGAdapterDetailSectionCount;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case AGAdapterDetailSectionInfo:       return AGL(@"适配器状态", @"Adapter Status");
        case AGAdapterDetailSectionAddressing: return AGL(@"网络地址", @"Addressing");
        case AGAdapterDetailSectionTraffic:    return AGL(@"累计流量", @"Interface Counters");
        case AGAdapterDetailSectionActions:    return AGL(@"操作", @"Actions");
        default: return nil;
    }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case AGAdapterDetailSectionInfo:       return 4;
        case AGAdapterDetailSectionAddressing: return 3;
        case AGAdapterDetailSectionTraffic:    return 2;
        case AGAdapterDetailSectionActions:    return AGCanBeUplinkAdapter(_adapter) ? 3 : 2;
        default: return 0;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;

    NSString *name = _adapter[@"name"] ?: @"";
    NSString *v4 = [_adapter[@"ipv4"] length] ? _adapter[@"ipv4"] : @"-";
    NSString *v6 = [_adapter[@"ipv6"] length] ? _adapter[@"ipv6"] : @"-";
    NSString *mac = [_adapter[@"mac"] length] ? _adapter[@"mac"] : @"-";
    BOOL up = [_adapter[@"up"] boolValue] && [_adapter[@"running"] boolValue];

    if (indexPath.section == AGAdapterDetailSectionInfo) {
        if (indexPath.row == 0) {
            cell.textLabel.text = AGL(@"适配器名称", @"Name");
            cell.detailTextLabel.text = AGAdapterDisplayName(_adapter);
        } else if (indexPath.row == 1) {
            cell.textLabel.text = AGL(@"内核接口", @"Kernel Interface");
            cell.detailTextLabel.text = name;
        } else if (indexPath.row == 2) {
            cell.textLabel.text = AGL(@"链路状态", @"Link State");
            cell.detailTextLabel.text = up ? AGL(@"已连接 (UP)", @"Connected (UP)") : AGL(@"未连接 (DOWN)", @"Disconnected (DOWN)");
            cell.detailTextLabel.textColor = up ? [UIColor systemGreenColor] : [UIColor secondaryLabelColor];
        } else {
            cell.textLabel.text = AGL(@"当前角色", @"Role");
            cell.detailTextLabel.text = AGAdapterRoleBadge(_adapter, _resolvedUplink, _hotspotActive);
        }
        return cell;
    }

    if (indexPath.section == AGAdapterDetailSectionAddressing) {
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        if (indexPath.row == 0) {
            cell.textLabel.text = @"IPv4";
            cell.detailTextLabel.text = v4;
        } else if (indexPath.row == 1) {
            cell.textLabel.text = @"IPv6";
            cell.detailTextLabel.text = v6;
            cell.detailTextLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        } else {
            cell.textLabel.text = @"MAC";
            cell.detailTextLabel.text = mac;
        }
        return cell;
    }

    if (indexPath.section == AGAdapterDetailSectionTraffic) {
        if (indexPath.row == 0) {
            cell.textLabel.text = AGL(@"累计接收 (RX)", @"Received (RX)");
            cell.detailTextLabel.text = AGFormatBytes([_adapter[@"rx_bytes"] unsignedLongLongValue]);
        } else {
            cell.textLabel.text = AGL(@"累计发送 (TX)", @"Transmitted (TX)");
            cell.detailTextLabel.text = AGFormatBytes([_adapter[@"tx_bytes"] unsignedLongLongValue]);
        }
        return cell;
    }

    // Actions
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    BOOL canUplink = AGCanBeUplinkAdapter(_adapter);
    NSInteger row = indexPath.row;
    if (canUplink && row == 0) {
        BOOL isCurrent = [name isEqualToString:_resolvedUplink];
        cell.textLabel.text = isCurrent
            ? AGL(@"当前已是热点出口", @"Currently Active Uplink")
            : AGL(@"设为热点出口（指定此网卡）", @"Set as Hotspot Uplink");
        cell.textLabel.textColor = isCurrent ? [UIColor secondaryLabelColor] : [UIColor systemBlueColor];
        return cell;
    }

    NSInteger actionIdx = canUplink ? (row - 1) : row;
    if (actionIdx == 0) {
        cell.textLabel.text = [NSString stringWithFormat:AGL(@"在此接口抓包 (%@ / 60s)", @"Capture on %@ (60s)"), name];
        cell.textLabel.textColor = [UIColor systemBlueColor];
    } else {
        cell.textLabel.text = AGL(@"复制接口信息", @"Copy Adapter Summary");
        cell.textLabel.textColor = [UIColor systemBlueColor];
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSString *name = _adapter[@"name"] ?: @"";

    if (indexPath.section == AGAdapterDetailSectionAddressing) {
        NSString *val = nil;
        if (indexPath.row == 0) val = _adapter[@"ipv4"];
        else if (indexPath.row == 1) val = _adapter[@"ipv6"];
        else val = _adapter[@"mac"];
        if (val.length > 0) {
            [UIPasteboard generalPasteboard].string = val;
        }
        return;
    }

    if (indexPath.section != AGAdapterDetailSectionActions) return;

    BOOL canUplink = AGCanBeUplinkAdapter(_adapter);
    if (canUplink && indexPath.row == 0) {
        if ([name isEqualToString:_resolvedUplink]) return;
        NSDictionary *patch = [name isEqualToString:@"pdp_ip0"]
            ? @{ @"uplink": @{ @"mode": @"native", @"interface": @"" } }
            : @{ @"uplink": @{ @"mode": @"interface", @"interface": name } };
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            AGRpcCall(@"config.set", patch, nil);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self->_onModified) self->_onModified();
                [self.navigationController popViewControllerAnimated:YES];
            });
        });
        return;
    }

    NSInteger actionIdx = canUplink ? (indexPath.row - 1) : indexPath.row;
    if (actionIdx == 0) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            AGRpcCall(@"capture.start", @{ @"interface": name, @"timeout_sec": @60 }, nil);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self->_onModified) self->_onModified();
                [self.navigationController popViewControllerAnimated:YES];
            });
        });
    } else {
        NSString *summary = [NSString stringWithFormat:@"%@ (%@) IPv4=%@ IPv6=%@ MAC=%@",
                             AGAdapterDisplayName(_adapter), name,
                             _adapter[@"ipv4"] ?: @"-",
                             _adapter[@"ipv6"] ?: @"-",
                             _adapter[@"mac"] ?: @"-"];
        [UIPasteboard generalPasteboard].string = summary;
    }
}

@end

#pragma mark - AGAllAdaptersController

@implementation AGAllAdaptersController {
    NSArray<NSDictionary *> *_interfaces;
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
        _interfaces = interfaces ?: @[];
        _resolvedUplink = resolvedUplink ?: @"";
        _hotspotActive = hotspotActive;
        _onModified = [onModified copy];
        self.title = AGL(@"全部系统网络接口", @"All System Interfaces");
    }
    return self;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return _interfaces.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    NSDictionary *iface = _interfaces[indexPath.row];
    cell.textLabel.text = AGAdapterDisplayName(iface);
    cell.detailTextLabel.text = AGAdapterSubtitle(iface, _resolvedUplink, _hotspotActive);
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    AGAdapterDetailController *vc = [[AGAdapterDetailController alloc] initWithAdapter:_interfaces[indexPath.row]
                                                                        resolvedUplink:_resolvedUplink
                                                                         hotspotActive:_hotspotActive
                                                                            onModified:_onModified];
    [self.navigationController pushViewController:vc animated:YES];
}

@end
