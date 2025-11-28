#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Async JSON-RPC helper that runs on a background queue and invokes completion on the main queue.
void AGRpcAsync(NSString *method,
                NSDictionary * _Nullable params,
                void (^ _Nullable completion)(NSDictionary * _Nullable result,
                                              NSDictionary * _Nullable rawResp,
                                              NSString * _Nullable errorMessage));

/// Format bytes-per-second into a compact rate string, e.g. "1.4 MB/s".
NSString *AGFormatSpeed(uint64_t bps);

/// Design System: Precision Hardware Console palette & components (Light + Dark adaptive).
@interface AGTheme : NSObject

// Surfaces
+ (UIColor *)canvasColor;
+ (UIColor *)cardColor;
+ (UIColor *)elevatedCardColor;
+ (UIColor *)cardBorderColor;
+ (UIColor *)separatorColor;

// Semantic Accents
+ (UIColor *)accentBlue;
+ (UIColor *)accentEmerald;
+ (UIColor *)accentViolet;
+ (UIColor *)accentAmber;
+ (UIColor *)accentRose;
+ (UIColor *)accentCyan;

// Text
+ (UIColor *)textPrimary;
+ (UIColor *)textSecondary;
+ (UIColor *)textTertiary;

// Typography
+ (UIFont *)fontTitle:(CGFloat)size;
+ (UIFont *)fontRounded:(CGFloat)size weight:(UIFontWeight)weight;
+ (UIFont *)fontBody:(CGFloat)size weight:(UIFontWeight)weight;
+ (UIFont *)fontMono:(CGFloat)size weight:(UIFontWeight)weight;

// Haptics
+ (void)hapticLight;
+ (void)hapticMedium;
+ (void)hapticSuccess;
+ (void)hapticWarning;

// Component Factories
+ (UIView *)makeCardView;
+ (void)styleCardLayer:(UIView *)view;
+ (UIView *)makePillBadgeWithText:(NSString *)text color:(UIColor *)color;
+ (UIView *)makeIconTile:(NSString *)symbolName color:(UIColor *)color size:(CGFloat)size;
+ (UILabel *)makeSectionHeader:(NSString *)title;

// Toast Notification
+ (void)showToast:(NSString *)message inView:(UIView *)view isError:(BOOL)isError;

@end

/// Reusable tactile card view that updates its subtle border color on Light/Dark trait changes.
@interface AGCardView : UIControl
@property (nonatomic, strong, nullable) UIColor *customBorderColor;
@end

/// Reusable pill label with automatic intrinsic padding.
@interface AGPillLabel : UILabel
@property (nonatomic, assign) UIEdgeInsets contentInsets;
+ (instancetype)pillWithText:(NSString *)text color:(UIColor *)color;
- (void)applyText:(NSString *)text color:(UIColor *)color;
@end

NS_ASSUME_NONNULL_END
