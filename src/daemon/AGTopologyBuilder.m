#import "AGTopologyBuilder.h"
#import "AGBridgeManager.h"
#import "AGCapture.h"
#import "AGConfig.h"
#import "AGDnsSnooper.h"
#import "AGEgressInspector.h"
#import "AGFailoverWatcher.h"
#import "AGHotspotController.h"
#import "AGIPv4Classifier.h"
#import "AGIpv6Gateway.h"
#import "AGLocalDnsServer.h"
#import "AGMdnsReflector.h"
#import "AGNatPmpServer.h"
#import "AGNetTools.h"
#import "AGNetworkMonitor.h"
#import "AGPfEngine.h"
#import "AGRpcServer.h"
#import "AGTelemetry.h"
#import "AGTlsSnooper.h"
#import "AGUpnpIgdServer.h"
#import "AGUsbWanWatcher.h"

@interface AGTopologyUplinkState : NSObject
@property (nonatomic, copy) NSString *uplinkMode;
@property (nonatomic, copy) NSString *resolvedUplink;
@property (nonatomic, copy) NSString *effectiveUplink;
@property (nonatomic, copy) NSString *uplinkKind;
@property (nonatomic, copy) NSString *uplinkIPv4;
@property (nonatomic, copy) NSString *fallbackIface;
@property (nonatomic, assign) BOOL uplinkUp;
@property (nonatomic, assign) BOOL failoverEnabled;
@property (nonatomic, assign) BOOL failoverTriggered;
@property (nonatomic, copy) NSDictionary *uplinkObj;
@property (nonatomic, copy) NSDictionary *fallbackObj;
@property (nonatomic, copy) NSDictionary *egressObj;
@end

@implementation AGTopologyUplinkState
@end

static NSDictionary *AGFindInterfaceByName(NSArray<NSDictionary *> *ifaces, NSString *name) {
    if (name.length == 0) return nil;
    for (NSDictionary *i in ifaces) {
        if ([i[@"name"] isEqualToString:name]) return i;
    }
    return nil;
}

static NSString *AGKindLabelZh(NSString *kind, NSString *name, NSString *ipv4) {
    if ([name isEqualToString:@"en0"] || [kind isEqualToString:@"wifi"]) return @"Wi-Fi";
    if ([kind isEqualToString:@"vpn"]) {
        return (AGClassifyIPv4Kind(ipv4) == AGIPv4KindFakeIP) ? @"代理隧道" : @"VPN 隧道";
    }
    if ([kind isEqualToString:@"usb"]) return @"USB 网卡";
    if ([kind isEqualToString:@"cellular"]) return @"蜂窝数据";
    if ([kind isEqualToString:@"bridge"]) return @"热点网桥";
    return name.length ? name : @"系统默认";
}

static NSString *AGKindLabelEn(NSString *kind, NSString *name, NSString *ipv4) {
    if ([name isEqualToString:@"en0"] || [kind isEqualToString:@"wifi"]) return @"Wi-Fi";
    if ([kind isEqualToString:@"vpn"]) {
        return (AGClassifyIPv4Kind(ipv4) == AGIPv4KindFakeIP) ? @"Proxy TUN" : @"VPN Tunnel";
    }
    if ([kind isEqualToString:@"usb"]) return @"USB Ethernet";
    if ([kind isEqualToString:@"cellular"]) return @"Cellular";
    if ([kind isEqualToString:@"bridge"]) return @"Hotspot Bridge";
    return name.length ? name : @"Native Default";
}

