#import "AGWiFiScanController.h"
#import "AGAdapterHelper.h"
#import "AGRpcClient.h"

@implementation AGWiFiScanController {
    NSArray<NSDictionary *> *_channels;
    NSArray<NSDictionary *> *_networks;
    BOOL _scanning;
    NSString *_errorText;
}

- (instancetype)init {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        self.title = AGL(@"周边信道与 Wi-Fi 扫描", @"Channel & AP Scanner");
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    UIRefreshControl *rc = [[UIRefreshControl alloc] init];
    [rc addTarget:self action:@selector(runScan) forControlEvents:UIControlEventValueChanged];
    self.refreshControl = rc;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
                                                                                           target:self
                                                                                           action:@selector(runScan)];
    [self runScan];
}

- (void)runScan {
    if (_scanning) return;
    _scanning = YES;
    _errorText = nil;
    [self.tableView reloadData];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *err = nil;
        NSDictionary *resp = AGRpcCall(@"wifi.scan", @{}, &err);
        NSDictionary *res = resp[@"result"];
        NSString *errMsg = resp[@"error"][@"message"] ?: err.localizedDescription;
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_scanning = NO;
            [self.refreshControl endRefreshing];
            if (res) {
                self->_channels = [res[@"channels"] isKindOfClass:[NSArray class]] ? res[@"channels"] : @[];
                self->_networks = [res[@"networks"] isKindOfClass:[NSArray class]] ? res[@"networks"] : @[];
                self->_errorText = nil;
            } else {
                self->_errorText = errMsg ?: AGL(@"扫描失败", @"Scan failed");
            }
            [self.tableView reloadData];
        });
    });
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    if (_scanning && _networks.count == 0) return 1;
    if (_errorText.length > 0) return 1;
    return 2;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (_scanning && _networks.count == 0) return AGL(@"正在扫描周边 Wi-Fi...", @"Scanning nearby Wi-Fi...");
    if (_errorText.length > 0) return AGL(@"扫描错误", @"Scan Error");
    if (section == 0) {
        return [NSString stringWithFormat:@"%@ (%lu)", AGL(@"信道占用统计", @"Channel Congestion"), (unsigned long)_channels.count];
    }
    return [NSString stringWithFormat:@"%@ (%lu)", AGL(@"周边网络", @"Nearby Networks"), (unsigned long)_networks.count];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (_scanning && _networks.count == 0) return 1;
    if (_errorText.length > 0) return 1;
    if (section == 0) return MAX((NSInteger)_channels.count, 1);
    return MAX((NSInteger)_networks.count, 1);
}

- (UIColor *)colorForRSSI:(NSInteger)rssi {
    if (rssi >= -60) return [UIColor systemGreenColor];
    if (rssi >= -75) return [UIColor systemOrangeColor];
    return [UIColor systemRedColor];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_scanning && _networks.count == 0) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.textLabel.text = AGL(@"正在通过 CoreWiFi 主动扫描...", @"Scanning via CoreWiFi...");
        cell.textLabel.textColor = [UIColor secondaryLabelColor];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (_errorText.length > 0) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.textLabel.text = _errorText;
        cell.textLabel.textColor = [UIColor systemRedColor];
        cell.textLabel.numberOfLines = 0;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }

    if (indexPath.section == 0) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        if (_channels.count == 0) {
            cell.textLabel.text = AGL(@"无信道数据", @"No channel data");
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
            return cell;
        }
        NSDictionary *c = _channels[indexPath.row];
        cell.textLabel.text = [NSString stringWithFormat:@"%@ · Ch %@", c[@"band"] ?: @"", c[@"channel"] ?: @0];
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ APs · %@ dBm", c[@"ap_count"] ?: @0, c[@"strongest_rssi"] ?: @0];
        NSInteger count = [c[@"ap_count"] integerValue];
        if (count >= 4) cell.detailTextLabel.textColor = [UIColor systemRedColor];
        else if (count >= 2) cell.detailTextLabel.textColor = [UIColor systemOrangeColor];
        else cell.detailTextLabel.textColor = [UIColor systemGreenColor];
        return cell;
    }

    if (_networks.count == 0) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = AGL(@"未发现周边网络", @"No nearby networks");
        cell.textLabel.textColor = [UIColor secondaryLabelColor];
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"AGWiFiScanApCell"];
    UILabel *rssiLabel = nil;
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"AGWiFiScanApCell"];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        rssiLabel = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 72, 24)];
        rssiLabel.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightSemibold];
        rssiLabel.textAlignment = NSTextAlignmentRight;
        cell.accessoryView = rssiLabel;
    } else {
        rssiLabel = (UILabel *)cell.accessoryView;
    }

    NSDictionary *n = _networks[indexPath.row];
    NSString *ssid = [n[@"ssid"] length] ? n[@"ssid"] : AGL(@"(隐藏网络)", @"(Hidden)");
    NSInteger rssi = [n[@"rssi"] integerValue];
    cell.textLabel.text = ssid;
    cell.detailTextLabel.text = [NSString stringWithFormat:@"Ch %@ (%@ %@MHz) · %@",
                                 n[@"channel"] ?: @0,
                                 n[@"band"] ?: @"",
                                 n[@"width_mhz"] ?: @0,
                                 n[@"security"] ?: @""];
    rssiLabel.text = [NSString stringWithFormat:@"%ld dBm", (long)rssi];
    rssiLabel.textColor = [self colorForRSSI:rssi];
    return cell;
}

@end
