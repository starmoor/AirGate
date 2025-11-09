#import <UIKit/UIKit.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import "AGRpcClient.h"

@interface PSSpecifier (AirGate)
- (void)setValues:(NSArray *)values titles:(NSArray *)titles;
@end

static BOOL AGIsZh(void) {
    NSString *lang = [NSLocale preferredLanguages].firstObject ?: @"en";
    return [lang hasPrefix:@"zh"];
}

static NSString *AGStr(NSString *zh, NSString *en) {
    return AGIsZh() ? zh : en;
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
        PSSpecifier *g2 = [PSSpecifier groupSpecifierWithName:AGStr(@"上游出口", @"Uplink")];
        [specs addObject:g2];

        PSSpecifier *modeSpec = [PSSpecifier preferenceSpecifierNamed:AGStr(@"出口模式", @"Uplink Mode")
                                                               target:self
                                                                  set:@selector(setValue:forSpecifier:)
                                                                  get:@selector(readValueForSpecifier:)
                                                               detail:NSClassFromString(@"PSListItemsController")
                                                                 cell:PSLinkListCell
                                                                 edit:Nil];
        [modeSpec setProperty:@"uplink.mode" forKey:@"key"];
        [modeSpec setValues:@[@"wifi", @"vpn", @"usb", @"auto", @"native"]
                     titles:@[
                         AGStr(@"Wi-Fi 中继 (en0)", @"Wi-Fi Repeater (en0)"),
                         AGStr(@"代理 / VPN (utun)", @"Proxy / VPN (utun)"),
                         AGStr(@"USB 网卡", @"USB Ethernet"),
                         AGStr(@"自动选择", @"Auto"),
                         AGStr(@"系统默认 (蜂窝)", @"Native (Cellular)")
                     ]];
        [specs addObject:modeSpec];

        PSSpecifier *offlineSpec = [PSSpecifier preferenceSpecifierNamed:AGStr(@"无蜂窝中继", @"Allow Offline Cellular")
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

        _specifiers = specs;
    }
    return _specifiers;
}

- (id)activeUplinkSummary:(PSSpecifier *)specifier {
    if (!self.status.count) return AGStr(@"未连接守护进程", @"Daemon Offline");
    NSString *u = self.status[@"resolved_uplink"];
    return u.length ? u : AGStr(@"蜂窝默认", @"Native");
}

- (id)readValueForSpecifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if ([key isEqualToString:@"enabled"]) return self.config[@"enabled"] ?: @YES;
    if ([key isEqualToString:@"uplink.mode"]) return self.config[@"uplink"][@"mode"] ?: @"wifi";
    if ([key isEqualToString:@"uplink.allow_offline_cellular"]) return self.config[@"uplink"][@"allow_offline_cellular"] ?: @NO;
    if ([key isEqualToString:@"hotspot.keep_wifi_connected"]) return self.config[@"hotspot"][@"keep_wifi_connected"] ?: @YES;
    if ([key isEqualToString:@"telemetry.enabled"]) return self.config[@"telemetry"][@"enabled"] ?: @NO;
    return nil;
}

- (void)setValue:(id)value forSpecifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    NSDictionary *patch = nil;
    if ([key isEqualToString:@"enabled"]) patch = @{ @"enabled": value };
    else if ([key isEqualToString:@"uplink.mode"]) patch = @{ @"uplink": @{ @"mode": value } };
    else if ([key isEqualToString:@"uplink.allow_offline_cellular"]) patch = @{ @"uplink": @{ @"allow_offline_cellular": value } };
    else if ([key isEqualToString:@"hotspot.keep_wifi_connected"]) patch = @{ @"hotspot": @{ @"keep_wifi_connected": value } };
    else if ([key isEqualToString:@"telemetry.enabled"]) patch = @{ @"telemetry": @{ @"enabled": value } };

    if (patch) {
        AGRpcCall(@"config.set", patch, nil);
        [self reloadRemoteState];
    }
}

@end
