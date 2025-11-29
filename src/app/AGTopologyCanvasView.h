#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Node descriptor emitted when a user taps any node on the interactive spatial topology canvas.
@interface AGTopoNodeItem : NSObject
@property (nonatomic, copy) NSString *nodeId;     // @"wan", @"uplink", @"fallback", @"gateway", @"branch_*", @"client_*"
@property (nonatomic, copy) NSString *role;       // @"wan", @"uplink", @"fallback", @"gateway", @"branch", @"client"
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *subtitle;
@property (nonatomic, copy, nullable) NSString *badge;
@property (nonatomic, copy) NSString *symbol;
@property (nonatomic, strong) UIColor *accent;
@property (nonatomic, strong) NSDictionary *payload;
@property (nonatomic, assign) CGRect frame;
@end

/// Full interactive 3-tier spatial network topology canvas (Freeform / UniFi style):
/// - Architectural subtle dot-grid background
/// - Smooth cubic bezier animated fiber links
/// - Tier 0: WAN / Internet (Country Flag + Public IP + NAT)
/// - Tier 1: Primary Uplink + Optional Failover Standby Uplink
/// - Tier 2: AirGate Gateway Core + Horizontal Side Branches (MITM / DNS / VPN In / USB L2)
/// - Tier 3: Individual Downstream Clients fan-out tree
/// - Direct node selection with glowing halo ring & callback for bottom Inspector Sheet
@interface AGTopologyCanvasView : UIView

@property (nonatomic, copy, nullable) NSString *selectedNodeId;
@property (nonatomic, copy, nullable) void (^onSelectNode)(AGTopoNodeItem * _Nullable item);

/// Rebuild graph layout from a `network.topology` snapshot and return its intrinsic canvas size.
- (CGSize)applyTopology:(NSDictionary * _Nullable)topology canvasWidth:(CGFloat)minWidth;

/// Programmatically select a node by ID (e.g. @"gateway" or @"uplink").
- (void)selectNodeWithId:(NSString * _Nullable)nodeId notify:(BOOL)notify;

@end

NS_ASSUME_NONNULL_END
