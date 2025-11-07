#pragma once

#import <Foundation/Foundation.h>

@interface AGTelemetry : NSObject

@property (nonatomic, readonly) BOOL running;

- (void)applyConfig:(NSDictionary *)config;
- (void)stop;

// Returns enriched client list (IP, MAC, hostname, blocked, lease_expiry).
- (NSArray<NSDictionary *> *)clientsWithConfig:(NSDictionary *)config;

// Returns latest throughput snapshot (rx_bps, tx_bps, rx_total, tx_total, uplink_rx_bps, uplink_tx_bps).
- (NSDictionary *)trafficSnapshot;

@end
