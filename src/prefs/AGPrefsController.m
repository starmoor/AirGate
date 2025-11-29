#import <UIKit/UIKit.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import "AGPaths.h"
#import "AGRpcClient.h"

@interface PSSpecifier (AirGate)
- (void)setValues:(NSArray *)values titles:(NSArray *)titles;
@end

static BOOL AGIsZh(void) {
    NSString *lang = [NSLocale preferredLanguages].firstObject ?: @"en";
    return [lang hasPrefix:@"zh"];
}

static BOOL AGIsRu(void) {
    NSString *lang = [NSLocale preferredLanguages].firstObject ?: @"en";
    return [lang hasPrefix:@"ru"];
}

static NSString *AGStr(NSString *zh, NSString *en) {
    return AGIsZh() ? zh : en;
}

static NSString *AGStr3(NSString *zh, NSString *en, NSString *ru) {
    if (AGIsZh()) return zh;
    if (AGIsRu()) return ru;
    return en;
}

@interface AGPrefsController : PSListController
@property (nonatomic, strong) NSDictionary *config;
@property (nonatomic, strong) NSDictionary *status;
@end

@implementation AGPrefsController

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadRemoteState];
}

- (void)reloadRemoteState {
    NSDictionary *cfgResp = AGRpcCall(@"config.get", @{}, nil);
    NSDictionary *stResp = AGRpcCall(@"gateway.status", @{}, nil);
    self.config = cfgResp[@"result"] ?: @{};
    self.status = stResp[@"result"] ?: @{};
    [self reloadSpecifiers];
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        if (!self.config) {
            NSDictionary *cfgResp = AGRpcCall(@"config.get", @{}, nil);
            NSDictionary *stResp = AGRpcCall(@"gateway.status", @{}, nil);
            self.config = cfgResp[@"result"] ?: @{};
            self.status = stResp[@"result"] ?: @{};
        }

        NSMutableArray *specs = [NSMutableArray array];

        // Gateway group
        PSSpecifier *g1 = [PSSpecifier groupSpecifierWithName:AGStr(@"网关状态", @"Gateway")];
        [specs addObject:g1];

        PSSpecifier *enSpec = [PSSpecifier preferenceSpecifierNamed:AGStr(@"启用 AirGate", @"Enable AirGate")
                                                             target:self
                                                                set:@selector(setValue:forSpecifier:)
                                                                get:@selector(readValueForSpecifier:)
                                                             detail:Nil
                                                               cell:PSSwitchCell
                                                               edit:Nil];
        [enSpec setProperty:@"enabled" forKey:@"key"];
        [specs addObject:enSpec];

        PSSpecifier *stSpec = [PSSpecifier preferenceSpecifierNamed:AGStr(@"当前出口", @"Active Uplink")
                                                             target:self
                                                                set:NULL
                                                                get:@selector(activeUplinkSummary:)
                                                             detail:Nil
                                                               cell:PSTitleValueCell
                                                               edit:Nil];
        [specs addObject:stSpec];

        // Uplink group
        PSSpecifier *g2 = [PSSpecifier groupSpecifierWithName:AGStr(@"出口策略", @"Uplink Policy")];
        [g2 setProperty:AGStr(@"自动切换优先级：USB 网卡 → VPN 隧道 → Wi-Fi → 蜂窝数据。「无蜂窝时允许开启热点」可在关闭蜂窝数据或无 SIM 卡时开启个人热点。",
                              @"Auto priority: USB Ethernet → VPN Tunnel → Wi-Fi → Cellular. \"Allow Hotspot Without Cellular\" permits hotspot without SIM or cellular data.")
                 forKey:@"footerText"];
        [specs addObject:g2];

        PSSpecifier *modeSpec = [PSSpecifier preferenceSpecifierNamed:AGStr(@"出口策略", @"Uplink Policy")
                                                               target:self
                                                                  set:@selector(setValue:forSpecifier:)
                                                                  get:@selector(readValueForSpecifier:)
                                                               detail:NSClassFromString(@"PSListItemsController")
                                                                 cell:PSLinkListCell
                                                                 edit:Nil];
        [modeSpec setProperty:@"uplink.mode" forKey:@"key"];
        NSMutableArray *modeValues = [@[@"auto", @"wifi", @"vpn", @"usb", @"native"] mutableCopy];
        NSMutableArray *modeTitles = [@[
            AGStr(@"自动切换 (USB → VPN → Wi-Fi → 蜂窝)", @"Auto (USB → VPN → Wi-Fi → Cellular)"),
            AGStr(@"Wi-Fi (en0)", @"Wi-Fi (en0)"),
            AGStr(@"VPN / 代理隧道 (utun)", @"VPN / Proxy Tunnel (utun)"),
            AGStr(@"USB 网卡", @"USB Ethernet"),
            AGStr(@"蜂窝数据 (系统默认)", @"Cellular (Native)")
        ] mutableCopy];
        if ([self.config[@"uplink"][@"mode"] isEqualToString:@"interface"]) {
            NSString *pinned = self.config[@"uplink"][@"interface"] ?: @"";
            [modeValues addObject:@"interface"];
            [modeTitles addObject:[NSString stringWithFormat:AGStr(@"指定网卡 (%@)", @"Pinned (%@)"), pinned]];
        }
        [modeSpec setValues:modeValues titles:modeTitles];
        [specs addObject:modeSpec];

        PSSpecifier *offlineSpec = [PSSpecifier preferenceSpecifierNamed:AGStr(@"无蜂窝时允许开启热点", @"Allow Hotspot Without Cellular")
                                                                  target:self
                                                                     set:@selector(setValue:forSpecifier:)
                                                                     get:@selector(readValueForSpecifier:)
                                                                  detail:Nil
                                                                    cell:PSSwitchCell
                                                                    edit:Nil];
        [offlineSpec setProperty:@"uplink.allow_offline_cellular" forKey:@"key"];
        [specs addObject:offlineSpec];

        PSSpecifier *keepSpec = [PSSpecifier preferenceSpecifierNamed:AGStr(@"保持 Wi-Fi 连接", @"Keep Wi-Fi Connected")
                                                               target:self
                                                                  set:@selector(setValue:forSpecifier:)
                                                                  get:@selector(readValueForSpecifier:)
                                                               detail:Nil
                                                                 cell:PSSwitchCell
                                                                 edit:Nil];
        [keepSpec setProperty:@"hotspot.keep_wifi_connected" forKey:@"key"];
        [specs addObject:keepSpec];

        PSSpecifier *cpSpec = [PSSpecifier preferenceSpecifierNamed:AGStr(@"无线 CarPlay 自动避让", @"CarPlay Auto-Yield")
                                                             target:self
                                                                set:@selector(setValue:forSpecifier:)
                                                                get:@selector(readValueForSpecifier:)
                                                             detail:Nil
                                                               cell:PSSwitchCell
                                                               edit:Nil];
        [cpSpec setProperty:@"hotspot.carplay_yield" forKey:@"key"];
        [specs addObject:cpSpec];

        PSSpecifier *maxHostsSpec = [PSSpecifier preferenceSpecifierNamed:AGStr(@"最大连接数", @"Max Clients")
                                                                   target:self
                                                                      set:@selector(setValue:forSpecifier:)
                                                                      get:@selector(readValueForSpecifier:)
                                                                   detail:NSClassFromString(@"PSListItemsController")
                                                                     cell:PSLinkListCell
                                                                     edit:Nil];
        [maxHostsSpec setProperty:@"hotspot.max_hosts" forKey:@"key"];
        [maxHostsSpec setValues:@[@0, @3, @5, @8, @12, @16]
                         titles:@[AGStr(@"跟随系统", @"Follow System"), @"3", @"5", @"8", @"12", @"16"]];
        [specs addObject:maxHostsSpec];

        PSSpecifier *autoOffSpec = [PSSpecifier preferenceSpecifierNamed:AGStr(@"无设备自动关闭热点", @"Auto-Off When Idle")
                                                                  target:self
                                                                     set:@selector(setValue:forSpecifier:)
                                                                     get:@selector(readValueForSpecifier:)
                                                                  detail:NSClassFromString(@"PSListItemsController")
                                                                    cell:PSLinkListCell
                                                                    edit:Nil];
        [autoOffSpec setProperty:@"hotspot.auto_off_idle_sec" forKey:@"key"];
        [autoOffSpec setValues:@[@0, @300, @600, @900, @1800, @3600]
                        titles:@[
                            AGStr(@"跟随系统", @"Follow System"),
                            AGStr(@"无设备 5 分钟后", @"After 5 min idle"),
                            AGStr(@"无设备 10 分钟后", @"After 10 min idle"),
                            AGStr(@"无设备 15 分钟后", @"After 15 min idle"),
                            AGStr(@"无设备 30 分钟后", @"After 30 min idle"),
                            AGStr(@"无设备 1 小时后", @"After 1 hr idle")
                        ]];
        [specs addObject:autoOffSpec];

        // Optional modules group
        PSSpecifier *g3 = [PSSpecifier groupSpecifierWithName:AGStr(@"可选模块", @"Optional Modules")];
        [specs addObject:g3];

        PSSpecifier *telSpec = [PSSpecifier preferenceSpecifierNamed:AGStr(@"实时网速与流量统计", @"Traffic Telemetry")
                                                              target:self
                                                                 set:@selector(setValue:forSpecifier:)
                                                                 get:@selector(readValueForSpecifier:)
                                                              detail:Nil
                                                                cell:PSSwitchCell
                                                                edit:Nil];
        [telSpec setProperty:@"telemetry.enabled" forKey:@"key"];
        [specs addObject:telSpec];

        PSSpecifier *foSpec = [PSSpecifier preferenceSpecifierNamed:AGStr(@"出口断网自动切换", @"Uplink Auto-Failover")
                                                             target:self
                                                                set:@selector(setValue:forSpecifier:)
                                                                get:@selector(readValueForSpecifier:)
                                                             detail:Nil
                                                               cell:PSSwitchCell
                                                               edit:Nil];
        [foSpec setProperty:@"uplink.failover_enabled" forKey:@"key"];
        [specs addObject:foSpec];

        PSSpecifier *g4 = [PSSpecifier emptyGroupSpecifier];
        [specs addObject:g4];
        PSSpecifier *resetSpec = [PSSpecifier preferenceSpecifierNamed:AGStr(@"恢复默认设置", @"Reset to Defaults")
                                                                target:self
                                                                   set:NULL
                                                                   get:NULL
                                                                detail:Nil
                                                                  cell:PSButtonCell
                                                                  edit:Nil];
        resetSpec->action = @selector(confirmResetDefaults);
        [specs addObject:resetSpec];

        PSSpecifier *aboutSpec = [PSSpecifier preferenceSpecifierNamed:AGStr3(@"关于", @"About", @"О твике")
                                                                target:self
                                                                   set:NULL
                                                                   get:NULL
                                                                detail:Nil
                                                                  cell:PSButtonCell
                                                                  edit:Nil];
        aboutSpec->action = @selector(showAboutAlert);
        [specs addObject:aboutSpec];

        _specifiers = specs;
    }
    return _specifiers;
}

