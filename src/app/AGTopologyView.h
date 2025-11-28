#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Borderless icon-first interactive network topology card (CAShapeLayer + UIKit).
/// Supports dual-mode presentation: Host Network mode (hotspot off) and Gateway mode (hotspot on).
@interface AGTopologyView : UIView

@property (nonatomic, assign) BOOL showExpandButton;
@property (nonatomic, copy, nullable) void (^onExpandTapped)(void);
@property (nonatomic, copy, nullable) void (^onUplinkTapped)(NSString *ifaceName);
@property (nonatomic, copy, nullable) void (^onGatewayTapped)(void);
@property (nonatomic, copy, nullable) void (^onClientTapped)(NSDictionary * _Nullable client);

- (void)updateWithTopology:(nullable NSDictionary *)topology daemonReachable:(BOOL)reachable;

/// Recommended height for the topology card.
+ (CGFloat)preferredHeightForTopology:(nullable NSDictionary *)topology;

@end

NS_ASSUME_NONNULL_END
