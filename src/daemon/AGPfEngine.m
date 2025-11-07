#import "AGPfEngine.h"
#import "AGLog.h"
#import <dlfcn.h>
#import <netinet/in.h>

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
}

static const char *AGLoadCStrSym(void *h, const char *name) {
    const char **ptr = (const char **)dlsym(h, name);
    return ptr ? *ptr : NULL;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.pf", DISPATCH_QUEUE_SERIAL);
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

- (BOOL)applyConfig:(NSDictionary *)config error:(NSError **)error {
    if (!_available) {
        if (error) {
            *error = [NSError errorWithDomain:@"AirGatePF" code:-32003 userInfo:@{ NSLocalizedDescriptionKey: @"PacketFilter unavailable" }];
        }
        return NO;
    }

    BOOL enabled = [config[@"enabled"] boolValue];
    NSArray<NSString *> *blockedIps = enabled ? (config[@"firewall"][@"blocked_ips"] ?: @[]) : @[];
    BOOL redirectEnabled = enabled && [config[@"redirect"][@"enabled"] boolValue];
    NSArray<NSDictionary *> *redirectRules = redirectEnabled ? (config[@"redirect"][@"rules"] ?: @[]) : @[];

    // 1. Apply client block rules on bridge100
    NSUInteger blockApplied = 0;
    if (_filterUser) {
        _PFUserClearRules(_filterUser);
        if (blockedIps.count > 0 && _PFUserBeginRules(_filterUser)) {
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
            _PFUserCommitRules(_filterUser);
        }
    }
    _activeBlockCount = blockApplied;

    // 2. Apply transparent redirect rules (for dev MITM / custom DNS)
    NSUInteger rdrApplied = 0;
    if (_mapUser) {
        _PFUserClearRules(_mapUser);
        if (redirectRules.count > 0 && _PFUserBeginRules(_mapUser)) {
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
            _PFUserCommitRules(_mapUser);
        }
    }
    _activeRedirectCount = rdrApplied;

    AGLog(@"PFEngine applied: blocked=%lu redirects=%lu", (unsigned long)_activeBlockCount, (unsigned long)_activeRedirectCount);
    return YES;
}

- (void)clearAll {
    if (_filterUser && _PFUserClearRules) _PFUserClearRules(_filterUser);
    if (_mapUser && _PFUserClearRules) _PFUserClearRules(_mapUser);
    _activeBlockCount = 0;
    _activeRedirectCount = 0;
}

@end