static AGTopologyUplinkState *AGResolveUplinkState(NSDictionary *cfg,
                                                   NSDictionary *gwStatus,
                                                   NSArray<NSDictionary *> *ifaces,
                                                   AGRpcServer *server) {
    AGTopologyUplinkState *st = [[AGTopologyUplinkState alloc] init];
    st.uplinkMode = cfg[@"uplink"][@"mode"] ?: @"auto";

    NSString *resolvedUplink = [gwStatus[@"resolved_uplink"] isKindOfClass:[NSString class]] ? gwStatus[@"resolved_uplink"] : @"";
    if (resolvedUplink.length == 0) {
        // Native cellular fallback only when pdp_ip0 is actually up and running
        NSDictionary *pdp = AGFindInterfaceByName(ifaces, @"pdp_ip0");
        if (pdp && [pdp[@"up"] boolValue] && [pdp[@"running"] boolValue]) {
            resolvedUplink = @"pdp_ip0";
        }
    }
    st.resolvedUplink = resolvedUplink;

    NSDictionary *failover = server.failoverWatcher ? ([server.failoverWatcher status] ?: @{}) : @{};
    st.failoverTriggered = [failover[@"triggered"] boolValue];
    st.failoverEnabled = [cfg[@"uplink"][@"failover_enabled"] boolValue];
    st.fallbackIface = ([failover[@"fallback_interface"] isKindOfClass:[NSString class]] && [failover[@"fallback_interface"] length])
        ? failover[@"fallback_interface"]
        : (cfg[@"uplink"][@"fallback_interface"] ?: @"pdp_ip0");

    st.effectiveUplink = (st.failoverTriggered && st.fallbackIface.length) ? st.fallbackIface : resolvedUplink;
    NSDictionary *uplinkInfo = AGFindInterfaceByName(ifaces, st.effectiveUplink);
    st.uplinkKind = uplinkInfo[@"kind"] ?: ([st.effectiveUplink hasPrefix:@"pdp_ip"] ? @"cellular" : @"other");
    st.uplinkIPv4 = uplinkInfo[@"ipv4"] ?: @"";
    NSString *uplinkIPv6 = uplinkInfo[@"ipv6"] ?: @"";
    st.uplinkUp = [uplinkInfo[@"up"] boolValue] && [uplinkInfo[@"running"] boolValue];
    NSDictionary *uplinkIPClass = AGClassifyIPv4(st.uplinkIPv4);

    // Optional cached egress (zero network I/O; strict per-interface lookup to avoid stale cross-interface flags)
    NSDictionary *cachedEgress = nil;
    if (server.egressInspector) {
        cachedEgress = [server.egressInspector cachedEgressForInterface:(st.effectiveUplink.length ? st.effectiveUplink : nil) maxAgeSec:1800];
    }
    NSDictionary *egressObj = @{};
    if (cachedEgress && [cachedEgress[@"ok"] boolValue]) {
        NSString *cc = [cachedEgress[@"country_code"] isKindOfClass:[NSString class]] ? cachedEgress[@"country_code"] : @"";
        NSString *cn = [cachedEgress[@"country"] isKindOfClass:[NSString class]] ? cachedEgress[@"country"] : @"";
        egressObj = @{
            @"public_ip": cachedEgress[@"public_ip"] ?: @"",
            @"interface": cachedEgress[@"interface"] ?: (st.effectiveUplink ?: @"default"),
            @"country": cn,
            @"country_code": AGNormalizeCountryCode(cc.length ? cc : cn),
            @"country_badge": AGCountryBadge(cc, cn),
            @"isp": cachedEgress[@"isp"] ?: @"",
            @"asn": cachedEgress[@"asn"] ?: @"",
            @"nat_type": cachedEgress[@"nat_type"] ?: @"",
            @"cached_at": cachedEgress[@"cached_at"] ?: @0,
        };
    }
    st.egressObj = egressObj;

    // Detect physical underlay interface when active uplink is a VPN/proxy tunnel
    NSString *underlayIface = @"";
    NSString *underlayKind = @"";
    if ([st.uplinkKind isEqualToString:@"vpn"]) {
        NSDictionary *en0 = AGFindInterfaceByName(ifaces, @"en0");
        if (en0 && [en0[@"up"] boolValue] && [en0[@"running"] boolValue] && [en0[@"ipv4"] length] > 0) {
            underlayIface = @"en0";
            underlayKind = @"wifi";
        } else {
            for (NSDictionary *i in ifaces) {
                if ([i[@"kind"] isEqualToString:@"usb"] && [i[@"up"] boolValue] && [i[@"running"] boolValue] && [i[@"ipv4"] length] > 0) {
                    underlayIface = i[@"name"] ?: @"";
                    underlayKind = @"usb";
                    break;
                }
            }
            if (underlayIface.length == 0) {
                NSDictionary *pdp = AGFindInterfaceByName(ifaces, @"pdp_ip0");
                if (pdp && [pdp[@"up"] boolValue] && [pdp[@"running"] boolValue] && [pdp[@"ipv4"] length] > 0) {
                    underlayIface = @"pdp_ip0";
                    underlayKind = @"cellular";
                }
            }
        }
    }

    // Default gateway for active uplink from kernel routing table
    NSString *defaultGateway = @"";
    if (st.effectiveUplink.length > 0) {
        for (NSDictionary *r in AGListRoutes()) {
            if (![r[@"interface"] isEqualToString:st.effectiveUplink]) continue;
            NSString *dst = r[@"destination"] ?: @"";
            NSInteger pfx = [r[@"prefix"] integerValue];
            NSString *gwa = r[@"gateway"] ?: @"";
            if (([dst isEqualToString:@"0.0.0.0"] || [dst isEqualToString:@"default"] || pfx == 0) && gwa.length > 0 && ![gwa hasPrefix:@"link#"]) {
                defaultGateway = gwa;
                break;
            }
        }
    }

    NSInteger uplinkPrefix = [uplinkInfo[@"ipv4_prefix"] integerValue];
    NSString *uplinkCidr = (st.uplinkIPv4.length > 0 && uplinkPrefix > 0)
        ? [NSString stringWithFormat:@"%@/%ld", st.uplinkIPv4, (long)uplinkPrefix]
        : st.uplinkIPv4;

    st.uplinkObj = @{
        @"id": @"uplink",
        @"iface": st.effectiveUplink ?: @"",
        @"kind": st.uplinkKind,
        @"underlay_iface": underlayIface,
        @"underlay_kind": underlayKind,
        @"label_zh": AGKindLabelZh(st.uplinkKind, st.effectiveUplink, st.uplinkIPv4),
        @"label_en": AGKindLabelEn(st.uplinkKind, st.effectiveUplink, st.uplinkIPv4),
        @"ipv4": st.uplinkIPv4,
        @"ipv4_prefix": @(uplinkPrefix),
        @"ipv4_cidr": uplinkCidr,
        @"ipv4_kind": uplinkIPClass[@"kind"] ?: @"invalid",
        @"ipv4_tag_zh": AGIPv4DiagnosticTag(st.uplinkIPv4, YES, YES) ?: @"",
        @"ipv4_tag_en": AGIPv4DiagnosticTag(st.uplinkIPv4, NO, YES) ?: @"",
        @"ipv6": uplinkIPv6,
        @"up": @(st.uplinkUp),
        @"mtu": uplinkInfo[@"mtu"] ?: @0,
        @"default_gateway": defaultGateway,
        @"rx_errors": uplinkInfo[@"rx_errors"] ?: @0,
        @"tx_errors": uplinkInfo[@"tx_errors"] ?: @0,
        @"multi_egress_possible": @([st.uplinkKind isEqualToString:@"vpn"]),
        @"mode": st.uplinkMode,
        @"egress": egressObj,
    };

    NSDictionary *fallbackObj = @{};
    if (st.failoverEnabled || st.failoverTriggered) {
        NSDictionary *fbInfo = AGFindInterfaceByName(ifaces, st.fallbackIface);
        NSString *fbIp = fbInfo[@"ipv4"] ?: @"";
        fallbackObj = @{
            @"enabled": @(st.failoverEnabled),
            @"triggered": @(st.failoverTriggered),
            @"iface": st.fallbackIface ?: @"",
            @"primary_iface": st.resolvedUplink ?: @"",
            @"ipv4": fbIp,
            @"up": @([fbInfo[@"up"] boolValue] && [fbInfo[@"running"] boolValue]),
            @"reason": failover[@"reason"] ?: @"",
        };
    }
    st.fallbackObj = fallbackObj;
    return st;
}

