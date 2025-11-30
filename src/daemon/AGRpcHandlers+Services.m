#import "AGRpcServer.h"
#import "AGBonjourBrowser.h"
#import "AGCapture.h"
#import "AGConfig.h"
#import "AGDnsSnooper.h"
#import "AGIpv6Gateway.h"
#import "AGLocalDnsServer.h"
#import "AGMdnsReflector.h"
#import "AGNatPmpServer.h"
#import "AGNetworkMonitor.h"
#import "AGPfEngine.h"
#import "AGTelemetry.h"
#import "AGTlsSnooper.h"
#import "AGUpnpIgdServer.h"
#import "AGUsbWanWatcher.h"

@implementation AGRpcServer (ServiceHandlers)

- (void)registerServiceHandlers:(NSMutableDictionary<NSString *, AGRpcHandler> *)handlers {
    __weak typeof(self) weakSelf = self;

    handlers[@"pf.states"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSError *stErr = nil;
        NSArray *states = [self.pfEngine snapshotStatesWithFilter:params error:&stErr];
        if (!states) {
            return [self errorResponse:reqId code:-32004 message:stErr.localizedDescription ?: @"Failed to read PF states"];
        }
        return [self okResponse:reqId result:@{
            @"count": @(states.count),
            @"states": states
        }];
    };

    handlers[@"clients.list"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSDictionary *cfg = AGConfigLoad();
        NSArray *clients = self.telemetry ? [self.telemetry clientsWithConfig:cfg] : AGListBridgeClients();
        return [self okResponse:reqId result:@{
            @"clients": clients,
            @"traffic": self.telemetry ? [self.telemetry trafficSnapshot] : @{}
        }];
    };

    handlers[@"clients.rename"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *mac = [AGParamString(params, @"mac", @"") lowercaseString];
        NSString *alias = [AGParamString(params, @"alias", @"")
                           stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (mac.length == 0) {
            return [self errorResponse:reqId code:-32602 message:@"Missing client mac"];
        }
        return [self performConfigMutation:^NSDictionary *{
            NSDictionary *cur = AGConfigLoad();
            NSMutableDictionary *clients = [cur[@"clients"] isKindOfClass:[NSDictionary class]]
                                           ? [cur[@"clients"] mutableCopy]
                                           : [NSMutableDictionary dictionary];
            NSMutableDictionary *aliases = [clients[@"aliases"] isKindOfClass:[NSDictionary class]]
                                           ? [clients[@"aliases"] mutableCopy]
                                           : [NSMutableDictionary dictionary];
            NSDictionary *updated = nil;
            if (alias.length > 0) {
                aliases[mac] = alias;
                updated = AGConfigMerge(cur, @{ @"clients": @{ @"aliases": aliases } });
            } else {
                [aliases removeObjectForKey:mac];
                clients[@"aliases"] = [aliases copy];
                NSMutableDictionary *next = [cur mutableCopy];
                next[@"clients"] = [clients copy];
                updated = [next copy];
            }
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            [self publishEvent:@"clients.renamed" data:@{ @"mac": mac, @"alias": alias }];
            return [self okResponse:reqId result:@{ @"mac": mac, @"alias": alias }];
        }];
    };

    AGRpcHandler (^makeBlockHandler)(BOOL) = ^AGRpcHandler(BOOL isBlock) {
        NSString *eventName = isBlock ? @"clients.block" : @"clients.unblock";
        return ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
            (void)clientFd; (void)keepOpen; (void)handoff;
            __strong typeof(self) self = weakSelf;
            if (!self) return nil;
            NSString *ip = AGParamString(params, @"ip", @"");
            if (ip.length == 0) {
                return [self errorResponse:reqId code:-32602 message:@"Missing client ip"];
            }
            return [self performConfigMutation:^NSDictionary *{
                NSDictionary *cur = AGConfigLoad();
                NSArray *existing = [cur[@"firewall"][@"blocked_ips"] isKindOfClass:[NSArray class]]
                                    ? cur[@"firewall"][@"blocked_ips"] : @[];
                NSMutableOrderedSet *set = [NSMutableOrderedSet orderedSetWithArray:existing];
                if (isBlock) [set addObject:ip];
                else [set removeObject:ip];

                NSDictionary *updated = AGConfigMerge(cur, @{ @"firewall": @{ @"blocked_ips": set.array } });
                NSError *saveErr = nil;
                if (!AGConfigSave(updated, &saveErr)) {
                    return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
                }
                [self.pfEngine applyConfig:updated error:nil];
                [self publishEvent:eventName data:@{ @"ip": ip }];
                return [self okResponse:reqId result:@{ @"blocked_ips": set.array }];
            }];
        };
    };
    handlers[@"clients.block"] = makeBlockHandler(YES);
    handlers[@"clients.unblock"] = makeBlockHandler(NO);

    handlers[@"telemetry.status"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self okResponse:reqId result:(self.telemetry ? [self.telemetry trafficSnapshot] : @{})];
    };

    handlers[@"redirect.set"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSArray *rules = nil;
        if (params[@"rules"] != nil) {
            rules = AGParamArray(params, @"rules");
            if (!rules) {
                return [self errorResponse:reqId code:-32602 message:@"rules must be an array"];
            }
        } else {
            NSString *targetHost = AGParamString(params, @"target_host", @"");
            NSInteger targetPort = AGParamIntClamped(params, @"target_port", 0, 0, 65535);
            if (targetHost.length == 0 || targetPort <= 0) {
                return [self errorResponse:reqId code:-32602 message:@"Required: rules array or target_host and target_port"];
            }
            rules = @[params];
        }
        return [self performConfigMutation:^NSDictionary *{
            NSDictionary *cur = AGConfigLoad();
            NSDictionary *updated = AGConfigMerge(cur, @{ @"redirect": @{ @"enabled": @YES, @"rules": rules } });
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            NSError *pfErr = nil;
            if (![self.pfEngine applyConfig:updated error:&pfErr]) {
                return [self errorResponse:reqId code:-32003 message:pfErr.localizedDescription ?: @"PF redirect failed"];
            }
            [self publishEvent:@"redirect.changed" data:@{ @"enabled": @YES, @"active_rules": @(self.pfEngine.activeRedirectCount) }];
            return [self okResponse:reqId result:@{
                @"enabled": @YES,
                @"active_rules": @(self.pfEngine.activeRedirectCount),
                @"rules": rules
            }];
        }];
    };

    handlers[@"redirect.clear"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self performConfigMutation:^NSDictionary *{
            NSDictionary *cur = AGConfigLoad();
            NSDictionary *updated = AGConfigMerge(cur, @{ @"redirect": @{ @"enabled": @NO, @"rules": @[] } });
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            [self.pfEngine applyConfig:updated error:nil];
            [self publishEvent:@"redirect.changed" data:@{ @"enabled": @NO, @"active_rules": @0 }];
            return [self okResponse:reqId result:@{ @"enabled": @NO, @"active_rules": @0 }];
        }];
    };

    handlers[@"dns_override.set"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *server = AGParamString(params, @"server", @"");
        NSUInteger port = (NSUInteger)AGParamIntClamped(params, @"port", 53, 1, 65535);
        if (server.length == 0) {
            return [self errorResponse:reqId code:-32602 message:@"Missing DNS server IP"];
        }
        return [self performConfigMutation:^NSDictionary *{
            NSDictionary *cur = AGConfigLoad();
            NSDictionary *updated = AGConfigMerge(cur, @{ @"dns_override": @{ @"enabled": @YES, @"server": server, @"port": @(port) } });
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            NSError *pfErr = nil;
            if (![self.pfEngine applyConfig:updated error:&pfErr]) {
                return [self errorResponse:reqId code:-32003 message:pfErr.localizedDescription ?: @"PF DNS override failed"];
            }
            [self publishEvent:@"dns_override.changed" data:@{ @"enabled": @YES, @"server": server, @"port": @(port) }];
            return [self okResponse:reqId result:@{ @"enabled": @YES, @"server": server, @"port": @(port), @"active_rules": @(self.pfEngine.activeDnsOverrideCount) }];
        }];
    };

    handlers[@"dns_override.clear"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self performConfigMutation:^NSDictionary *{
            NSDictionary *cur = AGConfigLoad();
            NSDictionary *updated = AGConfigMerge(cur, @{ @"dns_override": @{ @"enabled": @NO, @"server": @"", @"port": @53 } });
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            [self.pfEngine applyConfig:updated error:nil];
            [self publishEvent:@"dns_override.changed" data:@{ @"enabled": @NO }];
            return [self okResponse:reqId result:@{ @"enabled": @NO, @"active_rules": @0 }];
        }];
    };

    handlers[@"forward.set"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSArray *rules = nil;
        if (params[@"rules"] != nil) {
            rules = AGParamArray(params, @"rules");
            if (!rules) {
                return [self errorResponse:reqId code:-32602 message:@"rules must be an array"];
            }
        } else {
            NSInteger listenPort = AGParamIntClamped(params, @"listen_port", 0, 0, 65535);
            NSString *targetIp = AGParamString(params, @"target_ip", @"");
            NSInteger targetPort = AGParamIntClamped(params, @"target_port", 0, 0, 65535);
            if (listenPort <= 0 || targetIp.length == 0 || targetPort <= 0) {
                return [self errorResponse:reqId code:-32602 message:@"Required: rules array or listen_port, target_ip, and target_port"];
            }
            rules = @[params];
        }
        return [self performConfigMutation:^NSDictionary *{
            NSDictionary *cur = AGConfigLoad();
            NSDictionary *updated = AGConfigMerge(cur, @{ @"port_forwards": rules });
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            NSError *pfErr = nil;
            if (![self.pfEngine applyConfig:updated error:&pfErr]) {
                return [self errorResponse:reqId code:-32003 message:pfErr.localizedDescription ?: @"PF port forward failed"];
            }
            [self publishEvent:@"forward.changed" data:@{ @"active_rules": @(self.pfEngine.activePortForwardCount) }];
            return [self okResponse:reqId result:@{ @"active_rules": @(self.pfEngine.activePortForwardCount), @"rules": rules }];
        }];
    };

    handlers[@"forward.clear"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self performConfigMutation:^NSDictionary *{
            NSDictionary *cur = AGConfigLoad();
            NSDictionary *updated = AGConfigMerge(cur, @{ @"port_forwards": @[] });
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            [self.pfEngine applyConfig:updated error:nil];
            [self publishEvent:@"forward.changed" data:@{ @"active_rules": @0 }];
            return [self okResponse:reqId result:@{ @"active_rules": @0 }];
        }];
    };

    handlers[@"capture.status"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self okResponse:reqId result:[self.capture status]];
    };

    handlers[@"capture.files"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self okResponse:reqId result:@{ @"files": [self.capture listCaptureFiles] }];
    };

    handlers[@"capture.delete"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *path = AGParamString(params, @"path", @"");
        NSError *delErr = nil;
        if (![self.capture deleteCaptureFile:path error:&delErr]) {
            return [self errorResponse:reqId code:-32003 message:delErr.localizedDescription ?: @"Delete failed"];
        }
        return [self okResponse:reqId result:@{ @"deleted": path }];
    };

    handlers[@"capture.start"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *iface = AGParamString(params, @"interface", @"bridge100");
        NSString *outPath = AGParamString(params, @"output_path", @"");
        NSUInteger timeoutSec = (NSUInteger)AGParamIntClamped(params, @"timeout_sec", 0, 0, 86400);
        uint64_t maxBytes = AGParamUInt64Clamped(params, @"max_bytes", 0, 0, (uint64_t)4 * 1024 * 1024 * 1024);
        NSError *capErr = nil;
        if (![self.capture startOnInterface:iface outputPath:outPath timeoutSec:timeoutSec maxBytes:maxBytes error:&capErr]) {
            return [self errorResponse:reqId code:-32003 message:capErr.localizedDescription ?: @"Capture failed"];
        }
        NSDictionary *st = [self.capture status];
        [self publishEvent:@"capture.started" data:st];
        return [self okResponse:reqId result:st];
    };

    handlers[@"capture.stop"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSDictionary *st = [self.capture stop];
        [self publishEvent:@"capture.stopped" data:st];
        return [self okResponse:reqId result:st];
    };

    handlers[@"capture.stream"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)keepOpen;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *iface = AGParamString(params, @"interface", @"bridge100");
        uint32_t snaplen = (uint32_t)AGParamIntClamped(params, @"snaplen", 0, 0, 65535);
        NSUInteger timeoutSec = (NSUInteger)AGParamIntClamped(params, @"timeout_sec", 0, 0, 86400);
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
    };

    handlers[@"dns_snoop.status"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self okResponse:reqId result:[self.dnsSnooper status]];
    };

    handlers[@"dns_snoop.start"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *iface = AGParamString(params, @"interface", @"bridge100");
        NSUInteger timeoutSec = (NSUInteger)AGParamIntClamped(params, @"timeout_sec", 0, 0, 86400);
        NSError *sErr = nil;
        if (![self.dnsSnooper startOnInterface:iface timeoutSec:timeoutSec error:&sErr]) {
            return [self errorResponse:reqId code:-32003 message:sErr.localizedDescription ?: @"DNS snoop failed"];
        }
        NSDictionary *st = [self.dnsSnooper status];
        [self publishEvent:@"dns_snoop.started" data:st];
        return [self okResponse:reqId result:st];
    };

    handlers[@"dns_snoop.stop"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSDictionary *st = [self.dnsSnooper stop];
        [self publishEvent:@"dns_snoop.stopped" data:st];
        return [self okResponse:reqId result:st];
    };

    handlers[@"dns_snoop.logs"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSNumber *rawLimit = AGParamNumber(params, @"limit");
        NSInteger limitVal = (rawLimit && rawLimit.integerValue > 0) ? rawLimit.integerValue : 100;
        if (limitVal > 10000) limitVal = 10000;
        return [self okResponse:reqId result:@{
            @"status": [self.dnsSnooper status],
            @"logs": [self.dnsSnooper recentLogs:(NSUInteger)limitVal]
        }];
    };

    handlers[@"tls_snoop.status"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self okResponse:reqId result:[self.tlsSnooper status]];
    };

    handlers[@"tls_snoop.start"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *iface = AGParamString(params, @"interface", @"bridge100");
        NSNumber *rawTimeout = AGParamNumber(params, @"timeout_sec");
        NSInteger timeoutVal = (rawTimeout && rawTimeout.integerValue > 0) ? rawTimeout.integerValue : 300;
        if (timeoutVal > 86400) timeoutVal = 86400;
        NSError *sErr = nil;
        if (![self.tlsSnooper startOnInterface:iface timeoutSec:(NSUInteger)timeoutVal error:&sErr]) {
            return [self errorResponse:reqId code:-32003 message:sErr.localizedDescription ?: @"TLS snoop failed"];
        }
        NSDictionary *st = [self.tlsSnooper status];
        [self publishEvent:@"tls_snoop.started" data:st];
        return [self okResponse:reqId result:st];
    };

    handlers[@"tls_snoop.stop"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSDictionary *st = [self.tlsSnooper stop];
        [self publishEvent:@"tls_snoop.stopped" data:st];
        return [self okResponse:reqId result:st];
    };

    handlers[@"tls_snoop.logs"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSNumber *rawLimit = AGParamNumber(params, @"limit");
        NSInteger limitVal = (rawLimit && rawLimit.integerValue > 0) ? rawLimit.integerValue : 100;
        if (limitVal > 10000) limitVal = 10000;
        return [self okResponse:reqId result:@{
            @"status": [self.tlsSnooper status],
            @"logs": [self.tlsSnooper recentLogs:(NSUInteger)limitVal]
        }];
    };

    handlers[@"tls_snoop.clear"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        [self.tlsSnooper clearLogs];
        return [self okResponse:reqId result:[self.tlsSnooper status]];
    };

    handlers[@"mdns.status"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self okResponse:reqId result:[self.mdnsReflector status]];
    };

    handlers[@"mdns.set"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        BOOL enabled = AGParamBool(params, @"enabled", NO);
        return [self performConfigMutation:^NSDictionary *{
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
        }];
    };

    handlers[@"mdns.browse"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        if (!self.bonjourBrowser) {
            return [self errorResponse:reqId code:-32004 message:@"Bonjour browser unavailable"];
        }
        NSArray<NSString *> *types = AGParamArray(params, @"types");
        NSInteger timeoutMs = AGParamIntClamped(params, @"timeout_ms", 1500, 100, 30000);
        return [self okResponse:reqId result:[self.bonjourBrowser browseWithTypes:types timeoutMs:timeoutMs]];
    };

    handlers[@"subnet_router.status"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSDictionary *cfg = AGConfigLoad();
        NSMutableDictionary *st = [(self.pfEngine ? [self.pfEngine subnetRouterStatus] : @{}) mutableCopy];
        st[@"utuns"] = AGListUtunInterfaces(cfg);
        st[@"excluded_utuns"] = cfg[@"uplink"][@"excluded_utuns"] ?: @[];
        return [self okResponse:reqId result:[st copy]];
    };

    handlers[@"subnet_router.set"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSMutableDictionary *srPatch = [NSMutableDictionary dictionary];
        if (AGParamNumber(params, @"enabled")) srPatch[@"enabled"] = @(AGParamBool(params, @"enabled", NO));
        NSString *inboundIf = AGParamString(params, @"inbound_if", nil);
        if (inboundIf) srPatch[@"inbound_if"] = inboundIf;
        NSArray *targets = AGParamArray(params, @"targets");
        if (targets) srPatch[@"targets"] = targets;
        if (AGParamNumber(params, @"masquerade")) srPatch[@"masquerade"] = @(AGParamBool(params, @"masquerade", YES));

        NSMutableDictionary *patch = [NSMutableDictionary dictionary];
        if (srPatch.count > 0) patch[@"subnet_router"] = srPatch;
        NSArray *excludedUtuns = AGParamArray(params, @"excluded_utuns");
        if (excludedUtuns) {
            patch[@"uplink"] = @{ @"excluded_utuns": excludedUtuns };
        }
        return [self performConfigMutation:^NSDictionary *{
            NSDictionary *cur = AGConfigLoad();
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
        }];
    };

    handlers[@"natpmp.status"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self okResponse:reqId result:(self.natPmpServer ? [self.natPmpServer status] : @{})];
    };

    handlers[@"natpmp.set"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSMutableDictionary *npPatch = [NSMutableDictionary dictionary];
        if (AGParamNumber(params, @"enabled")) npPatch[@"enabled"] = @(AGParamBool(params, @"enabled", NO));
        NSString *listenIf = AGParamString(params, @"listen_if", nil);
        if (listenIf) npPatch[@"listen_if"] = listenIf;
        NSString *externalIf = AGParamString(params, @"external_if", nil);
        if (externalIf) npPatch[@"external_if"] = externalIf;
        if (params[@"max_leases"] != nil) {
            if (!AGParamNumber(params, @"max_leases")) {
                return [self errorResponse:reqId code:-32602 message:@"max_leases must be a number"];
            }
            npPatch[@"max_leases"] = @(AGParamIntClamped(params, @"max_leases", 64, 1, 1024));
        }
        if (params[@"max_lifetime_sec"] != nil) {
            if (!AGParamNumber(params, @"max_lifetime_sec")) {
                return [self errorResponse:reqId code:-32602 message:@"max_lifetime_sec must be a number"];
            }
            npPatch[@"max_lifetime_sec"] = @(AGParamIntClamped(params, @"max_lifetime_sec", 7200, 60, 86400));
        }
        return [self performConfigMutation:^NSDictionary *{
            NSDictionary *cur = AGConfigLoad();
            NSDictionary *updated = AGConfigMerge(cur, @{ @"natpmp": npPatch });
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            [self applyRuntimeConfig:updated];
            NSDictionary *st = self.natPmpServer ? [self.natPmpServer status] : @{};
            [self publishEvent:@"natpmp.changed" data:st];
            return [self okResponse:reqId result:st];
        }];
    };

    handlers[@"natpmp.clear"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        [self.natPmpServer clearLeases];
        NSDictionary *st = self.natPmpServer ? [self.natPmpServer status] : @{};
        [self publishEvent:@"natpmp.changed" data:st];
        return [self okResponse:reqId result:st];
    };

    handlers[@"upnp.status"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self okResponse:reqId result:(self.upnpServer ? [self.upnpServer status] : @{})];
    };

    handlers[@"upnp.set"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSMutableDictionary *upPatch = [NSMutableDictionary dictionary];
        if (AGParamNumber(params, @"enabled")) upPatch[@"enabled"] = @(AGParamBool(params, @"enabled", NO));
        NSString *listenIf = AGParamString(params, @"listen_if", nil);
        if (listenIf) upPatch[@"listen_if"] = listenIf;
        NSString *externalIf = AGParamString(params, @"external_if", nil);
        if (externalIf) upPatch[@"external_if"] = externalIf;
        if (params[@"http_port"] != nil) {
            if (!AGParamNumber(params, @"http_port")) {
                return [self errorResponse:reqId code:-32602 message:@"http_port must be a number"];
            }
            upPatch[@"http_port"] = @(AGParamIntClamped(params, @"http_port", 5352, 1, 65535));
        }
        if (params[@"max_leases"] != nil) {
            if (!AGParamNumber(params, @"max_leases")) {
                return [self errorResponse:reqId code:-32602 message:@"max_leases must be a number"];
            }
            upPatch[@"max_leases"] = @(AGParamIntClamped(params, @"max_leases", 64, 1, 1024));
        }
        if (params[@"max_lifetime_sec"] != nil) {
            if (!AGParamNumber(params, @"max_lifetime_sec")) {
                return [self errorResponse:reqId code:-32602 message:@"max_lifetime_sec must be a number"];
            }
            upPatch[@"max_lifetime_sec"] = @(AGParamIntClamped(params, @"max_lifetime_sec", 7200, 60, 86400));
        }
        return [self performConfigMutation:^NSDictionary *{
            NSDictionary *cur = AGConfigLoad();
            NSDictionary *updated = AGConfigMerge(cur, @{ @"upnp": upPatch });
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            [self applyRuntimeConfig:updated];
            NSDictionary *st = self.upnpServer ? [self.upnpServer status] : @{};
            [self publishEvent:@"upnp.changed" data:st];
            return [self okResponse:reqId result:st];
        }];
    };

    handlers[@"upnp.clear"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        [self.upnpServer clearLeases];
        NSDictionary *st = self.upnpServer ? [self.upnpServer status] : @{};
        [self publishEvent:@"upnp.changed" data:st];
        return [self okResponse:reqId result:st];
    };

    handlers[@"usb_wan.status"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self okResponse:reqId result:(self.usbWanWatcher ? [self.usbWanWatcher status] : @{})];
    };

    handlers[@"usb_wan.set"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSMutableDictionary *uwPatch = [NSMutableDictionary dictionary];
        if (AGParamNumber(params, @"enabled")) uwPatch[@"enabled"] = @(AGParamBool(params, @"enabled", NO));
        NSString *mode = AGParamString(params, @"mode", nil);
        if (mode) uwPatch[@"mode"] = mode;
        if (AGParamNumber(params, @"auto_hotspot")) uwPatch[@"auto_hotspot"] = @(AGParamBool(params, @"auto_hotspot", YES));
        return [self performConfigMutation:^NSDictionary *{
            NSDictionary *cur = AGConfigLoad();
            NSDictionary *updated = AGConfigMerge(cur, @{ @"usb_wan": uwPatch });
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            [self applyRuntimeConfig:updated];
            NSDictionary *st = self.usbWanWatcher ? [self.usbWanWatcher status] : @{};
            [self publishEvent:@"usb_wan.changed" data:st];
            return [self okResponse:reqId result:st];
        }];
    };

    handlers[@"local_dns.status"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self okResponse:reqId result:(self.localDnsServer ? [self.localDnsServer status] : @{})];
    };

    handlers[@"local_dns.set"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSMutableDictionary *ldPatch = [NSMutableDictionary dictionary];
        if (AGParamNumber(params, @"enabled")) ldPatch[@"enabled"] = @(AGParamBool(params, @"enabled", NO));
        NSString *domain = AGParamString(params, @"domain", nil);
        if (domain) ldPatch[@"domain"] = domain;
        if (params[@"listen_port"] != nil) {
            if (!AGParamNumber(params, @"listen_port")) {
                return [self errorResponse:reqId code:-32602 message:@"listen_port must be a number"];
            }
            ldPatch[@"listen_port"] = @(AGParamIntClamped(params, @"listen_port", 5354, 1, 65535));
        }
        NSString *upstream = AGParamString(params, @"upstream", nil);
        if (upstream) ldPatch[@"upstream"] = upstream;
        if (AGParamNumber(params, @"auto_dhcp_hosts")) ldPatch[@"auto_dhcp_hosts"] = @(AGParamBool(params, @"auto_dhcp_hosts", YES));
        NSDictionary *hosts = AGParamDict(params, @"hosts");
        if (hosts) ldPatch[@"hosts"] = hosts;
        return [self performConfigMutation:^NSDictionary *{
            NSDictionary *cur = AGConfigLoad();
            NSDictionary *updated = AGConfigMerge(cur, @{ @"local_dns": ldPatch });
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            [self applyRuntimeConfig:updated];
            NSDictionary *st = self.localDnsServer ? [self.localDnsServer status] : @{};
            [self publishEvent:@"local_dns.changed" data:st];
            return [self okResponse:reqId result:st];
        }];
    };

    handlers[@"local_dns.host_set"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *host = AGParamString(params, @"host", @"");
        NSString *ip = AGParamString(params, @"ip", @"");
        if (host.length == 0 || ip.length == 0) {
            return [self errorResponse:reqId code:-32602 message:@"Required: host and ip"];
        }
        return [self performConfigMutation:^NSDictionary *{
            NSDictionary *cur = AGConfigLoad();
            NSMutableDictionary *hosts = [([cur[@"local_dns"][@"hosts"] isKindOfClass:[NSDictionary class]] ? cur[@"local_dns"][@"hosts"] : @{}) mutableCopy];
            hosts[host] = ip;
            NSMutableDictionary *ld = [([cur[@"local_dns"] isKindOfClass:[NSDictionary class]] ? cur[@"local_dns"] : @{}) mutableCopy];
            ld[@"hosts"] = [hosts copy];
            NSMutableDictionary *updated = [cur mutableCopy];
            updated[@"local_dns"] = [ld copy];
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            [self.localDnsServer applyConfig:updated];
            NSDictionary *st = self.localDnsServer ? [self.localDnsServer status] : @{};
            [self publishEvent:@"local_dns.changed" data:st];
            return [self okResponse:reqId result:st];
        }];
    };

    handlers[@"local_dns.host_delete"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *host = AGParamString(params, @"host", @"");
        if (host.length == 0) {
            return [self errorResponse:reqId code:-32602 message:@"Required: host"];
        }
        return [self performConfigMutation:^NSDictionary *{
            NSDictionary *cur = AGConfigLoad();
            NSMutableDictionary *hosts = [([cur[@"local_dns"][@"hosts"] isKindOfClass:[NSDictionary class]] ? cur[@"local_dns"][@"hosts"] : @{}) mutableCopy];
            [hosts removeObjectForKey:host];
            NSMutableDictionary *ld = [([cur[@"local_dns"] isKindOfClass:[NSDictionary class]] ? cur[@"local_dns"] : @{}) mutableCopy];
            ld[@"hosts"] = [hosts copy];
            NSMutableDictionary *updated = [cur mutableCopy];
            updated[@"local_dns"] = [ld copy];
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            [self.localDnsServer applyConfig:updated];
            NSDictionary *st = self.localDnsServer ? [self.localDnsServer status] : @{};
            [self publishEvent:@"local_dns.changed" data:st];
            return [self okResponse:reqId result:st];
        }];
    };

    handlers[@"ipv6_gateway.status"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self okResponse:reqId result:(self.ipv6Gateway ? [self.ipv6Gateway status] : @{})];
    };

    handlers[@"ipv6_gateway.set"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSMutableDictionary *v6Patch = [NSMutableDictionary dictionary];
        if (AGParamNumber(params, @"enabled")) v6Patch[@"enabled"] = @(AGParamBool(params, @"enabled", NO));
        NSString *upstreamIf = AGParamString(params, @"upstream_if", nil);
        if (upstreamIf) v6Patch[@"upstream_if"] = upstreamIf;
        return [self performConfigMutation:^NSDictionary *{
            NSDictionary *cur = AGConfigLoad();
            NSDictionary *updated = AGConfigMerge(cur, @{ @"ipv6_gateway": v6Patch });
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            [self applyRuntimeConfig:updated];
            NSDictionary *st = self.ipv6Gateway ? [self.ipv6Gateway status] : @{};
            [self publishEvent:@"ipv6_gateway.changed" data:st];
            return [self okResponse:reqId result:st];
        }];
    };
}

@end
