#pragma once

#import <Foundation/Foundation.h>

FOUNDATION_EXPORT NSArray<NSDictionary *> *AGListBridgeClients(void);
FOUNDATION_EXPORT NSDictionary *AGBuildGatewayStatus(NSDictionary *config);
FOUNDATION_EXPORT NSDictionary *AGProbeInterface(NSString *ifname, NSString *host, uint16_t port);
FOUNDATION_EXPORT BOOL AGSetInterfaceMTU(NSString *ifname, NSUInteger mtu, NSError **error);
