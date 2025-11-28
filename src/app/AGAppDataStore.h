#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSNotificationName const AGDataStoreDidUpdateNotification;

/// Centralized foreground state store for AirGate.app.
/// Performs zero polling unless telemetry is explicitly enabled AND the app is in the foreground.
@interface AGAppDataStore : NSObject

+ (instancetype)shared;

@property (nonatomic, assign, readonly) BOOL daemonReachable;
@property (nonatomic, copy, readonly, nullable) NSString *lastError;
@property (nonatomic, assign, readonly) BOOL isRefreshing;

@property (nonatomic, strong, readonly, nullable) NSDictionary *daemonPing;
@property (nonatomic, strong, readonly, nullable) NSDictionary *gatewayStatus;
@property (nonatomic, strong, readonly, nullable) NSDictionary *config;
@property (nonatomic, strong, readonly, nullable) NSDictionary *topology;
@property (nonatomic, strong, readonly) NSArray<NSDictionary *> *interfaces;
@property (nonatomic, strong, readonly) NSArray<NSDictionary *> *clients;
@property (nonatomic, strong, readonly, nullable) NSDictionary *captureStatus;

- (void)refreshAllWithCompletion:(void (^ _Nullable)(void))completion;
- (void)refreshFastStatusWithCompletion:(void (^ _Nullable)(void))completion;

/// Lifecycle hooks called by AppDelegate to ensure zero background timers.
- (void)handleEnterForeground;
- (void)handleEnterBackground;

@end

NS_ASSUME_NONNULL_END
