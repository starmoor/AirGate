#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface AGTopologyController : UITableViewController

@property (nonatomic, copy, nullable) void (^onOpenAdapter)(NSString *ifaceName, UIViewController *presenter);
@property (nonatomic, copy, nullable) void (^onOpenClient)(NSDictionary *client, UIViewController *presenter);

- (instancetype)initWithTopology:(nullable NSDictionary *)initialTopology;

@end

NS_ASSUME_NONNULL_END
