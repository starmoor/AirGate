#pragma once

#import <Foundation/Foundation.h>

@interface AGCapture : NSObject

@property (nonatomic, readonly) BOOL active;

- (NSDictionary *)status;
- (BOOL)startOnInterface:(NSString *)ifname
              outputPath:(NSString *)outputPath
              timeoutSec:(NSUInteger)timeoutSec
                maxBytes:(uint64_t)maxBytes
                   error:(NSError **)error;
- (NSDictionary *)stop;
- (NSArray<NSDictionary *> *)listCaptureFiles;
- (BOOL)deleteCaptureFile:(NSString *)path error:(NSError **)error;

@end
