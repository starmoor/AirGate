#import "AGRpcServer.h"
#import "AGBridgeManager.h"
#import "AGCapture.h"
#import "AGConfig.h"
#import "AGDnsSnooper.h"
#import "AGFailoverWatcher.h"
#import "AGGatewayTuning.h"
#import "AGHotspotController.h"
#import "AGIpv6Gateway.h"
#import "AGLocalDnsServer.h"
#import "AGLog.h"
#import "AGMdnsReflector.h"
#import "AGNatPmpServer.h"
#import "AGNetConfigManager.h"
#import "AGNetworkMonitor.h"
#import "AGPaths.h"
#import "AGPfEngine.h"
#import "AGPowerGuard.h"
#import "AGTelemetry.h"
#import "AGTlsSnooper.h"
#import "AGUpnpIgdServer.h"
#import "AGUsbWanWatcher.h"
#import "AGWifiKeepAlive.h"
#import <net/if.h>
#import <spawn.h>
#import <sys/wait.h>
#import <unistd.h>

extern char **environ;

static void AGRestartMisdIfIdle(void) {
    // Only restart misd when no active hotspot bridge is running, so active clients are never dropped.
    if (if_nametoindex("bridge100") != 0) return;
    static dispatch_queue_t misdQueue = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        misdQueue = dispatch_queue_create("com.starmoor.airgate.misd-refresh", DISPATCH_QUEUE_SERIAL);
    });
    dispatch_async(misdQueue, ^{
        if (if_nametoindex("bridge100") != 0) return;
        NSString *jbLaunchctl = jbroot(@"/usr/bin/launchctl");
        const char *launchctl = NULL;
        if (access(jbLaunchctl.UTF8String, X_OK) == 0) launchctl = jbLaunchctl.UTF8String;
        else if (access("/usr/bin/launchctl", X_OK) == 0) launchctl = "/usr/bin/launchctl";
        else if (access("/bin/launchctl", X_OK) == 0) launchctl = "/bin/launchctl";
        if (!launchctl) return;
        char *argv[] = { (char *)launchctl, (char *)"kickstart", (char *)"-k", (char *)"system/com.apple.MobileInternetSharing", NULL };
        pid_t pid = -1;
        if (posix_spawn(&pid, launchctl, NULL, NULL, argv, environ) == 0 && pid > 0) {
            int st = 0;
            waitpid(pid, &st, 0);
            AGLog(@"Refreshed misd async (kickstart rc=%d)", WIFEXITED(st) ? WEXITSTATUS(st) : -1);
        }
    });
}

@implementation AGRpcServer (SystemHandlers)

- (void)applyRuntimeConfig:(NSDictionary *)cfg {
    BOOL enabled = [cfg[@"enabled"] boolValue];
    if (!enabled) {
        [self.capture stop];
        [self.capture stopAllStreams];
        [self.dnsSnooper stop];
        [self.tlsSnooper stop];
        [self.bridgeManager detachTrackedMembers];
    }
    [self.telemetry applyConfig:cfg];
    [self.pfEngine applyConfig:cfg error:nil];
    [self.hotspotController applyConfig:cfg];
    [self.failoverWatcher applyConfig:cfg];
    [self.gatewayTuning applyConfig:cfg error:nil];
    [self.netConfig applyConfig:cfg];
    [self.mdnsReflector applyConfig:cfg];
    [self.powerGuard applyConfig:cfg];
    [self.natPmpServer applyConfig:cfg];
    [self.upnpServer applyConfig:cfg];
    [self.usbWanWatcher applyConfig:cfg];
    [self.localDnsServer applyConfig:cfg];
    [self.ipv6Gateway applyConfig:cfg];
    [self.wifiKeepAlive applyConfig:cfg];
    if (!enabled) {
        AGLog(@"AirGate disabled: all runtime hooks, PF rules, sysctl tuning, SoftAP band, bridge members, capture, mDNS reflector, and snoopers released");
    }
}

