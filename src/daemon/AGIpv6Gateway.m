#define __APPLE_USE_RFC_3542 1

#import "AGIpv6Gateway.h"
#import "AGConfig.h"
#import "AGLog.h"
#import "AGRouteCompat.h"
#import <arpa/inet.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <net/if_dl.h>
#import <notify.h>
#import <netinet/icmp6.h>
#import <netinet/in.h>
#ifndef IPV6_PKTINFO
#define IPV6_PKTINFO 46
#endif
#ifndef IPV6_RECVPKTINFO
#define IPV6_RECVPKTINFO 61
#endif
#ifndef IPV6_HOPLIMIT
#define IPV6_HOPLIMIT 47
#endif
#ifndef IPV6_RECVHOPLIMIT
#define IPV6_RECVHOPLIMIT 37
#endif
#import <stdatomic.h>
#import <sys/socket.h>
#import <sys/sysctl.h>
#import <time.h>
#import <unistd.h>

static const NSTimeInterval kAGLanClientTtlSec = 1800.0;
static const NSUInteger kAGMaxTrackedLanClients = 256;

static NSTimeInterval AGIpv6MonotonicSec(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (NSTimeInterval)ts.tv_sec + (NSTimeInterval)ts.tv_nsec / 1e9;
}

static int AGReadIp6Forwarding(void) {
    int val = 0;
    size_t len = sizeof(val);
    if (sysctlbyname("net.inet6.ip6.forwarding", &val, &len, NULL, 0) != 0) return -1;
    return val;
}

static BOOL AGWriteIp6Forwarding(int val) {
    return sysctlbyname("net.inet6.ip6.forwarding", NULL, NULL, &val, sizeof(val)) == 0;
}

static BOOL AGIsGlobalOrUlaV6(const struct in6_addr *addr) {
    if (IN6_IS_ADDR_UNSPECIFIED(addr) || IN6_IS_ADDR_LOOPBACK(addr) ||
        IN6_IS_ADDR_LINKLOCAL(addr) || IN6_IS_ADDR_MULTICAST(addr)) {
        return NO;
    }
    uint8_t b0 = addr->s6_addr[0];
    return ((b0 & 0xE0) == 0x20) || ((b0 & 0xFE) == 0xFC); // 2000::/3 or fc00::/7
}

static void AGSolicitedNodeGroup(const struct in6_addr *addr, struct in6_addr *outGroup) {
    memset(outGroup, 0, sizeof(*outGroup));
    outGroup->s6_addr[0] = 0xFF;
    outGroup->s6_addr[1] = 0x02;
    outGroup->s6_addr[11] = 0x01;
    outGroup->s6_addr[12] = 0xFF;
    outGroup->s6_addr[13] = addr->s6_addr[13];
    outGroup->s6_addr[14] = addr->s6_addr[14];
    outGroup->s6_addr[15] = addr->s6_addr[15];
}

static BOOL AGGetInterfaceMac(NSString *ifName, uint8_t outMac[6]) {
    struct ifaddrs *ifap = NULL;
    if (getifaddrs(&ifap) != 0) return NO;
    BOOL found = NO;
    for (struct ifaddrs *ifa = ifap; ifa != NULL; ifa = ifa->ifa_next) {
        if (!ifa->ifa_name || !ifa->ifa_addr || ifa->ifa_addr->sa_family != AF_LINK) continue;
        if (strcmp(ifa->ifa_name, ifName.UTF8String) != 0) continue;
        struct sockaddr_dl *sdl = (struct sockaddr_dl *)ifa->ifa_addr;
        if (sdl->sdl_alen == 6) {
            memcpy(outMac, LLADDR(sdl), 6);
            found = YES;
            break;
        }
    }
    freeifaddrs(ifap);
    return found;
}

static BOOL AGFindGlobalV6OnInterface(NSString *ifName, struct in6_addr *outAddr) {
    struct ifaddrs *ifap = NULL;
    if (getifaddrs(&ifap) != 0) return NO;
    BOOL found = NO;
    for (struct ifaddrs *ifa = ifap; ifa != NULL; ifa = ifa->ifa_next) {
        if (!ifa->ifa_name || !ifa->ifa_addr || ifa->ifa_addr->sa_family != AF_INET6) continue;
        if (!(ifa->ifa_flags & IFF_UP) || !(ifa->ifa_flags & IFF_RUNNING)) continue;
        if (strcmp(ifa->ifa_name, ifName.UTF8String) != 0) continue;
        struct sockaddr_in6 *sin6 = (struct sockaddr_in6 *)ifa->ifa_addr;
        if (AGIsGlobalOrUlaV6(&sin6->sin6_addr)) {
            *outAddr = sin6->sin6_addr;
            found = YES;
            break;
        }
    }
    freeifaddrs(ifap);
    return found;
}

