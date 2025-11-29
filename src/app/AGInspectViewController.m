#import "AGInspectViewController.h"
#import "AGAdapterHelper.h"
#import "AGAppTheme.h"
#import "AGAuxControllers.h"
#import "AGRpcClient.h"

#pragma mark - Filterable Monospace Snoop Stream Controller

@interface AGSnoopStreamController : UIViewController <UISearchResultsUpdating>
- (instancetype)initWithMode:(NSString *)mode; // @"dns" or @"tls"
@end

@interface AGSnoopStreamController ()
@property (nonatomic, copy) NSString *mode;
@property (nonatomic, strong) NSArray<NSDictionary *> *allLogs;
@property (nonatomic, copy) NSString *queryText;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIRefreshControl *refreshControl;
@property (nonatomic, strong) UIStackView *stack;
@end

@implementation AGSnoopStreamController

- (instancetype)initWithMode:(NSString *)mode {
    self = [super init];
    if (self) { _mode = mode; _allLogs = @[]; _queryText = @""; }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = [self.mode isEqualToString:@"tls"] ? AGL(@"TLS SNI 实时流", @"TLS SNI Stream") : AGL(@"DNS 查询实时流", @"DNS Query Stream");
    self.view.backgroundColor = [AGTheme canvasColor];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;

    UISearchController *sc = [[UISearchController alloc] initWithSearchResultsController:nil];
    sc.searchResultsUpdater = self;
    sc.obscuresBackgroundDuringPresentation = NO;
    sc.searchBar.placeholder = AGL(@"按域名或客户端 IP 过滤", @"Filter domain or client IP");
    self.navigationItem.searchController = sc;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:AGProSymbol(@"arrow.clockwise", 16, UIImageSymbolWeightMedium, [AGTheme accentBlue])
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(reloadLogs)];

    self.scrollView = [[UIScrollView alloc] init];
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.scrollView.alwaysBounceVertical = YES;
    [self.view addSubview:self.scrollView];

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(reloadLogs) forControlEvents:UIControlEventValueChanged];
    self.scrollView.refreshControl = self.refreshControl;

    self.stack = [[UIStackView alloc] init];
    self.stack.translatesAutoresizingMaskIntoConstraints = NO;
    self.stack.axis = UILayoutConstraintAxisVertical;
    self.stack.spacing = 12;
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

    [self reloadLogs];
}

- (void)reloadLogs {
    NSString *method = [self.mode isEqualToString:@"tls"] ? @"tls_snoop.logs" : @"dns_snoop.logs";
    AGRpcAsync(method, @{ @"limit": @150 }, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
        [self.refreshControl endRefreshing];
        NSArray *arr = [res[@"logs"] isKindOfClass:[NSArray class]] ? res[@"logs"] : @[];
        self.allLogs = [[arr reverseObjectEnumerator] allObjects];
        [self render];
    });
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    self.queryText = [searchController.searchBar.text lowercaseString] ?: @"";
    [self render];
}

