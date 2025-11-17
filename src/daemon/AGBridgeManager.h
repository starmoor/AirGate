#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Inspects and manages XNU L2 bridge (bridge100) membership, MAC learning table, and IPv6 NDP neighbors.
@interface AGBridgeManager : NSObject

/// Snapshot of bridge100 configuration, member ports, and L2 MAC learning table cross-referenced with ARP/NDP/aliases.
- (NSDictionary *)bridgeInfoWithConfig:(NSDictionary *)config;

/// Snapshot of IPv6 Neighbor Discovery (NDP) cache, optionally filtered by interface name.
- (NSArray<NSDictionary *> *)listIPv6NeighborsForInterface:(nullable NSString *)ifnameFilter;

/// Attach or detach a secondary Ethernet/USB interface as an L2 member of bridge100.
- (BOOL)setBridgeMember:(NSString *)ifname attached:(BOOL)attach error:(NSError **)error;

/// Detach any AirGate-attached USB bridge member (used on system.reset).
- (void)detachTrackedMembers;

@end

NS_ASSUME_NONNULL_END