@implementation AGIpv6Gateway {
    dispatch_queue_t _queue;
    int _sockFd;
    dispatch_source_t _readSource;
    dispatch_source_t _raTimer;
    int _netChangeToken;

    _Atomic(BOOL) _enabled;
    _Atomic(BOOL) _active;
    NSDictionary *_lastConfig;
    NSString *_configuredUpstream;

    NSString *_wanIf;
    NSString *_lanIf;
    unsigned int _wanIndex;
    unsigned int _lanIndex;
    struct in6_addr _wanAddr;
    uint8_t _prefix[8];
    BOOL _hasPrefix;
    uint8_t _wanMac[6];
    BOOL _hasWanMac;
    uint8_t _lanMac[6];
    BOOL _hasLanMac;

    // Tracked LAN client global/ULA IPv6 addresses (16-byte NSData -> monotonic last-seen sec)
    NSMutableDictionary<NSData *, NSNumber *> *_lanClients;
    // Solicited-node multicast groups (16-byte NSData) joined on _wanIndex
    NSMutableSet<NSData *> *_joinedSolNodeGroups;

    BOOL _savedIp6Fwd;
    int _origIp6Fwd;
    BOOL _flippedIp6Fwd;

    uint64_t _raSent;
    uint64_t _ndpProxied;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.ipv6gw", DISPATCH_QUEUE_SERIAL);
        _sockFd = -1;
        _netChangeToken = NOTIFY_TOKEN_INVALID;
        atomic_init(&_enabled, NO);
        atomic_init(&_active, NO);
        _configuredUpstream = @"auto";
        _lanClients = [NSMutableDictionary dictionary];
        _joinedSolNodeGroups = [NSMutableSet set];
    }
    return self;
}

- (void)dealloc {
    if (_netChangeToken != NOTIFY_TOKEN_INVALID) {
        notify_cancel(_netChangeToken);
        _netChangeToken = NOTIFY_TOKEN_INVALID;
    }
    if (_raTimer) {
        dispatch_source_cancel(_raTimer);
        _raTimer = nil;
    }
    if (_readSource) {
        dispatch_source_cancel(_readSource);
        _readSource = nil;
    } else if (_sockFd >= 0) {
        close(_sockFd);
    }
    _sockFd = -1;
    atomic_store(&_active, NO);
    if (_flippedIp6Fwd) {
        AGWriteIp6Forwarding(_origIp6Fwd);
        _flippedIp6Fwd = NO;
    }
}

- (BOOL)enabled { return atomic_load(&_enabled); }
- (BOOL)active { return atomic_load(&_active); }

- (NSString *)prefixStringLocked {
    if (!_hasPrefix) return @"";
    struct in6_addr p = {{{0}}};
    memcpy(p.s6_addr, _prefix, 8);
    char buf[INET6_ADDRSTRLEN] = {0};
    if (!inet_ntop(AF_INET6, &p, buf, sizeof(buf))) return @"";
    return [NSString stringWithFormat:@"%s/64", buf];
}

- (NSDictionary *)status {
    __block NSDictionary *st = nil;
    dispatch_sync(_queue, ^{
        st = @{
            @"enabled": @(atomic_load(&self->_enabled)),
            @"active": @(atomic_load(&self->_active)),
            @"configured_upstream_if": self->_configuredUpstream ?: @"auto",
            @"upstream_if": self->_wanIf ?: @"",
            @"lan_if": self->_lanIf ?: @"",
            @"prefix": [self prefixStringLocked],
            @"ip6_forwarding": @(AGReadIp6Forwarding()),
            @"ip6_forwarding_managed": @(self->_flippedIp6Fwd),
            @"ra_sent": @(self->_raSent),
            @"ndp_proxied": @(self->_ndpProxied)
        };
    });
    return st;
}

