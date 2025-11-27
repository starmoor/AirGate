#define __APPLE_USE_RFC_3542 1

#import "AGIpv6Gateway.h"
#import "AGConfig.h"
#import "AGLog.h"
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
#import <sys/socket.h>
#import <sys/sysctl.h>
#import <unistd.h>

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

    BOOL _enabled;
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
        _configuredUpstream = @"auto";
    }
    return self;
}

- (void)dealloc {
    [self stop];
}

- (BOOL)enabled { return _enabled; }
- (BOOL)active { return _sockFd >= 0 && _hasPrefix && _lanIndex > 0; }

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
            @"enabled": @(self->_enabled),
            @"active": @(self->_sockFd >= 0 && self->_hasPrefix && self->_lanIndex > 0),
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

        self->_enabled = on;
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
        self->_enabled = NO;
        [self stopLocked];
    });
}

- (void)ensureTimerLocked {
    if (_raTimer) return;
    __weak typeof(self) weakSelf = self;
    _raTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_timer(_raTimer,
                              dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC),
                              30 * NSEC_PER_SEC,
                              2 * NSEC_PER_SEC);
    dispatch_source_set_event_handler(_raTimer, ^{
        [weakSelf reconcileLocked];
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

- (void)stopLocked {
    [self unregisterBridgeWatcherLocked];
    if (_sockFd >= 0 && _hasPrefix && _lanIndex > 0) {
        [self sendRouterAdvertisementWithLifetime:0];
    }
    [self stopTimerLocked];
    if (_readSource) {
        dispatch_source_cancel(_readSource);
        _readSource = nil;
    }
    if (_sockFd >= 0) {
        close(_sockFd);
        _sockFd = -1;
    }
    _wanIf = nil;
    _lanIf = nil;
    _wanIndex = 0;
    _lanIndex = 0;
    _hasPrefix = NO;
    _hasWanMac = NO;
    _hasLanMac = NO;
    [self ensureIp6ForwardingLocked:NO];
}

- (void)reconcileLocked {
    if (!_enabled) return;

    unsigned int lanIdx = if_nametoindex("bridge100");
    if (lanIdx == 0) {
        [self stopTimerLocked];
        if (_readSource) {
            dispatch_source_cancel(_readSource);
            _readSource = nil;
        }
        if (_sockFd >= 0) {
            close(_sockFd);
            _sockFd = -1;
        }
        _wanIf = nil;
        _lanIf = nil;
        _wanIndex = 0;
        _lanIndex = 0;
        _hasPrefix = NO;
        [self ensureIp6ForwardingLocked:NO];
        return;
    }
    [self ensureTimerLocked];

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
        _wanIf = foundWan;
        _lanIf = @"bridge100";
        _wanIndex = wanIdx;
        _lanIndex = lanIdx;
        _hasPrefix = NO;
        [self ensureIp6ForwardingLocked:NO];
        return;
    }

    [self ensureIp6ForwardingLocked:YES];

    BOOL prefixChanged = (!_hasPrefix || memcmp(_prefix, foundAddr.s6_addr, 8) != 0 ||
                          wanIdx != _wanIndex || lanIdx != _lanIndex);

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
            return;
        }
        int one = 1;
        int hops = 255;
        setsockopt(fd, IPPROTO_IPV6, IPV6_RECVPKTINFO, &one, sizeof(one));
        setsockopt(fd, IPPROTO_IPV6, IPV6_MULTICAST_HOPS, &hops, sizeof(hops));
        setsockopt(fd, IPPROTO_IPV6, IPV6_UNICAST_HOPS, &hops, sizeof(hops));

        struct icmp6_filter filter;
        ICMP6_FILTER_SETBLOCKALL(&filter);
        ICMP6_FILTER_SETPASS(ND_ROUTER_SOLICIT, &filter);
        ICMP6_FILTER_SETPASS(ND_NEIGHBOR_SOLICIT, &filter);
        setsockopt(fd, IPPROTO_ICMPV6, ICMP6_FILTER, &filter, sizeof(filter));

        // Join all-routers multicast ff02::2 on bridge100 to receive RS
        struct ipv6_mreq mreq;
        memset(&mreq, 0, sizeof(mreq));
        inet_pton(AF_INET6, "ff02::2", &mreq.ipv6mr_multiaddr);
        mreq.ipv6mr_interface = _lanIndex;
        setsockopt(fd, IPPROTO_IPV6, IPV6_JOIN_GROUP, &mreq, sizeof(mreq));

        _sockFd = fd;
        __weak typeof(self) weakSelf = self;
        _readSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, _queue);
        dispatch_source_set_event_handler(_readSource, ^{
            [weakSelf handleIcmp6PacketLocked];
        });
        dispatch_resume(_readSource);
    }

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
    for (struct cmsghdr *cm = CMSG_FIRSTHDR(&msg); cm != NULL; cm = CMSG_NXTHDR(&msg, cm)) {
        if (cm->cmsg_level == IPPROTO_IPV6 && cm->cmsg_type == IPV6_PKTINFO) {
            struct in6_pktinfo *pi = (struct in6_pktinfo *)CMSG_DATA(cm);
            inIf = pi->ipi6_ifindex;
            break;
        }
    }

    uint8_t type = buf[0];
    if (type == ND_ROUTER_SOLICIT && inIf == _lanIndex && _hasPrefix) {
        [self sendRouterAdvertisementWithLifetime:1800];
    } else if (type == ND_NEIGHBOR_SOLICIT && inIf == _wanIndex && _hasPrefix &&
               n >= (ssize_t)sizeof(struct nd_neighbor_solicit)) {
        struct nd_neighbor_solicit *ns = (struct nd_neighbor_solicit *)buf;
        // Proxy NS for addresses in our /64 prefix that belong to LAN clients (not our own WAN address)
        if (memcmp(ns->nd_ns_target.s6_addr, _prefix, 8) == 0 &&
            memcmp(&ns->nd_ns_target, &_wanAddr, sizeof(struct in6_addr)) != 0) {
            uint8_t reply[64];
            memset(reply, 0, sizeof(reply));
            struct nd_neighbor_advert *na = (struct nd_neighbor_advert *)reply;
            na->nd_na_type = ND_NEIGHBOR_ADVERT;
            na->nd_na_code = 0;
            BOOL isUnspec = IN6_IS_ADDR_UNSPECIFIED(&src.sin6_addr);
            na->nd_na_flags_reserved = ND_NA_FLAG_ROUTER | (isUnspec ? 0 : ND_NA_FLAG_SOLICITED);
            na->nd_na_target = ns->nd_ns_target;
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