static void AGClassifyScenario(BOOL enabled,
                               BOOL hotspotActive,
                               BOOL hotspotServiceEnabled,
                               BOOL usbEngaged,
                               NSString *usbMode,
                               NSArray<NSString *> *usbBridgeMembers,
                               AGTopologyUplinkState *up,
                               NSString **outForwardMode,
                               NSString **outScenario,
                               NSString **outZh,
                               NSString **outEn) {
    NSString *forwardMode = @"nat";
    NSString *scenario = @"standby";
    NSString *scenarioZh = @"网关待机";
    NSString *scenarioEn = @"Gateway Standby";

    if (!enabled) {
        forwardMode = @"native";
        scenario = @"disabled";
        scenarioZh = @"系统原生模式";
        scenarioEn = @"Native iOS Mode";
    } else if ((usbEngaged && [usbMode isEqualToString:@"bridge"]) ||
               (hotspotActive && up.effectiveUplink.length > 0 && [usbBridgeMembers containsObject:up.effectiveUplink])) {
        forwardMode = @"l2_bridge";
        scenario = @"usb_bridge";
        scenarioZh = @"USB 二层直通桥接";
        scenarioEn = @"USB L2 Bridge";
    } else if (up.failoverTriggered) {
        forwardMode = hotspotActive ? @"nat" : @"host";
        scenario = @"failover";
        scenarioZh = @"故障转移运行中";
        scenarioEn = @"Failover Active";
    } else if (usbEngaged) {
        forwardMode = hotspotActive ? @"nat" : @"host";
        scenario = @"usb_nat";
        scenarioZh = @"USB 便携路由 NAT";
        scenarioEn = @"USB Travel Router";
    } else if (!hotspotActive) {
        forwardMode = @"host";
        scenario = @"host";
        if (hotspotServiceEnabled) {
            scenarioZh = @"热点启动中";
            scenarioEn = @"Starting Hotspot";
        } else {
            scenarioZh = [NSString stringWithFormat:@"本机网络 · %@", AGKindLabelZh(up.uplinkKind, up.effectiveUplink, up.uplinkIPv4)];
            scenarioEn = [NSString stringWithFormat:@"Host · %@", AGKindLabelEn(up.uplinkKind, up.effectiveUplink, up.uplinkIPv4)];
        }
    } else if ([up.uplinkKind isEqualToString:@"vpn"]) {
        forwardMode = @"nat";
        scenario = @"vpn_share";
        scenarioZh = (AGClassifyIPv4Kind(up.uplinkIPv4) == AGIPv4KindFakeIP) ? @"代理隧道共享" : @"VPN 隧道共享";
        scenarioEn = (AGClassifyIPv4Kind(up.uplinkIPv4) == AGIPv4KindFakeIP) ? @"Proxy Tunnel Sharing" : @"VPN Tunnel Sharing";
    } else if ([up.uplinkKind isEqualToString:@"wifi"]) {
        forwardMode = @"nat";
        scenario = @"wifi_repeat";
        scenarioZh = @"Wi-Fi 中继转发";
        scenarioEn = @"Wi-Fi Repeater";
    } else if ([up.uplinkKind isEqualToString:@"usb"]) {
        forwardMode = @"nat";
        scenario = @"usb_nat";
        scenarioZh = @"USB 出口共享";
        scenarioEn = @"USB Uplink NAT";
    } else {
        forwardMode = @"nat";
        scenario = @"cellular_nat";
        scenarioZh = @"蜂窝热点转发";
        scenarioEn = @"Cellular Hotspot";
    }

    *outForwardMode = forwardMode;
    *outScenario = scenario;
    *outZh = scenarioZh;
    *outEn = scenarioEn;
}