- (id)activeUplinkSummary:(PSSpecifier *)specifier {
    if (!self.status.count) return AGStr(@"未连接守护进程", @"Daemon Offline");
    NSString *u = self.status[@"resolved_uplink"];
    if (!u.length) return AGStr(@"蜂窝数据 (默认)", @"Cellular (Default)");
    if ([u isEqualToString:@"en0"]) return @"Wi-Fi (en0)";
    if ([u hasPrefix:@"utun"]) return [NSString stringWithFormat:@"%@ (%@)", AGStr(@"VPN 隧道", @"VPN Tunnel"), u];
    return u;
}

- (id)readValueForSpecifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if ([key isEqualToString:@"enabled"]) return self.config[@"enabled"] ?: @YES;
    if ([key isEqualToString:@"uplink.mode"]) return self.config[@"uplink"][@"mode"] ?: @"wifi";
    if ([key isEqualToString:@"uplink.allow_offline_cellular"]) return self.config[@"uplink"][@"allow_offline_cellular"] ?: @NO;
    if ([key isEqualToString:@"hotspot.keep_wifi_connected"]) return self.config[@"hotspot"][@"keep_wifi_connected"] ?: @YES;
    if ([key isEqualToString:@"hotspot.carplay_yield"]) return self.config[@"hotspot"][@"carplay_yield"] ?: @YES;
    if ([key isEqualToString:@"hotspot.max_hosts"]) return self.config[@"hotspot"][@"max_hosts"] ?: @0;
    if ([key isEqualToString:@"hotspot.auto_off_idle_sec"]) return self.config[@"hotspot"][@"auto_off_idle_sec"] ?: @0;
    if ([key isEqualToString:@"telemetry.enabled"]) return self.config[@"telemetry"][@"enabled"] ?: @NO;
    if ([key isEqualToString:@"uplink.failover_enabled"]) return self.config[@"uplink"][@"failover_enabled"] ?: @NO;
    return nil;
}

