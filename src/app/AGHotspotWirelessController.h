#pragma once

#import <UIKit/UIKit.h>

@interface AGHotspotWirelessController : UITableViewController
- (instancetype)initWithOnModified:(void (^)(void))onModified;
@end
