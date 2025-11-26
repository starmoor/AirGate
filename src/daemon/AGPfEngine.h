#pragma once

#import <Foundation/Foundation.h>

@interface AGPfEngine : NSObject

@property (nonatomic, readonly) BOOL available;
@property (nonatomic, readonly) NSUInteger activeBlockCount;
@property (nonatomic, readonly) NSUInteger activeRedirectCount;
@property (nonatomic, readonly) NSUInteger activeDnsOverrideCount;
@property (nonatomic, readonly) NSUInteger activePortForwardCount;
@property (nonatomic, readonly) NSUInteger activeNatPmpForwardCount;
@property (nonatomic, readonly) NSUInteger activeSubnetRouteCount;

- (BOOL)applyConfig:(NSDictionary *)config error:(NSError **)error;
- (void)setDynamicPortForwards:(NSArray<NSDictionary *> *)forwards;
- (void)setDynamicPortForwards:(NSArray<NSDictionary *> *)forwards forSource:(NSString *)source;
- (NSDictionary *)subnetRouterStatus;
- (void)clearAll;

/// On-demand snapshot of XNU /dev/pf active state table (DIOCGETSTATES).
/// Filter keys (optional): iface, proto, ip, nat_only (BOOL), limit (NSUInteger).
- (NSArray<NSDictionary *> *)snapshotStatesWithFilter:(NSDictionary *)filter error:(NSError **)error;

@end
