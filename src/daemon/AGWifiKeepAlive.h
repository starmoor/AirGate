#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Opt-in lock-screen Wi-Fi keep-alive controller.
/// Modes: "off" (follow system, default), "hotspot" (active only while bridge100 is up), "always".
/// Holds IOKit sleep assertions + MobileWiFi background/WoW client only while engaged; zero overhead when off.
@interface AGWifiKeepAlive : NSObject

@property (nonatomic, readonly) BOOL active;
@property (nonatomic, copy, nullable) void (^onEvent)(NSString *eventType, NSDictionary *data);

- (void)applyConfig:(NSDictionary *)config;
- (void)setSuspendedByPowerGuard:(BOOL)suspended;
- (void)reevaluate;
- (void)stop;
- (NSDictionary *)status;

@end

NS_ASSUME_NONNULL_END
