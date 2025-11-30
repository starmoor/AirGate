#import "AGNetTools.h"
#import "AGConfig.h"
#import "AGLog.h"
#import "AGNetworkMonitor.h"
#import "AGRouteCompat.h"
#import <arpa/inet.h>
#import <net/if.h>
#import <net/if_dl.h>
#import <netinet/in.h>
#import <resolv.h>
#import <signal.h>
#import <sys/ioctl.h>
#import <sys/socket.h>
#import <sys/sysctl.h>
#import <unistd.h>

static NSString *AGFormatSockaddr(struct sockaddr *sa) {
    if (!sa) return @"";
    if (sa->sa_family == AF_INET) {
        if (sa->sa_len < offsetof(struct sockaddr_in, sin_addr) + sizeof(struct in_addr)) return @"";
        char buf[INET_ADDRSTRLEN] = {0};
        struct sockaddr_in *sin = (struct sockaddr_in *)sa;
        if (inet_ntop(AF_INET, &sin->sin_addr, buf, sizeof(buf))) {
            return [NSString stringWithUTF8String:buf];
        }
    } else if (sa->sa_family == AF_LINK) {
        if (sa->sa_len < offsetof(struct sockaddr_dl, sdl_data)) return @"";
        struct sockaddr_dl *sdl = (struct sockaddr_dl *)sa;
        if (sdl->sdl_nlen > 0 && sdl->sdl_nlen < IFNAMSIZ &&
            offsetof(struct sockaddr_dl, sdl_data) + sdl->sdl_nlen <= sa->sa_len) {
            return [[NSString alloc] initWithBytes:sdl->sdl_data length:sdl->sdl_nlen encoding:NSUTF8StringEncoding] ?: @"";
        }
        return [NSString stringWithFormat:@"link#%u", sdl->sdl_index];
    }
    return @"";
}

static NSInteger AGMaskToPrefix(struct sockaddr *maskSa, int flags) {
    if (flags & RTF_HOST) return 32;
    if (!maskSa || maskSa->sa_len == 0) return 0;
    // XNU compact netmask sockaddr may have sa_len < sizeof(sockaddr_in)
    uint8_t bytes[4] = {0, 0, 0, 0};
    size_t offset = offsetof(struct sockaddr_in, sin_addr);
    if (maskSa->sa_len > offset) {
        size_t avail = MIN((size_t)(maskSa->sa_len - offset), (size_t)4);
        memcpy(bytes, ((const uint8_t *)maskSa) + offset, avail);
    }
    uint32_t mask = ((uint32_t)bytes[0] << 24) | ((uint32_t)bytes[1] << 16) | ((uint32_t)bytes[2] << 8) | bytes[3];
    return __builtin_popcount(mask);
}

static NSString *AGFormatRouteFlags(int flags) {
    NSMutableString *s = [NSMutableString string];
    if (flags & RTF_UP)      [s appendString:@"U"];
    if (flags & RTF_GATEWAY) [s appendString:@"G"];
    if (flags & RTF_HOST)    [s appendString:@"H"];
    if (flags & RTF_STATIC)  [s appendString:@"S"];
    return s;
}

