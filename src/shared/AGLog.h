#pragma once

#import <Foundation/Foundation.h>

FOUNDATION_EXPORT void AGLogInit(NSString *component);
FOUNDATION_EXPORT void AGLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
