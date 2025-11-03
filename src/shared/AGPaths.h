#pragma once

#import <Foundation/Foundation.h>
#import <roothide.h>

#define AG_VERSION "0.1.0"

static inline NSString *AGConfigPath(void) {
    return jbroot(@"/var/mobile/Library/Preferences/com.starmoor.airgate.json");
}

static inline NSString *AGSocketPath(void) {
    return jbroot(@"/var/run/airgate.sock");
}

static inline NSString *AGLogPath(NSString *component) {
    return jbroot([NSString stringWithFormat:@"/var/tmp/airgate-%@.log", component]);
}