NSArray<NSDictionary *> *AGListRoutes(void) {
    int mib[6] = { CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_DUMP, 0 };
    size_t needed = 0;
    if (sysctl(mib, 6, NULL, &needed, NULL, 0) < 0 || needed == 0) return @[];

    size_t allocSize = needed + needed / 4 + 4096;
    uint8_t *buf = (uint8_t *)malloc(allocSize);
    if (!buf) return @[];
    size_t actual = allocSize;
    if (sysctl(mib, 6, buf, &actual, NULL, 0) < 0) {
        free(buf);
        return @[];
    }

    NSMutableArray<NSDictionary *> *routes = [NSMutableArray array];
    uint8_t *next = buf;
    uint8_t *lim = buf + actual;

    while (next + sizeof(struct ag_rt_msghdr) <= lim) {
        struct ag_rt_msghdr *rtm = (struct ag_rt_msghdr *)next;
        if (rtm->rtm_msglen < sizeof(struct ag_rt_msghdr)) break;
        uint8_t *msgEnd = next + rtm->rtm_msglen;
        if (msgEnd > lim) break;
        next = msgEnd;

        if (!(rtm->rtm_flags & RTF_UP)) continue;
        if (rtm->rtm_flags & RTF_LLINFO) continue;

        struct sockaddr *rti_info[RTAX_MAX] = {0};
        uint8_t *cp = (uint8_t *)(rtm + 1);
        for (int i = 0; i < RTAX_MAX; i++) {
            if (rtm->rtm_addrs & (1 << i)) {
                if (cp + 2 > msgEnd) break;
                struct sockaddr *sa = (struct sockaddr *)cp;
                if (sa->sa_len > 0 && (size_t)sa->sa_len > (size_t)(msgEnd - cp)) break;
                rti_info[i] = sa;
                size_t step = ROUNDUP(sa->sa_len);
                if (step > (size_t)(msgEnd - cp)) {
                    cp = msgEnd;
                    break;
                }
                cp += step;
            }
        }

        struct sockaddr *dstSa = rti_info[RTAX_DST];
        if (!dstSa || dstSa->sa_family != AF_INET) continue;

        NSString *dst = AGFormatSockaddr(dstSa);
        NSInteger prefix = AGMaskToPrefix(rti_info[RTAX_NETMASK], rtm->rtm_flags);
        NSString *gw = AGFormatSockaddr(rti_info[RTAX_GATEWAY]);
        char ifBuf[IF_NAMESIZE] = {0};
        NSString *ifname = if_indextoname(rtm->rtm_index, ifBuf) ? [NSString stringWithUTF8String:ifBuf] : @"";

        // Skip multicast noise unless requested
        if ([dst hasPrefix:@"224."] || [dst hasPrefix:@"255."]) continue;

        [routes addObject:@{
            @"destination": dst,
            @"prefix": @(prefix),
            @"cidr": (prefix == 0 && [dst isEqualToString:@"0.0.0.0"]) ? @"default" : [NSString stringWithFormat:@"%@/%ld", dst, (long)prefix],
            @"gateway": gw,
            @"interface": ifname,
            @"flags": AGFormatRouteFlags(rtm->rtm_flags)
        }];
    }

    free(buf);
    return routes;
}

NSDictionary *AGRouteGet(NSString *dstIp) {
    struct in_addr target;
    if (dstIp.length == 0 || inet_pton(AF_INET, dstIp.UTF8String, &target) != 1) {
        return @{ @"ok": @NO, @"destination": dstIp ?: @"", @"error": @"Invalid IPv4 address" };
    }
    uint32_t targetHost = ntohl(target.s_addr);

    NSArray<NSDictionary *> *routes = AGListRoutes();
    NSDictionary *best = nil;
    NSInteger bestPrefix = -1;

    for (NSDictionary *r in routes) {
        struct in_addr net;
        if (inet_pton(AF_INET, [r[@"destination"] UTF8String], &net) != 1) continue;
        NSInteger prefix = [r[@"prefix"] integerValue];
        uint32_t mask = (prefix == 0) ? 0 : (0xFFFFFFFFu << (32 - prefix));
        uint32_t netHost = ntohl(net.s_addr);
        if ((targetHost & mask) == (netHost & mask)) {
            if (prefix > bestPrefix) {
                bestPrefix = prefix;
                best = r;
            }
        }
    }

    if (!best) {
        return @{ @"ok": @NO, @"destination": dstIp, @"error": @"No matching route" };
    }

    return @{
        @"ok": @YES,
        @"destination": dstIp,
        @"matched_cidr": best[@"cidr"] ?: @"",
        @"gateway": best[@"gateway"] ?: @"",
        @"interface": best[@"interface"] ?: @"",
        @"flags": best[@"flags"] ?: @""
    };
}

NSDictionary *AGGetDnsInfo(void) {
    struct __res_state res;
    memset(&res, 0, sizeof(res));
    NSMutableArray<NSString *> *servers = [NSMutableArray array];
    NSMutableArray<NSString *> *search = [NSMutableArray array];

    if (res_9_ninit(&res) == 0) {
        union res_9_sockaddr_union addrs[16];
        int count = res_9_getservers(&res, addrs, 16);
        for (int i = 0; i < count; i++) {
            char buf[INET6_ADDRSTRLEN] = {0};
            if (addrs[i].sin.sin_family == AF_INET) {
                if (inet_ntop(AF_INET, &addrs[i].sin.sin_addr, buf, sizeof(buf))) {
                    [servers addObject:[NSString stringWithUTF8String:buf]];
                }
            } else if (addrs[i].sin6.sin6_family == AF_INET6) {
                if (inet_ntop(AF_INET6, &addrs[i].sin6.sin6_addr, buf, sizeof(buf))) {
                    [servers addObject:[NSString stringWithUTF8String:buf]];
                }
            }
        }
        for (int i = 0; i < MAXDNSRCH && res.dnsrch[i] != NULL; i++) {
            NSString *d = [NSString stringWithUTF8String:res.dnsrch[i]];
            if (d.length > 0) [search addObject:d];
        }
        res_9_ndestroy(&res);
    }

    return @{
        @"nameservers": servers,
        @"search": search
    };
}

