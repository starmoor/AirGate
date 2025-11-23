#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AGDiagnostics : NSObject

- (NSDictionary<NSString *, id> *)pingHost:(NSString *)host
                                 interface:(nullable NSString *)iface
                                     count:(NSInteger)count
                                intervalMs:(NSInteger)intervalMs
                                 timeoutMs:(NSInteger)timeoutMs;

- (NSDictionary<NSString *, id> *)tracerouteHost:(NSString *)host
                                       interface:(nullable NSString *)iface
                                         maxHops:(NSInteger)maxHops
                                       timeoutMs:(NSInteger)timeoutMs;

- (NSDictionary<NSString *, id> *)sendWakeOnLanMac:(NSString *)mac
                                         interface:(nullable NSString *)iface
                                         broadcast:(nullable NSString *)broadcast
                                              port:(NSInteger)port;

@end

NS_ASSUME_NONNULL_END
