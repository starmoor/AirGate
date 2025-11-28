#import "AGHotspotSettingsController.h"
#import "AGAdapterHelper.h"
#import "AGAppDataStore.h"
#import "AGAppTheme.h"
#import "AGRpcClient.h"

@interface AGHotspotSettingsController ()
@property (nonatomic, strong) NSDictionary *wireless;
@property (nonatomic, strong) NSDictionary *mdns;
@property (nonatomic, strong) NSDictionary *power;
@property (nonatomic, strong) NSDictionary *cfg;
@end

@implementation AGHotspotSettingsController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = AGL(@"热点与无线", @"Hotspot & Radio");
    self.view.backgroundColor = [AGTheme canvasColor];
    self.tableView.backgroundColor = [AGTheme canvasColor];
    self.wireless = @{};
    self.mdns = @{};
    self.power = @{};
    self.cfg = @{};

    UIRefreshControl *rc = [[UIRefreshControl alloc] init];
    [rc addTarget:self action:@selector(reloadData) forControlEvents:UIControlEventValueChanged];
    self.refreshControl = rc;
    [self reloadData];
}

- (void)reloadData {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *w = AGRpcCall(@"hotspot.wireless", @{}, nil)[@"result"];
        NSDictionary *m = AGRpcCall(@"mdns.status", @{}, nil)[@"result"];
        NSDictionary *p = AGRpcCall(@"power.status", @{}, nil)[@"result"];
        NSDictionary *c = AGRpcCall(@"config.get", @{}, nil)[@"result"];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.wireless = [w isKindOfClass:[NSDictionary class]] ? w : @{};
            self.mdns = [m isKindOfClass:[NSDictionary class]] ? m : @{};
            self.power = [p isKindOfClass:[NSDictionary class]] ? p : @{};
            self.cfg = [c isKindOfClass:[NSDictionary class]] ? c : @{};
            [self.refreshControl endRefreshing];
            [self.tableView reloadData];
        });
    });
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 3;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return AGL(@"热点无线参数", @"HOTSPOT RADIO & SECURITY");
    if (section == 1) return AGL(@"并发与容错策略", @"CONCURRENCY & FAILOVER");
    return AGL(@"广播反射与省电守卫", @"MDNS & POWER GUARD");
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 4;
    if (section == 1) return 4;
    return 2;
}

- (UISwitch *)makeSwitchWithTag:(NSInteger)tag on:(BOOL)on {
    UISwitch *sw = [[UISwitch alloc] init];
    sw.tag = tag;
    sw.on = on;
    sw.onTintColor = [AGTheme accentEmerald];
    [sw addTarget:self action:@selector(switchToggled:) forControlEvents:UIControlEventValueChanged];
    return sw;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.backgroundColor = [AGTheme cardColor];
    cell.textLabel.font = [AGTheme fontBody:15.0 weight:UIFontWeightMedium];
    cell.detailTextLabel.font = [AGTheme fontMono:12.5 weight:UIFontWeightRegular];
    cell.detailTextLabel.textColor = [AGTheme textSecondary];

    if (indexPath.section == 0) {
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        if (indexPath.row == 0) {
            cell.textLabel.text = AGL(@"热点密码", @"Hotspot Password");
            cell.detailTextLabel.text = [self.wireless[@"password"] length] ? self.wireless[@"password"] : @"••••••••";
        } else if (indexPath.row == 1) {
            cell.textLabel.text = AGL(@"热点频段", @"SoftAP Band");
            NSString *band = self.wireless[@"band"] ?: @"5ghz";
            cell.detailTextLabel.text = [band isEqualToString:@"2.4ghz"] ? @"2.4 GHz" : @"5 GHz";
        } else if (indexPath.row == 2) {
            cell.textLabel.text = AGL(@"最大接入设备数", @"Max Clients");
            NSInteger mh = [self.wireless[@"max_hosts"] integerValue];
            cell.detailTextLabel.text = mh > 0 ? [NSString stringWithFormat:@"%ld", (long)mh] : AGL(@"不限制", @"System Default");
        } else {
            cell.textLabel.text = AGL(@"无设备自动关闭热点", @"Auto-Off When Idle");
            NSInteger sec = [self.wireless[@"auto_off_idle_sec"] integerValue];
            cell.detailTextLabel.text = sec > 0 ? [NSString stringWithFormat:@"%ld min", (long)(sec / 60)] : AGL(@"关闭", @"Off");
        }
        return cell;
    }

    if (indexPath.section == 1) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        if (indexPath.row == 0) {
            cell.textLabel.text = AGL(@"开热点时保持 Wi-Fi 不断开", @"Keep Wi-Fi Connected");
            cell.accessoryView = [self makeSwitchWithTag:101 on:[self.wireless[@"keep_wifi_connected"] boolValue]];
        } else if (indexPath.row == 1) {
            cell.textLabel.text = AGL(@"无蜂窝/飞行模式下允许开热点", @"Offline Cellular / Airplane Bypass");
            cell.accessoryView = [self makeSwitchWithTag:102 on:[self.cfg[@"uplink"][@"allow_offline_cellular"] boolValue]];
        } else if (indexPath.row == 2) {
            cell.textLabel.text = AGL(@"CarPlay 连接时自动礼让", @"Yield to CarPlay");
            cell.accessoryView = [self makeSwitchWithTag:103 on:[self.wireless[@"carplay_yield"] boolValue]];
        } else {
            cell.textLabel.text = AGL(@"出口断网自动回落 (Failover)", @"Uplink Auto-Failover");
            cell.accessoryView = [self makeSwitchWithTag:104 on:[self.cfg[@"uplink"][@"failover_enabled"] boolValue]];
        }
        return cell;
    }

    // Section 2
    if (indexPath.row == 0) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = AGL(@"mDNS / Bonjour 跨网段反射", @"mDNS / Bonjour Reflector");
        cell.accessoryView = [self makeSwitchWithTag:201 on:[self.mdns[@"enabled"] boolValue]];
    } else {
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.textLabel.text = AGL(@"低电量守卫 (PowerGuard)", @"PowerGuard Mode");
        NSString *pm = self.power[@"mode"] ?: @"system";
        cell.detailTextLabel.text = [pm isEqualToString:@"custom"]
            ? [NSString stringWithFormat:@"Custom (%@%%)", self.power[@"low_battery_threshold"] ?: @20]
            : AGL(@"跟随系统", @"Follow System");
    }
    return cell;
}

