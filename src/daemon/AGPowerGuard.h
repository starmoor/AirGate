#pragma once

#import <Foundation/Foundation.h>

@interface AGPowerGuard : NSObject

@property (atomic, readonly) BOOL triggered;
@property (atomic, copy) NSArray<NSString *> *(^onTrigger)(BOOL pauseHeavy, BOOL disableHotspot, NSString *reason);
@property (atomic, copy) void (^onClear)(void);
@property (atomic, copy) NSArray<NSString *> *(^onStateChanged)(BOOL pauseHeavy, BOOL disableHotspot, BOOL restoreHeavy, NSString *reason);
@property (atomic, copy) void (^onEvent)(NSString *eventType, NSDictionary *data);

- (void)applyConfig:(NSDictionary *)config;
- (void)stop;
- (NSDictionary *)status;

@end
