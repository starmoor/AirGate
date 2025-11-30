#import "AGGatewayTuning.h"
#import "AGLog.h"
#import <errno.h>
#import <string.h>
#import <sys/sysctl.h>

static BOOL AGReadSysctlInt(const char *name, int *outVal) {
    int val = 0;
    size_t len = sizeof(val);
    if (sysctlbyname(name, &val, &len, NULL, 0) != 0) return NO;
    if (outVal) *outVal = val;
    return YES;
}

static BOOL AGWriteSysctlInt(const char *name, int val, NSError **error) {
    if (sysctlbyname(name, NULL, NULL, &val, sizeof(val)) != 0) {
        int e = errno;
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                         code:e
                                     userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"sysctl(%s=%d) failed: %s", name, val, strerror(e)] }];
        }
        return NO;
    }
    return YES;
}

@implementation AGGatewayTuning {
    dispatch_queue_t _queue;
    NSMutableDictionary<NSString *, NSNumber *> *_defaults;
    NSMutableSet<NSString *> *_modifiedKeys;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.gatewaytuning", DISPATCH_QUEUE_SERIAL);
        _defaults = [NSMutableDictionary dictionary];
        _modifiedKeys = [NSMutableSet set];
        dispatch_sync(_queue, ^{
            [self captureInitialDefaultsLocked];
        });
    }
    return self;
}

- (void)captureInitialDefaultsLocked {
    const char *keys[] = {
        "net.inet.ip.ttl",
        "net.link.bridge.tso_reduce_mss_forwarding",
        "net.inet.tcp.ecn_initiate_out",
        "net.inet.tcp.ecn_negotiate_in",
        "net.inet.tcp.fastopen",
        "net.inet.tcp.autorcvbufmax",
        "net.inet.tcp.autosndbufmax"
    };
    for (size_t i = 0; i < sizeof(keys) / sizeof(keys[0]); i++) {
        int v = 0;
        if (AGReadSysctlInt(keys[i], &v)) {
            _defaults[@(keys[i])] = @(v);
        }
    }
    AGLog(@"GatewayTuning captured defaults: %@", _defaults);
}

- (BOOL)applyKeyLocked:(const char *)sysctlName desired:(int)desired unsetValue:(int)unsetVal min:(int)minVal max:(int)maxVal error:(NSError **)error {
    NSNumber *defNum = _defaults[@(sysctlName)];
    int target = (desired == unsetVal) ? (defNum ? defNum.intValue : unsetVal) : desired;
    if (desired == unsetVal && !defNum) return YES;

    if (desired != unsetVal && (target < minVal || target > maxVal)) {
        if (error) {
            *error = [NSError errorWithDomain:@"AirGateTuning"
                                         code:-32602
                                     userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"%s out of range (%d..%d): %d", sysctlName, minVal, maxVal, target] }];
        }
        return NO;
    }

    NSString *key = @(sysctlName);
    int cur = 0;
    if (AGReadSysctlInt(sysctlName, &cur) && cur == target) {
        if (desired == unsetVal) [_modifiedKeys removeObject:key];
        return YES;
    }
    BOOL ok = AGWriteSysctlInt(sysctlName, target, error);
    if (ok) {
        if (desired != unsetVal) {
            [_modifiedKeys addObject:key];
        } else {
            [_modifiedKeys removeObject:key];
        }
    }
    return ok;
}

