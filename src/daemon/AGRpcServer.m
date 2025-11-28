#import "AGRpcServer.h"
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
#import "AGNetTools.h"
#import "AGNetworkMonitor.h"
#import "AGPaths.h"
#import "AGPfEngine.h"
#import "AGPowerGuard.h"
#import "AGTelemetry.h"
#import "AGTlsSnooper.h"
#import "AGTopologyBuilder.h"
#import "AGUpnpIgdServer.h"
#import "AGUsbWanWatcher.h"
#import "AGWifiKeepAlive.h"
#import "AGWiFiRadio.h"
#import <fcntl.h>
#import <net/if.h>
#import <spawn.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/un.h>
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

@implementation AGRpcServer {
    int _listenFd;
    dispatch_source_t _acceptSource;
    dispatch_queue_t _queue;
    NSString *_socketPath;
    time_t _startTime;
    NSMutableArray<NSNumber *> *_subscribers;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _listenFd = -1;
        _queue = dispatch_queue_create("com.starmoor.airgate.rpc", DISPATCH_QUEUE_SERIAL);
        _startTime = time(NULL);
        _subscribers = [NSMutableArray array];
    }
    return self;
}

- (BOOL)startAtPath:(NSString *)socketPath error:(NSError **)error {
    _socketPath = [socketPath copy];
    NSString *dir = [socketPath stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];

    unlink(socketPath.UTF8String);

    _listenFd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (_listenFd < 0) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        return NO;
    }

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strlcpy(addr.sun_path, socketPath.UTF8String, sizeof(addr.sun_path));

    if (bind(_listenFd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        int e = errno;
        close(_listenFd);
        _listenFd = -1;
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:e userInfo:nil];
        return NO;
    }

    chmod(socketPath.UTF8String, 0666);

    if (listen(_listenFd, 16) != 0) {
        int e = errno;
        close(_listenFd);
        _listenFd = -1;
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:e userInfo:nil];
        return NO;
    }

    _acceptSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)_listenFd, 0, _queue);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(_acceptSource, ^{
        [weakSelf acceptClient];
    });
    dispatch_resume(_acceptSource);
    AGLog(@"RPC server listening on %@", socketPath);
    return YES;
}

- (void)stop {
    if (_acceptSource) {
        dispatch_source_cancel(_acceptSource);
        _acceptSource = nil;
    }
    for (NSNumber *fdNum in _subscribers) {
        close(fdNum.intValue);
    }
    [_subscribers removeAllObjects];
    if (_listenFd >= 0) {
        close(_listenFd);
        _listenFd = -1;
    }
    if (_socketPath) {
        unlink(_socketPath.UTF8String);
    }
}

- (void)publishEvent:(NSString *)type data:(NSDictionary *)data {
    dispatch_async(_queue, ^{
        if (self->_subscribers.count == 0) return;
        NSDictionary *note = @{
            @"jsonrpc": @"2.0",
            @"method": @"event",
            @"params": @{
                @"type": type ?: @"unknown",
                @"ts": @((long long)time(NULL)),
                @"data": data ?: @{}
            }
        };
        NSData *json = [NSJSONSerialization dataWithJSONObject:note options:0 error:nil];
        if (!json) return;
        NSMutableData *line = [json mutableCopy];
        [line appendBytes:"\n" length:1];

        NSMutableIndexSet *dead = [NSMutableIndexSet indexSet];
        for (NSUInteger i = 0; i < self->_subscribers.count; i++) {
            int fd = self->_subscribers[i].intValue;
            ssize_t w = send(fd, line.bytes, line.length, MSG_DONTWAIT);
            if (w <= 0) {
                close(fd);
                [dead addIndex:i];
            }
        }
        if (dead.count > 0) {
            [self->_subscribers removeObjectsAtIndexes:dead];
        }
    });
}

