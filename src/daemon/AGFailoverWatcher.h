#pragma once

#import <Foundation/Foundation.h>

typedef void (^AGFailoverEventBlock)(NSString *eventType, NSDictionary *data);

@interface AGFailoverWatcher : NSObject

@property (atomic, copy) AGFailoverEventBlock onEvent;
@property (atomic, copy) void (^onConfigMutated)(NSDictionary *cfg);
@property (atomic, readonly) BOOL active;
@property (atomic, readonly) BOOL failoverTriggered;
@property (atomic, readonly, copy) NSString *originalMode;
@property (atomic, readonly, copy) NSString *originalInterface;
@property (atomic, readonly, copy) NSString *activeFallback;
@property (atomic, readonly, copy) NSString *lastReason;

- (void)applyConfig:(NSDictionary *)config;
- (NSDictionary *)status;
- (void)resetState;
- (void)stop;

@end
