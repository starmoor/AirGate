#pragma once

#import <Foundation/Foundation.h>

@interface AGLocalDnsServer : NSObject

@property (nonatomic, readonly) BOOL enabled;
@property (nonatomic, readonly) BOOL active;
@property (nonatomic, readonly) uint16_t listenPort;

- (void)applyConfig:(NSDictionary *)config;
- (void)stop;
- (NSDictionary *)status;

@end