- (BOOL)applyConfig:(NSDictionary *)config error:(NSError **)error {
    __block BOOL ok = YES;
    __block NSError *firstErr = nil;
    dispatch_sync(_queue, ^{
        BOOL enabled = [config[@"enabled"] boolValue];
        if (!enabled) {
            [self restoreDefaultsLocked];
            ok = YES;
            return;
        }

        NSDictionary *gw = [config[@"gateway"] isKindOfClass:[NSDictionary class]] ? config[@"gateway"] : @{};
        int ipTtl       = gw[@"ip_ttl"] ? [gw[@"ip_ttl"] intValue] : 0;
        int mssReduce   = gw[@"bridge_mss_reduce"] ? [gw[@"bridge_mss_reduce"] intValue] : -1;
        int ecnOut      = gw[@"tcp_ecn_out"] ? [gw[@"tcp_ecn_out"] intValue] : -1;
        int ecnIn       = gw[@"tcp_ecn_in"] ? [gw[@"tcp_ecn_in"] intValue] : -1;
        int fastopen    = gw[@"tcp_fastopen"] ? [gw[@"tcp_fastopen"] intValue] : -1;
        int rcvBufMax   = gw[@"tcp_autorcvbufmax"] ? [gw[@"tcp_autorcvbufmax"] intValue] : 0;
        int sndBufMax   = gw[@"tcp_autosndbufmax"] ? [gw[@"tcp_autosndbufmax"] intValue] : 0;

        NSError *tmpErr = nil;

        if (![self applyKeyLocked:"net.inet.ip.ttl" desired:ipTtl unsetValue:0 min:1 max:255 error:&tmpErr] && !firstErr) firstErr = tmpErr;
        if (![self applyKeyLocked:"net.link.bridge.tso_reduce_mss_forwarding" desired:mssReduce unsetValue:-1 min:0 max:512 error:&tmpErr] && !firstErr) firstErr = tmpErr;
        if (![self applyKeyLocked:"net.inet.tcp.ecn_initiate_out" desired:ecnOut unsetValue:-1 min:0 max:2 error:&tmpErr] && !firstErr) firstErr = tmpErr;
        if (![self applyKeyLocked:"net.inet.tcp.ecn_negotiate_in" desired:ecnIn unsetValue:-1 min:0 max:2 error:&tmpErr] && !firstErr) firstErr = tmpErr;
        if (![self applyKeyLocked:"net.inet.tcp.fastopen" desired:fastopen unsetValue:-1 min:0 max:3 error:&tmpErr] && !firstErr) firstErr = tmpErr;
        if (![self applyKeyLocked:"net.inet.tcp.autorcvbufmax" desired:rcvBufMax unsetValue:0 min:65536 max:16777216 error:&tmpErr] && !firstErr) firstErr = tmpErr;
        if (![self applyKeyLocked:"net.inet.tcp.autosndbufmax" desired:sndBufMax unsetValue:0 min:65536 max:16777216 error:&tmpErr] && !firstErr) firstErr = tmpErr;

        if (firstErr) {
            AGLog(@"GatewayTuning apply warning: %@", firstErr.localizedDescription);
            ok = NO;
        }
    });
    if (!ok && error) *error = firstErr;
    return ok;
}

- (void)restoreDefaultsLocked {
    if (_modifiedKeys.count == 0) return;
    for (NSString *key in [_modifiedKeys copy]) {
        NSNumber *defNum = _defaults[key];
        if (!defNum) continue;
        int defVal = defNum.intValue;
        int cur = 0;
        if (AGReadSysctlInt(key.UTF8String, &cur) && cur != defVal) {
            AGWriteSysctlInt(key.UTF8String, defVal, nil);
        }
    }
    [_modifiedKeys removeAllObjects];
    AGLog(@"GatewayTuning restored modified sysctl defaults");
}

- (void)restoreDefaults {
    dispatch_sync(_queue, ^{
        [self restoreDefaultsLocked];
    });
}

