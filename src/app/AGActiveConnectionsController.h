#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface AGActiveConnectionsController : UITableViewController
- (instancetype)initWithFilterIP:(nullable NSString *)clientIP;
@end

NS_ASSUME_NONNULL_END
