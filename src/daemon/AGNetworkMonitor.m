#import "AGNetworkMonitor.h"
#import "AGConfig.h"
#import "AGRouteCompat.h"
#import <arpa/inet.h>
#import <fcntl.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <net/if_dl.h>
#import <netinet/in.h>
#import <poll.h>
#import <sys/ioctl.h>
#import <sys/socket.h>
#import <sys/sysctl.h>
#import <time.h>
#import <unistd.h>

static double AGMonotonicMillis(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) == 0) {
        return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1e6;
    }
    return CFAbsoluteTimeGetCurrent() * 1000.0;
}

NSArray<NSDictionary *> *AGListBridgeClients(void) {
    unsigned int bridgeIdx = if_nametoindex("bridge100");
    if (bridgeIdx == 0) return @[];

    // Capture bridge100's own IPv4 and MAC so we skip self entries without hiding static ARP clients.
    NSString *bridgeSelfIP = nil;
    NSString *bridgeSelfMAC = nil;
    struct ifaddrs *ifap = NULL;
    if (getifaddrs(&ifap) == 0 && ifap) {
        for (struct ifaddrs *ifa = ifap; ifa; ifa = ifa->ifa_next) {
            if (!ifa->ifa_name || strcmp(ifa->ifa_name, "bridge100") != 0 || !ifa->ifa_addr) continue;
            if (ifa->ifa_addr->sa_family == AF_INET && !bridgeSelfIP) {
                char ipSelfBuf[INET_ADDRSTRLEN] = {0};
                struct sockaddr_in *sinSelf = (struct sockaddr_in *)ifa->ifa_addr;
                if (inet_ntop(AF_INET, &sinSelf->sin_addr, ipSelfBuf, sizeof(ipSelfBuf))) {
                    bridgeSelfIP = [NSString stringWithUTF8String:ipSelfBuf];
                }
            } else if (ifa->ifa_addr->sa_family == AF_LINK && !bridgeSelfMAC) {
                struct sockaddr_dl *sdlSelf = (struct sockaddr_dl *)ifa->ifa_addr;
                if (sdlSelf->sdl_alen == 6) {
                    const unsigned char *m = (const unsigned char *)LLADDR(sdlSelf);
                    bridgeSelfMAC = [NSString stringWithFormat:@"%02x:%02x:%02x:%02x:%02x:%02x",
                                     m[0], m[1], m[2], m[3], m[4], m[5]];
                }
            }
        }
        freeifaddrs(ifap);
    }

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

    NSMutableArray<NSDictionary *> *clients = [NSMutableArray array];
    uint8_t *next = buf;
    uint8_t *lim = buf + actual;

    while (next + sizeof(struct ag_rt_msghdr) <= lim) {
        struct ag_rt_msghdr *rtm = (struct ag_rt_msghdr *)next;
        if (rtm->rtm_msglen < sizeof(struct ag_rt_msghdr)) break;
        uint8_t *msgEnd = next + rtm->rtm_msglen;
        if (msgEnd > lim) break;
        next = msgEnd;

        if (rtm->rtm_index != bridgeIdx) continue;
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

        // Skip bridge gateway itself and broadcast/multicast
        NSString *ip = [NSString stringWithUTF8String:ipBuf];
        if ((bridgeSelfIP && [ip isEqualToString:bridgeSelfIP]) ||
            [ip isEqualToString:@"172.20.10.1"] ||
            [ip hasPrefix:@"224."] || [ip hasPrefix:@"255."]) {
            continue;
        }

        const unsigned char *mac = (const unsigned char *)LLADDR(sdl);
        NSString *macStr = [NSString stringWithFormat:@"%02x:%02x:%02x:%02x:%02x:%02x",
                            mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]];
        if (bridgeSelfMAC && [macStr isEqualToString:bridgeSelfMAC]) {
            continue;
        }

        [clients addObject:@{
            @"ip": ip,
            @"mac": macStr,
            @"interface": @"bridge100"
        }];
    }

    free(buf);
    return clients;
}

