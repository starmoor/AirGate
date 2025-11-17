#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Manages XNU kernel TCP/IP & bridge sysctl tuning parameters with clean default restoration.
@interface AGGatewayTuning : NSObject

/// Apply gateway tuning keys from config[@"gateway"] (or restore defaults if disabled).
- (BOOL)applyConfig:(NSDictionary *)config error:(NSError **)error;

/// Restore all tunable sysctls to the initial values captured at daemon startup.
- (void)restoreDefaults;

/// Return live sysctl values, captured system defaults, configured values, and read-only XNU stack stats.
- (NSDictionary *)snapshotWithConfig:(NSDictionary *)config;

@end

NS_ASSUME_NONNULL_END
