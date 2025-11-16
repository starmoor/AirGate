#pragma once

#import <Foundation/Foundation.h>

typedef void (^AGDnsSnoopEventBlock)(NSDictionary *entry);

@interface AGDnsSnooper : NSObject

@property (nonatomic, readonly) BOOL active;
@property (nonatomic, copy) AGDnsSnoopEventBlock onQuery;

- (BOOL)startOnInterface:(NSString *)ifname timeoutSec:(NSUInteger)timeoutSec error:(NSError **)error;
- (NSDictionary *)stop;
- (NSDictionary *)status;
- (NSArray<NSDictionary *> *)recentLogs:(NSUInteger)limit;
- (void)clearLogs;

@end
