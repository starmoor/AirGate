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

@property (atomic, readonly) BOOL enabled;
@property (atomic, readonly) BOOL engaged;
@property (atomic, weak, nullable) AGBridgeManager *bridgeManager;
@property (atomic, weak, nullable) AGHotspotController *hotspotController;
@property (atomic, copy, nullable) void (^onConfigMutated)(NSDictionary *updatedConfig);
@property (atomic, copy, nullable) void (^onEvent)(NSString *eventType, NSDictionary *data);

- (void)applyConfig:(NSDictionary *)config;
- (void)stop;
- (NSDictionary *)status;

@end

NS_ASSUME_NONNULL_END