- (void)ensureIp6ForwardingLocked:(BOOL)enable {
    if (enable) {
        int cur = AGReadIp6Forwarding();
        if (!_savedIp6Fwd && cur >= 0) {
            _origIp6Fwd = cur;
            _savedIp6Fwd = YES;
        }
        if (cur == 0 && AGWriteIp6Forwarding(1)) {
            _flippedIp6Fwd = YES;
            AGLog(@"IPv6Gateway: enabled net.inet6.ip6.forwarding=1");
        }
    } else if (_flippedIp6Fwd) {
        AGWriteIp6Forwarding(_origIp6Fwd);
        _flippedIp6Fwd = NO;
        AGLog(@"IPv6Gateway: restored net.inet6.ip6.forwarding=%d", _origIp6Fwd);
    }
}

- (void)registerBridgeWatcherLocked {
    if (_netChangeToken != NOTIFY_TOKEN_INVALID) return;
    __weak typeof(self) weakSelf = self;
    notify_register_dispatch("com.apple.system.config.network_change", &_netChangeToken, _queue, ^(int token) {
        (void)token;
        [weakSelf reconcileLocked];
    });
}

- (void)unregisterBridgeWatcherLocked {
    if (_netChangeToken != NOTIFY_TOKEN_INVALID) {
        notify_cancel(_netChangeToken);
        _netChangeToken = NOTIFY_TOKEN_INVALID;
    }
}

- (void)applyConfig:(NSDictionary *)config {
    dispatch_async(_queue, ^{
        self->_lastConfig = [config copy];
        BOOL globalOn = [config[@"enabled"] boolValue];
        NSDictionary *v6 = [config[@"ipv6_gateway"] isKindOfClass:[NSDictionary class]] ? config[@"ipv6_gateway"] : @{};
        BOOL on = globalOn && [v6[@"enabled"] boolValue];
        NSString *up = [v6[@"upstream_if"] isKindOfClass:[NSString class]] ? v6[@"upstream_if"] : @"auto";
        if (up.length == 0) up = @"auto";

        atomic_store(&self->_enabled, on);
        self->_configuredUpstream = [up copy];

        if (!on) {
            [self stopLocked];
            return;
        }
        [self registerBridgeWatcherLocked];
        [self reconcileLocked];
    });
}

- (void)stop {
    dispatch_sync(_queue, ^{
        atomic_store(&self->_enabled, NO);
        [self stopLocked];
    });
}

- (void)ensureTimerLocked {
    if (_raTimer || !_hasPrefix || _sockFd < 0) return;
    __weak typeof(self) weakSelf = self;
    _raTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_timer(_raTimer,
                              dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC),
                              30 * NSEC_PER_SEC,
                              2 * NSEC_PER_SEC);
    dispatch_source_set_event_handler(_raTimer, ^{
        [weakSelf reconcileLocked];
        [weakSelf harvestKernelLanNeighborsLocked];
        [weakSelf pruneLanClientsLocked];
        if (weakSelf && weakSelf.active) {
            [weakSelf sendRouterAdvertisementWithLifetime:1800];
        }
    });
    dispatch_resume(_raTimer);
}

- (void)stopTimerLocked {
    if (_raTimer) {
        dispatch_source_cancel(_raTimer);
        _raTimer = nil;
    }
}

- (void)closeSocketLocked {
    if (_readSource) {
        dispatch_source_cancel(_readSource);
        _readSource = nil;
    } else if (_sockFd >= 0) {
        close(_sockFd);
    }
    _sockFd = -1;
    atomic_store(&_active, NO);
}

- (void)clearLanClientsLockedForWanIndex:(unsigned int)wanIdx {
    if (_sockFd >= 0 && wanIdx > 0) {
        for (NSData *grpKey in _joinedSolNodeGroups) {
            struct ipv6_mreq mreq;
            memset(&mreq, 0, sizeof(mreq));
            memcpy(&mreq.ipv6mr_multiaddr, grpKey.bytes, sizeof(struct in6_addr));
            mreq.ipv6mr_interface = wanIdx;
            setsockopt(_sockFd, IPPROTO_IPV6, IPV6_LEAVE_GROUP, &mreq, sizeof(mreq));
        }
    }
    [_joinedSolNodeGroups removeAllObjects];
    [_lanClients removeAllObjects];
}

