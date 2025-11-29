#import "AGToolsViewController.h"
#import "AGAdapterHelper.h"
#import "AGAppDataStore.h"
#import "AGAppTheme.h"
#import "AGPaths.h"
#import "AGRpcClient.h"
#import "AGVisualWidgets.h"

#pragma mark - Interactive In-Sheet Diagnostic Workbench

@interface AGToolSheetController : UIViewController
@property (nonatomic, strong) UIStackView *topControlsStack;
@property (nonatomic, strong) UIStackView *resultsStack;
@property (nonatomic, copy, nullable) NSString *copyableSummary;
- (instancetype)initWithTitle:(NSString *)title;
- (void)showLoading:(NSString *)message;
- (void)clearResults;
@end

@implementation AGToolSheetController

- (instancetype)initWithTitle:(NSString *)title {
    self = [super init];
    if (self) { self.title = title; }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [AGTheme canvasColor];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose target:self action:@selector(dismissSelf)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:AGProSymbol(@"doc.on.doc", 15, UIImageSymbolWeightMedium, [AGTheme accentBlue])
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(copySummary)];

    UIScrollView *sv = [[UIScrollView alloc] init];
    sv.translatesAutoresizingMaskIntoConstraints = NO;
    sv.alwaysBounceVertical = YES;
    sv.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self.view addSubview:sv];

    UIStackView *root = [[UIStackView alloc] init];
    root.translatesAutoresizingMaskIntoConstraints = NO;
    root.axis = UILayoutConstraintAxisVertical;
    root.spacing = 14;
    [sv addSubview:root];

    self.topControlsStack = [[UIStackView alloc] init];
    self.topControlsStack.axis = UILayoutConstraintAxisVertical;
    self.topControlsStack.spacing = 10;

    self.resultsStack = [[UIStackView alloc] init];
    self.resultsStack.axis = UILayoutConstraintAxisVertical;
    self.resultsStack.spacing = 14;

    [root addArrangedSubview:self.topControlsStack];
    [root addArrangedSubview:self.resultsStack];

    [NSLayoutConstraint activateConstraints:@[
        [sv.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [sv.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [sv.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [sv.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [root.topAnchor constraintEqualToAnchor:sv.contentLayoutGuide.topAnchor constant:14],
        [root.leadingAnchor constraintEqualToAnchor:sv.frameLayoutGuide.leadingAnchor constant:16],
        [root.trailingAnchor constraintEqualToAnchor:sv.frameLayoutGuide.trailingAnchor constant:-16],
        [root.bottomAnchor constraintEqualToAnchor:sv.contentLayoutGuide.bottomAnchor constant:-28],
    ]];
}

- (void)clearResults {
    for (UIView *v in self.resultsStack.arrangedSubviews) {
        [self.resultsStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
}

- (void)showLoading:(NSString *)message {
    [self clearResults];
    UIActivityIndicatorView *sp = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    sp.translatesAutoresizingMaskIntoConstraints = NO;
    [sp startAnimating];
    UILabel *lbl = [[UILabel alloc] init];
    lbl.translatesAutoresizingMaskIntoConstraints = NO;
    lbl.text = message;
    lbl.font = [AGTheme fontBody:14.0 weight:UIFontWeightMedium];
    lbl.textColor = [AGTheme textSecondary];
    UIView *box = [[UIView alloc] init];
    [box addSubview:sp]; [box addSubview:lbl];
    [NSLayoutConstraint activateConstraints:@[
        [sp.topAnchor constraintEqualToAnchor:box.topAnchor constant:34],
        [sp.centerXAnchor constraintEqualToAnchor:box.centerXAnchor],
        [lbl.topAnchor constraintEqualToAnchor:sp.bottomAnchor constant:12],
        [lbl.centerXAnchor constraintEqualToAnchor:box.centerXAnchor],
        [lbl.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-18],
    ]];
    [self.resultsStack addArrangedSubview:box];
}

- (void)copySummary {
    if (self.copyableSummary.length) {
        [AGTheme hapticLight];
        [UIPasteboard generalPasteboard].string = self.copyableSummary;
        [AGTheme showToast:AGL(@"已复制诊断结果", @"Result copied") inView:self.view isError:NO];
    }
}

- (void)dismissSelf { [self dismissViewControllerAnimated:YES completion:nil]; }

@end

#pragma mark - Interactive Host Runner Sheet (Ping / Traceroute / Port Scan / Route Get)

@interface AGHostWorkbenchController : AGToolSheetController
@property (nonatomic, copy) NSString *toolKind; // @"ping", @"trace", @"ports", @"route"
@property (nonatomic, copy) NSString *initialHost;
@property (nonatomic, strong) UITextField *hostField;
@property (nonatomic, strong) UITextField *extraField;
@property (nonatomic, strong) UIButton *runBtn;
@end

@implementation AGHostWorkbenchController

- (void)viewDidLoad {
    [super viewDidLoad];

    AGCardView *inputCard = [[AGCardView alloc] init];
    UIStackView *inner = [[UIStackView alloc] init];
    inner.translatesAutoresizingMaskIntoConstraints = NO;
    inner.axis = UILayoutConstraintAxisVertical;
    inner.spacing = 10;
    [inputCard addSubview:inner];
    [NSLayoutConstraint activateConstraints:@[
        [inner.topAnchor constraintEqualToAnchor:inputCard.topAnchor constant:12],
        [inner.leadingAnchor constraintEqualToAnchor:inputCard.leadingAnchor constant:12],
        [inner.trailingAnchor constraintEqualToAnchor:inputCard.trailingAnchor constant:-12],
        [inner.bottomAnchor constraintEqualToAnchor:inputCard.bottomAnchor constant:-12],
    ]];

    UIStackView *row = [[UIStackView alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 8;

    self.hostField = [[UITextField alloc] init];
    self.hostField.backgroundColor = [AGTheme elevatedCardColor];
    self.hostField.layer.cornerRadius = 11.0;
    self.hostField.font = [AGTheme fontMono:14.0 weight:UIFontWeightMedium];
    self.hostField.textColor = [AGTheme textPrimary];
    self.hostField.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 1)];
    self.hostField.leftViewMode = UITextFieldViewModeAlways;
    self.hostField.clearButtonMode = UITextFieldViewModeWhileEditing;
    self.hostField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.hostField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.hostField.placeholder = [self.toolKind isEqualToString:@"ports"] ? @"192.168.2.1" : @"223.5.5.5 / 1.1.1.1";
    self.hostField.text = self.initialHost.length ? self.initialHost : ([self.toolKind isEqualToString:@"ports"] ? @"192.168.2.1" : @"223.5.5.5");
    [self.hostField.heightAnchor constraintEqualToConstant:40].active = YES;

    UIButtonConfiguration *rcfg = [UIButtonConfiguration filledButtonConfiguration];
    rcfg.cornerStyle = UIButtonConfigurationCornerStyleMedium;
    rcfg.baseBackgroundColor = [AGTheme accentBlue];
    rcfg.attributedTitle = [[NSAttributedString alloc] initWithString:AGL(@"运行", @"Run") attributes:@{
        NSFontAttributeName: [AGTheme fontRounded:14.0 weight:UIFontWeightBold],
        NSForegroundColorAttributeName: [UIColor whiteColor],
    }];
    self.runBtn = [UIButton buttonWithConfiguration:rcfg primaryAction:nil];
    [self.runBtn.widthAnchor constraintEqualToConstant:72].active = YES;
    [self.runBtn addTarget:self action:@selector(executeTool) forControlEvents:UIControlEventTouchUpInside];

    [row addArrangedSubview:self.hostField];
    [row addArrangedSubview:self.runBtn];
    [inner addArrangedSubview:row];

    if ([self.toolKind isEqualToString:@"ping"] || [self.toolKind isEqualToString:@"ports"]) {
        self.extraField = [[UITextField alloc] init];
        self.extraField.backgroundColor = [AGTheme elevatedCardColor];
        self.extraField.layer.cornerRadius = 10.0;
        self.extraField.font = [AGTheme fontMono:12.5 weight:UIFontWeightRegular];
        self.extraField.textColor = [AGTheme textPrimary];
        self.extraField.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 1)];
        self.extraField.leftViewMode = UITextFieldViewModeAlways;
        self.extraField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        self.extraField.placeholder = [self.toolKind isEqualToString:@"ports"]
            ? AGL(@"端口列表 (留空=常用24端口，如 22,80,443,8000-8010)", @"Ports (empty=common 24, e.g. 22,80,443)")
            : AGL(@"指定出口接口 (留空=默认，如 en0 / pdp_ip0 / utun4)", @"Bind interface (optional, e.g. en0 / pdp_ip0)");
        [self.extraField.heightAnchor constraintEqualToConstant:36].active = YES;
        [inner addArrangedSubview:self.extraField];
    }

    // Quick Preset Chips
    NSArray<NSString *> *presets = [self.toolKind isEqualToString:@"ports"]
        ? @[@"192.168.2.1", @"172.20.10.1", @"127.0.0.1"]
        : @[@"223.5.5.5", @"1.1.1.1", @"8.8.8.8", @"114.114.114.114"];
    UIStackView *chips = [[UIStackView alloc] init];
    chips.axis = UILayoutConstraintAxisHorizontal;
    chips.spacing = 6;
    chips.distribution = UIStackViewDistributionFillProportionally;
    for (NSString *p in presets) {
        UIButtonConfiguration *cc = [UIButtonConfiguration plainButtonConfiguration];
        cc.contentInsets = NSDirectionalEdgeInsetsMake(4, 8, 4, 8);
        cc.attributedTitle = [[NSAttributedString alloc] initWithString:p attributes:@{
            NSFontAttributeName: [AGTheme fontMono:11.0 weight:UIFontWeightMedium],
            NSForegroundColorAttributeName: [AGTheme accentBlue],
        }];
        cc.background.backgroundColor = [[AGTheme accentBlue] colorWithAlphaComponent:0.10];
        cc.background.cornerRadius = 8.0;
        UIButton *cb = [UIButton buttonWithConfiguration:cc primaryAction:nil];
        cb.accessibilityValue = p;
        [cb addTarget:self action:@selector(presetTapped:) forControlEvents:UIControlEventTouchUpInside];
        [chips addArrangedSubview:cb];
    }
    [inner addArrangedSubview:chips];

    [self.topControlsStack addArrangedSubview:inputCard];

    if (self.initialHost.length > 0) {
        [self executeTool];
    }
}

- (void)presetTapped:(UIButton *)sender {
    [AGTheme hapticLight];
    self.hostField.text = sender.accessibilityValue;
    [self executeTool];
}

- (void)executeTool {
    [self.view endEditing:YES];
    NSString *host = [self.hostField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (host.length == 0) return;
    [AGTheme hapticLight];

    if ([self.toolKind isEqualToString:@"ping"]) {
        NSMutableDictionary *p = [@{ @"host": host, @"count": @4 } mutableCopy];
        if (self.extraField.text.length) p[@"interface"] = self.extraField.text;
        [self showLoading:[NSString stringWithFormat:@"Pinging %@ (4 packets)…", host]];
        AGRpcAsync(@"network.ping", p, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            [self clearResults];
            if (err) { [AGTheme showToast:err inView:self.view isError:YES]; return; }
            self.copyableSummary = [NSString stringWithFormat:@"Ping %@: avg=%@ms min=%@ms max=%@ms jitter=%@ms loss=%@%%", host, r[@"avg_ms"], r[@"min_ms"], r[@"max_ms"], r[@"jitter_ms"], r[@"loss_pct"]];
            AGMetricTile *m1 = [[AGMetricTile alloc] init]; [m1 configureEyebrow:@"AVG RTT" value:[NSString stringWithFormat:@"%@ ms", r[@"avg_ms"] ?: @"--"] subtitle:[NSString stringWithFormat:@"Min %@", r[@"min_ms"] ?: @"--"] accent:[AGTheme accentBlue]];
            AGMetricTile *m2 = [[AGMetricTile alloc] init]; [m2 configureEyebrow:@"JITTER" value:[NSString stringWithFormat:@"%@ ms", r[@"jitter_ms"] ?: @"--"] subtitle:[NSString stringWithFormat:@"Max %@", r[@"max_ms"] ?: @"--"] accent:[AGTheme accentCyan]];
            AGMetricTile *m3 = [[AGMetricTile alloc] init];
            double loss = [r[@"loss_pct"] doubleValue];
            [m3 configureEyebrow:@"LOSS" value:[NSString stringWithFormat:@"%.0f%%", loss] subtitle:[NSString stringWithFormat:@"%@/%@", r[@"received"] ?: @0, r[@"sent"] ?: @0] accent:(loss > 0 ? [AGTheme accentRose] : [AGTheme accentEmerald])];
            UIStackView *kpi = [[UIStackView alloc] initWithArrangedSubviews:@[m1, m2, m3]];
            kpi.axis = UILayoutConstraintAxisHorizontal; kpi.distribution = UIStackViewDistributionFillEqually; kpi.spacing = 8;
            [self.resultsStack addArrangedSubview:kpi];
        });
    } else if ([self.toolKind isEqualToString:@"trace"]) {
        [self showLoading:[NSString stringWithFormat:@"Tracing route to %@…", host]];
        AGRpcAsync(@"network.traceroute", @{ @"host": host, @"max_hops": @15 }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            [self clearResults];
            if (err) { [AGTheme showToast:err inView:self.view isError:YES]; return; }
            NSArray *hops = [r[@"hops"] isKindOfClass:[NSArray class]] ? r[@"hops"] : @[];
            double maxRtt = 30.0;
            for (NSDictionary *h in hops) if (![h[@"timeout"] boolValue]) maxRtt = MAX(maxRtt, [h[@"rtt_ms"] doubleValue]);
            AGCardView *card = [[AGCardView alloc] init];
            UIStackView *v = [[UIStackView alloc] init];
            v.translatesAutoresizingMaskIntoConstraints = NO; v.axis = UILayoutConstraintAxisVertical; v.spacing = 12;
            [card addSubview:v];
            [NSLayoutConstraint activateConstraints:@[
                [v.topAnchor constraintEqualToAnchor:card.topAnchor constant:14],
                [v.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
                [v.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
                [v.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-14],
            ]];
            NSMutableString *copy = [NSMutableString string];
            for (NSDictionary *h in hops) {
                BOOL to = [h[@"timeout"] boolValue];
                double rtt = [h[@"rtt_ms"] doubleValue];
                NSString *lbl = [NSString stringWithFormat:@"#%@  %@", h[@"hop"], to ? @"*" : (h[@"ip"] ?: @"--")];
                NSString *val = to ? @"timeout" : [NSString stringWithFormat:@"%.1f ms", rtt];
                AGSignalBarView *bar = [[AGSignalBarView alloc] init];
                [bar configureLabel:lbl valueText:val progress:(to ? 0.03 : MAX(0.08, rtt / maxRtt)) color:(to ? [AGTheme textTertiary] : [AGTheme accentViolet])];
                [v addArrangedSubview:bar];
                [copy appendFormat:@"%@  %@\n", lbl, val];
            }
            self.copyableSummary = copy;
            [self.resultsStack addArrangedSubview:card];
        });
    } else if ([self.toolKind isEqualToString:@"ports"]) {
        NSMutableDictionary *p = [@{ @"host": host, @"timeout_ms": @800 } mutableCopy];
        if (self.extraField.text.length) p[@"ports"] = self.extraField.text;
        [self showLoading:[NSString stringWithFormat:@"Scanning TCP ports on %@…", host]];
        AGRpcAsync(@"lan.ports", p, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            [self clearResults];
            if (err) { [AGTheme showToast:err inView:self.view isError:YES]; return; }
            NSArray *open = [r[@"open_ports"] isKindOfClass:[NSArray class]] ? r[@"open_ports"] : @[];
            AGMetricTile *m1 = [[AGMetricTile alloc] init]; [m1 configureEyebrow:@"OPEN" value:[NSString stringWithFormat:@"%lu", (unsigned long)open.count] subtitle:host accent:[AGTheme accentEmerald]];
            AGMetricTile *m2 = [[AGMetricTile alloc] init]; [m2 configureEyebrow:@"SCANNED" value:[NSString stringWithFormat:@"%@", r[@"scanned_count"] ?: @0] subtitle:[NSString stringWithFormat:@"%@ ms", r[@"duration_ms"] ?: @"--"] accent:[AGTheme accentBlue]];
            UIStackView *kpi = [[UIStackView alloc] initWithArrangedSubviews:@[m1, m2]];
            kpi.axis = UILayoutConstraintAxisHorizontal; kpi.distribution = UIStackViewDistributionFillEqually; kpi.spacing = 10;
            [self.resultsStack addArrangedSubview:kpi];

            AGCardView *card = [[AGCardView alloc] init];
            UIStackView *list = [[UIStackView alloc] init];
            list.translatesAutoresizingMaskIntoConstraints = NO; list.axis = UILayoutConstraintAxisVertical;
            [card addSubview:list];
            [NSLayoutConstraint activateConstraints:@[
                [list.topAnchor constraintEqualToAnchor:card.topAnchor constant:4],
                [list.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
                [list.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
                [list.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-4],
            ]];
            NSMutableString *copy = [NSMutableString string];
            if (open.count == 0) {
                [list addArrangedSubview:[AGProRow rowWithTitle:AGL(@"未发现开放端口", @"No open ports") subtitle:nil symbol:nil symbolColor:nil value:nil showChevron:NO showDivider:NO]];
            } else {
                for (NSUInteger i = 0; i < open.count; i++) {
                    NSDictionary *op = open[i];
                    NSString *t = [NSString stringWithFormat:@"%@/tcp", op[@"port"]];
                    [list addArrangedSubview:[AGProRow rowWithTitle:t subtitle:(op[@"service"] ?: @"") symbol:@"door.left.hand.open" symbolColor:[AGTheme accentEmerald] value:[NSString stringWithFormat:@"%@ ms", op[@"rtt_ms"] ?: @"--"] showChevron:NO showDivider:(i + 1 < open.count)]];
                    [copy appendFormat:@"%@ %@\n", t, op[@"service"] ?: @""];
                }
            }
            self.copyableSummary = copy;
            [self.resultsStack addArrangedSubview:card];
        });
    } else if ([self.toolKind isEqualToString:@"route"]) {
        [self showLoading:[NSString stringWithFormat:@"route get %@…", host]];
        AGRpcAsync(@"network.route_get", @{ @"dst": host }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            [self clearResults];
            if (err) { [AGTheme showToast:err inView:self.view isError:YES]; return; }
            self.copyableSummary = [NSString stringWithFormat:@"%@ -> if=%@ gw=%@ flags=%@", host, r[@"interface"], r[@"gateway"], r[@"flags"]];
            AGCardView *card = [[AGCardView alloc] init];
            UIStackView *list = [[UIStackView alloc] init];
            list.translatesAutoresizingMaskIntoConstraints = NO; list.axis = UILayoutConstraintAxisVertical;
            [card addSubview:list];
            [NSLayoutConstraint activateConstraints:@[
                [list.topAnchor constraintEqualToAnchor:card.topAnchor constant:4],
                [list.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
                [list.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
                [list.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-4],
            ]];
            [list addArrangedSubview:[AGProRow rowWithTitle:AGL(@"出站接口", @"Interface") subtitle:nil symbol:@"network" symbolColor:[AGTheme accentBlue] value:(r[@"interface"] ?: @"--") showChevron:NO showDivider:YES]];
            [list addArrangedSubview:[AGProRow rowWithTitle:AGL(@"下一跳网关", @"Gateway") subtitle:nil symbol:@"arrow.turn.up.right" symbolColor:[AGTheme accentEmerald] value:(r[@"gateway"] ?: @"link") showChevron:NO showDivider:YES]];
            [list addArrangedSubview:[AGProRow rowWithTitle:@"Flags" subtitle:nil symbol:@"flag" symbolColor:[AGTheme accentViolet] value:(r[@"flags"] ?: @"--") showChevron:NO showDivider:NO]];
            [self.resultsStack addArrangedSubview:card];
        });
    }
}

@end

#pragma mark - AGToolsViewController

@interface AGToolsViewController ()
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIRefreshControl *refreshControl;
@property (nonatomic, strong) UIStackView *stack;

@property (nonatomic, strong) NSDictionary *dnsInfo;
@property (nonatomic, strong) NSArray<NSDictionary *> *staticRoutes;
@property (nonatomic, strong) NSArray<NSDictionary *> *staticArp;
@property (nonatomic, strong) NSArray<NSDictionary *> *staticDhcp;
@property (nonatomic, strong) NSArray<NSDictionary *> *routes;
@property (nonatomic, strong) NSArray<NSDictionary *> *neighbors;
@end

@implementation AGToolsViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = AGL(@"工具箱", @"Tools");
    self.view.backgroundColor = [AGTheme canvasColor];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
    self.dnsInfo = @{}; self.staticRoutes = @[]; self.staticArp = @[]; self.staticDhcp = @[]; self.routes = @[]; self.neighbors = @[];

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:AGProSymbol(@"arrow.clockwise", 16, UIImageSymbolWeightMedium, [AGTheme accentBlue])
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(reloadTables)];

    self.scrollView = [[UIScrollView alloc] init];
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.scrollView.alwaysBounceVertical = YES;
    [self.view addSubview:self.scrollView];

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(reloadTables) forControlEvents:UIControlEventValueChanged];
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
    [self reloadTables];
}

- (void)reloadTables {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *dns = AGRpcCall(@"network.dns", @{}, nil)[@"result"];
        NSArray *sr = AGRpcCall(@"route.static.list", @{}, nil)[@"result"][@"routes"];
        NSArray *sa = AGRpcCall(@"arp.static.list", @{}, nil)[@"result"][@"entries"];
        NSArray *sd = AGRpcCall(@"dhcp.static.list", @{}, nil)[@"result"][@"leases"];
        NSArray *rt = AGRpcCall(@"network.routes", @{}, nil)[@"result"][@"routes"];
        NSArray *nb = AGRpcCall(@"network.neighbors", @{}, nil)[@"result"][@"neighbors"];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.dnsInfo = [dns isKindOfClass:[NSDictionary class]] ? dns : @{};
            self.staticRoutes = [sr isKindOfClass:[NSArray class]] ? sr : @[];
            self.staticArp = [sa isKindOfClass:[NSArray class]] ? sa : @[];
            self.staticDhcp = [sd isKindOfClass:[NSArray class]] ? sd : @[];
            self.routes = [rt isKindOfClass:[NSArray class]] ? rt : @[];
            self.neighbors = [nb isKindOfClass:[NSArray class]] ? nb : @[];
            [self.refreshControl endRefreshing];
            [self render];
        });
    });
}

