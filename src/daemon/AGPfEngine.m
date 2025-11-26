#import "AGPfEngine.h"
#import "AGConfig.h"
#import "AGLog.h"
#import <arpa/inet.h>
#import <dlfcn.h>
#import <fcntl.h>
#import <net/if.h>
#import <netinet/in.h>
#import <sys/ioctl.h>
#import <sys/sysctl.h>
#import <unistd.h>

// XNU 10002 (iOS 17) /dev/pf DIOCGETSTATES ABI (verified 297 bytes on arm64e)
#define AG_PF_PACKED __attribute__((__packed__))

struct ag_pf_addr {
    union {
        struct in_addr _v4addr;
        struct in6_addr _v6addr;
        uint8_t _addr8[16];
    } pfa;
};

union ag_pf_state_xport {
    uint16_t port;
    uint16_t call_id;
    uint32_t spi;
};

struct ag_pfsync_state_scrub {
    uint16_t pfss_flags;
    uint8_t pfss_ttl;
    uint8_t scrub_flag;
    uint32_t pfss_ts_mod;
} AG_PF_PACKED;

struct ag_pfsync_state_host {
    struct ag_pf_addr addr;
    union ag_pf_state_xport xport;
    uint16_t pad[2];
} AG_PF_PACKED;

struct ag_pfsync_state_peer {
    struct ag_pfsync_state_scrub scrub;
    uint32_t seqlo, seqhi, seqdiff;
    uint16_t max_win, mss;
    uint8_t state, wscale;
    uint8_t pad[6];
} AG_PF_PACKED;

struct ag_pf_hook_desc_head { void *a; void *b; };

struct ag_pfsync_state {
    uint32_t id[2];
    char ifname[IFNAMSIZ];
    struct ag_pfsync_state_host lan;
    struct ag_pfsync_state_host gwy;
    struct ag_pfsync_state_host ext_lan;
    struct ag_pfsync_state_host ext_gwy;
    struct ag_pfsync_state_peer src;
    struct ag_pfsync_state_peer dst;
    struct ag_pf_addr rt_addr;
    struct ag_pf_hook_desc_head unlink_hooks;
    uint32_t rule, anchor, nat_rule;
    uint64_t creation, expire;
    uint32_t packets[2][2];
    uint32_t bytes[2][2];
    uint32_t creatorid;
    uint16_t tag;
    sa_family_t af_lan, af_gwy;
    uint8_t proto, direction, log, allow_opts, timeout, sync_flags, updates, proto_variant, __pad;
    uint32_t flowhash;
} AG_PF_PACKED;

struct ag_pfioc_states {
    int ps_len;
    union {
        caddr_t psu_buf;
        struct ag_pfsync_state *psu_states;
    } ps_u __attribute__((aligned(8)));
};

#define AG_DIOCGETSTATES _IOWR('D', 25, struct ag_pfioc_states)

static NSString *AGFormatPfAddr(struct ag_pf_addr a, sa_family_t af) {
    char buf[INET6_ADDRSTRLEN] = {0};
    if (af == AF_INET) {
        if (inet_ntop(AF_INET, &a.pfa._v4addr, buf, sizeof(buf))) {
            return [NSString stringWithUTF8String:buf];
        }
    } else if (af == AF_INET6) {
        if (inet_ntop(AF_INET6, &a.pfa._v6addr, buf, sizeof(buf))) {
            return [NSString stringWithUTF8String:buf];
        }
    }
    return @"";
}

static NSString *AGPfProtoName(uint8_t proto) {
    switch (proto) {
        case IPPROTO_TCP: return @"tcp";
        case IPPROTO_UDP: return @"udp";
        case IPPROTO_ICMP: return @"icmp";
        case IPPROTO_ICMPV6: return @"icmp6";
        default: return [NSString stringWithFormat:@"%u", proto];
    }
}

static NSString *AGPfStateName(uint8_t proto, uint8_t srcSt, uint8_t dstSt) {
    if (proto == IPPROTO_TCP) {
        static const char *tcpNames[] = {
            "CLOSED", "LISTEN", "SYN_SENT", "SYN_RCVD", "ESTABLISHED",
            "CLOSE_WAIT", "FIN_WAIT_1", "CLOSING", "LAST_ACK", "FIN_WAIT_2", "TIME_WAIT"
        };
        uint8_t s = srcSt < 11 ? srcSt : 0;
        uint8_t d = dstSt < 11 ? dstSt : 0;
        if (s == 4 && d == 4) return @"ESTABLISHED";
        if (s == 10 || d == 10) return @"TIME_WAIT";
        return [NSString stringWithFormat:@"%s:%s", tcpNames[s], tcpNames[d]];
    }
    if (proto == IPPROTO_UDP) {
        if (srcSt >= 2 || dstSt >= 2) return @"MULTIPLE";
        if (srcSt == 1 || dstSt == 1) return @"SINGLE";
        return @"NO_TRAFFIC";
    }
    return [NSString stringWithFormat:@"%u:%u", srcSt, dstSt];
}

static uint64_t AGPfReadCounter64(const uint32_t pair[2]) {
    // XNU pf_state_counter stores high 32-bit word in pair[0], low 32-bit word in pair[1] (host order)
    return ((uint64_t)pair[0] << 32) | (uint64_t)pair[1];
}