- (void)acceptClient {
    int clientFd = accept(_listenFd, NULL, NULL);
    if (clientFd < 0) return;

    int nosig = 1;
    setsockopt(clientFd, SOL_SOCKET, SO_NOSIGPIPE, &nosig, sizeof(nosig));

    struct timeval tv = { .tv_sec = 5, .tv_usec = 0 };
    setsockopt(clientFd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(clientFd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    NSMutableData *buf = [NSMutableData data];
    char chunk[4096];
    ssize_t n = 0;
    while ((n = read(clientFd, chunk, sizeof(chunk))) > 0) {
        [buf appendBytes:chunk length:(NSUInteger)n];
        if (memchr(chunk, '\n', (size_t)n) != NULL || buf.length > 65536) {
            break;
        }
    }

    BOOL keepOpen = NO;
    BOOL handoff = NO;
    if (buf.length > 0) {
        NSDictionary *resp = [self handleRequestData:buf clientFd:clientFd keepOpen:&keepOpen handoff:&handoff];
        if (!handoff && resp) {
            NSData *outData = [NSJSONSerialization dataWithJSONObject:resp options:0 error:nil];
            if (outData) {
                NSMutableData *line = [outData mutableCopy];
                [line appendBytes:"\n" length:1];
                (void)write(clientFd, line.bytes, line.length);
            }
        }
    }
    if (handoff) {
        return;
    }
    if (keepOpen) {
        if (_subscribers.count >= 16) {
            close(_subscribers[0].intValue);
            [_subscribers removeObjectAtIndex:0];
        }
        int flags = fcntl(clientFd, F_GETFL, 0);
        if (flags >= 0) fcntl(clientFd, F_SETFL, flags | O_NONBLOCK);
        [_subscribers addObject:@(clientFd)];
    } else {
        close(clientFd);
    }
}

- (NSDictionary *)errorResponse:(id)reqId code:(NSInteger)code message:(NSString *)msg {
    return @{
        @"jsonrpc": @"2.0",
        @"id": reqId ?: [NSNull null],
        @"error": @{ @"code": @(code), @"message": msg ?: @"error" }
    };
}

- (NSDictionary *)okResponse:(id)reqId result:(id)result {
    return @{
        @"jsonrpc": @"2.0",
        @"id": reqId ?: [NSNull null],
        @"result": result ?: @{}
    };
}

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

- (NSDictionary *)handleRequestData:(NSData *)data
                           clientFd:(int)clientFd
                           keepOpen:(BOOL *)keepOpen
                            handoff:(BOOL *)handoff {
    if (keepOpen) *keepOpen = NO;
    if (handoff) *handoff = NO;
    NSError *err = nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&err];
    if (![obj isKindOfClass:[NSDictionary class]]) {
        return [self errorResponse:nil code:-32600 message:@"Invalid JSON-RPC request"];
    }

    id reqId = obj[@"id"];
    NSString *method = obj[@"method"];
    NSDictionary *params = [obj[@"params"] isKindOfClass:[NSDictionary class]] ? obj[@"params"] : @{};
    if (![method isKindOfClass:[NSString class]]) {
        return [self errorResponse:reqId code:-32600 message:@"Missing method"];
    }

    if ([method isEqualToString:@"events.subscribe"]) {
        if (keepOpen) *keepOpen = YES;
        return [self okResponse:reqId result:@{ @"subscribed": @YES }];
    }

    if ([method isEqualToString:@"system.ping"]) {
        return [self okResponse:reqId result:@{
            @"pong": @YES,
            @"version": @AG_VERSION,
            @"platform": @"ios",
            @"pid": @(getpid()),
            @"uptime_sec": @(time(NULL) - _startTime),
            @"subscribers": @(_subscribers.count)
        }];
    }

    if ([method isEqualToString:@"system.reset"]) {
        // Reset AirGate-owned configuration to defaults and hand system-owned features back to iOS.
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
    }

    if ([method isEqualToString:@"network.interfaces"]) {
        return [self okResponse:reqId result:@{ @"interfaces": AGListInterfaces() }];
    }

    if ([method isEqualToString:@"network.topology"]) {
        return [self okResponse:reqId result:[AGTopologyBuilder buildSnapshotWithServer:self]];
    }

    if ([method isEqualToString:@"network.probe"]) {
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : @"";
        NSString *host = [params[@"host"] isKindOfClass:[NSString class]] ? params[@"host"] : @"223.5.5.5";
        uint16_t port = (uint16_t)[params[@"port"] unsignedIntegerValue];
        return [self okResponse:reqId result:AGProbeInterface(iface, host, port)];
    }

    if ([method isEqualToString:@"network.set_mtu"]) {
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : @"";
        NSUInteger mtu = [params[@"mtu"] unsignedIntegerValue];
        NSError *mtuErr = nil;
        if (!AGSetInterfaceMTU(iface, mtu, &mtuErr)) {
            return [self errorResponse:reqId code:-32003 message:mtuErr.localizedDescription ?: @"Failed to set MTU"];
        }
        return [self okResponse:reqId result:@{ @"interface": iface, @"mtu": @(mtu) }];
    }

    if ([method isEqualToString:@"network.link_set"]) {
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : @"";
        BOOL up = [params[@"up"] boolValue];
        NSError *linkErr = nil;
        if (!AGSetLinkUp(iface, up, &linkErr)) {
            return [self errorResponse:reqId code:-32003 message:linkErr.localizedDescription ?: @"Failed to change link state"];
        }
        return [self okResponse:reqId result:@{ @"interface": iface, @"up": @(up) }];
    }

    if ([method isEqualToString:@"network.probe_all"]) {
        NSString *host = [params[@"host"] isKindOfClass:[NSString class]] ? params[@"host"] : @"223.5.5.5";
        uint16_t port = (uint16_t)[params[@"port"] unsignedIntegerValue];
        return [self okResponse:reqId result:@{ @"results": AGProbeAllUplinks(host, port) }];
    }

    if ([method isEqualToString:@"network.routes"]) {
        return [self okResponse:reqId result:@{ @"routes": AGListRoutes() }];
    }

    if ([method isEqualToString:@"network.route_get"]) {
        NSString *dst = [params[@"dst"] isKindOfClass:[NSString class]] ? params[@"dst"] : @"";
        return [self okResponse:reqId result:AGRouteGet(dst)];
    }

    if ([method isEqualToString:@"network.dns"]) {
        return [self okResponse:reqId result:AGGetDnsInfo()];
    }

    if ([method isEqualToString:@"network.dns_flush"]) {
        NSError *dnsErr = nil;
        if (!AGFlushDnsCache(&dnsErr)) {
            return [self errorResponse:reqId code:-32004 message:dnsErr.localizedDescription ?: @"DNS flush failed"];
        }
        return [self okResponse:reqId result:@{ @"flushed": @YES }];
    }

    if ([method isEqualToString:@"network.neighbors"]) {
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : @"";
        return [self okResponse:reqId result:@{ @"neighbors": AGListNeighbors(iface) }];
    }

    if ([method isEqualToString:@"network.ndp"]) {
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : @"";
        NSArray *list = self.bridgeManager ? [self.bridgeManager listIPv6NeighborsForInterface:iface] : @[];
        return [self okResponse:reqId result:@{ @"neighbors": list }];
    }

    if ([method isEqualToString:@"bridge.info"]) {
        NSDictionary *cfg = AGConfigLoad();
        NSDictionary *info = self.bridgeManager ? [self.bridgeManager bridgeInfoWithConfig:cfg] : @{ @"active": @NO };
        return [self okResponse:reqId result:info];
    }

    if ([method isEqualToString:@"bridge.attach_usb"]) {
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : @"";
        BOOL attach = params[@"attached"] ? [params[@"attached"] boolValue] : YES;
        if (attach && ![AGConfigLoad()[@"enabled"] boolValue]) {
            return [self errorResponse:reqId code:-32004 message:@"AirGate is disabled"];
        }
        NSError *bErr = nil;
        if (![self.bridgeManager setBridgeMember:iface attached:attach error:&bErr]) {
            return [self errorResponse:reqId code:-32004 message:bErr.localizedDescription ?: @"Bridge member update failed"];
        }
        [self publishEvent:@"bridge.member_changed" data:@{ @"interface": iface, @"attached": @(attach) }];
        return [self okResponse:reqId result:[self.bridgeManager bridgeInfoWithConfig:AGConfigLoad()]];
    }

    if ([method isEqualToString:@"gateway.tuning"]) {
        NSDictionary *cfg = AGConfigLoad();
        NSDictionary *snap = self.gatewayTuning ? [self.gatewayTuning snapshotWithConfig:cfg] : @{};
        return [self okResponse:reqId result:snap];
    }

    if ([method isEqualToString:@"gateway.set_tuning"]) {
        NSDictionary *cur = AGConfigLoad();
        NSDictionary *updated = AGConfigMerge(cur, @{ @"gateway": params });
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
    }

    if ([method isEqualToString:@"gateway.status"]) {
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
    }

    if ([method isEqualToString:@"pf.states"]) {
        NSError *stErr = nil;
        NSArray *states = [self.pfEngine snapshotStatesWithFilter:params error:&stErr];
        if (!states) {
            return [self errorResponse:reqId code:-32004 message:stErr.localizedDescription ?: @"Failed to read PF states"];
        }
        return [self okResponse:reqId result:@{
            @"count": @(states.count),
            @"states": states
        }];
    }

    if ([method isEqualToString:@"hotspot.wireless"]) {
        NSDictionary *cfg = AGConfigLoad();
        return [self okResponse:reqId result:[self.hotspotController wirelessInfoWithConfig:cfg]];
    }

    if ([method isEqualToString:@"hotspot.set_password"]) {
        NSString *pw = [params[@"password"] isKindOfClass:[NSString class]] ? params[@"password"] : @"";
        NSError *pwErr = nil;
        if (![self.hotspotController setHotspotPassword:pw error:&pwErr]) {
            return [self errorResponse:reqId code:-32004 message:pwErr.localizedDescription ?: @"Failed to set hotspot password"];
        }
        [self publishEvent:@"hotspot.password_changed" data:@{ @"password_len": @(pw.length) }];
        return [self okResponse:reqId result:@{ @"updated": @YES, @"password_len": @(pw.length) }];
    }

    if ([method isEqualToString:@"hotspot.set_band"]) {
        NSString *band = [params[@"band"] isKindOfClass:[NSString class]] ? [params[@"band"] lowercaseString] : @"";
        if ([band isEqualToString:@"2.4g"] || [band isEqualToString:@"compat"]) band = @"2.4ghz";
        if ([band isEqualToString:@"5g"]) band = @"5ghz";
        if (![band isEqualToString:@"2.4ghz"] && ![band isEqualToString:@"5ghz"] && ![band isEqualToString:@"auto"]) {
            return [self errorResponse:reqId code:-32602 message:@"Band must be 2.4ghz, 5ghz, or auto"];
        }
        NSDictionary *cur = AGConfigLoad();
        if ([cur[@"enabled"] boolValue]) {
            NSError *bErr = nil;
            if (![self.hotspotController setSoftAPBand:band error:&bErr]) {
                return [self errorResponse:reqId code:-32004 message:bErr.localizedDescription ?: @"Failed to set SoftAP band"];
            }
        }
        NSDictionary *updated = AGConfigMerge(cur, @{ @"hotspot": @{ @"band": band } });
        AGConfigSave(updated, nil);
        [self publishEvent:@"hotspot.band_changed" data:@{ @"band": band }];
        return [self okResponse:reqId result:@{
            @"band": band,
            @"maximize_compatibility": @([band isEqualToString:@"2.4ghz"]),
            @"security": [band isEqualToString:@"2.4ghz"] ? @"WPA2" : @"WPA2/WPA3"
        }];
    }

    if ([method isEqualToString:@"failover.status"]) {
        return [self okResponse:reqId result:(self.failoverWatcher ? [self.failoverWatcher status] : @{})];
    }

    if ([method isEqualToString:@"hotspot.set"]) {
        BOOL en = [params[@"enabled"] boolValue];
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
    }

    if ([method isEqualToString:@"hotspot.disable"]) {
        NSError *hsErr = nil;
        if (![self.hotspotController disableHotspot:&hsErr]) {
            return [self errorResponse:reqId code:-32004 message:hsErr.localizedDescription ?: @"Failed to disable hotspot"];
        }
        [self publishEvent:@"hotspot.changed" data:@{ @"enabled": @NO }];
        return [self okResponse:reqId result:@{ @"disabled": @YES }];
    }

    if ([method isEqualToString:@"clients.list"]) {
        NSDictionary *cfg = AGConfigLoad();
        NSArray *clients = self.telemetry ? [self.telemetry clientsWithConfig:cfg] : AGListBridgeClients();
        return [self okResponse:reqId result:@{
            @"clients": clients,
            @"traffic": self.telemetry ? [self.telemetry trafficSnapshot] : @{}
        }];
    }

    if ([method isEqualToString:@"clients.rename"]) {
        NSString *mac = [params[@"mac"] isKindOfClass:[NSString class]] ? [params[@"mac"] lowercaseString] : @"";
        NSString *alias = [params[@"alias"] isKindOfClass:[NSString class]]
                          ? [params[@"alias"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
                          : @"";
        if (mac.length == 0) {
            return [self errorResponse:reqId code:-32602 message:@"Missing client mac"];
        }
        NSDictionary *cur = AGConfigLoad();
        NSMutableDictionary *aliases = [cur[@"clients"][@"aliases"] isKindOfClass:[NSDictionary class]]
                                       ? [cur[@"clients"][@"aliases"] mutableCopy]
                                       : [NSMutableDictionary dictionary];
        if (alias.length > 0) aliases[mac] = alias;
        else [aliases removeObjectForKey:mac];

        NSMutableDictionary *updated = [cur mutableCopy];
        updated[@"clients"] = @{ @"aliases": aliases };
        NSError *saveErr = nil;
        if (!AGConfigSave(updated, &saveErr)) {
            return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
        }
        [self publishEvent:@"clients.renamed" data:@{ @"mac": mac, @"alias": alias }];
        return [self okResponse:reqId result:@{ @"mac": mac, @"alias": alias }];
    }

    if ([method isEqualToString:@"clients.block"] || [method isEqualToString:@"clients.unblock"]) {
        NSString *ip = params[@"ip"];
        if (![ip isKindOfClass:[NSString class]] || ip.length == 0) {
            return [self errorResponse:reqId code:-32602 message:@"Missing client ip"];
        }
        NSDictionary *cur = AGConfigLoad();
        NSMutableOrderedSet *set = [NSMutableOrderedSet orderedSetWithArray:(cur[@"firewall"][@"blocked_ips"] ?: @[])];
        if ([method isEqualToString:@"clients.block"]) [set addObject:ip];
        else [set removeObject:ip];

        NSDictionary *updated = AGConfigMerge(cur, @{ @"firewall": @{ @"blocked_ips": set.array } });
        NSError *saveErr = nil;
        if (!AGConfigSave(updated, &saveErr)) {
            return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
        }
        [self.pfEngine applyConfig:updated error:nil];
        [self publishEvent:method data:@{ @"ip": ip }];
        return [self okResponse:reqId result:@{ @"blocked_ips": set.array }];
    }

    if ([method isEqualToString:@"telemetry.status"]) {
        return [self okResponse:reqId result:[self.telemetry trafficSnapshot]];
    }

    if ([method isEqualToString:@"redirect.set"]) {
        NSDictionary *cur = AGConfigLoad();
        NSArray *rules = [params[@"rules"] isKindOfClass:[NSArray class]] ? params[@"rules"] : @[params];
        NSDictionary *updated = AGConfigMerge(cur, @{ @"redirect": @{ @"enabled": @YES, @"rules": rules } });
        NSError *saveErr = nil;
        if (!AGConfigSave(updated, &saveErr)) {
            return [self errorResponse:reqId code:-32003 message:@"Failed to save config"];
        }
        NSError *pfErr = nil;
        BOOL ok = [self.pfEngine applyConfig:updated error:&pfErr];
        if (!ok) {
            return [self errorResponse:reqId code:-32003 message:pfErr.localizedDescription ?: @"PF redirect failed"];
        }
        [self publishEvent:@"redirect.changed" data:@{ @"enabled": @YES, @"active_rules": @(self.pfEngine.activeRedirectCount) }];
        return [self okResponse:reqId result:@{
            @"enabled": @YES,
            @"active_rules": @(self.pfEngine.activeRedirectCount),
            @"rules": rules
        }];
    }

    if ([method isEqualToString:@"redirect.clear"]) {
        NSDictionary *cur = AGConfigLoad();
        NSDictionary *updated = AGConfigMerge(cur, @{ @"redirect": @{ @"enabled": @NO, @"rules": @[] } });
        AGConfigSave(updated, nil);
        [self.pfEngine applyConfig:updated error:nil];
        [self publishEvent:@"redirect.changed" data:@{ @"enabled": @NO, @"active_rules": @0 }];
        return [self okResponse:reqId result:@{ @"enabled": @NO, @"active_rules": @0 }];
    }

    if ([method isEqualToString:@"dns_override.set"]) {
        NSString *server = [params[@"server"] isKindOfClass:[NSString class]] ? params[@"server"] : @"";
        NSUInteger port = [params[@"port"] unsignedIntegerValue];
        if (port == 0) port = 53;
        if (server.length == 0) {
            return [self errorResponse:reqId code:-32602 message:@"Missing DNS server IP"];
        }
        NSDictionary *cur = AGConfigLoad();
        NSDictionary *updated = AGConfigMerge(cur, @{ @"dns_override": @{ @"enabled": @YES, @"server": server, @"port": @(port) } });
        NSError *saveErr = nil;
        if (!AGConfigSave(updated, &saveErr)) {
            return [self errorResponse:reqId code:-32003 message:@"Failed to save config"];
        }
        NSError *pfErr = nil;
        if (![self.pfEngine applyConfig:updated error:&pfErr]) {
            return [self errorResponse:reqId code:-32003 message:pfErr.localizedDescription ?: @"PF DNS override failed"];
        }
        [self publishEvent:@"dns_override.changed" data:@{ @"enabled": @YES, @"server": server, @"port": @(port) }];
        return [self okResponse:reqId result:@{ @"enabled": @YES, @"server": server, @"port": @(port), @"active_rules": @(self.pfEngine.activeDnsOverrideCount) }];
    }

    if ([method isEqualToString:@"dns_override.clear"]) {
        NSDictionary *cur = AGConfigLoad();
        NSDictionary *updated = AGConfigMerge(cur, @{ @"dns_override": @{ @"enabled": @NO, @"server": @"", @"port": @53 } });
        AGConfigSave(updated, nil);
        [self.pfEngine applyConfig:updated error:nil];
        [self publishEvent:@"dns_override.changed" data:@{ @"enabled": @NO }];
        return [self okResponse:reqId result:@{ @"enabled": @NO, @"active_rules": @0 }];
    }

    if ([method isEqualToString:@"forward.set"]) {
        NSArray *rules = [params[@"rules"] isKindOfClass:[NSArray class]] ? params[@"rules"] : @[params];
        NSDictionary *cur = AGConfigLoad();
        NSMutableDictionary *updated = [cur mutableCopy];
        updated[@"port_forwards"] = rules;
        NSError *saveErr = nil;
        if (!AGConfigSave(updated, &saveErr)) {
            return [self errorResponse:reqId code:-32003 message:@"Failed to save config"];
        }
        NSError *pfErr = nil;
        if (![self.pfEngine applyConfig:updated error:&pfErr]) {
            return [self errorResponse:reqId code:-32003 message:pfErr.localizedDescription ?: @"PF port forward failed"];
        }
        [self publishEvent:@"forward.changed" data:@{ @"active_rules": @(self.pfEngine.activePortForwardCount) }];
        return [self okResponse:reqId result:@{ @"active_rules": @(self.pfEngine.activePortForwardCount), @"rules": rules }];
    }

    if ([method isEqualToString:@"forward.clear"]) {
        NSDictionary *cur = AGConfigLoad();
        NSMutableDictionary *updated = [cur mutableCopy];
        updated[@"port_forwards"] = @[];
        AGConfigSave(updated, nil);
        [self.pfEngine applyConfig:updated error:nil];
        [self publishEvent:@"forward.changed" data:@{ @"active_rules": @0 }];
        return [self okResponse:reqId result:@{ @"active_rules": @0 }];
    }

    if ([method isEqualToString:@"capture.status"]) {
        return [self okResponse:reqId result:[self.capture status]];
    }

    if ([method isEqualToString:@"capture.files"]) {
        return [self okResponse:reqId result:@{ @"files": [self.capture listCaptureFiles] }];
    }

    if ([method isEqualToString:@"capture.delete"]) {
        NSString *path = [params[@"path"] isKindOfClass:[NSString class]] ? params[@"path"] : @"";
        NSError *delErr = nil;
        if (![self.capture deleteCaptureFile:path error:&delErr]) {
            return [self errorResponse:reqId code:-32003 message:delErr.localizedDescription ?: @"Delete failed"];
        }
        return [self okResponse:reqId result:@{ @"deleted": path }];
    }

    if ([method isEqualToString:@"capture.start"]) {
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : @"bridge100";
        NSString *outPath = [params[@"output_path"] isKindOfClass:[NSString class]] ? params[@"output_path"] : @"";
        NSUInteger timeoutSec = [params[@"timeout_sec"] unsignedIntegerValue];
        uint64_t maxBytes = [params[@"max_bytes"] unsignedLongLongValue];
        NSError *capErr = nil;
        if (![self.capture startOnInterface:iface outputPath:outPath timeoutSec:timeoutSec maxBytes:maxBytes error:&capErr]) {
            return [self errorResponse:reqId code:-32003 message:capErr.localizedDescription ?: @"Capture failed"];
        }
        NSDictionary *st = [self.capture status];
        [self publishEvent:@"capture.started" data:st];
        return [self okResponse:reqId result:st];
    }

    if ([method isEqualToString:@"capture.stop"]) {
        NSDictionary *st = [self.capture stop];
        [self publishEvent:@"capture.stopped" data:st];
        return [self okResponse:reqId result:st];
    }

    if ([method isEqualToString:@"capture.stream"]) {
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : @"bridge100";
        uint32_t snaplen = (uint32_t)[params[@"snaplen"] unsignedIntegerValue];
        NSUInteger timeoutSec = [params[@"timeout_sec"] unsignedIntegerValue];
        NSError *streamErr = nil;
        BOOL ok = [self.capture startStreamOnInterface:iface
                                               snaplen:snaplen
                                            timeoutSec:timeoutSec
                                              clientFd:clientFd
                                      handshakeBuilder:^NSData *(NSDictionary *meta) {
            NSDictionary *okObj = [self okResponse:reqId result:meta];
            NSData *json = [NSJSONSerialization dataWithJSONObject:okObj options:0 error:nil];
            if (!json) return nil;
            NSMutableData *line = [json mutableCopy];
            [line appendBytes:"\n" length:1];
            return line;
        } error:&streamErr];
        if (!ok) {
            return [self errorResponse:reqId code:-32003 message:streamErr.localizedDescription ?: @"Capture stream failed"];
        }
        if (handoff) *handoff = YES;
        return nil;
    }

    if ([method isEqualToString:@"dns_snoop.status"]) {
        return [self okResponse:reqId result:[self.dnsSnooper status]];
    }

    if ([method isEqualToString:@"dns_snoop.start"]) {
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : @"bridge100";
        NSUInteger timeoutSec = [params[@"timeout_sec"] unsignedIntegerValue];
        NSError *sErr = nil;
        if (![self.dnsSnooper startOnInterface:iface timeoutSec:timeoutSec error:&sErr]) {
            return [self errorResponse:reqId code:-32003 message:sErr.localizedDescription ?: @"DNS snoop failed"];
        }
        NSDictionary *st = [self.dnsSnooper status];
        [self publishEvent:@"dns_snoop.started" data:st];
        return [self okResponse:reqId result:st];
    }

    if ([method isEqualToString:@"dns_snoop.stop"]) {
        NSDictionary *st = [self.dnsSnooper stop];
        [self publishEvent:@"dns_snoop.stopped" data:st];
        return [self okResponse:reqId result:st];
    }

    if ([method isEqualToString:@"dns_snoop.logs"]) {
        NSUInteger limit = [params[@"limit"] unsignedIntegerValue];
        if (limit == 0) limit = 100;
        return [self okResponse:reqId result:@{
            @"status": [self.dnsSnooper status],
            @"logs": [self.dnsSnooper recentLogs:limit]
        }];
    }

    if ([method isEqualToString:@"wifi.radio"]) {
        if (!self.wifiRadio) {
            return [self errorResponse:reqId code:-32004 message:@"Wi-Fi radio module unavailable"];
        }
        return [self okResponse:reqId result:[self.wifiRadio radioInfo]];
    }

    if ([method isEqualToString:@"wifi.scan"]) {
        if (!self.wifiRadio) {
            return [self errorResponse:reqId code:-32004 message:@"Wi-Fi radio module unavailable"];
        }
        NSError *scanErr = nil;
        NSDictionary *scanRes = [self.wifiRadio scanNearbyAPsWithError:&scanErr];
        if (!scanRes) {
            return [self errorResponse:reqId code:-32004 message:scanErr.localizedDescription ?: @"Wi-Fi scan failed"];
        }
        return [self okResponse:reqId result:scanRes];
    }

    // --- Stage 1: Persistent Static Routes, Static ARP, MAC Override, DHCP Client & Static Leases ---

    if ([method isEqualToString:@"route.static.list"]) {
        NSDictionary *cfg = AGConfigLoad();
        NSArray *routes = [cfg[@"network"][@"static_routes"] isKindOfClass:[NSArray class]] ? cfg[@"network"][@"static_routes"] : @[];
        return [self okResponse:reqId result:@{ @"routes": routes, @"count": @(routes.count) }];
    }

    if ([method isEqualToString:@"route.static.add"]) {
        NSString *dst = [params[@"dst"] isKindOfClass:[NSString class]] ? params[@"dst"] : @"";
        NSString *gw = [params[@"gateway"] isKindOfClass:[NSString class]] ? params[@"gateway"] : @"";
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : @"";
        NSString *comment = [params[@"comment"] isKindOfClass:[NSString class]] ? params[@"comment"] : @"";
        NSError *rErr = nil;
        if (![self.netConfig addStaticRouteDst:dst gateway:gw interface:iface error:&rErr]) {
            return [self errorResponse:reqId code:-32003 message:rErr.localizedDescription ?: @"Failed to add static route"];
        }
        NSDictionary *cur = AGConfigLoad();
        NSMutableArray *list = [([cur[@"network"][@"static_routes"] isKindOfClass:[NSArray class]] ? cur[@"network"][@"static_routes"] : @[]) mutableCopy];
        NSMutableArray *filtered = [NSMutableArray array];
        for (NSDictionary *item in list) {
            if ([item isKindOfClass:[NSDictionary class]] && ![item[@"dst"] isEqualToString:dst]) {
                [filtered addObject:item];
            }
        }
        NSDictionary *entry = @{ @"dst": dst, @"gateway": gw, @"interface": iface, @"comment": comment };
        [filtered addObject:entry];
        NSDictionary *updated = AGConfigMerge(cur, @{ @"network": @{ @"static_routes": filtered } });
        AGConfigSave(updated, nil);
        return [self okResponse:reqId result:@{ @"route": entry, @"routes": filtered }];
    }

    if ([method isEqualToString:@"route.static.delete"]) {
        NSString *dst = [params[@"dst"] isKindOfClass:[NSString class]] ? params[@"dst"] : @"";
        NSString *gw = [params[@"gateway"] isKindOfClass:[NSString class]] ? params[@"gateway"] : @"";
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : @"";
        NSError *rErr = nil;
        if (![self.netConfig deleteStaticRouteDst:dst gateway:gw interface:iface error:&rErr]) {
            return [self errorResponse:reqId code:-32003 message:rErr.localizedDescription ?: @"Failed to delete static route"];
        }
        NSDictionary *cur = AGConfigLoad();
        NSArray *list = [cur[@"network"][@"static_routes"] isKindOfClass:[NSArray class]] ? cur[@"network"][@"static_routes"] : @[];
        NSMutableArray *filtered = [NSMutableArray array];
        for (NSDictionary *item in list) {
            if ([item isKindOfClass:[NSDictionary class]] && ![item[@"dst"] isEqualToString:dst]) {
                [filtered addObject:item];
            }
        }
        NSDictionary *updated = AGConfigMerge(cur, @{ @"network": @{ @"static_routes": filtered } });
        AGConfigSave(updated, nil);
        return [self okResponse:reqId result:@{ @"deleted": dst, @"routes": filtered }];
    }

    if ([method isEqualToString:@"arp.static.list"]) {
        NSDictionary *cfg = AGConfigLoad();
        NSArray *entries = [cfg[@"network"][@"static_arp"] isKindOfClass:[NSArray class]] ? cfg[@"network"][@"static_arp"] : @[];
        return [self okResponse:reqId result:@{ @"entries": entries, @"count": @(entries.count) }];
    }

    if ([method isEqualToString:@"arp.static.add"]) {
        NSString *ip = [params[@"ip"] isKindOfClass:[NSString class]] ? params[@"ip"] : @"";
        NSString *mac = [params[@"mac"] isKindOfClass:[NSString class]] ? [params[@"mac"] lowercaseString] : @"";
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : @"";
        NSError *aErr = nil;
        if (![self.netConfig addStaticArpIp:ip mac:mac interface:iface error:&aErr]) {
            return [self errorResponse:reqId code:-32003 message:aErr.localizedDescription ?: @"Failed to add static ARP"];
        }
        NSDictionary *cur = AGConfigLoad();
        NSArray *list = [cur[@"network"][@"static_arp"] isKindOfClass:[NSArray class]] ? cur[@"network"][@"static_arp"] : @[];
        NSMutableArray *filtered = [NSMutableArray array];
        for (NSDictionary *item in list) {
            if ([item isKindOfClass:[NSDictionary class]] && ![item[@"ip"] isEqualToString:ip]) {
                [filtered addObject:item];
            }
        }
        NSDictionary *entry = @{ @"ip": ip, @"mac": mac, @"interface": iface };
        [filtered addObject:entry];
        NSDictionary *updated = AGConfigMerge(cur, @{ @"network": @{ @"static_arp": filtered } });
        AGConfigSave(updated, nil);
        return [self okResponse:reqId result:@{ @"entry": entry, @"entries": filtered }];
    }

    if ([method isEqualToString:@"arp.static.delete"]) {
        NSString *ip = [params[@"ip"] isKindOfClass:[NSString class]] ? params[@"ip"] : @"";
        NSError *aErr = nil;
        if (![self.netConfig deleteStaticArpIp:ip error:&aErr]) {
            return [self errorResponse:reqId code:-32003 message:aErr.localizedDescription ?: @"Failed to delete static ARP"];
        }
        NSDictionary *cur = AGConfigLoad();
        NSArray *list = [cur[@"network"][@"static_arp"] isKindOfClass:[NSArray class]] ? cur[@"network"][@"static_arp"] : @[];
        NSMutableArray *filtered = [NSMutableArray array];
        for (NSDictionary *item in list) {
            if ([item isKindOfClass:[NSDictionary class]] && ![item[@"ip"] isEqualToString:ip]) {
                [filtered addObject:item];
            }
        }
        NSDictionary *updated = AGConfigMerge(cur, @{ @"network": @{ @"static_arp": filtered } });
        AGConfigSave(updated, nil);
        return [self okResponse:reqId result:@{ @"deleted": ip, @"entries": filtered }];
    }

    if ([method isEqualToString:@"interface.set_mac"]) {
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : @"";
        NSString *mac = [params[@"mac"] isKindOfClass:[NSString class]] ? params[@"mac"] : @"";
        BOOL persist = params[@"persist"] ? [params[@"persist"] boolValue] : NO;
        if ([mac.lowercaseString isEqualToString:@"random"]) {
            mac = [AGNetConfigManager randomLocalMac];
        }
        NSError *mErr = nil;
        if (![self.netConfig setMacAddress:mac onInterface:iface error:&mErr]) {
            return [self errorResponse:reqId code:-32003 message:mErr.localizedDescription ?: @"Failed to set MAC address"];
        }
        if (persist) {
            NSDictionary *cur = AGConfigLoad();
            NSMutableDictionary *overrides = [([cur[@"network"][@"mac_overrides"] isKindOfClass:[NSDictionary class]] ? cur[@"network"][@"mac_overrides"] : @{}) mutableCopy];
            overrides[iface] = [mac lowercaseString];
            AGConfigSave(AGConfigMerge(cur, @{ @"network": @{ @"mac_overrides": overrides } }), nil);
        }
        return [self okResponse:reqId result:@{
            @"interface": iface,
            @"mac": [mac lowercaseString],
            @"original_mac": self.netConfig.originalMacs[iface] ?: @"",
            @"persisted": @(persist)
        }];
    }

    if ([method isEqualToString:@"interface.restore_mac"]) {
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : @"";
        NSError *mErr = nil;
        if (![self.netConfig restoreMacOnInterface:iface error:&mErr]) {
            return [self errorResponse:reqId code:-32003 message:mErr.localizedDescription ?: @"Failed to restore MAC address"];
        }
        NSDictionary *cur = AGConfigLoad();
        NSMutableDictionary *overrides = [([cur[@"network"][@"mac_overrides"] isKindOfClass:[NSDictionary class]] ? cur[@"network"][@"mac_overrides"] : @{}) mutableCopy];
        [overrides removeObjectForKey:iface];
        AGConfigSave(AGConfigMerge(cur, @{ @"network": @{ @"mac_overrides": overrides } }), nil);
        return [self okResponse:reqId result:@{ @"interface": iface, @"restored": @YES }];
    }

    if ([method isEqualToString:@"dhcp.client.info"]) {
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : @"en0";
        return [self okResponse:reqId result:[self.netConfig dhcpClientInfoForInterface:iface]];
    }

    if ([method isEqualToString:@"dhcp.client.renew"]) {
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : @"en0";
        NSError *dErr = nil;
        if (![self.netConfig renewDhcpClientOnInterface:iface error:&dErr]) {
            return [self errorResponse:reqId code:-32004 message:dErr.localizedDescription ?: @"DHCP renew failed"];
        }
        return [self okResponse:reqId result:[self.netConfig dhcpClientInfoForInterface:iface]];
    }

    if ([method isEqualToString:@"dhcp.client.set_static"]) {
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : @"";
        NSString *ip = [params[@"ip"] isKindOfClass:[NSString class]] ? params[@"ip"] : @"";
        NSString *netmask = [params[@"netmask"] isKindOfClass:[NSString class]] ? params[@"netmask"] : @"255.255.255.0";
        NSString *router = [params[@"router"] isKindOfClass:[NSString class]] ? params[@"router"] : @"";
        NSError *dErr = nil;
        if (![self.netConfig setDhcpClientStaticOnInterface:iface ip:ip netmask:netmask router:router error:&dErr]) {
            return [self errorResponse:reqId code:-32003 message:dErr.localizedDescription ?: @"Set static IP failed"];
        }
        return [self okResponse:reqId result:[self.netConfig dhcpClientInfoForInterface:iface]];
    }

    if ([method isEqualToString:@"dhcp.client.set_auto"]) {
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : @"";
        NSError *dErr = nil;
        if (![self.netConfig setDhcpClientAutoOnInterface:iface error:&dErr]) {
            return [self errorResponse:reqId code:-32003 message:dErr.localizedDescription ?: @"Set DHCP auto failed"];
        }
        return [self okResponse:reqId result:[self.netConfig dhcpClientInfoForInterface:iface]];
    }

    if ([method isEqualToString:@"dhcp.static.list"]) {
        NSDictionary *cfg = AGConfigLoad();
        NSArray *leases = [cfg[@"network"][@"static_dhcp_leases"] isKindOfClass:[NSArray class]] ? cfg[@"network"][@"static_dhcp_leases"] : @[];
        return [self okResponse:reqId result:@{ @"leases": leases, @"count": @(leases.count) }];
    }

    if ([method isEqualToString:@"dhcp.static.add"]) {
        NSString *mac = [params[@"mac"] isKindOfClass:[NSString class]] ? [params[@"mac"] lowercaseString] : @"";
        NSString *ip = [params[@"ip"] isKindOfClass:[NSString class]] ? params[@"ip"] : @"";
        NSString *name = [params[@"name"] isKindOfClass:[NSString class]] ? params[@"name"] : @"";
        if (mac.length == 0 || ip.length == 0) {
            return [self errorResponse:reqId code:-32602 message:@"Required: mac and ip"];
        }
        NSDictionary *cur = AGConfigLoad();
        NSArray *list = [cur[@"network"][@"static_dhcp_leases"] isKindOfClass:[NSArray class]] ? cur[@"network"][@"static_dhcp_leases"] : @[];
        NSMutableArray *filtered = [NSMutableArray array];
        for (NSDictionary *item in list) {
            if ([item isKindOfClass:[NSDictionary class]]
                && ![item[@"mac"] isEqualToString:mac]
                && ![item[@"ip"] isEqualToString:ip]) {
                [filtered addObject:item];
            }
        }
        NSDictionary *entry = @{ @"mac": mac, @"ip": ip, @"name": name };
        [filtered addObject:entry];
        NSError *sErr = nil;
        if (![self.netConfig syncStaticDhcpLeases:filtered error:&sErr]) {
            return [self errorResponse:reqId code:-32004 message:sErr.localizedDescription ?: @"Failed to sync static DHCP leases"];
        }
        NSDictionary *updated = AGConfigMerge(cur, @{ @"network": @{ @"static_dhcp_leases": filtered } });
        AGConfigSave(updated, nil);
        [self.localDnsServer applyConfig:updated];
        return [self okResponse:reqId result:@{ @"lease": entry, @"leases": filtered }];
    }

    if ([method isEqualToString:@"dhcp.static.delete"]) {
        NSString *mac = [params[@"mac"] isKindOfClass:[NSString class]] ? [params[@"mac"] lowercaseString] : @"";
        NSString *ip = [params[@"ip"] isKindOfClass:[NSString class]] ? params[@"ip"] : @"";
        NSDictionary *cur = AGConfigLoad();
        NSArray *list = [cur[@"network"][@"static_dhcp_leases"] isKindOfClass:[NSArray class]] ? cur[@"network"][@"static_dhcp_leases"] : @[];
        NSMutableArray *filtered = [NSMutableArray array];
        for (NSDictionary *item in list) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            BOOL matchMac = mac.length > 0 && [item[@"mac"] isEqualToString:mac];
            BOOL matchIp = ip.length > 0 && [item[@"ip"] isEqualToString:ip];
            if (!matchMac && !matchIp) [filtered addObject:item];
        }
        NSError *sErr = nil;
        if (![self.netConfig syncStaticDhcpLeases:filtered error:&sErr]) {
            return [self errorResponse:reqId code:-32004 message:sErr.localizedDescription ?: @"Failed to sync static DHCP leases"];
        }
        NSDictionary *updated = AGConfigMerge(cur, @{ @"network": @{ @"static_dhcp_leases": filtered } });
        AGConfigSave(updated, nil);
        [self.localDnsServer applyConfig:updated];
        return [self okResponse:reqId result:@{ @"leases": filtered }];
    }

    // --- Stage 2: TLS SNI Snooper, mDNS Reflector, Power Guard ---

    if ([method isEqualToString:@"tls_snoop.status"]) {
        return [self okResponse:reqId result:[self.tlsSnooper status]];
    }

    if ([method isEqualToString:@"tls_snoop.start"]) {
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : @"bridge100";
        NSUInteger timeoutSec = [params[@"timeout_sec"] unsignedIntegerValue];
        if (timeoutSec == 0) timeoutSec = 300;
        NSError *sErr = nil;
        if (![self.tlsSnooper startOnInterface:iface timeoutSec:timeoutSec error:&sErr]) {
            return [self errorResponse:reqId code:-32003 message:sErr.localizedDescription ?: @"TLS snoop failed"];
        }
        NSDictionary *st = [self.tlsSnooper status];
        [self publishEvent:@"tls_snoop.started" data:st];
        return [self okResponse:reqId result:st];
    }

    if ([method isEqualToString:@"tls_snoop.stop"]) {
        NSDictionary *st = [self.tlsSnooper stop];
        [self publishEvent:@"tls_snoop.stopped" data:st];
        return [self okResponse:reqId result:st];
    }

    if ([method isEqualToString:@"tls_snoop.logs"]) {
        NSUInteger limit = [params[@"limit"] unsignedIntegerValue];
        if (limit == 0) limit = 100;
        return [self okResponse:reqId result:@{
            @"status": [self.tlsSnooper status],
            @"logs": [self.tlsSnooper recentLogs:limit]
        }];
    }

    if ([method isEqualToString:@"tls_snoop.clear"]) {
        [self.tlsSnooper clearLogs];
        return [self okResponse:reqId result:[self.tlsSnooper status]];
    }

    if ([method isEqualToString:@"mdns.status"]) {
        return [self okResponse:reqId result:[self.mdnsReflector status]];
    }

    if ([method isEqualToString:@"mdns.set"]) {
        BOOL enabled = [params[@"enabled"] boolValue];
        NSDictionary *cur = AGConfigLoad();
        NSDictionary *updated = AGConfigMerge(cur, @{ @"network": @{ @"mdns_reflector_enabled": @(enabled) } });
        NSError *saveErr = nil;
        if (!AGConfigSave(updated, &saveErr)) {
            return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
        }
        [self.mdnsReflector applyConfig:updated];
        NSDictionary *st = [self.mdnsReflector status];
        [self publishEvent:@"mdns.changed" data:st];
        return [self okResponse:reqId result:st];
    }

    if ([method isEqualToString:@"power.status"]) {
        return [self okResponse:reqId result:[self.powerGuard status]];
    }

    if ([method isEqualToString:@"power.set"]) {
        NSMutableDictionary *patch = [NSMutableDictionary dictionary];
        if ([params[@"mode"] isKindOfClass:[NSString class]]) {
            NSString *m = params[@"mode"];
            patch[@"mode"] = [m isEqualToString:@"custom"] ? @"custom" : @"system";
        }
        if (params[@"low_battery_threshold"]) {
            patch[@"low_battery_threshold"] = @([params[@"low_battery_threshold"] integerValue]);
        }
        if (params[@"pause_heavy_on_lpm"]) {
            patch[@"pause_heavy_on_lpm"] = @([params[@"pause_heavy_on_lpm"] boolValue]);
        }
        if (params[@"disable_hotspot_on_lpm"]) {
            patch[@"disable_hotspot_on_lpm"] = @([params[@"disable_hotspot_on_lpm"] boolValue]);
        }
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
    }

    // --- Stage 3: Cellular RF Telemetry, Egress/NAT Inspector, Ping, Traceroute, Wake-on-LAN ---

    if ([method isEqualToString:@"cellular.radio"]) {
        if (!self.cellularRadio) {
            return [self errorResponse:reqId code:-32004 message:@"Cellular radio module unavailable"];
        }
        return [self okResponse:reqId result:[self.cellularRadio radioInfo]];
    }

    if ([method isEqualToString:@"network.egress"]) {
        if (!self.egressInspector) {
            return [self errorResponse:reqId code:-32004 message:@"Egress inspector unavailable"];
        }
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : nil;
        return [self okResponse:reqId result:[self.egressInspector inspectInterface:iface]];
    }

    if ([method isEqualToString:@"network.ping"]) {
        if (!self.diagnostics) {
            return [self errorResponse:reqId code:-32004 message:@"Diagnostics module unavailable"];
        }
        NSString *host = [params[@"host"] isKindOfClass:[NSString class]] ? params[@"host"] : @"";
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : nil;
        NSInteger count = params[@"count"] ? [params[@"count"] integerValue] : 4;
        NSInteger intervalMs = params[@"interval_ms"] ? [params[@"interval_ms"] integerValue] : 250;
        NSInteger timeoutMs = params[@"timeout_ms"] ? [params[@"timeout_ms"] integerValue] : 1500;
        return [self okResponse:reqId result:[self.diagnostics pingHost:host interface:iface count:count intervalMs:intervalMs timeoutMs:timeoutMs]];
    }

    if ([method isEqualToString:@"network.traceroute"]) {
        if (!self.diagnostics) {
            return [self errorResponse:reqId code:-32004 message:@"Diagnostics module unavailable"];
        }
        NSString *host = [params[@"host"] isKindOfClass:[NSString class]] ? params[@"host"] : @"";
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : nil;
        NSInteger maxHops = params[@"max_hops"] ? [params[@"max_hops"] integerValue] : 20;
        NSInteger timeoutMs = params[@"timeout_ms"] ? [params[@"timeout_ms"] integerValue] : 1000;
        return [self okResponse:reqId result:[self.diagnostics tracerouteHost:host interface:iface maxHops:maxHops timeoutMs:timeoutMs]];
    }

    if ([method isEqualToString:@"network.wol"]) {
        if (!self.diagnostics) {
            return [self errorResponse:reqId code:-32004 message:@"Diagnostics module unavailable"];
        }
        NSString *mac = [params[@"mac"] isKindOfClass:[NSString class]] ? params[@"mac"] : @"";
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : nil;
        NSString *broadcast = [params[@"broadcast"] isKindOfClass:[NSString class]] ? params[@"broadcast"] : nil;
        NSInteger port = params[@"port"] ? [params[@"port"] integerValue] : 9;
        return [self okResponse:reqId result:[self.diagnostics sendWakeOnLanMac:mac interface:iface broadcast:broadcast port:port]];
    }

    if ([method isEqualToString:@"subnet_router.status"]) {
        NSDictionary *cfg = AGConfigLoad();
        NSMutableDictionary *st = [(self.pfEngine ? [self.pfEngine subnetRouterStatus] : @{}) mutableCopy];
        st[@"utuns"] = AGListUtunInterfaces(cfg);
        st[@"excluded_utuns"] = cfg[@"uplink"][@"excluded_utuns"] ?: @[];
        return [self okResponse:reqId result:[st copy]];
    }

    if ([method isEqualToString:@"subnet_router.set"]) {
        NSDictionary *cur = AGConfigLoad();
        NSMutableDictionary *srPatch = [NSMutableDictionary dictionary];
        if (params[@"enabled"] != nil) srPatch[@"enabled"] = @([params[@"enabled"] boolValue]);
        if ([params[@"inbound_if"] isKindOfClass:[NSString class]]) srPatch[@"inbound_if"] = params[@"inbound_if"];
        if ([params[@"targets"] isKindOfClass:[NSArray class]]) srPatch[@"targets"] = params[@"targets"];
        if (params[@"masquerade"] != nil) srPatch[@"masquerade"] = @([params[@"masquerade"] boolValue]);

        NSMutableDictionary *patch = [NSMutableDictionary dictionary];
        if (srPatch.count > 0) patch[@"subnet_router"] = srPatch;
        if ([params[@"excluded_utuns"] isKindOfClass:[NSArray class]]) {
            patch[@"uplink"] = @{ @"excluded_utuns": params[@"excluded_utuns"] };
        }
        NSDictionary *updated = AGConfigMerge(cur, patch);
        NSError *saveErr = nil;
        if (!AGConfigSave(updated, &saveErr)) {
            return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
        }
        [self applyRuntimeConfig:updated];
        NSMutableDictionary *st = [(self.pfEngine ? [self.pfEngine subnetRouterStatus] : @{}) mutableCopy];
        st[@"utuns"] = AGListUtunInterfaces(updated);
        st[@"excluded_utuns"] = updated[@"uplink"][@"excluded_utuns"] ?: @[];
        [self publishEvent:@"subnet_router.changed" data:st];
        return [self okResponse:reqId result:[st copy]];
    }

    if ([method isEqualToString:@"natpmp.status"]) {
        return [self okResponse:reqId result:(self.natPmpServer ? [self.natPmpServer status] : @{})];
    }

    if ([method isEqualToString:@"natpmp.set"]) {
        NSDictionary *cur = AGConfigLoad();
        NSMutableDictionary *npPatch = [NSMutableDictionary dictionary];
        if (params[@"enabled"] != nil) npPatch[@"enabled"] = @([params[@"enabled"] boolValue]);
        if ([params[@"listen_if"] isKindOfClass:[NSString class]]) npPatch[@"listen_if"] = params[@"listen_if"];
        if ([params[@"external_if"] isKindOfClass:[NSString class]]) npPatch[@"external_if"] = params[@"external_if"];
        if (params[@"max_leases"] != nil) npPatch[@"max_leases"] = params[@"max_leases"];
        if (params[@"max_lifetime_sec"] != nil) npPatch[@"max_lifetime_sec"] = params[@"max_lifetime_sec"];
        NSDictionary *updated = AGConfigMerge(cur, @{ @"natpmp": npPatch });
        NSError *saveErr = nil;
        if (!AGConfigSave(updated, &saveErr)) {
            return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
        }
        [self applyRuntimeConfig:updated];
        NSDictionary *st = self.natPmpServer ? [self.natPmpServer status] : @{};
        [self publishEvent:@"natpmp.changed" data:st];
        return [self okResponse:reqId result:st];
    }

    if ([method isEqualToString:@"natpmp.clear"]) {
        [self.natPmpServer clearLeases];
        return [self okResponse:reqId result:(self.natPmpServer ? [self.natPmpServer status] : @{})];
    }

    if ([method isEqualToString:@"usb_wan.status"]) {
        return [self okResponse:reqId result:(self.usbWanWatcher ? [self.usbWanWatcher status] : @{})];
    }

    if ([method isEqualToString:@"usb_wan.set"]) {
        NSDictionary *cur = AGConfigLoad();
        NSMutableDictionary *uwPatch = [NSMutableDictionary dictionary];
        if (params[@"enabled"] != nil) uwPatch[@"enabled"] = @([params[@"enabled"] boolValue]);
        if ([params[@"mode"] isKindOfClass:[NSString class]]) uwPatch[@"mode"] = params[@"mode"];
        if (params[@"auto_hotspot"] != nil) uwPatch[@"auto_hotspot"] = @([params[@"auto_hotspot"] boolValue]);
        NSDictionary *updated = AGConfigMerge(cur, @{ @"usb_wan": uwPatch });
        NSError *saveErr = nil;
        if (!AGConfigSave(updated, &saveErr)) {
            return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
        }
        [self applyRuntimeConfig:updated];
        NSDictionary *st = self.usbWanWatcher ? [self.usbWanWatcher status] : @{};
        [self publishEvent:@"usb_wan.changed" data:st];
        return [self okResponse:reqId result:st];
    }

    if ([method isEqualToString:@"mdns.browse"]) {
        if (!self.bonjourBrowser) {
            return [self errorResponse:reqId code:-32004 message:@"Bonjour browser unavailable"];
        }
        NSArray<NSString *> *types = [params[@"types"] isKindOfClass:[NSArray class]] ? params[@"types"] : nil;
        NSInteger timeoutMs = params[@"timeout_ms"] ? [params[@"timeout_ms"] integerValue] : 1500;
        return [self okResponse:reqId result:[self.bonjourBrowser browseWithTypes:types timeoutMs:timeoutMs]];
    }

    if ([method isEqualToString:@"local_dns.status"]) {
        return [self okResponse:reqId result:(self.localDnsServer ? [self.localDnsServer status] : @{})];
    }

    if ([method isEqualToString:@"local_dns.set"]) {
        NSDictionary *cur = AGConfigLoad();
        NSMutableDictionary *ldPatch = [NSMutableDictionary dictionary];
        if (params[@"enabled"] != nil) ldPatch[@"enabled"] = @([params[@"enabled"] boolValue]);
        if ([params[@"domain"] isKindOfClass:[NSString class]]) ldPatch[@"domain"] = params[@"domain"];
        if (params[@"listen_port"] != nil) ldPatch[@"listen_port"] = params[@"listen_port"];
        if ([params[@"upstream"] isKindOfClass:[NSString class]]) ldPatch[@"upstream"] = params[@"upstream"];
        if (params[@"auto_dhcp_hosts"] != nil) ldPatch[@"auto_dhcp_hosts"] = @([params[@"auto_dhcp_hosts"] boolValue]);
        if ([params[@"hosts"] isKindOfClass:[NSDictionary class]]) ldPatch[@"hosts"] = params[@"hosts"];
        NSDictionary *updated = AGConfigMerge(cur, @{ @"local_dns": ldPatch });
        NSError *saveErr = nil;
        if (!AGConfigSave(updated, &saveErr)) {
            return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
        }
        [self applyRuntimeConfig:updated];
        NSDictionary *st = self.localDnsServer ? [self.localDnsServer status] : @{};
        [self publishEvent:@"local_dns.changed" data:st];
        return [self okResponse:reqId result:st];
    }

    if ([method isEqualToString:@"local_dns.host_set"]) {
        NSString *host = [params[@"host"] isKindOfClass:[NSString class]] ? params[@"host"] : @"";
        NSString *ip = [params[@"ip"] isKindOfClass:[NSString class]] ? params[@"ip"] : @"";
        if (host.length == 0 || ip.length == 0) {
            return [self errorResponse:reqId code:-32602 message:@"Required: host and ip"];
        }
        NSDictionary *cur = AGConfigLoad();
        NSMutableDictionary *hosts = [([cur[@"local_dns"][@"hosts"] isKindOfClass:[NSDictionary class]] ? cur[@"local_dns"][@"hosts"] : @{}) mutableCopy];
        hosts[host] = ip;
        NSMutableDictionary *ld = [([cur[@"local_dns"] isKindOfClass:[NSDictionary class]] ? cur[@"local_dns"] : @{}) mutableCopy];
        ld[@"hosts"] = hosts;
        NSMutableDictionary *updated = [cur mutableCopy];
        updated[@"local_dns"] = ld;
        NSError *saveErr = nil;
        if (!AGConfigSave(updated, &saveErr)) {
            return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
        }
        [self.localDnsServer applyConfig:updated];
        NSDictionary *st = self.localDnsServer ? [self.localDnsServer status] : @{};
        [self publishEvent:@"local_dns.changed" data:st];
        return [self okResponse:reqId result:st];
    }

    if ([method isEqualToString:@"local_dns.host_delete"]) {
        NSString *host = [params[@"host"] isKindOfClass:[NSString class]] ? params[@"host"] : @"";
        if (host.length == 0) {
            return [self errorResponse:reqId code:-32602 message:@"Required: host"];
        }
        NSDictionary *cur = AGConfigLoad();
        NSMutableDictionary *hosts = [([cur[@"local_dns"][@"hosts"] isKindOfClass:[NSDictionary class]] ? cur[@"local_dns"][@"hosts"] : @{}) mutableCopy];
        [hosts removeObjectForKey:host];
        NSMutableDictionary *ld = [([cur[@"local_dns"] isKindOfClass:[NSDictionary class]] ? cur[@"local_dns"] : @{}) mutableCopy];
        ld[@"hosts"] = hosts;
        NSMutableDictionary *updated = [cur mutableCopy];
        updated[@"local_dns"] = ld;
        NSError *saveErr = nil;
        if (!AGConfigSave(updated, &saveErr)) {
            return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
        }
        [self.localDnsServer applyConfig:updated];
        NSDictionary *st = self.localDnsServer ? [self.localDnsServer status] : @{};
        [self publishEvent:@"local_dns.changed" data:st];
        return [self okResponse:reqId result:st];
    }

    if ([method isEqualToString:@"ipv6_gateway.status"]) {
        return [self okResponse:reqId result:(self.ipv6Gateway ? [self.ipv6Gateway status] : @{})];
    }

    if ([method isEqualToString:@"ipv6_gateway.set"]) {
        NSDictionary *cur = AGConfigLoad();
        NSMutableDictionary *v6Patch = [NSMutableDictionary dictionary];
        if (params[@"enabled"] != nil) v6Patch[@"enabled"] = @([params[@"enabled"] boolValue]);
        if ([params[@"upstream_if"] isKindOfClass:[NSString class]]) v6Patch[@"upstream_if"] = params[@"upstream_if"];
        NSDictionary *updated = AGConfigMerge(cur, @{ @"ipv6_gateway": v6Patch });
        NSError *saveErr = nil;
        if (!AGConfigSave(updated, &saveErr)) {
            return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
        }
        [self applyRuntimeConfig:updated];
        NSDictionary *st = self.ipv6Gateway ? [self.ipv6Gateway status] : @{};
        [self publishEvent:@"ipv6_gateway.changed" data:st];
        return [self okResponse:reqId result:st];
    }

    if ([method isEqualToString:@"lan.scan"]) {
        if (!self.lanScanner) {
            return [self errorResponse:reqId code:-32004 message:@"LAN scanner unavailable"];
        }
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : nil;
        int timeoutMs = params[@"timeout_ms"] ? [params[@"timeout_ms"] intValue] : 1500;
        NSError *scanErr = nil;
        NSDictionary *res = [self.lanScanner scanSubnetOnInterface:iface timeoutMs:timeoutMs error:&scanErr];
        if (!res) {
            return [self errorResponse:reqId code:-32004 message:scanErr.localizedDescription ?: @"LAN scan failed"];
        }
        return [self okResponse:reqId result:res];
    }

    if ([method isEqualToString:@"lan.ports"]) {
        if (!self.lanScanner) {
            return [self errorResponse:reqId code:-32004 message:@"LAN scanner unavailable"];
        }
        NSString *host = [params[@"host"] isKindOfClass:[NSString class]] ? params[@"host"] : @"";
        if (host.length == 0) {
            return [self errorResponse:reqId code:-32602 message:@"Required: host"];
        }
        NSString *portSpec = [params[@"ports"] isKindOfClass:[NSString class]] ? params[@"ports"] : nil;
        int timeoutMs = params[@"timeout_ms"] ? [params[@"timeout_ms"] intValue] : 800;
        NSString *iface = [params[@"interface"] isKindOfClass:[NSString class]] ? params[@"interface"] : nil;
        NSError *scanErr = nil;
        NSDictionary *res = [self.lanScanner scanPortsOnHost:host portSpec:portSpec timeoutMs:timeoutMs iface:iface error:&scanErr];
        if (!res) {
            return [self errorResponse:reqId code:-32004 message:scanErr.localizedDescription ?: @"Port scan failed"];
        }
        return [self okResponse:reqId result:res];
    }

    if ([method isEqualToString:@"upnp.status"]) {
        return [self okResponse:reqId result:(self.upnpServer ? [self.upnpServer status] : @{})];
    }

    if ([method isEqualToString:@"upnp.set"]) {
        NSDictionary *cur = AGConfigLoad();
        NSMutableDictionary *upPatch = [NSMutableDictionary dictionary];
        if (params[@"enabled"] != nil) upPatch[@"enabled"] = @([params[@"enabled"] boolValue]);
        if ([params[@"listen_if"] isKindOfClass:[NSString class]]) upPatch[@"listen_if"] = params[@"listen_if"];
        if ([params[@"external_if"] isKindOfClass:[NSString class]]) upPatch[@"external_if"] = params[@"external_if"];
        if (params[@"http_port"] != nil) upPatch[@"http_port"] = params[@"http_port"];
        if (params[@"max_leases"] != nil) upPatch[@"max_leases"] = params[@"max_leases"];
        if (params[@"max_lifetime_sec"] != nil) upPatch[@"max_lifetime_sec"] = params[@"max_lifetime_sec"];
        NSDictionary *updated = AGConfigMerge(cur, @{ @"upnp": upPatch });
        NSError *saveErr = nil;
        if (!AGConfigSave(updated, &saveErr)) {
            return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
        }
        [self applyRuntimeConfig:updated];
        NSDictionary *st = self.upnpServer ? [self.upnpServer status] : @{};
        [self publishEvent:@"upnp.changed" data:st];
        return [self okResponse:reqId result:st];
    }

    if ([method isEqualToString:@"upnp.clear"]) {
        [self.upnpServer clearLeases];
        NSDictionary *st = self.upnpServer ? [self.upnpServer status] : @{};
        [self publishEvent:@"upnp.changed" data:st];
        return [self okResponse:reqId result:st];
    }

    if ([method isEqualToString:@"wifi.keepalive.status"]) {
        return [self okResponse:reqId result:(self.wifiKeepAlive ? [self.wifiKeepAlive status] : @{})];
    }

    if ([method isEqualToString:@"wifi.keepalive.set"]) {
        NSString *mode = [params[@"mode"] isKindOfClass:[NSString class]] ? params[@"mode"] : @"";
        if (![mode isEqualToString:@"off"] && ![mode isEqualToString:@"hotspot"] && ![mode isEqualToString:@"always"]) {
            return [self errorResponse:reqId code:-32602 message:@"mode must be off, hotspot, or always"];
        }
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
    }

    if ([method isEqualToString:@"config.get"]) {
        return [self okResponse:reqId result:AGConfigLoad()];
    }

    if ([method isEqualToString:@"config.set"]) {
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
    }

    return [self errorResponse:reqId code:-32601 message:[NSString stringWithFormat:@"Method not found: %@", method]];
}

@end