- (void)leaveUnusedSolNodeGroupsLocked {
    NSMutableSet<NSData *> *stillNeeded = [NSMutableSet set];
    for (NSData *key in _lanClients) {
        struct in6_addr addr;
        memcpy(&addr, key.bytes, sizeof(addr));
        struct in6_addr solNode;
        AGSolicitedNodeGroup(&addr, &solNode);
        [stillNeeded addObject:[NSData dataWithBytes:&solNode length:sizeof(solNode)]];
    }
    NSMutableSet<NSData *> *toLeave = [_joinedSolNodeGroups mutableCopy];
    [toLeave minusSet:stillNeeded];
    for (NSData *grpKey in toLeave) {
        if (_sockFd >= 0 && _wanIndex > 0) {
            struct ipv6_mreq mreq;
            memset(&mreq, 0, sizeof(mreq));
            memcpy(&mreq.ipv6mr_multiaddr, grpKey.bytes, sizeof(struct in6_addr));
            mreq.ipv6mr_interface = _wanIndex;
            setsockopt(_sockFd, IPPROTO_IPV6, IPV6_LEAVE_GROUP, &mreq, sizeof(mreq));
        }
        [_joinedSolNodeGroups removeObject:grpKey];
    }
}

- (void)pruneLanClientsLocked {
    if (_lanClients.count == 0) return;
    NSTimeInterval now = AGIpv6MonotonicSec();
    NSMutableArray<NSData *> *expired = [NSMutableArray array];
    for (NSData *key in _lanClients) {
        if ((now - _lanClients[key].doubleValue) > kAGLanClientTtlSec) {
            [expired addObject:key];
        }
    }
    if (expired.count == 0) return;
    [_lanClients removeObjectsForKeys:expired];
    [self leaveUnusedSolNodeGroupsLocked];
}

- (void)harvestKernelLanNeighborsLocked {
    if (!_hasPrefix || _lanIndex == 0) return;
    int mib[6] = { CTL_NET, PF_ROUTE, 0, AF_INET6, NET_RT_FLAGS, RTF_LLINFO };
    size_t needed = 0;
    if (sysctl(mib, 6, NULL, &needed, NULL, 0) != 0 || needed == 0) return;
    size_t allocLen = needed + needed / 4 + 4096;
    uint8_t *buf = malloc(allocLen);
    if (!buf) return;
    size_t actual = allocLen;
    if (sysctl(mib, 6, buf, &actual, NULL, 0) != 0) {
        free(buf);
        return;
    }
    uint8_t *lim = buf + actual;
    for (uint8_t *next = buf; next + sizeof(struct ag_rt_msghdr) <= lim; ) {
        struct ag_rt_msghdr *rtm = (struct ag_rt_msghdr *)next;
        if (rtm->rtm_msglen < sizeof(struct ag_rt_msghdr) || next + rtm->rtm_msglen > lim) break;
        if (rtm->rtm_index == _lanIndex && (rtm->rtm_addrs & RTA_DST)) {
            uint8_t *cp = (uint8_t *)(rtm + 1);
            uint8_t *msgEnd = next + rtm->rtm_msglen;
            if (cp + sizeof(struct sockaddr_in6) <= msgEnd) {
                struct sockaddr_in6 *sin6 = (struct sockaddr_in6 *)cp;
                if (sin6->sin6_family == AF_INET6) {
                    struct in6_addr addr = sin6->sin6_addr;
                    [self trackLanClientAddressLocked:&addr];
                }
            }
        }
        next += rtm->rtm_msglen;
    }
    free(buf);
}

- (void)trackLanClientAddressLocked:(const struct in6_addr *)addr {
    if (!_hasPrefix || !addr) return;
    if (!AGIsGlobalOrUlaV6(addr)) return;
    if (memcmp(addr->s6_addr, _prefix, 8) != 0) return;
    if (memcmp(addr, &_wanAddr, sizeof(struct in6_addr)) == 0) return;

    NSData *key = [NSData dataWithBytes:addr length:sizeof(struct in6_addr)];
    if (!_lanClients[key] && _lanClients.count >= kAGMaxTrackedLanClients) {
        [self pruneLanClientsLocked];
        if (_lanClients.count >= kAGMaxTrackedLanClients) {
            // Evict oldest entry and leave unused solicited-node group
            NSData *oldestKey = nil;
            NSTimeInterval oldestTs = DBL_MAX;
            for (NSData *k in _lanClients) {
                NSTimeInterval ts = _lanClients[k].doubleValue;
                if (ts < oldestTs) {
                    oldestTs = ts;
                    oldestKey = k;
                }
            }
            if (oldestKey) {
                [_lanClients removeObjectForKey:oldestKey];
                [self leaveUnusedSolNodeGroupsLocked];
            }
        }
    }
    _lanClients[key] = @(AGIpv6MonotonicSec());

    struct in6_addr solNode;
    AGSolicitedNodeGroup(addr, &solNode);
    NSData *grpKey = [NSData dataWithBytes:&solNode length:sizeof(solNode)];
    if (![_joinedSolNodeGroups containsObject:grpKey] && _sockFd >= 0 && _wanIndex > 0) {
        struct ipv6_mreq mreq;
        memset(&mreq, 0, sizeof(mreq));
        mreq.ipv6mr_multiaddr = solNode;
        mreq.ipv6mr_interface = _wanIndex;
        if (setsockopt(_sockFd, IPPROTO_IPV6, IPV6_JOIN_GROUP, &mreq, sizeof(mreq)) == 0 || errno == EADDRINUSE) {
            [_joinedSolNodeGroups addObject:grpKey];
        }
    }
}

