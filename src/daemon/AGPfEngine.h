#pragma once

#import <Foundation/Foundation.h>

@interface AGPfEngine : NSObject

@property (nonatomic, readonly) BOOL available;
@property (nonatomic, readonly) NSUInteger activeBlockCount;
@property (nonatomic, readonly) NSUInteger activeRedirectCount;

- (BOOL)applyConfig:(NSDictionary *)config error:(NSError **)error;
- (void)clearAll;

@end
