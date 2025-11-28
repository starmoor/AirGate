#import "AGAuxControllers.h"
#import "AGAdapterHelper.h"
#import "AGAppTheme.h"
#import "AGRpcClient.h"

#pragma mark - AGSessionsController

@interface AGSessionsController ()
@property (nonatomic, strong) UISegmentedControl *filterSegment;
@property (nonatomic, strong) NSArray<NSDictionary *> *states;
@end

@implementation AGSessionsController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = AGL(@"活跃连接", @"NAT Sessions");
    self.view.backgroundColor = [AGTheme canvasColor];
    self.tableView.backgroundColor = [AGTheme canvasColor];

    self.filterSegment = [[UISegmentedControl alloc] initWithItems:@[
        AGL(@"全部 NAT", @"All NAT"),
        @"TCP",
        @"UDP",
    ]];
    self.filterSegment.selectedSegmentIndex = 0;
    [self.filterSegment addTarget:self action:@selector(reloadStates) forControlEvents:UIControlEventValueChanged];
    self.navigationItem.titleView = self.filterSegment;

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"arrow.clockwise"]
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(reloadStates)];
    UIRefreshControl *rc = [[UIRefreshControl alloc] init];
    [rc addTarget:self action:@selector(reloadStates) forControlEvents:UIControlEventValueChanged];
    self.refreshControl = rc;

    self.states = @[];
    [self reloadStates];
}

- (void)reloadStates {
    NSMutableDictionary *params = [@{ @"limit": @200, @"nat_only": @YES } mutableCopy];
    if (self.filterSegment.selectedSegmentIndex == 1) params[@"proto"] = @"tcp";
    else if (self.filterSegment.selectedSegmentIndex == 2) params[@"proto"] = @"udp";

    AGRpcAsync(@"pf.states", params, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
        [self.refreshControl endRefreshing];
        if (err) {
            [AGTheme showToast:err inView:self.view isError:YES];
            return;
        }
        NSArray *arr = [res[@"states"] isKindOfClass:[NSArray class]] ? res[@"states"] : @[];
        self.states = arr;
        [self.tableView reloadData];
    });
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return [NSString stringWithFormat:AGL(@"PF 状态表 (%lu 条)", @"PF STATE TABLE (%lu)"), (unsigned long)self.states.count];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return MAX(1, (NSInteger)self.states.count);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.backgroundColor = [AGTheme cardColor];
    if (self.states.count == 0) {
        cell.textLabel.text = AGL(@"暂无活跃 NAT 连接", @"No active NAT sessions");
        cell.textLabel.textColor = [AGTheme textTertiary];
        cell.textLabel.textAlignment = NSTextAlignmentCenter;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    NSDictionary *s = self.states[(NSUInteger)indexPath.row];
    NSString *proto = [s[@"proto"] uppercaseString] ?: @"";
    NSString *src = [NSString stringWithFormat:@"%@:%@", s[@"src_ip"] ?: @"", s[@"src_port"] ?: @""];
    NSString *dst = [NSString stringWithFormat:@"%@:%@", s[@"dst_ip"] ?: @"", s[@"dst_port"] ?: @""];
    uint64_t bytes = [s[@"bytes_in"] unsignedLongLongValue] + [s[@"bytes_out"] unsignedLongLongValue];

    cell.textLabel.text = [NSString stringWithFormat:@"[%@] %@ → %@", proto, src, dst];
    cell.textLabel.font = [AGTheme fontMono:12.5 weight:UIFontWeightSemibold];
    cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@ · %@",
                                 s[@"iface"] ?: @"", s[@"state"] ?: @"", AGFormatBytes(bytes)];
    cell.detailTextLabel.font = [AGTheme fontMono:11.0 weight:UIFontWeightRegular];
    cell.detailTextLabel.textColor = [AGTheme textSecondary];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.states.count == 0) return;
    NSDictionary *s = self.states[(NSUInteger)indexPath.row];
    NSString *srcIp = s[@"src_ip"] ?: @"";
    if (![srcIp hasPrefix:@"172.20.10."]) return;

    UIAlertController *ac = [UIAlertController alertControllerWithTitle:srcIp
                                                                message:AGL(@"是否拦截此内网客户端的所有流量？", @"Block all traffic from this client?")
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"拦截该客户端", @"Block Client") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        AGRpcAsync(@"clients.block", @{ @"ip": srcIp }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            [AGTheme showToast:(err ?: AGL(@"已拦截", @"Blocked")) inView:self.view isError:(err != nil)];
            [self reloadStates];
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end

#pragma mark - AGWiFiRadarController

@interface AGWiFiRadarController ()
@property (nonatomic, strong) NSArray<NSDictionary *> *channels;
@property (nonatomic, strong) NSArray<NSDictionary *> *networks;
@end

@implementation AGWiFiRadarController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = AGL(@"Wi-Fi 频谱雷达", @"Wi-Fi Radar");
    self.view.backgroundColor = [AGTheme canvasColor];
    self.tableView.backgroundColor = [AGTheme canvasColor];

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"dot.radiowaves.left.and.right"]
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(runScan)];
    UIRefreshControl *rc = [[UIRefreshControl alloc] init];
    [rc addTarget:self action:@selector(runScan) forControlEvents:UIControlEventValueChanged];
    self.refreshControl = rc;

    self.channels = @[];
    self.networks = @[];
    [self runScan];
}

