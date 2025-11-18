#pragma once

#import <Foundation/Foundation.h>

// On-demand CoreWiFi RF telemetry & nearby AP / channel congestion scanner.
// Zero background polling: CWFInterface is activated only during explicit queries.
@interface AGWiFiRadio : NSObject

- (NSDictionary *)radioInfo;
- (NSDictionary *)scanNearbyAPsWithError:(NSError **)error;

@end
