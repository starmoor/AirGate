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
#import "AGUplinkPickerController.h"
#import "AGVisualWidgets.h"

@interface AGGatewayViewController ()
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIRefreshControl *refreshControl;
@property (nonatomic, strong) UIStackView *contentStack;

// Offline Banner
@property (nonatomic, strong) AGCardView *offlineCard;
@property (nonatomic, strong) UILabel *offlineDetailLabel;

// Hero Card
@property (nonatomic, strong) AGCardView *heroCard;
@property (nonatomic, strong) UIView *statusDot;
@property (nonatomic, strong) UILabel *scenarioTitleLabel;
@property (nonatomic, strong) UILabel *scenarioMetaLabel;
@property (nonatomic, strong) UIButton *fullTopoBtn;
@property (nonatomic, strong) AGCapsuleToggle *engineToggle;
@property (nonatomic, strong) AGCapsuleToggle *hotspotToggle;
@property (nonatomic, strong) AGFlowPipelineView *pipelineView;
@property (nonatomic, strong) AGSparklineView *sparklineView;
@property (nonatomic, strong) UILabel *speedDownLabel;
@property (nonatomic, strong) UILabel *speedUpLabel;
@property (nonatomic, strong) UIButton *telemetryBtn;

// Anomaly Banner
@property (nonatomic, strong) AGCardView *anomalyCard;
@property (nonatomic, strong) UILabel *anomalyLabel;

// Redesigned Uplink Routing Card
@property (nonatomic, strong) AGCardView *uplinkCard;
@property (nonatomic, strong) UIControl *uplinkMainRow;
@property (nonatomic, strong) UIView *uplinkIconHolder;
@property (nonatomic, strong) UILabel *uplinkTitleLabel;
@property (nonatomic, strong) UILabel *uplinkSubLabel;
@property (nonatomic, strong) AGPillLabel *uplinkModePill;
@property (nonatomic, strong) UISegmentedControl *quickModeSegment;
@property (nonatomic, strong) UILabel *egressLineLabel;
@property (nonatomic, strong) UIButton *egressProbeBtn;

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
@property (nonatomic, assign) BOOL updatingSegmentProgrammatically;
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

