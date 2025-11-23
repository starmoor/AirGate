#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AGEgressInspector : NSObject

- (NSDictionary<NSString *, id> *)inspectInterface:(nullable NSString *)iface;

@end

NS_ASSUME_NONNULL_END