NSDictionary *AGBuildGatewayStatus(NSDictionary *config) {
    NSArray<NSDictionary *> *ifaces = AGListInterfaces();
    NSDictionary *bridgeInfo = nil;
    NSDictionary *apInfo = nil;

    for (NSDictionary *info in ifaces) {
        NSString *name = info[@"name"];
        if ([name isEqualToString:@"bridge100"]) bridgeInfo = info;
        else if ([name isEqualToString:@"ap1"]) apInfo = info;
    }

    BOOL bridgeActive = bridgeInfo && [bridgeInfo[@"up"] boolValue] && [bridgeInfo[@"running"] boolValue];
    BOOL apActive = apInfo && [apInfo[@"up"] boolValue] && [apInfo[@"running"] boolValue];
    NSString *resolved = AGResolveUplinkInterface(config) ?: @"";
    NSArray *clients = bridgeActive ? AGListBridgeClients() : @[];

    return @{
        @"enabled": config[@"enabled"] ?: @NO,
        @"hotspot_active": @(bridgeActive),
        @"bridge_interface": bridgeActive ? @"bridge100" : @"",
        @"bridge_ipv4": bridgeInfo[@"ipv4"] ?: @"",
        @"bridge_ipv6": bridgeInfo[@"ipv6"] ?: @"",
        @"ap_active": @(apActive),
        @"uplink_mode": config[@"uplink"][@"mode"] ?: @"native",
        @"resolved_uplink": resolved,
        @"clients_count": @(clients.count),
        @"telemetry_enabled": config[@"telemetry"][@"enabled"] ?: @NO,
        @"redirect_enabled": config[@"redirect"][@"enabled"] ?: @NO,
        @"capture_active": @NO
    };
}

NSDictionary *AGProbeInterface(NSString *ifname, NSString *host, uint16_t port) {
    NSString *targetHost = (host.length > 0) ? host : @"223.5.5.5";
    uint16_t targetPort = (port > 0) ? port : 443;
    unsigned int ifIdx = ifname.length ? if_nametoindex(ifname.UTF8String) : 0;
    if (ifIdx == 0) {
        return @{ @"ok": @NO, @"interface": ifname ?: @"", @"host": targetHost, @"port": @(targetPort), @"error": @"Interface not found" };
    }

    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        return @{ @"ok": @NO, @"interface": ifname, @"host": targetHost, @"port": @(targetPort), @"error": @(strerror(errno)) };
    }

    if (setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &ifIdx, sizeof(ifIdx)) != 0) {
        int e = errno;
        close(fd);
        return @{ @"ok": @NO, @"interface": ifname, @"host": targetHost, @"port": @(targetPort), @"error": @(strerror(e)) };
    }

    int flags = fcntl(fd, F_GETFL, 0);
    fcntl(fd, F_SETFL, flags | O_NONBLOCK);

    struct sockaddr_in sin;
    memset(&sin, 0, sizeof(sin));
    sin.sin_family = AF_INET;
    sin.sin_port = htons(targetPort);
    if (inet_pton(AF_INET, targetHost.UTF8String, &sin.sin_addr) != 1) {
        close(fd);
        return @{ @"ok": @NO, @"interface": ifname, @"host": targetHost, @"port": @(targetPort), @"error": @"Invalid IPv4 host" };
    }

    double t0 = AGMonotonicMillis();
    int rc = connect(fd, (struct sockaddr *)&sin, sizeof(sin));
    BOOL ok = NO;
    NSString *errMsg = @"";

    if (rc == 0) {
        ok = YES;
    } else if (errno == EINPROGRESS) {
        struct pollfd pfd = { .fd = fd, .events = POLLOUT, .revents = 0 };
        int pr = 0;
        do {
            double elapsed = AGMonotonicMillis() - t0;
            int remaining = 2500 - (int)elapsed;
            if (remaining <= 0) {
                pr = 0;
                break;
            }
            pr = poll(&pfd, 1, remaining);
        } while (pr < 0 && errno == EINTR);

        if (pr > 0) {
            int soErr = 0;
            socklen_t len = sizeof(soErr);
            if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &len) == 0 && soErr == 0) {
                ok = YES;
            } else {
                errMsg = [NSString stringWithUTF8String:strerror(soErr ?: ECONNREFUSED)];
            }
        } else if (pr == 0) {
            errMsg = @"Timeout (2500ms)";
        } else {
            errMsg = [NSString stringWithUTF8String:strerror(errno)];
        }
    } else {
        errMsg = [NSString stringWithUTF8String:strerror(errno)];
    }

    double rttMs = AGMonotonicMillis() - t0;
    if (rttMs < 0) rttMs = 0;
    close(fd);

    return @{
        @"ok": @(ok),
        @"interface": ifname,
        @"host": targetHost,
        @"port": @(targetPort),
        @"rtt_ms": ok ? @((NSInteger)llround(rttMs)) : @(-1),
        @"error": errMsg
    };
}

BOOL AGSetInterfaceMTU(NSString *ifname, NSUInteger mtu, NSError **error) {
    if (ifname.length == 0 || mtu < 576 || mtu > 9000) {
        if (error) *error = [NSError errorWithDomain:@"AirGateNet" code:-32602 userInfo:@{ NSLocalizedDescriptionKey: @"Invalid interface or MTU (576-9000)" }];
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
    ifr.ifr_mtu = (int)mtu;
    int rc = ioctl(fd, SIOCSIFMTU, &ifr);
    int e = errno;
    close(fd);
    if (rc != 0) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:e userInfo:@{ NSLocalizedDescriptionKey: @(strerror(e)) }];
        return NO;
    }
    return YES;
}
