#pragma once

#import <Foundation/Foundation.h>

@class AGBridgeManager;
@class AGHotspotController;

NS_ASSUME_NONNULL_BEGIN

/// Event-driven USB Ethernet WAN takeover watcher (portable travel-router mode).
/// Watches SCDynamicStore IPv4 interface changes with zero polling; when enabled and a USB
/// Ethernet interface acquires IPv4, switches uplink to USB (NAT mode) or attaches it to
/// bridge100 (L2 bridge mode), optionally starts Personal Hotspot, and restores previous
/// uplink config cleanly when unplugged.
@interface AGUsbWanWatcher : NSObject

@property (nonatomic, readonly) BOOL enabled;
@property (nonatomic, readonly) BOOL engaged;
@property (nonatomic, weak, nullable) AGBridgeManager *bridgeManager;
@property (nonatomic, weak, nullable) AGHotspotController *hotspotController;
@property (nonatomic, copy, nullable) void (^onConfigMutated)(NSDictionary *updatedConfig);
@property (nonatomic, copy, nullable) void (^onEvent)(NSString *eventType, NSDictionary *data);

- (void)applyConfig:(NSDictionary *)config;
- (void)stop;
- (NSDictionary *)status;

@end

NS_ASSUME_NONNULL_END
