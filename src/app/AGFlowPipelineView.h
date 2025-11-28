#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Brand-new compact horizontal 3-node interactive signal-flow visualizer:
/// [ Uplink (Flag + IP + Tag) ] ──(PF NAT / L2)──▶ [ AirGate Core ] ──(Wi-Fi/USB)──▶ [ Clients ]
/// Uses CoreGraphics + animated CAShapeLayer dashes when traffic is active.
@interface AGFlowPipelineView : UIView

@property (nonatomic, copy, nullable) void (^onTapNode)(NSString *nodeKey);
@property (nonatomic, copy, nullable) void (^onTapPipeline)(void);

- (void)applyTopology:(NSDictionary * _Nullable)topology;

@end

NS_ASSUME_NONNULL_END