- (BOOL)isTrackedLanClientLocked:(const struct in6_addr *)addr {
    if (!addr) return NO;
    NSData *key = [NSData dataWithBytes:addr length:sizeof(struct in6_addr)];
    NSNumber *ts = _lanClients[key];
    if (!ts) return NO;
    if ((AGIpv6MonotonicSec() - ts.doubleValue) > kAGLanClientTtlSec) {
        [_lanClients removeObjectForKey:key];
        return NO;
    }
    return YES;
}

- (void)stopLocked {
    [self unregisterBridgeWatcherLocked];
    if (_sockFd >= 0 && _hasPrefix && _lanIndex > 0) {
        [self sendRouterAdvertisementWithLifetime:0];
    }
    [self stopTimerLocked];
    [self clearLanClientsLockedForWanIndex:_wanIndex];
    [self closeSocketLocked];
    _wanIf = nil;
    _lanIf = nil;
    _wanIndex = 0;
    _lanIndex = 0;
    _hasPrefix = NO;
    _hasWanMac = NO;
    _hasLanMac = NO;
    [self ensureIp6ForwardingLocked:NO];
}

- (void)joinAllRoutersOnLanIndexLocked:(unsigned int)lanIdx {
    if (_sockFd < 0 || lanIdx == 0) return;
    const char *groups[2] = { "ff02::2", "ff02::1" };
    for (int i = 0; i < 2; i++) {
        struct ipv6_mreq mreq;
        memset(&mreq, 0, sizeof(mreq));
        inet_pton(AF_INET6, groups[i], &mreq.ipv6mr_multiaddr);
        mreq.ipv6mr_interface = lanIdx;
        if (setsockopt(_sockFd, IPPROTO_IPV6, IPV6_JOIN_GROUP, &mreq, sizeof(mreq)) < 0 && errno != EADDRINUSE) {
            AGLog(@"IPv6Gateway join %s on ifindex %u failed: %s", groups[i], lanIdx, strerror(errno));
        }
    }
}

