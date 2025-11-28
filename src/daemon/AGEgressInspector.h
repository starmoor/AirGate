#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AGEgressInspector : NSObject

- (NSDictionary<NSString *, id> *)inspectInterface:(nullable NSString *)iface;

/// Returns the most recent on-demand egress result cached in memory for an interface (zero network I/O).
- (nullable NSDictionary<NSString *, id> *)cachedEgressForInterface:(nullable NSString *)iface maxAgeSec:(NSTimeInterval)maxAgeSec;

@end

NS_ASSUME_NONNULL_END
