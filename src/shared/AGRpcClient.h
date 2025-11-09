#pragma once

#import <Foundation/Foundation.h>

FOUNDATION_EXPORT NSDictionary *AGRpcCall(NSString *method, NSDictionary *params, NSError **error);
FOUNDATION_EXPORT NSString *AGFormatBytes(uint64_t bytes);