- (void)reconcileLocked {
    if (!atomic_load(&_enabled)) return;

    unsigned int lanIdx = if_nametoindex("bridge100");
    if (lanIdx == 0) {
        [self stopTimerLocked];
        [self clearLanClientsLockedForWanIndex:_wanIndex];
        [self closeSocketLocked];
        _wanIf = nil;
        _lanIf = nil;
        _wanIndex = 0;
        _lanIndex = 0;
        _hasPrefix = NO;
        [self ensureIp6ForwardingLocked:NO];
        return;
    }

    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    if (![_configuredUpstream isEqualToString:@"auto"]) {
        [candidates addObject:_configuredUpstream];
    } else {
        NSString *resolved = AGResolveUplinkInterface(_lastConfig ?: AGConfigLoad());
        if (resolved.length > 0 && ![resolved isEqualToString:@"bridge100"]) {
            [candidates addObject:resolved];
        }
        if (![candidates containsObject:@"en0"]) [candidates addObject:@"en0"];
        if (![candidates containsObject:@"pdp_ip0"]) [candidates addObject:@"pdp_ip0"];
    }

    NSString *foundWan = nil;
    struct in6_addr foundAddr;
    memset(&foundAddr, 0, sizeof(foundAddr));
    for (NSString *cand in candidates) {
        if (AGFindGlobalV6OnInterface(cand, &foundAddr)) {
            foundWan = cand;
            break;
        }
    }

    unsigned int wanIdx = foundWan ? if_nametoindex(foundWan.UTF8String) : 0;

    if (!foundWan || wanIdx == 0) {
        // Deprecate previously advertised prefix before clearing state
        if (_hasPrefix && _sockFd >= 0 && _lanIndex > 0) {
            [self sendRouterAdvertisementWithLifetime:0];
        }
        [self stopTimerLocked];
        [self clearLanClientsLockedForWanIndex:_wanIndex];
        _wanIf = foundWan;
        _lanIf = @"bridge100";
        _wanIndex = wanIdx;
        _lanIndex = lanIdx;
        _hasPrefix = NO;
        atomic_store(&_active, NO);
        [self ensureIp6ForwardingLocked:NO];
        return;
    }

    [self ensureIp6ForwardingLocked:YES];

    unsigned int prevLanIndex = _lanIndex;
    unsigned int prevWanIndex = _wanIndex;
    BOOL prefixChanged = (!_hasPrefix || memcmp(_prefix, foundAddr.s6_addr, 8) != 0 ||
                          wanIdx != _wanIndex || lanIdx != _lanIndex);

    if (prefixChanged) {
        [self clearLanClientsLockedForWanIndex:prevWanIndex];
    }

    _wanIf = [foundWan copy];
    _lanIf = @"bridge100";
    _wanIndex = wanIdx;
    _lanIndex = lanIdx;
    _wanAddr = foundAddr;
    memcpy(_prefix, foundAddr.s6_addr, 8);
    _hasPrefix = YES;
    _hasWanMac = AGGetInterfaceMac(_wanIf, _wanMac);
    _hasLanMac = AGGetInterfaceMac(_lanIf, _lanMac);

    if (_sockFd < 0) {
        int fd = socket(AF_INET6, SOCK_RAW, IPPROTO_ICMPV6);
        if (fd < 0) {
            AGLog(@"IPv6Gateway socket(ICMPV6) failed: %s", strerror(errno));
            atomic_store(&_active, NO);
            return;
        }
        int one = 1;
        int hops = 255;
        setsockopt(fd, IPPROTO_IPV6, IPV6_RECVPKTINFO, &one, sizeof(one));
        setsockopt(fd, IPPROTO_IPV6, IPV6_RECVHOPLIMIT, &one, sizeof(one));
        setsockopt(fd, IPPROTO_IPV6, IPV6_MULTICAST_HOPS, &hops, sizeof(hops));
        setsockopt(fd, IPPROTO_IPV6, IPV6_UNICAST_HOPS, &hops, sizeof(hops));

        struct icmp6_filter filter;
        ICMP6_FILTER_SETBLOCKALL(&filter);
        ICMP6_FILTER_SETPASS(ND_ROUTER_SOLICIT, &filter);
        ICMP6_FILTER_SETPASS(ND_NEIGHBOR_SOLICIT, &filter);
        ICMP6_FILTER_SETPASS(ND_NEIGHBOR_ADVERT, &filter);
        setsockopt(fd, IPPROTO_ICMPV6, ICMP6_FILTER, &filter, sizeof(filter));

        _sockFd = fd;
        [self joinAllRoutersOnLanIndexLocked:_lanIndex];

        __weak typeof(self) weakSelf = self;
        _readSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, _queue);
        dispatch_source_set_event_handler(_readSource, ^{
            [weakSelf handleIcmp6PacketLocked];
        });
        dispatch_source_set_cancel_handler(_readSource, ^{
            close(fd);
        });
        dispatch_resume(_readSource);
    } else if (lanIdx != prevLanIndex) {
        [self joinAllRoutersOnLanIndexLocked:lanIdx];
    }

    atomic_store(&_active, (_sockFd >= 0 && _hasPrefix && _lanIndex > 0));
    [self ensureTimerLocked];
    [self harvestKernelLanNeighborsLocked];

    if (prefixChanged) {
        AGLog(@"IPv6Gateway active: %@ (%@) -> %@", _wanIf, [self prefixStringLocked], _lanIf);
        [self sendRouterAdvertisementWithLifetime:1800];
    }
}