- (void)runScan {
    [self.refreshControl beginRefreshing];
    AGRpcAsync(@"wifi.scan", @{}, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
        [self.refreshControl endRefreshing];
        if (err) {
            [AGTheme showToast:err inView:self.view isError:YES];
            return;
        }
        self.channels = [res[@"channels"] isKindOfClass:[NSArray class]] ? res[@"channels"] : @[];
        self.networks = [res[@"networks"] isKindOfClass:[NSArray class]] ? res[@"networks"] : @[];
        [self.tableView reloadData];
    });
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return [NSString stringWithFormat:AGL(@"信道拥挤度 (%lu)", @"CHANNEL CONGESTION (%lu)"), (unsigned long)self.channels.count];
    return [NSString stringWithFormat:AGL(@"附近接入点 (%lu)", @"NEARBY ACCESS POINTS (%lu)"), (unsigned long)self.networks.count];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return MAX(1, (NSInteger)self.channels.count);
    return MAX(1, (NSInteger)self.networks.count);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.backgroundColor = [AGTheme cardColor];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;

    if (indexPath.section == 0) {
        if (self.channels.count == 0) {
            cell.textLabel.text = AGL(@"扫描中或无数据…", @"Scanning…");
            cell.textLabel.textColor = [AGTheme textTertiary];
            return cell;
        }
        NSDictionary *ch = self.channels[(NSUInteger)indexPath.row];
        NSInteger cnt = [ch[@"ap_count"] integerValue];
        cell.textLabel.text = [NSString stringWithFormat:@"CH %@ (%@)", ch[@"channel"] ?: @"--", ch[@"band"] ?: @""];
        cell.textLabel.font = [AGTheme fontMono:14.0 weight:UIFontWeightSemibold];
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%ld APs · %@ dBm", (long)cnt, ch[@"strongest_rssi"] ?: @"--"];
        cell.detailTextLabel.font = [AGTheme fontMono:12.5 weight:UIFontWeightMedium];
        cell.detailTextLabel.textColor = cnt >= 5 ? [AGTheme accentRose] : (cnt >= 3 ? [AGTheme accentAmber] : [AGTheme accentEmerald]);
        return cell;
    }

    if (self.networks.count == 0) {
        cell.textLabel.text = AGL(@"未发现附近 Wi-Fi", @"No networks found");
        cell.textLabel.textColor = [AGTheme textTertiary];
        return cell;
    }
    NSDictionary *n = self.networks[(NSUInteger)indexPath.row];
    NSInteger rssi = [n[@"rssi"] integerValue];
    NSString *ssid = [n[@"ssid"] length] ? n[@"ssid"] : AGL(@"<隐藏网络>", @"<Hidden>");
    cell.textLabel.text = ssid;
    cell.textLabel.font = [AGTheme fontBody:14.5 weight:UIFontWeightSemibold];
    cell.detailTextLabel.text = [NSString stringWithFormat:@"CH %@ · %ld dBm", n[@"channel"] ?: @"--", (long)rssi];
    cell.detailTextLabel.font = [AGTheme fontMono:12.5 weight:UIFontWeightMedium];
    cell.detailTextLabel.textColor = rssi >= -60 ? [AGTheme accentEmerald] : (rssi >= -75 ? [AGTheme accentAmber] : [AGTheme accentRose]);
    return cell;
}

@end
