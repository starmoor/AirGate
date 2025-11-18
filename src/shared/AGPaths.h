#pragma once

#import <Foundation/Foundation.h>
#ifdef THEOS_PACKAGE_SCHEME_ROOTHIDE
#import <roothide.h>
#else
static inline NSString *jbroot(NSString *path) {
    if (!path) return @"/var/jb";
    if ([path hasPrefix:@"/var/jb"]) return path;
    if ([path hasPrefix:@"/"]) return [@"/var/jb" stringByAppendingString:path];
    return [@"/var/jb/" stringByAppendingString:path];
}
#endif

#define AG_VERSION "0.2.0"

static inline NSString *AGConfigPath(void) {
    return jbroot(@"/var/mobile/Library/Preferences/com.starmoor.airgate.json");
}

static inline NSString *AGSocketPath(void) {
    return jbroot(@"/var/run/airgate.sock");
}

static inline NSString *AGLogPath(NSString *component) {
    return jbroot([NSString stringWithFormat:@"/var/tmp/airgate-%@.log", component]);
}
