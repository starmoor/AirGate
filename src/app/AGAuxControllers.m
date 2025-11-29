#import "AGAuxControllers.h"
#import "AGAdapterHelper.h"
#import "AGAppTheme.h"
#import "AGRpcClient.h"
#import "AGVisualWidgets.h"

#pragma mark - AGSessionsController

@interface AGSessionsController ()
@property (nonatomic, strong) UISegmentedControl *filterSeg;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIRefreshControl *refreshControl;
@property (nonatomic, strong) UIStackView *stack;
@property (nonatomic, strong) NSArray<NSDictionary *> *states;
@end

@implementation AGSessionsController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [AGTheme canvasColor];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.states = @[];

    self.filterSeg = [[UISegmentedControl alloc] initWithItems:@[AGL(@"全部 NAT", @"All NAT"), @"TCP", @"UDP"]];
    self.filterSeg.selectedSegmentIndex = 0;
    [self.filterSeg addTarget:self action:@selector(reloadStates) forControlEvents:UIControlEventValueChanged];
    self.navigationItem.titleView = self.filterSeg;

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:AGProSymbol(@"arrow.clockwise", 16, UIImageSymbolWeightMedium, [AGTheme accentBlue])
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(reloadStates)];

    self.scrollView = [[UIScrollView alloc] init];
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.scrollView.alwaysBounceVertical = YES;
    [self.view addSubview:self.scrollView];

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(reloadStates) forControlEvents:UIControlEventValueChanged];
    self.scrollView.refreshControl = self.refreshControl;

    self.stack = [[UIStackView alloc] init];
    self.stack.translatesAutoresizingMaskIntoConstraints = NO;
    self.stack.axis = UILayoutConstraintAxisVertical;
    self.stack.spacing = 14;
    [self.scrollView addSubview:self.stack];

    [NSLayoutConstraint activateConstraints:@[
        [self.scrollView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.scrollView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.scrollView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.scrollView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [self.stack.topAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.topAnchor constant:12],
        [self.stack.leadingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.leadingAnchor constant:16],
        [self.stack.trailingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.trailingAnchor constant:-16],
        [self.stack.bottomAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.bottomAnchor constant:-28],
    ]];

    [self reloadStates];
}

- (void)reloadStates {
    NSMutableDictionary *p = [@{ @"limit": @200, @"nat_only": @YES } mutableCopy];
    if (self.filterSeg.selectedSegmentIndex == 1) p[@"proto"] = @"tcp";
    else if (self.filterSeg.selectedSegmentIndex == 2) p[@"proto"] = @"udp";

    AGRpcAsync(@"pf.states", p, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
        [self.refreshControl endRefreshing];
        if (err) { [AGTheme showToast:err inView:self.view isError:YES]; return; }
        self.states = [res[@"states"] isKindOfClass:[NSArray class]] ? res[@"states"] : @[];
        [self render];
    });
}