- (void)setValue:(id)value forSpecifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    NSDictionary *patch = nil;
    if ([key isEqualToString:@"enabled"]) patch = @{ @"enabled": value };
    else if ([key isEqualToString:@"uplink.mode"]) patch = @{ @"uplink": @{ @"mode": value } };
    else if ([key isEqualToString:@"uplink.allow_offline_cellular"]) patch = @{ @"uplink": @{ @"allow_offline_cellular": value } };
    else if ([key isEqualToString:@"uplink.failover_enabled"]) patch = @{ @"uplink": @{ @"failover_enabled": value } };
    else if ([key isEqualToString:@"hotspot.keep_wifi_connected"]) patch = @{ @"hotspot": @{ @"keep_wifi_connected": value } };
    else if ([key isEqualToString:@"hotspot.carplay_yield"]) patch = @{ @"hotspot": @{ @"carplay_yield": value } };
    else if ([key isEqualToString:@"hotspot.max_hosts"]) patch = @{ @"hotspot": @{ @"max_hosts": value } };
    else if ([key isEqualToString:@"hotspot.auto_off_idle_sec"]) patch = @{ @"hotspot": @{ @"auto_off_idle_sec": value } };
    else if ([key isEqualToString:@"telemetry.enabled"]) patch = @{ @"telemetry": @{ @"enabled": value } };

    if (patch) {
        AGRpcCall(@"config.set", patch, nil);
        [self reloadRemoteState];
    }
}