static void AGBuildServicesAndBranches(AGRpcServer *server,
                                       NSDictionary *cfg,
                                       NSArray<NSString *> *usbBridgeMembers,
                                       NSDictionary *localDns,
                                       NSDictionary *ipv6Gw,
                                       NSInteger dnsOverrideCount,
                                       NSArray<NSDictionary *> **outServices,
                                       NSArray<NSDictionary *> **outBranches) {
    NSMutableArray<NSDictionary *> *services = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *sideBranches = [NSMutableArray array];

    NSInteger redirectCount = server.pfEngine ? server.pfEngine.activeRedirectCount : 0;
    NSInteger portForwardCount = server.pfEngine ? server.pfEngine.activePortForwardCount : 0;
    NSDictionary *mdns = server.mdnsReflector ? ([server.mdnsReflector status] ?: @{}) : @{};
    NSDictionary *natpmp = server.natPmpServer ? ([server.natPmpServer status] ?: @{}) : @{};
    NSDictionary *upnp = server.upnpServer ? ([server.upnpServer status] ?: @{}) : @{};
    NSDictionary *subnetRouter = server.pfEngine ? ([server.pfEngine subnetRouterStatus] ?: @{}) : @{};
    NSDictionary *tlsSnoop = server.tlsSnooper ? ([server.tlsSnooper status] ?: @{}) : @{};
    BOOL captureActive = server.capture ? server.capture.active : NO;
    BOOL dnsSnoopActive = server.dnsSnooper ? server.dnsSnooper.active : NO;
    BOOL tlsSnoopActive = [tlsSnoop[@"active"] boolValue];

    if (redirectCount > 0) {
        [services addObject:@{ @"key": @"mitm", @"zh": @"MITM", @"en": @"MITM", @"count": @(redirectCount) }];
        NSArray *rules = [cfg[@"redirect"][@"rules"] isKindOfClass:[NSArray class]] ? cfg[@"redirect"][@"rules"] : @[];
        NSDictionary *enabledRule = nil;
        for (id item in rules) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *rule = (NSDictionary *)item;
            if (rule[@"enabled"] == nil || [rule[@"enabled"] boolValue]) {
                enabledRule = rule;
                break;
            }
        }
        NSString *target = enabledRule
            ? [NSString stringWithFormat:@"%@:%@", enabledRule[@"target_host"] ?: @"", enabledRule[@"target_port"] ?: @0]
            : @"";
        [sideBranches addObject:@{
            @"id": @"branch_mitm",
            @"kind": @"mitm",
            @"zh": @"透明代理重定向",
            @"en": @"MITM Redirect",
            @"detail": target,
            @"status": @"active",
        }];
    }
    if ([localDns[@"active"] boolValue]) {
        NSString *dom = [localDns[@"domain"] length] ? localDns[@"domain"] : @"lan";
        [services addObject:@{ @"key": @"local_dns", @"zh": [NSString stringWithFormat:@".%@ DNS", dom], @"en": [NSString stringWithFormat:@".%@ DNS", dom] }];
    } else if (dnsOverrideCount > 0) {
        NSString *srv = cfg[@"dns_override"][@"server"] ?: @"";
        [services addObject:@{ @"key": @"dns_override", @"zh": @"DNS 接管", @"en": @"DNS Hijack" }];
        [sideBranches addObject:@{
            @"id": @"branch_dns",
            @"kind": @"dns_override",
            @"zh": @"DNS 强制重定向",
            @"en": @"DNS Override",
            @"detail": srv,
            @"status": @"active",
        }];
    }
    if ([ipv6Gw[@"active"] boolValue]) {
        [services addObject:@{ @"key": @"ipv6", @"zh": @"IPv6 /64", @"en": @"IPv6 /64", @"detail": ipv6Gw[@"prefix"] ?: @"" }];
    }
    if ([mdns[@"active"] boolValue]) {
        [services addObject:@{ @"key": @"mdns", @"zh": @"mDNS", @"en": @"mDNS" }];
    }
    NSInteger natpmpLeases = [natpmp[@"active_leases"] integerValue];
    NSInteger upnpLeases = [upnp[@"lease_count"] integerValue];
    if ([natpmp[@"enabled"] boolValue] || [upnp[@"enabled"] boolValue] || portForwardCount > 0) {
        NSInteger totalMap = portForwardCount + natpmpLeases + upnpLeases;
        [services addObject:@{
            @"key": @"port_map",
            @"zh": totalMap > 0 ? [NSString stringWithFormat:@"端口映射 (%ld)", (long)totalMap] : @"端口映射",
            @"en": totalMap > 0 ? [NSString stringWithFormat:@"Port Map (%ld)", (long)totalMap] : @"Port Map",
            @"count": @(totalMap),
        }];
    }
    if (captureActive) {
        [services addObject:@{ @"key": @"pcap", @"zh": @"PCAP 抓包", @"en": @"PCAP" }];
    }
    if (dnsSnoopActive || tlsSnoopActive) {
        [services addObject:@{ @"key": @"snoop", @"zh": @"流量监听", @"en": @"Snooping" }];
    }
    if ([subnetRouter[@"enabled"] boolValue]) {
        NSString *inIf = [subnetRouter[@"inbound_if"] length] ? subnetRouter[@"inbound_if"] : @"utun*";
        [services addObject:@{ @"key": @"subnet_router", @"zh": @"VPN入站", @"en": @"VPN In" }];
        [sideBranches addObject:@{
            @"id": @"branch_vpn_in",
            @"kind": @"vpn_inbound",
            @"zh": @"VPN 入站子网路由",
            @"en": @"VPN Subnet Router",
            @"detail": [NSString stringWithFormat:@"%@ → LAN", inIf],
            @"iface": inIf,
            @"status": @"active",
        }];
    }
    for (NSString *usbMember in usbBridgeMembers) {
        [sideBranches addObject:@{
            @"id": [NSString stringWithFormat:@"branch_usb_%@", usbMember],
            @"kind": @"usb_l2_member",
            @"zh": @"USB 二层成员口",
            @"en": @"USB L2 Port",
            @"detail": usbMember,
            @"iface": usbMember,
            @"status": @"active",
        }];
    }

    *outServices = services;
    *outBranches = sideBranches;
}

