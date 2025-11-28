#import "AGGatewayViewController.h"
#import "AGAdapterHelper.h"
#import "AGAppDataStore.h"
#import "AGAppTheme.h"
#import "AGAuxControllers.h"
#import "AGFlowPipelineView.h"
#import "AGHotspotSettingsController.h"
#import "AGIPv4Classifier.h"
#import "AGRpcClient.h"
#import "AGServicesController.h"
#import "AGTopologyModalController.h"

@interface AGGatewayViewController ()
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIRefreshControl *refreshControl;
@property (nonatomic, strong) UIStackView *contentStack;

// Offline Banner
@property (nonatomic, strong) AGCardView *offlineCard;
@property (nonatomic, strong) UILabel *offlineDetailLabel;

// Hero Card
@property (nonatomic, strong) AGCardView *heroCard;
@property (nonatomic, strong) UIView *statusBeacon;
@property (nonatomic, strong) UILabel *scenarioTitleLabel;
@property (nonatomic, strong) UILabel *scenarioSubLabel;
@property (nonatomic, strong) UISwitch *masterSwitch;
@property (nonatomic, strong) UIButton *hotspotPillButton;
@property (nonatomic, strong) AGFlowPipelineView *pipelineView;
@property (nonatomic, strong) UILabel *speedDownLabel;
@property (nonatomic, strong) UILabel *speedUpLabel;
@property (nonatomic, strong) UIButton *telemetryToggleButton;

// Anomaly Banner
@property (nonatomic, strong) AGCardView *anomalyCard;
@property (nonatomic, strong) UILabel *anomalyLabel;

// Uplink Switcher
@property (nonatomic, strong) UIScrollView *uplinkScroll;
@property (nonatomic, strong) UIStackView *uplinkStack;
@property (nonatomic, strong) UIButton *egressProbeButton;
@property (nonatomic, strong) UILabel *egressSummaryLabel;

// Clients Preview
@property (nonatomic, strong) AGCardView *clientsCard;
@property (nonatomic, strong) UIStackView *clientsListStack;
@property (nonatomic, strong) UILabel *clientsHeaderCount;

// Bento Quick Grid (4 tiles)
@property (nonatomic, strong) UILabel *tileHotspotSub;
@property (nonatomic, strong) UILabel *tileSessionsSub;
@property (nonatomic, strong) UILabel *tileWiFiSub;
@property (nonatomic, strong) UILabel *tileServicesSub;

@property (nonatomic, assign) BOOL togglingHotspot;
@property (nonatomic, assign) BOOL probingEgress;
@end

@implementation AGGatewayViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"AirGate";
    self.view.backgroundColor = [AGTheme canvasColor];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;

    UIBarButtonItem *topoBtn = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"point.3.connected.trianglepath.dotted"]
                                                                style:UIBarButtonItemStylePlain
                                                               target:self
                                                               action:@selector(openTopologyModal)];
    UIBarButtonItem *refreshBtn = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"arrow.clockwise"]
                                                                   style:UIBarButtonItemStylePlain
                                                                  target:self
                                                                  action:@selector(manualRefresh)];
    self.navigationItem.rightBarButtonItems = @[refreshBtn, topoBtn];

    [self buildLayout];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(onStoreUpdated)
                                                 name:AGDataStoreDidUpdateNotification
                                               object:nil];
    [self renderState];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [[AGAppDataStore shared] refreshAllWithCompletion:nil];
}

#pragma mark - Layout

- (void)buildLayout {
    self.scrollView = [[UIScrollView alloc] init];
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.scrollView.alwaysBounceVertical = YES;
    self.scrollView.showsVerticalScrollIndicator = NO;
    [self.view addSubview:self.scrollView];

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    self.scrollView.refreshControl = self.refreshControl;

    self.contentStack = [[UIStackView alloc] init];
    self.contentStack.translatesAutoresizingMaskIntoConstraints = NO;
    self.contentStack.axis = UILayoutConstraintAxisVertical;
    self.contentStack.spacing = 16;
    [self.scrollView addSubview:self.contentStack];

    [NSLayoutConstraint activateConstraints:@[
        [self.scrollView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.scrollView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.scrollView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.scrollView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [self.contentStack.topAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.topAnchor constant:8],
        [self.contentStack.leadingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.leadingAnchor constant:16],
        [self.contentStack.trailingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.trailingAnchor constant:-16],
        [self.contentStack.bottomAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.bottomAnchor constant:-28],
    ]];

    [self buildOfflineBanner];
    [self buildHeroCard];
    [self buildAnomalyBanner];
    [self buildUplinkSection];
    [self buildBentoGrid];
    [self buildClientsPreview];
}

- (void)buildOfflineBanner {
    self.offlineCard = (AGCardView *)[AGTheme makeCardView];
    self.offlineCard.customBorderColor = [[AGTheme accentRose] colorWithAlphaComponent:0.5];
    self.offlineCard.hidden = YES;

    UIView *icon = [AGTheme makeIconTile:@"exclamationmark.triangle.fill" color:[AGTheme accentRose] size:36];
    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.text = AGL(@"airgated 守护进程未响应", @"airgated Daemon Unreachable");
    title.font = [AGTheme fontRounded:15 weight:UIFontWeightBold];
    title.textColor = [AGTheme accentRose];

    self.offlineDetailLabel = [[UILabel alloc] init];
    self.offlineDetailLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.offlineDetailLabel.font = [AGTheme fontMono:11.5 weight:UIFontWeightRegular];
    self.offlineDetailLabel.textColor = [AGTheme textSecondary];
    self.offlineDetailLabel.numberOfLines = 2;

    [self.offlineCard addSubview:icon];
    [self.offlineCard addSubview:title];
    [self.offlineCard addSubview:self.offlineDetailLabel];

    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:self.offlineCard.leadingAnchor constant:14],
        [icon.centerYAnchor constraintEqualToAnchor:self.offlineCard.centerYAnchor],
        [title.topAnchor constraintEqualToAnchor:self.offlineCard.topAnchor constant:12],
        [title.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:12],
        [title.trailingAnchor constraintEqualToAnchor:self.offlineCard.trailingAnchor constant:-14],
        [self.offlineDetailLabel.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:3],
        [self.offlineDetailLabel.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
        [self.offlineDetailLabel.trailingAnchor constraintEqualToAnchor:title.trailingAnchor],
        [self.offlineDetailLabel.bottomAnchor constraintEqualToAnchor:self.offlineCard.bottomAnchor constant:-12],
    ]];
    [self.contentStack addArrangedSubview:self.offlineCard];
}

