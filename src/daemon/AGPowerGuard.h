#pragma once

#import <Foundation/Foundation.h>

@interface AGPowerGuard : NSObject

@property (nonatomic, readonly) BOOL triggered;
@property (nonatomic, copy) NSArray<NSString *> *(^onTrigger)(BOOL pauseHeavy, BOOL disableHotspot, NSString *reason);
@property (nonatomic, copy) void (^onClear)(void);
@property (nonatomic, copy) void (^onEvent)(NSString *eventType, NSDictionary *data);

- (void)applyConfig:(NSDictionary *)config;
- (void)stop;
- (NSDictionary *)status;

@end