- (void)render {
    for (UIView *v in self.stack.arrangedSubviews) {
        [self.stack removeArrangedSubview:v];
        [v removeFromSuperview];
    }

    NSMutableArray<NSDictionary *> *filtered = [NSMutableArray array];
    for (NSDictionary *row in self.allLogs) {
        NSString *dom = [self.mode isEqualToString:@"tls"] ? (row[@"sni"] ?: @"") : (row[@"domain"] ?: row[@"qname"] ?: @"");
        NSString *cip = row[@"client_ip"] ?: @"";
        if (self.queryText.length == 0 ||
            [[dom lowercaseString] containsString:self.queryText] ||
            [[cip lowercaseString] containsString:self.queryText]) {
            [filtered addObject:row];
        }
    }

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

    if (filtered.count == 0) {
        UILabel *empty = [[UILabel alloc] init];
        empty.translatesAutoresizingMaskIntoConstraints = NO;
        empty.text = AGL(@"暂无记录（请先开启对应监听）", @"No entries (start snooper first)");
        empty.font = [AGTheme fontBody:13.5 weight:UIFontWeightMedium];
        empty.textColor = [AGTheme textTertiary];
        empty.textAlignment = NSTextAlignmentCenter;
        UIView *w = [[UIView alloc] init];
        [w addSubview:empty];
        [NSLayoutConstraint activateConstraints:@[
            [empty.topAnchor constraintEqualToAnchor:w.topAnchor constant:24],
            [empty.bottomAnchor constraintEqualToAnchor:w.bottomAnchor constant:-24],
            [empty.centerXAnchor constraintEqualToAnchor:w.centerXAnchor],
        ]];
        [list addArrangedSubview:w];
    } else {
        NSUInteger maxShow = MIN(filtered.count, (NSUInteger)120);
        for (NSUInteger i = 0; i < maxShow; i++) {
            NSDictionary *row = filtered[i];
            NSString *dom = [self.mode isEqualToString:@"tls"] ? (row[@"sni"] ?: @"--") : (row[@"domain"] ?: row[@"qname"] ?: @"--");
            NSString *sub = [self.mode isEqualToString:@"tls"]
                ? [NSString stringWithFormat:@"%@ → %@:%@", row[@"client_ip"] ?: @"", row[@"dst_ip"] ?: @"", row[@"dst_port"] ?: @443]
                : [NSString stringWithFormat:@"%@ · %@", row[@"client_ip"] ?: @"", row[@"iface"] ?: @"bridge100"];
            NSString *val = [self.mode isEqualToString:@"tls"] ? (row[@"tls_version"] ?: @"TLS") : (row[@"qtype"] ?: @"A");
            AGProRow *r = [AGProRow rowWithTitle:dom subtitle:sub symbol:nil symbolColor:nil value:val showChevron:NO showDivider:(i + 1 < maxShow)];
            r.titleLabel.font = [AGTheme fontMono:13.0 weight:UIFontWeightSemibold];
            r.accessibilityValue = dom;
            [r addTarget:self action:@selector(copyDomain:) forControlEvents:UIControlEventTouchUpInside];
            [list addArrangedSubview:r];
        }
    }
    [self.stack addArrangedSubview:card];
}

- (void)copyDomain:(AGProRow *)sender {
    if (sender.accessibilityValue.length) {
        [AGTheme hapticLight];
        [UIPasteboard generalPasteboard].string = sender.accessibilityValue;
        [AGTheme showToast:AGL(@"已复制域名", @"Domain copied") inView:self.view isError:NO];
    }
}

@end

#pragma mark - AGInspectViewController (Tab 3)

@interface AGInspectViewController ()
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIRefreshControl *refreshControl;
@property (nonatomic, strong) UIStackView *stack;

@property (nonatomic, strong) NSDictionary *cfg;
@property (nonatomic, strong) NSDictionary *captureStatus;
@property (nonatomic, strong) NSDictionary *dnsSnoopStatus;
@property (nonatomic, strong) NSDictionary *tlsSnoopStatus;
@property (nonatomic, strong) NSArray<NSDictionary *> *pcapFiles;
@end

@implementation AGInspectViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = AGL(@"审计与抓包", @"Inspect");
    self.view.backgroundColor = [AGTheme canvasColor];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
    self.cfg = @{}; self.captureStatus = @{}; self.dnsSnoopStatus = @{}; self.tlsSnoopStatus = @{}; self.pcapFiles = @[];

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:AGProSymbol(@"arrow.clockwise", 16, UIImageSymbolWeightMedium, [AGTheme accentBlue])
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(reloadAll)];

    self.scrollView = [[UIScrollView alloc] init];
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.scrollView.alwaysBounceVertical = YES;
    [self.view addSubview:self.scrollView];

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(reloadAll) forControlEvents:UIControlEventValueChanged];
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
        [self.stack.topAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.topAnchor constant:8],
        [self.stack.leadingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.leadingAnchor constant:16],
        [self.stack.trailingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.trailingAnchor constant:-16],
        [self.stack.bottomAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.bottomAnchor constant:-28],
    ]];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadAll];
}

- (void)reloadAll {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *cfg = AGRpcCall(@"config.get", @{}, nil)[@"result"];
        NSDictionary *cap = AGRpcCall(@"capture.status", @{}, nil)[@"result"];
        NSDictionary *dns = AGRpcCall(@"dns_snoop.status", @{}, nil)[@"result"];
        NSDictionary *tls = AGRpcCall(@"tls_snoop.status", @{}, nil)[@"result"];
        NSArray *files    = AGRpcCall(@"capture.files", @{}, nil)[@"result"][@"files"];

        dispatch_async(dispatch_get_main_queue(), ^{
            self.cfg = [cfg isKindOfClass:[NSDictionary class]] ? cfg : @{};
            self.captureStatus = [cap isKindOfClass:[NSDictionary class]] ? cap : @{};
            self.dnsSnoopStatus = [dns isKindOfClass:[NSDictionary class]] ? dns : @{};
            self.tlsSnoopStatus = [tls isKindOfClass:[NSDictionary class]] ? tls : @{};
            self.pcapFiles = [files isKindOfClass:[NSArray class]] ? files : @[];
            [self.refreshControl endRefreshing];
            [self render];
        });
    });
}