- (void)render {
    for (UIView *v in self.stack.arrangedSubviews) {
        [self.stack removeArrangedSubview:v];
        [v removeFromSuperview];
    }

    uint64_t totalBytes = 0;
    for (NSDictionary *s in self.states) {
        totalBytes += [s[@"bytes_in"] unsignedLongLongValue] + [s[@"bytes_out"] unsignedLongLongValue];
    }
    AGMetricTile *m1 = [[AGMetricTile alloc] init];
    [m1 configureEyebrow:AGL(@"活跃会话", @"SESSIONS") value:[NSString stringWithFormat:@"%lu", (unsigned long)self.states.count] subtitle:nil accent:[AGTheme accentBlue]];
    AGMetricTile *m2 = [[AGMetricTile alloc] init];
    [m2 configureEyebrow:AGL(@"累计流量", @"VOLUME") value:AGFormatBytes(totalBytes) subtitle:nil accent:[AGTheme accentEmerald]];
    UIStackView *kpi = [[UIStackView alloc] initWithArrangedSubviews:@[m1, m2]];
    kpi.axis = UILayoutConstraintAxisHorizontal; kpi.distribution = UIStackViewDistributionFillEqually; kpi.spacing = 10;
    [self.stack addArrangedSubview:kpi];

    AGCardView *card = [[AGCardView alloc] init];
    UIStackView *list = [[UIStackView alloc] init];
    list.translatesAutoresizingMaskIntoConstraints = NO;
    list.axis = UILayoutConstraintAxisVertical;
    [card addSubview:list];
    [NSLayoutConstraint activateConstraints:@[
        [list.topAnchor constraintEqualToAnchor:card.topAnchor constant:4],
        [list.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
        [list.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
        [list.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-4],
    ]];

    if (self.states.count == 0) {
        UILabel *e = [[UILabel alloc] init];
        e.translatesAutoresizingMaskIntoConstraints = NO;
        e.text = AGL(@"暂无活跃 NAT 连接", @"No active NAT sessions");
        e.font = [AGTheme fontBody:13.5 weight:UIFontWeightMedium];
        e.textColor = [AGTheme textTertiary];
        UIView *w = [[UIView alloc] init];
        [w addSubview:e];
        [NSLayoutConstraint activateConstraints:@[
            [e.topAnchor constraintEqualToAnchor:w.topAnchor constant:24],
            [e.bottomAnchor constraintEqualToAnchor:w.bottomAnchor constant:-24],
            [e.centerXAnchor constraintEqualToAnchor:w.centerXAnchor],
        ]];
        [list addArrangedSubview:w];
    } else {
        for (NSUInteger i = 0; i < self.states.count; i++) {
            NSDictionary *s = self.states[i];
            NSString *proto = [s[@"proto"] uppercaseString] ?: @"";
            NSString *title = [NSString stringWithFormat:@"%@:%@ → %@:%@", s[@"src_ip"] ?: @"", s[@"src_port"] ?: @"", s[@"dst_ip"] ?: @"", s[@"dst_port"] ?: @""];
            uint64_t bytes = [s[@"bytes_in"] unsignedLongLongValue] + [s[@"bytes_out"] unsignedLongLongValue];
            NSString *sub = [NSString stringWithFormat:@"[%@] %@ · %@", proto, s[@"iface"] ?: @"", s[@"state"] ?: @""];
            AGProRow *row = [AGProRow rowWithTitle:title subtitle:sub symbol:nil symbolColor:nil value:AGFormatBytes(bytes) showChevron:NO showDivider:(i + 1 < self.states.count)];
            row.titleLabel.font = [AGTheme fontMono:12.0 weight:UIFontWeightSemibold];
            row.tag = (NSInteger)i;
            [row addTarget:self action:@selector(sessionTapped:) forControlEvents:UIControlEventTouchUpInside];
            [list addArrangedSubview:row];
        }
    }
    [self.stack addArrangedSubview:card];
}

- (void)sessionTapped:(AGProRow *)sender {
    if (sender.tag < 0 || sender.tag >= (NSInteger)self.states.count) return;
    NSString *srcIp = self.states[(NSUInteger)sender.tag][@"src_ip"] ?: @"";
    if (![srcIp hasPrefix:@"172.20.10."]) return;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:srcIp message:AGL(@"拦截此客户端全部流量？", @"Block all traffic from this client?") preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"拦截客户端", @"Block Client") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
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
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIRefreshControl *refreshControl;
@property (nonatomic, strong) UIStackView *stack;
@property (nonatomic, strong) NSArray<NSDictionary *> *channels;
@property (nonatomic, strong) NSArray<NSDictionary *> *networks;
@end

@implementation AGWiFiRadarController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = AGL(@"Wi-Fi 频谱雷达", @"Wi-Fi Radar");
    self.view.backgroundColor = [AGTheme canvasColor];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.channels = @[]; self.networks = @[];

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:AGProSymbol(@"dot.radiowaves.left.and.right", 16, UIImageSymbolWeightMedium, [AGTheme accentBlue])
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(runScan)];

    self.scrollView = [[UIScrollView alloc] init];
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.scrollView.alwaysBounceVertical = YES;
    [self.view addSubview:self.scrollView];

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(runScan) forControlEvents:UIControlEventValueChanged];
    self.scrollView.refreshControl = self.refreshControl;

    self.stack = [[UIStackView alloc] init];
    self.stack.translatesAutoresizingMaskIntoConstraints = NO;
    self.stack.axis = UILayoutConstraintAxisVertical;
    self.stack.spacing = 16;
    [self.scrollView addSubview:self.stack];

    [NSLayoutConstraint activateConstraints:@[
        [self.scrollView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.scrollView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.scrollView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.scrollView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [self.stack.topAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.topAnchor constant:12],
        [self.stack.leadingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.leadingAnchor constant:16],
        [self.stack.trailingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.trailingAnchor constant:-16],
        [self.stack.bottomAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.bottomAnchor constant:-28],
    ]];

    [self runScan];
}

- (void)runScan {
    [self.refreshControl beginRefreshing];
    AGRpcAsync(@"wifi.scan", @{}, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
        [self.refreshControl endRefreshing];
        if (err) { [AGTheme showToast:err inView:self.view isError:YES]; return; }
        self.channels = [res[@"channels"] isKindOfClass:[NSArray class]] ? res[@"channels"] : @[];
        self.networks = [res[@"networks"] isKindOfClass:[NSArray class]] ? res[@"networks"] : @[];
        [self render];
    });
}