- (AGCardView *)makeToolTile:(NSString *)title sub:(NSString *)sub symbol:(NSString *)sym color:(UIColor *)color action:(SEL)action {
    AGCardView *c = [[AGCardView alloc] init];
    c.interactive = YES;
    [c addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    UIView *badge = [AGTheme makeIconBadge:sym color:color size:34];
    UILabel *t = [[UILabel alloc] init];
    t.translatesAutoresizingMaskIntoConstraints = NO;
    t.text = title; t.font = [AGTheme fontRounded:14.0 weight:UIFontWeightBold]; t.textColor = [AGTheme textPrimary]; t.userInteractionEnabled = NO;
    UILabel *s = [[UILabel alloc] init];
    s.translatesAutoresizingMaskIntoConstraints = NO;
    s.text = sub; s.font = [AGTheme fontBody:11.5 weight:UIFontWeightRegular]; s.textColor = [AGTheme textSecondary]; s.userInteractionEnabled = NO;
    [c addSubview:badge]; [c addSubview:t]; [c addSubview:s];
    [NSLayoutConstraint activateConstraints:@[
        [badge.topAnchor constraintEqualToAnchor:c.topAnchor constant:13],
        [badge.leadingAnchor constraintEqualToAnchor:c.leadingAnchor constant:13],
        [t.topAnchor constraintEqualToAnchor:badge.bottomAnchor constant:10],
        [t.leadingAnchor constraintEqualToAnchor:c.leadingAnchor constant:13],
        [t.trailingAnchor constraintEqualToAnchor:c.trailingAnchor constant:-12],
        [s.topAnchor constraintEqualToAnchor:t.bottomAnchor constant:2],
        [s.leadingAnchor constraintEqualToAnchor:c.leadingAnchor constant:13],
        [s.trailingAnchor constraintEqualToAnchor:c.trailingAnchor constant:-12],
        [s.bottomAnchor constraintEqualToAnchor:c.bottomAnchor constant:-13],
    ]];
    return c;
}

- (void)render {
    for (UIView *v in self.stack.arrangedSubviews) {
        [self.stack removeArrangedSubview:v];
        [v removeFromSuperview];
    }

    // 1. 2x3 Pro Diagnostics Grid
    [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"网络诊断工作台", @"DIAGNOSTIC WORKBENCH") actionTitle:nil target:nil action:nil]];

    AGCardView *t1 = [self makeToolTile:AGL(@"公网出口 & NAT", @"WAN & NAT") sub:@"IP · ASN · STUN" symbol:@"globe" color:[AGTheme accentBlue] action:@selector(runWanEgress)];
    AGCardView *t2 = [self makeToolTile:AGL(@"全出口测速", @"Multi-Probe") sub:AGL(@"并行 RTT 对比", @"Parallel RTT") symbol:@"speedometer" color:[AGTheme accentEmerald] action:@selector(runProbeAll)];
    AGCardView *t3 = [self makeToolTile:@"ICMP Ping" sub:AGL(@"延迟与抖动分析", @"RTT & Jitter") symbol:@"waveform.path" color:[AGTheme accentCyan] action:@selector(openPingWorkbench)];
    AGCardView *t4 = [self makeToolTile:@"Traceroute" sub:AGL(@"逐跳路由追踪", @"Hop Timeline") symbol:@"point.topleft.down.curvedto.point.bottomright.up" color:[AGTheme accentViolet] action:@selector(openTraceWorkbench)];
    AGCardView *t5 = [self makeToolTile:AGL(@"局域网扫描", @"LAN & Ports") sub:AGL(@"存活主机 / TCP 端口", @"Hosts & Ports") symbol:@"magnifyingglass.circle.fill" color:[AGTheme accentBlue] action:@selector(runLanScan)];
    AGCardView *t6 = [self makeToolTile:@"Bonjour" sub:AGL(@"局域网 mDNS 服务", @"mDNS Discovery") symbol:@"dot.radiowaves.right" color:[AGTheme accentEmerald] action:@selector(runBonjourBrowse)];

    for (NSArray *pair in @[@[t1, t2], @[t3, t4], @[t5, t6]]) {
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:pair];
        row.axis = UILayoutConstraintAxisHorizontal; row.distribution = UIStackViewDistributionFillEqually; row.spacing = 12;
        [self.stack addArrangedSubview:row];
    }

    // 2. Kernel & Static Tables
    [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"内核表与网络操作", @"KERNEL TABLES & OPS") actionTitle:nil target:nil action:nil]];
    AGCardView *tblCard = [[AGCardView alloc] init];
    UIStackView *tList = [[UIStackView alloc] init];
    tList.translatesAutoresizingMaskIntoConstraints = NO; tList.axis = UILayoutConstraintAxisVertical;
    [tblCard addSubview:tList];
    [NSLayoutConstraint activateConstraints:@[
        [tList.topAnchor constraintEqualToAnchor:tblCard.topAnchor constant:4],
        [tList.leadingAnchor constraintEqualToAnchor:tblCard.leadingAnchor],
        [tList.trailingAnchor constraintEqualToAnchor:tblCard.trailingAnchor],
        [tList.bottomAnchor constraintEqualToAnchor:tblCard.bottomAnchor constant:-4],
    ]];

    NSArray *dnsSrvs = self.dnsInfo[@"servers"] ?: @[];
    AGProRow *r0 = [AGProRow rowWithTitle:AGL(@"TCP 端口扫描器", @"TCP Port Scanner") subtitle:AGL(@"自定义目标与端口范围", @"Custom target & port range") symbol:@"door.left.hand.open" symbolColor:[AGTheme accentViolet] value:nil showChevron:YES showDivider:YES];
    [r0 addTarget:self action:@selector(openPortWorkbench) forControlEvents:UIControlEventTouchUpInside];

    AGProRow *r1 = [AGProRow rowWithTitle:AGL(@"IPv4 路由表", @"IPv4 Routing Table") subtitle:[NSString stringWithFormat:AGL(@"含 %lu 条静态路由", @"%lu static routes"), (unsigned long)self.staticRoutes.count] symbol:@"map" symbolColor:[AGTheme accentBlue] value:[NSString stringWithFormat:@"%lu", (unsigned long)self.routes.count] showChevron:YES showDivider:YES];
    [r1 addTarget:self action:@selector(showRoutesSheet) forControlEvents:UIControlEventTouchUpInside];

    AGProRow *r2 = [AGProRow rowWithTitle:AGL(@"ARP 邻居表", @"ARP Neighbors") subtitle:[NSString stringWithFormat:AGL(@"含 %lu 条静态 ARP", @"%lu static ARP"), (unsigned long)self.staticArp.count] symbol:@"network" symbolColor:[AGTheme accentCyan] value:[NSString stringWithFormat:@"%lu", (unsigned long)self.neighbors.count] showChevron:YES showDivider:YES];
    [r2 addTarget:self action:@selector(showArpSheet) forControlEvents:UIControlEventTouchUpInside];

    AGProRow *r3 = [AGProRow rowWithTitle:AGL(@"热点静态 DHCP 保留", @"Static DHCP Leases") subtitle:nil symbol:@"pin.fill" symbolColor:[AGTheme accentEmerald] value:[NSString stringWithFormat:@"%lu", (unsigned long)self.staticDhcp.count] showChevron:YES showDivider:YES];
    [r3 addTarget:self action:@selector(showStaticDhcpSheet) forControlEvents:UIControlEventTouchUpInside];

    AGProRow *r4 = [AGProRow rowWithTitle:AGL(@"路由查询 (route get)", @"Route Lookup (route get)") subtitle:AGL(@"查询目标 IP 实际出站路径", @"Inspect kernel route resolution") symbol:@"signpost.right.fill" symbolColor:[AGTheme accentBlue] value:nil showChevron:YES showDivider:YES];
    [r4 addTarget:self action:@selector(openRouteWorkbench) forControlEvents:UIControlEventTouchUpInside];

    AGProRow *r5 = [AGProRow rowWithTitle:AGL(@"刷新系统 DNS 缓存", @"Flush System DNS Cache") subtitle:(dnsSrvs.count ? [dnsSrvs componentsJoinedByString:@", "] : @"--") symbol:@"arrow.triangle.2.circlepath" symbolColor:[AGTheme accentAmber] value:AGL(@"刷新", @"Flush") showChevron:YES showDivider:YES];
    [r5 addTarget:self action:@selector(flushDnsNow) forControlEvents:UIControlEventTouchUpInside];

    AGProRow *r6 = [AGProRow rowWithTitle:AGL(@"Wake-on-LAN / 添加静态路由", @"Wake-on-LAN / Static Route") subtitle:nil symbol:@"plus.circle.fill" symbolColor:[AGTheme accentViolet] value:nil showChevron:YES showDivider:NO];
    [r6 addTarget:self action:@selector(promptAddOrWol) forControlEvents:UIControlEventTouchUpInside];

    [tList addArrangedSubview:r0]; [tList addArrangedSubview:r1]; [tList addArrangedSubview:r2];
    [tList addArrangedSubview:r3]; [tList addArrangedSubview:r4]; [tList addArrangedSubview:r5]; [tList addArrangedSubview:r6];
    [self.stack addArrangedSubview:tblCard];

    // 3. System Card
    [self.stack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"系统", @"SYSTEM") actionTitle:nil target:nil action:nil]];
    AGCardView *sysCard = [[AGCardView alloc] init];
    UIStackView *sList = [[UIStackView alloc] init];
    sList.translatesAutoresizingMaskIntoConstraints = NO; sList.axis = UILayoutConstraintAxisVertical;
    [sysCard addSubview:sList];
    [NSLayoutConstraint activateConstraints:@[
        [sList.topAnchor constraintEqualToAnchor:sysCard.topAnchor constant:4],
        [sList.leadingAnchor constraintEqualToAnchor:sysCard.leadingAnchor],
        [sList.trailingAnchor constraintEqualToAnchor:sysCard.trailingAnchor],
        [sList.bottomAnchor constraintEqualToAnchor:sysCard.bottomAnchor constant:-4],
    ]];
    NSDictionary *ping = [AGAppDataStore shared].daemonPing ?: @{};
    NSString *daemonMeta = ping[@"pid"] ? [NSString stringWithFormat:@"v%@ · PID %@ · %@s", ping[@"version"] ?: @"0.2", ping[@"pid"], ping[@"uptime_sec"] ?: @0] : AGL(@"离线", @"Offline");
    [sList addArrangedSubview:[AGProRow rowWithTitle:@"airgated" subtitle:daemonMeta symbol:@"cpu" symbolColor:([AGAppDataStore shared].daemonReachable ? [AGTheme accentEmerald] : [AGTheme accentRose]) value:([AGAppDataStore shared].daemonReachable ? @"OK" : @"ERR") showChevron:NO showDivider:YES]];

    AGProRow *aboutRow = [AGProRow rowWithTitle:AGL3(@"关于", @"About", @"О приложении") subtitle:@"AirGate" symbol:@"info.circle.fill" symbolColor:[AGTheme accentBlue] value:[NSString stringWithFormat:@"v%s", AG_VERSION] showChevron:YES showDivider:YES];
    [aboutRow addTarget:self action:@selector(showAboutAlert) forControlEvents:UIControlEventTouchUpInside];
    [sList addArrangedSubview:aboutRow];

    AGProRow *resetRow = [AGProRow rowWithTitle:AGL(@"恢复出厂默认并交还系统控制", @"Factory Reset & Release Control") subtitle:nil symbol:@"arrow.counterclockwise.circle.fill" symbolColor:[AGTheme accentRose] value:nil showChevron:YES showDivider:NO];
    resetRow.titleLabel.textColor = [AGTheme accentRose];
    [resetRow addTarget:self action:@selector(confirmFactoryReset) forControlEvents:UIControlEventTouchUpInside];
    [sList addArrangedSubview:resetRow];
    [self.stack addArrangedSubview:sysCard];
}

