#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Real-time dual-series throughput area sparkline (Emerald RX + Blue TX with smooth gradient fills).
@interface AGSparklineView : UIView
- (void)pushDownBps:(uint64_t)downBps upBps:(uint64_t)upBps;
- (void)clearHistory;
@end

/// Precision horizontal signal/latency/utilization meter bar with rounded track and semantic fill.
@interface AGSignalBarView : UIView
- (void)configureLabel:(NSString *)label valueText:(NSString *)valueText progress:(CGFloat)progress color:(UIColor *)color;
@end

NS_ASSUME_NONNULL_END