static NSArray<NSDictionary *> *AGBuildClientsList(AGRpcServer *server,
                                                   NSDictionary *cfg,
                                                   NSDictionary<NSString *, NSString *> *macToPort,
                                                   NSInteger *outBlockedCount) {
    NSArray<NSDictionary *> *rawClients = server.telemetry ? [server.telemetry clientsWithConfig:cfg] : AGListBridgeClients();
    NSMutableArray<NSDictionary *> *clientItems = [NSMutableArray array];
    NSInteger blockedCount = 0;

    for (NSDictionary *c in rawClients) {
        BOOL blocked = [c[@"blocked"] boolValue];
        if (blocked) blockedCount++;
        NSString *ip = c[@"ip"] ?: @"";
        NSString *mac = [c[@"mac"] isKindOfClass:[NSString class]] ? [c[@"mac"] lowercaseString] : @"";
        NSString *alias = c[@"alias"] ?: @"";
        NSString *host = c[@"hostname"] ?: @"";
        NSString *vendor = c[@"vendor"] ?: @"";
        NSString *display = alias.length ? alias : (host.length ? host : (vendor.length ? vendor : ip));
        NSString *port = mac.length ? (macToPort[mac] ?: @"ap1") : @"ap1";
        NSString *linkKind = [port hasPrefix:@"en"] ? @"usb" : @"wifi";
        NSDictionary *ipClass = AGClassifyIPv4(ip);

        [clientItems addObject:@{
            @"ip": ip,
            @"mac": mac,
            @"name": display,
            @"alias": alias,
            @"hostname": host,
            @"vendor": vendor,
            @"interface": c[@"interface"] ?: @"bridge100",
            @"lease_expiry": c[@"lease_expiry"] ?: @0,
            @"blocked": @(blocked),
            @"rx_bps": c[@"rx_bps"] ?: @0,
            @"tx_bps": c[@"tx_bps"] ?: @0,
            @"rx_bytes": c[@"rx_bytes"] ?: @0,
            @"tx_bytes": c[@"tx_bytes"] ?: @0,
            @"port": port,
            @"link_kind": linkKind,
            @"ip_kind": ipClass[@"kind"] ?: @"hotspot_lan",
        }];
    }
    [clientItems sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        uint64_t spdA = [a[@"rx_bps"] unsignedLongLongValue] + [a[@"tx_bps"] unsignedLongLongValue];
        uint64_t spdB = [b[@"rx_bps"] unsignedLongLongValue] + [b[@"tx_bps"] unsignedLongLongValue];
        if (spdA != spdB) return spdA > spdB ? NSOrderedAscending : NSOrderedDescending;
        BOOL blkA = [a[@"blocked"] boolValue];
        BOOL blkB = [b[@"blocked"] boolValue];
        if (blkA != blkB) return blkA ? NSOrderedAscending : NSOrderedDescending;
        return [a[@"ip"] compare:b[@"ip"]];
    }];

    if (outBlockedCount) *outBlockedCount = blockedCount;
    return clientItems;
}

static NSArray<NSDictionary *> *AGBuildAnomalies(BOOL enabled,
                                                 NSString *hotspotStage,
                                                 AGTopologyUplinkState *up) {
    NSMutableArray<NSDictionary *> *anomalies = [NSMutableArray array];
    if (!enabled) {
        [anomalies addObject:@{
            @"code": @"disabled",
            @"severity": @"info",
            @"zh": @"AirGate 已停用，当前由 iOS 原生接管网络",
            @"en": @"AirGate is disabled; iOS manages networking natively"
        }];
        return anomalies;
    }

    if ([hotspotStage isEqualToString:@"no_forwarding"]) {
        [anomalies addObject:@{
            @"code": @"no_forwarding",
            @"severity": @"error",
            @"zh": @"bridge100 已建立但内核 IP 转发未开启，终端无法上网",
            @"en": @"bridge100 is up but kernel IP forwarding is off"
        }];
    } else if ([hotspotStage isEqualToString:@"waiting_bridge"]) {
        [anomalies addObject:@{
            @"code": @"waiting_bridge",
            @"severity": @"warn",
            @"zh": @"热点广播已开启，等待 bridge100 网桥就绪",
            @"en": @"SoftAP active, waiting for bridge100"
        }];
    }
    if (up.effectiveUplink.length > 0 && !up.uplinkUp) {
        [anomalies addObject:@{
            @"code": @"uplink_down",
            @"severity": @"error",
            @"zh": [NSString stringWithFormat:@"当前出口 %@ 未就绪或已断开", up.effectiveUplink],
            @"en": [NSString stringWithFormat:@"Active uplink %@ is down", up.effectiveUplink]
        }];
    } else if (AGClassifyIPv4Kind(up.uplinkIPv4) == AGIPv4KindLinkLocal) {
        [anomalies addObject:@{
            @"code": @"uplink_link_local",
            @"severity": @"warn",
            @"zh": [NSString stringWithFormat:@"出口 %@ 仅获取链路本地地址 (无 DHCP)", up.effectiveUplink],
            @"en": [NSString stringWithFormat:@"Uplink %@ has Link-Local IP (no DHCP)", up.effectiveUplink]
        }];
    }
    if (up.failoverTriggered) {
        [anomalies addObject:@{
            @"code": @"failover_active",
            @"severity": @"warn",
            @"zh": [NSString stringWithFormat:@"主出口异常，已自动切换至 %@", up.fallbackIface],
            @"en": [NSString stringWithFormat:@"Failover active on %@", up.fallbackIface]
        }];
    }
    return anomalies;
}

