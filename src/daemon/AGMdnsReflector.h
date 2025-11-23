#pragma once

#import <Foundation/Foundation.h>

@interface AGMdnsReflector : NSObject

@property (nonatomic, readonly) BOOL enabled;
@property (nonatomic, readonly) BOOL active;

- (void)applyConfig:(NSDictionary *)config;
- (void)pause;
- (void)stop;
- (NSDictionary *)status;

@end
