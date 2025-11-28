#pragma once

#import <Foundation/Foundation.h>

@class AGRpcServer;

NS_ASSUME_NONNULL_BEGIN

/// On-demand network topology snapshot builder (zero background polling).
/// Synthesizes a platform-neutral graph of uplink, gateway core, active services,
/// conditional side branches, downstream clients, and diagnostic anomalies.
@interface AGTopologyBuilder : NSObject

+ (NSDictionary<NSString *, id> *)buildSnapshotWithServer:(AGRpcServer *)server;

@end

NS_ASSUME_NONNULL_END