- (void)buildHeroCard {
    self.heroCard = (AGCardView *)[AGTheme makeCardView];

    // Top bar: beacon + scenario + master switch
    self.statusBeacon = [[UIView alloc] init];
    self.statusBeacon.translatesAutoresizingMaskIntoConstraints = NO;
    self.statusBeacon.layer.cornerRadius = 5.0;

    self.scenarioTitleLabel = [[UILabel alloc] init];
    self.scenarioTitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.scenarioTitleLabel.font = [AGTheme fontTitle:18.0];
    self.scenarioTitleLabel.textColor = [AGTheme textPrimary];

    self.scenarioSubLabel = [[UILabel alloc] init];
    self.scenarioSubLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.scenarioSubLabel.font = [AGTheme fontMono:12.0 weight:UIFontWeightMedium];
    self.scenarioSubLabel.textColor = [AGTheme textSecondary];

    self.masterSwitch = [[UISwitch alloc] init];
    self.masterSwitch.translatesAutoresizingMaskIntoConstraints = NO;
    self.masterSwitch.onTintColor = [AGTheme accentEmerald];
    [self.masterSwitch addTarget:self action:@selector(masterSwitchChanged:) forControlEvents:UIControlEventValueChanged];

    // Hotspot pill toggle button
    UIButtonConfiguration *hsCfg = [UIButtonConfiguration plainButtonConfiguration];
    hsCfg.contentInsets = NSDirectionalEdgeInsetsMake(7, 12, 7, 12);
    hsCfg.cornerStyle = UIButtonConfigurationCornerStyleMedium;
    self.hotspotPillButton = [UIButton buttonWithConfiguration:hsCfg primaryAction:nil];
    self.hotspotPillButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.hotspotPillButton.layer.cornerRadius = 12.0;
    self.hotspotPillButton.layer.cornerCurve = kCACornerCurveContinuous;
    self.hotspotPillButton.clipsToBounds = YES;
    [self.hotspotPillButton addTarget:self action:@selector(toggleHotspotTapped) forControlEvents:UIControlEventTouchUpInside];

    // Pipeline visualizer
    self.pipelineView = [[AGFlowPipelineView alloc] init];
    __weak typeof(self) weakSelf = self;
    self.pipelineView.onTapPipeline = ^{ [weakSelf openTopologyModal]; };
    self.pipelineView.onTapNode = ^(NSString *nodeKey) {
        if ([nodeKey isEqualToString:@"clients"]) {
            weakSelf.tabBarController.selectedIndex = 1;
        } else {
            [weakSelf openTopologyModal];
        }
    };

    // Divider
    UIView *sep = [[UIView alloc] init];
    sep.translatesAutoresizingMaskIntoConstraints = NO;
    sep.backgroundColor = [AGTheme separatorColor];

    // Bottom throughput strip
    self.speedDownLabel = [[UILabel alloc] init];
    self.speedDownLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.speedDownLabel.font = [AGTheme fontMono:12.5 weight:UIFontWeightSemibold];
    self.speedDownLabel.textColor = [AGTheme accentEmerald];

    self.speedUpLabel = [[UILabel alloc] init];
    self.speedUpLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.speedUpLabel.font = [AGTheme fontMono:12.5 weight:UIFontWeightSemibold];
    self.speedUpLabel.textColor = [AGTheme accentBlue];

    self.telemetryToggleButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.telemetryToggleButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.telemetryToggleButton.titleLabel.font = [AGTheme fontRounded:12.0 weight:UIFontWeightSemibold];
    [self.telemetryToggleButton addTarget:self action:@selector(toggleTelemetryTapped) forControlEvents:UIControlEventTouchUpInside];

    [self.heroCard addSubview:self.statusBeacon];
    [self.heroCard addSubview:self.scenarioTitleLabel];
    [self.heroCard addSubview:self.scenarioSubLabel];
    [self.heroCard addSubview:self.masterSwitch];
    [self.heroCard addSubview:self.hotspotPillButton];
    [self.heroCard addSubview:self.pipelineView];
    [self.heroCard addSubview:sep];
    [self.heroCard addSubview:self.speedDownLabel];
    [self.heroCard addSubview:self.speedUpLabel];
    [self.heroCard addSubview:self.telemetryToggleButton];

    [NSLayoutConstraint activateConstraints:@[
        [self.statusBeacon.leadingAnchor constraintEqualToAnchor:self.heroCard.leadingAnchor constant:16],
        [self.statusBeacon.centerYAnchor constraintEqualToAnchor:self.scenarioTitleLabel.centerYAnchor],
        [self.statusBeacon.widthAnchor constraintEqualToConstant:10],
        [self.statusBeacon.heightAnchor constraintEqualToConstant:10],

        [self.scenarioTitleLabel.topAnchor constraintEqualToAnchor:self.heroCard.topAnchor constant:16],
        [self.scenarioTitleLabel.leadingAnchor constraintEqualToAnchor:self.statusBeacon.trailingAnchor constant:9],
        [self.scenarioTitleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.masterSwitch.leadingAnchor constant:-10],

        [self.scenarioSubLabel.topAnchor constraintEqualToAnchor:self.scenarioTitleLabel.bottomAnchor constant:2],
        [self.scenarioSubLabel.leadingAnchor constraintEqualToAnchor:self.scenarioTitleLabel.leadingAnchor],
        [self.scenarioSubLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.masterSwitch.leadingAnchor constant:-10],

        [self.masterSwitch.centerYAnchor constraintEqualToAnchor:self.scenarioTitleLabel.bottomAnchor],
        [self.masterSwitch.trailingAnchor constraintEqualToAnchor:self.heroCard.trailingAnchor constant:-16],

        [self.hotspotPillButton.topAnchor constraintEqualToAnchor:self.scenarioSubLabel.bottomAnchor constant:12],
        [self.hotspotPillButton.leadingAnchor constraintEqualToAnchor:self.heroCard.leadingAnchor constant:16],

        [self.pipelineView.topAnchor constraintEqualToAnchor:self.hotspotPillButton.bottomAnchor constant:14],
        [self.pipelineView.leadingAnchor constraintEqualToAnchor:self.heroCard.leadingAnchor constant:14],
        [self.pipelineView.trailingAnchor constraintEqualToAnchor:self.heroCard.trailingAnchor constant:-14],

        [sep.topAnchor constraintEqualToAnchor:self.pipelineView.bottomAnchor constant:10],
        [sep.leadingAnchor constraintEqualToAnchor:self.heroCard.leadingAnchor constant:16],
        [sep.trailingAnchor constraintEqualToAnchor:self.heroCard.trailingAnchor constant:-16],
        [sep.heightAnchor constraintEqualToConstant:0.5],

        [self.speedDownLabel.topAnchor constraintEqualToAnchor:sep.bottomAnchor constant:10],
        [self.speedDownLabel.leadingAnchor constraintEqualToAnchor:self.heroCard.leadingAnchor constant:16],
        [self.speedDownLabel.bottomAnchor constraintEqualToAnchor:self.heroCard.bottomAnchor constant:-12],

        [self.speedUpLabel.centerYAnchor constraintEqualToAnchor:self.speedDownLabel.centerYAnchor],
        [self.speedUpLabel.leadingAnchor constraintEqualToAnchor:self.speedDownLabel.trailingAnchor constant:14],

        [self.telemetryToggleButton.centerYAnchor constraintEqualToAnchor:self.speedDownLabel.centerYAnchor],
        [self.telemetryToggleButton.trailingAnchor constraintEqualToAnchor:self.heroCard.trailingAnchor constant:-16],
    ]];

    [self.contentStack addArrangedSubview:self.heroCard];
}

