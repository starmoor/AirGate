#import "AGPfEngine.h"
#import "AGPfStateInspector.h"
#import "AGConfig.h"
#import "AGLog.h"
#import <arpa/inet.h>
#import <dlfcn.h>
#import <net/if.h>
#import <netinet/in.h>
#import <sys/sysctl.h>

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

static NSError *AGPfError(NSInteger code, NSString *msg) {
    return [NSError errorWithDomain:@"AirGatePF"
                               code:code
                           userInfo:@{ NSLocalizedDescriptionKey: msg ?: @"PacketFilter error" }];
}

static const char *AGLoadCStrSym(void *h, const char *name) {
    const char **ptr = (const char **)dlsym(h, name);
    return ptr ? *ptr : NULL;
}

static BOOL AGIsValidIPv4(NSString *s) {
    if (![s isKindOfClass:[NSString class]] || s.length == 0 || s.length >= INET_ADDRSTRLEN) return NO;
    const char *cstr = s.UTF8String;
    if (!cstr) return NO;
    struct in_addr addr;
    return inet_pton(AF_INET, cstr, &addr) == 1;
}

static BOOL AGIsValidCIDR(NSString *s) {
    if (![s isKindOfClass:[NSString class]] || s.length == 0) return NO;
    NSArray<NSString *> *parts = [s componentsSeparatedByString:@"/"];
    if (parts.count != 2) return NO;
    if (!AGIsValidIPv4(parts[0])) return NO;
    NSString *prefixStr = parts[1];
    if (prefixStr.length == 0 || prefixStr.length > 2) return NO;
    for (NSUInteger i = 0; i < prefixStr.length; i++) {
        unichar c = [prefixStr characterAtIndex:i];
        if (c < '0' || c > '9') return NO;
    }
    NSInteger prefix = [prefixStr integerValue];
    return prefix >= 0 && prefix <= 32;
}

static BOOL AGIsValidIfaceName(NSString *s) {
    if (![s isKindOfClass:[NSString class]] || s.length == 0 || s.length >= IFNAMSIZ) return NO;
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        BOOL ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                  (c >= '0' && c <= '9') || c == '.' || c == '_' || c == '-';
        if (!ok) return NO;
    }
    return YES;
}

static NSString *AGComputeSubnetCIDR(NSString *ipv4, int prefix) {
    if (!AGIsValidIPv4(ipv4) || prefix <= 0 || prefix > 32) return nil;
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
    dispatch_queue_t _stateQueue;
    dispatch_queue_t _callbackQueue;

    BOOL _available;
    NSUInteger _activeBlockCount;
    NSUInteger _activeRedirectCount;
    NSUInteger _activeDnsOverrideCount;
    NSUInteger _activePortForwardCount;
    NSUInteger _activeNatPmpForwardCount;
    NSUInteger _activeSubnetRouteCount;

    NSDictionary *_lastConfig;
    NSMutableDictionary<NSString *, NSArray<NSDictionary *> *> *_dynamicPortForwardsBySource;
    NSString *_activeSubnetInboundIf;
    NSArray<NSDictionary *> *_activeSubnetTargets;
    BOOL _subnetMasquerade;
    BOOL _flippedIpForwarding;
    BOOL _filterDirty;
    BOOL _mapDirty;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _stateQueue = dispatch_queue_create("com.starmoor.airgate.pf.state", DISPATCH_QUEUE_SERIAL);
        _callbackQueue = dispatch_queue_create("com.starmoor.airgate.pf.callback", DISPATCH_QUEUE_SERIAL);
        _dynamicPortForwardsBySource = [NSMutableDictionary dictionary];
        [self loadPacketFilter];
    }
    return self;
}

- (void)dealloc {
    // No other references exist during dealloc; clear rules directly without dlclose (XPC callbacks may still drain)
    [self clearAllLocked];
    if (_mapUser && _PFUserRelease) _PFUserRelease(_mapUser);
    if (_filterUser && _PFUserRelease) _PFUserRelease(_filterUser);
}

#pragma mark - Thread-Safe Property Getters

- (BOOL)available {
    __block BOOL v = NO;
    dispatch_sync(_stateQueue, ^{ v = self->_available; });
    return v;
}

- (NSUInteger)activeBlockCount {
    __block NSUInteger v = 0;
    dispatch_sync(_stateQueue, ^{ v = self->_activeBlockCount; });
    return v;
}

- (NSUInteger)activeRedirectCount {
    __block NSUInteger v = 0;
    dispatch_sync(_stateQueue, ^{ v = self->_activeRedirectCount; });
    return v;
}