static NSDictionary *AGBuildDnsPath(NSDictionary *cfg,
                                    NSDictionary *localDns,
                                    NSInteger dnsOverrideCount,
                                    NSString *uplinkIPv4) {
    if ([localDns[@"active"] boolValue]) {
        NSString *dom = [localDns[@"domain"] length] ? localDns[@"domain"] : @"lan";
        NSString *up = [cfg[@"local_dns"][@"upstream"] length] ? cfg[@"local_dns"][@"upstream"] : @"223.5.5.5";
        return @{
            @"mode": @"local_dns",
            @"zh": [NSString stringWithFormat:@"本地 .%@ DNS → %@", dom, up],
            @"en": [NSString stringWithFormat:@"Local .%@ DNS → %@", dom, up],
        };
    }
    if (dnsOverrideCount > 0) {
        NSString *srv = cfg[@"dns_override"][@"server"] ?: @"";
        return @{
            @"mode": @"dns_override",
            @"zh": [NSString stringWithFormat:@"强制接管 → %@", srv],
            @"en": [NSString stringWithFormat:@"Hijacked → %@", srv],
        };
    }
    if (AGClassifyIPv4Kind(uplinkIPv4) == AGIPv4KindFakeIP) {
        return @{
            @"mode": @"fake_ip",
            @"zh": @"代理 Fake-IP (198.18.0.0/15)",
            @"en": @"Proxy Fake-IP (198.18.0.0/15)",
        };
    }
    NSArray *nsList = AGGetDnsInfo()[@"nameservers"];
    NSString *nsSummary = ([nsList isKindOfClass:[NSArray class]] && nsList.count > 0)
        ? [[nsList subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)2, nsList.count))] componentsJoinedByString:@", "]
        : @"";
    return @{
        @"mode": @"system",
        @"zh": nsSummary.length ? [NSString stringWithFormat:@"系统默认 (%@)", nsSummary] : @"系统默认 DNS",
        @"en": nsSummary.length ? [NSString stringWithFormat:@"System (%@)", nsSummary] : @"System Default DNS",
    };
}

static void AGBuildGraphNodesAndEdges(BOOL enabled,
                                      BOOL hotspotActive,
                                      NSString *hotspotStage,
                                      NSString *forwardMode,
                                      NSString *bridgeIPv4,
                                      AGTopologyUplinkState *up,
                                      NSDictionary *trafficObj,
                                      NSArray<NSDictionary *> *sideBranches,
                                      NSArray<NSDictionary *> *clientItems,
                                      NSArray<NSDictionary *> **outNodes,
                                      NSArray<NSDictionary *> **outEdges) {
    NSMutableArray<NSDictionary *> *nodes = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *edges = [NSMutableArray array];

    NSString *uplinkStatus = (!enabled) ? @"idle" : (up.uplinkUp ? (up.failoverTriggered ? @"warn" : @"ok") : @"error");
    [nodes addObject:@{
        @"id": @"uplink",
        @"role": @"uplink",
        @"label_zh": up.uplinkObj[@"label_zh"],
        @"label_en": up.uplinkObj[@"label_en"],
        @"iface": up.effectiveUplink ?: @"",
        @"ip": up.uplinkIPv4,
        @"ip_tag_zh": up.uplinkObj[@"ipv4_tag_zh"],
        @"ip_tag_en": up.uplinkObj[@"ipv4_tag_en"],
        @"country_badge": up.egressObj[@"country_badge"] ?: @"",
        @"status": uplinkStatus,
    }];

    NSString *gwNodeStatus = !enabled ? @"idle" : (hotspotActive ? ([hotspotStage isEqualToString:@"ready"] ? @"ok" : @"warn") : @"idle");
    [nodes addObject:@{
        @"id": @"gateway",
        @"role": @"gateway",
        @"label_zh": @"iPhone 网关",
        @"label_en": @"iPhone Gateway",
        @"iface": @"bridge100",
        @"ip": bridgeIPv4,
        @"forward_mode": forwardMode,
        @"status": gwNodeStatus,
    }];

    [edges addObject:@{
        @"from": @"uplink",
        @"to": @"gateway",
        @"kind": @"primary",
        @"label": [forwardMode isEqualToString:@"l2_bridge"] ? @"L2 Bridge" : ([forwardMode isEqualToString:@"native"] ? @"Native" : @"PF NAT"),
        @"status": (enabled && up.uplinkUp && hotspotActive) ? @"active" : (enabled ? @"standby" : @"idle"),
        @"down_bps": trafficObj[@"down_bps"],
        @"up_bps": trafficObj[@"up_bps"],
    }];

    if (up.failoverEnabled && up.fallbackIface.length > 0 && ![up.fallbackIface isEqualToString:up.effectiveUplink]) {
        [nodes addObject:@{
            @"id": @"fallback",
            @"role": @"fallback",
            @"label_zh": @"备选回落",
            @"label_en": @"Failover",
            @"iface": up.fallbackIface,
            @"ip": up.fallbackObj[@"ipv4"] ?: @"",
            @"status": [up.fallbackObj[@"up"] boolValue] ? @"idle" : @"warn",
        }];
        [edges addObject:@{
            @"from": @"fallback",
            @"to": @"gateway",
            @"kind": @"fallback",
            @"label": @"Failover",
            @"status": @"standby",
        }];
    }

    for (NSDictionary *br in sideBranches) {
        [nodes addObject:@{
            @"id": br[@"id"],
            @"role": @"branch",
            @"kind": br[@"kind"],
            @"label_zh": br[@"zh"],
            @"label_en": br[@"en"],
            @"detail": br[@"detail"] ?: @"",
            @"status": @"ok",
        }];
        [edges addObject:@{
            @"from": [br[@"kind"] isEqualToString:@"vpn_inbound"] ? br[@"id"] : @"gateway",
            @"to": [br[@"kind"] isEqualToString:@"vpn_inbound"] ? @"gateway" : br[@"id"],
            @"kind": @"service",
            @"label": br[@"detail"] ?: @"",
            @"status": @"active",
        }];
    }

    NSUInteger idx = 0;
    for (NSDictionary *c in clientItems) {
        NSString *cid = [NSString stringWithFormat:@"client_%lu", (unsigned long)idx++];
        BOOL blocked = [c[@"blocked"] boolValue];
        [nodes addObject:@{
            @"id": cid,
            @"role": @"client",
            @"label_zh": c[@"name"],
            @"label_en": c[@"name"],
            @"ip": c[@"ip"],
            @"mac": c[@"mac"],
            @"link_kind": c[@"link_kind"],
            @"status": blocked ? @"blocked" : @"ok",
        }];
        [edges addObject:@{
            @"from": @"gateway",
            @"to": cid,
            @"kind": blocked ? @"blocked" : @"client",
            @"label": [c[@"link_kind"] isEqualToString:@"usb"] ? @"USB" : @"Wi-Fi",
            @"status": blocked ? @"blocked" : @"active",
            @"down_bps": c[@"rx_bps"],
            @"up_bps": c[@"tx_bps"],
        }];
    }

    *outNodes = nodes;
    *outEdges = edges;
}