- (void)dealloc { [[NSNotificationCenter defaultCenter] removeObserver:self]; }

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
    [self buildUplinkCard];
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

    [self.offlineCard addSubview:badge]; [self.offlineCard addSubview:t]; [self.offlineCard addSubview:self.offlineDetailLabel];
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

    UIButtonConfiguration *ftCfg = [UIButtonConfiguration plainButtonConfiguration];
    ftCfg.contentInsets = NSDirectionalEdgeInsetsMake(5, 10, 5, 10);
    ftCfg.attributedTitle = [[NSAttributedString alloc] initWithString:AGL(@"全屏拓扑 ↗", @"Topology ↗") attributes:@{
        NSFontAttributeName: [AGTheme fontRounded:12.0 weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName: [AGTheme accentBlue],
    }];
    ftCfg.background.backgroundColor = [[AGTheme accentBlue] colorWithAlphaComponent:0.12];
    ftCfg.background.cornerRadius = 10.0;
    self.fullTopoBtn = [UIButton buttonWithConfiguration:ftCfg primaryAction:nil];
    self.fullTopoBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [self.fullTopoBtn addTarget:self action:@selector(openTopologyModal) forControlEvents:UIControlEventTouchUpInside];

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

    // Compact Live Route Ribbon
    self.pipelineView = [[AGFlowPipelineView alloc] init];
    __weak typeof(self) weakSelf = self;
    self.pipelineView.onTapPipeline = ^{ [weakSelf openTopologyModalWithNode:@"gateway"]; };
    self.pipelineView.onTapNode = ^(NSString *nodeKey) {
        if ([nodeKey isEqualToString:@"uplink"]) {
            [weakSelf openUplinkPicker];
        } else if ([nodeKey isEqualToString:@"clients"]) {
            [weakSelf openTopologyModalWithNode:@"client_0"];
        } else {
            [weakSelf openTopologyModalWithNode:@"gateway"];
        }
    };

    UIView *div = [AGTheme makeDivider];
    self.sparklineView = [[AGSparklineView alloc] init];

    self.speedDownLabel = [[UILabel alloc] init];
    self.speedDownLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.speedDownLabel.font = [AGTheme fontTabular:13.0 weight:UIFontWeightBold];
    self.speedDownLabel.textColor = [AGTheme accentEmerald];

    self.speedUpLabel = [[UILabel alloc] init];
    self.speedUpLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.speedUpLabel.font = [AGTheme fontTabular:13.0 weight:UIFontWeightSemibold];
    self.speedUpLabel.textColor = [AGTheme accentBlue];

    UIButtonConfiguration *tcfg = [UIButtonConfiguration plainButtonConfiguration];
    tcfg.contentInsets = NSDirectionalEdgeInsetsMake(4, 8, 4, 8);
    self.telemetryBtn = [UIButton buttonWithConfiguration:tcfg primaryAction:nil];
    self.telemetryBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [self.telemetryBtn addTarget:self action:@selector(toggleTelemetryTapped) forControlEvents:UIControlEventTouchUpInside];

    [self.heroCard addSubview:self.statusDot];
    [self.heroCard addSubview:self.scenarioTitleLabel];
    [self.heroCard addSubview:self.scenarioMetaLabel];
    [self.heroCard addSubview:self.fullTopoBtn];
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
        [self.scenarioTitleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.fullTopoBtn.leadingAnchor constant:-8],

        [self.scenarioMetaLabel.topAnchor constraintEqualToAnchor:self.scenarioTitleLabel.bottomAnchor constant:2],
        [self.scenarioMetaLabel.leadingAnchor constraintEqualToAnchor:self.scenarioTitleLabel.leadingAnchor],
        [self.scenarioMetaLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.fullTopoBtn.leadingAnchor constant:-8],

        [self.fullTopoBtn.centerYAnchor constraintEqualToAnchor:self.scenarioTitleLabel.bottomAnchor constant:-2],
        [self.fullTopoBtn.trailingAnchor constraintEqualToAnchor:self.heroCard.trailingAnchor constant:-14],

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
        [self.speedUpLabel.leadingAnchor constraintEqualToAnchor:self.speedDownLabel.trailingAnchor constant:12],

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

    [self.anomalyCard addSubview:iv]; [self.anomalyCard addSubview:self.anomalyLabel];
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

- (void)buildUplinkCard {
    UIView *hdr = [AGTheme makeSectionHeaderRow:AGL(@"出口路由", @"UPLINK ROUTING")
                                    actionTitle:AGL(@"精确选卡与测速 ›", @"All Interfaces ›")
                                         target:self
                                         action:@selector(openUplinkPicker)];
    [self.contentStack addArrangedSubview:hdr];

    self.uplinkCard = [[AGCardView alloc] init];

    // Top Interactive Row (Tapping opens full AGUplinkPickerController)
    self.uplinkMainRow = [[UIControl alloc] init];
    self.uplinkMainRow.translatesAutoresizingMaskIntoConstraints = NO;
    [self.uplinkMainRow addTarget:self action:@selector(openUplinkPicker) forControlEvents:UIControlEventTouchUpInside];

    self.uplinkIconHolder = [[UIView alloc] init];
    self.uplinkIconHolder.translatesAutoresizingMaskIntoConstraints = NO;
    self.uplinkIconHolder.userInteractionEnabled = NO;

    self.uplinkTitleLabel = [[UILabel alloc] init];
    self.uplinkTitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.uplinkTitleLabel.font = [AGTheme fontRounded:15.5 weight:UIFontWeightBold];
    self.uplinkTitleLabel.textColor = [AGTheme textPrimary];
    self.uplinkTitleLabel.userInteractionEnabled = NO;

    self.uplinkSubLabel = [[UILabel alloc] init];
    self.uplinkSubLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.uplinkSubLabel.font = [AGTheme fontMono:12.0 weight:UIFontWeightMedium];
    self.uplinkSubLabel.textColor = [AGTheme textSecondary];
    self.uplinkSubLabel.userInteractionEnabled = NO;

    self.uplinkModePill = [AGPillLabel pillWithText:@"AUTO" color:[AGTheme accentBlue]];
    self.uplinkModePill.userInteractionEnabled = NO;

    UIImageView *chev = [[UIImageView alloc] initWithImage:AGProSymbol(@"chevron.right", 12, UIImageSymbolWeightSemibold, [AGTheme textTertiary])];
    chev.translatesAutoresizingMaskIntoConstraints = NO;
    chev.userInteractionEnabled = NO;

    [self.uplinkMainRow addSubview:self.uplinkIconHolder];
    [self.uplinkMainRow addSubview:self.uplinkTitleLabel];
    [self.uplinkMainRow addSubview:self.uplinkSubLabel];
    [self.uplinkMainRow addSubview:self.uplinkModePill];
    [self.uplinkMainRow addSubview:chev];

    // Non-scrolling 4-way Native Apple Segmented Control
    self.quickModeSegment = [[UISegmentedControl alloc] initWithItems:@[
        AGL(@"自动", @"Auto"),
        @"Wi-Fi",
        @"VPN",
        AGL(@"蜂窝", @"Cell"),
    ]];
    self.quickModeSegment.translatesAutoresizingMaskIntoConstraints = NO;
    [self.quickModeSegment addTarget:self action:@selector(quickModeSegmentChanged:) forControlEvents:UIControlEventValueChanged];

    UIView *div = [AGTheme makeDivider];

    // Egress Footer Strip
    self.egressLineLabel = [[UILabel alloc] init];
    self.egressLineLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.egressLineLabel.font = [AGTheme fontMono:11.5 weight:UIFontWeightMedium];
    self.egressLineLabel.textColor = [AGTheme textSecondary];
    self.egressLineLabel.lineBreakMode = NSLineBreakByTruncatingTail;

    UIButtonConfiguration *epCfg = [UIButtonConfiguration plainButtonConfiguration];
    epCfg.contentInsets = NSDirectionalEdgeInsetsMake(4, 8, 4, 8);
    self.egressProbeBtn = [UIButton buttonWithConfiguration:epCfg primaryAction:nil];
    self.egressProbeBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [self.egressProbeBtn addTarget:self action:@selector(probeEgressTapped) forControlEvents:UIControlEventTouchUpInside];

    [self.uplinkCard addSubview:self.uplinkMainRow];
    [self.uplinkCard addSubview:self.quickModeSegment];
    [self.uplinkCard addSubview:div];
    [self.uplinkCard addSubview:self.egressLineLabel];
    [self.uplinkCard addSubview:self.egressProbeBtn];

    [NSLayoutConstraint activateConstraints:@[
        [self.uplinkMainRow.topAnchor constraintEqualToAnchor:self.uplinkCard.topAnchor],
        [self.uplinkMainRow.leadingAnchor constraintEqualToAnchor:self.uplinkCard.leadingAnchor],
        [self.uplinkMainRow.trailingAnchor constraintEqualToAnchor:self.uplinkCard.trailingAnchor],

        [self.uplinkIconHolder.leadingAnchor constraintEqualToAnchor:self.uplinkMainRow.leadingAnchor constant:14],
        [self.uplinkIconHolder.centerYAnchor constraintEqualToAnchor:self.uplinkMainRow.centerYAnchor],
        [self.uplinkIconHolder.widthAnchor constraintEqualToConstant:38],
        [self.uplinkIconHolder.heightAnchor constraintEqualToConstant:38],

        [self.uplinkTitleLabel.topAnchor constraintEqualToAnchor:self.uplinkMainRow.topAnchor constant:14],
        [self.uplinkTitleLabel.leadingAnchor constraintEqualToAnchor:self.uplinkIconHolder.trailingAnchor constant:12],
        [self.uplinkTitleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.uplinkModePill.leadingAnchor constant:-8],

        [self.uplinkSubLabel.topAnchor constraintEqualToAnchor:self.uplinkTitleLabel.bottomAnchor constant:2],
        [self.uplinkSubLabel.leadingAnchor constraintEqualToAnchor:self.uplinkTitleLabel.leadingAnchor],
        [self.uplinkSubLabel.trailingAnchor constraintLessThanOrEqualToAnchor:chev.leadingAnchor constant:-8],
        [self.uplinkSubLabel.bottomAnchor constraintEqualToAnchor:self.uplinkMainRow.bottomAnchor constant:-12],

        [chev.trailingAnchor constraintEqualToAnchor:self.uplinkMainRow.trailingAnchor constant:-14],
        [chev.centerYAnchor constraintEqualToAnchor:self.uplinkMainRow.centerYAnchor],
        [self.uplinkModePill.trailingAnchor constraintEqualToAnchor:chev.leadingAnchor constant:-8],
        [self.uplinkModePill.centerYAnchor constraintEqualToAnchor:self.uplinkTitleLabel.centerYAnchor],

        [self.quickModeSegment.topAnchor constraintEqualToAnchor:self.uplinkMainRow.bottomAnchor constant:2],
        [self.quickModeSegment.leadingAnchor constraintEqualToAnchor:self.uplinkCard.leadingAnchor constant:14],
        [self.quickModeSegment.trailingAnchor constraintEqualToAnchor:self.uplinkCard.trailingAnchor constant:-14],

        [div.topAnchor constraintEqualToAnchor:self.quickModeSegment.bottomAnchor constant:12],
        [div.leadingAnchor constraintEqualToAnchor:self.uplinkCard.leadingAnchor constant:14],
        [div.trailingAnchor constraintEqualToAnchor:self.uplinkCard.trailingAnchor constant:-14],

        [self.egressLineLabel.topAnchor constraintEqualToAnchor:div.bottomAnchor constant:10],
        [self.egressLineLabel.leadingAnchor constraintEqualToAnchor:self.uplinkCard.leadingAnchor constant:14],
        [self.egressLineLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.egressProbeBtn.leadingAnchor constant:-8],
        [self.egressLineLabel.bottomAnchor constraintEqualToAnchor:self.uplinkCard.bottomAnchor constant:-11],

        [self.egressProbeBtn.centerYAnchor constraintEqualToAnchor:self.egressLineLabel.centerYAnchor],
        [self.egressProbeBtn.trailingAnchor constraintEqualToAnchor:self.uplinkCard.trailingAnchor constant:-10],
    ]];

    [self.contentStack addArrangedSubview:self.uplinkCard];
}

- (AGCardView *)makeBentoCard:(NSString *)title symbol:(NSString *)symbol color:(UIColor *)color action:(SEL)action subOut:(UILabel **)subOut {
    AGCardView *card = [[AGCardView alloc] init];
    card.interactive = YES;
    [card addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];

    UIView *badge = [AGTheme makeIconBadge:symbol color:color size:34];
    UILabel *t = [[UILabel alloc] init];
    t.translatesAutoresizingMaskIntoConstraints = NO;
    t.text = title; t.font = [AGTheme fontRounded:14.5 weight:UIFontWeightBold]; t.textColor = [AGTheme textPrimary]; t.userInteractionEnabled = NO;
    UILabel *s = [[UILabel alloc] init];
    s.translatesAutoresizingMaskIntoConstraints = NO;
    s.font = [AGTheme fontBody:12.0 weight:UIFontWeightRegular]; s.textColor = [AGTheme textSecondary]; s.userInteractionEnabled = NO;

    [card addSubview:badge]; [card addSubview:t]; [card addSubview:s];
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
    self.scenarioTitleLabel.text = scenTitle.length ? scenTitle : (enabled ? AGL(@"网关运行中", @"Gateway Active") : AGL(@"网关已停用", @"Standby"));
    self.scenarioMetaLabel.text = effectiveUp.length ? [NSString stringWithFormat:@"%@ · %@", AGUplinkModeTitle(uplinkMode), effectiveUp] : AGUplinkModeTitle(uplinkMode);

    // Control Center Capsules
    [self.engineToggle configureTitle:AGL(@"AirGate 引擎", @"AirGate Core")
                             subtitle:(enabled ? AGL(@"运行中", @"Active") : AGL(@"已停用", @"Off"))
                               symbol:@"power"
                               active:enabled
                          activeColor:[AGTheme accentEmerald]];
    self.engineToggle.enabled = reachable;

    NSString *hsSub = self.togglingHotspot ? AGL(@"切换中…", @"Switching…") : (hsActive ? @"bridge100" : AGL(@"点击开启", @"Tap to Start"));
    [self.hotspotToggle configureTitle:AGL(@"个人热点", @"Hotspot")
                              subtitle:hsSub
                                symbol:@"personalhotspot"
                                active:hsActive
                           activeColor:[AGTheme accentBlue]];
    self.hotspotToggle.enabled = reachable && !self.togglingHotspot;

    // Compact Route Strip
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

    // Anomalies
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

    // Redesigned Uplink Card
    [self renderUplinkCardWithTopology:topo mode:uplinkMode effectiveIf:effectiveUp];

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

- (void)renderUplinkCardWithTopology:(NSDictionary *)topo mode:(NSString *)mode effectiveIf:(NSString *)effectiveIf {
    NSDictionary *uplink = topo[@"uplink"] ?: @{};
    NSString *uKind = uplink[@"kind"] ?: @"other";
    NSString *uIP   = uplink[@"ipv4"] ?: @"";
    BOOL zh = AGAppIsZh();

    NSString *sym = @"network";
    UIColor *col = [AGTheme accentBlue];
    if ([uKind isEqualToString:@"wifi"]) { sym = @"wifi"; col = [AGTheme accentBlue]; }
    else if ([uKind isEqualToString:@"vpn"]) { sym = @"lock.shield.fill"; col = [AGTheme accentViolet]; }
    else if ([uKind isEqualToString:@"usb"]) { sym = @"cable.connector"; col = [AGTheme accentCyan]; }
    else if ([uKind isEqualToString:@"cellular"]) { sym = @"antenna.radiowaves.left.and.right"; col = [AGTheme accentEmerald]; }

    for (UIView *s in self.uplinkIconHolder.subviews) [s removeFromSuperview];
    UIView *badge = [AGTheme makeIconBadge:sym color:col size:38];
    [self.uplinkIconHolder addSubview:badge];
    [NSLayoutConstraint activateConstraints:@[
        [badge.centerXAnchor constraintEqualToAnchor:self.uplinkIconHolder.centerXAnchor],
        [badge.centerYAnchor constraintEqualToAnchor:self.uplinkIconHolder.centerYAnchor],
    ]];

    NSString *friendly = zh ? (uplink[@"label_zh"] ?: effectiveIf) : (uplink[@"label_en"] ?: effectiveIf);
    self.uplinkTitleLabel.text = effectiveIf.length
        ? [NSString stringWithFormat:@"%@ · %@", friendly.length ? friendly : effectiveIf, effectiveIf]
        : AGL(@"系统默认出口", @"Native Uplink");
    NSString *ipTag = AGIPv4DiagnosticTag(uIP, zh, NO);
    self.uplinkSubLabel.text = [NSString stringWithFormat:@"%@%@", uIP.length ? uIP : @"--", ipTag.length ? [NSString stringWithFormat:@"  [%@]", ipTag] : @""];

    [self.uplinkModePill applyText:AGUplinkModeTitle(mode) color:col];

    // Sync 4-way quick segment without firing action
    self.updatingSegmentProgrammatically = YES;
    if ([mode isEqualToString:@"auto"])        self.quickModeSegment.selectedSegmentIndex = 0;
    else if ([mode isEqualToString:@"wifi"])   self.quickModeSegment.selectedSegmentIndex = 1;
    else if ([mode isEqualToString:@"vpn"])    self.quickModeSegment.selectedSegmentIndex = 2;
    else if ([mode isEqualToString:@"native"]) self.quickModeSegment.selectedSegmentIndex = 3;
    else                                       self.quickModeSegment.selectedSegmentIndex = UISegmentedControlNoSegment;
    self.updatingSegmentProgrammatically = NO;

    NSDictionary *egress = uplink[@"egress"];
    if ([egress isKindOfClass:[NSDictionary class]] && [egress[@"public_ip"] length] > 0) {
        NSString *nat = [egress[@"nat_type"] length] ? [NSString stringWithFormat:@" · %@", egress[@"nat_type"]] : @"";
        self.egressLineLabel.text = [NSString stringWithFormat:@"%@ %@ · %@%@",
                                     egress[@"country_badge"] ?: @"🌐", egress[@"public_ip"], egress[@"isp"] ?: @"", nat];
    } else {
        self.egressLineLabel.text = AGL(@"公网 IP / STUN NAT 未探测", @"WAN IP / STUN NAT not probed");
    }

    UIButtonConfiguration *epCfg = self.egressProbeBtn.configuration;
    epCfg.attributedTitle = [[NSAttributedString alloc] initWithString:(self.probingEgress ? AGL(@"探测中…", @"Probing…") : AGL(@"探测出口", @"Probe"))
                                                            attributes:@{
        NSFontAttributeName: [AGTheme fontRounded:12.0 weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName: [AGTheme accentBlue],
    }];
    self.egressProbeBtn.configuration = epCfg;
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
        row.tag = (NSInteger)i;
        [row addTarget:self action:@selector(quickClientTapped:) forControlEvents:UIControlEventTouchUpInside];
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

- (void)quickModeSegmentChanged:(UISegmentedControl *)seg {
    if (self.updatingSegmentProgrammatically) return;
    NSArray<NSString *> *modes = @[@"auto", @"wifi", @"vpn", @"native"];
    if (seg.selectedSegmentIndex < 0 || seg.selectedSegmentIndex >= (NSInteger)modes.count) return;
    [AGTheme hapticLight];
    AGRpcAsync(@"config.set", @{ @"uplink": @{ @"mode": modes[(NSUInteger)seg.selectedSegmentIndex] } }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
        if (err) [AGTheme showToast:err inView:self.view isError:YES];
        else { [AGTheme hapticSuccess]; [[AGAppDataStore shared] refreshAllWithCompletion:nil]; }
    });
}

- (void)probeEgressTapped {
    if (self.probingEgress) return;
    self.probingEgress = YES;
    [AGTheme hapticLight];
    [self renderState];
    NSString *iface = [AGAppDataStore shared].gatewayStatus[@"effective_uplink"] ?: @"";
    AGRpcAsync(@"network.egress", iface.length ? @{ @"interface": iface } : @{}, ^(NSDictionary *res, NSDictionary *raw, NSString *err) {
        self.probingEgress = NO;
        if (err) { [AGTheme showToast:err inView:self.view isError:YES]; [self renderState]; }
        else { [AGTheme hapticSuccess]; [[AGAppDataStore shared] refreshAllWithCompletion:nil]; }
    });
}

- (void)openUplinkPicker {
    [AGTheme hapticLight];
    AGUplinkPickerController *vc = [[AGUplinkPickerController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)openTopologyModal { [self openTopologyModalWithNode:@"gateway"]; }

- (void)openTopologyModalWithNode:(NSString *)nodeId {
    AGTopologyModalController *vc = [[AGTopologyModalController alloc] init];
    vc.initialSelectedNodeId = nodeId;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)quickClientTapped:(AGProRow *)sender {
    NSArray *clients = [AGAppDataStore shared].clients;
    if (sender.tag < 0 || sender.tag >= (NSInteger)clients.count) return;
    NSDictionary *c = clients[(NSUInteger)sender.tag];
    NSString *ip = c[@"ip"] ?: @"", *mac = c[@"mac"] ?: @"";
    NSString *name = [c[@"alias"] length] ? c[@"alias"] : ([c[@"hostname"] length] ? c[@"hostname"] : ip);
    BOOL blocked = [c[@"blocked"] boolValue];

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:name message:[NSString stringWithFormat:@"%@ · %@", ip, mac] preferredStyle:UIAlertControllerStyleActionSheet];
    if (mac.length) {
        [sheet addAction:[UIAlertAction actionWithTitle:AGL(@"设置备注", @"Rename") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGL(@"设备备注", @"Alias") message:mac preferredStyle:UIAlertControllerStyleAlert];
            [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.text = c[@"alias"] ?: @""; }];
            [ac addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
            [ac addAction:[UIAlertAction actionWithTitle:AGL(@"保存", @"Save") style:UIAlertActionStyleDefault handler:^(UIAlertAction *b) {
                AGRpcAsync(@"clients.rename", @{ @"mac": mac, @"alias": ac.textFields.firstObject.text ?: @"" }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
                    [[AGAppDataStore shared] refreshAllWithCompletion:nil];
                });
            }]];
            [self presentViewController:ac animated:YES completion:nil];
        }]];
    }
    if (ip.length) {
        [sheet addAction:[UIAlertAction actionWithTitle:(blocked ? AGL(@"解除拦截", @"Unblock") : AGL(@"拦截流量", @"Block Client"))
                                                  style:(blocked ? UIAlertActionStyleDefault : UIAlertActionStyleDestructive)
                                                handler:^(UIAlertAction *a) {
            AGRpcAsync(blocked ? @"clients.unblock" : @"clients.block", @{ @"ip": ip }, ^(NSDictionary *r, NSDictionary *raw, NSString *err) {
                [[AGAppDataStore shared] refreshAllWithCompletion:nil];
            });
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:AGL(@"查看全部设备", @"Open Network Tab") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        self.tabBarController.selectedIndex = 1;
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:AGL(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)openHotspotSettings { [self.navigationController pushViewController:[[AGHotspotSettingsController alloc] init] animated:YES]; }
- (void)openActiveSessions  { [self.navigationController pushViewController:[[AGSessionsController alloc] init] animated:YES]; }
- (void)openWiFiRadar       { [self.navigationController pushViewController:[[AGWiFiRadarController alloc] init] animated:YES]; }
- (void)openServices        { [self.navigationController pushViewController:[[AGServicesController alloc] init] animated:YES]; }
- (void)jumpToClientsTab    { self.tabBarController.selectedIndex = 1; }

@end