// libSystem XPC dictionary symbols (not in public iOS SDK headers)
typedef void *ag_xpc_object_t;
extern ag_xpc_object_t xpc_dictionary_create(const char *const *keys, const ag_xpc_object_t *values, size_t count);
extern void xpc_dictionary_set_uint64(ag_xpc_object_t xdict, const char *key, uint64_t value);
extern void xpc_dictionary_set_string(ag_xpc_object_t xdict, const char *key, const char *string);
extern void xpc_dictionary_set_value(ag_xpc_object_t xdict, const char *key, ag_xpc_object_t value);
extern void xpc_release(ag_xpc_object_t object);

// PacketFilter.framework dynamic symbols (ABI matches iOS 15-17 misd usage)
typedef void *PFUserRef;
typedef void (*PFUserResponseHandler)(void *context, int error);

typedef PFUserRef (*PFUserCreate_t)(const char *type, const char *subanchor, dispatch_queue_t queue, PFUserResponseHandler handler);
typedef bool (*PFUserBeginRules_t)(PFUserRef user);
typedef uint64_t (*PFUserAddRule_t)(PFUserRef user, ag_xpc_object_t rule, void *unused);
typedef bool (*PFUserCommitRules_t)(PFUserRef user);
typedef bool (*PFUserClearRules_t)(PFUserRef user);
typedef bool (*PFUserDeleteRules_t)(PFUserRef user, uint64_t id, void *unused);
typedef void (*PFUserRelease_t)(PFUserRef user);

// PF constants (from XNU net/pfvar.h)
enum {
    AG_PF_PASS = 0,
    AG_PF_DROP = 1,
    AG_PF_NAT  = 4,
    AG_PF_RDR  = 8,
};
enum {
    AG_PF_INOUT = 0,
    AG_PF_IN    = 1,
    AG_PF_OUT   = 2,
};
enum {
    AG_PF_OP_EQ = 1,
};

@implementation AGPfEngine {
    void *_pfHandle;
    PFUserCreate_t _PFUserCreate;
    PFUserBeginRules_t _PFUserBeginRules;
    PFUserAddRule_t _PFUserAddRule;
    PFUserCommitRules_t _PFUserCommitRules;
    PFUserClearRules_t _PFUserClearRules;
    PFUserRelease_t _PFUserRelease;

    const char *_kPFInternetSharing;
    const char *_kPFHost_v4;
    const char *_kPFShared_v4;
    const char *_kPFExtFilter;
    const char *_kPFExtMap;
    const char *_kPFAction;
    const char *_kPFDirection;
    const char *_kPFInterface;
    const char *_kPFFamily;
    const char *_kPFProtocol;
    const char *_kPFFrom;
    const char *_kPFTo;
    const char *_kPFNATRDRAddress;
    const char *_kPFSubAddress;
    const char *_kPFSubLowPort;
    const char *_kPFSubPortOperator;

    PFUserRef _filterUser;
    PFUserRef _mapUser;
    dispatch_queue_t _queue;

    NSDictionary *_lastConfig;
    NSMutableDictionary<NSString *, NSArray<NSDictionary *> *> *_dynamicPortForwardsBySource;
    NSString *_activeSubnetInboundIf;
    NSArray<NSDictionary *> *_activeSubnetTargets;
    BOOL _subnetMasquerade;
    BOOL _flippedIpForwarding;
    BOOL _filterDirty;
    BOOL _mapDirty;
}

static const char *AGLoadCStrSym(void *h, const char *name) {
    const char **ptr = (const char **)dlsym(h, name);
    return ptr ? *ptr : NULL;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.pf", DISPATCH_QUEUE_SERIAL);
        _dynamicPortForwardsBySource = [NSMutableDictionary dictionary];
        [self loadPacketFilter];
    }
    return self;
}

- (void)dealloc {
    [self clearAll];
    if (_mapUser && _mapUser != _filterUser && _PFUserRelease) _PFUserRelease(_mapUser);
    if (_filterUser && _PFUserRelease) _PFUserRelease(_filterUser);
    if (_pfHandle) dlclose(_pfHandle);
}

- (void)loadPacketFilter {
    _pfHandle = dlopen("/System/Library/PrivateFrameworks/PacketFilter.framework/PacketFilter", RTLD_LAZY);
    if (!_pfHandle) {
        AGLog(@"PacketFilter.framework unavailable: %s", dlerror());
        return;
    }

    _PFUserCreate      = (PFUserCreate_t)dlsym(_pfHandle, "PFUserCreate");
    _PFUserBeginRules  = (PFUserBeginRules_t)dlsym(_pfHandle, "PFUserBeginRules");
    _PFUserAddRule     = (PFUserAddRule_t)dlsym(_pfHandle, "PFUserAddRule");
    _PFUserCommitRules = (PFUserCommitRules_t)dlsym(_pfHandle, "PFUserCommitRules");
    _PFUserClearRules  = (PFUserClearRules_t)dlsym(_pfHandle, "PFUserClearRules");
    _PFUserRelease     = (PFUserRelease_t)dlsym(_pfHandle, "PFUserRelease");

    _kPFInternetSharing = AGLoadCStrSym(_pfHandle, "kPFInternetSharing");
    _kPFHost_v4         = AGLoadCStrSym(_pfHandle, "kPFHost_v4");
    _kPFShared_v4       = AGLoadCStrSym(_pfHandle, "kPFShared_v4");
    _kPFExtFilter       = AGLoadCStrSym(_pfHandle, "kPFExtFilter");
    _kPFExtMap          = AGLoadCStrSym(_pfHandle, "kPFExtMap");
    _kPFAction          = AGLoadCStrSym(_pfHandle, "kPFAction");
    _kPFDirection       = AGLoadCStrSym(_pfHandle, "kPFDirection");
    _kPFInterface       = AGLoadCStrSym(_pfHandle, "kPFInterface");
    _kPFFamily          = AGLoadCStrSym(_pfHandle, "kPFFamily");
    _kPFProtocol        = AGLoadCStrSym(_pfHandle, "kPFProtocol");
    _kPFFrom            = AGLoadCStrSym(_pfHandle, "kPFFrom");
    _kPFTo              = AGLoadCStrSym(_pfHandle, "kPFTo");
    _kPFNATRDRAddress   = AGLoadCStrSym(_pfHandle, "kPFNATRDRAddress");
    _kPFSubAddress      = AGLoadCStrSym(_pfHandle, "kPFSubAddress");
    _kPFSubLowPort      = AGLoadCStrSym(_pfHandle, "kPFSubLowPort");
    _kPFSubPortOperator = AGLoadCStrSym(_pfHandle, "kPFSubPortOperator");

    if (_PFUserCreate && _PFUserBeginRules && _PFUserAddRule && _PFUserCommitRules && _kPFInternetSharing) {
        if (_kPFHost_v4) _filterUser = _PFUserCreate(_kPFInternetSharing, _kPFHost_v4, _queue, NULL);
        if (_kPFShared_v4) _mapUser = _PFUserCreate(_kPFInternetSharing, _kPFShared_v4, _queue, NULL);
        if (!_mapUser) _mapUser = _filterUser;
        _available = (_filterUser != NULL || _mapUser != NULL);
        AGLog(@"PFEngine initialized: filterUser=%p mapUser=%p (type=%s)", _filterUser, _mapUser, _kPFInternetSharing);
    }
}