- (void)render {
    for (UIView *v in self.stack.arrangedSubviews) {
        [self.stack removeArrangedSubview:v];
        [v removeFromSuperview];
    }

    // Channel Congestion Visual Card
    [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:[NSString stringWithFormat:AGL(@"信道拥挤度 (%lu)", @"CHANNEL CONGESTION (%lu)"), (unsigned long)self.channels.count] actionTitle:nil target:nil action:nil]];
    AGCardView *chCard = [[AGCardView alloc] init];
    UIStackView *chStack = [[UIStackView alloc] init];
    chStack.translatesAutoresizingMaskIntoConstraints = NO;
    chStack.axis = UILayoutConstraintAxisVertical;
    chStack.spacing = 12;
    [chCard addSubview:chStack];
    [NSLayoutConstraint activateConstraints:@[
        [chStack.topAnchor constraintEqualToAnchor:chCard.topAnchor constant:14],
        [chStack.leadingAnchor constraintEqualToAnchor:chCard.leadingAnchor constant:14],
        [chStack.trailingAnchor constraintEqualToAnchor:chCard.trailingAnchor constant:-14],
        [chStack.bottomAnchor constraintEqualToAnchor:chCard.bottomAnchor constant:-14],
    ]];
    NSInteger maxAp = 1;
    for (NSDictionary *ch in self.channels) maxAp = MAX(maxAp, [ch[@"ap_count"] integerValue]);
    for (NSDictionary *ch in self.channels) {
        NSInteger cnt = [ch[@"ap_count"] integerValue];
        AGSignalBarView *bar = [[AGSignalBarView alloc] init];
        [bar configureLabel:[NSString stringWithFormat:@"CH %@ (%@)", ch[@"channel"] ?: @"--", ch[@"band"] ?: @""]
                  valueText:[NSString stringWithFormat:@"%ld APs · %@ dBm", (long)cnt, ch[@"strongest_rssi"] ?: @"--"]
                   progress:(CGFloat)cnt / (CGFloat)maxAp
                      color:(cnt >= 5 ? [AGTheme accentRose] : (cnt >= 3 ? [AGTheme accentAmber] : [AGTheme accentEmerald]))];
        [chStack addArrangedSubview:bar];
    }
    if (self.channels.count == 0) {
        UILabel *l = [[UILabel alloc] init]; l.text = AGL(@"扫描中…", @"Scanning…"); l.font = [AGTheme fontBody:13.5 weight:UIFontWeightMedium]; l.textColor = [AGTheme textTertiary]; l.textAlignment = NSTextAlignmentCenter;
        [chStack addArrangedSubview:l];
    }
    [self.stack addArrangedSubview:chCard];

    // Nearby APs Card
    [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:[NSString stringWithFormat:AGL(@"附近接入点 (%lu)", @"NEARBY ACCESS POINTS (%lu)"), (unsigned long)self.networks.count] actionTitle:nil target:nil action:nil]];
    AGCardView *apCard = [[AGCardView alloc] init];
    UIStackView *apStack = [[UIStackView alloc] init];
    apStack.translatesAutoresizingMaskIntoConstraints = NO;
    apStack.axis = UILayoutConstraintAxisVertical;
    apStack.spacing = 12;
    [apCard addSubview:apStack];
    [NSLayoutConstraint activateConstraints:@[
        [apStack.topAnchor constraintEqualToAnchor:apCard.topAnchor constant:14],
        [apStack.leadingAnchor constraintEqualToAnchor:apCard.leadingAnchor constant:14],
        [apStack.trailingAnchor constraintEqualToAnchor:apCard.trailingAnchor constant:-14],
        [apStack.bottomAnchor constraintEqualToAnchor:apCard.bottomAnchor constant:-14],
    ]];
    for (NSDictionary *n in self.networks) {
        NSInteger rssi = [n[@"rssi"] integerValue];
        NSString *ssid = [n[@"ssid"] length] ? n[@"ssid"] : AGL(@"<隐藏网络>", @"<Hidden>");
        AGSignalBarView *bar = [[AGSignalBarView alloc] init];
        [bar configureLabel:ssid
                  valueText:[NSString stringWithFormat:@"CH %@ · %ld dBm", n[@"channel"] ?: @"--", (long)rssi]
                   progress:MAX(0.05, MIN(1.0, (rssi + 95.0) / 55.0))
                      color:(rssi >= -62 ? [AGTheme accentEmerald] : (rssi >= -75 ? [AGTheme accentAmber] : [AGTheme accentRose]))];
        [apStack addArrangedSubview:bar];
    }
    [self.stack addArrangedSubview:apCard];
}

@end
