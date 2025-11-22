#import <Foundation/Foundation.h>
#import <signal.h>
#import "AGBridgeManager.h"
#import "AGCapture.h"
#import "AGConfig.h"
#import "AGDnsSnooper.h"
#import "AGFailoverWatcher.h"
#import "AGGatewayTuning.h"
#import "AGHotspotController.h"
#import "AGLog.h"
#import "AGNetConfigManager.h"
#import "AGPaths.h"
#import "AGPfEngine.h"
#import "AGRpcServer.h"
#import "AGTelemetry.h"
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

        AGGatewayTuning *gatewayTuning = [[AGGatewayTuning alloc] init];
        [gatewayTuning applyConfig:cfg error:nil];

        AGBridgeManager *bridgeManager = [[AGBridgeManager alloc] init];
        AGWiFiRadio *wifiRadio = [[AGWiFiRadio alloc] init];
        AGNetConfigManager *netConfig = [[AGNetConfigManager alloc] init];
        [netConfig applyConfig:cfg];

        gServer = [[AGRpcServer alloc] init];
        gServer.telemetry = telemetry;
        gServer.pfEngine = pfEngine;
        gServer.capture = capture;
        gServer.hotspotController = hotspotController;
        gServer.failoverWatcher = failoverWatcher;
        gServer.dnsSnooper = dnsSnooper;
        gServer.gatewayTuning = gatewayTuning;
        gServer.bridgeManager = bridgeManager;
        gServer.wifiRadio = wifiRadio;
        gServer.netConfig = netConfig;

        __weak AGRpcServer *weakServer = gServer;
        hotspotController.onEvent = ^(NSString *eventType, NSDictionary *data) {
            [weakServer publishEvent:eventType data:data];
        };
        failoverWatcher.onEvent = ^(NSString *eventType, NSDictionary *data) {
            [weakServer publishEvent:eventType data:data];
        };
        dnsSnooper.onQuery = ^(NSDictionary *entry) {
            [weakServer publishEvent:@"dns_snoop.query" data:entry];
        };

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
