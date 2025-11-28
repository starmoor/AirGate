#import "AGTopologyModalController.h"
#import "AGAdapterHelper.h"
#import "AGAppDataStore.h"
#import "AGAppTheme.h"
#import "AGFlowPipelineView.h"
#import "AGIPv4Classifier.h"

@interface AGTopologyModalController ()
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIStackView *stack;
@property (nonatomic, strong) AGFlowPipelineView *pipelineView;
@property (nonatomic, strong) UIStackView *detailsStack;
@property (nonatomic, strong, nullable) NSDictionary *topology;
@end

@implementation AGTopologyModalController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = AGL(@"网络拓扑", @"Network Topology");
    self.view.backgroundColor = [AGTheme canvasColor];

    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose
                                                                                          target:self
                                                                                          action:@selector(closeTapped)];
    UIBarButtonItem *mermaidBtn = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"square.and.arrow.up"]
                                                                   style:UIBarButtonItemStylePlain
                                                                  target:self
                                                                  action:@selector(exportMermaid)];
    UIBarButtonItem *probeBtn = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"globe"]
                                                                 style:UIBarButtonItemStylePlain
                                                                target:self
                                                                action:@selector(probeWanEgress)];
    self.navigationItem.rightBarButtonItems = @[mermaidBtn, probeBtn];

    self.scrollView = [[UIScrollView alloc] init];
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.scrollView];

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
        [self.stack.topAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.topAnchor constant:16],
        [self.stack.leadingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.leadingAnchor constant:16],
        [self.stack.trailingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.trailingAnchor constant:-16],
        [self.stack.bottomAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.bottomAnchor constant:-28],
    ]];

    AGCardView *hero = (AGCardView *)[AGTheme makeCardView];
    self.pipelineView = [[AGFlowPipelineView alloc] init];
    [hero addSubview:self.pipelineView];
    [NSLayoutConstraint activateConstraints:@[
        [self.pipelineView.topAnchor constraintEqualToAnchor:hero.topAnchor constant:16],
        [self.pipelineView.leadingAnchor constraintEqualToAnchor:hero.leadingAnchor constant:14],
        [self.pipelineView.trailingAnchor constraintEqualToAnchor:hero.trailingAnchor constant:-14],
        [self.pipelineView.bottomAnchor constraintEqualToAnchor:hero.bottomAnchor constant:-14],
    ]];
    [self.stack addArrangedSubview:hero];

    self.detailsStack = [[UIStackView alloc] init];
    self.detailsStack.axis = UILayoutConstraintAxisVertical;
    self.detailsStack.spacing = 12;
    [self.stack addArrangedSubview:self.detailsStack];

    self.topology = [AGAppDataStore shared].topology;
    [self render];
    [self reloadTopology];
}

- (void)reloadTopology {
    AGRpcAsync(@"network.topology", @{}, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
        if (res) {
            self.topology = res;
            [self render];
        } else if (err) {
            [AGTheme showToast:err inView:self.view isError:YES];
        }
    });
}

- (void)probeWanEgress {
    [AGTheme hapticLight];
    [AGTheme showToast:AGL(@"正在检测公网出口与 NAT 类型…", @"Probing WAN egress & NAT…") inView:self.view isError:NO];
    NSString *iface = self.topology[@"uplink"][@"interface"] ?: @"";
    NSDictionary *params = iface.length ? @{ @"interface": iface } : @{};
    AGRpcAsync(@"network.egress", params, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
        if (err) {
            [AGTheme showToast:err inView:self.view isError:YES];
        } else {
            [AGTheme hapticSuccess];
            [self reloadTopology];
            [[AGAppDataStore shared] refreshAllWithCompletion:nil];
        }
    });
}

