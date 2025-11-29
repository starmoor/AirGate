#import "AGTopologyModalController.h"
#import "AGAdapterHelper.h"
#import "AGAppDataStore.h"
#import "AGAppTheme.h"
#import "AGIPv4Classifier.h"
#import "AGRpcClient.h"
#import "AGTopologyCanvasView.h"
#import "AGUplinkPickerController.h"

@interface AGTopologyModalController () <UIScrollViewDelegate>
@property (nonatomic, strong) UIScrollView *canvasScroll;
@property (nonatomic, strong) AGTopologyCanvasView *canvasView;

// Floating Bottom Inspector Panel
@property (nonatomic, strong) UIVisualEffectView *inspectorPanel;
@property (nonatomic, strong) UIView *inspectorIconHolder;
@property (nonatomic, strong) UILabel *inspectorTitle;
@property (nonatomic, strong) UILabel *inspectorSubtitle;
@property (nonatomic, strong) UILabel *inspectorMeta;
@property (nonatomic, strong) UIStackView *inspectorActionsStack;

@property (nonatomic, strong, nullable) NSDictionary *topology;
@property (nonatomic, strong, nullable) AGTopoNodeItem *selectedItem;
@property (nonatomic, assign) BOOL hasCenteredOnce;
@end

@implementation AGTopologyModalController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = AGL(@"交互式拓扑", @"Network Topology");
    self.view.backgroundColor = [AGTheme canvasColor];

    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose
                                                                                          target:self
                                                                                          action:@selector(closeTapped)];
    UIBarButtonItem *mmdBtn = [[UIBarButtonItem alloc] initWithImage:AGProSymbol(@"square.and.arrow.up", 15, UIImageSymbolWeightMedium, [AGTheme accentBlue])
                                                               style:UIBarButtonItemStylePlain
                                                              target:self
                                                              action:@selector(exportMermaid)];
    UIBarButtonItem *fitBtn = [[UIBarButtonItem alloc] initWithImage:AGProSymbol(@"viewfinder", 15, UIImageSymbolWeightMedium, [AGTheme accentBlue])
                                                               style:UIBarButtonItemStylePlain
                                                              target:self
                                                              action:@selector(recenterCanvas)];
    UIBarButtonItem *probeBtn = [[UIBarButtonItem alloc] initWithImage:AGProSymbol(@"globe", 15, UIImageSymbolWeightMedium, [AGTheme accentBlue])
                                                                 style:UIBarButtonItemStylePlain
                                                                target:self
                                                                action:@selector(probeWanEgress)];
    self.navigationItem.rightBarButtonItems = @[mmdBtn, fitBtn, probeBtn];

    [self buildCanvas];
    [self buildInspectorPanel];

    self.topology = [AGAppDataStore shared].topology;
    [self renderTopology];
    [self reloadTopology];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (!self.hasCenteredOnce && self.canvasScroll.bounds.size.width > 0) {
        self.hasCenteredOnce = YES;
        [self renderTopology];
        [self recenterCanvas];
    }
}

#pragma mark - Build UI