- (void)sendIcmp6Payload:(const void *)payload
                  length:(size_t)len
                      to:(const struct in6_addr *)dstAddr
                 ifIndex:(unsigned int)ifIndex {
    if (_sockFd < 0 || ifIndex == 0) return;

    struct sockaddr_in6 dst;
    memset(&dst, 0, sizeof(dst));
    dst.sin6_family = AF_INET6;
    dst.sin6_addr = *dstAddr;
    if (IN6_IS_ADDR_LINKLOCAL(dstAddr) || IN6_IS_ADDR_MC_LINKLOCAL(dstAddr)) {
        dst.sin6_scope_id = ifIndex;
    }

    uint8_t cbuf[CMSG_SPACE(sizeof(struct in6_pktinfo))];
    memset(cbuf, 0, sizeof(cbuf));

    struct iovec iov = { .iov_base = (void *)payload, .iov_len = len };
    struct msghdr msg;
    memset(&msg, 0, sizeof(msg));
    msg.msg_name = &dst;
    msg.msg_namelen = sizeof(dst);
    msg.msg_iov = &iov;
    msg.msg_iovlen = 1;
    msg.msg_control = cbuf;
    msg.msg_controllen = sizeof(cbuf);

    struct cmsghdr *cm = CMSG_FIRSTHDR(&msg);
    cm->cmsg_level = IPPROTO_IPV6;
    cm->cmsg_type = IPV6_PKTINFO;
    cm->cmsg_len = CMSG_LEN(sizeof(struct in6_pktinfo));
    struct in6_pktinfo *pi = (struct in6_pktinfo *)CMSG_DATA(cm);
    pi->ipi6_ifindex = ifIndex;

    sendmsg(_sockFd, &msg, MSG_DONTWAIT);
}

- (void)sendRouterAdvertisementWithLifetime:(uint16_t)lifetime {
    if (_sockFd < 0 || !_hasPrefix || _lanIndex == 0) return;

    uint8_t pkt[128];
    memset(pkt, 0, sizeof(pkt));
    size_t offset = 0;

    struct nd_router_advert *ra = (struct nd_router_advert *)(pkt + offset);
    ra->nd_ra_type = ND_ROUTER_ADVERT;
    ra->nd_ra_code = 0;
    ra->nd_ra_curhoplimit = 64;
    ra->nd_ra_flags_reserved = 0;
    ra->nd_ra_router_lifetime = htons(lifetime);
    offset += sizeof(struct nd_router_advert);

    struct nd_opt_prefix_info *pi = (struct nd_opt_prefix_info *)(pkt + offset);
    pi->nd_opt_pi_type = ND_OPT_PREFIX_INFORMATION;
    pi->nd_opt_pi_len = 4; // 32 bytes / 8
    pi->nd_opt_pi_prefix_len = 64;
    pi->nd_opt_pi_flags_reserved = ND_OPT_PI_FLAG_ONLINK | ND_OPT_PI_FLAG_AUTO;
    pi->nd_opt_pi_valid_time = htonl(lifetime > 0 ? 1800 : 0);
    pi->nd_opt_pi_preferred_time = htonl(lifetime > 0 ? 600 : 0);
    memcpy(pi->nd_opt_pi_prefix.s6_addr, _prefix, 8);
    offset += sizeof(struct nd_opt_prefix_info);

    if (_hasLanMac) {
        pkt[offset] = ND_OPT_SOURCE_LINKADDR;
        pkt[offset + 1] = 1; // 8 bytes / 8
        memcpy(pkt + offset + 2, _lanMac, 6);
        offset += 8;
    }

    struct in6_addr allNodes;
    inet_pton(AF_INET6, "ff02::1", &allNodes);
    [self sendIcmp6Payload:pkt length:offset to:&allNodes ifIndex:_lanIndex];
    _raSent++;
}

