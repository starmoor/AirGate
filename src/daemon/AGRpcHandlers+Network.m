#import "AGRpcServer.h"
#import "AGBridgeManager.h"
#import "AGCellularRadio.h"
#import "AGConfig.h"
#import "AGDiagnostics.h"
#import "AGEgressInspector.h"
#import "AGLanScanner.h"
#import "AGLocalDnsServer.h"
#import "AGNetConfigManager.h"
#import "AGNetTools.h"
#import "AGNetworkMonitor.h"
#import "AGTopologyBuilder.h"
#import "AGWiFiRadio.h"

@implementation AGRpcServer (NetworkHandlers)

- (void)registerNetworkHandlers:(NSMutableDictionary<NSString *, AGRpcHandler> *)handlers {
    __weak typeof(self) weakSelf = self;

    handlers[@"network.interfaces"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self okResponse:reqId result:@{ @"interfaces": AGListInterfaces() }];
    };

    handlers[@"network.topology"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self okResponse:reqId result:[AGTopologyBuilder buildSnapshotWithServer:self]];
    };

    handlers[@"network.probe"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *iface = AGParamString(params, @"interface", @"");
        NSString *host = AGParamString(params, @"host", @"223.5.5.5");
        uint16_t port = (uint16_t)AGParamIntClamped(params, @"port", 0, 0, 65535);
        return [self okResponse:reqId result:AGProbeInterface(iface, host, port)];
    };

    handlers[@"network.set_mtu"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *iface = AGParamString(params, @"interface", @"");
        NSUInteger mtu = (NSUInteger)AGParamIntClamped(params, @"mtu", 0, 0, 65535);
        NSError *mtuErr = nil;
        if (!AGSetInterfaceMTU(iface, mtu, &mtuErr)) {
            return [self errorResponse:reqId code:-32003 message:mtuErr.localizedDescription ?: @"Failed to set MTU"];
        }
        return [self okResponse:reqId result:@{ @"interface": iface, @"mtu": @(mtu) }];
    };

    handlers[@"network.link_set"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *iface = AGParamString(params, @"interface", @"");
        BOOL up = AGParamBool(params, @"up", NO);
        NSError *linkErr = nil;
        if (!AGSetLinkUp(iface, up, &linkErr)) {
            return [self errorResponse:reqId code:-32003 message:linkErr.localizedDescription ?: @"Failed to change link state"];
        }
        return [self okResponse:reqId result:@{ @"interface": iface, @"up": @(up) }];
    };

    handlers[@"network.probe_all"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *host = AGParamString(params, @"host", @"223.5.5.5");
        uint16_t port = (uint16_t)AGParamIntClamped(params, @"port", 0, 0, 65535);
        return [self okResponse:reqId result:@{ @"results": AGProbeAllUplinks(host, port) }];
    };

    handlers[@"network.routes"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self okResponse:reqId result:@{ @"routes": AGListRoutes() }];
    };

    handlers[@"network.route_get"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *dst = AGParamString(params, @"dst", @"");
        return [self okResponse:reqId result:AGRouteGet(dst)];
    };

    handlers[@"network.dns"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        return [self okResponse:reqId result:AGGetDnsInfo()];
    };

    handlers[@"network.dns_flush"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSError *dnsErr = nil;
        if (!AGFlushDnsCache(&dnsErr)) {
            return [self errorResponse:reqId code:-32004 message:dnsErr.localizedDescription ?: @"DNS flush failed"];
        }
        return [self okResponse:reqId result:@{ @"flushed": @YES }];
    };

    handlers[@"network.neighbors"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *iface = AGParamString(params, @"interface", @"");
        return [self okResponse:reqId result:@{ @"neighbors": AGListNeighbors(iface) }];
    };

    handlers[@"network.ndp"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *iface = AGParamString(params, @"interface", @"");
        NSArray *list = self.bridgeManager ? [self.bridgeManager listIPv6NeighborsForInterface:iface] : @[];
        return [self okResponse:reqId result:@{ @"neighbors": list }];
    };

    handlers[@"network.egress"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        if (!self.egressInspector) {
            return [self errorResponse:reqId code:-32004 message:@"Egress inspector unavailable"];
        }
        NSString *iface = AGParamString(params, @"interface", nil);
        return [self okResponse:reqId result:[self.egressInspector inspectInterface:iface]];
    };

    handlers[@"network.ping"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        if (!self.diagnostics) {
            return [self errorResponse:reqId code:-32004 message:@"Diagnostics module unavailable"];
        }
        NSString *host = AGParamString(params, @"host", @"");
        NSString *iface = AGParamString(params, @"interface", nil);
        NSInteger count = AGParamIntClamped(params, @"count", 4, 1, 100);
        NSInteger intervalMs = AGParamIntClamped(params, @"interval_ms", 250, 10, 10000);
        NSInteger timeoutMs = AGParamIntClamped(params, @"timeout_ms", 1500, 100, 30000);
        return [self okResponse:reqId result:[self.diagnostics pingHost:host interface:iface count:count intervalMs:intervalMs timeoutMs:timeoutMs]];
    };

    handlers[@"network.traceroute"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        if (!self.diagnostics) {
            return [self errorResponse:reqId code:-32004 message:@"Diagnostics module unavailable"];
        }
        NSString *host = AGParamString(params, @"host", @"");
        NSString *iface = AGParamString(params, @"interface", nil);
        NSInteger maxHops = AGParamIntClamped(params, @"max_hops", 20, 1, 64);
        NSInteger timeoutMs = AGParamIntClamped(params, @"timeout_ms", 1000, 100, 30000);
        return [self okResponse:reqId result:[self.diagnostics tracerouteHost:host interface:iface maxHops:maxHops timeoutMs:timeoutMs]];
    };

    handlers[@"network.wol"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        if (!self.diagnostics) {
            return [self errorResponse:reqId code:-32004 message:@"Diagnostics module unavailable"];
        }
        NSString *mac = AGParamString(params, @"mac", @"");
        NSString *iface = AGParamString(params, @"interface", nil);
        NSString *broadcast = AGParamString(params, @"broadcast", nil);
        NSInteger port = AGParamIntClamped(params, @"port", 9, 1, 65535);
        return [self okResponse:reqId result:[self.diagnostics sendWakeOnLanMac:mac interface:iface broadcast:broadcast port:port]];
    };

    handlers[@"bridge.info"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSDictionary *cfg = AGConfigLoad();
        NSDictionary *info = self.bridgeManager ? [self.bridgeManager bridgeInfoWithConfig:cfg] : @{ @"active": @NO };
        return [self okResponse:reqId result:info];
    };

    handlers[@"bridge.attach_usb"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *iface = AGParamString(params, @"interface", @"");
        BOOL attach = AGParamBool(params, @"attached", YES);
        if (attach && ![AGConfigLoad()[@"enabled"] boolValue]) {
            return [self errorResponse:reqId code:-32004 message:@"AirGate is disabled"];
        }
        NSError *bErr = nil;
        if (![self.bridgeManager setBridgeMember:iface attached:attach error:&bErr]) {
            return [self errorResponse:reqId code:-32004 message:bErr.localizedDescription ?: @"Bridge member update failed"];
        }
        [self publishEvent:@"bridge.member_changed" data:@{ @"interface": iface, @"attached": @(attach) }];
        return [self okResponse:reqId result:[self.bridgeManager bridgeInfoWithConfig:AGConfigLoad()]];
    };

    handlers[@"wifi.radio"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        if (!self.wifiRadio) {
            return [self errorResponse:reqId code:-32004 message:@"Wi-Fi radio module unavailable"];
        }
        return [self okResponse:reqId result:[self.wifiRadio radioInfo]];
    };

    handlers[@"wifi.scan"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        if (!self.wifiRadio) {
            return [self errorResponse:reqId code:-32004 message:@"Wi-Fi radio module unavailable"];
        }
        NSError *scanErr = nil;
        NSDictionary *scanRes = [self.wifiRadio scanNearbyAPsWithError:&scanErr];
        if (!scanRes) {
            return [self errorResponse:reqId code:-32004 message:scanErr.localizedDescription ?: @"Wi-Fi scan failed"];
        }
        return [self okResponse:reqId result:scanRes];
    };

    handlers[@"cellular.radio"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        if (!self.cellularRadio) {
            return [self errorResponse:reqId code:-32004 message:@"Cellular radio module unavailable"];
        }
        return [self okResponse:reqId result:[self.cellularRadio radioInfo]];
    };

    handlers[@"route.static.list"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSDictionary *cfg = AGConfigLoad();
        NSArray *routes = [cfg[@"network"][@"static_routes"] isKindOfClass:[NSArray class]] ? cfg[@"network"][@"static_routes"] : @[];
        return [self okResponse:reqId result:@{ @"routes": routes, @"count": @(routes.count) }];
    };

    handlers[@"route.static.add"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *dst = AGParamString(params, @"dst", @"");
        NSString *gw = AGParamString(params, @"gateway", @"");
        NSString *iface = AGParamString(params, @"interface", @"");
        NSString *comment = AGParamString(params, @"comment", @"");
        return [self performConfigMutation:^NSDictionary *{
            NSError *rErr = nil;
            if (![self.netConfig addStaticRouteDst:dst gateway:gw interface:iface error:&rErr]) {
                return [self errorResponse:reqId code:-32003 message:rErr.localizedDescription ?: @"Failed to add static route"];
            }
            NSDictionary *cur = AGConfigLoad();
            NSArray *list = [cur[@"network"][@"static_routes"] isKindOfClass:[NSArray class]] ? cur[@"network"][@"static_routes"] : @[];
            NSMutableArray *filtered = [NSMutableArray array];
            for (NSDictionary *item in list) {
                if ([item isKindOfClass:[NSDictionary class]] && ![item[@"dst"] isEqualToString:dst]) {
                    [filtered addObject:item];
                }
            }
            NSDictionary *entry = @{ @"dst": dst, @"gateway": gw, @"interface": iface, @"comment": comment };
            [filtered addObject:entry];
            NSDictionary *updated = AGConfigMerge(cur, @{ @"network": @{ @"static_routes": filtered } });
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            return [self okResponse:reqId result:@{ @"route": entry, @"routes": filtered }];
        }];
    };

    handlers[@"route.static.delete"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *dst = AGParamString(params, @"dst", @"");
        NSString *gw = AGParamString(params, @"gateway", @"");
        NSString *iface = AGParamString(params, @"interface", @"");
        return [self performConfigMutation:^NSDictionary *{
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
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            return [self okResponse:reqId result:@{ @"deleted": dst, @"routes": filtered }];
        }];
    };

    handlers[@"arp.static.list"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSDictionary *cfg = AGConfigLoad();
        NSArray *entries = [cfg[@"network"][@"static_arp"] isKindOfClass:[NSArray class]] ? cfg[@"network"][@"static_arp"] : @[];
        return [self okResponse:reqId result:@{ @"entries": entries, @"count": @(entries.count) }];
    };

    handlers[@"arp.static.add"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *ip = AGParamString(params, @"ip", @"");
        NSString *mac = [AGParamString(params, @"mac", @"") lowercaseString];
        NSString *iface = AGParamString(params, @"interface", @"");
        return [self performConfigMutation:^NSDictionary *{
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
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            return [self okResponse:reqId result:@{ @"entry": entry, @"entries": filtered }];
        }];
    };

    handlers[@"arp.static.delete"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *ip = AGParamString(params, @"ip", @"");
        return [self performConfigMutation:^NSDictionary *{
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
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            return [self okResponse:reqId result:@{ @"deleted": ip, @"entries": filtered }];
        }];
    };

    handlers[@"interface.set_mac"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *iface = AGParamString(params, @"interface", @"");
        NSString *mac = AGParamString(params, @"mac", @"");
        BOOL persist = AGParamBool(params, @"persist", NO);
        if ([mac.lowercaseString isEqualToString:@"random"]) {
            mac = [AGNetConfigManager randomLocalMac];
        }
        return [self performConfigMutation:^NSDictionary *{
            NSError *mErr = nil;
            if (![self.netConfig setMacAddress:mac onInterface:iface error:&mErr]) {
                return [self errorResponse:reqId code:-32003 message:mErr.localizedDescription ?: @"Failed to set MAC address"];
            }
            if (persist) {
                NSDictionary *cur = AGConfigLoad();
                NSMutableDictionary *overrides = [([cur[@"network"][@"mac_overrides"] isKindOfClass:[NSDictionary class]] ? cur[@"network"][@"mac_overrides"] : @{}) mutableCopy];
                overrides[iface] = [mac lowercaseString];
                NSDictionary *updated = AGConfigMerge(cur, @{ @"network": @{ @"mac_overrides": overrides } });
                NSError *saveErr = nil;
                if (!AGConfigSave(updated, &saveErr)) {
                    return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
                }
            }
            return [self okResponse:reqId result:@{
                @"interface": iface,
                @"mac": [mac lowercaseString],
                @"original_mac": self.netConfig.originalMacs[iface] ?: @"",
                @"persisted": @(persist)
            }];
        }];
    };

    handlers[@"interface.restore_mac"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *iface = AGParamString(params, @"interface", @"");
        return [self performConfigMutation:^NSDictionary *{
            NSError *mErr = nil;
            if (![self.netConfig restoreMacOnInterface:iface error:&mErr]) {
                return [self errorResponse:reqId code:-32003 message:mErr.localizedDescription ?: @"Failed to restore MAC address"];
            }
            NSDictionary *cur = AGConfigLoad();
            NSMutableDictionary *net = [cur[@"network"] isKindOfClass:[NSDictionary class]]
                                       ? [cur[@"network"] mutableCopy]
                                       : [NSMutableDictionary dictionary];
            NSMutableDictionary *overrides = [net[@"mac_overrides"] isKindOfClass:[NSDictionary class]]
                                             ? [net[@"mac_overrides"] mutableCopy]
                                             : [NSMutableDictionary dictionary];
            [overrides removeObjectForKey:iface];
            net[@"mac_overrides"] = [overrides copy];
            NSMutableDictionary *updated = [cur mutableCopy];
            updated[@"network"] = [net copy];
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            return [self okResponse:reqId result:@{ @"interface": iface, @"restored": @YES }];
        }];
    };

    handlers[@"dhcp.client.info"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *iface = AGParamString(params, @"interface", @"en0");
        return [self okResponse:reqId result:[self.netConfig dhcpClientInfoForInterface:iface]];
    };

    handlers[@"dhcp.client.renew"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *iface = AGParamString(params, @"interface", @"en0");
        NSError *dErr = nil;
        if (![self.netConfig renewDhcpClientOnInterface:iface error:&dErr]) {
            return [self errorResponse:reqId code:-32004 message:dErr.localizedDescription ?: @"DHCP renew failed"];
        }
        return [self okResponse:reqId result:[self.netConfig dhcpClientInfoForInterface:iface]];
    };

    handlers[@"dhcp.client.set_static"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *iface = AGParamString(params, @"interface", @"");
        NSString *ip = AGParamString(params, @"ip", @"");
        NSString *netmask = AGParamString(params, @"netmask", @"255.255.255.0");
        NSString *router = AGParamString(params, @"router", @"");
        NSError *dErr = nil;
        if (![self.netConfig setDhcpClientStaticOnInterface:iface ip:ip netmask:netmask router:router error:&dErr]) {
            return [self errorResponse:reqId code:-32003 message:dErr.localizedDescription ?: @"Set static IP failed"];
        }
        return [self okResponse:reqId result:[self.netConfig dhcpClientInfoForInterface:iface]];
    };

    handlers[@"dhcp.client.set_auto"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *iface = AGParamString(params, @"interface", @"");
        NSError *dErr = nil;
        if (![self.netConfig setDhcpClientAutoOnInterface:iface error:&dErr]) {
            return [self errorResponse:reqId code:-32003 message:dErr.localizedDescription ?: @"Set DHCP auto failed"];
        }
        return [self okResponse:reqId result:[self.netConfig dhcpClientInfoForInterface:iface]];
    };

    handlers[@"dhcp.static.list"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)params; (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSDictionary *cfg = AGConfigLoad();
        NSArray *leases = [cfg[@"network"][@"static_dhcp_leases"] isKindOfClass:[NSArray class]] ? cfg[@"network"][@"static_dhcp_leases"] : @[];
        return [self okResponse:reqId result:@{ @"leases": leases, @"count": @(leases.count) }];
    };

    handlers[@"dhcp.static.add"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *mac = [AGParamString(params, @"mac", @"") lowercaseString];
        NSString *ip = AGParamString(params, @"ip", @"");
        NSString *name = AGParamString(params, @"name", @"");
        if (mac.length == 0 || ip.length == 0) {
            return [self errorResponse:reqId code:-32602 message:@"Required: mac and ip"];
        }
        return [self performConfigMutation:^NSDictionary *{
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
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            [self.localDnsServer applyConfig:updated];
            return [self okResponse:reqId result:@{ @"lease": entry, @"leases": filtered }];
        }];
    };

    handlers[@"dhcp.static.delete"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        NSString *mac = [AGParamString(params, @"mac", @"") lowercaseString];
        NSString *ip = AGParamString(params, @"ip", @"");
        if (mac.length == 0 && ip.length == 0) {
            return [self errorResponse:reqId code:-32602 message:@"Required: mac or ip"];
        }
        return [self performConfigMutation:^NSDictionary *{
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
            NSError *saveErr = nil;
            if (!AGConfigSave(updated, &saveErr)) {
                return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
            }
            [self.localDnsServer applyConfig:updated];
            return [self okResponse:reqId result:@{ @"leases": filtered }];
        }];
    };

    handlers[@"lan.scan"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        if (!self.lanScanner) {
            return [self errorResponse:reqId code:-32004 message:@"LAN scanner unavailable"];
        }
        NSString *iface = AGParamString(params, @"interface", nil);
        int timeoutMs = (int)AGParamIntClamped(params, @"timeout_ms", 1500, 100, 30000);
        NSError *scanErr = nil;
        NSDictionary *res = [self.lanScanner scanSubnetOnInterface:iface timeoutMs:timeoutMs error:&scanErr];
        if (!res) {
            return [self errorResponse:reqId code:-32004 message:scanErr.localizedDescription ?: @"LAN scan failed"];
        }
        return [self okResponse:reqId result:res];
    };

    handlers[@"lan.ports"] = ^NSDictionary *(id reqId, NSDictionary *params, int clientFd, BOOL *keepOpen, BOOL *handoff) {
        (void)clientFd; (void)keepOpen; (void)handoff;
        __strong typeof(self) self = weakSelf;
        if (!self) return nil;
        if (!self.lanScanner) {
            return [self errorResponse:reqId code:-32004 message:@"LAN scanner unavailable"];
        }
        NSString *host = AGParamString(params, @"host", @"");
        if (host.length == 0) {
            return [self errorResponse:reqId code:-32602 message:@"Required: host"];
        }
        NSString *portSpec = AGParamString(params, @"ports", nil);
        int timeoutMs = (int)AGParamIntClamped(params, @"timeout_ms", 800, 50, 30000);
        NSString *iface = AGParamString(params, @"interface", nil);
        NSError *scanErr = nil;
        NSDictionary *res = [self.lanScanner scanPortsOnHost:host portSpec:portSpec timeoutMs:timeoutMs iface:iface error:&scanErr];
        if (!res) {
            return [self errorResponse:reqId code:-32004 message:scanErr.localizedDescription ?: @"Port scan failed"];
        }
        return [self okResponse:reqId result:res];
    };
}

@end
