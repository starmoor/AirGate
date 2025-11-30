#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Read-only inspector for XNU /dev/pf active state table (DIOCGETSTATES).
@interface AGPfStateInspector : NSObject

/// On-demand snapshot of XNU /dev/pf active state table (DIOCGETSTATES).
/// Filter keys (optional): iface, proto, ip, nat_only (BOOL), limit (NSUInteger).
+ (nullable NSArray<NSDictionary *> *)snapshotStatesWithFilter:(nullable NSDictionary *)filter
                                                           error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
