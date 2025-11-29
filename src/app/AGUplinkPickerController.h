#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Dedicated Apple-Pro Uplink Route Picker Sheet:
/// - Smart routing strategies (Auto priority chain, Wi-Fi, VPN, USB, Native Cellular)
/// - Live physical & virtual interface direct pinning (en0, individual utun* with Fake-IP/CGNAT tags, USB en*, pdp_ip0)
/// - Inline multi-uplink RTT speed test right inside the picker rows
/// - Failover & Offline-Cellular bypass controls
@interface AGUplinkPickerController : UIViewController

@property (nonatomic, copy, nullable) void (^onDidUpdateUplink)(void);

@end

NS_ASSUME_NONNULL_END