- (NSUInteger)activeDnsOverrideCount {
    __block NSUInteger v = 0;
    dispatch_sync(_stateQueue, ^{ v = self->_activeDnsOverrideCount; });
    return v;
}

- (NSUInteger)activePortForwardCount {
    __block NSUInteger v = 0;
    dispatch_sync(_stateQueue, ^{ v = self->_activePortForwardCount; });
    return v;
}

- (NSUInteger)activeNatPmpForwardCount {
    __block NSUInteger v = 0;
    dispatch_sync(_stateQueue, ^{ v = self->_activeNatPmpForwardCount; });
    return v;
}

- (NSUInteger)activeSubnetRouteCount {
    __block NSUInteger v = 0;
    dispatch_sync(_stateQueue, ^{ v = self->_activeSubnetRouteCount; });
    return v;
}

#pragma mark - PacketFilter Loading & Helpers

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

    BOOL hasRequiredKeys = (_kPFInternetSharing && _kPFAction && _kPFDirection && _kPFInterface &&
                            _kPFFamily && _kPFProtocol && _kPFFrom && _kPFTo &&
                            _kPFNATRDRAddress && _kPFSubAddress && _kPFSubLowPort && _kPFSubPortOperator);

    if (_PFUserCreate && _PFUserBeginRules && _PFUserAddRule && _PFUserCommitRules && _PFUserClearRules && hasRequiredKeys) {
        if (_kPFHost_v4) _filterUser = _PFUserCreate(_kPFInternetSharing, _kPFHost_v4, _callbackQueue, NULL);
        if (_kPFShared_v4) _mapUser = _PFUserCreate(_kPFInternetSharing, _kPFShared_v4, _callbackQueue, NULL);
        // Never alias _mapUser = _filterUser; clearing map anchor would wipe filter rules.
        _available = (_filterUser != NULL || _mapUser != NULL);
        AGLog(@"PFEngine initialized: filterUser=%p mapUser=%p (type=%s)", _filterUser, _mapUser, _kPFInternetSharing);
    }
}

- (ag_xpc_object_t)buildRuleWithAction:(uint64_t)action
                             direction:(uint64_t)direction
                                 iface:(const char *)iface
                                 proto:(uint64_t)proto
                              fromAddr:(const char *)fromAddr
                                toAddr:(const char *)toAddr
                                toPort:(uint16_t)toPort
                               natAddr:(const char *)natAddr
                               natPort:(uint16_t)natPort {
    ag_xpc_object_t rule = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_uint64(rule, _kPFAction, action);
    xpc_dictionary_set_uint64(rule, _kPFDirection, direction);
    xpc_dictionary_set_string(rule, _kPFInterface, iface);
    xpc_dictionary_set_uint64(rule, _kPFFamily, AF_INET);
    if (proto != 0) {
        xpc_dictionary_set_uint64(rule, _kPFProtocol, proto);
    }
    if (fromAddr != NULL) {
        ag_xpc_object_t from = xpc_dictionary_create(NULL, NULL, 0);
        xpc_dictionary_set_string(from, _kPFSubAddress, fromAddr);
        xpc_dictionary_set_value(rule, _kPFFrom, from);
        xpc_release(from);
    }
    if (toAddr != NULL || toPort != 0) {
        ag_xpc_object_t to = xpc_dictionary_create(NULL, NULL, 0);
        if (toAddr != NULL) {
            xpc_dictionary_set_string(to, _kPFSubAddress, toAddr);
        }
        if (toPort != 0) {
            xpc_dictionary_set_uint64(to, _kPFSubLowPort, toPort);
            xpc_dictionary_set_uint64(to, _kPFSubPortOperator, AG_PF_OP_EQ);
        }
        xpc_dictionary_set_value(rule, _kPFTo, to);
        xpc_release(to);
    }
    if (natAddr != NULL || natPort != 0) {
        ag_xpc_object_t nat = xpc_dictionary_create(NULL, NULL, 0);
        if (natAddr != NULL) {
            xpc_dictionary_set_string(nat, _kPFSubAddress, natAddr);
        }
        if (natPort != 0) {
            xpc_dictionary_set_uint64(nat, _kPFSubLowPort, natPort);
        }
        xpc_dictionary_set_value(rule, _kPFNATRDRAddress, nat);
        xpc_release(nat);
    }
    return rule;
}

