#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// On-demand LAN alive host scanner (ICMP + kernel ARP harvest) and parallel TCP port scanner.
/// Zero background sockets, threads, or timers when idle.
@interface AGLanScanner : NSObject

/// Sweep IPv4 subnet on `iface` (defaults to active `en0` or `bridge100`, capped at /24).
- (nullable NSDictionary *)scanSubnetOnInterface:(nullable NSString *)iface
                                       timeoutMs:(int)timeoutMs
                                           error:(NSError **)error;

/// Parallel non-blocking TCP connect port scan on `host`.
/// `portSpec`: nil/empty uses 24 common ports; otherwise comma-separated ports/ranges (e.g. "22,80,443,8000-8010", max 512).
- (nullable NSDictionary *)scanPortsOnHost:(NSString *)host
                                  portSpec:(nullable NSString *)portSpec
                                 timeoutMs:(int)timeoutMs
                                     iface:(nullable NSString *)iface
                                     error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
