#pragma once

#import <Foundation/Foundation.h>

@class AGTelemetry;
@class AGPfEngine;
@class AGCapture;
@class AGHotspotController;
@class AGFailoverWatcher;
@class AGDnsSnooper;
@class AGTlsSnooper;
@class AGMdnsReflector;
@class AGPowerGuard;
@class AGGatewayTuning;
@class AGBridgeManager;
@class AGWiFiRadio;
@class AGCellularRadio;
@class AGEgressInspector;
@class AGDiagnostics;
@class AGNetConfigManager;
@class AGNatPmpServer;
@class AGUsbWanWatcher;
@class AGBonjourBrowser;
@class AGLocalDnsServer;
@class AGIpv6Gateway;
@class AGLanScanner;
@class AGUpnpIgdServer;
@class AGWifiKeepAlive;

typedef NSDictionary *(^AGRpcHandler)(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff);

static inline NSString *AGParamString(NSDictionary *params, NSString *key, NSString *fallback) {
    id val = params[key];
    return [val isKindOfClass:[NSString class]] ? (NSString *)val : fallback;
}

static inline NSNumber *AGParamNumber(NSDictionary *params, NSString *key) {
    id val = params[key];
    return [val isKindOfClass:[NSNumber class]] ? (NSNumber *)val : nil;
}

static inline BOOL AGParamBool(NSDictionary *params, NSString *key, BOOL fallback) {
    id val = params[key];
    return [val isKindOfClass:[NSNumber class]] ? [(NSNumber *)val boolValue] : fallback;
}

static inline NSInteger AGParamIntClamped(NSDictionary *params, NSString *key, NSInteger fallback, NSInteger minVal, NSInteger maxVal) {
    id val = params[key];
    if (![val isKindOfClass:[NSNumber class]]) return fallback;
    NSInteger v = [(NSNumber *)val integerValue];
    if (v < minVal) return minVal;
    if (v > maxVal) return maxVal;
    return v;
}

static inline uint64_t AGParamUInt64Clamped(NSDictionary *params, NSString *key, uint64_t fallback, uint64_t minVal, uint64_t maxVal) {
    id val = params[key];
    if (![val isKindOfClass:[NSNumber class]]) return fallback;
    long long raw = [(NSNumber *)val longLongValue];
    if (raw < 0) return minVal;
    uint64_t v = (uint64_t)raw;
    if (v < minVal) return minVal;
    if (v > maxVal) return maxVal;
    return v;
}

static inline NSDictionary *AGParamDict(NSDictionary *params, NSString *key) {
    id val = params[key];
    return [val isKindOfClass:[NSDictionary class]] ? (NSDictionary *)val : nil;
}

static inline NSArray *AGParamArray(NSDictionary *params, NSString *key) {
    id val = params[key];
    return [val isKindOfClass:[NSArray class]] ? (NSArray *)val : nil;
}

@interface AGRpcServer : NSObject

@property (nonatomic, strong) AGTelemetry *telemetry;
@property (nonatomic, strong) AGPfEngine *pfEngine;
@property (nonatomic, strong) AGCapture *capture;
@property (nonatomic, strong) AGHotspotController *hotspotController;
@property (nonatomic, strong) AGFailoverWatcher *failoverWatcher;
@property (nonatomic, strong) AGDnsSnooper *dnsSnooper;
@property (nonatomic, strong) AGTlsSnooper *tlsSnooper;
@property (nonatomic, strong) AGMdnsReflector *mdnsReflector;
@property (nonatomic, strong) AGPowerGuard *powerGuard;
@property (nonatomic, strong) AGGatewayTuning *gatewayTuning;
@property (nonatomic, strong) AGBridgeManager *bridgeManager;
@property (nonatomic, strong) AGWiFiRadio *wifiRadio;
@property (nonatomic, strong) AGCellularRadio *cellularRadio;
@property (nonatomic, strong) AGEgressInspector *egressInspector;
@property (nonatomic, strong) AGDiagnostics *diagnostics;
@property (nonatomic, strong) AGNetConfigManager *netConfig;
@property (nonatomic, strong) AGNatPmpServer *natPmpServer;
@property (nonatomic, strong) AGUsbWanWatcher *usbWanWatcher;
@property (nonatomic, strong) AGBonjourBrowser *bonjourBrowser;
@property (nonatomic, strong) AGLocalDnsServer *localDnsServer;
@property (nonatomic, strong) AGIpv6Gateway *ipv6Gateway;
@property (nonatomic, strong) AGLanScanner *lanScanner;
@property (nonatomic, strong) AGUpnpIgdServer *upnpServer;
@property (nonatomic, strong) AGWifiKeepAlive *wifiKeepAlive;

- (BOOL)startAtPath:(NSString *)socketPath error:(NSError **)error;
- (void)publishEvent:(NSString *)type data:(NSDictionary *)data;
- (void)stop;

@end

@interface AGRpcServer (Handlers)

- (void)applyRuntimeConfig:(NSDictionary *)cfg;
- (NSDictionary *)errorResponse:(id)reqId code:(NSInteger)code message:(NSString *)msg;
- (NSDictionary *)okResponse:(id)reqId result:(id)result;
- (NSDictionary *)performConfigMutation:(NSDictionary *(^)(void))block;
- (NSUInteger)subscriberCount;
- (time_t)startTime;
- (NSArray<NSString *> *)registeredMethodNames;

- (void)registerSystemHandlers:(NSMutableDictionary<NSString *, AGRpcHandler> *)handlers;
- (void)registerNetworkHandlers:(NSMutableDictionary<NSString *, AGRpcHandler> *)handlers;
- (void)registerServiceHandlers:(NSMutableDictionary<NSString *, AGRpcHandler> *)handlers;

@end
