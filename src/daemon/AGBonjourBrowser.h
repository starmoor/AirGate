#pragma once

#import <Foundation/Foundation.h>

@interface AGBonjourBrowser : NSObject

/// Default well-known LAN/HomeKit/AirPlay service types.
+ (NSArray<NSString *> *)defaultServiceTypes;

/// On-demand DNS-SD / mDNS LAN service scan across active Wi-Fi/hotspot/USB interfaces.
/// Zero background sockets or timers when idle.
/// @param types Optional array of service types (e.g. "_airplay._tcp.local."). Nil/empty uses defaults.
/// @param timeoutMs Scan duration in ms (clamped 500..5000, default 1500).
- (NSDictionary *)browseWithTypes:(NSArray<NSString *> *)types timeoutMs:(NSInteger)timeoutMs;

@end