- (void)showAboutAlert {
    NSString *msg = [NSString stringWithFormat:AGStr3(@"版本: %s\n作者: starmoor\n许可证: MIT\nGitHub: https://github.com/starmoor/airgate",
                                                      @"Version: %s\nAuthor: starmoor\nLicense: MIT\nGitHub: https://github.com/starmoor/airgate",
                                                      @"Версия: %s\nАвтор: starmoor\nЛицензия: MIT\nGitHub: https://github.com/starmoor/airgate"),
                     AG_VERSION];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGStr3(@"关于 AirGate", @"About AirGate", @"О твике AirGate")
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:AGStr3(@"打开 GitHub", @"Open GitHub", @"Открыть GitHub")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        NSURL *url = [NSURL URLWithString:@"https://github.com/starmoor/airgate"];
        if (url) {
            [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
        }
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGStr3(@"关闭", @"Close", @"Закрыть")
                                           style:UIAlertActionStyleCancel
                                         handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)confirmResetDefaults {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:AGStr(@"恢复默认设置", @"Reset to Defaults")
                                                                message:AGStr(@"重置 AirGate 配置为默认值，清除 PF 规则并停止抓包/监听，将个人热点与网络恢复交由系统控制。",
                                                                              @"Reset AirGate settings to defaults, clear PF rules, stop capture/snooping, and hand system networking back to iOS.")
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:AGStr(@"确认重置", @"Reset") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        AGRpcCall(@"system.reset", @{}, nil);
        [self reloadRemoteState];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:AGStr(@"取消", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end
