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
        [telemetry applyConfig:cfg];

        AGPfEngine *pfEngine = [[AGPfEngine alloc] init];
        [pfEngine applyConfig:cfg error:nil];

        AGCapture *capture = [[AGCapture alloc] init];

        AGHotspotController *hotspotController = [[AGHotspotController alloc] init];
        [hotspotController applyConfig:cfg];

        AGFailoverWatcher *failoverWatcher = [[AGFailoverWatcher alloc] init];
        [failoverWatcher applyConfig:cfg];

        AGDnsSnooper *dnsSnooper = [[AGDnsSnooper alloc] init];
        AGTlsSnooper *tlsSnooper = [[AGTlsSnooper alloc] init];

        AGMdnsReflector *mdnsReflector = [[AGMdnsReflector alloc] init];
        [mdnsReflector applyConfig:cfg];

        AGPowerGuard *powerGuard = [[AGPowerGuard alloc] init];

        AGGatewayTuning *gatewayTuning = [[AGGatewayTuning alloc] init];
        [gatewayTuning applyConfig:cfg error:nil];

        AGBridgeManager *bridgeManager = [[AGBridgeManager alloc] init];
        AGWiFiRadio *wifiRadio = [[AGWiFiRadio alloc] init];
        AGCellularRadio *cellularRadio = [[AGCellularRadio alloc] init];
        AGEgressInspector *egressInspector = [[AGEgressInspector alloc] init];
        AGDiagnostics *diagnostics = [[AGDiagnostics alloc] init];
        AGNetConfigManager *netConfig = [[AGNetConfigManager alloc] init];
        [netConfig applyConfig:cfg];

        AGNatPmpServer *natPmpServer = [[AGNatPmpServer alloc] init];
        natPmpServer.onLeasesChanged = ^(NSArray<NSDictionary *> *pfForwards) {
            [pfEngine setDynamicPortForwards:pfForwards forSource:@"natpmp"];
        };
        [natPmpServer applyConfig:cfg];

        AGUpnpIgdServer *upnpServer = [[AGUpnpIgdServer alloc] init];
        upnpServer.onLeasesChanged = ^(NSArray<NSDictionary *> *pfForwards) {
            [pfEngine setDynamicPortForwards:pfForwards forSource:@"upnp"];
        };
        [upnpServer applyConfig:cfg];

        AGUsbWanWatcher *usbWanWatcher = [[AGUsbWanWatcher alloc] init];
        usbWanWatcher.bridgeManager = bridgeManager;
        usbWanWatcher.hotspotController = hotspotController;

        AGBonjourBrowser *bonjourBrowser = [[AGBonjourBrowser alloc] init];
        AGLocalDnsServer *localDnsServer = [[AGLocalDnsServer alloc] init];
        [localDnsServer applyConfig:cfg];
        AGIpv6Gateway *ipv6Gateway = [[AGIpv6Gateway alloc] init];
        [ipv6Gateway applyConfig:cfg];
        AGLanScanner *lanScanner = [[AGLanScanner alloc] init];
        AGWifiKeepAlive *wifiKeepAlive = [[AGWifiKeepAlive alloc] init];
        [wifiKeepAlive applyConfig:cfg];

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

        __weak AGRpcServer *weakServer = gServer;
        natPmpServer.onEvent = ^(NSString *eventType, NSDictionary *data) {
            [weakServer publishEvent:eventType data:data];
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
        [usbWanWatcher applyConfig:cfg];
        hotspotController.onEvent = ^(NSString *eventType, NSDictionary *data) {
            [weakServer publishEvent:eventType data:data];
            [wifiKeepAlive reevaluate];
        };
        failoverWatcher.onEvent = ^(NSString *eventType, NSDictionary *data) {
            [weakServer publishEvent:eventType data:data];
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
        powerGuard.onTrigger = ^NSArray<NSString *> *(BOOL pauseHeavy, BOOL disableHotspot, NSString *reason) {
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
                if (wifiKeepAlive.active) { [wifiKeepAlive setSuspendedByPowerGuard:YES]; [paused addObject:@"wifi_keepalive"]; }
            }
            if (disableHotspot && [hotspotController hotspotServiceEnabled]) {
                [hotspotController disableHotspot:nil];
                [paused addObject:@"hotspot"];
            }
            return [paused copy];
        };
        powerGuard.onClear = ^{
            NSDictionary *curCfg = AGConfigLoad();
            [telemetry applyConfig:curCfg];
            [mdnsReflector applyConfig:curCfg];
            [ipv6Gateway applyConfig:curCfg];
            [localDnsServer applyConfig:curCfg];
            [natPmpServer applyConfig:curCfg];
            [upnpServer applyConfig:curCfg];
            [wifiKeepAlive setSuspendedByPowerGuard:NO];
        };
        [powerGuard applyConfig:cfg];

        signal(SIGPIPE, SIG_IGN);

        NSError *err = nil;
        if (![gServer startAtPath:AGSocketPath() error:&err]) {
            AGLog(@"Failed to start RPC server: %@", err);
            return 1;
        }

        signal(SIGTERM, SIG_IGN);
        signal(SIGINT, SIG_IGN);
        dispatch_source_t termSrc = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(termSrc, ^{
            AGLog(@"airgated received SIGTERM, shutting down");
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
            [hotspotController stop];
            [telemetry stop];
            [gatewayTuning restoreDefaults];
            [netConfig restoreDefaults];
            [bridgeManager detachTrackedMembers];
            [pfEngine clearAll];
            [gServer stop];
            exit(0);
        });
        dispatch_resume(termSrc);

        dispatch_main();
    }
    return 0;
}