static NSString *AGComputeSubnetCIDR(NSString *ipv4, int prefix) {
    if (ipv4.length == 0 || prefix <= 0 || prefix > 32) return nil;
    struct in_addr addr;
    if (inet_pton(AF_INET, ipv4.UTF8String, &addr) != 1) return nil;
    uint32_t host = ntohl(addr.s_addr);
    uint32_t mask = (prefix == 32) ? 0xFFFFFFFFu : (~0u << (32 - prefix));
    struct in_addr net;
    net.s_addr = htonl(host & mask);
    char buf[INET_ADDRSTRLEN] = {0};
    if (!inet_ntop(AF_INET, &net, buf, sizeof(buf))) return nil;
    return [NSString stringWithFormat:@"%s/%d", buf, prefix];
}

static BOOL AGReadIpForwarding(void) {
    int val = 0;
    size_t len = sizeof(val);
    if (sysctlbyname("net.inet.ip.forwarding", &val, &len, NULL, 0) == 0) {
        return val != 0;
    }
    return NO;
}

- (void)ensureIpForwarding:(BOOL)wantEnabled {
    if (wantEnabled) {
        if (!AGReadIpForwarding()) {
            int one = 1;
            if (sysctlbyname("net.inet.ip.forwarding", NULL, NULL, &one, sizeof(one)) == 0) {
                _flippedIpForwarding = YES;
                AGLog(@"PFEngine: enabled net.inet.ip.forwarding=1 for subnet_router");
            }
        }
    } else if (_flippedIpForwarding) {
        int zero = 0;
        sysctlbyname("net.inet.ip.forwarding", NULL, NULL, &zero, sizeof(zero));
        _flippedIpForwarding = NO;
        AGLog(@"PFEngine: restored net.inet.ip.forwarding=0");
    }
}

- (void)setDynamicPortForwards:(NSArray<NSDictionary *> *)forwards {
    [self setDynamicPortForwards:forwards forSource:@"natpmp"];
}

- (void)setDynamicPortForwards:(NSArray<NSDictionary *> *)forwards forSource:(NSString *)source {
    NSString *key = (source.length > 0) ? source : @"default";
    if ([forwards isKindOfClass:[NSArray class]] && forwards.count > 0) {
        _dynamicPortForwardsBySource[key] = [forwards copy];
    } else {
        [_dynamicPortForwardsBySource removeObjectForKey:key];
    }
    if (_lastConfig) {
        [self applyConfig:_lastConfig error:nil];
    }
}

- (NSDictionary *)subnetRouterStatus {
    NSDictionary *sr = _lastConfig[@"subnet_router"];
    return @{
        @"enabled": @([sr isKindOfClass:[NSDictionary class]] && [sr[@"enabled"] boolValue]),
        @"inbound_if": _activeSubnetInboundIf ?: @"",
        @"configured_inbound_if": ([sr isKindOfClass:[NSDictionary class]] && sr[@"inbound_if"]) ? sr[@"inbound_if"] : @"auto",
        @"masquerade": @(_subnetMasquerade),
        @"active_routes": @(_activeSubnetRouteCount),
        @"targets": _activeSubnetTargets ?: @[],
        @"ip_forwarding": @(AGReadIpForwarding()),
        @"ip_forwarding_managed": @(_flippedIpForwarding)
    };
}