- (NSDictionary *)snapshotWithConfig:(NSDictionary *)config {
    __block NSDictionary *defaultsSnap = nil;
    dispatch_sync(_queue, ^{
        defaultsSnap = [self->_defaults copy];
    });

    NSDictionary *gw = [config[@"gateway"] isKindOfClass:[NSDictionary class]] ? config[@"gateway"] : @{};

    int ipTtl = 0, mssReduce = 0, ecnOut = 0, ecnIn = 0, fastopen = 0, rcvMax = 0, sndMax = 0;
    AGReadSysctlInt("net.inet.ip.ttl", &ipTtl);
    AGReadSysctlInt("net.link.bridge.tso_reduce_mss_forwarding", &mssReduce);
    AGReadSysctlInt("net.inet.tcp.ecn_initiate_out", &ecnOut);
    AGReadSysctlInt("net.inet.tcp.ecn_negotiate_in", &ecnIn);
    AGReadSysctlInt("net.inet.tcp.fastopen", &fastopen);
    AGReadSysctlInt("net.inet.tcp.autorcvbufmax", &rcvMax);
    AGReadSysctlInt("net.inet.tcp.autosndbufmax", &sndMax);

    int ipFwd = 0, ip6Fwd = 0, cubic = 0, newreno = 0, ledbatpp = 0, rledbat = 0, maxsockbuf = 0;
    AGReadSysctlInt("net.inet.ip.forwarding", &ipFwd);
    AGReadSysctlInt("net.inet6.ip6.forwarding", &ip6Fwd);
    AGReadSysctlInt("net.inet.tcp.cubic_sockets", &cubic);
    AGReadSysctlInt("net.inet.tcp.newreno_sockets", &newreno);
    AGReadSysctlInt("net.inet.tcp.ledbat_plus_plus", &ledbatpp);
    AGReadSysctlInt("net.inet.tcp.rledbat", &rledbat);
    AGReadSysctlInt("kern.ipc.maxsockbuf", &maxsockbuf);

    return @{
        @"config": @{
            @"ip_ttl": gw[@"ip_ttl"] ?: @0,
            @"bridge_mss_reduce": gw[@"bridge_mss_reduce"] ?: @(-1),
            @"tcp_ecn_out": gw[@"tcp_ecn_out"] ?: @(-1),
            @"tcp_ecn_in": gw[@"tcp_ecn_in"] ?: @(-1),
            @"tcp_fastopen": gw[@"tcp_fastopen"] ?: @(-1),
            @"tcp_autorcvbufmax": gw[@"tcp_autorcvbufmax"] ?: @0,
            @"tcp_autosndbufmax": gw[@"tcp_autosndbufmax"] ?: @0
        },
        @"current": @{
            @"ip_ttl": @(ipTtl),
            @"bridge_mss_reduce": @(mssReduce),
            @"tcp_ecn_out": @(ecnOut),
            @"tcp_ecn_in": @(ecnIn),
            @"tcp_fastopen": @(fastopen),
            @"tcp_autorcvbufmax": @(rcvMax),
            @"tcp_autosndbufmax": @(sndMax)
        },
        @"defaults": @{
            @"ip_ttl": defaultsSnap[@"net.inet.ip.ttl"] ?: @64,
            @"bridge_mss_reduce": defaultsSnap[@"net.link.bridge.tso_reduce_mss_forwarding"] ?: @110,
            @"tcp_ecn_out": defaultsSnap[@"net.inet.tcp.ecn_initiate_out"] ?: @2,
            @"tcp_ecn_in": defaultsSnap[@"net.inet.tcp.ecn_negotiate_in"] ?: @2,
            @"tcp_fastopen": defaultsSnap[@"net.inet.tcp.fastopen"] ?: @3,
            @"tcp_autorcvbufmax": defaultsSnap[@"net.inet.tcp.autorcvbufmax"] ?: @4194304,
            @"tcp_autosndbufmax": defaultsSnap[@"net.inet.tcp.autosndbufmax"] ?: @4194304
        },
        @"stack_stats": @{
            @"ip_forwarding": @(ipFwd != 0),
            @"ip6_forwarding": @(ip6Fwd != 0),
            @"tcp_cubic_sockets": @(cubic),
            @"tcp_newreno_sockets": @(newreno),
            @"tcp_ledbat_plus_plus": @(ledbatpp != 0),
            @"tcp_rledbat": @(rledbat != 0),
            @"maxsockbuf": @(maxsockbuf)
        },
        @"pf_scrub_supported": @NO
    };
}

@end
