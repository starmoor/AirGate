#pragma once

#import <Foundation/Foundation.h>

@interface AGIpv6Gateway : NSObject

@property (nonatomic, readonly) BOOL enabled;
@property (nonatomic, readonly) BOOL active;

- (void)applyConfig:(NSDictionary *)config;
- (void)stop;
- (NSDictionary *)status;

@end