- (void)render {
    for (UIView *v in self.stack.arrangedSubviews) {
        [self.stack removeArrangedSubview:v];
        [v removeFromSuperview];
    }

    BOOL capOn = [self.captureStatus[@"active"] boolValue];
    BOOL dnsOn = [self.dnsSnoopStatus[@"active"] boolValue];
    BOOL tlsOn = [self.tlsSnoopStatus[@"active"] boolValue];

    // 1. Live Capture Control Deck
    [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"实时采集与监听", @"LIVE CAPTURE & SNOOPING") actionTitle:nil target:nil action:nil]];

    AGCapsuleToggle *capCap = [[AGCapsuleToggle alloc] init];
    [capCap configureTitle:AGL(@"PCAP 抓包", @"PCAP Capture")
                  subtitle:(capOn ? [NSString stringWithFormat:@"%@ pkts · %@", self.captureStatus[@"packets"] ?: @0, AGFormatBytes([self.captureStatus[@"bytes"] unsignedLongLongValue])] : @"bridge100 · 60s")
                    symbol:(capOn ? @"stop.circle.fill" : @"record.circle")
                    active:capOn
               activeColor:[AGTheme accentRose]];
    [capCap addTarget:self action:@selector(toggleCapture) forControlEvents:UIControlEventTouchUpInside];

    AGCapsuleToggle *dnsCap = [[AGCapsuleToggle alloc] init];
    [dnsCap configureTitle:AGL(@"DNS 监听", @"DNS Snooper")
                  subtitle:(dnsOn ? AGL(@"监听中 (UDP/53)", @"Active :53") : AGL(@"按需开启", @"Standby"))
                    symbol:@"waveform.path.ecg"
                    active:dnsOn
               activeColor:[AGTheme accentEmerald]];
    [dnsCap addTarget:self action:@selector(toggleDnsSnoop) forControlEvents:UIControlEventTouchUpInside];

    AGCapsuleToggle *tlsCap = [[AGCapsuleToggle alloc] init];
    [tlsCap configureTitle:AGL(@"TLS SNI 监听", @"TLS SNI")
                  subtitle:(tlsOn ? AGL(@"解析 ClientHello", @"Active SNI") : AGL(@"DoH/DoT 透视", @"Standby"))
                    symbol:@"lock.doc.fill"
                    active:tlsOn
               activeColor:[AGTheme accentViolet]];
    [tlsCap addTarget:self action:@selector(toggleTlsSnoop) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *snoopRow = [[UIStackView alloc] initWithArrangedSubviews:@[dnsCap, tlsCap]];
    snoopRow.axis = UILayoutConstraintAxisHorizontal; snoopRow.distribution = UIStackViewDistributionFillEqually; snoopRow.spacing = 10;

    AGCardView *deckCard = [[AGCardView alloc] init];
    UIStackView *deckStack = [[UIStackView alloc] initWithArrangedSubviews:@[capCap, snoopRow]];
    deckStack.translatesAutoresizingMaskIntoConstraints = NO;
    deckStack.axis = UILayoutConstraintAxisVertical;
    deckStack.spacing = 10;
    [deckCard addSubview:deckStack];
    [NSLayoutConstraint activateConstraints:@[
        [deckStack.topAnchor constraintEqualToAnchor:deckCard.topAnchor constant:12],
        [deckStack.leadingAnchor constraintEqualToAnchor:deckCard.leadingAnchor constant:12],
        [deckStack.trailingAnchor constraintEqualToAnchor:deckCard.trailingAnchor constant:-12],
        [deckStack.bottomAnchor constraintEqualToAnchor:deckCard.bottomAnchor constant:-12],
    ]];
    [self.stack addArrangedSubview:deckCard];

    // Live Stream Entry Card
    AGCardView *streamCard = [[AGCardView alloc] init];
    UIStackView *sList = [[UIStackView alloc] init];
    sList.translatesAutoresizingMaskIntoConstraints = NO;
    sList.axis = UILayoutConstraintAxisVertical;
    [streamCard addSubview:sList];
    [NSLayoutConstraint activateConstraints:@[
        [sList.topAnchor constraintEqualToAnchor:streamCard.topAnchor constant:4],
        [sList.leadingAnchor constraintEqualToAnchor:streamCard.leadingAnchor],
        [sList.trailingAnchor constraintEqualToAnchor:streamCard.trailingAnchor],
        [sList.bottomAnchor constraintEqualToAnchor:streamCard.bottomAnchor constant:-4],
    ]];
    AGProRow *rDns = [AGProRow rowWithTitle:AGL(@"实时 DNS 查询流", @"Live DNS Query Stream") subtitle:@"BPF UDP/53 Ring Buffer" symbol:@"list.bullet.rectangle" symbolColor:[AGTheme accentEmerald] value:nil showChevron:YES showDivider:YES];
    [rDns addTarget:self action:@selector(openDnsLogs) forControlEvents:UIControlEventTouchUpInside];
    AGProRow *rTls = [AGProRow rowWithTitle:AGL(@"实时 TLS SNI 流", @"Live TLS SNI Stream") subtitle:@"ClientHello SNI Inspector" symbol:@"doc.text.magnifyingglass" symbolColor:[AGTheme accentViolet] value:nil showChevron:YES showDivider:YES];
    [rTls addTarget:self action:@selector(openTlsLogs) forControlEvents:UIControlEventTouchUpInside];
    AGProRow *rSess = [AGProRow rowWithTitle:AGL(@"活跃连接 / NAT 状态表", @"Active PF NAT Sessions") subtitle:@"XNU /dev/pf DIOCGETSTATES" symbol:@"arrow.left.arrow.right.circle.fill" symbolColor:[AGTheme accentBlue] value:nil showChevron:YES showDivider:NO];
    [rSess addTarget:self action:@selector(openSessions) forControlEvents:UIControlEventTouchUpInside];
    [sList addArrangedSubview:rDns];
    [sList addArrangedSubview:rTls];
    [sList addArrangedSubview:rSess];
    [self.stack addArrangedSubview:streamCard];

    // 2. Interception Rules
    [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"流量拦截与转发规则", @"INTERCEPTION & NAT RULES") actionTitle:nil target:nil action:nil]];
    AGCardView *ruleCard = [[AGCardView alloc] init];
    UIStackView *rList = [[UIStackView alloc] init];
    rList.translatesAutoresizingMaskIntoConstraints = NO;
    rList.axis = UILayoutConstraintAxisVertical;
    [ruleCard addSubview:rList];
    [NSLayoutConstraint activateConstraints:@[
        [rList.topAnchor constraintEqualToAnchor:ruleCard.topAnchor constant:4],
        [rList.leadingAnchor constraintEqualToAnchor:ruleCard.leadingAnchor],
        [rList.trailingAnchor constraintEqualToAnchor:ruleCard.trailingAnchor],
        [rList.bottomAnchor constraintEqualToAnchor:ruleCard.bottomAnchor constant:-4],
    ]];
    BOOL mitmOn = [self.cfg[@"redirect"][@"enabled"] boolValue];
    NSArray *mitmRules = self.cfg[@"redirect"][@"rules"] ?: @[];
    AGProRow *mRow = [AGProRow rowWithTitle:AGL(@"MITM 透明转发 (PF rdr)", @"MITM Transparent Redirect") subtitle:@"TCP 80 / 443 -> Proxy" symbol:@"arrow.triangle.branch" symbolColor:[AGTheme accentAmber] value:(mitmOn && mitmRules.count ? [NSString stringWithFormat:@"%lu rules", (unsigned long)mitmRules.count] : AGL(@"关闭", @"Off")) showChevron:YES showDivider:YES];
    [mRow addTarget:self action:@selector(promptMitmRule) forControlEvents:UIControlEventTouchUpInside];

    BOOL dnsOvOn = [self.cfg[@"dns_override"][@"enabled"] boolValue];
    NSString *dnsSrv = self.cfg[@"dns_override"][@"server"] ?: @"";
    AGProRow *dRow = [AGProRow rowWithTitle:AGL(@"强制 DNS 重定向", @"DNS Override (:53)") subtitle:@"PF rdr on bridge100" symbol:@"server.rack" symbolColor:[AGTheme accentCyan] value:(dnsOvOn && dnsSrv.length ? dnsSrv : AGL(@"关闭", @"Off")) showChevron:YES showDivider:YES];
    [dRow addTarget:self action:@selector(promptDnsOverride) forControlEvents:UIControlEventTouchUpInside];

    NSArray *fwds = self.cfg[@"port_forwards"] ?: @[];
    AGProRow *fRow = [AGProRow rowWithTitle:AGL(@"静态端口映射 (DNAT)", @"Static Port Forwards") subtitle:@"External -> LAN Client" symbol:@"arrow.uturn.forward.circle" symbolColor:[AGTheme accentEmerald] value:(fwds.count ? [NSString stringWithFormat:@"%lu", (unsigned long)fwds.count] : @"0") showChevron:YES showDivider:NO];
    [fRow addTarget:self action:@selector(promptPortForward) forControlEvents:UIControlEventTouchUpInside];

    [rList addArrangedSubview:mRow];
    [rList addArrangedSubview:dRow];
    [rList addArrangedSubview:fRow];
    [self.stack addArrangedSubview:ruleCard];

    // 3. PCAP Files
    [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:[NSString stringWithFormat:AGL(@"PCAP 抓包档案 (%lu)", @"PCAP ARCHIVE (%lu)"), (unsigned long)self.pcapFiles.count] actionTitle:nil target:nil action:nil]];
    AGCardView *fCard = [[AGCardView alloc] init];
    UIStackView *fList = [[UIStackView alloc] init];
    fList.translatesAutoresizingMaskIntoConstraints = NO;
    fList.axis = UILayoutConstraintAxisVertical;
    [fCard addSubview:fList];
    [NSLayoutConstraint activateConstraints:@[
        [fList.topAnchor constraintEqualToAnchor:fCard.topAnchor constant:4],
        [fList.leadingAnchor constraintEqualToAnchor:fCard.leadingAnchor],
        [fList.trailingAnchor constraintEqualToAnchor:fCard.trailingAnchor],
        [fList.bottomAnchor constraintEqualToAnchor:fCard.bottomAnchor constant:-4],
    ]];
    if (self.pcapFiles.count == 0) {
        UILabel *e = [[UILabel alloc] init];
        e.translatesAutoresizingMaskIntoConstraints = NO;
        e.text = AGL(@"暂无抓包文件", @"No saved PCAP files");
        e.font = [AGTheme fontBody:13.5 weight:UIFontWeightMedium];
        e.textColor = [AGTheme textTertiary];
        UIView *w = [[UIView alloc] init];
        [w addSubview:e];
        [NSLayoutConstraint activateConstraints:@[
            [e.topAnchor constraintEqualToAnchor:w.topAnchor constant:20],
            [e.bottomAnchor constraintEqualToAnchor:w.bottomAnchor constant:-20],
            [e.centerXAnchor constraintEqualToAnchor:w.centerXAnchor],
        ]];
        [fList addArrangedSubview:w];
    } else {
        for (NSUInteger i = 0; i < self.pcapFiles.count; i++) {
            NSDictionary *f = self.pcapFiles[i];
            AGProRow *fr = [AGProRow rowWithTitle:([f[@"path"] lastPathComponent] ?: @"capture.pcap")
                                         subtitle:AGFormatBytes([f[@"size"] unsignedLongLongValue])
                                           symbol:@"doc.zipper"
                                      symbolColor:[AGTheme accentBlue]
                                            value:AGL(@"操作", @"Share")
                                      showChevron:YES
                                      showDivider:(i + 1 < self.pcapFiles.count)];
            fr.titleLabel.font = [AGTheme fontMono:13.0 weight:UIFontWeightMedium];
            fr.tag = (NSInteger)i;
            [fr addTarget:self action:@selector(pcapFileTapped:) forControlEvents:UIControlEventTouchUpInside];
            [fList addArrangedSubview:fr];
        }
    }
    [self.stack addArrangedSubview:fCard];
}

