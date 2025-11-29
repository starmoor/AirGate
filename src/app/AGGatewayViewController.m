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
#import "AGVisualWidgets.h"

@interface AGGatewayViewController ()
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIRefreshControl *refreshControl;
@property (nonatomic, strong) UIStackView *contentStack;

// Offline
@property (nonatomic, strong) AGCardView *offlineCard;
@property (nonatomic, strong) UILabel *offlineDetailLabel;

// Hero Control Center Card
@property (nonatomic, strong) AGCardView *heroCard;
@property (nonatomic, strong) UIView *statusDot;
@property (nonatomic, strong) UILabel *scenarioTitleLabel;
@property (nonatomic, strong) UILabel *scenarioMetaLabel;
@property (nonatomic, strong) AGCapsuleToggle *engineToggle;
@property (nonatomic, strong) AGCapsuleToggle *hotspotToggle;
@property (nonatomic, strong) AGFlowPipelineView *pipelineView;
@property (nonatomic, strong) AGSparklineView *sparklineView;
@property (nonatomic, strong) UILabel *speedDownLabel;
@property (nonatomic, strong) UILabel *speedUpLabel;
@property (nonatomic, strong) UIButton *telemetryBtn;

// Anomaly
@property (nonatomic, strong) AGCardView *anomalyCard;
@property (nonatomic, strong) UILabel *anomalyLabel;

// Uplink Rail & Egress
@property (nonatomic, strong) UIScrollView *uplinkScroll;
@property (nonatomic, strong) UIStackView *uplinkStack;
@property (nonatomic, strong) AGCardView *egressCard;
@property (nonatomic, strong) UILabel *egressTitleLabel;
@property (nonatomic, strong) UILabel *egressSubLabel;
@property (nonatomic, strong) AGPillLabel *egressNatPill;

// Bento 2x2
@property (nonatomic, strong) UILabel *tileHotspotSub;
@property (nonatomic, strong) UILabel *tileSessionsSub;
@property (nonatomic, strong) UILabel *tileWiFiSub;
@property (nonatomic, strong) UILabel *tileServicesSub;

// Clients Card
@property (nonatomic, strong) AGCardView *clientsCard;
@property (nonatomic, strong) UIStackView *clientsStack;

@property (nonatomic, assign) BOOL togglingHotspot;
@property (nonatomic, assign) BOOL probingEgress;
@end

@implementation AGGatewayViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"AirGate";
    self.view.backgroundColor = [AGTheme canvasColor];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;

    UIBarButtonItem *topoBtn = [[UIBarButtonItem alloc] initWithImage:AGProSymbol(@"point.3.connected.trianglepath.dotted", 17, UIImageSymbolWeightMedium, [AGTheme accentBlue])
                                                                style:UIBarButtonItemStylePlain
                                                               target:self
                                                               action:@selector(openTopologyModal)];
    UIBarButtonItem *refBtn = [[UIBarButtonItem alloc] initWithImage:AGProSymbol(@"arrow.clockwise", 16, UIImageSymbolWeightMedium, [AGTheme accentBlue])
                                                               style:UIBarButtonItemStylePlain
                                                              target:self
                                                              action:@selector(manualRefresh)];
    self.navigationItem.rightBarButtonItems = @[refBtn, topoBtn];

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
    self.contentStack.spacing = 18;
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
    self.offlineCard = [[AGCardView alloc] init];
    self.offlineCard.customBorderColor = [[AGTheme accentRose] colorWithAlphaComponent:0.5];
    self.offlineCard.hidden = YES;

    UIView *badge = [AGTheme makeIconBadge:@"exclamationmark.triangle.fill" color:[AGTheme accentRose] size:36];
    UILabel *t = [[UILabel alloc] init];
    t.translatesAutoresizingMaskIntoConstraints = NO;
    t.text = AGL(@"airgated 未响应", @"airgated Unreachable");
    t.font = [AGTheme fontRounded:15 weight:UIFontWeightBold];
    t.textColor = [AGTheme accentRose];

    self.offlineDetailLabel = [[UILabel alloc] init];
    self.offlineDetailLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.offlineDetailLabel.font = [AGTheme fontMono:11.5 weight:UIFontWeightRegular];
    self.offlineDetailLabel.textColor = [AGTheme textSecondary];
    self.offlineDetailLabel.numberOfLines = 2;

    [self.offlineCard addSubview:badge];
    [self.offlineCard addSubview:t];
    [self.offlineCard addSubview:self.offlineDetailLabel];
    [NSLayoutConstraint activateConstraints:@[
        [badge.leadingAnchor constraintEqualToAnchor:self.offlineCard.leadingAnchor constant:14],
        [badge.centerYAnchor constraintEqualToAnchor:self.offlineCard.centerYAnchor],
        [t.topAnchor constraintEqualToAnchor:self.offlineCard.topAnchor constant:12],
        [t.leadingAnchor constraintEqualToAnchor:badge.trailingAnchor constant:12],
        [t.trailingAnchor constraintEqualToAnchor:self.offlineCard.trailingAnchor constant:-14],
        [self.offlineDetailLabel.topAnchor constraintEqualToAnchor:t.bottomAnchor constant:2],
        [self.offlineDetailLabel.leadingAnchor constraintEqualToAnchor:t.leadingAnchor],
        [self.offlineDetailLabel.trailingAnchor constraintEqualToAnchor:t.trailingAnchor],
        [self.offlineDetailLabel.bottomAnchor constraintEqualToAnchor:self.offlineCard.bottomAnchor constant:-12],
    ]];
    [self.contentStack addArrangedSubview:self.offlineCard];
}