- (void)buildCanvas {
    self.canvasScroll = [[UIScrollView alloc] init];
    self.canvasScroll.translatesAutoresizingMaskIntoConstraints = NO;
    self.canvasScroll.backgroundColor = [AGTheme canvasColor];
    self.canvasScroll.delegate = self;
    self.canvasScroll.minimumZoomScale = 0.72;
    self.canvasScroll.maximumZoomScale = 1.65;
    self.canvasScroll.showsHorizontalScrollIndicator = NO;
    self.canvasScroll.showsVerticalScrollIndicator = NO;
    self.canvasScroll.alwaysBounceVertical = YES;
    self.canvasScroll.alwaysBounceHorizontal = YES;
    [self.view addSubview:self.canvasScroll];

    self.canvasView = [[AGTopologyCanvasView alloc] initWithFrame:CGRectMake(0, 0, 390, 560)];
    __weak typeof(self) weakSelf = self;
    self.canvasView.onSelectNode = ^(AGTopoNodeItem *item) {
        weakSelf.selectedItem = item;
        [weakSelf renderInspector];
    };
    [self.canvasScroll addSubview:self.canvasView];

    [NSLayoutConstraint activateConstraints:@[
        [self.canvasScroll.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.canvasScroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.canvasScroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.canvasScroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
}

- (void)buildInspectorPanel {
    self.inspectorPanel = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial]];
    self.inspectorPanel.translatesAutoresizingMaskIntoConstraints = NO;
    self.inspectorPanel.layer.cornerRadius = 22.0;
    self.inspectorPanel.layer.cornerCurve = kCACornerCurveContinuous;
    self.inspectorPanel.clipsToBounds = YES;
    self.inspectorPanel.layer.borderWidth = 0.75;
    self.inspectorPanel.layer.borderColor = [[AGTheme cardBorderColor] resolvedColorWithTraitCollection:self.traitCollection].CGColor;
    [self.view addSubview:self.inspectorPanel];

    self.inspectorIconHolder = [[UIView alloc] init];
    self.inspectorIconHolder.translatesAutoresizingMaskIntoConstraints = NO;

    self.inspectorTitle = [[UILabel alloc] init];
    self.inspectorTitle.translatesAutoresizingMaskIntoConstraints = NO;
    self.inspectorTitle.font = [AGTheme fontRounded:16.0 weight:UIFontWeightBold];
    self.inspectorTitle.textColor = [AGTheme textPrimary];

    self.inspectorSubtitle = [[UILabel alloc] init];
    self.inspectorSubtitle.translatesAutoresizingMaskIntoConstraints = NO;
    self.inspectorSubtitle.font = [AGTheme fontMono:12.0 weight:UIFontWeightMedium];
    self.inspectorSubtitle.textColor = [AGTheme textSecondary];

    self.inspectorMeta = [[UILabel alloc] init];
    self.inspectorMeta.translatesAutoresizingMaskIntoConstraints = NO;
    self.inspectorMeta.font = [AGTheme fontBody:12.5 weight:UIFontWeightRegular];
    self.inspectorMeta.textColor = [AGTheme textSecondary];
    self.inspectorMeta.numberOfLines = 2;

    self.inspectorActionsStack = [[UIStackView alloc] init];
    self.inspectorActionsStack.translatesAutoresizingMaskIntoConstraints = NO;
    self.inspectorActionsStack.axis = UILayoutConstraintAxisHorizontal;
    self.inspectorActionsStack.spacing = 8;
    self.inspectorActionsStack.distribution = UIStackViewDistributionFillEqually;

    UIView *cv = self.inspectorPanel.contentView;
    [cv addSubview:self.inspectorIconHolder];
    [cv addSubview:self.inspectorTitle];
    [cv addSubview:self.inspectorSubtitle];
    [cv addSubview:self.inspectorMeta];
    [cv addSubview:self.inspectorActionsStack];

    [NSLayoutConstraint activateConstraints:@[
        [self.inspectorPanel.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:14],
        [self.inspectorPanel.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-14],
        [self.inspectorPanel.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-10],

        [self.inspectorIconHolder.topAnchor constraintEqualToAnchor:cv.topAnchor constant:14],
        [self.inspectorIconHolder.leadingAnchor constraintEqualToAnchor:cv.leadingAnchor constant:14],
        [self.inspectorIconHolder.widthAnchor constraintEqualToConstant:36],
        [self.inspectorIconHolder.heightAnchor constraintEqualToConstant:36],

        [self.inspectorTitle.topAnchor constraintEqualToAnchor:cv.topAnchor constant:13],
        [self.inspectorTitle.leadingAnchor constraintEqualToAnchor:self.inspectorIconHolder.trailingAnchor constant:11],
        [self.inspectorTitle.trailingAnchor constraintEqualToAnchor:cv.trailingAnchor constant:-14],

        [self.inspectorSubtitle.topAnchor constraintEqualToAnchor:self.inspectorTitle.bottomAnchor constant:2],
        [self.inspectorSubtitle.leadingAnchor constraintEqualToAnchor:self.inspectorTitle.leadingAnchor],
        [self.inspectorSubtitle.trailingAnchor constraintEqualToAnchor:self.inspectorTitle.trailingAnchor],

        [self.inspectorMeta.topAnchor constraintEqualToAnchor:self.inspectorIconHolder.bottomAnchor constant:8],
        [self.inspectorMeta.leadingAnchor constraintEqualToAnchor:cv.leadingAnchor constant:14],
        [self.inspectorMeta.trailingAnchor constraintEqualToAnchor:cv.trailingAnchor constant:-14],

        [self.inspectorActionsStack.topAnchor constraintEqualToAnchor:self.inspectorMeta.bottomAnchor constant:12],
        [self.inspectorActionsStack.leadingAnchor constraintEqualToAnchor:cv.leadingAnchor constant:14],
        [self.inspectorActionsStack.trailingAnchor constraintEqualToAnchor:cv.trailingAnchor constant:-14],
        [self.inspectorActionsStack.bottomAnchor constraintEqualToAnchor:cv.bottomAnchor constant:-14],
        [self.inspectorActionsStack.heightAnchor constraintEqualToConstant:38],
    ]];
}

- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView {
    return self.canvasView;
}

#pragma mark - Data & Render

- (void)reloadTopology {
    AGRpcAsync(@"network.topology", @{}, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
        if (res) {
            self.topology = res;
            [self renderTopology];
        } else if (err) {
            [AGTheme showToast:err inView:self.view isError:YES];
        }
    });
}

