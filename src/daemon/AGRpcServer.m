#import "AGRpcServer.h"
#import "AGCapture.h"
#import "AGConfig.h"
#import "AGHotspotController.h"
#import "AGLog.h"
#import "AGNetTools.h"
#import "AGNetworkMonitor.h"
#import "AGPaths.h"
#import "AGPfEngine.h"
#import "AGTelemetry.h"
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/un.h>
#import <unistd.h>

@implementation AGRpcServer {
    int _listenFd;
    dispatch_source_t _acceptSource;
    dispatch_queue_t _queue;
    NSString *_socketPath;
    time_t _startTime;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _listenFd = -1;
        _queue = dispatch_queue_create("com.starmoor.airgate.rpc", DISPATCH_QUEUE_SERIAL);
        _startTime = time(NULL);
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
    if (_listenFd >= 0) {
        close(_listenFd);
        _listenFd = -1;
    }
    if (_socketPath) {
        unlink(_socketPath.UTF8String);
    }
}

- (void)acceptClient {
    int clientFd = accept(_listenFd, NULL, NULL);
    if (clientFd < 0) return;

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

    if (buf.length > 0) {
        NSDictionary *resp = [self handleRequestData:buf];
        NSData *outData = [NSJSONSerialization dataWithJSONObject:resp options:0 error:nil];
        if (outData) {
            NSMutableData *line = [outData mutableCopy];
            [line appendBytes:"\n" length:1];
            (void)write(clientFd, line.bytes, line.length);
        }
    }
    close(clientFd);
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
    [self.telemetry applyConfig:cfg];
    [self.pfEngine applyConfig:cfg error:nil];
    [self.hotspotController applyConfig:cfg];
}

- (NSDictionary *)handleRequestData:(NSData *)data {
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

    if ([method isEqualToString:@"system.ping"]) {
        return [self okResponse:reqId result:@{
            @"pong": @YES,
            @"version": @AG_VERSION,
            @"platform": @"ios",
            @"pid": @(getpid()),
            @"uptime_sec": @(time(NULL) - _startTime)
        }];
    }

    if ([method isEqualToString:@"network.interfaces"]) {
        return [self okResponse:reqId result:@{ @"interfaces": AGListInterfaces() }];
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

    if ([method isEqualToString:@"gateway.status"]) {
        NSDictionary *cfg = AGConfigLoad();
        NSMutableDictionary *st = [AGBuildGatewayStatus(cfg) mutableCopy];
        st[@"capture_active"] = @(self.capture.active);
        st[@"pf_available"] = @(self.pfEngine.available);
        st[@"blocked_count"] = @(self.pfEngine.activeBlockCount);
        st[@"redirect_count"] = @(self.pfEngine.activeRedirectCount);
        st[@"hotspot_service_enabled"] = @([self.hotspotController hotspotServiceEnabled]);
        st[@"auto_off_idle_sec"] = @(self.hotspotController.autoOffIdleSec);
        st[@"hotspot_idle_sec"] = @(self.hotspotController.currentIdleSec);
        st[@"traffic"] = [self.telemetry trafficSnapshot];
        return [self okResponse:reqId result:st];
    }

    if ([method isEqualToString:@"hotspot.set"]) {
        BOOL en = [params[@"enabled"] boolValue];
        NSError *hsErr = nil;
        if (![self.hotspotController setHotspotEnabled:en error:&hsErr]) {
            return [self errorResponse:reqId code:-32004 message:hsErr.localizedDescription ?: @"Failed to toggle hotspot"];
        }
        return [self okResponse:reqId result:@{ @"enabled": @(en) }];
    }

    if ([method isEqualToString:@"hotspot.disable"]) {
        NSError *hsErr = nil;
        if (![self.hotspotController disableHotspot:&hsErr]) {
            return [self errorResponse:reqId code:-32004 message:hsErr.localizedDescription ?: @"Failed to disable hotspot"];
        }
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
        return [self okResponse:reqId result:@{ @"enabled": @NO, @"active_rules": @0 }];
    }

    if ([method isEqualToString:@"capture.status"]) {
        return [self okResponse:reqId result:[self.capture status]];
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
        return [self okResponse:reqId result:[self.capture status]];
    }

    if ([method isEqualToString:@"capture.stop"]) {
        return [self okResponse:reqId result:[self.capture stop]];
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
        NSString *resolved = AGResolveUplinkInterface(updated) ?: @"";
        AGLog(@"Config updated via RPC (mode=%@, resolved=%@)", updated[@"uplink"][@"mode"], resolved);
        return [self okResponse:reqId result:@{
            @"config": updated,
            @"resolved_uplink": resolved
        }];
    }

    return [self errorResponse:reqId code:-32601 message:[NSString stringWithFormat:@"Method not found: %@", method]];
}

@end