- (void)buildAnomalyBanner {
    self.anomalyCard = (AGCardView *)[AGTheme makeCardView];
    self.anomalyCard.customBorderColor = [[AGTheme accentAmber] colorWithAlphaComponent:0.55];
    self.anomalyCard.hidden = YES;

    UIImageView *iv = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"exclamationmark.circle.fill"]];
    iv.translatesAutoresizingMaskIntoConstraints = NO;
    iv.tintColor = [AGTheme accentAmber];

    self.anomalyLabel = [[UILabel alloc] init];
    self.anomalyLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.anomalyLabel.font = [AGTheme fontBody:13.0 weight:UIFontWeightMedium];
    self.anomalyLabel.textColor = [AGTheme textPrimary];
    self.anomalyLabel.numberOfLines = 0;

    [self.anomalyCard addSubview:iv];
    [self.anomalyCard addSubview:self.anomalyLabel];
    [NSLayoutConstraint activateConstraints:@[
        [iv.leadingAnchor constraintEqualToAnchor:self.anomalyCard.leadingAnchor constant:14],
        [iv.centerYAnchor constraintEqualToAnchor:self.anomalyCard.centerYAnchor],
        [iv.widthAnchor constraintEqualToConstant:18],
        [iv.heightAnchor constraintEqualToConstant:18],
        [self.anomalyLabel.topAnchor constraintEqualToAnchor:self.anomalyCard.topAnchor constant:11],
        [self.anomalyLabel.bottomAnchor constraintEqualToAnchor:self.anomalyCard.bottomAnchor constant:-11],
        [self.anomalyLabel.leadingAnchor constraintEqualToAnchor:iv.trailingAnchor constant:10],
        [self.anomalyLabel.trailingAnchor constraintEqualToAnchor:self.anomalyCard.trailingAnchor constant:-14],
    ]];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(openTopologyModal)];
    [self.anomalyCard addGestureRecognizer:tap];
    [self.contentStack addArrangedSubview:self.anomalyCard];
}