#pragma mark - Actions

- (void)toggleCapture {
    [AGTheme hapticMedium];
    BOOL on = [self.captureStatus[@"active"] boolValue];
    AGRpcAsync(on ? @"capture.stop" : @"capture.start", on ? @{} : @{ @"interface": @"bridge100", @"timeout_sec": @60 }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        [AGTheme showToast:(err ?: (on ? AGL(@"抓包已停止", @"Capture stopped") : AGL(@"抓包已启动", @"Capture started"))) inView:self.view isError:(err != nil)];
        [self reloadAll];
    });
}

- (void)toggleDnsSnoop {
    [AGTheme hapticMedium];
    BOOL on = [self.dnsSnoopStatus[@"active"] boolValue];
    AGRpcAsync(on ? @"dns_snoop.stop" : @"dns_snoop.start", on ? @{} : @{ @"interface": @"bridge100", @"timeout_sec": @300 }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        if (err) [AGTheme showToast:err inView:self.view isError:YES];
        [self reloadAll];
    });
}

- (void)toggleTlsSnoop {
    [AGTheme hapticMedium];
    BOOL on = [self.tlsSnoopStatus[@"active"] boolValue];
    AGRpcAsync(on ? @"tls_snoop.stop" : @"tls_snoop.start", on ? @{} : @{ @"interface": @"bridge100", @"timeout_sec": @300 }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        if (err) [AGTheme showToast:err inView:self.view isError:YES];
        [self reloadAll];
    });
}