- (BOOL)addRule:(ag_xpc_object_t)rule toUser:(PFUserRef)user {
    uint64_t ruleId = _PFUserAddRule(user, rule, NULL);
    xpc_release(rule);
    if (ruleId == 0) {
        AGLog(@"PFEngine: PFUserAddRule failed");
        return NO;
    }
    return YES;
}

- (void)ensureIpForwardingLocked:(BOOL)wantEnabled {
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

#pragma mark - Public API

- (void)setDynamicPortForwards:(NSArray<NSDictionary *> *)forwards {
    [self setDynamicPortForwards:forwards forSource:@"natpmp"];
}

- (void)setDynamicPortForwards:(NSArray<NSDictionary *> *)forwards forSource:(NSString *)source {
    NSString *key = (source.length > 0) ? source : @"default";
    NSArray<NSDictionary *> *copied = ([forwards isKindOfClass:[NSArray class]] && forwards.count > 0) ? [forwards copy] : nil;
    dispatch_sync(_stateQueue, ^{
        if (copied) {
            self->_dynamicPortForwardsBySource[key] = copied;
        } else {
            [self->_dynamicPortForwardsBySource removeObjectForKey:key];
        }
        if (self->_lastConfig) {
            [self applyConfigLocked:self->_lastConfig error:nil];
        }
    });
}

- (NSDictionary *)subnetRouterStatus {
    __block NSDictionary *status = nil;
    dispatch_sync(_stateQueue, ^{
        NSDictionary *sr = self->_lastConfig[@"subnet_router"];
        status = @{
            @"enabled": @([sr isKindOfClass:[NSDictionary class]] && [sr[@"enabled"] boolValue]),
            @"inbound_if": self->_activeSubnetInboundIf ?: @"",
            @"configured_inbound_if": ([sr isKindOfClass:[NSDictionary class]] && sr[@"inbound_if"]) ? sr[@"inbound_if"] : @"auto",
            @"masquerade": @(self->_subnetMasquerade),
            @"active_routes": @(self->_activeSubnetRouteCount),
            @"targets": self->_activeSubnetTargets ?: @[],
            @"ip_forwarding": @(AGReadIpForwarding()),
            @"ip_forwarding_managed": @(self->_flippedIpForwarding)
        };
    });
    return status;
}

- (BOOL)applyConfig:(NSDictionary *)config error:(NSError **)error {
    __block BOOL ok = NO;
    __block NSError *localErr = nil;
    dispatch_sync(_stateQueue, ^{
        ok = [self applyConfigLocked:config error:&localErr];
    });
    if (!ok && error) *error = localErr;
    return ok;
}

- (void)clearAll {
    dispatch_sync(_stateQueue, ^{
        [self clearAllLocked];
    });
}

- (NSArray<NSDictionary *> *)snapshotStatesWithFilter:(NSDictionary *)filter error:(NSError **)error {
    return [AGPfStateInspector snapshotStatesWithFilter:filter error:error];
}

#pragma mark - Serialized Config Application

- (BOOL)applyConfigLocked:(NSDictionary *)config error:(NSError **)error {
    _lastConfig = [config copy];
    if (!_available) {
        if (error) *error = AGPfError(-32003, @"PacketFilter unavailable");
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
                        && AGIsValidIPv4(dnsOv[@"server"]);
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
    NSDictionary *sr = [config[@"subnet_router"] isKindOfClass:[NSDictionary class]] ? config[@"subnet_router"] : nil;
    BOOL srEnabled = enabled && [sr[@"enabled"] boolValue];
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
                if (AGIsValidIfaceName(name) && [name hasPrefix:@"utun"] &&
                    [info[@"up"] boolValue] && [info[@"running"] boolValue] && AGIsValidIPv4(info[@"ipv4"])) {
                    srInbound = name;
                    break;
                }
            }
        } else if (AGIsValidIfaceName(cfgIn) && if_nametoindex(cfgIn.UTF8String) != 0) {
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
                    if (AGIsValidCIDR(t)) {
                        cidr = t;
                        NSDictionary *en0 = byName[@"en0"];
                        if (en0 && AGIsValidIPv4(en0[@"ipv4"])) {
                            outIf = @"en0";
                            outIp = en0[@"ipv4"];
                        }
                    }
                } else if (AGIsValidIfaceName(t)) {
                    NSDictionary *info = byName[t];
                    if (info && AGIsValidIPv4(info[@"ipv4"])) {
                        int prefix = [info[@"ipv4_prefix"] intValue];
                        if (prefix <= 0) prefix = 24;
                        cidr = AGComputeSubnetCIDR(info[@"ipv4"], prefix);
                        outIf = t;
                        outIp = info[@"ipv4"];
                    }
                }
                if (AGIsValidCIDR(cidr) && AGIsValidIfaceName(outIf) && AGIsValidIPv4(outIp)) {
                    [resolvedSrTargets addObject:@{
                        @"target": t,
                        @"cidr": cidr,
                        @"out_if": outIf,
                        @"out_ip": outIp
                    }];
                }
            }
        }
        [self ensureIpForwardingLocked:(resolvedSrTargets.count > 0)];
    } else {
        [self ensureIpForwardingLocked:NO];
    }
    _activeSubnetInboundIf = srInbound;
    _activeSubnetTargets = [resolvedSrTargets copy];
    _subnetMasquerade = srMasquerade;

    NSError *commitErr = nil;

    // 1. Apply client block rules on bridge100 + subnet router pass rules
    NSUInteger blockApplied = 0;
    NSUInteger srApplied = 0;
    BOOL hasFilterRules = (blockedIps.count > 0 || resolvedSrTargets.count > 0);
    if (_filterUser && (hasFilterRules || _filterDirty)) {
        if (_PFUserClearRules(_filterUser)) {
            _filterDirty = NO;
        } else {
            AGLog(@"PFEngine: PFUserClearRules(filter) failed");
            if (!hasFilterRules) {
                commitErr = AGPfError(-32004, @"Failed to clear PF filter rules");
            }
        }
        if (hasFilterRules) {
            if (_PFUserBeginRules(_filterUser)) {
                for (NSString *ip in blockedIps) {
                    if (!AGIsValidIPv4(ip)) continue;
                    ag_xpc_object_t rule = [self buildRuleWithAction:AG_PF_DROP
                                                           direction:AG_PF_IN
                                                               iface:"bridge100"
                                                               proto:0
                                                            fromAddr:ip.UTF8String
                                                              toAddr:NULL
                                                              toPort:0
                                                             natAddr:NULL
                                                             natPort:0];
                    if ([self addRule:rule toUser:_filterUser]) blockApplied++;
                }

                for (NSDictionary *rt in resolvedSrTargets) {
                    NSString *cidr = rt[@"cidr"];
                    if (!AGIsValidCIDR(cidr) || !AGIsValidIfaceName(srInbound)) continue;
                    ag_xpc_object_t rule = [self buildRuleWithAction:AG_PF_PASS
                                                           direction:AG_PF_IN
                                                               iface:srInbound.UTF8String
                                                               proto:0
                                                            fromAddr:NULL
                                                              toAddr:cidr.UTF8String
                                                              toPort:0
                                                             natAddr:NULL
                                                             natPort:0];
                    if ([self addRule:rule toUser:_filterUser]) srApplied++;
                }

                if (_PFUserCommitRules(_filterUser)) {
                    _filterDirty = (blockApplied > 0 || srApplied > 0);
                } else {
                    AGLog(@"PFEngine: PFUserCommitRules(filter) failed");
                    blockApplied = 0;
                    srApplied = 0;
                    commitErr = AGPfError(-32004, @"Failed to commit PF filter rules");
                }
            } else {
                AGLog(@"PFEngine: PFUserBeginRules(filter) failed");
                commitErr = AGPfError(-32004, @"Failed to begin PF filter transaction");
            }
        }
    }
    _activeBlockCount = blockApplied;
    _activeSubnetRouteCount = srApplied;

    // 2. Apply NAT/RDR rules: transparent redirect, DNS override, static+dynamic port forwarding, subnet masquerade
    NSUInteger rdrApplied = 0;
    NSUInteger dnsApplied = 0;
    __block NSUInteger fwdApplied = 0;
    __block NSUInteger natpmpApplied = 0;
    NSUInteger srNatApplied = 0;
    BOOL hasSrNat = (srMasquerade && resolvedSrTargets.count > 0);
    BOOL hasAnyMapRules = (redirectRules.count > 0 || dnsOvEnabled || localDnsEnabled ||
                           portForwards.count > 0 || dynForwards.count > 0 || hasSrNat);

    if (!_mapUser && hasAnyMapRules) {
        AGLog(@"PFEngine: map anchor unavailable (kPFShared_v4 missing); skipping NAT/RDR rules");
    } else if (_mapUser && (hasAnyMapRules || _mapDirty)) {
        if (_PFUserClearRules(_mapUser)) {
            _mapDirty = NO;
        } else {
            AGLog(@"PFEngine: PFUserClearRules(map) failed");
            if (!hasAnyMapRules && !commitErr) {
                commitErr = AGPfError(-32004, @"Failed to clear PF map rules");
            }
        }
        if (hasAnyMapRules) {
            if (_PFUserBeginRules(_mapUser)) {
                // 2a. Transparent MITM redirect rules on bridge100
                for (NSDictionary *r in redirectRules) {
                    if (![r isKindOfClass:[NSDictionary class]]) continue;
                    NSString *targetHost = r[@"target_host"];
                    uint16_t targetPort = (uint16_t)[r[@"target_port"] unsignedShortValue];
                    if (!AGIsValidIPv4(targetHost) || targetPort == 0) continue;

                    NSString *proto = [r[@"proto"] isKindOfClass:[NSString class]] ? r[@"proto"] : @"tcp";
                    uint64_t ipProto = [proto isEqualToString:@"udp"] ? IPPROTO_UDP : IPPROTO_TCP;
                    NSString *clientIp = [r[@"client_ip"] isKindOfClass:[NSString class]] ? r[@"client_ip"] : @"";
                    if (clientIp.length > 0 && !AGIsValidIPv4(clientIp)) continue;
                    NSArray *ports = [r[@"dst_ports"] isKindOfClass:[NSArray class]] ? r[@"dst_ports"] : @[];
                    if (ports.count == 0) ports = @[@80, @443];

                    for (NSNumber *portNum in ports) {
                        uint16_t dstPort = (uint16_t)[portNum unsignedShortValue];
                        if (dstPort == 0) continue;
                        ag_xpc_object_t rule = [self buildRuleWithAction:AG_PF_RDR
                                                               direction:AG_PF_IN
                                                                   iface:"bridge100"
                                                                   proto:ipProto
                                                                fromAddr:(clientIp.length > 0 ? clientIp.UTF8String : NULL)
                                                                  toAddr:NULL
                                                                  toPort:dstPort
                                                                 natAddr:targetHost.UTF8String
                                                                 natPort:targetPort];
                        if ([self addRule:rule toUser:_mapUser]) rdrApplied++;
                    }
                }

                // 2b. Transparent DNS hijack on bridge100 (local_dns takes priority over dns_override)
                if (localDnsEnabled) {
                    NSString *targetIp = @"127.0.0.1";
                    for (NSDictionary *info in AGListInterfaces()) {
                        if ([info[@"name"] isEqualToString:@"bridge100"] && AGIsValidIPv4(info[@"ipv4"])) {
                            targetIp = info[@"ipv4"];
                            break;
                        }
                    }
                    ag_xpc_object_t rule = [self buildRuleWithAction:AG_PF_RDR
                                                           direction:AG_PF_IN
                                                               iface:"bridge100"
                                                               proto:IPPROTO_UDP
                                                            fromAddr:NULL
                                                              toAddr:NULL
                                                              toPort:53
                                                             natAddr:targetIp.UTF8String
                                                             natPort:(uint16_t)localDnsPort];
                    if ([self addRule:rule toUser:_mapUser]) dnsApplied++;
                } else if (dnsOvEnabled) {
                    NSString *dnsServer = dnsOv[@"server"];
                    uint16_t dnsPort = (uint16_t)[dnsOv[@"port"] unsignedShortValue];
                    if (dnsPort == 0) dnsPort = 53;
                    uint64_t protos[2] = { IPPROTO_UDP, IPPROTO_TCP };
                    for (int i = 0; i < 2; i++) {
                        ag_xpc_object_t rule = [self buildRuleWithAction:AG_PF_RDR
                                                               direction:AG_PF_IN
                                                                   iface:"bridge100"
                                                                   proto:protos[i]
                                                                fromAddr:NULL
                                                                  toAddr:NULL
                                                                  toPort:53
                                                                 natAddr:dnsServer.UTF8String
                                                                 natPort:dnsPort];
                        if ([self addRule:rule toUser:_mapUser]) dnsApplied++;
                    }
                }

                // 2c. Static port forwarding + dynamic NAT-PMP/PCP/UPnP port forwards
                void (^addForwardRule)(NSDictionary *, BOOL) = ^(NSDictionary *f, BOOL isDynamic) {
                    if (![f isKindOfClass:[NSDictionary class]]) return;
                    if (f[@"enabled"] && ![f[@"enabled"] boolValue]) return;
                    NSString *inIf = ([f[@"in_iface"] isKindOfClass:[NSString class]] && [f[@"in_iface"] length] > 0)
                                     ? f[@"in_iface"] : @"en0";
                    uint16_t listenPort = (uint16_t)[f[@"listen_port"] unsignedShortValue];
                    NSString *targetIp = [f[@"target_ip"] isKindOfClass:[NSString class]] ? f[@"target_ip"] : @"";
                    uint16_t targetPort = (uint16_t)[f[@"target_port"] unsignedShortValue];
                    if (!AGIsValidIfaceName(inIf) || listenPort == 0 || !AGIsValidIPv4(targetIp) || targetPort == 0) return;

                    NSString *proto = [f[@"proto"] isKindOfClass:[NSString class]] ? f[@"proto"] : @"tcp";
                    uint64_t ipProto = [proto isEqualToString:@"udp"] ? IPPROTO_UDP : IPPROTO_TCP;

                    ag_xpc_object_t rule = [self buildRuleWithAction:AG_PF_RDR
                                                           direction:AG_PF_IN
                                                               iface:inIf.UTF8String
                                                               proto:ipProto
                                                            fromAddr:NULL
                                                              toAddr:NULL
                                                              toPort:listenPort
                                                             natAddr:targetIp.UTF8String
                                                             natPort:targetPort];
                    if ([self addRule:rule toUser:self->_mapUser]) {
                        if (isDynamic) natpmpApplied++;
                        else fwdApplied++;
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
                        if (!AGIsValidIfaceName(outIf) || !AGIsValidIPv4(outIp) || !AGIsValidCIDR(cidr)) continue;

                        ag_xpc_object_t rule = [self buildRuleWithAction:AG_PF_NAT
                                                               direction:AG_PF_OUT
                                                                   iface:outIf.UTF8String
                                                                   proto:0
                                                                fromAddr:NULL
                                                                  toAddr:cidr.UTF8String
                                                                  toPort:0
                                                                 natAddr:outIp.UTF8String
                                                                 natPort:0];
                        if ([self addRule:rule toUser:_mapUser]) srNatApplied++;
                    }
                }

                if (_PFUserCommitRules(_mapUser)) {
                    _mapDirty = (rdrApplied > 0 || dnsApplied > 0 || fwdApplied > 0 || natpmpApplied > 0 || srNatApplied > 0);
                } else {
                    AGLog(@"PFEngine: PFUserCommitRules(map) failed");
                    rdrApplied = 0;
                    dnsApplied = 0;
                    fwdApplied = 0;
                    natpmpApplied = 0;
                    if (!commitErr) commitErr = AGPfError(-32004, @"Failed to commit PF map rules");
                }
            } else {
                AGLog(@"PFEngine: PFUserBeginRules(map) failed");
                if (!commitErr) commitErr = AGPfError(-32004, @"Failed to begin PF map transaction");
            }
        }
    }

    _activeRedirectCount = rdrApplied;
    _activeDnsOverrideCount = dnsApplied;
    _activePortForwardCount = fwdApplied;
    _activeNatPmpForwardCount = natpmpApplied;

    if (commitErr) {
        if (error) *error = commitErr;
        return NO;
    }

    AGLog(@"PFEngine applied: blocked=%lu redirects=%lu dns=%lu forwards=%lu natpmp=%lu subnet_routes=%lu",
          (unsigned long)_activeBlockCount, (unsigned long)_activeRedirectCount,
          (unsigned long)_activeDnsOverrideCount, (unsigned long)_activePortForwardCount,
          (unsigned long)_activeNatPmpForwardCount, (unsigned long)_activeSubnetRouteCount);
    return YES;
}

- (void)clearAllLocked {
    if (_filterUser && _PFUserClearRules && _filterDirty) {
        if (_PFUserClearRules(_filterUser)) {
            _filterDirty = NO;
        } else {
            AGLog(@"PFEngine: clearAll PFUserClearRules(filter) failed");
        }
    }
    if (_mapUser && _PFUserClearRules && _mapDirty) {
        if (_PFUserClearRules(_mapUser)) {
            _mapDirty = NO;
        } else {
            AGLog(@"PFEngine: clearAll PFUserClearRules(map) failed");
        }
    }
    [self ensureIpForwardingLocked:NO];
    _activeBlockCount = 0;
    _activeRedirectCount = 0;
    _activeDnsOverrideCount = 0;
    _activePortForwardCount = 0;
    _activeNatPmpForwardCount = 0;
    _activeSubnetRouteCount = 0;
    _activeSubnetInboundIf = nil;
    _activeSubnetTargets = nil;
}

@end
