#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Deep Interface Inspector: Hero summary, quick action pills, live Wi-Fi / 5G LTE RF telemetry,
/// bridge100 L2 MAC table & NDP neighbors, MTU, MAC override, and DHCP client controls.
@interface AGInterfaceDetailController : UITableViewController

- (instancetype)initWithInterfaceInfo:(NSDictionary *)iface;

@end

NS_ASSUME_NONNULL_END
