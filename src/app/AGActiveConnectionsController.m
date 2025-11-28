#import "AGActiveConnectionsController.h"
#import "AGAdapterHelper.h"
#import "AGIPv4Classifier.h"
#import "AGRpcClient.h"

@implementation AGActiveConnectionsController {
    NSArray<NSDictionary *> *_states;
    UISegmentedControl *_filterSeg;
    UILabel *_summaryLabel;
    NSString *_filterIP;
}

- (instancetype)init {
    return [self initWithFilterIP:nil];
}

- (instancetype)initWithFilterIP:(nullable NSString *)clientIP {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _filterIP = [clientIP copy];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = _filterIP.length ? _filterIP : AGL(@"活跃连接表", @"Active Connections");

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
                                                                                           target:self
                                                                                           action:@selector(reloadStates)];
    UIRefreshControl *rc = [[UIRefreshControl alloc] init];
    [rc addTarget:self action:@selector(reloadStates) forControlEvents:UIControlEventValueChanged];
    self.refreshControl = rc;

    UIView *hdr = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 72)];
    _filterSeg = [[UISegmentedControl alloc] initWithItems:@[
        AGL(@"全部", @"All"),
        @"NAT",
        @"TCP",
        @"UDP"
    ]];
    _filterSeg.selectedSegmentIndex = 0;
    _filterSeg.translatesAutoresizingMaskIntoConstraints = NO;
    [_filterSeg addTarget:self action:@selector(reloadStates) forControlEvents:UIControlEventValueChanged];
    [hdr addSubview:_filterSeg];

    _summaryLabel = [[UILabel alloc] init];
    _summaryLabel.font = [UIFont systemFontOfSize:12];
    _summaryLabel.textColor = [UIColor secondaryLabelColor];
    _summaryLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [hdr addSubview:_summaryLabel];

    [NSLayoutConstraint activateConstraints:@[
        [_filterSeg.topAnchor constraintEqualToAnchor:hdr.topAnchor constant:8],
        [_filterSeg.leadingAnchor constraintEqualToAnchor:hdr.leadingAnchor constant:16],
        [_filterSeg.trailingAnchor constraintEqualToAnchor:hdr.trailingAnchor constant:-16],
        [_summaryLabel.topAnchor constraintEqualToAnchor:_filterSeg.bottomAnchor constant:6],
        [_summaryLabel.leadingAnchor constraintEqualToAnchor:hdr.leadingAnchor constant:20],
        [_summaryLabel.trailingAnchor constraintEqualToAnchor:hdr.trailingAnchor constant:-20]
    ]];
    self.tableView.tableHeaderView = hdr;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadStates];
}

- (void)reloadStates {
    NSInteger idx = _filterSeg.selectedSegmentIndex;
    NSMutableDictionary *params = [@{ @"limit": @200 } mutableCopy];
    if (_filterIP.length > 0) params[@"ip"] = _filterIP;
    if (idx == 1) params[@"nat_only"] = @YES;
    else if (idx == 2) params[@"proto"] = @"tcp";
    else if (idx == 3) params[@"proto"] = @"udp";

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *resp = AGRpcCall(@"pf.states", params, nil);
        NSArray *list = [resp[@"result"][@"states"] isKindOfClass:[NSArray class]] ? resp[@"result"][@"states"] : @[];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_states = list;
            NSUInteger natCnt = 0;
            for (NSDictionary *s in list) {
                if ([s[@"is_nat"] boolValue]) natCnt++;
            }
            self->_summaryLabel.text = [NSString stringWithFormat:AGL(@"共 %lu 条内核 PF 会话 · NAT 转发 %lu 条", @"%lu kernel PF states · %lu NAT"),
                                        (unsigned long)list.count, (unsigned long)natCnt];
            [self.tableView reloadData];
            [self.refreshControl endRefreshing];
        });
    });
}

