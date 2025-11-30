#pragma once

#import <Foundation/Foundation.h>

@interface AGHotspotController : NSObject

@property (nonatomic, readonly) NSUInteger autoOffIdleSec;
@property (nonatomic, readonly) NSUInteger currentIdleSec;
@property (nonatomic, readonly) BOOL carPlayActive;
@property (nonatomic, readonly) BOOL carPlayYieldEnabled;
@property (atomic, copy) void (^onEvent)(NSString *eventType, NSDictionary *data);

- (void)applyConfig:(NSDictionary *)config;
- (void)restoreDefaults;
- (void)stop;

/// Programmatically enable or disable iOS Personal Hotspot via Netrb + MobileWiFi.
- (BOOL)setHotspotEnabled:(BOOL)enabled error:(NSError **)error;
- (BOOL)disableHotspot:(NSError **)error;
- (BOOL)hotspotServiceEnabled;
- (NSDictionary *)hotspotStageInfo;

/// Read or update the Personal Hotspot Wi-Fi password via MobileWiFi.
- (NSString *)copyHotspotPassword;
- (BOOL)setHotspotPassword:(NSString *)password error:(NSError **)error;

/// Switch SoftAP band via CoreWiFi: "2.4ghz" (Maximize Compatibility / WPA2) or "5ghz" / "auto" (WPA2/WPA3).
- (BOOL)setSoftAPBand:(NSString *)band error:(NSError **)error;

/// Summary dictionary of hotspot wireless configuration & CarPlay state.
- (NSDictionary *)wirelessInfoWithConfig:(NSDictionary *)config;

@end
