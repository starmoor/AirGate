#pragma once

#import <Foundation/Foundation.h>

@class AGRouteArpManager;

NS_ASSUME_NONNULL_BEGIN

/// Manages DHCP client inspection/control (SystemConfiguration + SIOCAIFADDR fallback)
/// and hotspot static DHCP lease reservations (bootpd /var/db/dhcpd_leases).
@interface AGDhcpConfigManager : NSObject

- (instancetype)initWithRouteArpManager:(nullable AGRouteArpManager *)routeArpManager;

- (NSDictionary *)dhcpClientInfoForInterface:(NSString *)ifname;
- (BOOL)renewDhcpClientOnInterface:(NSString *)ifname error:(NSError **)error;
- (BOOL)setDhcpClientStaticOnInterface:(NSString *)ifname
                                    ip:(NSString *)ip
                               netmask:(NSString *)netmask
                                router:(nullable NSString *)router
                                 error:(NSError **)error;
- (BOOL)setDhcpClientAutoOnInterface:(NSString *)ifname error:(NSError **)error;

- (BOOL)syncStaticDhcpLeases:(NSArray<NSDictionary *> *)leases error:(NSError **)error;
- (BOOL)hasPinnedDhcpLeases;

@end

NS_ASSUME_NONNULL_END