- (BOOL)applyConfig:(NSDictionary *)config error:(NSError **)error {
    _lastConfig = [config copy];
    if (!_available) {
        if (error) {
            *error = [NSError errorWithDomain:@"AirGatePF" code:-32003 userInfo:@{ NSLocalizedDescriptionKey: @"PacketFilter unavailable" }];
        }
        return NO;
    }

    BOOL enabled = [config[@"enabled"] boolValue];
    if (!enabled && !_filterDirty && !_mapDirty && !_flippedIpForwarding) {
        _activeBlockCount = 0;
        _activeRedirectCount = 0;
        _activeDnsOverrideCount = 0;
        _activePortForwardCount = 0;
        _activeNatPmpForwardCount = 0;
        _activeSubnetRouteCount = 0;
        _activeSubnetInboundIf = nil;
        _activeSubnetTargets = nil;
        return YES;
    }

    NSArray<NSString *> *blockedIps = enabled ? (config[@"firewall"][@"blocked_ips"] ?: @[]) : @[];
    BOOL redirectEnabled = enabled && [config[@"redirect"][@"enabled"] boolValue];
    NSArray<NSDictionary *> *redirectRules = redirectEnabled ? (config[@"redirect"][@"rules"] ?: @[]) : @[];

    NSDictionary *dnsOv = config[@"dns_override"];
    BOOL dnsOvEnabled = enabled && [dnsOv isKindOfClass:[NSDictionary class]] && [dnsOv[@"enabled"] boolValue]
                        && [dnsOv[@"server"] isKindOfClass:[NSString class]] && [dnsOv[@"server"] length] > 0;
    NSDictionary *localDns = config[@"local_dns"];
    BOOL localDnsEnabled = enabled && [localDns isKindOfClass:[NSDictionary class]] && [localDns[@"enabled"] boolValue];
    NSInteger localDnsPort = [localDns[@"listen_port"] integerValue];
    if (localDnsPort < 1024 || localDnsPort > 65535) localDnsPort = 5354;
    NSArray<NSDictionary *> *portForwards = (enabled && [config[@"port_forwards"] isKindOfClass:[NSArray class]])
                                            ? config[@"port_forwards"] : @[];
    NSMutableArray<NSDictionary *> *dynForwards = [NSMutableArray array];
    if (enabled) {
        for (NSString *srcKey in _dynamicPortForwardsBySource) {
            NSArray<NSDictionary *> *arr = _dynamicPortForwardsBySource[srcKey];
            if (arr.count > 0) [dynForwards addObjectsFromArray:arr];
        }
    }

    // Resolve VPN inbound subnet router targets
    NSDictionary *sr = config[@"subnet_router"];
    BOOL srEnabled = enabled && [sr isKindOfClass:[NSDictionary class]] && [sr[@"enabled"] boolValue];
    BOOL srMasquerade = !sr[@"masquerade"] || [sr[@"masquerade"] boolValue];
    NSString *srInbound = nil;
    NSMutableArray<NSDictionary *> *resolvedSrTargets = [NSMutableArray array];

    if (srEnabled) {
        NSArray<NSDictionary *> *ifaces = AGListInterfaces();
        NSMutableDictionary<NSString *, NSDictionary *> *byName = [NSMutableDictionary dictionary];
        for (NSDictionary *info in ifaces) {
            if (info[@"name"]) byName[info[@"name"]] = info;
        }

        NSString *cfgIn = [sr[@"inbound_if"] isKindOfClass:[NSString class]] ? sr[@"inbound_if"] : @"auto";
        if ([cfgIn isEqualToString:@"auto"] || cfgIn.length == 0) {
            for (NSDictionary *info in ifaces) {
                NSString *name = info[@"name"];
                if ([name hasPrefix:@"utun"] && [info[@"up"] boolValue] && [info[@"running"] boolValue] && [info[@"ipv4"] length] > 0) {
                    srInbound = name;
                    break;
                }
            }
        } else if (if_nametoindex(cfgIn.UTF8String) != 0) {
            srInbound = cfgIn;
        }

        NSArray *targets = [sr[@"targets"] isKindOfClass:[NSArray class]] ? sr[@"targets"] : @[@"en0"];
        if (srInbound.length > 0) {
            for (id item in targets) {
                if (![item isKindOfClass:[NSString class]] || [item length] == 0) continue;
                NSString *t = (NSString *)item;
                NSString *cidr = nil;
                NSString *outIf = nil;
                NSString *outIp = nil;

                if ([t containsString:@"/"]) {
                    cidr = t;
                    NSDictionary *en0 = byName[@"en0"];
                    if (en0 && [en0[@"ipv4"] length] > 0) {
                        outIf = @"en0";
                        outIp = en0[@"ipv4"];
                    }
                } else {
                    NSDictionary *info = byName[t];
                    if (info && [info[@"ipv4"] length] > 0) {
                        int prefix = [info[@"ipv4_prefix"] intValue];
                        if (prefix <= 0) prefix = 24;
                        cidr = AGComputeSubnetCIDR(info[@"ipv4"], prefix);
                        outIf = t;
                        outIp = info[@"ipv4"];
                    }
                }
                if (cidr.length > 0 && outIf.length > 0) {
                    [resolvedSrTargets addObject:@{
                        @"target": t,
                        @"cidr": cidr,
                        @"out_if": outIf,
                        @"out_ip": outIp ?: @""
                    }];
                }
            }
        }
        [self ensureIpForwarding:(resolvedSrTargets.count > 0)];
    } else {
        [self ensureIpForwarding:NO];
    }
    _activeSubnetInboundIf = srInbound;
    _activeSubnetTargets = [resolvedSrTargets copy];
    _subnetMasquerade = srMasquerade;

    // 1. Apply client block rules on bridge100 + subnet router pass rules
    NSUInteger blockApplied = 0;
    NSUInteger srApplied = 0;
    BOOL hasFilterRules = (blockedIps.count > 0 || resolvedSrTargets.count > 0);
    if (_filterUser && (hasFilterRules || _filterDirty)) {
        _PFUserClearRules(_filterUser);
        _filterDirty = NO;
        if (hasFilterRules && _PFUserBeginRules(_filterUser)) {
            for (NSString *ip in blockedIps) {
                if (![ip isKindOfClass:[NSString class]] || ip.length == 0) continue;
                ag_xpc_object_t rule = xpc_dictionary_create(NULL, NULL, 0);
                xpc_dictionary_set_uint64(rule, _kPFAction, AG_PF_DROP);
                xpc_dictionary_set_uint64(rule, _kPFDirection, AG_PF_IN);
                xpc_dictionary_set_string(rule, _kPFInterface, "bridge100");
                xpc_dictionary_set_uint64(rule, _kPFFamily, AF_INET);

                ag_xpc_object_t from = xpc_dictionary_create(NULL, NULL, 0);
                xpc_dictionary_set_string(from, _kPFSubAddress, ip.UTF8String);
                xpc_dictionary_set_value(rule, _kPFFrom, from);
                xpc_release(from);

                _PFUserAddRule(_filterUser, rule, NULL);
                xpc_release(rule);
                blockApplied++;
            }

            for (NSDictionary *rt in resolvedSrTargets) {
                NSString *cidr = rt[@"cidr"];
                ag_xpc_object_t rule = xpc_dictionary_create(NULL, NULL, 0);
                xpc_dictionary_set_uint64(rule, _kPFAction, AG_PF_PASS);
                xpc_dictionary_set_uint64(rule, _kPFDirection, AG_PF_IN);
                xpc_dictionary_set_string(rule, _kPFInterface, srInbound.UTF8String);
                xpc_dictionary_set_uint64(rule, _kPFFamily, AF_INET);

                ag_xpc_object_t to = xpc_dictionary_create(NULL, NULL, 0);
                xpc_dictionary_set_string(to, _kPFSubAddress, cidr.UTF8String);
                xpc_dictionary_set_value(rule, _kPFTo, to);
                xpc_release(to);

                _PFUserAddRule(_filterUser, rule, NULL);
                xpc_release(rule);
                srApplied++;
            }
            _PFUserCommitRules(_filterUser);
            _filterDirty = (blockApplied > 0 || srApplied > 0);
        }
    }
    _activeBlockCount = blockApplied;
    _activeSubnetRouteCount = srApplied;

    // 2. Apply NAT/RDR rules: transparent redirect, DNS override, static+NAT-PMP port forwarding, and subnet router masquerade
    NSUInteger rdrApplied = 0;
    NSUInteger dnsApplied = 0;
    __block NSUInteger fwdApplied = 0;
    __block NSUInteger natpmpApplied = 0;
    BOOL hasSrNat = (srMasquerade && resolvedSrTargets.count > 0);
    BOOL hasAnyMapRules = (redirectRules.count > 0 || dnsOvEnabled || localDnsEnabled || portForwards.count > 0 || dynForwards.count > 0 || hasSrNat);
    if (_mapUser && (hasAnyMapRules || _mapDirty)) {
        _PFUserClearRules(_mapUser);
        _mapDirty = NO;
        if (hasAnyMapRules && _PFUserBeginRules(_mapUser)) {
            // 2a. Transparent MITM redirect rules on bridge100
            for (NSDictionary *r in redirectRules) {
                NSString *targetHost = r[@"target_host"];
                NSUInteger targetPort = [r[@"target_port"] unsignedIntegerValue];
                if (![targetHost isKindOfClass:[NSString class]] || targetHost.length == 0 || targetPort == 0) continue;

                NSString *proto = [r[@"proto"] isKindOfClass:[NSString class]] ? r[@"proto"] : @"tcp";
                uint64_t ipProto = [proto isEqualToString:@"udp"] ? IPPROTO_UDP : IPPROTO_TCP;
                NSString *clientIp = [r[@"client_ip"] isKindOfClass:[NSString class]] ? r[@"client_ip"] : @"";
                NSArray *ports = [r[@"dst_ports"] isKindOfClass:[NSArray class]] ? r[@"dst_ports"] : @[];
                if (ports.count == 0) ports = @[@80, @443];

                for (NSNumber *portNum in ports) {
                    uint16_t dstPort = (uint16_t)[portNum unsignedShortValue];
                    if (dstPort == 0) continue;

                    ag_xpc_object_t rule = xpc_dictionary_create(NULL, NULL, 0);
                    xpc_dictionary_set_uint64(rule, _kPFAction, AG_PF_RDR);
                    xpc_dictionary_set_uint64(rule, _kPFDirection, AG_PF_IN);
                    xpc_dictionary_set_string(rule, _kPFInterface, "bridge100");
                    xpc_dictionary_set_uint64(rule, _kPFFamily, AF_INET);
                    xpc_dictionary_set_uint64(rule, _kPFProtocol, ipProto);

                    if (clientIp.length > 0) {
                        ag_xpc_object_t from = xpc_dictionary_create(NULL, NULL, 0);
                        xpc_dictionary_set_string(from, _kPFSubAddress, clientIp.UTF8String);
                        xpc_dictionary_set_value(rule, _kPFFrom, from);
                        xpc_release(from);
                    }

                    ag_xpc_object_t to = xpc_dictionary_create(NULL, NULL, 0);
                    xpc_dictionary_set_uint64(to, _kPFSubLowPort, dstPort);
                    xpc_dictionary_set_uint64(to, _kPFSubPortOperator, AG_PF_OP_EQ);
                    xpc_dictionary_set_value(rule, _kPFTo, to);
                    xpc_release(to);

                    ag_xpc_object_t nat = xpc_dictionary_create(NULL, NULL, 0);
                    xpc_dictionary_set_string(nat, _kPFSubAddress, targetHost.UTF8String);
                    xpc_dictionary_set_uint64(nat, _kPFSubLowPort, targetPort);
                    xpc_dictionary_set_value(rule, _kPFNATRDRAddress, nat);
                    xpc_release(nat);

                    _PFUserAddRule(_mapUser, rule, NULL);
                    xpc_release(rule);
                    rdrApplied++;
                }
            }

            // 2b. Transparent DNS hijack on bridge100 (local_dns takes priority over dns_override)
            if (localDnsEnabled) {
                NSString *targetIp = @"127.0.0.1";
                for (NSDictionary *info in AGListInterfaces()) {
                    if ([info[@"name"] isEqualToString:@"bridge100"] && [info[@"ipv4"] length] > 0) {
                        targetIp = info[@"ipv4"];
                        break;
                    }
                }
                ag_xpc_object_t rule = xpc_dictionary_create(NULL, NULL, 0);
                xpc_dictionary_set_uint64(rule, _kPFAction, AG_PF_RDR);
                xpc_dictionary_set_uint64(rule, _kPFDirection, AG_PF_IN);
                xpc_dictionary_set_string(rule, _kPFInterface, "bridge100");
                xpc_dictionary_set_uint64(rule, _kPFFamily, AF_INET);
                xpc_dictionary_set_uint64(rule, _kPFProtocol, IPPROTO_UDP);

                ag_xpc_object_t to = xpc_dictionary_create(NULL, NULL, 0);
                xpc_dictionary_set_uint64(to, _kPFSubLowPort, 53);
                xpc_dictionary_set_uint64(to, _kPFSubPortOperator, AG_PF_OP_EQ);
                xpc_dictionary_set_value(rule, _kPFTo, to);
                xpc_release(to);

                ag_xpc_object_t nat = xpc_dictionary_create(NULL, NULL, 0);
                xpc_dictionary_set_string(nat, _kPFSubAddress, targetIp.UTF8String);
                xpc_dictionary_set_uint64(nat, _kPFSubLowPort, (uint64_t)localDnsPort);
                xpc_dictionary_set_value(rule, _kPFNATRDRAddress, nat);
                xpc_release(nat);

                _PFUserAddRule(_mapUser, rule, NULL);
                xpc_release(rule);
                dnsApplied++;
            } else if (dnsOvEnabled) {
                NSString *dnsServer = dnsOv[@"server"];
                uint16_t dnsPort = (uint16_t)[dnsOv[@"port"] unsignedShortValue];
                if (dnsPort == 0) dnsPort = 53;
                uint64_t protos[2] = { IPPROTO_UDP, IPPROTO_TCP };
                for (int i = 0; i < 2; i++) {
                    ag_xpc_object_t rule = xpc_dictionary_create(NULL, NULL, 0);
                    xpc_dictionary_set_uint64(rule, _kPFAction, AG_PF_RDR);
                    xpc_dictionary_set_uint64(rule, _kPFDirection, AG_PF_IN);
                    xpc_dictionary_set_string(rule, _kPFInterface, "bridge100");
                    xpc_dictionary_set_uint64(rule, _kPFFamily, AF_INET);
                    xpc_dictionary_set_uint64(rule, _kPFProtocol, protos[i]);

                    ag_xpc_object_t to = xpc_dictionary_create(NULL, NULL, 0);
                    xpc_dictionary_set_uint64(to, _kPFSubLowPort, 53);
                    xpc_dictionary_set_uint64(to, _kPFSubPortOperator, AG_PF_OP_EQ);
                    xpc_dictionary_set_value(rule, _kPFTo, to);
                    xpc_release(to);

                    ag_xpc_object_t nat = xpc_dictionary_create(NULL, NULL, 0);
                    xpc_dictionary_set_string(nat, _kPFSubAddress, dnsServer.UTF8String);
                    xpc_dictionary_set_uint64(nat, _kPFSubLowPort, dnsPort);
                    xpc_dictionary_set_value(rule, _kPFNATRDRAddress, nat);
                    xpc_release(nat);

                    _PFUserAddRule(_mapUser, rule, NULL);
                    xpc_release(rule);
                    dnsApplied++;
                }
            }

            // 2c. Static port forwarding + dynamic NAT-PMP/PCP port forwards
            void (^addForwardRule)(NSDictionary *, BOOL) = ^(NSDictionary *f, BOOL isDynamic) {
                if (![f isKindOfClass:[NSDictionary class]]) return;
                if (f[@"enabled"] && ![f[@"enabled"] boolValue]) return;
                NSString *inIf = [f[@"in_iface"] isKindOfClass:[NSString class]] && [f[@"in_iface"] length] > 0
                                 ? f[@"in_iface"] : @"en0";
                uint16_t listenPort = (uint16_t)[f[@"listen_port"] unsignedShortValue];
                NSString *targetIp = [f[@"target_ip"] isKindOfClass:[NSString class]] ? f[@"target_ip"] : @"";
                uint16_t targetPort = (uint16_t)[f[@"target_port"] unsignedShortValue];
                if (listenPort == 0 || targetIp.length == 0 || targetPort == 0) return;

                NSString *proto = [f[@"proto"] isKindOfClass:[NSString class]] ? f[@"proto"] : @"tcp";
                uint64_t ipProto = [proto isEqualToString:@"udp"] ? IPPROTO_UDP : IPPROTO_TCP;

                ag_xpc_object_t rule = xpc_dictionary_create(NULL, NULL, 0);
                xpc_dictionary_set_uint64(rule, _kPFAction, AG_PF_RDR);
                xpc_dictionary_set_uint64(rule, _kPFDirection, AG_PF_IN);
                xpc_dictionary_set_string(rule, _kPFInterface, inIf.UTF8String);
                xpc_dictionary_set_uint64(rule, _kPFFamily, AF_INET);
                xpc_dictionary_set_uint64(rule, _kPFProtocol, ipProto);

                ag_xpc_object_t to = xpc_dictionary_create(NULL, NULL, 0);
                xpc_dictionary_set_uint64(to, _kPFSubLowPort, listenPort);
                xpc_dictionary_set_uint64(to, _kPFSubPortOperator, AG_PF_OP_EQ);
                xpc_dictionary_set_value(rule, _kPFTo, to);
                xpc_release(to);

                ag_xpc_object_t nat = xpc_dictionary_create(NULL, NULL, 0);
                xpc_dictionary_set_string(nat, _kPFSubAddress, targetIp.UTF8String);
                xpc_dictionary_set_uint64(nat, _kPFSubLowPort, targetPort);
                xpc_dictionary_set_value(rule, _kPFNATRDRAddress, nat);
                xpc_release(nat);

                _PFUserAddRule(_mapUser, rule, NULL);
                xpc_release(rule);
                if (isDynamic) {
                    natpmpApplied++;
                } else {
                    fwdApplied++;
                }
            };
            for (NSDictionary *f in portForwards) addForwardRule(f, NO);
            for (NSDictionary *f in dynForwards) addForwardRule(f, YES);

            // 2d. VPN inbound subnet router source masquerade (NAT OUT on target interface)
            if (hasSrNat) {
                for (NSDictionary *rt in resolvedSrTargets) {
                    NSString *outIf = rt[@"out_if"];
                    NSString *outIp = rt[@"out_ip"];
                    NSString *cidr = rt[@"cidr"];
                    if (outIf.length == 0 || outIp.length == 0 || cidr.length == 0) continue;

                    ag_xpc_object_t rule = xpc_dictionary_create(NULL, NULL, 0);
                    xpc_dictionary_set_uint64(rule, _kPFAction, AG_PF_NAT);
                    xpc_dictionary_set_uint64(rule, _kPFDirection, AG_PF_OUT);
                    xpc_dictionary_set_string(rule, _kPFInterface, outIf.UTF8String);
                    xpc_dictionary_set_uint64(rule, _kPFFamily, AF_INET);

                    ag_xpc_object_t to = xpc_dictionary_create(NULL, NULL, 0);
                    xpc_dictionary_set_string(to, _kPFSubAddress, cidr.UTF8String);
                    xpc_dictionary_set_value(rule, _kPFTo, to);
                    xpc_release(to);

                    ag_xpc_object_t nat = xpc_dictionary_create(NULL, NULL, 0);
                    xpc_dictionary_set_string(nat, _kPFSubAddress, outIp.UTF8String);
                    xpc_dictionary_set_value(rule, _kPFNATRDRAddress, nat);
                    xpc_release(nat);

                    _PFUserAddRule(_mapUser, rule, NULL);
                    xpc_release(rule);
                }
            }

            _PFUserCommitRules(_mapUser);
            _mapDirty = (rdrApplied > 0 || dnsApplied > 0 || fwdApplied > 0 || natpmpApplied > 0 || hasSrNat);
        }
    }
    _activeRedirectCount = rdrApplied;
    _activeDnsOverrideCount = dnsApplied;
    _activePortForwardCount = fwdApplied;
    _activeNatPmpForwardCount = natpmpApplied;

    AGLog(@"PFEngine applied: blocked=%lu redirects=%lu dns=%lu forwards=%lu natpmp=%lu subnet_routes=%lu",
          (unsigned long)_activeBlockCount, (unsigned long)_activeRedirectCount,
          (unsigned long)_activeDnsOverrideCount, (unsigned long)_activePortForwardCount,
          (unsigned long)_activeNatPmpForwardCount, (unsigned long)_activeSubnetRouteCount);
    return YES;
}

