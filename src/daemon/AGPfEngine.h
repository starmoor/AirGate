#pragma once

#import <Foundation/Foundation.h>

@interface AGPfEngine : NSObject

@property (nonatomic, readonly) BOOL available;
@property (nonatomic, readonly) NSUInteger activeBlockCount;
@property (nonatomic, readonly) NSUInteger activeRedirectCount;
@property (nonatomic, readonly) NSUInteger activeDnsOverrideCount;
@property (nonatomic, readonly) NSUInteger activePortForwardCount;

- (BOOL)applyConfig:(NSDictionary *)config error:(NSError **)error;
- (void)clearAll;

@end
