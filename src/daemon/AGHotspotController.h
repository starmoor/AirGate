#pragma once

#import <Foundation/Foundation.h>

@interface AGHotspotController : NSObject

@property (nonatomic, readonly) NSUInteger autoOffIdleSec;
@property (nonatomic, readonly) NSUInteger currentIdleSec;

- (void)applyConfig:(NSDictionary *)config;
- (void)stop;

/// Programmatically disable iOS Personal Hotspot via Netrb.framework.
- (BOOL)disableHotspot:(NSError **)error;

@end