BOOL AGFlushDnsCache(NSError **error) {
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0 };
    size_t size = 0;
    if (sysctl(mib, 4, NULL, &size, NULL, 0) < 0 || size == 0) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        return NO;
    }

    size_t allocSize = size + size / 4 + 4096;
    struct kinfo_proc *procs = (struct kinfo_proc *)malloc(allocSize);
    if (!procs) return NO;
    size_t actual = allocSize;
    if (sysctl(mib, 4, procs, &actual, NULL, 0) < 0) {
        int e = errno;
        free(procs);
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:e userInfo:nil];
        return NO;
    }

    NSUInteger count = actual / sizeof(struct kinfo_proc);
    BOOL signaled = NO;
    for (NSUInteger i = 0; i < count; i++) {
        if (strcmp(procs[i].kp_proc.p_comm, "mDNSResponder") == 0) {
            if (kill(procs[i].kp_proc.p_pid, SIGHUP) == 0) {
                signaled = YES;
                AGLog(@"Flushed DNS cache (SIGHUP mDNSResponder pid=%d)", procs[i].kp_proc.p_pid);
            }
        }
    }
    free(procs);

    if (!signaled && error) {
        *error = [NSError errorWithDomain:@"AirGateNet" code:-32004 userInfo:@{ NSLocalizedDescriptionKey: @"mDNSResponder not found" }];
    }
    return signaled;
}

BOOL AGSetLinkUp(NSString *ifname, BOOL up, NSError **error) {
    if (ifname.length == 0 || [ifname isEqualToString:@"lo0"]) {
        if (error) *error = [NSError errorWithDomain:@"AirGateNet" code:-32602 userInfo:@{ NSLocalizedDescriptionKey: @"Invalid or protected interface" }];
        return NO;
    }
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        return NO;
    }

    struct ifreq ifr;
    memset(&ifr, 0, sizeof(ifr));
    strlcpy(ifr.ifr_name, ifname.UTF8String, sizeof(ifr.ifr_name));
    if (ioctl(fd, SIOCGIFFLAGS, &ifr) != 0) {
        int e = errno;
        close(fd);
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:e userInfo:@{ NSLocalizedDescriptionKey: @(strerror(e)) }];
        return NO;
    }

    if (up) ifr.ifr_flags |= IFF_UP;
    else    ifr.ifr_flags &= ~IFF_UP;

    int rc = ioctl(fd, SIOCSIFFLAGS, &ifr);
    int e = errno;
    close(fd);
    if (rc != 0) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:e userInfo:@{ NSLocalizedDescriptionKey: @(strerror(e)) }];
        return NO;
    }
    AGLog(@"Interface %@ set %@", ifname, up ? @"UP" : @"DOWN");
    return YES;
}

