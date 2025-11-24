#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Opt-in RFC 6886 (NAT-PMP v0) & RFC 6887 (PCP v2 MAP) automatic port-mapping server.
/// Listens on UDP 5351 when enabled; zero sockets/timers when disabled.
@interface AGNatPmpServer : NSObject

@property (nonatomic, readonly) BOOL active;
@property (nonatomic, copy, nullable) void (^onLeasesChanged)(NSArray<NSDictionary *> *pfForwards);
@property (nonatomic, copy, nullable) void (^onEvent)(NSString *eventType, NSDictionary *data);

- (void)applyConfig:(NSDictionary *)config;
- (void)stop;
- (void)clearLeases;
- (NSDictionary *)status;

@end

NS_ASSUME_NONNULL_END