- (void)clearAll {
    if (_filterUser && _PFUserClearRules && _filterDirty) _PFUserClearRules(_filterUser);
    if (_mapUser && _PFUserClearRules && _mapDirty) _PFUserClearRules(_mapUser);
    _filterDirty = NO;
    _mapDirty = NO;
    [self ensureIpForwarding:NO];
    _activeBlockCount = 0;
    _activeRedirectCount = 0;
    _activeDnsOverrideCount = 0;
    _activePortForwardCount = 0;
    _activeNatPmpForwardCount = 0;
    _activeSubnetRouteCount = 0;
    _activeSubnetInboundIf = nil;
    _activeSubnetTargets = nil;
}

- (NSArray<NSDictionary *> *)snapshotStatesWithFilter:(NSDictionary *)filter error:(NSError **)error {
    int fd = open("/dev/pf", O_RDONLY);
    if (fd < 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"AirGatePF"
                                         code:-32004
                                     userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"open(/dev/pf) failed: %s", strerror(errno)] }];
        }
        return nil;
    }

    struct ag_pfioc_states ps;
    memset(&ps, 0, sizeof(ps));
    if (ioctl(fd, AG_DIOCGETSTATES, &ps) != 0) {
        int e = errno;
        close(fd);
        if (error) {
            *error = [NSError errorWithDomain:@"AirGatePF"
                                         code:-32004
                                     userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"DIOCGETSTATES(size) failed: %s", strerror(e)] }];
        }
        return nil;
    }

    if (ps.ps_len <= 0) {
        close(fd);
        return @[];
    }

    // Add slight headroom in case new states arrive between the two ioctls
    size_t allocLen = (size_t)ps.ps_len + sizeof(struct ag_pfsync_state) * 32;
    if (allocLen > 8 * 1024 * 1024) allocLen = 8 * 1024 * 1024;
    void *buf = calloc(1, allocLen);
    if (!buf) {
        close(fd);
        if (error) {
            *error = [NSError errorWithDomain:@"AirGatePF" code:-32004 userInfo:@{ NSLocalizedDescriptionKey: @"Out of memory" }];
        }
        return nil;
    }

    ps.ps_len = (int)allocLen;
    ps.ps_u.psu_buf = (caddr_t)buf;
    if (ioctl(fd, AG_DIOCGETSTATES, &ps) != 0) {
        int e = errno;
        free(buf);
        close(fd);
        if (error) {
            *error = [NSError errorWithDomain:@"AirGatePF"
                                         code:-32004
                                     userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"DIOCGETSTATES(fetch) failed: %s", strerror(e)] }];
        }
        return nil;
    }
    close(fd);

    NSString *fIface = [filter[@"iface"] isKindOfClass:[NSString class]] ? filter[@"iface"] : @"";
    NSString *fProto = [filter[@"proto"] isKindOfClass:[NSString class]] ? [filter[@"proto"] lowercaseString] : @"";
    NSString *fIp = [filter[@"ip"] isKindOfClass:[NSString class]] ? filter[@"ip"] : @"";
    BOOL natOnly = [filter[@"nat_only"] boolValue];
    NSUInteger limit = [filter[@"limit"] unsignedIntegerValue];
    if (limit == 0 || limit > 500) limit = 200;

    size_t count = (size_t)ps.ps_len / sizeof(struct ag_pfsync_state);
    NSMutableArray<NSDictionary *> *out = [NSMutableArray arrayWithCapacity:MIN(count, limit)];

    for (size_t i = 0; i < count; i++) {
        const struct ag_pfsync_state *st = &ps.ps_u.psu_states[i];
        char ifBuf[IFNAMSIZ + 1] = {0};
        memcpy(ifBuf, st->ifname, IFNAMSIZ);
        NSString *ifname = [NSString stringWithUTF8String:ifBuf] ?: @"";
        NSString *proto = AGPfProtoName(st->proto);

        if (fIface.length > 0 && ![ifname isEqualToString:fIface]) continue;
        if (fProto.length > 0 && ![proto isEqualToString:fProto]) continue;

        NSString *lanIp = AGFormatPfAddr(st->lan.addr, st->af_lan);
        NSString *gwyIp = AGFormatPfAddr(st->gwy.addr, st->af_gwy);
        NSString *extIp = AGFormatPfAddr(st->ext_lan.addr, st->af_lan);
        uint16_t lanPort = ntohs(st->lan.xport.port);
        uint16_t gwyPort = ntohs(st->gwy.xport.port);
        uint16_t extPort = ntohs(st->ext_lan.xport.port);

        BOOL isNat = (![lanIp isEqualToString:gwyIp]) || (lanPort != gwyPort);
        if (natOnly && !isNat) continue;

        if (fIp.length > 0 &&
            ![lanIp isEqualToString:fIp] &&
            ![gwyIp isEqualToString:fIp] &&
            ![extIp isEqualToString:fIp]) {
            continue;
        }

        uint64_t pktsOut = AGPfReadCounter64(st->packets[0]);
        uint64_t pktsIn  = AGPfReadCounter64(st->packets[1]);
        uint64_t bytesOut = AGPfReadCounter64(st->bytes[0]);
        uint64_t bytesIn  = AGPfReadCounter64(st->bytes[1]);

        [out addObject:@{
            @"iface": ifname,
            @"proto": proto,
            @"family": (st->af_lan == AF_INET6) ? @"ipv6" : @"ipv4",
            @"direction": (st->direction == AG_PF_OUT) ? @"out" : @"in",
            @"src_ip": lanIp,
            @"src_port": @(lanPort),
            @"nat_ip": gwyIp,
            @"nat_port": @(gwyPort),
            @"dst_ip": extIp,
            @"dst_port": @(extPort),
            @"is_nat": @(isNat),
            @"state": AGPfStateName(st->proto, st->src.state, st->dst.state),
            @"packets_out": @(pktsOut),
            @"packets_in": @(pktsIn),
            @"bytes_out": @(bytesOut),
            @"bytes_in": @(bytesIn),
            @"total_bytes": @(bytesOut + bytesIn),
            @"expire": @(st->expire)
        }];
    }
    free(buf);

    // Sort by NAT first, then total bytes descending
    [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        BOOL na = [a[@"is_nat"] boolValue], nb = [b[@"is_nat"] boolValue];
        if (na != nb) return na ? NSOrderedAscending : NSOrderedDescending;
        uint64_t ba = [a[@"total_bytes"] unsignedLongLongValue];
        uint64_t bb = [b[@"total_bytes"] unsignedLongLongValue];
        if (ba != bb) return (ba > bb) ? NSOrderedAscending : NSOrderedDescending;
        return [a[@"src_ip"] compare:b[@"src_ip"]];
    }];

    if (out.count > limit) {
        return [out subarrayWithRange:NSMakeRange(0, limit)];
    }
    return out;
}

@end
