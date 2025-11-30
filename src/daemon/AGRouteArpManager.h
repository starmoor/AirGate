#pragma once

#import <Foundation/Foundation.h>
#import <netinet/in.h>

NS_ASSUME_NONNULL_BEGIN

NSError *AGNetCfgError(NSInteger code, NSString *msg);
BOOL AGParseMacBytes(NSString * _Nullable macStr, uint8_t outBytes[_Nonnull 6]);
NSString *AGFormatMacBytes(const uint8_t b[_Nonnull 6]);
BOOL AGParseCidr(NSString * _Nullable cidr, struct in_addr *outAddr, int *outPrefix);

/// Manages kernel static IPv4 routes and static ARP bindings via PF_ROUTE sockets.
@interface AGRouteArpManager : NSObject

- (void)syncStaticRoutes:(NSArray<NSDictionary *> *)desiredRoutes;
- (void)syncStaticArp:(NSArray<NSDictionary *> *)desiredArp;
- (void)restoreDefaults;

- (BOOL)addStaticRouteDst:(NSString *)dst
                  gateway:(nullable NSString *)gateway
                interface:(nullable NSString *)ifname
                    error:(NSError **)error;
- (BOOL)deleteStaticRouteDst:(NSString *)dst
                     gateway:(nullable NSString *)gateway
                   interface:(nullable NSString *)ifname
                       error:(NSError **)error;
- (BOOL)setUnmanagedDefaultGateway:(NSString *)gateway
                         interface:(nullable NSString *)ifname
                             error:(NSError **)error;

- (BOOL)addStaticArpIp:(NSString *)ip
                   mac:(NSString *)mac
             interface:(nullable NSString *)ifname
                 error:(NSError **)error;
- (BOOL)deleteStaticArpIp:(NSString *)ip error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
