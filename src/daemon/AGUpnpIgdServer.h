#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Opt-in UPnP IGD v1 (SSDP UDP 1900 + HTTP/SOAP WANIPConnection:1) automatic port-mapping server.
/// Shares AGPfEngine dynamic port forwards alongside NAT-PMP/PCP. Zero sockets/timers when disabled.
@interface AGUpnpIgdServer : NSObject

@property (nonatomic, readonly) BOOL active;
@property (nonatomic, copy, nullable) void (^onLeasesChanged)(NSArray<NSDictionary *> *pfForwards);
@property (nonatomic, copy, nullable) void (^onEvent)(NSString *eventType, NSDictionary *data);

- (void)applyConfig:(NSDictionary *)config;
- (void)stop;
- (void)clearLeases;
- (NSDictionary *)status;

@end

NS_ASSUME_NONNULL_END