- (void)buildUplinkSection {
    UIView *headerRow = [[UIView alloc] init];
    headerRow.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *hdr = [AGTheme makeSectionHeader:AGL(@"出口模式", @"UPLINK MODE")];
    self.egressProbeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.egressProbeButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.egressProbeButton.titleLabel.font = [AGTheme fontRounded:12.0 weight:UIFontWeightSemibold];
    [self.egressProbeButton setTitle:AGL(@"检测出口 IP", @"Check Egress") forState:UIControlStateNormal];
    [self.egressProbeButton setTitleColor:[AGTheme accentBlue] forState:UIControlStateNormal];
    [self.egressProbeButton addTarget:self action:@selector(probeEgressTapped) forControlEvents:UIControlEventTouchUpInside];

    [headerRow addSubview:hdr];
    [headerRow addSubview:self.egressProbeButton];
    [NSLayoutConstraint activateConstraints:@[
        [hdr.leadingAnchor constraintEqualToAnchor:headerRow.leadingAnchor constant:4],
        [hdr.topAnchor constraintEqualToAnchor:headerRow.topAnchor],
        [hdr.bottomAnchor constraintEqualToAnchor:headerRow.bottomAnchor],
        [self.egressProbeButton.trailingAnchor constraintEqualToAnchor:headerRow.trailingAnchor constant:-4],
        [self.egressProbeButton.centerYAnchor constraintEqualToAnchor:hdr.centerYAnchor],
    ]];
    [self.contentStack addArrangedSubview:headerRow];

    self.uplinkScroll = [[UIScrollView alloc] init];
    self.uplinkScroll.translatesAutoresizingMaskIntoConstraints = NO;
    self.uplinkScroll.showsHorizontalScrollIndicator = NO;
    [self.uplinkScroll.heightAnchor constraintEqualToConstant:42].active = YES;

    self.uplinkStack = [[UIStackView alloc] init];
    self.uplinkStack.translatesAutoresizingMaskIntoConstraints = NO;
    self.uplinkStack.axis = UILayoutConstraintAxisHorizontal;
    self.uplinkStack.spacing = 8;
    [self.uplinkScroll addSubview:self.uplinkStack];

    [NSLayoutConstraint activateConstraints:@[
        [self.uplinkStack.topAnchor constraintEqualToAnchor:self.uplinkScroll.contentLayoutGuide.topAnchor],
        [self.uplinkStack.bottomAnchor constraintEqualToAnchor:self.uplinkScroll.contentLayoutGuide.bottomAnchor],
        [self.uplinkStack.leadingAnchor constraintEqualToAnchor:self.uplinkScroll.contentLayoutGuide.leadingAnchor],
        [self.uplinkStack.trailingAnchor constraintEqualToAnchor:self.uplinkScroll.contentLayoutGuide.trailingAnchor],
        [self.uplinkStack.heightAnchor constraintEqualToAnchor:self.uplinkScroll.frameLayoutGuide.heightAnchor],
    ]];

    [self.contentStack addArrangedSubview:self.uplinkScroll];

    self.egressSummaryLabel = [[UILabel alloc] init];
    self.egressSummaryLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.egressSummaryLabel.font = [AGTheme fontMono:11.5 weight:UIFontWeightMedium];
    self.egressSummaryLabel.textColor = [AGTheme textSecondary];
    self.egressSummaryLabel.hidden = YES;
    [self.contentStack addArrangedSubview:self.egressSummaryLabel];
}