- (void)buildHeroCard {
    self.heroCard = [[AGCardView alloc] init];

    self.statusDot = [[UIView alloc] init];
    self.statusDot.translatesAutoresizingMaskIntoConstraints = NO;
    self.statusDot.layer.cornerRadius = 4.5;

    self.scenarioTitleLabel = [[UILabel alloc] init];
    self.scenarioTitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.scenarioTitleLabel.font = [AGTheme fontTitle:19.0];
    self.scenarioTitleLabel.textColor = [AGTheme textPrimary];

    self.scenarioMetaLabel = [[UILabel alloc] init];
    self.scenarioMetaLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.scenarioMetaLabel.font = [AGTheme fontMono:11.5 weight:UIFontWeightMedium];
    self.scenarioMetaLabel.textColor = [AGTheme textSecondary];

    // Control-Center Dual Capsules
    self.engineToggle = [[AGCapsuleToggle alloc] init];
    [self.engineToggle addTarget:self action:@selector(toggleEngineTapped) forControlEvents:UIControlEventTouchUpInside];

    self.hotspotToggle = [[AGCapsuleToggle alloc] init];
    [self.hotspotToggle addTarget:self action:@selector(toggleHotspotTapped) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *capsuleRow = [[UIStackView alloc] initWithArrangedSubviews:@[self.engineToggle, self.hotspotToggle]];
    capsuleRow.translatesAutoresizingMaskIntoConstraints = NO;
    capsuleRow.axis = UILayoutConstraintAxisHorizontal;
    capsuleRow.distribution = UIStackViewDistributionFillEqually;
    capsuleRow.spacing = 10;

    // Pipeline
    self.pipelineView = [[AGFlowPipelineView alloc] init];
    __weak typeof(self) weakSelf = self;
    self.pipelineView.onTapPipeline = ^{ [weakSelf openTopologyModal]; };
    self.pipelineView.onTapNode = ^(NSString *nodeKey) {
        if ([nodeKey isEqualToString:@"clients"]) weakSelf.tabBarController.selectedIndex = 1;
        else [weakSelf openTopologyModal];
    };

    UIView *div = [AGTheme makeDivider];

    // Live Sparkline + Throughput
    self.sparklineView = [[AGSparklineView alloc] init];

    self.speedDownLabel = [[UILabel alloc] init];
    self.speedDownLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.speedDownLabel.font = [AGTheme fontTabular:13.5 weight:UIFontWeightBold];
    self.speedDownLabel.textColor = [AGTheme accentEmerald];

    self.speedUpLabel = [[UILabel alloc] init];
    self.speedUpLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.speedUpLabel.font = [AGTheme fontTabular:13.5 weight:UIFontWeightSemibold];
    self.speedUpLabel.textColor = [AGTheme accentBlue];

    UIButtonConfiguration *tcfg = [UIButtonConfiguration plainButtonConfiguration];
    tcfg.contentInsets = NSDirectionalEdgeInsetsMake(4, 8, 4, 8);
    self.telemetryBtn = [UIButton buttonWithConfiguration:tcfg primaryAction:nil];
    self.telemetryBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [self.telemetryBtn addTarget:self action:@selector(toggleTelemetryTapped) forControlEvents:UIControlEventTouchUpInside];

    [self.heroCard addSubview:self.statusDot];
    [self.heroCard addSubview:self.scenarioTitleLabel];
    [self.heroCard addSubview:self.scenarioMetaLabel];
    [self.heroCard addSubview:capsuleRow];
    [self.heroCard addSubview:self.pipelineView];
    [self.heroCard addSubview:div];
    [self.heroCard addSubview:self.sparklineView];
    [self.heroCard addSubview:self.speedDownLabel];
    [self.heroCard addSubview:self.speedUpLabel];
    [self.heroCard addSubview:self.telemetryBtn];

    [NSLayoutConstraint activateConstraints:@[
        [self.statusDot.leadingAnchor constraintEqualToAnchor:self.heroCard.leadingAnchor constant:16],
        [self.statusDot.centerYAnchor constraintEqualToAnchor:self.scenarioTitleLabel.centerYAnchor],
        [self.statusDot.widthAnchor constraintEqualToConstant:9],
        [self.statusDot.heightAnchor constraintEqualToConstant:9],

        [self.scenarioTitleLabel.topAnchor constraintEqualToAnchor:self.heroCard.topAnchor constant:16],
        [self.scenarioTitleLabel.leadingAnchor constraintEqualToAnchor:self.statusDot.trailingAnchor constant:8],
        [self.scenarioTitleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.heroCard.trailingAnchor constant:-16],

        [self.scenarioMetaLabel.topAnchor constraintEqualToAnchor:self.scenarioTitleLabel.bottomAnchor constant:2],
        [self.scenarioMetaLabel.leadingAnchor constraintEqualToAnchor:self.scenarioTitleLabel.leadingAnchor],
        [self.scenarioMetaLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.heroCard.trailingAnchor constant:-16],

        [capsuleRow.topAnchor constraintEqualToAnchor:self.scenarioMetaLabel.bottomAnchor constant:14],
        [capsuleRow.leadingAnchor constraintEqualToAnchor:self.heroCard.leadingAnchor constant:14],
        [capsuleRow.trailingAnchor constraintEqualToAnchor:self.heroCard.trailingAnchor constant:-14],

        [self.pipelineView.topAnchor constraintEqualToAnchor:capsuleRow.bottomAnchor constant:14],
        [self.pipelineView.leadingAnchor constraintEqualToAnchor:self.heroCard.leadingAnchor constant:12],
        [self.pipelineView.trailingAnchor constraintEqualToAnchor:self.heroCard.trailingAnchor constant:-12],

        [div.topAnchor constraintEqualToAnchor:self.pipelineView.bottomAnchor constant:12],
        [div.leadingAnchor constraintEqualToAnchor:self.heroCard.leadingAnchor constant:16],
        [div.trailingAnchor constraintEqualToAnchor:self.heroCard.trailingAnchor constant:-16],

        [self.sparklineView.topAnchor constraintEqualToAnchor:div.bottomAnchor constant:10],
        [self.sparklineView.leadingAnchor constraintEqualToAnchor:self.heroCard.leadingAnchor constant:14],
        [self.sparklineView.trailingAnchor constraintEqualToAnchor:self.heroCard.trailingAnchor constant:-14],
        [self.sparklineView.heightAnchor constraintEqualToConstant:44],

        [self.speedDownLabel.topAnchor constraintEqualToAnchor:self.sparklineView.bottomAnchor constant:8],
        [self.speedDownLabel.leadingAnchor constraintEqualToAnchor:self.heroCard.leadingAnchor constant:16],
        [self.speedDownLabel.bottomAnchor constraintEqualToAnchor:self.heroCard.bottomAnchor constant:-12],

        [self.speedUpLabel.centerYAnchor constraintEqualToAnchor:self.speedDownLabel.centerYAnchor],
        [self.speedUpLabel.leadingAnchor constraintEqualToAnchor:self.speedDownLabel.trailingAnchor constant:14],

        [self.telemetryBtn.centerYAnchor constraintEqualToAnchor:self.speedDownLabel.centerYAnchor],
        [self.telemetryBtn.trailingAnchor constraintEqualToAnchor:self.heroCard.trailingAnchor constant:-12],
    ]];

    [self.contentStack addArrangedSubview:self.heroCard];
}

- (void)buildAnomalyBanner {
    self.anomalyCard = [[AGCardView alloc] init];
    self.anomalyCard.interactive = YES;
    self.anomalyCard.customBorderColor = [[AGTheme accentAmber] colorWithAlphaComponent:0.55];
    self.anomalyCard.hidden = YES;
    [self.anomalyCard addTarget:self action:@selector(openTopologyModal) forControlEvents:UIControlEventTouchUpInside];

    UIImageView *iv = [[UIImageView alloc] initWithImage:AGProSymbol(@"exclamationmark.circle.fill", 18, UIImageSymbolWeightSemibold, [AGTheme accentAmber])];
    iv.translatesAutoresizingMaskIntoConstraints = NO;
    iv.userInteractionEnabled = NO;

    self.anomalyLabel = [[UILabel alloc] init];
    self.anomalyLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.anomalyLabel.font = [AGTheme fontBody:13.0 weight:UIFontWeightMedium];
    self.anomalyLabel.textColor = [AGTheme textPrimary];
    self.anomalyLabel.numberOfLines = 0;
    self.anomalyLabel.userInteractionEnabled = NO;

    [self.anomalyCard addSubview:iv];
    [self.anomalyCard addSubview:self.anomalyLabel];
    [NSLayoutConstraint activateConstraints:@[
        [iv.leadingAnchor constraintEqualToAnchor:self.anomalyCard.leadingAnchor constant:14],
        [iv.centerYAnchor constraintEqualToAnchor:self.anomalyCard.centerYAnchor],
        [self.anomalyLabel.topAnchor constraintEqualToAnchor:self.anomalyCard.topAnchor constant:11],
        [self.anomalyLabel.bottomAnchor constraintEqualToAnchor:self.anomalyCard.bottomAnchor constant:-11],
        [self.anomalyLabel.leadingAnchor constraintEqualToAnchor:iv.trailingAnchor constant:10],
        [self.anomalyLabel.trailingAnchor constraintEqualToAnchor:self.anomalyCard.trailingAnchor constant:-14],
    ]];
    [self.contentStack addArrangedSubview:self.anomalyCard];
}

- (void)buildUplinkSection {
    UIView *hdr = [AGTheme makeSectionHeaderRow:AGL(@"出口路由", @"UPLINK ROUTING")
                                    actionTitle:AGL(@"探测公网 IP", @"Probe Egress")
                                         target:self
                                         action:@selector(probeEgressTapped)];
    [self.contentStack addArrangedSubview:hdr];

    self.uplinkScroll = [[UIScrollView alloc] init];
    self.uplinkScroll.translatesAutoresizingMaskIntoConstraints = NO;
    self.uplinkScroll.showsHorizontalScrollIndicator = NO;
    [self.uplinkScroll.heightAnchor constraintEqualToConstant:40].active = YES;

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

    // Egress compact pro card (shown when cached)
    self.egressCard = [[AGCardView alloc] init];
    self.egressCard.interactive = YES;
    self.egressCard.hidden = YES;
    [self.egressCard addTarget:self action:@selector(probeEgressTapped) forControlEvents:UIControlEventTouchUpInside];

    self.egressTitleLabel = [[UILabel alloc] init];
    self.egressTitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.egressTitleLabel.font = [AGTheme fontMono:13.5 weight:UIFontWeightSemibold];
    self.egressTitleLabel.textColor = [AGTheme textPrimary];
    self.egressTitleLabel.userInteractionEnabled = NO;

    self.egressSubLabel = [[UILabel alloc] init];
    self.egressSubLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.egressSubLabel.font = [AGTheme fontBody:12.0 weight:UIFontWeightRegular];
    self.egressSubLabel.textColor = [AGTheme textSecondary];
    self.egressSubLabel.userInteractionEnabled = NO;

    self.egressNatPill = [AGPillLabel pillWithText:@"" color:[AGTheme accentEmerald]];
    self.egressNatPill.userInteractionEnabled = NO;

    [self.egressCard addSubview:self.egressTitleLabel];
    [self.egressCard addSubview:self.egressSubLabel];
    [self.egressCard addSubview:self.egressNatPill];
    [NSLayoutConstraint activateConstraints:@[
        [self.egressTitleLabel.topAnchor constraintEqualToAnchor:self.egressCard.topAnchor constant:12],
        [self.egressTitleLabel.leadingAnchor constraintEqualToAnchor:self.egressCard.leadingAnchor constant:16],
        [self.egressTitleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.egressNatPill.leadingAnchor constant:-8],
        [self.egressSubLabel.topAnchor constraintEqualToAnchor:self.egressTitleLabel.bottomAnchor constant:2],
        [self.egressSubLabel.leadingAnchor constraintEqualToAnchor:self.egressTitleLabel.leadingAnchor],
        [self.egressSubLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.egressCard.trailingAnchor constant:-16],
        [self.egressSubLabel.bottomAnchor constraintEqualToAnchor:self.egressCard.bottomAnchor constant:-12],
        [self.egressNatPill.trailingAnchor constraintEqualToAnchor:self.egressCard.trailingAnchor constant:-14],
        [self.egressNatPill.centerYAnchor constraintEqualToAnchor:self.egressTitleLabel.centerYAnchor],
    ]];
    [self.contentStack addArrangedSubview:self.egressCard];
}

- (AGCardView *)makeBentoCard:(NSString *)title symbol:(NSString *)symbol color:(UIColor *)color action:(SEL)action subOut:(UILabel **)subOut {
    AGCardView *card = [[AGCardView alloc] init];
    card.interactive = YES;
    [card addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];

    UIView *badge = [AGTheme makeIconBadge:symbol color:color size:34];

    UILabel *t = [[UILabel alloc] init];
    t.translatesAutoresizingMaskIntoConstraints = NO;
    t.text = title;
    t.font = [AGTheme fontRounded:14.5 weight:UIFontWeightBold];
    t.textColor = [AGTheme textPrimary];
    t.userInteractionEnabled = NO;

    UILabel *s = [[UILabel alloc] init];
    s.translatesAutoresizingMaskIntoConstraints = NO;
    s.font = [AGTheme fontBody:12.0 weight:UIFontWeightRegular];
    s.textColor = [AGTheme textSecondary];
    s.userInteractionEnabled = NO;

    [card addSubview:badge];
    [card addSubview:t];
    [card addSubview:s];
    [NSLayoutConstraint activateConstraints:@[
        [badge.topAnchor constraintEqualToAnchor:card.topAnchor constant:14],
        [badge.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
        [t.topAnchor constraintEqualToAnchor:badge.bottomAnchor constant:11],
        [t.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
        [t.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12],
        [s.topAnchor constraintEqualToAnchor:t.bottomAnchor constant:2],
        [s.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
        [s.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12],
        [s.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-14],
    ]];
    if (subOut) *subOut = s;
    return card;
}

- (void)buildBentoGrid {
    [self.contentStack addArrangedSubview:[AGTheme makeSectionHeaderRow:AGL(@"专业模块", @"MODULES") actionTitle:nil target:nil action:nil]];

    UILabel *s1, *s2, *s3, *s4;
    AGCardView *c1 = [self makeBentoCard:AGL(@"热点与无线", @"Hotspot & Radio") symbol:@"personalhotspot" color:[AGTheme accentEmerald] action:@selector(openHotspotSettings) subOut:&s1];
    AGCardView *c2 = [self makeBentoCard:AGL(@"活跃会话", @"NAT Sessions") symbol:@"arrow.left.arrow.right.circle.fill" color:[AGTheme accentBlue] action:@selector(openActiveSessions) subOut:&s2];
    AGCardView *c3 = [self makeBentoCard:AGL(@"Wi-Fi 雷达", @"Wi-Fi Radar") symbol:@"dot.radiowaves.left.and.right" color:[AGTheme accentCyan] action:@selector(openWiFiRadar) subOut:&s3];
    AGCardView *c4 = [self makeBentoCard:AGL(@"服务与内核", @"Services & XNU") symbol:@"slider.horizontal.3" color:[AGTheme accentViolet] action:@selector(openServices) subOut:&s4];
    self.tileHotspotSub = s1; self.tileSessionsSub = s2; self.tileWiFiSub = s3; self.tileServicesSub = s4;

    UIStackView *r1 = [[UIStackView alloc] initWithArrangedSubviews:@[c1, c2]];
    r1.axis = UILayoutConstraintAxisHorizontal; r1.distribution = UIStackViewDistributionFillEqually; r1.spacing = 12;
    UIStackView *r2 = [[UIStackView alloc] initWithArrangedSubviews:@[c3, c4]];
    r2.axis = UILayoutConstraintAxisHorizontal; r2.distribution = UIStackViewDistributionFillEqually; r2.spacing = 12;

    [self.contentStack addArrangedSubview:r1];
    [self.contentStack addArrangedSubview:r2];
}

- (void)buildClientsPreview {
    UIView *hdr = [AGTheme makeSectionHeaderRow:AGL(@"在线设备", @"CONNECTED CLIENTS")
                                    actionTitle:AGL(@"管理全部 ›", @"All ›")
                                         target:self
                                         action:@selector(jumpToClientsTab)];
    [self.contentStack addArrangedSubview:hdr];

    self.clientsCard = [[AGCardView alloc] init];
    self.clientsStack = [[UIStackView alloc] init];
    self.clientsStack.translatesAutoresizingMaskIntoConstraints = NO;
    self.clientsStack.axis = UILayoutConstraintAxisVertical;
    [self.clientsCard addSubview:self.clientsStack];
    [NSLayoutConstraint activateConstraints:@[
        [self.clientsStack.topAnchor constraintEqualToAnchor:self.clientsCard.topAnchor constant:4],
        [self.clientsStack.leadingAnchor constraintEqualToAnchor:self.clientsCard.leadingAnchor],
        [self.clientsStack.trailingAnchor constraintEqualToAnchor:self.clientsCard.trailingAnchor],
        [self.clientsStack.bottomAnchor constraintEqualToAnchor:self.clientsCard.bottomAnchor constant:-4],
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

    self.statusDot.backgroundColor = !reachable ? [AGTheme accentRose]
                                   : (enabled ? (hsActive ? [AGTheme accentEmerald] : [AGTheme accentBlue]) : [AGTheme textTertiary]);

    NSString *scenTitle = zh ? topo[@"scenario_zh"] : topo[@"scenario_en"];
    if (scenTitle.length == 0) {
        scenTitle = !reachable ? AGL(@"守护进程离线", @"Daemon Offline")
                  : (enabled ? AGL(@"网关运行中", @"Gateway Active") : AGL(@"网关已停用", @"Gateway Standby"));
    }
    self.scenarioTitleLabel.text = scenTitle;
    self.scenarioMetaLabel.text = effectiveUp.length
        ? [NSString stringWithFormat:@"%@ · %@", AGUplinkModeTitle(uplinkMode), effectiveUp]
        : AGUplinkModeTitle(uplinkMode);

    // Control Center Capsules
    [self.engineToggle configureTitle:AGL(@"AirGate 引擎", @"AirGate Core")
                             subtitle:(enabled ? AGL(@"运行中", @"Active") : AGL(@"已停用", @"Off"))
                               symbol:@"power"
                               active:enabled
                          activeColor:[AGTheme accentEmerald]];
    self.engineToggle.enabled = reachable;

    NSString *hsSub = self.togglingHotspot ? AGL(@"切换中…", @"Switching…")
                    : (hsActive ? @"bridge100" : AGL(@"点击开启", @"Tap to Start"));
    [self.hotspotToggle configureTitle:AGL(@"个人热点", @"Hotspot")
                              subtitle:hsSub
                                symbol:@"personalhotspot"
                                active:hsActive
                           activeColor:[AGTheme accentBlue]];
    self.hotspotToggle.enabled = reachable && !self.togglingHotspot;

    // Pipeline
    [self.pipelineView applyTopology:topo];

    // Telemetry + Sparkline
    NSDictionary *traffic = topo[@"gateway"][@"traffic"] ?: @{};
    BOOL teleOn = [traffic[@"enabled"] boolValue] || [st[@"telemetry_enabled"] boolValue];
    uint64_t downBps = [traffic[@"down_bps"] unsignedLongLongValue];
    uint64_t upBps   = [traffic[@"up_bps"] unsignedLongLongValue];
    if (teleOn) {
        self.sparklineView.hidden = NO;
        [self.sparklineView pushDownBps:downBps upBps:upBps];
        self.speedDownLabel.text = [NSString stringWithFormat:@"↓ %@", AGFormatSpeed(downBps)];
        self.speedUpLabel.text   = [NSString stringWithFormat:@"↑ %@", AGFormatSpeed(upBps)];
    } else {
        self.sparklineView.hidden = YES;
        [self.sparklineView clearHistory];
        self.speedDownLabel.text = AGL(@"实时波形已关闭", @"Live Waveform Off");
        self.speedUpLabel.text   = @"";
    }
    UIButtonConfiguration *tcfg = self.telemetryBtn.configuration;
    tcfg.attributedTitle = [[NSAttributedString alloc] initWithString:(teleOn ? AGL(@"暂停测速", @"Pause") : AGL(@"开启实时波形", @"Enable Meter"))
                                                           attributes:@{
        NSFontAttributeName: [AGTheme fontRounded:12.0 weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName: teleOn ? [AGTheme textSecondary] : [AGTheme accentBlue],
    }];
    self.telemetryBtn.configuration = tcfg;

    // Anomaly
    NSArray *anomalies = [topo[@"anomalies"] isKindOfClass:[NSArray class]] ? topo[@"anomalies"] : @[];
    if (anomalies.count > 0) {
        self.anomalyCard.hidden = NO;
        NSDictionary *first = anomalies.firstObject;
        NSString *msg = zh ? (first[@"zh"] ?: first[@"en"]) : (first[@"en"] ?: first[@"zh"]);
        if (anomalies.count > 1) msg = [NSString stringWithFormat:@"%@ (+%lu)", msg, (unsigned long)(anomalies.count - 1)];
        self.anomalyLabel.text = msg;
    } else {
        self.anomalyCard.hidden = YES;
    }

    // Uplink Pills
    [self rebuildUplinkPills:uplinkMode];

    // Egress Card
    NSDictionary *egress = topo[@"uplink"][@"egress"];
    if ([egress isKindOfClass:[NSDictionary class]] && [egress[@"public_ip"] length] > 0) {
        self.egressCard.hidden = NO;
        self.egressTitleLabel.text = [NSString stringWithFormat:@"%@ %@", egress[@"country_badge"] ?: @"🌐", egress[@"public_ip"]];
        self.egressSubLabel.text = [NSString stringWithFormat:@"%@ · %@", egress[@"isp"] ?: @"--", egress[@"asn"] ?: @""];
        NSString *nat = egress[@"nat_type"] ?: @"";
        self.egressNatPill.hidden = (nat.length == 0);
        if (nat.length) {
            BOOL sym = [[nat lowercaseString] containsString:@"symmetric"];
            [self.egressNatPill applyText:nat color:(sym ? [AGTheme accentAmber] : [AGTheme accentEmerald])];
        }
    } else {
        self.egressCard.hidden = YES;
    }

    // Bento subtitles
    self.tileHotspotSub.text = AGL(@"频段 · 密码 · 省电", @"Band · Password · Power");
    self.tileSessionsSub.text = @"XNU /dev/pf NAT";
    self.tileWiFiSub.text = AGL(@"信道拥挤度分析", @"Spectrum Congestion");
    NSArray *svcs = topo[@"gateway"][@"services"];
    self.tileServicesSub.text = svcs.count > 0
        ? [NSString stringWithFormat:AGL(@"%lu 项服务活跃", @"%lu Active"), (unsigned long)svcs.count]
        : @"NAT-PMP · DNS · IPv6";

    // Clients
    [self renderClients:store.clients];
}

- (void)rebuildUplinkPills:(NSString *)currentMode {
    for (UIView *v in self.uplinkStack.arrangedSubviews) {
        [self.uplinkStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    NSArray<NSArray<NSString *> *> *modes = @[
        @[@"auto",   AGL(@"自动", @"Auto"),       @"sparkles"],
        @[@"wifi",   @"Wi-Fi",                    @"wifi"],
        @[@"vpn",    @"VPN",                      @"lock.shield.fill"],
        @[@"usb",    @"USB",                      @"cable.connector"],
        @[@"native", AGL(@"蜂窝", @"Cellular"),   @"antenna.radiowaves.left.and.right"],
    ];
    NSUInteger idx = 0;
    for (NSArray<NSString *> *m in modes) {
        BOOL sel = [currentMode isEqualToString:m[0]];
        UIButtonConfiguration *bcfg = [UIButtonConfiguration plainButtonConfiguration];
        bcfg.contentInsets = NSDirectionalEdgeInsetsMake(0, 14, 0, 14);
        bcfg.imagePadding = 6;
        bcfg.image = AGProSymbol(m[2], 12, UIImageSymbolWeightSemibold, sel ? [UIColor whiteColor] : [AGTheme textSecondary]);
        bcfg.attributedTitle = [[NSAttributedString alloc] initWithString:m[1] attributes:@{
            NSFontAttributeName: [AGTheme fontRounded:13.0 weight:UIFontWeightSemibold],
            NSForegroundColorAttributeName: sel ? [UIColor whiteColor] : [AGTheme textPrimary],
        }];
        bcfg.background.backgroundColor = sel ? [AGTheme accentBlue] : [AGTheme cardColor];
        bcfg.background.cornerRadius = 13.0;
        if (!sel) {
            bcfg.background.strokeWidth = 0.5;
            bcfg.background.strokeColor = [AGTheme cardBorderColor];
        }
        UIButton *btn = [UIButton buttonWithConfiguration:bcfg primaryAction:nil];
        btn.tag = (NSInteger)idx++;
        [btn addTarget:self action:@selector(uplinkModePillTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.uplinkStack addArrangedSubview:btn];
    }
}

- (void)renderClients:(NSArray<NSDictionary *> *)clients {
    for (UIView *v in self.clientsStack.arrangedSubviews) {
        [self.clientsStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    if (clients.count == 0) {
        UILabel *empty = [[UILabel alloc] init];
        empty.text = AGL(@"暂无已连接设备", @"No connected clients");
        empty.font = [AGTheme fontBody:13.5 weight:UIFontWeightMedium];
        empty.textColor = [AGTheme textTertiary];
        empty.textAlignment = NSTextAlignmentCenter;
        UIView *wrap = [[UIView alloc] init];
        empty.translatesAutoresizingMaskIntoConstraints = NO;
        [wrap addSubview:empty];
        [NSLayoutConstraint activateConstraints:@[
            [empty.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:20],
            [empty.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-20],
            [empty.centerXAnchor constraintEqualToAnchor:wrap.centerXAnchor],
        ]];
        [self.clientsStack addArrangedSubview:wrap];
        return;
    }

    NSUInteger limit = MIN(clients.count, (NSUInteger)4);
    for (NSUInteger i = 0; i < limit; i++) {
        NSDictionary *c = clients[i];
        BOOL blocked = [c[@"blocked"] boolValue];
        NSString *name = [c[@"alias"] length] ? c[@"alias"] : ([c[@"hostname"] length] ? c[@"hostname"] : ([c[@"vendor"] length] ? c[@"vendor"] : (c[@"ip"] ?: @"")));
        uint64_t spd = [c[@"rx_bps"] unsignedLongLongValue] + [c[@"tx_bps"] unsignedLongLongValue];
        NSString *val = blocked ? AGL(@"已拦截", @"Blocked") : (spd > 0 ? AGFormatSpeed(spd) : nil);
        AGProRow *row = [AGProRow rowWithTitle:name
                                      subtitle:c[@"ip"]
                                        symbol:(blocked ? @"hand.raised.fill" : @"laptopcomputer.and.iphone")
                                   symbolColor:(blocked ? [AGTheme accentRose] : [AGTheme accentBlue])
                                         value:val
                                   showChevron:YES
                                   showDivider:(i + 1 < limit)];
        if (blocked) row.valueLabel.textColor = [AGTheme accentRose];
        [row addTarget:self action:@selector(jumpToClientsTab) forControlEvents:UIControlEventTouchUpInside];
        [self.clientsStack addArrangedSubview:row];
    }
}

#pragma mark - Actions

- (void)manualRefresh { [[AGAppDataStore shared] refreshAllWithCompletion:nil]; }

- (void)toggleEngineTapped {
    [AGTheme hapticMedium];
    BOOL cur = [[AGAppDataStore shared].gatewayStatus[@"enabled"] boolValue];
    AGRpcAsync(@"config.set", @{ @"enabled": @(!cur) }, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
        if (err) [AGTheme showToast:err inView:self.view isError:YES];
        else { [AGTheme hapticSuccess]; [[AGAppDataStore shared] refreshAllWithCompletion:nil]; }
    });
}

- (void)toggleHotspotTapped {
    [AGTheme hapticMedium];
    BOOL cur = [[AGAppDataStore shared].gatewayStatus[@"hotspot_active"] boolValue];
    self.togglingHotspot = YES;
    [self renderState];
    AGRpcAsync(@"hotspot.set", @{ @"enabled": @(!cur) }, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
        self.togglingHotspot = NO;
        if (err) { [AGTheme showToast:err inView:self.view isError:YES]; [self renderState]; return; }
        [AGTheme hapticSuccess];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [[AGAppDataStore shared] refreshAllWithCompletion:nil];
        });
    });
}

- (void)toggleTelemetryTapped {
    [AGTheme hapticLight];
    BOOL on = [[AGAppDataStore shared].config[@"telemetry"][@"enabled"] boolValue];
    AGRpcAsync(@"config.set", @{ @"telemetry": @{ @"enabled": @(!on) } }, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
        if (err) [AGTheme showToast:err inView:self.view isError:YES];
        else [[AGAppDataStore shared] refreshAllWithCompletion:nil];
    });
}

- (void)uplinkModePillTapped:(UIButton *)sender {
    NSArray<NSString *> *modes = @[@"auto", @"wifi", @"vpn", @"usb", @"native"];
    if (sender.tag < 0 || sender.tag >= (NSInteger)modes.count) return;
    [AGTheme hapticLight];
    AGRpcAsync(@"config.set", @{ @"uplink": @{ @"mode": modes[(NSUInteger)sender.tag] } }, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
        if (err) [AGTheme showToast:err inView:self.view isError:YES];
        else { [AGTheme hapticSuccess]; [[AGAppDataStore shared] refreshAllWithCompletion:nil]; }
    });
}

- (void)probeEgressTapped {
    if (self.probingEgress) return;
    self.probingEgress = YES;
    [AGTheme hapticLight];
    [AGTheme showToast:AGL(@"正在探测公网出口与 NAT…", @"Probing WAN egress & NAT…") inView:self.view isError:NO];
    NSString *iface = [AGAppDataStore shared].gatewayStatus[@"effective_uplink"] ?: @"";
    AGRpcAsync(@"network.egress", iface.length ? @{ @"interface": iface } : @{}, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
        self.probingEgress = NO;
        if (err) [AGTheme showToast:err inView:self.view isError:YES];
        else { [AGTheme hapticSuccess]; [[AGAppDataStore shared] refreshAllWithCompletion:nil]; }
    });
}

- (void)openTopologyModal {
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[[AGTopologyModalController alloc] init]];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)openHotspotSettings { [self.navigationController pushViewController:[[AGHotspotSettingsController alloc] init] animated:YES]; }
- (void)openActiveSessions  { [self.navigationController pushViewController:[[AGSessionsController alloc] init] animated:YES]; }
- (void)openWiFiRadar       { [self.navigationController pushViewController:[[AGWiFiRadarController alloc] init] animated:YES]; }
- (void)openServices        { [self.navigationController pushViewController:[[AGServicesController alloc] init] animated:YES]; }
- (void)jumpToClientsTab    { self.tabBarController.selectedIndex = 1; }

@end