- (void)renderTopology {
    CGFloat minW = MAX(self.view.bounds.size.width, 375.0);
    self.canvasScroll.zoomScale = 1.0;
    CGSize sz = [self.canvasView applyTopology:self.topology canvasWidth:minW];
    self.canvasScroll.contentSize = CGSizeMake(sz.width, sz.height + 190.0);

    NSString *targetId = self.selectedItem.nodeId ?: (self.initialSelectedNodeId ?: @"gateway");
    [self.canvasView selectNodeWithId:targetId notify:YES];
}

- (void)recenterCanvas {
    CGFloat cw = self.canvasScroll.contentSize.width;
    CGFloat vw = self.canvasScroll.bounds.size.width;
    CGFloat ox = MAX(0, (cw - vw) * 0.5);
    [self.canvasScroll setZoomScale:1.0 animated:YES];
    [self.canvasScroll setContentOffset:CGPointMake(ox, 0) animated:YES];
}

- (UIButton *)makePanelButton:(NSString *)title color:(UIColor *)color filled:(BOOL)filled action:(SEL)action {
    UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
    cfg.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{
        NSFontAttributeName: [AGTheme fontRounded:13.0 weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName: filled ? [UIColor whiteColor] : color,
    }];
    cfg.background.backgroundColor = filled ? color : [color colorWithAlphaComponent:0.14];
    cfg.background.cornerRadius = 11.0;
    UIButton *b = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)renderInspector {
    for (UIView *sub in self.inspectorIconHolder.subviews) [sub removeFromSuperview];
    for (UIView *sub in self.inspectorActionsStack.arrangedSubviews) {
        [self.inspectorActionsStack removeArrangedSubview:sub];
        [sub removeFromSuperview];
    }

    AGTopoNodeItem *it = self.selectedItem;
    if (!it) {
        self.inspectorTitle.text = AGL(@"点击画布任意节点查看详情", @"Tap any node to inspect");
        self.inspectorSubtitle.text = AGL(@"支持双指缩放与拖动", @"Pinch to zoom & drag to pan");
        self.inspectorMeta.text = @"";
        return;
    }

    UIView *badge = [AGTheme makeIconBadge:it.symbol color:it.accent size:36];
    [self.inspectorIconHolder addSubview:badge];
    [NSLayoutConstraint activateConstraints:@[
        [badge.centerXAnchor constraintEqualToAnchor:self.inspectorIconHolder.centerXAnchor],
        [badge.centerYAnchor constraintEqualToAnchor:self.inspectorIconHolder.centerYAnchor],
    ]];

    self.inspectorTitle.text = it.title;
    self.inspectorSubtitle.text = it.subtitle;
    BOOL zh = AGAppIsZh();
    NSDictionary *p = it.payload ?: @{};

    if ([it.role isEqualToString:@"wan"]) {
        if ([p[@"public_ip"] length]) {
            self.inspectorMeta.text = [NSString stringWithFormat:@"ISP: %@ (%@) · NAT: %@",
                                       p[@"isp"] ?: @"--", p[@"asn"] ?: @"", p[@"nat_type"] ?: @"--"];
        } else {
            self.inspectorMeta.text = AGL(@"尚未探测当前出口公网 IP 与 STUN NAT 类型", @"WAN egress & STUN NAT not probed yet");
        }
        [self.inspectorActionsStack addArrangedSubview:[self makePanelButton:AGL(@"探测公网与 NAT", @"Probe WAN & NAT") color:[AGTheme accentBlue] filled:YES action:@selector(probeWanEgress)]];
    } else if ([it.role isEqualToString:@"uplink"] || [it.role isEqualToString:@"fallback"]) {
        NSString *v6 = p[@"ipv6"] ?: @"";
        NSString *cls = AGIPv4HighSignalTag(p[@"ipv4"], zh) ?: AGL(@"普通内网 / 局域网", @"Standard LAN");
        self.inspectorMeta.text = [NSString stringWithFormat:@"%@%@", cls, v6.length ? [NSString stringWithFormat:@" · IPv6 %@", v6] : @""];
        [self.inspectorActionsStack addArrangedSubview:[self makePanelButton:AGL(@"切换出口路由", @"Switch Uplink") color:[AGTheme accentBlue] filled:YES action:@selector(openUplinkPicker)]];
        [self.inspectorActionsStack addArrangedSubview:[self makePanelButton:AGL(@"探测出口 IP", @"Probe Egress") color:[AGTheme accentEmerald] filled:NO action:@selector(probeWanEgress)]];
    } else if ([it.role isEqualToString:@"gateway"]) {
        NSArray *anomalies = self.topology[@"anomalies"] ?: @[];
        if (anomalies.count > 0) {
            NSDictionary *a = anomalies.firstObject;
            self.inspectorMeta.text = [NSString stringWithFormat:@"⚠ %@", zh ? (a[@"zh"] ?: @"") : (a[@"en"] ?: @"")];
            self.inspectorMeta.textColor = [AGTheme accentAmber];
        } else {
            NSString *scen = zh ? (self.topology[@"scenario_zh"] ?: @"") : (self.topology[@"scenario_en"] ?: @"");
            self.inspectorMeta.text = [NSString stringWithFormat:@"%@ · %@", scen, AGHotspotStageTitle(self.topology[@"hotspot_stage"])];
            self.inspectorMeta.textColor = [AGTheme textSecondary];
        }
        BOOL enabled = [self.topology[@"enabled"] boolValue];
        BOOL hsOn = [self.topology[@"hotspot_active"] boolValue];
        [self.inspectorActionsStack addArrangedSubview:[self makePanelButton:(enabled ? AGL(@"停用引擎", @"Disable Core") : AGL(@"启用引擎", @"Enable Core")) color:(enabled ? [AGTheme accentRose] : [AGTheme accentEmerald]) filled:NO action:@selector(toggleEngine)]];
        [self.inspectorActionsStack addArrangedSubview:[self makePanelButton:(hsOn ? AGL(@"关闭热点", @"Stop Hotspot") : AGL(@"开启热点", @"Start Hotspot")) color:[AGTheme accentBlue] filled:YES action:@selector(toggleHotspot)]];
    } else if ([it.role isEqualToString:@"client"]) {
        BOOL blocked = [p[@"blocked"] boolValue];
        self.inspectorMeta.text = [NSString stringWithFormat:@"IP %@ · MAC %@ · %@", p[@"ip"] ?: @"", p[@"mac"] ?: @"", p[@"port"] ?: @"ap1"];
        [self.inspectorActionsStack addArrangedSubview:[self makePanelButton:AGL(@"备注名", @"Rename") color:[AGTheme accentBlue] filled:NO action:@selector(renameSelectedClient)]];
        [self.inspectorActionsStack addArrangedSubview:[self makePanelButton:AGL(@"固定 IP", @"Pin IP") color:[AGTheme accentEmerald] filled:NO action:@selector(pinSelectedClient)]];
        [self.inspectorActionsStack addArrangedSubview:[self makePanelButton:(blocked ? AGL(@"放行", @"Unblock") : AGL(@"拦截", @"Block")) color:(blocked ? [AGTheme accentEmerald] : [AGTheme accentRose]) filled:YES action:@selector(toggleBlockSelectedClient)]];
    } else {
        self.inspectorMeta.text = p[@"detail"] ?: @"";
        [self.inspectorActionsStack addArrangedSubview:[self makePanelButton:AGL(@"刷新拓扑", @"Refresh") color:[AGTheme accentBlue] filled:NO action:@selector(reloadTopology)]];
    }
}