- (UIControl *)makeBentoTileWithTitle:(NSString *)title
                               symbol:(NSString *)symbol
                                color:(UIColor *)color
                               action:(SEL)action
                             subOut:(UILabel **)subOut {
    UIControl *card = [[AGCardView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    [card addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];

    UIView *icon = [AGTheme makeIconTile:symbol color:color size:34];
    icon.userInteractionEnabled = NO;

    UILabel *t = [[UILabel alloc] init];
    t.translatesAutoresizingMaskIntoConstraints = NO;
    t.text = title;
    t.font = [AGTheme fontRounded:14.0 weight:UIFontWeightBold];
    t.textColor = [AGTheme textPrimary];
    t.userInteractionEnabled = NO;

    UILabel *s = [[UILabel alloc] init];
    s.translatesAutoresizingMaskIntoConstraints = NO;
    s.font = [AGTheme fontBody:12.0 weight:UIFontWeightRegular];
    s.textColor = [AGTheme textSecondary];
    s.lineBreakMode = NSLineBreakByTruncatingTail;
    s.userInteractionEnabled = NO;

    [card addSubview:icon];
    [card addSubview:t];
    [card addSubview:s];

    [NSLayoutConstraint activateConstraints:@[
        [icon.topAnchor constraintEqualToAnchor:card.topAnchor constant:13],
        [icon.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:13],
        [t.topAnchor constraintEqualToAnchor:icon.bottomAnchor constant:10],
        [t.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:13],
        [t.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12],
        [s.topAnchor constraintEqualToAnchor:t.bottomAnchor constant:2],
        [s.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:13],
        [s.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12],
        [s.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-13],
    ]];

    if (subOut) *subOut = s;
    return card;
}

- (void)buildBentoGrid {
    [self.contentStack addArrangedSubview:[AGTheme makeSectionHeader:AGL(@"快捷控制", @"QUICK CONTROLS")]];

    UILabel *s1, *s2, *s3, *s4;
    UIControl *t1 = [self makeBentoTileWithTitle:AGL(@"热点与无线", @"Hotspot & Radio")
                                          symbol:@"personalhotspot"
                                           color:[AGTheme accentEmerald]
                                          action:@selector(openHotspotSettings)
                                          subOut:&s1];
    UIControl *t2 = [self makeBentoTileWithTitle:AGL(@"活跃连接", @"NAT Sessions")
                                          symbol:@"arrow.left.arrow.right.circle.fill"
                                           color:[AGTheme accentBlue]
                                          action:@selector(openActiveSessions)
                                          subOut:&s2];
    UIControl *t3 = [self makeBentoTileWithTitle:AGL(@"Wi-Fi 频谱", @"Wi-Fi Radar")
                                          symbol:@"dot.radiowaves.left.and.right"
                                           color:[AGTheme accentCyan]
                                          action:@selector(openWiFiRadar)
                                          subOut:&s3];
    UIControl *t4 = [self makeBentoTileWithTitle:AGL(@"网关服务与内核", @"Services & XNU")
                                          symbol:@"slider.horizontal.3"
                                           color:[AGTheme accentViolet]
                                          action:@selector(openServices)
                                          subOut:&s4];

    self.tileHotspotSub = s1;
    self.tileSessionsSub = s2;
    self.tileWiFiSub = s3;
    self.tileServicesSub = s4;

    UIStackView *row1 = [[UIStackView alloc] initWithArrangedSubviews:@[t1, t2]];
    row1.axis = UILayoutConstraintAxisHorizontal;
    row1.distribution = UIStackViewDistributionFillEqually;
    row1.spacing = 12;

    UIStackView *row2 = [[UIStackView alloc] initWithArrangedSubviews:@[t3, t4]];
    row2.axis = UILayoutConstraintAxisHorizontal;
    row2.distribution = UIStackViewDistributionFillEqually;
    row2.spacing = 12;

    [self.contentStack addArrangedSubview:row1];
    [self.contentStack addArrangedSubview:row2];
}

- (void)buildClientsPreview {
    UIView *hdrRow = [[UIView alloc] init];
    hdrRow.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *hdr = [AGTheme makeSectionHeader:AGL(@"在线设备", @"CONNECTED CLIENTS")];
    self.clientsHeaderCount = [[UILabel alloc] init];
    self.clientsHeaderCount.translatesAutoresizingMaskIntoConstraints = NO;
    self.clientsHeaderCount.font = [AGTheme fontMono:12.0 weight:UIFontWeightSemibold];
    self.clientsHeaderCount.textColor = [AGTheme accentBlue];

    UIButton *allBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    allBtn.translatesAutoresizingMaskIntoConstraints = NO;
    allBtn.titleLabel.font = [AGTheme fontRounded:12.0 weight:UIFontWeightSemibold];
    [allBtn setTitle:AGL(@"全部 ›", @"All ›") forState:UIControlStateNormal];
    [allBtn addTarget:self action:@selector(jumpToClientsTab) forControlEvents:UIControlEventTouchUpInside];

    [hdrRow addSubview:hdr];
    [hdrRow addSubview:self.clientsHeaderCount];
    [hdrRow addSubview:allBtn];
    [NSLayoutConstraint activateConstraints:@[
        [hdr.leadingAnchor constraintEqualToAnchor:hdrRow.leadingAnchor constant:4],
        [hdr.topAnchor constraintEqualToAnchor:hdrRow.topAnchor],
        [hdr.bottomAnchor constraintEqualToAnchor:hdrRow.bottomAnchor],
        [self.clientsHeaderCount.leadingAnchor constraintEqualToAnchor:hdr.trailingAnchor constant:8],
        [self.clientsHeaderCount.centerYAnchor constraintEqualToAnchor:hdr.centerYAnchor],
        [allBtn.trailingAnchor constraintEqualToAnchor:hdrRow.trailingAnchor constant:-4],
        [allBtn.centerYAnchor constraintEqualToAnchor:hdr.centerYAnchor],
    ]];
    [self.contentStack addArrangedSubview:hdrRow];

    self.clientsCard = (AGCardView *)[AGTheme makeCardView];
    self.clientsListStack = [[UIStackView alloc] init];
    self.clientsListStack.translatesAutoresizingMaskIntoConstraints = NO;
    self.clientsListStack.axis = UILayoutConstraintAxisVertical;
    self.clientsListStack.spacing = 0;
    [self.clientsCard addSubview:self.clientsListStack];

    [NSLayoutConstraint activateConstraints:@[
        [self.clientsListStack.topAnchor constraintEqualToAnchor:self.clientsCard.topAnchor constant:4],
        [self.clientsListStack.leadingAnchor constraintEqualToAnchor:self.clientsCard.leadingAnchor],
        [self.clientsListStack.trailingAnchor constraintEqualToAnchor:self.clientsCard.trailingAnchor],
        [self.clientsListStack.bottomAnchor constraintEqualToAnchor:self.clientsCard.bottomAnchor constant:-4],
    ]];
    [self.contentStack addArrangedSubview:self.clientsCard];
}

#pragma mark - Render

- (void)onStoreUpdated {
    [self.refreshControl endRefreshing];
    [self renderState];
}

- (void)renderState {
    AGAppDataStore *store = [AGAppDataStore shared];
    BOOL reachable = store.daemonReachable;
    self.offlineCard.hidden = reachable;
    self.offlineDetailLabel.text = store.lastError ?: @"";

    NSDictionary *st = store.gatewayStatus ?: @{};
    NSDictionary *cfg = store.config ?: @{};
    NSDictionary *topo = store.topology;
    BOOL zh = AGAppIsZh();

    BOOL enabled = [st[@"enabled"] boolValue];
    BOOL hsActive = [st[@"hotspot_active"] boolValue];
    NSString *uplinkMode = st[@"uplink_mode"] ?: (cfg[@"uplink"][@"mode"] ?: @"auto");
    NSString *effectiveUp = st[@"effective_uplink"] ?: (st[@"resolved_uplink"] ?: @"");

    // Hero
    self.masterSwitch.on = enabled;
    self.masterSwitch.enabled = reachable;
    self.statusBeacon.backgroundColor = !reachable ? [AGTheme accentRose]
                                      : (enabled ? (hsActive ? [AGTheme accentEmerald] : [AGTheme accentBlue]) : [AGTheme textTertiary]);

    NSString *scenTitle = zh ? topo[@"scenario_zh"] : topo[@"scenario_en"];
    if (scenTitle.length == 0) {
        scenTitle = !reachable ? AGL(@"守护进程离线", @"Daemon Offline")
                  : (enabled ? AGL(@"网关运行中", @"Gateway Active") : AGL(@"网关已停用", @"Gateway Standby"));
    }
    self.scenarioTitleLabel.text = scenTitle;
    self.scenarioSubLabel.text = effectiveUp.length
        ? [NSString stringWithFormat:@"%@ · %@", AGUplinkModeTitle(uplinkMode), effectiveUp]
        : AGUplinkModeTitle(uplinkMode);

    // Hotspot pill
    NSString *hsStage = topo[@"hotspot_stage"];
    NSString *hsText = self.togglingHotspot
        ? AGL(@"正在切换热点…", @"Switching Hotspot…")
        : (hsActive ? AGL(@"个人热点 · 运行中", @"Hotspot · Active")
                    : (hsStage.length && ![hsStage isEqualToString:@"off"]
                       ? [NSString stringWithFormat:@"%@ · %@", AGL(@"个人热点", @"Hotspot"), AGHotspotStageTitle(hsStage)]
                       : AGL(@"个人热点 · 点击开启", @"Hotspot · Tap to Start")));
    UIColor *hsTint = hsActive ? [AGTheme accentEmerald] : [AGTheme textSecondary];
    UIButtonConfiguration *hsCfg = self.hotspotPillButton.configuration ?: [UIButtonConfiguration plainButtonConfiguration];
    hsCfg.attributedTitle = [[NSAttributedString alloc] initWithString:hsText attributes:@{
        NSFontAttributeName: [AGTheme fontRounded:13.0 weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName: hsTint,
    }];
    hsCfg.background.backgroundColor = [hsTint colorWithAlphaComponent:0.14];
    self.hotspotPillButton.configuration = hsCfg;
    self.hotspotPillButton.enabled = reachable && !self.togglingHotspot;

    // Pipeline
    [self.pipelineView applyTopology:topo];

    // Telemetry strip
    NSDictionary *traffic = topo[@"gateway"][@"traffic"] ?: @{};
    BOOL teleOn = [traffic[@"enabled"] boolValue] || [st[@"telemetry_enabled"] boolValue];
    if (teleOn) {
        self.speedDownLabel.text = [NSString stringWithFormat:@"↓ %@", AGFormatSpeed([traffic[@"down_bps"] unsignedLongLongValue])];
        self.speedUpLabel.text = [NSString stringWithFormat:@"↑ %@", AGFormatSpeed([traffic[@"up_bps"] unsignedLongLongValue])];
        [self.telemetryToggleButton setTitle:AGL(@"关闭测速", @"Stop Meter") forState:UIControlStateNormal];
        [self.telemetryToggleButton setTitleColor:[AGTheme textSecondary] forState:UIControlStateNormal];
    } else {
        self.speedDownLabel.text = AGL(@"实时测速已关闭", @"Live Meter Off");
        self.speedUpLabel.text = @"";
        [self.telemetryToggleButton setTitle:AGL(@"开启实时测速", @"Enable Meter") forState:UIControlStateNormal];
        [self.telemetryToggleButton setTitleColor:[AGTheme accentBlue] forState:UIControlStateNormal];
    }

    // Anomalies
    NSArray *anomalies = [topo[@"anomalies"] isKindOfClass:[NSArray class]] ? topo[@"anomalies"] : @[];
    if (anomalies.count > 0) {
        self.anomalyCard.hidden = NO;
        NSDictionary *first = anomalies.firstObject;
        NSString *msg = zh ? (first[@"zh"] ?: first[@"en"]) : (first[@"en"] ?: first[@"zh"]);
        if (anomalies.count > 1) {
            msg = [NSString stringWithFormat:@"%@ (+%lu)", msg, (unsigned long)(anomalies.count - 1)];
        }
        self.anomalyLabel.text = msg;
    } else {
        self.anomalyCard.hidden = YES;
    }

    // Uplink Mode Pills
    [self rebuildUplinkPillsWithCurrentMode:uplinkMode];

    // Egress summary
    NSDictionary *egress = topo[@"uplink"][@"egress"];
    if ([egress isKindOfClass:[NSDictionary class]] && [egress[@"public_ip"] length] > 0) {
        self.egressSummaryLabel.hidden = NO;
        NSString *badge = egress[@"country_badge"] ?: @"";
        NSString *isp = egress[@"isp"] ?: @"";
        NSString *nat = egress[@"nat_type"] ?: @"";
        self.egressSummaryLabel.text = [NSString stringWithFormat:@"  %@ %@ · %@%@",
                                        badge, egress[@"public_ip"], isp,
                                        nat.length ? [NSString stringWithFormat:@" · %@", nat] : @""];
    } else {
        self.egressSummaryLabel.hidden = YES;
    }

    // Bento subtitles
    self.tileHotspotSub.text = AGL(@"频段 · 密码 · 省电", @"Band · Password · Power");
    self.tileSessionsSub.text = AGL(@"PF NAT 状态表", @"Kernel PF States");
    self.tileWiFiSub.text = AGL(@"信道拥挤度扫描", @"Channel Congestion");
    NSArray *svcs = topo[@"gateway"][@"services"];
    self.tileServicesSub.text = svcs.count > 0
        ? [NSString stringWithFormat:AGL(@"%lu 项服务运行中", @"%lu Active Services"), (unsigned long)svcs.count]
        : AGL(@"NAT-PMP · DNS · IPv6", @"NAT-PMP · DNS · IPv6");

    // Clients preview
    [self renderClientsPreview:store.clients];
}

- (void)rebuildUplinkPillsWithCurrentMode:(NSString *)currentMode {
    for (UIView *v in self.uplinkStack.arrangedSubviews) {
        [self.uplinkStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    NSArray<NSArray<NSString *> *> *modes = @[
        @[@"auto",   AGL(@"自动", @"Auto"),       @"sparkles"],
        @[@"wifi",   @"Wi-Fi",                    @"wifi"],
        @[@"vpn",    @"VPN",                      @"lock.shield"],
        @[@"usb",    @"USB",                      @"cable.connector"],
        @[@"native", AGL(@"蜂窝默认", @"Cellular"), @"antenna.radiowaves.left.and.right"],
    ];

    NSUInteger idx = 0;
    for (NSArray<NSString *> *m in modes) {
        NSString *key = m[0];
        NSString *label = m[1];
        NSString *sym = m[2];
        BOOL selected = [currentMode isEqualToString:key];

        UIButtonConfiguration *bcfg = [UIButtonConfiguration plainButtonConfiguration];
        bcfg.contentInsets = NSDirectionalEdgeInsetsMake(0, 14, 0, 14);
        bcfg.imagePadding = 6;
        UIImageSymbolConfiguration *icfg = [UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold];
        bcfg.image = [UIImage systemImageNamed:sym withConfiguration:icfg];
        bcfg.attributedTitle = [[NSAttributedString alloc] initWithString:label attributes:@{
            NSFontAttributeName: [AGTheme fontRounded:13.0 weight:UIFontWeightSemibold],
            NSForegroundColorAttributeName: selected ? [UIColor whiteColor] : [AGTheme textPrimary],
        }];
        bcfg.baseForegroundColor = selected ? [UIColor whiteColor] : [AGTheme textSecondary];
        bcfg.background.backgroundColor = selected ? [AGTheme accentBlue] : [AGTheme cardColor];
        bcfg.background.cornerRadius = 13.0;
        if (!selected) {
            bcfg.background.strokeWidth = 0.75;
            bcfg.background.strokeColor = [AGTheme cardBorderColor];
        }
        UIButton *btn = [UIButton buttonWithConfiguration:bcfg primaryAction:nil];
        btn.tag = (NSInteger)idx;
        [btn addTarget:self action:@selector(uplinkModePillTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.uplinkStack addArrangedSubview:btn];
        idx++;
    }
}

- (void)renderClientsPreview:(NSArray<NSDictionary *> *)clients {
    for (UIView *v in self.clientsListStack.arrangedSubviews) {
        [self.clientsListStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    self.clientsHeaderCount.text = [NSString stringWithFormat:@"%lu", (unsigned long)clients.count];

    if (clients.count == 0) {
        UILabel *empty = [[UILabel alloc] init];
        empty.text = AGL(@"暂无已连接设备", @"No connected clients");
        empty.font = [AGTheme fontBody:13.5 weight:UIFontWeightMedium];
        empty.textColor = [AGTheme textTertiary];
        empty.textAlignment = NSTextAlignmentCenter;
        UIView *wrap = [[UIView alloc] init];
        [wrap addSubview:empty];
        empty.translatesAutoresizingMaskIntoConstraints = NO;
        [NSLayoutConstraint activateConstraints:@[
            [empty.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:22],
            [empty.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-22],
            [empty.centerXAnchor constraintEqualToAnchor:wrap.centerXAnchor],
        ]];
        [self.clientsListStack addArrangedSubview:wrap];
        return;
    }

    NSUInteger limit = MIN(clients.count, (NSUInteger)4);
    for (NSUInteger i = 0; i < limit; i++) {
        NSDictionary *c = clients[i];
        UIControl *row = [self makeClientPreviewRow:c showDivider:(i + 1 < limit)];
        row.tag = (NSInteger)i;
        [row addTarget:self action:@selector(jumpToClientsTab) forControlEvents:UIControlEventTouchUpInside];
        [self.clientsListStack addArrangedSubview:row];
    }
}

- (UIControl *)makeClientPreviewRow:(NSDictionary *)c showDivider:(BOOL)showDivider {
    UIControl *row = [[UIControl alloc] init];
    row.translatesAutoresizingMaskIntoConstraints = NO;

    BOOL blocked = [c[@"blocked"] boolValue];
    NSString *alias = c[@"alias"] ?: @"";
    NSString *host = c[@"hostname"] ?: @"";
    NSString *vendor = c[@"vendor"] ?: @"";
    NSString *ip = c[@"ip"] ?: @"";
    NSString *name = alias.length ? alias : (host.length ? host : (vendor.length ? vendor : ip));

    UIView *icon = [AGTheme makeIconTile:(blocked ? @"hand.raised.fill" : @"iphone")
                                   color:(blocked ? [AGTheme accentRose] : [AGTheme accentBlue])
                                    size:32];
    icon.userInteractionEnabled = NO;

    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.text = name;
    title.font = [AGTheme fontBody:14.0 weight:UIFontWeightSemibold];
    title.textColor = blocked ? [AGTheme accentRose] : [AGTheme textPrimary];
    title.userInteractionEnabled = NO;

    UILabel *sub = [[UILabel alloc] init];
    sub.translatesAutoresizingMaskIntoConstraints = NO;
    sub.text = ip;
    sub.font = [AGTheme fontMono:11.5 weight:UIFontWeightRegular];
    sub.textColor = [AGTheme textSecondary];
    sub.userInteractionEnabled = NO;

    uint64_t rxBps = [c[@"rx_bps"] unsignedLongLongValue];
    uint64_t txBps = [c[@"tx_bps"] unsignedLongLongValue];
    UILabel *right = [[UILabel alloc] init];
    right.translatesAutoresizingMaskIntoConstraints = NO;
    right.font = [AGTheme fontMono:11.5 weight:UIFontWeightMedium];
    right.textColor = blocked ? [AGTheme accentRose] : [AGTheme textSecondary];
    right.text = blocked ? AGL(@"已拦截", @"Blocked")
                         : ((rxBps + txBps > 0) ? AGFormatSpeed(rxBps + txBps) : @"›");
    right.userInteractionEnabled = NO;

    [row addSubview:icon];
    [row addSubview:title];
    [row addSubview:sub];
    [row addSubview:right];

    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:14],
        [icon.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [title.topAnchor constraintEqualToAnchor:row.topAnchor constant:10],
        [title.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:11],
        [title.trailingAnchor constraintLessThanOrEqualToAnchor:right.leadingAnchor constant:-8],
        [sub.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:2],
        [sub.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
        [sub.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:-10],
        [right.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-14],
        [right.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
    ]];

    if (showDivider) {
        UIView *sep = [[UIView alloc] init];
        sep.translatesAutoresizingMaskIntoConstraints = NO;
        sep.backgroundColor = [AGTheme separatorColor];
        [row addSubview:sep];
        [NSLayoutConstraint activateConstraints:@[
            [sep.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
            [sep.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-14],
            [sep.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
            [sep.heightAnchor constraintEqualToConstant:0.5],
        ]];
    }
    return row;
}

#pragma mark - Actions

- (void)manualRefresh {
    [[AGAppDataStore shared] refreshAllWithCompletion:nil];
}

- (void)masterSwitchChanged:(UISwitch *)sw {
    [AGTheme hapticMedium];
    BOOL target = sw.on;
    AGRpcAsync(@"config.set", @{ @"enabled": @(target) }, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
        if (err) {
            sw.on = !target;
            [AGTheme showToast:err inView:self.view isError:YES];
        } else {
            [AGTheme hapticSuccess];
            [[AGAppDataStore shared] refreshAllWithCompletion:nil];
        }
    });
}

- (void)toggleHotspotTapped {
    BOOL currentlyOn = [[AGAppDataStore shared].gatewayStatus[@"hotspot_active"] boolValue];
    BOOL target = !currentlyOn;
    [AGTheme hapticMedium];
    self.togglingHotspot = YES;
    [self renderState];

    AGRpcAsync(@"hotspot.set", @{ @"enabled": @(target) }, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
        self.togglingHotspot = NO;
        if (err) {
            [AGTheme showToast:err inView:self.view isError:YES];
            [self renderState];
            return;
        }
        [AGTheme hapticSuccess];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [[AGAppDataStore shared] refreshAllWithCompletion:nil];
        });
    });
}

- (void)toggleTelemetryTapped {
    BOOL on = [[AGAppDataStore shared].config[@"telemetry"][@"enabled"] boolValue];
    [AGTheme hapticLight];
    AGRpcAsync(@"config.set", @{ @"telemetry": @{ @"enabled": @(!on) } }, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
        if (err) {
            [AGTheme showToast:err inView:self.view isError:YES];
        } else {
            [[AGAppDataStore shared] refreshAllWithCompletion:nil];
        }
    });
}

- (void)uplinkModePillTapped:(UIButton *)sender {
    NSArray<NSString *> *modes = @[@"auto", @"wifi", @"vpn", @"usb", @"native"];
    if (sender.tag < 0 || sender.tag >= (NSInteger)modes.count) return;
    NSString *mode = modes[(NSUInteger)sender.tag];
    [AGTheme hapticLight];
    AGRpcAsync(@"config.set", @{ @"uplink": @{ @"mode": mode } }, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
        if (err) {
            [AGTheme showToast:err inView:self.view isError:YES];
        } else {
            [AGTheme hapticSuccess];
            [[AGAppDataStore shared] refreshAllWithCompletion:nil];
        }
    });
}

- (void)probeEgressTapped {
    if (self.probingEgress) return;
    self.probingEgress = YES;
    [self.egressProbeButton setTitle:AGL(@"检测中…", @"Probing…") forState:UIControlStateNormal];
    NSString *iface = [AGAppDataStore shared].gatewayStatus[@"effective_uplink"] ?: @"";
    NSDictionary *params = iface.length ? @{ @"interface": iface } : @{};
    AGRpcAsync(@"network.egress", params, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
        self.probingEgress = NO;
        [self.egressProbeButton setTitle:AGL(@"检测出口 IP", @"Check Egress") forState:UIControlStateNormal];
        if (err) {
            [AGTheme showToast:err inView:self.view isError:YES];
        } else {
            [AGTheme hapticSuccess];
            [[AGAppDataStore shared] refreshAllWithCompletion:nil];
        }
    });
}

- (void)openTopologyModal {
    AGTopologyModalController *vc = [[AGTopologyModalController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)openHotspotSettings {
    [self.navigationController pushViewController:[[AGHotspotSettingsController alloc] initWithStyle:UITableViewStyleInsetGrouped] animated:YES];
}

- (void)openActiveSessions {
    [self.navigationController pushViewController:[[AGSessionsController alloc] initWithStyle:UITableViewStyleInsetGrouped] animated:YES];
}

- (void)openWiFiRadar {
    [self.navigationController pushViewController:[[AGWiFiRadarController alloc] initWithStyle:UITableViewStyleInsetGrouped] animated:YES];
}

- (void)openServices {
    [self.navigationController pushViewController:[[AGServicesController alloc] initWithStyle:UITableViewStyleInsetGrouped] animated:YES];
}

- (void)jumpToClientsTab {
    self.tabBarController.selectedIndex = 1;
}

@end
