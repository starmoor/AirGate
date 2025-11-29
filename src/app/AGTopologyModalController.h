#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Full-Screen Interactive Topology Workbench:
/// - Pan & Pinch-to-Zoom spatial topology canvas (WAN -> Uplink/Failover -> AirGate Core + Side Branches -> Individual Clients)
/// - Tap any node to inspect live details & execute direct actions in the floating Bottom Inspector Panel
/// - One-tap WAN Egress Probe & Mermaid Export
@interface AGTopologyModalController : UIViewController

/// Optional node to pre-select upon opening (e.g. @"uplink", @"gateway", @"wan").
@property (nonatomic, copy, nullable) NSString *initialSelectedNodeId;

@end

NS_ASSUME_NONNULL_END