#pragma mark - Direct Node Actions

- (void)probeWanEgress {
    [AGTheme hapticLight];
    [AGTheme showToast:AGL(@"正在探测公网出口与 STUN NAT…", @"Probing WAN egress & NAT…") inView:self.view isError:NO];
    NSString *iface = self.topology[@"uplink"][@"interface"] ?: @"";
    AGRpcAsync(@"network.egress", iface.length ? @{ @"interface": iface } : @{}, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
        if (err) [AGTheme showToast:err inView:self.view isError:YES];
        else { [AGTheme hapticSuccess]; [self reloadTopology]; [[AGAppDataStore shared] refreshAllWithCompletion:nil]; }
    });
}

- (void)openUplinkPicker {
    AGUplinkPickerController *vc = [[AGUplinkPickerController alloc] init];
    __weak typeof(self) weakSelf = self;
    vc.onDidUpdateUplink = ^{ [weakSelf reloadTopology]; };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)toggleEngine {
    [AGTheme hapticMedium];
    BOOL cur = [self.topology[@"enabled"] boolValue];
    AGRpcAsync(@"config.set", @{ @"enabled": @(!cur) }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        if (err) [AGTheme showToast:err inView:self.view isError:YES];
        else { [self reloadTopology]; [[AGAppDataStore shared] refreshAllWithCompletion:nil]; }
    });
}

