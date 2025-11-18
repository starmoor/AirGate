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
- (BOOL)startStreamOnInterface:(NSString *)ifname
                       snaplen:(uint32_t)snaplen
                    timeoutSec:(NSUInteger)timeoutSec
                      clientFd:(int)clientFd
              handshakeBuilder:(NSData *(^)(NSDictionary *meta))handshakeBuilder
                         error:(NSError **)error;
- (NSDictionary *)stop;
- (void)stopAllStreams;
- (NSArray<NSDictionary *> *)listCaptureFiles;
- (BOOL)deleteCaptureFile:(NSString *)path error:(NSError **)error;

@end