@implementation AGTopologyBuilder

+ (NSDictionary<NSString *, id> *)buildSnapshotWithServer:(AGRpcServer *)server {
    NSDictionary *cfg = AGConfigLoad();
    BOOL enabled = [cfg[@"enabled"] boolValue];

    NSDictionary *gwStatus = AGBuildGatewayStatus(cfg);
    NSArray<NSDictionary *> *ifaces = AGListInterfaces();
    NSDictionary *hsInfo = server.hotspotController ? [server.hotspotController hotspotStageInfo] : @{};
    BOOL hotspotActive = [gwStatus[@"hotspot_active"] boolValue];
    BOOL hotspotServiceEnabled = server.hotspotController ? [server.hotspotController hotspotServiceEnabled] : NO;
    NSString *hotspotStage = [hsInfo[@"stage"] isKindOfClass:[NSString class]] ? hsInfo[@"stage"] : (hotspotActive ? @"ready" : @"off");

    AGTopologyUplinkState *up = AGResolveUplinkState(cfg, gwStatus, ifaces, server);

    // Bridge & USB WAN state
    NSDictionary *bridgeInfo = server.bridgeManager ? ([server.bridgeManager bridgeInfoWithConfig:cfg] ?: @{}) : @{};
    NSDictionary *usbWan = server.usbWanWatcher ? ([server.usbWanWatcher status] ?: @{}) : @{};
    BOOL usbEngaged = [usbWan[@"engaged"] boolValue];
    NSString *usbMode = [usbWan[@"mode"] isKindOfClass:[NSString class]] ? usbWan[@"mode"] : @"nat";

    NSMutableArray<NSString *> *allBridgeMembers = [NSMutableArray array];
    NSMutableArray<NSString *> *usbBridgeMembers = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSString *> *macToPort = [NSMutableDictionary dictionary];
    if ([bridgeInfo[@"members"] isKindOfClass:[NSArray class]]) {
        for (NSDictionary *m in bridgeInfo[@"members"]) {
            if ([m[@"name"] isKindOfClass:[NSString class]] && [m[@"name"] length] > 0) {
                [allBridgeMembers addObject:m[@"name"]];
                if ([m[@"managed"] boolValue]) {
                    [usbBridgeMembers addObject:m[@"name"]];
                }
            }
        }
    }
    if ([bridgeInfo[@"mac_table"] isKindOfClass:[NSArray class]]) {
        for (NSDictionary *entry in bridgeInfo[@"mac_table"]) {
            NSString *mac = [entry[@"mac"] isKindOfClass:[NSString class]] ? [entry[@"mac"] lowercaseString] : @"";
            NSString *port = [entry[@"port"] isKindOfClass:[NSString class]] ? entry[@"port"] : @"";
            if (mac.length && port.length) {
                macToPort[mac] = port;
            }
        }
    }

    NSString *forwardMode = nil, *scenario = nil, *scenarioZh = nil, *scenarioEn = nil;
    AGClassifyScenario(enabled, hotspotActive, hotspotServiceEnabled, usbEngaged, usbMode, usbBridgeMembers, up,
                       &forwardMode, &scenario, &scenarioZh, &scenarioEn);

    NSInteger dnsOverrideCount = server.pfEngine ? server.pfEngine.activeDnsOverrideCount : 0;
    NSDictionary *localDns = server.localDnsServer ? ([server.localDnsServer status] ?: @{}) : @{};
    NSDictionary *ipv6Gw = server.ipv6Gateway ? ([server.ipv6Gateway status] ?: @{}) : @{};

    NSArray<NSDictionary *> *services = nil;
    NSArray<NSDictionary *> *sideBranches = nil;
    AGBuildServicesAndBranches(server, cfg, usbBridgeMembers, localDns, ipv6Gw, dnsOverrideCount, &services, &sideBranches);

    NSInteger blockedCount = 0;
    NSArray<NSDictionary *> *clientItems = AGBuildClientsList(server, cfg, macToPort, &blockedCount);

    NSDictionary *trafficRaw = server.telemetry ? ([server.telemetry trafficSnapshot] ?: @{}) : @{};
    BOOL telemetryOn = [cfg[@"telemetry"][@"enabled"] boolValue];
    uint64_t downBps = hotspotActive
        ? [trafficRaw[@"client_down_bps"] unsignedLongLongValue]
        : [trafficRaw[@"uplink_rx_bps"] unsignedLongLongValue];
    uint64_t upBps = hotspotActive
        ? [trafficRaw[@"client_up_bps"] unsignedLongLongValue]
        : [trafficRaw[@"uplink_tx_bps"] unsignedLongLongValue];
    NSDictionary *trafficObj = @{
        @"enabled": @(telemetryOn),
        @"scope": hotspotActive ? @"hotspot" : @"host",
        @"down_bps": @(downBps),
        @"up_bps": @(upBps),
        @"uplink_down_bps": trafficRaw[@"uplink_rx_bps"] ?: @0,
        @"uplink_up_bps": trafficRaw[@"uplink_tx_bps"] ?: @0,
        @"session_down_bytes": trafficRaw[@"session_down_bytes"] ?: @0,
        @"session_up_bytes": trafficRaw[@"session_up_bytes"] ?: @0,
    };

    NSArray<NSDictionary *> *anomalies = AGBuildAnomalies(enabled, hotspotStage, up);

    NSString *bridgeIPv4 = [gwStatus[@"bridge_ipv4"] isKindOfClass:[NSString class]] ? gwStatus[@"bridge_ipv4"] : @"";
    NSDictionary *bridgeIf = AGFindInterfaceByName(ifaces, @"bridge100");
    NSInteger bridgePrefix = [bridgeIf[@"ipv4_prefix"] integerValue];
    NSString *bridgeCidr = (bridgeIPv4.length > 0 && bridgePrefix > 0)
        ? [NSString stringWithFormat:@"%@/%ld", bridgeIPv4, (long)bridgePrefix]
        : bridgeIPv4;
    NSString *bridgeIPv6 = bridgeIf[@"ipv6"] ?: @"";
    NSString *ipv6Prefix = [ipv6Gw[@"active"] boolValue] ? (ipv6Gw[@"prefix"] ?: @"") : @"";

    NSDictionary *dnsPathObj = AGBuildDnsPath(cfg, localDns, dnsOverrideCount, up.uplinkIPv4);

    NSUInteger activePfStates = 0;
    if (server.pfEngine && server.pfEngine.available) {
        NSDictionary *pfFilter = hotspotActive
            ? @{ @"nat_only": @YES, @"limit": @500 }
            : @{ @"limit": @500 };
        NSArray *pfStates = [server.pfEngine snapshotStatesWithFilter:pfFilter error:nil];
        activePfStates = pfStates.count;
    }

    BOOL ipForwardingOn = gwStatus[@"ip_forwarding"] ? [gwStatus[@"ip_forwarding"] boolValue] : ![hotspotStage isEqualToString:@"no_forwarding"];

    NSDictionary *gatewayObj = @{
        @"id": @"gateway",
        @"bridge_if": @"bridge100",
        @"bridge_ipv4": bridgeIPv4,
        @"bridge_ipv4_prefix": @(bridgePrefix),
        @"bridge_ipv4_cidr": bridgeCidr,
        @"bridge_ipv6": ipv6Prefix.length ? ipv6Prefix : bridgeIPv6,
        @"bridge_members": allBridgeMembers,
        @"ip_forwarding": @(ipForwardingOn),
        @"dns_path": dnsPathObj,
        @"forward_mode": forwardMode,
        @"band": cfg[@"hotspot"][@"band"] ?: @"auto",
        @"max_hosts": cfg[@"hotspot"][@"max_hosts"] ?: @0,
        @"usb_bridge_members": usbBridgeMembers,
        @"active_pf_states": @(activePfStates),
        @"services": services,
        @"traffic": trafficObj,
    };

    NSArray<NSDictionary *> *nodes = nil;
    NSArray<NSDictionary *> *edges = nil;
    AGBuildGraphNodesAndEdges(enabled, hotspotActive, hotspotStage, forwardMode, bridgeIPv4, up, trafficObj, sideBranches, clientItems, &nodes, &edges);

    return @{
        @"ts": @((long long)time(NULL)),
        @"enabled": @(enabled),
        @"hotspot_active": @(hotspotActive),
        @"hotspot_service_enabled": @(hotspotServiceEnabled),
        @"hotspot_stage": hotspotStage,
        @"scenario": scenario,
        @"scenario_zh": scenarioZh,
        @"scenario_en": scenarioEn,
        @"forward_mode": forwardMode,
        @"uplink": up.uplinkObj,
        @"fallback": up.fallbackObj,
        @"gateway": gatewayObj,
        @"side_branches": sideBranches,
        @"clients": @{
            @"total": @(clientItems.count),
            @"blocked_count": @(blockedCount),
            @"items": clientItems,
        },
        @"nodes": nodes,
        @"edges": edges,
        @"anomalies": anomalies,
    };
}

@end