- (void)toggleHotspot {
    [AGTheme hapticMedium];
    BOOL cur = [self.topology[@"hotspot_active"] boolValue];
    AGRpcAsync(@"hotspot.set", @{ @"enabled": @(!cur) }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        if (err) [AGTheme showToast:err inView:self.view isError:YES];
        else {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [self reloadTopology];
                [[AGAppDataStore shared] refreshAllWithCompletion:nil];
            });
        }
    });
}

- (void)renameSelectedClient {
    NSDictionary *p = self.selectedItem.payload ?: @{};
    NSString *mac = p[@"mac"] ?: @"";
    if (mac.length == 0) return;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"设备备注", @"Client Alias") message:mac preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.text = p[@"alias"] ?: @""; }];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:AGL(@"保存", @"Save") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        AGRpcAsync(@"clients.rename", @{ @"mac": mac, @"alias": ac.textFields.firstObject.text ?: @"" }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
            [self reloadTopology]; [[AGAppDataStore shared] refreshAllWithCompletion:nil];
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)pinSelectedClient {
    NSDictionary *p = self.selectedItem.payload ?: @{};
    NSString *mac = p[@"mac"] ?: @"", *ip = p[@"ip"] ?: @"";
    if (mac.length == 0 || ip.length == 0) return;
    AGRpcAsync(@"dhcp.static.add", @{ @"mac": mac, @"ip": ip, @"name": p[@"name"] ?: @"" }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        [AGTheme showToast:(err ?: AGL(@"已固定 DHCP IP", @"Static DHCP pinned")) inView:self.view isError:(err != nil)];
    });
}

- (void)toggleBlockSelectedClient {
    NSDictionary *p = self.selectedItem.payload ?: @{};
    NSString *ip = p[@"ip"] ?: @"";
    if (ip.length == 0) return;
    BOOL blocked = [p[@"blocked"] boolValue];
    [AGTheme hapticMedium];
    AGRpcAsync(blocked ? @"clients.unblock" : @"clients.block", @{ @"ip": ip }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        if (err) [AGTheme showToast:err inView:self.view isError:YES];
        else { [self reloadTopology]; [[AGAppDataStore shared] refreshAllWithCompletion:nil]; }
    });
}

- (void)exportMermaid {
    NSArray *nodes = self.topology[@"nodes"] ?: @[];
    NSArray *edges = self.topology[@"edges"] ?: @[];
    BOOL zh = AGAppIsZh();
    NSMutableString *mmd = [NSMutableString stringWithString:@"flowchart TD\n"];
    for (NSDictionary *n in nodes) {
        NSString *nid = n[@"id"] ?: @"n";
        NSString *lbl = zh ? (n[@"label_zh"] ?: nid) : (n[@"label_en"] ?: nid);
        NSString *ip = n[@"ip"] ?: @"";
        if (ip.length) lbl = [NSString stringWithFormat:@"%@ (%@)", lbl, ip];
        [mmd appendFormat:@"    %@[\"%@\"]\n", nid, lbl];
    }
    for (NSDictionary *e in edges) {
        NSString *lbl = e[@"label"] ?: @"";
        [mmd appendFormat:(lbl.length ? @"    %@ -->|%@| %@\n" : @"    %@ --> %@\n"), e[@"from"], lbl.length ? lbl : e[@"to"], lbl.length ? e[@"to"] : @""];
    }
    UIActivityViewController *avc = [[UIActivityViewController alloc] initWithActivityItems:@[mmd] applicationActivities:nil];
    [self presentViewController:avc animated:YES completion:nil];
}

- (void)closeTapped { [self dismissViewControllerAnimated:YES completion:nil]; }

@end