- (void)switchToggled:(UISwitch *)sw {
    [AGTheme hapticLight];
    if (sw.tag == 201) {
        AGRpcAsync(@"mdns.set", @{ @"enabled": @(sw.on) }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            if (err) { sw.on = !sw.on; [AGTheme showToast:err inView:self.view isError:YES]; }
        });
        return;
    }
    NSDictionary *patch = nil;
    if (sw.tag == 101) patch = @{ @"hotspot": @{ @"keep_wifi_connected": @(sw.on) } };
    else if (sw.tag == 102) patch = @{ @"uplink": @{ @"allow_offline_cellular": @(sw.on) } };
    else if (sw.tag == 103) patch = @{ @"hotspot": @{ @"carplay_yield": @(sw.on) } };
    else if (sw.tag == 104) patch = @{ @"uplink": @{ @"failover_enabled": @(sw.on) } };
    if (!patch) return;
    AGRpcAsync(@"config.set", patch, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        if (err) { sw.on = !sw.on; [AGTheme showToast:err inView:self.view isError:YES]; }
        else [[AGAppDataStore shared] refreshAllWithCompletion:nil];
    });
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        if (indexPath.row == 0) [self promptPassword];
        else if (indexPath.row == 1) [self promptBand];
        else if (indexPath.row == 2) [self promptMaxHosts];
        else if (indexPath.row == 3) [self promptAutoOff];
    } else if (indexPath.section == 2 && indexPath.row == 1) {
        [self promptPowerGuard];
    }
}

- (void)promptPassword {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"修改热点密码", @"Hotspot Password") message:AGL(@"长度 8–63 位", @"8–63 characters") preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.text = self.wireless[@"password"] ?: @""; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"保存", @"Save") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *pw = ac.textFields.firstObject.text ?: @"";
        if (pw.length < 8) return;
        AGRpcAsync(@"hotspot.set_password", @{ @"password": pw }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            [AGTheme showToast:(err ?: AGL(@"密码已更新", @"Password updated")) inView:self.view isError:(err != nil)];
            [self reloadData];
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptBand {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"热点频段", @"SoftAP Band") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:@"5 GHz (High Speed)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        AGRpcAsync(@"hotspot.set_band", @{ @"band": @"5ghz" }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadData]; });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"2.4 GHz (Max Compatibility)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        AGRpcAsync(@"hotspot.set_band", @{ @"band": @"2.4ghz" }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadData]; });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptMaxHosts {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"最大连接数", @"Max Clients") message:AGL(@"0 表示跟随系统默认", @"0 = System Default") preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.keyboardType = UIKeyboardTypeNumberPad; tf.text = [NSString stringWithFormat:@"%@", self.wireless[@"max_hosts"] ?: @0]; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"保存", @"Save") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSInteger n = [ac.textFields.firstObject.text integerValue];
        AGRpcAsync(@"config.set", @{ @"hotspot": @{ @"max_hosts": @(MAX(0, n)) } }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadData]; });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptAutoOff {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"空闲自动关闭热点", @"Idle Auto-Off") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray<NSNumber *> *mins = @[@0, @5, @10, @30];
    for (NSNumber *m in mins) {
        NSString *t = m.integerValue == 0 ? AGL(@"关闭", @"Off") : [NSString stringWithFormat:AGL(@"%ld 分钟", @"%ld min"), (long)m.integerValue];
        [ac addAction:[UIAlertAction actionWithTitle:t style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            AGRpcAsync(@"config.set", @{ @"hotspot": @{ @"auto_off_idle_sec": @(m.integerValue * 60) } }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadData]; });
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptPowerGuard {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"PowerGuard" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"跟随系统 (默认)", @"Follow System (Default)") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        AGRpcAsync(@"power.set", @{ @"mode": @"system" }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadData]; });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"自定义 (低电量 20% 暂停重模块)", @"Custom (Pause heavy modules < 20%)") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        AGRpcAsync(@"power.set", @{ @"mode": @"custom", @"low_battery_threshold": @20, @"pause_heavy_on_lpm": @YES }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadData]; });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end