- (void)openDnsLogs  { [self.navigationController pushViewController:[[AGSnoopStreamController alloc] initWithMode:@"dns"] animated:YES]; }
- (void)openTlsLogs  { [self.navigationController pushViewController:[[AGSnoopStreamController alloc] initWithMode:@"tls"] animated:YES]; }
- (void)openSessions { [self.navigationController pushViewController:[[AGSessionsController alloc] init] animated:YES]; }

- (void)pcapFileTapped:(AGProRow *)sender {
    if (sender.tag < 0 || sender.tag >= (NSInteger)self.pcapFiles.count) return;
    NSString *path = self.pcapFiles[(NSUInteger)sender.tag][@"path"] ?: @"";
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:[path lastPathComponent] message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:AGL(@"隔空投送 / 分享", @"Share / AirDrop") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        UIActivityViewController *avc = [[UIActivityViewController alloc] initWithActivityItems:@[[NSURL fileURLWithPath:path]] applicationActivities:nil];
        [self presentViewController:avc animated:YES completion:nil];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:AGL(@"删除文件", @"Delete File") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        AGRpcAsync(@"capture.delete", @{ @"path": path }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadAll]; });
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)promptMitmRule {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"MITM 透明转发", @"MITM Redirect") message:@"TCP 80, 443 -> Proxy" preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = AGL(@"客户端 IP (留空=全部)", @"Client IP (empty=all)"); }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = AGL(@"目标主机 IP", @"Target host IP"); }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.text = @"8888"; tf.keyboardType = UIKeyboardTypeNumberPad; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"清空规则", @"Clear All") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        AGRpcAsync(@"redirect.clear", @{}, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadAll]; });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"应用", @"Apply") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        if (ac.textFields[1].text.length == 0) return;
        NSDictionary *rule = @{ @"client_ip": ac.textFields[0].text ?: @"", @"proto": @"tcp", @"dst_ports": @[@80, @443], @"target_host": ac.textFields[1].text, @"target_port": @([ac.textFields[2].text integerValue] ?: 8888) };
        AGRpcAsync(@"redirect.set", @{ @"rules": @[rule] }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadAll]; });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptDnsOverride {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"强制 DNS 重定向", @"DNS Override") message:@"bridge100 :53" preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.text = self.cfg[@"dns_override"][@"server"] ?: @"223.5.5.5"; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"关闭", @"Clear") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        AGRpcAsync(@"dns_override.clear", @{}, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadAll]; });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"应用", @"Apply") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        if (ac.textFields.firstObject.text.length == 0) return;
        AGRpcAsync(@"dns_override.set", @{ @"server": ac.textFields.firstObject.text, @"port": @53 }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadAll]; });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptPortForward {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"静态端口映射 (DNAT)", @"Port Forward (DNAT)") message:nil preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = AGL(@"外部端口 (8080)", @"Listen port (8080)"); tf.keyboardType = UIKeyboardTypeNumberPad; }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = AGL(@"目标 IP (172.20.10.2)", @"Target IP"); }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = AGL(@"目标端口 (80)", @"Target port (80)"); tf.keyboardType = UIKeyboardTypeNumberPad; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"清空", @"Clear All") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        AGRpcAsync(@"forward.clear", @{}, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadAll]; });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"添加", @"Add") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSInteger lp = [ac.textFields[0].text integerValue], tp = [ac.textFields[2].text integerValue];
        NSString *ip = ac.textFields[1].text ?: @"";
        if (lp <= 0 || tp <= 0 || ip.length == 0) return;
        NSMutableArray *rules = [NSMutableArray arrayWithArray:(self.cfg[@"port_forwards"] ?: @[])];
        [rules addObject:@{ @"in_iface": @"en0", @"listen_port": @(lp), @"target_ip": ip, @"target_port": @(tp), @"proto": @"tcp" }];
        AGRpcAsync(@"forward.set", @{ @"rules": rules }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) { [self reloadAll]; });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end