#pragma mark - Table Data Source

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return MAX((NSInteger)_states.count, 1);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_states.count == 0) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.textLabel.text = AGL(@"当前筛选下无活跃连接", @"No active connections");
        cell.textLabel.textColor = [UIColor secondaryLabelColor];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"AGPfStateCell"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"AGPfStateCell"];
        cell.textLabel.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightMedium];
        cell.textLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    NSDictionary *s = _states[indexPath.row];
    NSString *proto = [(s[@"proto"] ?: @"") uppercaseString];
    BOOL isNat = [s[@"is_nat"] boolValue];
    NSString *dstIp = s[@"dst_ip"] ?: @"";
    NSString *src = [NSString stringWithFormat:@"%@:%@", s[@"src_ip"], s[@"src_port"]];
    NSString *dst = [NSString stringWithFormat:@"%@:%@", dstIp, s[@"dst_port"]];
    NSString *state = s[@"state"] ?: @"";
    uint64_t total = [s[@"total_bytes"] unsignedLongLongValue];

    cell.textLabel.text = [NSString stringWithFormat:@"%@ → %@", src, dst];

    NSString *ipTag = AGIPv4DiagnosticTag(dstIp, AGAppIsZh(), NO);
    NSString *badge = isNat ? [NSString stringWithFormat:@"%@ · NAT", proto] : proto;
    if (ipTag.length > 0) {
        badge = [NSString stringWithFormat:@"%@ · [%@]", badge, ipTag];
    }
    cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@ · %@", badge, state, AGFormatBytes(total)];
    cell.detailTextLabel.textColor = isNat ? [UIColor systemGreenColor] : [UIColor secondaryLabelColor];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (_states.count == 0) return;

    NSDictionary *s = _states[indexPath.row];
    NSString *srcIp = s[@"src_ip"] ?: @"";
    NSString *dstIp = s[@"dst_ip"] ?: @"";
    NSString *natIp = s[@"nat_ip"] ?: @"";
    NSString *dst = [NSString stringWithFormat:@"%@:%@", dstIp, s[@"dst_port"]];
    BOOL isNat = [s[@"is_nat"] boolValue];
    BOOL zh = AGAppIsZh();

    NSString *srcTag = AGIPv4DiagnosticTag(srcIp, zh, YES);
    NSString *dstTag = AGIPv4DiagnosticTag(dstIp, zh, YES);
    NSString *natTag = AGIPv4DiagnosticTag(natIp, zh, YES);

    NSMutableString *msg = [NSMutableString string];
    [msg appendFormat:@"%@: %@ (%@)\n", AGL(@"协议", @"Protocol"), [(s[@"proto"] ?: @"") uppercaseString], s[@"family"] ?: @""];
    [msg appendFormat:@"%@: %@:%@%@\n", AGL(@"源地址", @"Source"), srcIp, s[@"src_port"], srcTag.length ? [NSString stringWithFormat:@" [%@]", srcTag] : @""];
    if (isNat) {
        [msg appendFormat:@"%@: %@:%@%@\n", AGL(@"NAT 映射", @"NAT Gateway"), natIp, s[@"nat_port"], natTag.length ? [NSString stringWithFormat:@" [%@]", natTag] : @""];
    }
    [msg appendFormat:@"%@: %@%@\n", AGL(@"目标地址", @"Destination"), dst, dstTag.length ? [NSString stringWithFormat:@" [%@]", dstTag] : @""];
    [msg appendFormat:@"%@: %@\n", AGL(@"状态", @"State"), s[@"state"] ?: @""];
    [msg appendFormat:@"%@: ↓%@ (%@ pkts) · ↑%@ (%@ pkts)",
     AGL(@"流量", @"Traffic"),
     AGFormatBytes([s[@"bytes_in"] unsignedLongLongValue]), s[@"packets_in"],
     AGFormatBytes([s[@"bytes_out"] unsignedLongLongValue]), s[@"packets_out"]];

    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"连接详情", @"Connection Detail")
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"复制目标地址", @"Copy Destination") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [UIPasteboard generalPasteboard].string = dst;
    }]];
    if ([srcIp hasPrefix:@"172.20.10."]) {
        [ac addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:AGL(@"封禁来源设备 (%@)", @"Block Source (%@)"), srcIp]
                                               style:UIAlertActionStyleDestructive
                                             handler:^(UIAlertAction *a) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                AGRpcCall(@"clients.block", @{ @"ip": srcIp }, nil);
                [self reloadStates];
            });
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"关闭", @"Close") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end
