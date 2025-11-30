#pragma once

#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, AGCliAction) {
    AGCliActionRpc = 0,
    AGCliActionWatch,
    AGCliActionCaptureStream,
    AGCliActionHelp,
    AGCliActionVersion,
    AGCliActionError
};

@interface AGCliCommandSpec : NSObject
@property (nonatomic, assign) AGCliAction action;
@property (nonatomic, copy, nullable) NSString *method;
@property (nonatomic, strong, nonnull) NSDictionary *params;
@property (nonatomic, copy, nullable) NSString *viewMode;
@property (nonatomic, copy, nullable) NSString *filterIf;
@property (nonatomic, assign) BOOL forceJson;

// AGCliActionCaptureStream fields
@property (nonatomic, copy, nullable) NSString *streamIface;
@property (nonatomic, assign) NSUInteger streamTimeoutSec;
@property (nonatomic, assign) uint32_t streamSnaplen;

// AGCliActionError fields
@property (nonatomic, assign) int exitCode;
@property (nonatomic, copy, nullable) NSString *errorCode;
@property (nonatomic, copy, nullable) NSString *errorMessage;
@end

FOUNDATION_EXPORT AGCliCommandSpec * _Nonnull AGParseCliCommand(NSArray<NSString *> * _Nonnull args);
