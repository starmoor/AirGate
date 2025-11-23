#pragma once

#import <Foundation/Foundation.h>

typedef void (^AGTlsSnoopEventBlock)(NSDictionary *entry);

@interface AGTlsSnooper : NSObject

@property (nonatomic, readonly) BOOL active;
@property (nonatomic, copy) AGTlsSnoopEventBlock onHello;

- (BOOL)startOnInterface:(NSString *)ifname timeoutSec:(NSUInteger)timeoutSec error:(NSError **)error;
- (NSDictionary *)stop;
- (NSDictionary *)status;
- (NSArray<NSDictionary *> *)recentLogs:(NSUInteger)limit;
- (void)clearLogs;

@end
