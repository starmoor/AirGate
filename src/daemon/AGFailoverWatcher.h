#pragma once

#import <Foundation/Foundation.h>

typedef void (^AGFailoverEventBlock)(NSString *eventType, NSDictionary *data);

@interface AGFailoverWatcher : NSObject

@property (nonatomic, copy) AGFailoverEventBlock onEvent;
@property (nonatomic, readonly) BOOL active;
@property (nonatomic, readonly) BOOL failoverTriggered;
@property (nonatomic, readonly, copy) NSString *originalMode;
@property (nonatomic, readonly, copy) NSString *originalInterface;
@property (nonatomic, readonly, copy) NSString *activeFallback;
@property (nonatomic, readonly, copy) NSString *lastReason;

- (void)applyConfig:(NSDictionary *)config;
- (NSDictionary *)status;
- (void)resetState;
- (void)stop;

@end