NSArray<NSDictionary *> *AGListNeighbors(NSString *ifnameFilter) {
    unsigned int filterIdx = ifnameFilter.length ? if_nametoindex(ifnameFilter.UTF8String) : 0;
    if (ifnameFilter.length && filterIdx == 0) return @[];

    int mib[6] = { CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, RTF_LLINFO };
    size_t needed = 0;
    if (sysctl(mib, 6, NULL, &needed, NULL, 0) < 0 || needed == 0) return @[];

    size_t allocSize = needed + needed / 4 + 4096;
    uint8_t *buf = (uint8_t *)malloc(allocSize);
    if (!buf) return @[];
    size_t actual = allocSize;
    if (sysctl(mib, 6, buf, &actual, NULL, 0) < 0) {
        free(buf);
        return @[];
    }

    NSMutableArray<NSDictionary *> *neighbors = [NSMutableArray array];
    uint8_t *next = buf;
    uint8_t *lim = buf + actual;

    while (next + sizeof(struct ag_rt_msghdr) <= lim) {
        struct ag_rt_msghdr *rtm = (struct ag_rt_msghdr *)next;
        if (rtm->rtm_msglen < sizeof(struct ag_rt_msghdr)) break;
        uint8_t *msgEnd = next + rtm->rtm_msglen;
        if (msgEnd > lim) break;
        next = msgEnd;

        if (filterIdx != 0 && rtm->rtm_index != filterIdx) continue;
        if ((rtm->rtm_addrs & (RTA_DST | RTA_GATEWAY)) != (RTA_DST | RTA_GATEWAY)) continue;

        uint8_t *cp = (uint8_t *)(rtm + 1);
        if (cp + sizeof(struct ag_sockaddr_inarp) > msgEnd) continue;
        struct ag_sockaddr_inarp *sin = (struct ag_sockaddr_inarp *)cp;
        if (sin->sin_family != AF_INET) continue;

        size_t sinStep = ROUNDUP(sin->sin_len);
        if (sinStep > (size_t)(msgEnd - cp)) continue;
        cp += sinStep;

        if (cp + offsetof(struct sockaddr_dl, sdl_data) > msgEnd) continue;
        struct sockaddr_dl *sdl = (struct sockaddr_dl *)cp;
        if (sdl->sdl_family != AF_LINK || sdl->sdl_alen != 6) continue;
        if ((size_t)(offsetof(struct sockaddr_dl, sdl_data) + sdl->sdl_nlen + sdl->sdl_alen) > (size_t)(msgEnd - cp)) {
            continue;
        }

        char ipBuf[INET_ADDRSTRLEN] = {0};
        if (!inet_ntop(AF_INET, &sin->sin_addr, ipBuf, sizeof(ipBuf))) continue;
        NSString *ip = [NSString stringWithUTF8String:ipBuf];
        if ([ip hasPrefix:@"224."] || [ip hasPrefix:@"255."]) continue;

        const unsigned char *mac = (const unsigned char *)LLADDR(sdl);
        NSString *macStr = [NSString stringWithFormat:@"%02x:%02x:%02x:%02x:%02x:%02x",
                            mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]];
        char ifBuf[IF_NAMESIZE] = {0};
        NSString *ifname = if_indextoname(rtm->rtm_index, ifBuf) ? [NSString stringWithUTF8String:ifBuf] : @"";

        [neighbors addObject:@{
            @"ip": ip,
            @"mac": macStr,
            @"interface": ifname,
            @"permanent": @(rtm->rtm_rmx.rmx_expire == 0)
        }];
    }

    free(buf);
    return neighbors;
}

NSArray<NSDictionary *> *AGProbeAllUplinks(NSString *host, uint16_t port) {
    NSArray<NSDictionary *> *ifaces = AGListInterfaces();
    NSMutableArray<NSString *> *targets = [NSMutableArray array];

    for (NSDictionary *i in ifaces) {
        NSString *name = i[@"name"] ?: @"";
        NSString *kind = i[@"kind"] ?: @"";
        NSString *v4 = i[@"ipv4"] ?: @"";
        BOOL up = [i[@"up"] boolValue] && [i[@"running"] boolValue];
        if (!up || v4.length == 0 || [v4 hasPrefix:@"169.254."] || [v4 hasPrefix:@"127."]) continue;
        if ([kind isEqualToString:@"wifi"] || [kind isEqualToString:@"cellular"] || [kind isEqualToString:@"usb"] ||
            ([kind isEqualToString:@"vpn"] && [name hasPrefix:@"utun"])) {
            [targets addObject:name];
        }
    }

    NSMutableArray<NSDictionary *> *results = [NSMutableArray arrayWithCapacity:targets.count];
    dispatch_group_t grp = dispatch_group_create();
    dispatch_queue_t syncQ = dispatch_queue_create("com.starmoor.airgate.probe", DISPATCH_QUEUE_SERIAL);

    for (NSString *ifname in targets) {
        dispatch_group_async(grp, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSDictionary *r = AGProbeInterface(ifname, host, port);
            dispatch_sync(syncQ, ^{ [results addObject:r]; });
        });
    }
    dispatch_group_wait(grp, dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC));

    __block NSMutableArray<NSDictionary *> *snapshot = nil;
    dispatch_sync(syncQ, ^{
        snapshot = [results mutableCopy];
    });

    [snapshot sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        BOOL okA = [a[@"ok"] boolValue], okB = [b[@"ok"] boolValue];
        if (okA != okB) return okA ? NSOrderedAscending : NSOrderedDescending;
        return [a[@"rtt_ms"] compare:b[@"rtt_ms"]];
    }];
    return snapshot;
}
