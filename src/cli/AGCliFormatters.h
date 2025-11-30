#pragma once

#import <Foundation/Foundation.h>

FOUNDATION_EXPORT void AGPrintJson(id _Nonnull obj);
FOUNDATION_EXPORT BOOL AGResultSucceeded(NSString * _Nullable viewMode, id _Nullable result);
FOUNDATION_EXPORT BOOL AGFormatResult(NSString * _Nullable viewMode, id _Nullable result, BOOL brief, NSString * _Nullable filterIf);
