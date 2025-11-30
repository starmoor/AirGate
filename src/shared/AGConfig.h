#pragma once

#import <Foundation/Foundation.h>

FOUNDATION_EXPORT NSDictionary *AGConfigDefault(void);
FOUNDATION_EXPORT NSDictionary *AGConfigLoad(void);
FOUNDATION_EXPORT BOOL AGConfigSave(NSDictionary *config, NSError **error);
FOUNDATION_EXPORT NSDictionary *AGConfigMerge(NSDictionary *base, NSDictionary *patch);
FOUNDATION_EXPORT BOOL AGConfigValidatePatch(NSDictionary *patch, NSError **error);

// Enumerate system interfaces with kind/status/IP/MAC/byte counters.
FOUNDATION_EXPORT NSArray<NSDictionary *> *AGListInterfaces(void);

// Resolve effective uplink BSD interface name (e.g. "en0", "utun11", "en2"),
// or nil when mode is "native" / disabled / no candidate available.
FOUNDATION_EXPORT NSString *AGResolveUplinkInterface(NSDictionary *config);

// Enumerate active utun* interfaces with role annotation ("external_vpn" vs "excluded").
FOUNDATION_EXPORT NSArray<NSDictionary *> *AGListUtunInterfaces(NSDictionary *config);
