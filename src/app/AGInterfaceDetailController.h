#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Pro Card-Canvas Interface & RF Telemetry Inspector (Wi-Fi RF bars, 5G/LTE Dual-SIM RF, L2 Bridge, MTU/MAC/DHCP).
@interface AGInterfaceDetailController : UIViewController

- (instancetype)initWithInterfaceInfo:(NSDictionary *)iface;

@end

NS_ASSUME_NONNULL_END
