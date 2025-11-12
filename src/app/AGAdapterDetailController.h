#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface AGAdapterDetailController : UITableViewController
- (instancetype)initWithAdapter:(NSDictionary *)adapter
                 resolvedUplink:(NSString *)resolvedUplink
                  hotspotActive:(BOOL)hotspotActive
                     onModified:(void (^ _Nullable)(void))onModified;
@end

/// Full list of all kernel network interfaces (including system/auxiliary tunnels).
@interface AGAllAdaptersController : UITableViewController
- (instancetype)initWithInterfaces:(NSArray<NSDictionary *> *)interfaces
                    resolvedUplink:(NSString *)resolvedUplink
                     hotspotActive:(BOOL)hotspotActive
                        onModified:(void (^ _Nullable)(void))onModified;
@end

NS_ASSUME_NONNULL_END
