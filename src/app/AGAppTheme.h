#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Async JSON-RPC helper (background queue -> main queue completion).
void AGRpcAsync(NSString *method,
                NSDictionary * _Nullable params,
                void (^ _Nullable completion)(NSDictionary * _Nullable result,
                                              NSDictionary * _Nullable rawResp,
                                              NSString * _Nullable errorMessage));

/// Format bytes-per-second into a compact tabular rate string, e.g. "1.42 MB/s".
NSString *AGFormatSpeed(uint64_t bps);

/// Hierarchical SF Symbol helper for authentic Apple Pro depth.
UIImage * _Nullable AGProSymbol(NSString *name, CGFloat pointSize, UIImageSymbolWeight weight, UIColor * _Nullable tint);

#pragma mark - Apple Pro Design Tokens

@interface AGTheme : NSObject

// Pure Apple System Surfaces
+ (UIColor *)canvasColor;       // systemGroupedBackgroundColor
+ (UIColor *)cardColor;         // secondarySystemGroupedBackgroundColor
+ (UIColor *)elevatedCardColor; // tertiarySystemGroupedBackgroundColor
+ (UIColor *)cardBorderColor;   // Subtle hairline border (visible mainly in Dark mode)
+ (UIColor *)separatorColor;    // systemSeparatorColor

// Apple Semantic Accents
+ (UIColor *)accentBlue;        // systemBlueColor
+ (UIColor *)accentEmerald;     // systemGreenColor
+ (UIColor *)accentViolet;      // systemIndigoColor / systemPurpleColor
+ (UIColor *)accentAmber;       // systemOrangeColor
+ (UIColor *)accentRose;        // systemPinkColor / systemRedColor
+ (UIColor *)accentCyan;        // systemTealColor

// Typography Hierarchy
+ (UIColor *)textPrimary;
+ (UIColor *)textSecondary;
+ (UIColor *)textTertiary;

+ (UIFont *)fontTitle:(CGFloat)size;
+ (UIFont *)fontRounded:(CGFloat)size weight:(UIFontWeight)weight;
+ (UIFont *)fontBody:(CGFloat)size weight:(UIFontWeight)weight;
+ (UIFont *)fontMono:(CGFloat)size weight:(UIFontWeight)weight;
+ (UIFont *)fontTabular:(CGFloat)size weight:(UIFontWeight)weight;

// Tactile Feedback
+ (void)hapticLight;
+ (void)hapticMedium;
+ (void)hapticSuccess;
+ (void)hapticWarning;

// Factories
+ (UIView *)makeIconBadge:(NSString *)symbol color:(UIColor *)color size:(CGFloat)size;
+ (UILabel *)makeEyebrow:(NSString *)title;
+ (UIView *)makeSectionHeaderRow:(NSString *)title actionTitle:(NSString * _Nullable)actionTitle target:(id _Nullable)target action:(SEL _Nullable)action;
+ (UIView *)makeDivider;

// Floating Glass Toast
+ (void)showToast:(NSString *)message inView:(UIView *)view isError:(BOOL)isError;

@end

#pragma mark - Tactile Apple Pro Surfaces & Controls

/// Squircle card with light-mode soft ambient shadow, dark-mode hairline rim, and optional spring press feedback.
@interface AGCardView : UIControl
@property (nonatomic, assign) BOOL interactive;
@property (nonatomic, strong, nullable) UIColor *customBorderColor;
@end

/// Soft tinted pill badge (e.g. "PF NAT", "Fake-IP", "🇯🇵 JP", "5G SA").
@interface AGPillLabel : UILabel
@property (nonatomic, assign) UIEdgeInsets contentInsets;
+ (instancetype)pillWithText:(NSString *)text color:(UIColor *)color;
- (void)applyText:(NSString *)text color:(UIColor *)color;
@end

/// iOS Control-Center-style tactile dual-line capsule toggle button.
@interface AGCapsuleToggle : UIControl
- (void)configureTitle:(NSString *)title
              subtitle:(NSString *)subtitle
                symbol:(NSString *)symbol
                active:(BOOL)active
           activeColor:(UIColor *)activeColor;
@end

/// Compact KPI Metric tile (Eyebrow + Tabular Hero Value + Subtitle).
@interface AGMetricTile : UIView
- (void)configureEyebrow:(NSString *)eyebrow value:(NSString *)value subtitle:(NSString * _Nullable)subtitle accent:(UIColor *)accent;
@end

/// Reusable sleek row inside any AGCardView (Hierarchical icon + Title + Mono subtitle + Right value/chevron/switch).
@interface AGProRow : UIControl
@property (nonatomic, strong, readonly) UILabel *titleLabel;
@property (nonatomic, strong, readonly) UILabel *subtitleLabel;
@property (nonatomic, strong, readonly) UILabel *valueLabel;
@property (nonatomic, strong, readonly) UISwitch *toggleSwitch;
@property (nonatomic, strong, readonly) UIImageView *chevronView;

+ (instancetype)rowWithTitle:(NSString *)title
                    subtitle:(NSString * _Nullable)subtitle
                      symbol:(NSString * _Nullable)symbol
                 symbolColor:(UIColor * _Nullable)symbolColor
                       value:(NSString * _Nullable)value
                 showChevron:(BOOL)showChevron
                 showDivider:(BOOL)showDivider;

+ (instancetype)switchRowWithTitle:(NSString *)title
                          subtitle:(NSString * _Nullable)subtitle
                            symbol:(NSString * _Nullable)symbol
                       symbolColor:(UIColor * _Nullable)symbolColor
                                on:(BOOL)on
                               tag:(NSInteger)tag
                            target:(id)target
                            action:(SEL)action
                       showDivider:(BOOL)showDivider;
@end

NS_ASSUME_NONNULL_END