- (UIView *)makeInfoCardWithTitle:(NSString *)title rows:(NSArray<NSArray<NSString *> *> *)rows accent:(UIColor *)accent {
    AGCardView *card = (AGCardView *)[AGTheme makeCardView];
    UIStackView *inner = [[UIStackView alloc] init];
    inner.translatesAutoresizingMaskIntoConstraints = NO;
    inner.axis = UILayoutConstraintAxisVertical;
    inner.spacing = 8;

    UILabel *hdr = [[UILabel alloc] init];
    hdr.text = title;
    hdr.font = [AGTheme fontRounded:14.0 weight:UIFontWeightBold];
    hdr.textColor = accent;
    [inner addArrangedSubview:hdr];

    for (NSArray<NSString *> *pair in rows) {
        UIStackView *line = [[UIStackView alloc] init];
        line.axis = UILayoutConstraintAxisHorizontal;
        line.spacing = 8;
        UILabel *k = [[UILabel alloc] init];
        k.text = pair[0];
        k.font = [AGTheme fontBody:13.0 weight:UIFontWeightMedium];
        k.textColor = [AGTheme textSecondary];
        UILabel *v = [[UILabel alloc] init];
        v.text = pair[1];
        v.font = [AGTheme fontMono:12.5 weight:UIFontWeightSemibold];
        v.textColor = [AGTheme textPrimary];
        v.textAlignment = NSTextAlignmentRight;
        v.numberOfLines = 0;
        [k setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [line addArrangedSubview:k];
        [line addArrangedSubview:v];
        [inner addArrangedSubview:line];
    }

    [card addSubview:inner];
    [NSLayoutConstraint activateConstraints:@[
        [inner.topAnchor constraintEqualToAnchor:card.topAnchor constant:14],
        [inner.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
        [inner.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
        [inner.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-14],
    ]];
    return card;
}

- (void)render {
    [self.pipelineView applyTopology:self.topology];
    for (UIView *v in self.detailsStack.arrangedSubviews) {
        [self.detailsStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    if (!self.topology) return;

    BOOL zh = AGAppIsZh();
    NSDictionary *uplink = self.topology[@"uplink"] ?: @{};
    NSDictionary *egress = uplink[@"egress"] ?: @{};
    NSDictionary *gw = self.topology[@"gateway"] ?: @{};
    NSArray *anomalies = self.topology[@"anomalies"] ?: @[];
    NSArray *branches = self.topology[@"side_branches"] ?: @[];

    if (anomalies.count > 0) {
        NSMutableArray *aRows = [NSMutableArray array];
        for (NSDictionary *a in anomalies) {
            [aRows addObject:@[a[@"level"] ?: @"warn", zh ? (a[@"zh"] ?: @"") : (a[@"en"] ?: @"")]];
        }
        [self.detailsStack addArrangedSubview:[self makeInfoCardWithTitle:AGL(@"诊断告警", @"Anomalies")
                                                                     rows:aRows
                                                                   accent:[AGTheme accentAmber]]];
    }

    NSMutableArray *uRows = [NSMutableArray array];
    [uRows addObject:@[AGL(@"出口接口", @"Interface"), uplink[@"interface"] ?: @"--"]];
    [uRows addObject:@[@"IPv4", [uplink[@"ipv4"] length] ? uplink[@"ipv4"] : @"--"]];
    if ([uplink[@"ipv6"] length]) [uRows addObject:@[@"IPv6", uplink[@"ipv6"]]];
    NSString *tag = AGIPv4HighSignalTag(uplink[@"ipv4"], zh);
    if (tag.length) [uRows addObject:@[AGL(@"地址分类", @"IP Class"), tag]];
    if ([egress[@"public_ip"] length]) {
        [uRows addObject:@[AGL(@"公网 IP", @"Public IP"), [NSString stringWithFormat:@"%@ %@", egress[@"country_badge"] ?: @"", egress[@"public_ip"]]]];
        if ([egress[@"isp"] length]) [uRows addObject:@[@"ISP", egress[@"isp"]]];
        if ([egress[@"nat_type"] length]) [uRows addObject:@[@"NAT", egress[@"nat_type"]]];
    }
    [self.detailsStack addArrangedSubview:[self makeInfoCardWithTitle:AGL(@"上行出口", @"Uplink")
                                                                 rows:uRows
                                                               accent:[AGTheme accentBlue]]];

    NSMutableArray *gRows = [NSMutableArray array];
    [gRows addObject:@[AGL(@"场景", @"Scenario"), zh ? (self.topology[@"scenario_zh"] ?: @"--") : (self.topology[@"scenario_en"] ?: @"--")]];
    [gRows addObject:@[AGL(@"转发模式", @"Forward"), self.topology[@"forward_mode"] ?: @"nat"]];
    [gRows addObject:@[AGL(@"网桥 IP", @"Bridge IP"), [gw[@"bridge_ipv4"] length] ? gw[@"bridge_ipv4"] : @"--"]];
    [gRows addObject:@[AGL(@"热点阶段", @"Hotspot Stage"), AGHotspotStageTitle(self.topology[@"hotspot_stage"])]];
    [self.detailsStack addArrangedSubview:[self makeInfoCardWithTitle:AGL(@"网关核心", @"Gateway Core")
                                                                 rows:gRows
                                                               accent:[AGTheme accentEmerald]]];

    if (branches.count > 0) {
        NSMutableArray *bRows = [NSMutableArray array];
        for (NSDictionary *br in branches) {
            [bRows addObject:@[zh ? (br[@"zh"] ?: @"") : (br[@"en"] ?: @""), br[@"detail"] ?: @""]];
        }
        [self.detailsStack addArrangedSubview:[self makeInfoCardWithTitle:AGL(@"旁路与扩展分支", @"Side Branches")
                                                                     rows:bRows
                                                                   accent:[AGTheme accentViolet]]];
    }
}

- (void)exportMermaid {
    NSArray *nodes = self.topology[@"nodes"] ?: @[];
    NSArray *edges = self.topology[@"edges"] ?: @[];
    BOOL zh = AGAppIsZh();
    NSMutableString *mmd = [NSMutableString stringWithString:@"flowchart LR\n"];
    for (NSDictionary *n in nodes) {
        NSString *nid = n[@"id"] ?: @"n";
        NSString *lbl = zh ? (n[@"label_zh"] ?: nid) : (n[@"label_en"] ?: nid);
        NSString *ip = n[@"ip"] ?: @"";
        if (ip.length) lbl = [NSString stringWithFormat:@"%@ (%@)", lbl, ip];
        [mmd appendFormat:@"    %@[\"%@\"]\n", nid, lbl];
    }
    for (NSDictionary *e in edges) {
        NSString *lbl = e[@"label"] ?: @"";
        if (lbl.length) {
            [mmd appendFormat:@"    %@ -->|%@| %@\n", e[@"from"], lbl, e[@"to"]];
        } else {
            [mmd appendFormat:@"    %@ --> %@\n", e[@"from"], e[@"to"]];
        }
    }
    UIActivityViewController *avc = [[UIActivityViewController alloc] initWithActivityItems:@[mmd] applicationActivities:nil];
    [self presentViewController:avc animated:YES completion:nil];
}

- (void)closeTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end
