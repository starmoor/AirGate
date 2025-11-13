#pragma once

#import <Foundation/Foundation.h>

@interface AGHotspotController : NSObject

@property (nonatomic, readonly) NSUInteger autoOffIdleSec;
@property (nonatomic, readonly) NSUInteger currentIdleSec;

- (void)applyConfig:(NSDictionary *)config;
- (void)stop;

/// Programmatically enable or disable iOS Personal Hotspot via Netrb.framework.
- (BOOL)setHotspotEnabled:(BOOL)enabled error:(NSError **)error;
- (BOOL)disableHotspot:(NSError **)error;
- (BOOL)hotspotServiceEnabled;

@end
