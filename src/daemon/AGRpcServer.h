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
- (void)applyRuntimeConfig:(NSDictionary *)cfg;
- (void)publishEvent:(NSString *)type data:(NSDictionary *)data;
- (void)stop;

@end