#pragma mark - Workbench Launchers

- (void)presentHostWorkbench:(NSString *)kind title:(NSString *)title initialHost:(NSString *)host {
    [AGTheme hapticLight];
    AGHostWorkbenchController *vc = [[AGHostWorkbenchController alloc] initWithTitle:title];
    vc.toolKind = kind;
    vc.initialHost = host;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)openPingWorkbench  { [self presentHostWorkbench:@"ping"  title:@"ICMP Ping"  initialHost:nil]; }
- (void)openTraceWorkbench { [self presentHostWorkbench:@"trace" title:@"Traceroute" initialHost:nil]; }
- (void)openPortWorkbench  { [self presentHostWorkbench:@"ports" title:AGL(@"TCP 端口扫描", @"TCP Port Scan") initialHost:nil]; }
- (void)openRouteWorkbench { [self presentHostWorkbench:@"route" title:@"route get"  initialHost:nil]; }

- (AGToolSheetController *)presentSheetWithTitle:(NSString *)title loading:(NSString *)loading {
    AGToolSheetController *vc = [[AGToolSheetController alloc] initWithTitle:title];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:^{
        if (loading.length) [vc showLoading:loading];
    }];
    return vc;
}

- (void)runWanEgress {
    [AGTheme hapticLight];
    AGToolSheetController *vc = [self presentSheetWithTitle:AGL(@"公网出口与 NAT", @"WAN Egress & NAT") loading:AGL(@"正在探测公网 IP 与 STUN NAT…", @"Probing WAN IP & STUN NAT…")];
    AGRpcAsync(@"network.egress", @{}, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        [vc clearResults];
        if (err) { [AGTheme showToast:err inView:vc.view isError:YES]; return; }
        vc.copyableSummary = [NSString stringWithFormat:@"IP: %@\nISP: %@ (%@)\nGeo: %@ %@ %@\nNAT: %@\nRTT: %@ ms",
                              r[@"public_ip"] ?: @"--", r[@"isp"] ?: @"--", r[@"asn"] ?: @"",
                              r[@"country"] ?: @"", r[@"region"] ?: @"", r[@"city"] ?: @"",
                              r[@"nat_type"] ?: @"--", r[@"elapsed_ms"] ?: @"--"];
        AGMetricTile *m1 = [[AGMetricTile alloc] init]; [m1 configureEyebrow:@"PUBLIC IP" value:(r[@"public_ip"] ?: @"--") subtitle:r[@"country"] accent:[AGTheme accentBlue]];
        AGMetricTile *m2 = [[AGMetricTile alloc] init];
        BOOL sym = [[(r[@"nat_type"] ?: @"") lowercaseString] containsString:@"symmetric"];
        [m2 configureEyebrow:@"STUN NAT" value:(r[@"nat_type"] ?: @"--") subtitle:[NSString stringWithFormat:@"%@ ms", r[@"elapsed_ms"] ?: @"--"] accent:(sym ? [AGTheme accentAmber] : [AGTheme accentEmerald])];
        UIStackView *kpi = [[UIStackView alloc] initWithArrangedSubviews:@[m1, m2]];
        kpi.axis = UILayoutConstraintAxisHorizontal; kpi.distribution = UIStackViewDistributionFillEqually; kpi.spacing = 10;
        [vc.resultsStack addArrangedSubview:kpi];

        AGCardView *card = [[AGCardView alloc] init];
        UIStackView *list = [[UIStackView alloc] init];
        list.translatesAutoresizingMaskIntoConstraints = NO; list.axis = UILayoutConstraintAxisVertical;
        [card addSubview:list];
        [NSLayoutConstraint activateConstraints:@[
            [list.topAnchor constraintEqualToAnchor:card.topAnchor constant:4],
            [list.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
            [list.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
            [list.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-4],
        ]];
        NSArray *rows = @[
            @[AGL(@"出口接口", @"Interface"), r[@"interface"] ?: @"default"],
            @[@"ISP", r[@"isp"] ?: @"--"],
            @[@"ASN", r[@"asn"] ?: @"--"],
            @[AGL(@"地理位置", @"Location"), [NSString stringWithFormat:@"%@ %@ %@", r[@"country"] ?: @"", r[@"region"] ?: @"", r[@"city"] ?: @""]],
            @[@"STUN Mapped", [NSString stringWithFormat:@"%@:%@", r[@"stun_mapped_ip"] ?: @"--", r[@"stun_mapped_port"] ?: @"--"]],
        ];
        for (NSUInteger i = 0; i < rows.count; i++) {
            [list addArrangedSubview:[AGProRow rowWithTitle:rows[i][0] subtitle:nil symbol:nil symbolColor:nil value:rows[i][1] showChevron:NO showDivider:(i + 1 < rows.count)]];
        }
        [vc.resultsStack addArrangedSubview:card];
    });
}

- (void)runProbeAll {
    [AGTheme hapticLight];
    AGToolSheetController *vc = [self presentSheetWithTitle:AGL(@"全出口并发测速", @"Multi-Uplink Probe") loading:AGL(@"并发探测所有活跃接口…", @"Probing all active uplinks…")];
    AGRpcAsync(@"network.probe_all", @{ @"host": @"223.5.5.5", @"port": @443 }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        [vc clearResults];
        if (err) { [AGTheme showToast:err inView:vc.view isError:YES]; return; }
        NSArray *results = [r[@"results"] isKindOfClass:[NSArray class]] ? r[@"results"] : @[];
        double maxRtt = 50.0;
        for (NSDictionary *it in results) if ([it[@"reachable"] boolValue]) maxRtt = MAX(maxRtt, [it[@"rtt_ms"] doubleValue]);
        AGCardView *card = [[AGCardView alloc] init];
        UIStackView *v = [[UIStackView alloc] init];
        v.translatesAutoresizingMaskIntoConstraints = NO; v.axis = UILayoutConstraintAxisVertical; v.spacing = 14;
        [card addSubview:v];
        [NSLayoutConstraint activateConstraints:@[
            [v.topAnchor constraintEqualToAnchor:card.topAnchor constant:16],
            [v.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
            [v.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
            [v.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-16],
        ]];
        NSMutableString *copy = [NSMutableString string];
        for (NSDictionary *it in results) {
            BOOL ok = [it[@"reachable"] boolValue];
            double rtt = [it[@"rtt_ms"] doubleValue];
            AGSignalBarView *bar = [[AGSignalBarView alloc] init];
            [bar configureLabel:(it[@"interface"] ?: @"--")
                      valueText:(ok ? [NSString stringWithFormat:@"%.1f ms", rtt] : AGL(@"不可达", @"Failed"))
                       progress:(ok ? MAX(0.08, rtt / maxRtt) : 1.0)
                          color:(ok ? (rtt < 80 ? [AGTheme accentEmerald] : (rtt < 200 ? [AGTheme accentAmber] : [AGTheme accentRose])) : [AGTheme accentRose])];
            [v addArrangedSubview:bar];
            [copy appendFormat:@"%@: %@\n", it[@"interface"] ?: @"", ok ? [NSString stringWithFormat:@"%.1f ms", rtt] : @"FAIL"];
        }
        vc.copyableSummary = copy;
        [vc.resultsStack addArrangedSubview:card];
    });
}

- (void)runLanScan {
    [AGTheme hapticLight];
    AGToolSheetController *vc = [self presentSheetWithTitle:AGL(@"局域网主机扫描", @"LAN Host Scanner") loading:AGL(@"正在扫描 /24 存活主机…", @"Scanning /24 subnet…")];
    AGRpcAsync(@"lan.scan", @{ @"timeout_ms": @1500 }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        [vc clearResults];
        if (err) { [AGTheme showToast:err inView:vc.view isError:YES]; return; }
        NSArray *hosts = [r[@"hosts"] isKindOfClass:[NSArray class]] ? r[@"hosts"] : @[];
        AGMetricTile *m1 = [[AGMetricTile alloc] init]; [m1 configureEyebrow:@"SUBNET" value:(r[@"cidr"] ?: @"--") subtitle:r[@"interface"] accent:[AGTheme accentBlue]];
        AGMetricTile *m2 = [[AGMetricTile alloc] init]; [m2 configureEyebrow:@"ALIVE" value:[NSString stringWithFormat:@"%lu", (unsigned long)hosts.count] subtitle:AGL(@"点主机扫端口", @"Tap host for ports") accent:[AGTheme accentEmerald]];
        UIStackView *kpi = [[UIStackView alloc] initWithArrangedSubviews:@[m1, m2]];
        kpi.axis = UILayoutConstraintAxisHorizontal; kpi.distribution = UIStackViewDistributionFillEqually; kpi.spacing = 10;
        [vc.resultsStack addArrangedSubview:kpi];

        AGCardView *card = [[AGCardView alloc] init];
        UIStackView *list = [[UIStackView alloc] init];
        list.translatesAutoresizingMaskIntoConstraints = NO; list.axis = UILayoutConstraintAxisVertical;
        [card addSubview:list];
        [NSLayoutConstraint activateConstraints:@[
            [list.topAnchor constraintEqualToAnchor:card.topAnchor constant:4],
            [list.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
            [list.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
            [list.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-4],
        ]];
        NSMutableString *copy = [NSMutableString string];
        for (NSUInteger i = 0; i < hosts.count; i++) {
            NSDictionary *h = hosts[i];
            NSString *ip = h[@"ip"] ?: @"";
            NSString *sub = [NSString stringWithFormat:@"%@  %@", h[@"mac"] ?: @"", h[@"hostname"] ?: @""];
            AGProRow *row = [AGProRow rowWithTitle:ip subtitle:sub symbol:@"desktopcomputer" symbolColor:[AGTheme accentBlue] value:AGL(@"扫端口", @"Ports") showChevron:YES showDivider:(i + 1 < hosts.count)];
            row.titleLabel.font = [AGTheme fontMono:14.0 weight:UIFontWeightSemibold];
            row.accessibilityValue = ip;
            [row addTarget:self action:@selector(drillHostPortScan:) forControlEvents:UIControlEventTouchUpInside];
            [list addArrangedSubview:row];
            [copy appendFormat:@"%@ %@\n", ip, sub];
        }
        vc.copyableSummary = copy;
        [vc.resultsStack addArrangedSubview:card];
    });
}

- (void)drillHostPortScan:(AGProRow *)sender {
    NSString *ip = sender.accessibilityValue;
    if (ip.length == 0) return;
    UIViewController *presenter = self.presentedViewController ?: self;
    AGHostWorkbenchController *vc = [[AGHostWorkbenchController alloc] initWithTitle:[NSString stringWithFormat:@"Ports · %@", ip]];
    vc.toolKind = @"ports";
    vc.initialHost = ip;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [presenter presentViewController:nav animated:YES completion:nil];
}

- (void)runBonjourBrowse {
    [AGTheme hapticLight];
    AGToolSheetController *vc = [self presentSheetWithTitle:@"Bonjour / mDNS" loading:AGL(@"正在发现局域网服务…", @"Browsing LAN services…")];
    AGRpcAsync(@"mdns.browse", @{ @"timeout_ms": @1500 }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        [vc clearResults];
        if (err) { [AGTheme showToast:err inView:vc.view isError:YES]; return; }
        NSArray *svcs = [r[@"services"] isKindOfClass:[NSArray class]] ? r[@"services"] : @[];
        AGCardView *card = [[AGCardView alloc] init];
        UIStackView *list = [[UIStackView alloc] init];
        list.translatesAutoresizingMaskIntoConstraints = NO; list.axis = UILayoutConstraintAxisVertical;
        [card addSubview:list];
        [NSLayoutConstraint activateConstraints:@[
            [list.topAnchor constraintEqualToAnchor:card.topAnchor constant:4],
            [list.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
            [list.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
            [list.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-4],
        ]];
        if (svcs.count == 0) {
            [list addArrangedSubview:[AGProRow rowWithTitle:AGL(@"未发现局域网服务", @"No services found") subtitle:nil symbol:nil symbolColor:nil value:nil showChevron:NO showDivider:NO]];
        } else {
            for (NSUInteger i = 0; i < svcs.count; i++) {
                NSDictionary *s = svcs[i];
                [list addArrangedSubview:[AGProRow rowWithTitle:(s[@"name"] ?: @"--") subtitle:[NSString stringWithFormat:@"%@ · %@:%@", s[@"type"] ?: @"", s[@"ipv4"] ?: @"", s[@"port"] ?: @""] symbol:@"dot.radiowaves.right" symbolColor:[AGTheme accentEmerald] value:s[@"interface"] showChevron:NO showDivider:(i + 1 < svcs.count)]];
            }
        }
        [vc.resultsStack addArrangedSubview:card];
    });
}

#pragma mark - Table Sheets & Quick Ops

- (void)showRoutesSheet {
    AGToolSheetController *vc = [self presentSheetWithTitle:AGL(@"IPv4 路由表", @"IPv4 Routes") loading:nil];
    AGCardView *card = [[AGCardView alloc] init];
    UIStackView *list = [[UIStackView alloc] init];
    list.translatesAutoresizingMaskIntoConstraints = NO; list.axis = UILayoutConstraintAxisVertical;
    [card addSubview:list];
    [NSLayoutConstraint activateConstraints:@[
        [list.topAnchor constraintEqualToAnchor:card.topAnchor constant:4],
        [list.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
        [list.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
        [list.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-4],
    ]];
    NSUInteger lim = MIN(self.routes.count, (NSUInteger)60);
    for (NSUInteger i = 0; i < lim; i++) {
        NSDictionary *r = self.routes[i];
        AGProRow *row = [AGProRow rowWithTitle:(r[@"dst"] ?: @"--") subtitle:[NSString stringWithFormat:@"via %@", r[@"gateway"] ?: @"link"] symbol:nil symbolColor:nil value:r[@"interface"] showChevron:NO showDivider:(i + 1 < lim)];
        row.titleLabel.font = [AGTheme fontMono:13.0 weight:UIFontWeightSemibold];
        [list addArrangedSubview:row];
    }
    [vc.resultsStack addArrangedSubview:card];
}

- (void)showArpSheet {
    AGToolSheetController *vc = [self presentSheetWithTitle:AGL(@"ARP 邻居表", @"ARP Neighbors") loading:nil];
    AGCardView *card = [[AGCardView alloc] init];
    UIStackView *list = [[UIStackView alloc] init];
    list.translatesAutoresizingMaskIntoConstraints = NO; list.axis = UILayoutConstraintAxisVertical;
    [card addSubview:list];
    [NSLayoutConstraint activateConstraints:@[
        [list.topAnchor constraintEqualToAnchor:card.topAnchor constant:4],
        [list.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
        [list.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
        [list.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-4],
    ]];
    for (NSUInteger i = 0; i < self.neighbors.count; i++) {
        NSDictionary *n = self.neighbors[i];
        AGProRow *row = [AGProRow rowWithTitle:(n[@"ip"] ?: @"--") subtitle:(n[@"mac"] ?: @"--") symbol:nil symbolColor:nil value:n[@"interface"] showChevron:NO showDivider:(i + 1 < self.neighbors.count)];
        row.titleLabel.font = [AGTheme fontMono:13.5 weight:UIFontWeightSemibold];
        [list addArrangedSubview:row];
    }
    [vc.resultsStack addArrangedSubview:card];
}

- (void)showStaticDhcpSheet {
    AGToolSheetController *vc = [self presentSheetWithTitle:AGL(@"静态 DHCP 保留", @"Static DHCP Leases") loading:nil];
    AGCardView *card = [[AGCardView alloc] init];
    UIStackView *list = [[UIStackView alloc] init];
    list.translatesAutoresizingMaskIntoConstraints = NO; list.axis = UILayoutConstraintAxisVertical;
    [card addSubview:list];
    [NSLayoutConstraint activateConstraints:@[
        [list.topAnchor constraintEqualToAnchor:card.topAnchor constant:4],
        [list.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
        [list.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
        [list.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-4],
    ]];
    if (self.staticDhcp.count == 0) {
        [list addArrangedSubview:[AGProRow rowWithTitle:AGL(@"暂无静态 DHCP 保留", @"No static leases") subtitle:nil symbol:nil symbolColor:nil value:nil showChevron:NO showDivider:NO]];
    } else {
        for (NSUInteger i = 0; i < self.staticDhcp.count; i++) {
            NSDictionary *l = self.staticDhcp[i];
            [list addArrangedSubview:[AGProRow rowWithTitle:(l[@"ip"] ?: @"--") subtitle:(l[@"mac"] ?: @"") symbol:@"pin.fill" symbolColor:[AGTheme accentEmerald] value:l[@"name"] showChevron:NO showDivider:(i + 1 < self.staticDhcp.count)]];
        }
    }
    [vc.resultsStack addArrangedSubview:card];
}

- (void)flushDnsNow {
    [AGTheme hapticMedium];
    AGRpcAsync(@"network.dns_flush", @{}, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        [AGTheme showToast:(err ?: AGL(@"已刷新 mDNSResponder 缓存", @"DNS cache flushed")) inView:self.view isError:(err != nil)];
    });
}

- (void)promptAddOrWol {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:AGL(@"快捷操作", @"Quick Actions") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Wake-on-LAN" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Wake-on-LAN" message:nil preferredStyle:UIAlertControllerStyleAlert];
        [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"aa:bb:cc:dd:ee:ff"; }];
        [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.text = @"en0"; }];
        [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
        [ac addAction:[UIAlertAction actionWithTitle:AGL(@"发送", @"Send") style:UIAlertActionStyleDefault handler:^(UIAlertAction *b) {
            if (ac.textFields[0].text.length == 0) return;
            AGRpcAsync(@"network.wol", @{ @"mac": ac.textFields[0].text, @"interface": ac.textFields[1].text ?: @"en0" }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
                [AGTheme showToast:(err ?: AGL(@"魔术包已发送", @"Magic packet sent")) inView:self.view isError:(err != nil)];
            });
        }]];
        [self presentViewController:ac animated:YES completion:nil];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:AGL(@"添加静态路由", @"Add Static Route") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"静态路由", @"Static Route") message:nil preferredStyle:UIAlertControllerStyleAlert];
        [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"10.8.0.0/16"; }];
        [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"192.168.1.1"; }];
        [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.text = @"en0"; }];
        [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
        [ac addAction:[UIAlertAction actionWithTitle:AGL(@"添加", @"Add") style:UIAlertActionStyleDefault handler:^(UIAlertAction *b) {
            AGRpcAsync(@"route.static.add", @{ @"dst": ac.textFields[0].text ?: @"", @"gateway": ac.textFields[1].text ?: @"", @"interface": ac.textFields[2].text ?: @"" }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
                [AGTheme showToast:(err ?: AGL(@"静态路由已添加", @"Route added")) inView:self.view isError:(err != nil)];
                [self reloadTables];
            });
        }]];
        [self presentViewController:ac animated:YES completion:nil];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)showAboutAlert {
    [AGTheme hapticLight];
    NSString *msg = [NSString stringWithFormat:AGL3(@"版本: %s\n作者: starmoor\n许可证: MIT\nGitHub: https://github.com/starmoor/airgate",
                                                    @"Version: %s\nAuthor: starmoor\nLicense: MIT\nGitHub: https://github.com/starmoor/airgate",
                                                    @"Версия: %s\nАвтор: starmoor\nЛицензия: MIT\nGitHub: https://github.com/starmoor/airgate"),
                     AG_VERSION];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL3(@"关于 AirGate", @"About AirGate", @"О приложении AirGate")
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:AGL3(@"打开 GitHub", @"Open GitHub", @"Открыть GitHub")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        NSURL *url = [NSURL URLWithString:@"https://github.com/starmoor/airgate"];
        if (url) {
            [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
        }
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL3(@"关闭", @"Close", @"Закрыть")
                                           style:UIAlertActionStyleCancel
                                         handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)confirmFactoryReset {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"恢复出厂默认", @"Factory Reset")
                                                                message:AGL(@"重置所有 AirGate 配置、清空 PF 规则并交还系统控制。", @"Reset all AirGate settings, clear PF anchors, and restore system defaults.")
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"确认重置", @"Reset") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        AGRpcAsync(@"system.reset", @{}, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            [AGTheme showToast:(err ?: AGL(@"已恢复默认", @"Reset complete")) inView:self.view isError:(err != nil)];
            [[AGAppDataStore shared] refreshAllWithCompletion:nil];
            [self reloadTables];
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end
