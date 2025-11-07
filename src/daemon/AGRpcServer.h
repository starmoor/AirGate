#pragma once

#import <Foundation/Foundation.h>

@class AGTelemetry;
@class AGPfEngine;
@class AGCapture;

@interface AGRpcServer : NSObject

@property (nonatomic, strong) AGTelemetry *telemetry;
@property (nonatomic, strong) AGPfEngine *pfEngine;
@property (nonatomic, strong) AGCapture *capture;

- (BOOL)startAtPath:(NSString *)socketPath error:(NSError **)error;
- (void)stop;

@end