- (void)registerSystemHandlers:(NSMutableDictionary<NSString *, AGRpcHandler> *)handlers {
    __weak typeof(self) weakSelf = self;

    handlers[@"events.subscribe"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        if (keepOpen) *keepOpen = YES;
        return [self okResponse:reqId result:@{ @"subscribed": @YES }];
    };

    handlers[@"rpc.methods"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSArray<NSString *> *methods = [self registeredMethodNames];
        return [self okResponse:reqId result:@{
            @"methods": methods,
            @"count": @(methods.count)
        }];
    };

    handlers[@"system.ping"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self okResponse:reqId result:@{
            @"pong": @YES,
            @"version": @AG_VERSION,
            @"platform": @"ios",
            @"pid": @(getpid()),
            @"uptime_sec": @(time(NULL) - self.startTime),
            @"subscribers": @(self.subscriberCount)
        }];
    };

    handlers[@"system.reset"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self performConfigMutation:^NSDictionary *{
            NSDictionary *prevCfg = AGConfigLoad();
            [self.capture stop];
            [self.capture stopAllStreams];
            [self.dnsSnooper stop];
            [self.dnsSnooper clearLogs];
            [self.tlsSnooper stop];
            [self.tlsSnooper clearLogs];
            [self.mdnsReflector stop];
            [self.localDnsServer stop];
            [self.ipv6Gateway stop];
            [self.natPmpServer stop];
            [self.upnpServer stop];
            [self.usbWanWatcher stop];
            [self.wifiKeepAlive stop];
            [self.failoverWatcher resetState];
            [self.gatewayTuning restoreDefaults];
            [self.netConfig restoreDefaults];
            [self.bridgeManager detachTrackedMembers];
            [self.pfEngine clearAll];
            if ([prevCfg[@"hotspot"][@"band"] isEqualToString:@"2.4ghz"]) {
                [self.hotspotController setSoftAPBand:@"5ghz" error:nil];
            }

            NSDictionary *defaults = AGConfigDefault();
            NSError *saveErr = nil;
            if (!AGConfigSave(defaults, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to reset config"];
            }
            [self applyRuntimeConfig:defaults];
            BOOL prevBypass = [prevCfg[@"enabled"] boolValue] && [prevCfg[@"uplink"][@"allow_offline_cellular"] boolValue];
            if (prevBypass) {
                AGRestartMisdIfIdle();
            }
            AGLog(@"System reset completed: AirGate defaults restored, PF/capture/snoop cleared");
            [self publishEvent:@"system.reset" data:@{ @"config": defaults }];
            return [self okResponse:reqId result:@{
                @"reset": @YES,
                @"config": defaults
            }];
        }];
    };

    handlers[@"config.get"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self okResponse:reqId result:AGConfigLoad()];
    };

    handlers[@"config.set"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSError *valErr = nil;
        if (!AGConfigValidatePatch(params, &valErr)) {
            return [self errorResponse:reqId code:-32602 message:valErr.localizedDescription ?: @"Invalid config patch"];
        }
        return [self performConfigMutation:^NSDictionary *{
            NSDictionary *cur = AGConfigLoad();
            NSDictionary *updated = AGConfigMerge(cur, params);
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            [self applyRuntimeConfig:updated];
            BOOL prevBypass = [cur[@"enabled"] boolValue] && [cur[@"uplink"][@"allow_offline_cellular"] boolValue];
            BOOL nextBypass = [updated[@"enabled"] boolValue] && [updated[@"uplink"][@"allow_offline_cellular"] boolValue];
            if (prevBypass != nextBypass) {
                AGRestartMisdIfIdle();
            }
            NSString *resolved = AGResolveUplinkInterface(updated) ?: @"";
            AGLog(@"Config updated via RPC (mode=%@, resolved=%@)", updated[@"uplink"][@"mode"], resolved);
            [self publishEvent:@"config.changed" data:@{ @"resolved_uplink": resolved, @"mode": updated[@"uplink"][@"mode"] ?: @"" }];
            return [self okResponse:reqId result:@{
                @"config": updated,
                @"resolved_uplink": resolved
            }];
        }];
    };

    handlers[@"gateway.tuning"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSDictionary *cfg = AGConfigLoad();
        NSDictionary *snap = self.gatewayTuning ? [self.gatewayTuning snapshotWithConfig:cfg] : @{};
        return [self okResponse:reqId result:snap];
    };

    handlers[@"gateway.set_tuning"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSDictionary *patch = @{ @"gateway": params };
        NSError *valErr = nil;
        if (!AGConfigValidatePatch(patch, &valErr)) {
            return [self errorResponse:reqId code:-32602 message:valErr.localizedDescription ?: @"Invalid gateway tuning params"];
        }
        return [self performConfigMutation:^NSDictionary *{
            NSDictionary *cur = AGConfigLoad();
            NSDictionary *updated = AGConfigMerge(cur, patch);
            NSError *tuneErr = nil;
            if (self.gatewayTuning && ![self.gatewayTuning applyConfig:updated error:&tuneErr]) {
                return [self errorResponse:reqId code:-32004 message:tuneErr.localizedDescription ?: @"Failed to apply gateway tuning"];
            }
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            NSDictionary *snap = self.gatewayTuning ? [self.gatewayTuning snapshotWithConfig:updated] : @{};
            [self publishEvent:@"gateway.tuning_changed" data:snap[@"current"] ?: @{}];
            return [self okResponse:reqId result:snap];
        }];
    };

    handlers[@"gateway.status"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSDictionary *cfg = AGConfigLoad();
        NSMutableDictionary *st = [AGBuildGatewayStatus(cfg) mutableCopy];
        st[@"capture_active"] = @(self.capture.active);
        st[@"dns_snoop_active"] = @(self.dnsSnooper.active);
        st[@"pf_available"] = @(self.pfEngine.available);
        st[@"blocked_count"] = @(self.pfEngine.activeBlockCount);
        st[@"redirect_count"] = @(self.pfEngine.activeRedirectCount);
        st[@"dns_override_count"] = @(self.pfEngine.activeDnsOverrideCount);
        st[@"port_forward_count"] = @(self.pfEngine.activePortForwardCount);
        NSDictionary *hsInfo = [self.hotspotController hotspotStageInfo];
        st[@"hotspot_service_enabled"] = @([self.hotspotController hotspotServiceEnabled]);
        st[@"hotspot_stage"] = hsInfo[@"stage"] ?: @"off";
        st[@"hotspot_state"] = hsInfo ?: @{};
        st[@"auto_off_idle_sec"] = @(self.hotspotController.autoOffIdleSec);
        st[@"hotspot_idle_sec"] = @(self.hotspotController.currentIdleSec);
        st[@"carplay_active"] = @(self.hotspotController.carPlayActive);
        st[@"hotspot_band"] = cfg[@"hotspot"][@"band"] ?: @"auto";
        st[@"hotspot_max_hosts"] = cfg[@"hotspot"][@"max_hosts"] ?: @0;
        st[@"failover"] = self.failoverWatcher ? [self.failoverWatcher status] : @{};
        st[@"traffic"] = [self.telemetry trafficSnapshot];
        return [self okResponse:reqId result:st];
    };

    handlers[@"hotspot.wireless"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSDictionary *cfg = AGConfigLoad();
        return [self okResponse:reqId result:[self.hotspotController wirelessInfoWithConfig:cfg]];
    };

    handlers[@"hotspot.set_password"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *pw = AGParamString(params, @"password", @"");
        NSError *pwErr = nil;
        if (![self.hotspotController setHotspotPassword:pw error:&pwErr]) {
            return [self errorResponse:reqId code:-32004 message:pwErr.localizedDescription ?: @"Failed to set hotspot password"];
        }
        [self publishEvent:@"hotspot.password_changed" data:@{ @"password_len": @(pw.length) }];
        return [self okResponse:reqId result:@{ @"updated": @YES, @"password_len": @(pw.length) }];
    };

    handlers[@"hotspot.set_band"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *band = [AGParamString(params, @"band", @"") lowercaseString];
        if ([band isEqualToString:@"2.4g"] || [band isEqualToString:@"compat"]) band = @"2.4ghz";
        if ([band isEqualToString:@"5g"]) band = @"5ghz";
        if (![band isEqualToString:@"2.4ghz"] && ![band isEqualToString:@"5ghz"] && ![band isEqualToString:@"auto"]) {
            return [self errorResponse:reqId code:-32602 message:@"Band must be 2.4ghz, 5ghz, or auto"];
        }
        return [self performConfigMutation:^NSDictionary *{
            NSDictionary *cur = AGConfigLoad();
            if ([cur[@"enabled"] boolValue]) {
                NSError *bErr = nil;
                if (![self.hotspotController setSoftAPBand:band error:&bErr]) {
                    return [self errorResponse:reqId code:-32004 message:bErr.localizedDescription ?: @"Failed to set SoftAP band"];
                }
            }
            NSDictionary *updated = AGConfigMerge(cur, @{ @"hotspot": @{ @"band": band } });
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            [self publishEvent:@"hotspot.band_changed" data:@{ @"band": band }];
            return [self okResponse:reqId result:@{
                @"band": band,
                @"maximize_compatibility": @([band isEqualToString:@"2.4ghz"]),
                @"security": [band isEqualToString:@"2.4ghz"] ? @"WPA2" : @"WPA2/WPA3"
            }];
        }];
    };

    handlers[@"hotspot.set"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        BOOL en = AGParamBool(params, @"enabled", NO);
        NSError *hsErr = nil;
        if (![self.hotspotController setHotspotEnabled:en error:&hsErr]) {
            return [self errorResponse:reqId code:-32004 message:hsErr.localizedDescription ?: @"Failed to toggle hotspot"];
        }
        NSDictionary *hsInfo = [self.hotspotController hotspotStageInfo];
        [self publishEvent:@"hotspot.changed" data:@{ @"enabled": @(en), @"stage": hsInfo[@"stage"] ?: @"off" }];
        return [self okResponse:reqId result:@{
            @"enabled": @(en),
            @"stage": hsInfo[@"stage"] ?: @"off",
            @"hotspot_state": hsInfo ?: @{}
        }];
    };

    handlers[@"hotspot.disable"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSError *hsErr = nil;
        if (![self.hotspotController disableHotspot:&hsErr]) {
            return [self errorResponse:reqId code:-32004 message:hsErr.localizedDescription ?: @"Failed to disable hotspot"];
        }
        [self publishEvent:@"hotspot.changed" data:@{ @"enabled": @NO }];
        return [self okResponse:reqId result:@{ @"disabled": @YES }];
    };

    handlers[@"failover.status"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self okResponse:reqId result:(self.failoverWatcher ? [self.failoverWatcher status] : @{})];
    };

    handlers[@"power.status"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self okResponse:reqId result:(self.powerGuard ? [self.powerGuard status] : @{})];
    };

    handlers[@"power.set"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSMutableDictionary *patch = [NSMutableDictionary dictionary];
        NSString *mode = AGParamString(params, @"mode", nil);
        if (mode) {
            patch[@"mode"] = [mode isEqualToString:@"custom"] ? @"custom" : @"system";
        }
        if (params[@"low_battery_threshold"] != nil) {
            if (!AGParamNumber(params, @"low_battery_threshold")) {
                return [self errorResponse:reqId code:-32602 message:@"low_battery_threshold must be a number"];
            }
            patch[@"low_battery_threshold"] = @(AGParamIntClamped(params, @"low_battery_threshold", 0, 0, 100));
        }
        if (params[@"pause_heavy_on_lpm"] != nil) {
            if (!AGParamNumber(params, @"pause_heavy_on_lpm")) {
                return [self errorResponse:reqId code:-32602 message:@"pause_heavy_on_lpm must be a boolean"];
            }
            patch[@"pause_heavy_on_lpm"] = @(AGParamBool(params, @"pause_heavy_on_lpm", YES));
        }
        if (params[@"disable_hotspot_on_lpm"] != nil) {
            if (!AGParamNumber(params, @"disable_hotspot_on_lpm")) {
                return [self errorResponse:reqId code:-32602 message:@"disable_hotspot_on_lpm must be a boolean"];
            }
            patch[@"disable_hotspot_on_lpm"] = @(AGParamBool(params, @"disable_hotspot_on_lpm", NO));
        }
        return [self performConfigMutation:^NSDictionary *{
            NSDictionary *cur = AGConfigLoad();
            NSDictionary *updated = AGConfigMerge(cur, @{ @"power": patch });
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            [self.powerGuard applyConfig:updated];
            NSDictionary *st = [self.powerGuard status];
            [self publishEvent:@"power.changed" data:st];
            return [self okResponse:reqId result:st];
        }];
    };

    handlers[@"wifi.keepalive.status"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self okResponse:reqId result:(self.wifiKeepAlive ? [self.wifiKeepAlive status] : @{})];
    };

    handlers[@"wifi.keepalive.set"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *mode = AGParamString(params, @"mode", @"");
        if (![mode isEqualToString:@"off"] && ![mode isEqualToString:@"hotspot"] && ![mode isEqualToString:@"always"]) {
            return [self errorResponse:reqId code:-32602 message:@"mode must be off, hotspot, or always"];
        }
        return [self performConfigMutation:^NSDictionary *{
            NSDictionary *cur = AGConfigLoad();
            NSDictionary *updated = AGConfigMerge(cur, @{ @"wifi_keepalive": @{ @"mode": mode } });
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            [self applyRuntimeConfig:updated];
            NSDictionary *st = self.wifiKeepAlive ? [self.wifiKeepAlive status] : @{};
            [self publishEvent:@"wifi_keepalive.changed" data:st];
            return [self okResponse:reqId result:st];
        }];
    };
}

@end
