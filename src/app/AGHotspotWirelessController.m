#import "AGHotspotWirelessController.h"
#import "AGAdapterHelper.h"
#import "AGRpcClient.h"

@implementation AGHotspotWirelessController {
    NSDictionary *_info;
    BOOL _showPassword;
    void (^_onModified)(void);
}

- (instancetype)initWithOnModified:(void (^)(void))onModified {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _onModified = [onModified copy];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = AGL(@"热点无线设置", @"Hotspot Wireless");
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadInfo];
}

- (void)reloadInfo {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *resp = AGRpcCall(@"hotspot.wireless", @{}, nil);
        NSDictionary *info = [resp[@"result"] isKindOfClass:[NSDictionary class]] ? resp[@"result"] : @{};
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_info = info;
            [self.tableView reloadData];
        });
    });
}

static NSString *AGFormatWirelessIdle(NSUInteger sec) {
    if (sec == 0) return AGL(@"跟随系统", @"Follow System");
    if (sec < 3600) return [NSString stringWithFormat:AGL(@"%lu 分钟", @"%lu min"), (unsigned long)(sec / 60)];
    return [NSString stringWithFormat:AGL(@"%lu 小时", @"%lu hr"), (unsigned long)(sec / 3600)];
}

#pragma mark - Table Data Source

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 0 ? AGL(@"射频与安全", @"Radio & Security") : AGL(@"并发与策略", @"Concurrency & Policy");
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        return AGL(@"切换至 2.4 GHz（最大兼容性）将回落至 WPA2 加密，可解决旧款 Android、IoT 设备或车机无法连接热点的问题。",
                   @"Switching to 2.4 GHz (Maximize Compatibility) uses WPA2, improving compatibility with older Android, IoT, and head-unit devices.");
    }
    return AGL(@"开启「无线 CarPlay 自动避让」后，检测到车载 CarPlay 会话启动时会自动暂停热点以防信道冲突。",
               @"When CarPlay Auto-Yield is enabled, Personal Hotspot pauses automatically if a CarPlay session connects.");
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? 3 : 3;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    if (indexPath.section == 0) {
        if (indexPath.row == 0) {
            cell.textLabel.text = AGL(@"热点密码", @"Hotspot Password");
            NSString *pw = _info[@"password"] ?: @"";
            cell.detailTextLabel.text = _showPassword ? (pw.length ? pw : @"-") : (pw.length ? @"••••••••" : @"-");
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else if (indexPath.row == 1) {
            cell.textLabel.text = AGL(@"频段与加密模式", @"Band & Security");
            NSString *band = [_info[@"band"] isKindOfClass:[NSString class]] ? _info[@"band"] : @"auto";
            if ([band isEqualToString:@"auto"]) {
                cell.detailTextLabel.text = AGL(@"跟随系统", @"Follow System");
            } else if ([band isEqualToString:@"2.4ghz"]) {
                cell.detailTextLabel.text = @"2.4 GHz · WPA2";
            } else {
                cell.detailTextLabel.text = @"5 GHz · WPA2/WPA3";
            }
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else {
            cell.textLabel.text = AGL(@"最大连接数", @"Max Clients");
            NSInteger mh = [_info[@"max_hosts"] integerValue];
            cell.detailTextLabel.text = mh > 0 ? [NSString stringWithFormat:@"%ld", (long)mh] : AGL(@"跟随系统", @"Follow System");
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        }
        return cell;
    }

    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    if (indexPath.row == 0) {
        cell.textLabel.text = AGL(@"热点时保持 Wi-Fi 连接", @"Keep Wi-Fi Connected");
        UISwitch *sw = [[UISwitch alloc] init];
        sw.on = [_info[@"keep_wifi_connected"] boolValue];
        [sw addTarget:self action:@selector(toggleKeepWifi:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
    } else if (indexPath.row == 1) {
        BOOL carActive = [_info[@"carplay_active"] boolValue];
        cell.textLabel.text = carActive ? AGL(@"无线 CarPlay 自动避让 (已连接)", @"CarPlay Auto-Yield (Active)")
                                        : AGL(@"无线 CarPlay 自动避让", @"CarPlay Auto-Yield");
        UISwitch *sw = [[UISwitch alloc] init];
        sw.on = [_info[@"carplay_yield"] boolValue];
        [sw addTarget:self action:@selector(toggleCarPlayYield:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
    } else {
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.textLabel.text = AGL(@"无设备自动关闭热点", @"Auto-Off When Idle");
        cell.detailTextLabel.text = AGFormatWirelessIdle([_info[@"auto_off_idle_sec"] unsignedIntegerValue]);
    }
    return cell;
}

#pragma mark - Actions

- (void)toggleKeepWifi:(UISwitch *)sw {
    [self patchConfig:@{ @"hotspot": @{ @"keep_wifi_connected": @(sw.on) } }];
}

- (void)toggleCarPlayYield:(UISwitch *)sw {
    [self patchConfig:@{ @"hotspot": @{ @"carplay_yield": @(sw.on) } }];
}

- (void)patchConfig:(NSDictionary *)patch {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *err = nil;
        NSDictionary *resp = AGRpcCall(@"config.set", patch, &err);
        NSString *errMsg = AGExtractRpcError(resp, err);
        if (errMsg) AGPresentErrorAlert(self, AGL(@"设置未生效", @"Update Failed"), errMsg);
        [self reloadInfo];
        if (!errMsg && self->_onModified) {
            dispatch_async(dispatch_get_main_queue(), self->_onModified);
        }
    });
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0 && indexPath.row == 0) {
        [self presentPasswordMenu];
    } else if (indexPath.section == 0 && indexPath.row == 1) {
        [self presentBandPicker];
    } else if (indexPath.section == 0 && indexPath.row == 2) {
        [self presentMaxHostsPicker];
    } else if (indexPath.section == 1 && indexPath.row == 2) {
        [self presentAutoOffPicker];
    }
}

- (void)presentPasswordMenu {
    NSString *pw = _info[@"password"] ?: @"";
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"热点密码", @"Hotspot Password")
                                                                message:pw.length ? pw : AGL(@"无法读取当前密码", @"Password unavailable")
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:_showPassword ? AGL(@"隐藏密码", @"Hide Password") : AGL(@"在列表显示明文", @"Reveal in List")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        self->_showPassword = !self->_showPassword;
        [self.tableView reloadData];
    }]];
    if (pw.length) {
        [ac addAction:[UIAlertAction actionWithTitle:AGL(@"复制密码", @"Copy Password") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [UIPasteboard generalPasteboard].string = pw;
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"修改热点密码", @"Change Password") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self presentChangePasswordAlert];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentChangePasswordAlert {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"修改热点密码", @"Change Hotspot Password")
                                                                message:AGL(@"需 8–63 位字符（WPA2/WPA3 标准）。", @"Must be 8–63 characters (WPA2/WPA3).")
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = self->_info[@"password"] ?: @"";
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"保存", @"Save") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *newPw = ac.textFields[0].text ?: @"";
        if (newPw.length < 8 || newPw.length > 63) {
            AGPresentErrorAlert(self, AGL(@"密码无效", @"Invalid Password"), AGL(@"密码长度需为 8–63 位字符。", @"Password must be 8–63 characters."));
            return;
        }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *err = nil;
            NSDictionary *resp = AGRpcCall(@"hotspot.set_password", @{ @"password": newPw }, &err);
            NSString *errMsg = AGExtractRpcError(resp, err);
            if (errMsg) AGPresentErrorAlert(self, AGL(@"密码修改失败", @"Password Update Failed"), errMsg);
            [self reloadInfo];
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentBandPicker {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"频段与加密模式", @"Band & Security")
                                                                message:nil
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"跟随系统（不干预）", @"Follow System")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        [self patchConfig:@{ @"hotspot": @{ @"band": @"auto" } }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"5 GHz · WPA2/WPA3（高速）", @"5 GHz · WPA2/WPA3")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *err = nil;
            NSDictionary *resp = AGRpcCall(@"hotspot.set_band", @{ @"band": @"5ghz" }, &err);
            NSString *errMsg = AGExtractRpcError(resp, err);
            if (errMsg) AGPresentErrorAlert(self, AGL(@"频段切换失败", @"Band Switch Failed"), errMsg);
            [self reloadInfo];
            if (!errMsg && self->_onModified) dispatch_async(dispatch_get_main_queue(), self->_onModified);
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"2.4 GHz 最大兼容性 · WPA2", @"2.4 GHz Maximize Compatibility · WPA2")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *err = nil;
            NSDictionary *resp = AGRpcCall(@"hotspot.set_band", @{ @"band": @"2.4ghz" }, &err);
            NSString *errMsg = AGExtractRpcError(resp, err);
            if (errMsg) AGPresentErrorAlert(self, AGL(@"频段切换失败", @"Band Switch Failed"), errMsg);
            [self reloadInfo];
            if (!errMsg && self->_onModified) dispatch_async(dispatch_get_main_queue(), self->_onModified);
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentMaxHostsPicker {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"最大连接数", @"Max Clients")
                                                                message:AGL(@"修改后下次开启热点生效。", @"Takes effect on next hotspot activation.")
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray<NSNumber *> *opts = @[@0, @3, @5, @8, @12, @16];
    for (NSNumber *n in opts) {
        NSString *title = n.integerValue == 0 ? AGL(@"跟随系统", @"Follow System") : [NSString stringWithFormat:@"%ld", (long)n.integerValue];
        [ac addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [self patchConfig:@{ @"hotspot": @{ @"max_hosts": n } }];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentAutoOffPicker {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"无设备自动关闭热点", @"Auto-Off When Idle")
                                                                message:nil
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSNumber *sec in @[@0, @300, @600, @900, @1800, @3600]) {
        [ac addAction:[UIAlertAction actionWithTitle:AGFormatWirelessIdle(sec.unsignedIntegerValue)
                                               style:UIAlertActionStyleDefault
                                             handler:^(UIAlertAction *a) {
            [self patchConfig:@{ @"hotspot": @{ @"auto_off_idle_sec": sec } }];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end
