#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Persistent L2/L3 network configuration manager:
/// - Static IPv4 routes (PF_ROUTE RTM_ADD / RTM_DELETE)
/// - Static ARP entries (PF_ROUTE RTF_STATIC | RTF_LLINFO)
/// - Interface MAC address overrides (SIOCSIFLLADDR) with original MAC restore
/// - DHCP client inspection & control (SystemConfiguration / SIOCAIFADDR)
/// - Hotspot static DHCP lease reservations (bootpd /var/db/dhcpd_leases)
@interface AGNetConfigManager : NSObject

- (void)applyConfig:(NSDictionary *)config;
- (void)restoreDefaults;

// Static IPv4 routes
- (BOOL)addStaticRouteDst:(NSString *)dst
                  gateway:(nullable NSString *)gateway
                interface:(nullable NSString *)ifname
                    error:(NSError **)error;
- (BOOL)deleteStaticRouteDst:(NSString *)dst
                     gateway:(nullable NSString *)gateway
                   interface:(nullable NSString *)ifname
                       error:(NSError **)error;

// Static ARP bindings
- (BOOL)addStaticArpIp:(NSString *)ip
                   mac:(NSString *)mac
             interface:(nullable NSString *)ifname
                 error:(NSError **)error;
- (BOOL)deleteStaticArpIp:(NSString *)ip error:(NSError **)error;

// Interface MAC override
- (BOOL)setMacAddress:(NSString *)mac onInterface:(NSString *)ifname error:(NSError **)error;
- (BOOL)restoreMacOnInterface:(NSString *)ifname error:(NSError **)error;
- (NSDictionary<NSString *, NSString *> *)originalMacs;
+ (NSString *)randomLocalMac;

// DHCP client info & control
- (NSDictionary *)dhcpClientInfoForInterface:(NSString *)ifname;
- (BOOL)renewDhcpClientOnInterface:(NSString *)ifname error:(NSError **)error;
- (BOOL)setDhcpClientStaticOnInterface:(NSString *)ifname
                                    ip:(NSString *)ip
                               netmask:(NSString *)netmask
                                router:(nullable NSString *)router
                                 error:(NSError **)error;
- (BOOL)setDhcpClientAutoOnInterface:(NSString *)ifname error:(NSError **)error;

// Hotspot static DHCP leases (bootpd)
- (BOOL)syncStaticDhcpLeases:(NSArray<NSDictionary *> *)leases error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