- (void)handleIcmp6PacketLocked {
    if (_sockFd < 0) return;

    uint8_t buf[1500];
    uint8_t cbuf[256];
    struct sockaddr_in6 src;
    struct iovec iov = { .iov_base = buf, .iov_len = sizeof(buf) };
    struct msghdr msg;
    memset(&msg, 0, sizeof(msg));
    msg.msg_name = &src;
    msg.msg_namelen = sizeof(src);
    msg.msg_iov = &iov;
    msg.msg_iovlen = 1;
    msg.msg_control = cbuf;
    msg.msg_controllen = sizeof(cbuf);

    ssize_t n = recvmsg(_sockFd, &msg, MSG_DONTWAIT);
    if (n < (ssize_t)sizeof(struct icmp6_hdr)) return;

    unsigned int inIf = 0;
    int hopLimit = -1;
    for (struct cmsghdr *cm = CMSG_FIRSTHDR(&msg); cm != NULL; cm = CMSG_NXTHDR(&msg, cm)) {
        if (cm->cmsg_level == IPPROTO_IPV6 && cm->cmsg_type == IPV6_PKTINFO &&
            cm->cmsg_len >= CMSG_LEN(sizeof(struct in6_pktinfo))) {
            struct in6_pktinfo *pi = (struct in6_pktinfo *)CMSG_DATA(cm);
            inIf = pi->ipi6_ifindex;
        } else if (cm->cmsg_level == IPPROTO_IPV6 && cm->cmsg_type == IPV6_HOPLIMIT &&
                   cm->cmsg_len >= CMSG_LEN(sizeof(int))) {
            memcpy(&hopLimit, CMSG_DATA(cm), sizeof(hopLimit));
        }
    }

    // RFC 4861: NDP messages MUST have hop limit == 255 and icmp6_code == 0
    if (hopLimit != 255) return;
    struct icmp6_hdr *hdr = (struct icmp6_hdr *)buf;
    if (hdr->icmp6_code != 0) return;

    uint8_t type = hdr->icmp6_type;
    if (inIf == _lanIndex && _hasPrefix) {
        // Observe LAN client addresses from RS/NS/NA on bridge100
        [self trackLanClientAddressLocked:&src.sin6_addr];
        if (type == ND_NEIGHBOR_SOLICIT && n >= (ssize_t)sizeof(struct nd_neighbor_solicit)) {
            struct nd_neighbor_solicit *ns = (struct nd_neighbor_solicit *)buf;
            struct in6_addr target;
            memcpy(&target, &ns->nd_ns_target, sizeof(target));
            if (!IN6_IS_ADDR_MULTICAST(&target)) {
                [self trackLanClientAddressLocked:&target];
            }
        } else if (type == ND_NEIGHBOR_ADVERT && n >= (ssize_t)sizeof(struct nd_neighbor_advert)) {
            struct nd_neighbor_advert *na = (struct nd_neighbor_advert *)buf;
            struct in6_addr target;
            memcpy(&target, &na->nd_na_target, sizeof(target));
            if (!IN6_IS_ADDR_MULTICAST(&target)) {
                [self trackLanClientAddressLocked:&target];
            }
        } else if (type == ND_ROUTER_SOLICIT) {
            [self sendRouterAdvertisementWithLifetime:1800];
        }
    } else if (type == ND_NEIGHBOR_SOLICIT && inIf == _wanIndex && _hasPrefix &&
               n >= (ssize_t)sizeof(struct nd_neighbor_solicit)) {
        struct nd_neighbor_solicit *ns = (struct nd_neighbor_solicit *)buf;
        struct in6_addr target;
        memcpy(&target, &ns->nd_ns_target, sizeof(target));
        if (IN6_IS_ADDR_MULTICAST(&target)) return;

        // ONLY proxy NS for tracked LAN clients (never hijack arbitrary upstream WAN hosts)
        if (memcmp(target.s6_addr, _prefix, 8) == 0 &&
            memcmp(&target, &_wanAddr, sizeof(struct in6_addr)) != 0) {
            if (![self isTrackedLanClientLocked:&target]) {
                [self harvestKernelLanNeighborsLocked];
            }
        }
        if (memcmp(target.s6_addr, _prefix, 8) == 0 &&
            memcmp(&target, &_wanAddr, sizeof(struct in6_addr)) != 0 &&
            [self isTrackedLanClientLocked:&target]) {
            uint8_t reply[64];
            memset(reply, 0, sizeof(reply));
            struct nd_neighbor_advert *na = (struct nd_neighbor_advert *)reply;
            na->nd_na_type = ND_NEIGHBOR_ADVERT;
            na->nd_na_code = 0;
            BOOL isUnspec = IN6_IS_ADDR_UNSPECIFIED(&src.sin6_addr);
            na->nd_na_flags_reserved = ND_NA_FLAG_ROUTER | (isUnspec ? 0 : ND_NA_FLAG_SOLICITED);
            na->nd_na_target = target;
            size_t rlen = sizeof(struct nd_neighbor_advert);

            if (_hasWanMac) {
                reply[rlen] = ND_OPT_TARGET_LINKADDR;
                reply[rlen + 1] = 1;
                memcpy(reply + rlen + 2, _wanMac, 6);
                rlen += 8;
            }

            struct in6_addr dstAddr;
            if (isUnspec) {
                inet_pton(AF_INET6, "ff02::1", &dstAddr);
            } else {
                dstAddr = src.sin6_addr;
            }
            [self sendIcmp6Payload:reply length:rlen to:&dstAddr ifIndex:_wanIndex];
            _ndpProxied++;
        }
    }
}

@end
