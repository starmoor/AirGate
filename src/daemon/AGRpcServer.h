#pragma once

#import <Foundation/Foundation.h>

@interface AGRpcServer : NSObject

- (BOOL)startAtPath:(NSString *)socketPath error:(NSError **)error;
- (void)stop;

@end
