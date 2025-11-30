#import <Foundation/Foundation.h>
#import <signal.h>
#import "AGBonjourBrowser.h"
#import "AGBridgeManager.h"
#import "AGCapture.h"
#import "AGCellularRadio.h"
#import "AGConfig.h"
#import "AGDiagnostics.h"
#import "AGDnsSnooper.h"
#import "AGEgressInspector.h"
#import "AGFailoverWatcher.h"
#import "AGGatewayTuning.h"
#import "AGHotspotController.h"
#import "AGIpv6Gateway.h"
#import "AGLanScanner.h"
#import "AGLocalDnsServer.h"
#import "AGLog.h"
#import "AGMdnsReflector.h"
#import "AGNatPmpServer.h"
#import "AGNetConfigManager.h"
#import "AGPaths.h"
#import "AGPfEngine.h"
#import "AGPowerGuard.h"
#import "AGRpcServer.h"
#import "AGTelemetry.h"
#import "AGTlsSnooper.h"
#import "AGUpnpIgdServer.h"
#import "AGUsbWanWatcher.h"
#import "AGWifiKeepAlive.h"
#import "AGWiFiRadio.h"

static AGRpcServer *gServer = nil;

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        AGLogInit(@"daemon");
        AGLog(@"airgated %s starting (pid=%d, uid=%d)", AG_VERSION, getpid(), getuid());

        if (![[NSFileManager defaultManager] fileExistsAtPath:AGConfigPath()]) {
            AGConfigSave(AGConfigDefault(), nil);
        }

        NSDictionary *cfg = AGConfigLoad();

        AGTelemetry *telemetry = [[AGTelemetry alloc] init];
        AGPfEngine *pfEngine = [[AGPfEngine alloc] init];
        AGCapture *capture = [[AGCapture alloc] init];
        AGHotspotController *hotspotController = [[AGHotspotController alloc] init];
        AGFailoverWatcher *failoverWatcher = [[AGFailoverWatcher alloc] init];
        AGDnsSnooper *dnsSnooper = [[AGDnsSnooper alloc] init];
        AGTlsSnooper *tlsSnooper = [[AGTlsSnooper alloc] init];
        AGMdnsReflector *mdnsReflector = [[AGMdnsReflector alloc] init];
        AGPowerGuard *powerGuard = [[AGPowerGuard alloc] init];
        AGGatewayTuning *gatewayTuning = [[AGGatewayTuning alloc] init];
        AGBridgeManager *bridgeManager = [[AGBridgeManager alloc] init];
        AGWiFiRadio *wifiRadio = [[AGWiFiRadio alloc] init];
        AGCellularRadio *cellularRadio = [[AGCellularRadio alloc] init];
        AGEgressInspector *egressInspector = [[AGEgressInspector alloc] init];
        AGDiagnostics *diagnostics = [[AGDiagnostics alloc] init];
        AGNetConfigManager *netConfig = [[AGNetConfigManager alloc] init];
        AGNatPmpServer *natPmpServer = [[AGNatPmpServer alloc] init];
        AGUpnpIgdServer *upnpServer = [[AGUpnpIgdServer alloc] init];
        AGUsbWanWatcher *usbWanWatcher = [[AGUsbWanWatcher alloc] init];
        usbWanWatcher.bridgeManager = bridgeManager;
        usbWanWatcher.hotspotController = hotspotController;
        AGBonjourBrowser *bonjourBrowser = [[AGBonjourBrowser alloc] init];
        AGLocalDnsServer *localDnsServer = [[AGLocalDnsServer alloc] init];
        AGIpv6Gateway *ipv6Gateway = [[AGIpv6Gateway alloc] init];
        AGLanScanner *lanScanner = [[AGLanScanner alloc] init];
        AGWifiKeepAlive *wifiKeepAlive = [[AGWifiKeepAlive alloc] init];

        gServer = [[AGRpcServer alloc] init];
        gServer.telemetry = telemetry;
        gServer.pfEngine = pfEngine;
        gServer.capture = capture;
        gServer.hotspotController = hotspotController;
        gServer.failoverWatcher = failoverWatcher;
        gServer.dnsSnooper = dnsSnooper;
        gServer.tlsSnooper = tlsSnooper;
        gServer.mdnsReflector = mdnsReflector;
        gServer.powerGuard = powerGuard;
        gServer.gatewayTuning = gatewayTuning;
        gServer.bridgeManager = bridgeManager;
        gServer.wifiRadio = wifiRadio;
        gServer.cellularRadio = cellularRadio;
        gServer.egressInspector = egressInspector;
        gServer.diagnostics = diagnostics;
        gServer.netConfig = netConfig;
        gServer.natPmpServer = natPmpServer;
        gServer.usbWanWatcher = usbWanWatcher;
        gServer.bonjourBrowser = bonjourBrowser;
        gServer.localDnsServer = localDnsServer;
        gServer.ipv6Gateway = ipv6Gateway;
        gServer.lanScanner = lanScanner;
        gServer.upnpServer = upnpServer;
        gServer.wifiKeepAlive = wifiKeepAlive;

        // Wire all callbacks before calling applyConfig: on any module.
        __weak AGRpcServer *weakServer = gServer;
        natPmpServer.onLeasesChanged = ^(NSArray<NSDictionary *> *pfForwards) {
            [pfEngine setDynamicPortForwards:pfForwards forSource:@"natpmp"];
        };
        natPmpServer.onEvent = ^(NSString *eventType, NSDictionary *data) {
            [weakServer publishEvent:eventType data:data];
        };
        upnpServer.onLeasesChanged = ^(NSArray<NSDictionary *> *pfForwards) {
            [pfEngine setDynamicPortForwards:pfForwards forSource:@"upnp"];
        };
        upnpServer.onEvent = ^(NSString *eventType, NSDictionary *data) {
            [weakServer publishEvent:eventType data:data];
        };
        wifiKeepAlive.onEvent = ^(NSString *eventType, NSDictionary *data) {
            [weakServer publishEvent:eventType data:data];
        };
        usbWanWatcher.onEvent = ^(NSString *eventType, NSDictionary *data) {
            [weakServer publishEvent:eventType data:data];
        };
        usbWanWatcher.onConfigMutated = ^(NSDictionary *updatedConfig) {
            [weakServer applyRuntimeConfig:updatedConfig];
        };
        hotspotController.onEvent = ^(NSString *eventType, NSDictionary *data) {
            [weakServer publishEvent:eventType data:data];
            [wifiKeepAlive reevaluate];
        };
        failoverWatcher.onEvent = ^(NSString *eventType, NSDictionary *data) {
            [weakServer publishEvent:eventType data:data];
        };
        failoverWatcher.onConfigMutated = ^(NSDictionary *updatedConfig) {
            [weakServer applyRuntimeConfig:updatedConfig];
        };
        dnsSnooper.onQuery = ^(NSDictionary *entry) {
            [weakServer publishEvent:@"dns_snoop.query" data:entry];
        };
        tlsSnooper.onHello = ^(NSDictionary *entry) {
            [weakServer publishEvent:@"tls_snoop.hello" data:entry];
        };
        powerGuard.onEvent = ^(NSString *eventType, NSDictionary *data) {
            [weakServer publishEvent:eventType data:data];
        };
        powerGuard.onStateChanged = ^NSArray<NSString *> *(BOOL pauseHeavy, BOOL disableHotspot, BOOL restoreHeavy, NSString *reason) {
            (void)reason;
            NSMutableArray<NSString *> *paused = [NSMutableArray array];
            if (pauseHeavy) {
                if (capture.active) { [capture stop]; [capture stopAllStreams]; [paused addObject:@"capture"]; }
                if (dnsSnooper.active) { [dnsSnooper stop]; [paused addObject:@"dns_snoop"]; }
                if (tlsSnooper.active) { [tlsSnooper stop]; [paused addObject:@"tls_snoop"]; }
                if (telemetry.running) { [telemetry stop]; [paused addObject:@"telemetry"]; }
                if (mdnsReflector.active) { [mdnsReflector pause]; [paused addObject:@"mdns_reflector"]; }
                if (ipv6Gateway.enabled) { [ipv6Gateway stop]; [paused addObject:@"ipv6_gateway"]; }
                if (localDnsServer.active) { [localDnsServer stop]; [paused addObject:@"local_dns"]; }
                if (natPmpServer.active) { [natPmpServer stop]; [paused addObject:@"natpmp"]; }
                if (upnpServer.active) { [upnpServer stop]; [paused addObject:@"upnp"]; }
                BOOL wasKeepAliveActive = wifiKeepAlive.active;
                [wifiKeepAlive setSuspendedByPowerGuard:YES];
                if (wasKeepAliveActive) { [paused addObject:@"wifi_keepalive"]; }
            }
            if (disableHotspot && [hotspotController hotspotServiceEnabled]) {
                [hotspotController disableHotspot:nil];
                [paused addObject:@"hotspot"];
            }
            if (restoreHeavy) {
                NSDictionary *curCfg = AGConfigLoad();
                [telemetry applyConfig:curCfg];
                [mdnsReflector applyConfig:curCfg];
                [ipv6Gateway applyConfig:curCfg];
                [localDnsServer applyConfig:curCfg];
                [natPmpServer applyConfig:curCfg];
                [upnpServer applyConfig:curCfg];
                [wifiKeepAlive setSuspendedByPowerGuard:NO];
            }
            return [paused copy];
        };

        // Apply initial config after all callbacks are wired.
        [telemetry applyConfig:cfg];
        [pfEngine applyConfig:cfg error:nil];
        [hotspotController applyConfig:cfg];
        [failoverWatcher applyConfig:cfg];
        [mdnsReflector applyConfig:cfg];
        [gatewayTuning applyConfig:cfg error:nil];
        [netConfig applyConfig:cfg];
        [natPmpServer applyConfig:cfg];
        [upnpServer applyConfig:cfg];
        [localDnsServer applyConfig:cfg];
        [ipv6Gateway applyConfig:cfg];
        [wifiKeepAlive applyConfig:cfg];
        [usbWanWatcher applyConfig:cfg];
        [powerGuard applyConfig:cfg];

        signal(SIGPIPE, SIG_IGN);

        NSError *err = nil;
        if (![gServer startAtPath:AGSocketPath() error:&err]) {
            AGLog(@"Failed to start RPC server: %@", err);
            return 1;
        }

        signal(SIGTERM, SIG_IGN);
        signal(SIGINT, SIG_IGN);
        void (^shutdownHandler)(const char *) = ^(const char *sigName) {
            static dispatch_once_t onceToken;
            dispatch_once(&onceToken, ^{
                AGLog(@"airgated received %s, shutting down", sigName);
                [powerGuard stop];
                [wifiKeepAlive stop];
                [usbWanWatcher stop];
                [upnpServer stop];
                [natPmpServer stop];
                [ipv6Gateway stop];
                [localDnsServer stop];
                [mdnsReflector stop];
                [tlsSnooper stop];
                [dnsSnooper stop];
                [failoverWatcher stop];
                [capture stop];
                [capture stopAllStreams];
                [hotspotController restoreDefaults];
                [hotspotController stop];
                [telemetry stop];
                [gatewayTuning restoreDefaults];
                [netConfig restoreDefaults];
                [bridgeManager detachTrackedMembers];
                [pfEngine clearAll];
                [gServer stop];
                exit(0);
            });
        };
        dispatch_source_t termSrc = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(termSrc, ^{
            shutdownHandler("SIGTERM");
        });
        dispatch_resume(termSrc);

        dispatch_source_t intSrc = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGINT, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(intSrc, ^{
            shutdownHandler("SIGINT");
        });
        dispatch_resume(intSrc);

        dispatch_main();
    }
    return 0;
}
