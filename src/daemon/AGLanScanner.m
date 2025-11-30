#import "AGLanScanner.h"
#import "AGConfig.h"
#import "AGLog.h"
#import "AGNetTools.h"
#import <arpa/inet.h>
#import <errno.h>
#import <fcntl.h>
#import <ifaddrs.h>
#import <mach/mach_time.h>
#import <net/if.h>
#import <net/if_dl.h>
#import <netdb.h>
#import <netinet/in.h>
#import <netinet/ip.h>
#import <netinet/ip_icmp.h>
#import <poll.h>
#import <sys/socket.h>
#import <unistd.h>

static double AGNowMs(void) {
    static mach_timebase_info_data_t tb = {0, 0};
    if (tb.denom == 0) mach_timebase_info(&tb);
    uint64_t t = mach_absolute_time();
    return (double)(t * tb.numer / tb.denom) / 1e6;
}

static uint16_t AGIcmpChecksum(const void *buf, size_t len) {
    const uint16_t *p = (const uint16_t *)buf;
    uint32_t sum = 0;
    while (len > 1) {
        sum += *p++;
        len -= 2;
    }
    if (len == 1) {
        uint16_t last = 0;
        *(uint8_t *)&last = *(const uint8_t *)p;
        sum += last;
    }
    while (sum >> 16) sum = (sum & 0xFFFFu) + (sum >> 16);
    return (uint16_t)(~sum);
}

static NSString *AGFormatIPv4(uint32_t hostOrderIp) {
    struct in_addr a;
    a.s_addr = htonl(hostOrderIp);
    char buf[INET_ADDRSTRLEN] = {0};
    inet_ntop(AF_INET, &a, buf, sizeof(buf));
    return [NSString stringWithUTF8String:buf];
}

static NSString *AGServiceNameForPort(uint16_t port) {
    static const struct {
        uint16_t port;
        const char *name;
    } kCommonServices[] = {
        { 20, "ftp-data" },
        { 21, "ftp" },
        { 22, "ssh" },
        { 23, "telnet" },
        { 25, "smtp" },
        { 53, "dns" },
        { 67, "dhcp" },
        { 68, "dhcp" },
        { 80, "http" },
        { 110, "pop3" },
        { 111, "rpcbind" },
        { 123, "ntp" },
        { 135, "msrpc" },
        { 137, "netbios-ns" },
        { 138, "netbios-dgm" },
        { 139, "netbios" },
        { 143, "imap" },
        { 161, "snmp" },
        { 389, "ldap" },
        { 443, "https" },
        { 445, "smb" },
        { 465, "smtps" },
        { 514, "syslog" },
        { 548, "afp" },
        { 554, "rtsp" },
        { 587, "submission" },
        { 631, "ipp" },
        { 636, "ldaps" },
        { 873, "rsync" },
        { 993, "imaps" },
        { 995, "pop3s" },
        { 1080, "socks" },
        { 1433, "mssql" },
        { 1521, "oracle" },
        { 1883, "mqtt" },
        { 2049, "nfs" },
        { 2375, "docker" },
        { 2376, "docker-tls" },
        { 3000, "http-dev" },
        { 3306, "mysql" },
        { 3389, "rdp" },
        { 5000, "upnp-http" },
        { 5353, "mdns" },
        { 5432, "postgresql" },
        { 5900, "vnc" },
        { 6379, "redis" },
        { 7890, "proxy" },
        { 8000, "http-alt" },
        { 8080, "http-alt" },
        { 8443, "https-alt" },
        { 8883, "mqtts" },
        { 9000, "http-alt" },
        { 9090, "admin" },
        { 9200, "elasticsearch" },
        { 27017, "mongodb" },
        { 62078, "iphone-sync" },
    };
    for (size_t i = 0; i < sizeof(kCommonServices) / sizeof(kCommonServices[0]); i++) {
        if (kCommonServices[i].port == port) {
            return [NSString stringWithUTF8String:kCommonServices[i].name];
        }
    }
    return @"";
}

static BOOL AGParseStrictPortNumber(NSString *s, NSInteger *outPort) {
    NSString *t = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if (t.length == 0 || t.length > 5) return NO;
    const char *cs = t.UTF8String;
    if (!cs) return NO;
    for (const char *c = cs; *c != '\0'; c++) {
        if (*c < '0' || *c > '9') return NO;
    }
    char *endptr = NULL;
    long val = strtol(cs, &endptr, 10);
    if (endptr == cs || *endptr != '\0' || val < 1 || val > 65535) return NO;
    if (outPort) *outPort = (NSInteger)val;
    return YES;
}

static NSArray<NSNumber *> *AGDefaultScanPorts(void) {
    return @[
        @21, @22, @23, @53, @80, @139, @443, @445,
        @548, @554, @631, @1080, @1883, @3306, @3389, @5000,
        @5353, @5900, @6379, @7890, @8080, @8443, @9090, @62078
    ];
}

static NSArray<NSNumber *> *AGParsePortSpec(NSString *spec, NSError **error) {
    NSString *trimmed = [spec stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return AGDefaultScanPorts();

    NSMutableOrderedSet<NSNumber *> *set = [NSMutableOrderedSet orderedSet];
    NSArray<NSString *> *parts = [trimmed componentsSeparatedByString:@","];
    for (NSString *raw in parts) {
        NSString *p = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (p.length == 0) continue;
        NSRange dash = [p rangeOfString:@"-"];
        if (dash.location != NSNotFound) {
            NSString *left = [p substringToIndex:dash.location];
            NSString *right = [p substringFromIndex:dash.location + 1];
            NSInteger start = 0, end = 0;
            if (!AGParseStrictPortNumber(left, &start) || !AGParseStrictPortNumber(right, &end) || start > end) {
                if (error) *error = [NSError errorWithDomain:@"AGLanScanner" code:1 userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Invalid port range: %@", p]}];
                return nil;
            }
            for (NSInteger port = start; port <= end; port++) {
                [set addObject:@(port)];
                if (set.count >= 512) break;
            }
        } else {
            NSInteger port = 0;
            if (!AGParseStrictPortNumber(p, &port)) {
                if (error) *error = [NSError errorWithDomain:@"AGLanScanner" code:1 userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Invalid port: %@", p]}];
                return nil;
            }
            [set addObject:@(port)];
        }
        if (set.count >= 512) break;
    }
    if (set.count == 0) return AGDefaultScanPorts();
    return [set array];
}

static BOOL AGFindInterfaceIPv4(NSString *preferredIf, NSString **outIf, uint32_t *outIp, uint32_t *outMask, NSString **outMac) {
    struct ifaddrs *ifap = NULL;
    if (getifaddrs(&ifap) != 0 || !ifap) return NO;

    NSMutableDictionary<NSString *, NSString *> *macs = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSDictionary *> *v4s = [NSMutableDictionary dictionary];

    for (struct ifaddrs *ifa = ifap; ifa != NULL; ifa = ifa->ifa_next) {
        if (!ifa->ifa_name || !ifa->ifa_addr) continue;
        if (!(ifa->ifa_flags & IFF_UP) || (ifa->ifa_flags & IFF_LOOPBACK)) continue;
        NSString *name = [NSString stringWithUTF8String:ifa->ifa_name];
        if (ifa->ifa_addr->sa_family == AF_LINK) {
            struct sockaddr_dl *sdl = (struct sockaddr_dl *)ifa->ifa_addr;
            if (sdl->sdl_alen == 6) {
                const uint8_t *m = (const uint8_t *)LLADDR(sdl);
                macs[name] = [NSString stringWithFormat:@"%02x:%02x:%02x:%02x:%02x:%02x",
                              m[0], m[1], m[2], m[3], m[4], m[5]];
            }
        } else if (ifa->ifa_addr->sa_family == AF_INET && ifa->ifa_netmask) {
            uint32_t ip = ntohl(((struct sockaddr_in *)ifa->ifa_addr)->sin_addr.s_addr);
            uint32_t mask = ntohl(((struct sockaddr_in *)ifa->ifa_netmask)->sin_addr.s_addr);
            if ((ip >> 24) == 127 || (ip >> 16) == 0xA9FE) continue; // skip loopback & link-local 169.254
            v4s[name] = @{@"ip": @(ip), @"mask": @(mask)};
        }
    }
    freeifaddrs(ifap);

    NSString *chosen = nil;
    if (preferredIf.length > 0 && v4s[preferredIf]) {
        chosen = preferredIf;
    } else if (preferredIf.length == 0) {
        if (v4s[@"en0"]) chosen = @"en0";
        else if (v4s[@"bridge100"]) chosen = @"bridge100";
        else {
            for (NSString *k in [v4s.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
                if ([k hasPrefix:@"en"] || [k hasPrefix:@"bridge"]) {
                    chosen = k;
                    break;
                }
            }
        }
    }
    if (!chosen) return NO;
    NSDictionary *info = v4s[chosen];
    if (outIf) *outIf = chosen;
    if (outIp) *outIp = [info[@"ip"] unsignedIntValue];
    if (outMask) *outMask = [info[@"mask"] unsignedIntValue];
    if (outMac) *outMac = macs[chosen] ?: @"";
    return YES;
}

static NSDictionary<NSString *, NSString *> *AGBuildKnownHostnames(void) {
    NSMutableDictionary<NSString *, NSString *> *map = [NSMutableDictionary dictionary];
    NSDictionary *cfg = AGConfigLoad();

    NSDictionary *localHosts = cfg[@"local_dns"][@"hosts"];
    if ([localHosts isKindOfClass:[NSDictionary class]]) {
        for (NSString *name in localHosts) {
            NSString *ip = localHosts[name];
            if ([ip isKindOfClass:[NSString class]] && ip.length > 0 && !map[ip]) {
                map[ip] = name;
            }
        }
    }
    NSArray *staticLeases = cfg[@"network"][@"static_dhcp_leases"];
    if ([staticLeases isKindOfClass:[NSArray class]]) {
        for (NSDictionary *l in staticLeases) {
            if (![l isKindOfClass:[NSDictionary class]]) continue;
            NSString *ip = l[@"ip"];
            NSString *name = l[@"name"];
            if (ip.length > 0 && name.length > 0 && !map[ip]) {
                map[ip] = name;
            }
        }
    }
    return map;
}

@implementation AGLanScanner

- (nullable NSDictionary *)scanSubnetOnInterface:(nullable NSString *)iface
                                       timeoutMs:(int)timeoutMs
                                           error:(NSError **)error {
    double t0 = AGNowMs();
    if (timeoutMs <= 0) timeoutMs = 1500;
    if (timeoutMs < 300) timeoutMs = 300;
    if (timeoutMs > 5000) timeoutMs = 5000;

    NSString *resolvedIf = nil;
    uint32_t localIp = 0;
    uint32_t netmask = 0;
    NSString *localMac = nil;
    if (!AGFindInterfaceIPv4(iface ?: @"", &resolvedIf, &localIp, &netmask, &localMac)) {
        if (error) {
            *error = [NSError errorWithDomain:@"AGLanScanner" code:2 userInfo:@{
                NSLocalizedDescriptionKey: iface.length > 0
                    ? [NSString stringWithFormat:@"Interface %@ has no active IPv4 address", iface]
                    : @"No active LAN interface with IPv4 address found"
            }];
        }
        return nil;
    }

    int prefix = __builtin_popcount(netmask);
    uint32_t scanMask = (prefix < 24) ? 0xFFFFFF00u : netmask;
    int scanPrefix = __builtin_popcount(scanMask);
    uint32_t netAddr = localIp & scanMask;
    uint32_t bcastAddr = netAddr | (~scanMask);
    uint32_t firstHost = netAddr + 1;
    uint32_t lastHost = (bcastAddr > 0) ? (bcastAddr - 1) : netAddr;
    if (lastHost < firstHost) {
        firstHost = localIp;
        lastHost = localIp;
    }
    uint32_t hostCount = lastHost - firstHost + 1;
    if (hostCount > 254) hostCount = 254;

    // Open raw ICMP socket (daemon runs as root), fallback to SOCK_DGRAM ICMP
    BOOL isRaw = YES;
    int sock = socket(AF_INET, SOCK_RAW, IPPROTO_ICMP);
    if (sock < 0) {
        isRaw = NO;
        sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP);
    }

    uint16_t ident = (uint16_t)((getpid() ^ (uint32_t)mach_absolute_time()) & 0xFFFFu);
    NSMutableDictionary<NSNumber *, NSNumber *> *sendTimes = [NSMutableDictionary dictionaryWithCapacity:hostCount];
    NSMutableDictionary<NSNumber *, NSNumber *> *icmpRtts = [NSMutableDictionary dictionary];

    if (sock >= 0) {
        unsigned int ifidx = if_nametoindex(resolvedIf.UTF8String);
        if (ifidx > 0) {
            setsockopt(sock, IPPROTO_IP, IP_BOUND_IF, &ifidx, sizeof(ifidx));
        }
        int flags = fcntl(sock, F_GETFL, 0);
        if (flags >= 0) fcntl(sock, F_SETFL, flags | O_NONBLOCK);
        int bufSz = 262144;
        setsockopt(sock, SOL_SOCKET, SO_RCVBUF, &bufSz, sizeof(bufSz));
        setsockopt(sock, SOL_SOCKET, SO_SNDBUF, &bufSz, sizeof(bufSz));

        // Send ICMP Echo Requests in paced batches to also populate kernel ARP cache
        uint16_t seq = 1;
        for (uint32_t i = 0; i < hostCount; i++) {
            uint32_t target = firstHost + i;
            if (target == localIp) continue;

            uint8_t pkt[16];
            memset(pkt, 0, sizeof(pkt));
            pkt[0] = ICMP_ECHO;
            pkt[1] = 0;
            uint16_t idNet = htons(ident);
            uint16_t seqNet = htons(seq++);
            memcpy(pkt + 4, &idNet, 2);
            memcpy(pkt + 6, &seqNet, 2);
            memcpy(pkt + 8, "AIRG", 4);
            uint16_t cksum = AGIcmpChecksum(pkt, sizeof(pkt));
            memcpy(pkt + 2, &cksum, 2);

            struct sockaddr_in dst;
            memset(&dst, 0, sizeof(dst));
            dst.sin_family = AF_INET;
            dst.sin_addr.s_addr = htonl(target);

            sendTimes[@(target)] = @(AGNowMs());
            (void)sendto(sock, pkt, sizeof(pkt), 0, (struct sockaddr *)&dst, sizeof(dst));

            if ((i & 31) == 31) {
                usleep(2500);
            }
        }

        // Collect ICMP Echo Replies until timeout
        double deadline = AGNowMs() + (double)timeoutMs;
        uint8_t rxBuf[1024];
        while (1) {
            double rem = deadline - AGNowMs();
            if (rem <= 0) break;
            struct pollfd pfd = { .fd = sock, .events = POLLIN, .revents = 0 };
            int pr = poll(&pfd, 1, (int)rem);
            if (pr < 0 && errno == EINTR) continue;
            if (pr <= 0) break;

            for (;;) {
                struct sockaddr_in from;
                socklen_t fromLen = sizeof(from);
                ssize_t n = recvfrom(sock, rxBuf, sizeof(rxBuf), 0, (struct sockaddr *)&from, &fromLen);
                if (n <= 0) break;

                size_t icmpOff = 0;
                if (isRaw) {
                    if (n < (ssize_t)sizeof(struct ip)) continue;
                    struct ip *iph = (struct ip *)rxBuf;
                    icmpOff = (size_t)iph->ip_hl * 4;
                    if (icmpOff < 20) continue;
                }
                if ((size_t)n < icmpOff + 8) continue;
                const uint8_t *icmp = rxBuf + icmpOff;
                if (icmp[0] != ICMP_ECHOREPLY) continue;
                uint16_t rxId = 0;
                memcpy(&rxId, icmp + 4, 2);
                if (isRaw && ntohs(rxId) != ident) continue;

                uint32_t srcIp = ntohl(from.sin_addr.s_addr);
                if (srcIp < firstHost || srcIp > lastHost) continue;
                if (!icmpRtts[@(srcIp)]) {
                    NSNumber *sentAt = sendTimes[@(srcIp)];
                    double rtt = sentAt ? (AGNowMs() - sentAt.doubleValue) : 0.0;
                    if (rtt < 0.0) rtt = 0.0;
                    icmpRtts[@(srcIp)] = @(round(rtt * 10.0) / 10.0);
                }
            }
        }
        close(sock);
    }

    // Harvest kernel ARP table for resolved neighbors (catches hosts that drop ICMP)
    NSMutableDictionary<NSNumber *, NSString *> *arpMacs = [NSMutableDictionary dictionary];
    NSArray<NSDictionary *> *neighbors = AGListNeighbors(resolvedIf);
    for (NSDictionary *nb in neighbors) {
        NSString *ipStr = nb[@"ip"];
        NSString *mac = nb[@"mac"];
        if (ipStr.length == 0 || mac.length == 0) continue;
        if ([mac isEqualToString:@"(incomplete)"] || [mac isEqualToString:@"00:00:00:00:00:00"] ||
            [mac isEqualToString:@"ff:ff:ff:ff:ff:ff"]) continue;
        struct in_addr a;
        if (inet_pton(AF_INET, ipStr.UTF8String, &a) != 1) continue;
        uint32_t hIp = ntohl(a.s_addr);
        if (hIp >= firstHost && hIp <= lastHost) {
            arpMacs[@(hIp)] = mac;
        }
    }

    NSDictionary<NSString *, NSString *> *knownNames = AGBuildKnownHostnames();
    NSDictionary *aliases = AGConfigLoad()[@"clients"][@"aliases"];
    if (![aliases isKindOfClass:[NSDictionary class]]) aliases = @{};

    NSMutableSet<NSNumber *> *aliveIps = [NSMutableSet set];
    [aliveIps addObject:@(localIp)];
    [aliveIps addObjectsFromArray:icmpRtts.allKeys];
    [aliveIps addObjectsFromArray:arpMacs.allKeys];

    NSArray<NSNumber *> *sortedIps = [[aliveIps allObjects] sortedArrayUsingSelector:@selector(compare:)];
    NSMutableArray<NSDictionary *> *hosts = [NSMutableArray arrayWithCapacity:sortedIps.count];

    for (NSNumber *ipNum in sortedIps) {
        uint32_t hIp = ipNum.unsignedIntValue;
        NSString *ipStr = AGFormatIPv4(hIp);
        BOOL isSelf = (hIp == localIp);
        NSString *mac = isSelf ? (localMac ?: @"") : (arpMacs[ipNum] ?: @"");
        NSNumber *rtt = icmpRtts[ipNum];

        NSMutableArray<NSString *> *methods = [NSMutableArray array];
        if (isSelf) [methods addObject:@"self"];
        if (rtt) [methods addObject:@"icmp"];
        if (arpMacs[ipNum]) [methods addObject:@"arp"];

        NSString *name = knownNames[ipStr] ?: @"";
        if (name.length == 0 && mac.length > 0 && [aliases[mac] isKindOfClass:[NSString class]]) {
            name = aliases[mac];
        }

        NSMutableDictionary *entry = [@{
            @"ip": ipStr,
            @"mac": mac,
            @"hostname": name,
            @"is_self": @(isSelf),
            @"methods": methods
        } mutableCopy];
        if (rtt) entry[@"rtt_ms"] = rtt;
        [hosts addObject:entry];
    }

    double elapsed = round((AGNowMs() - t0) * 10.0) / 10.0;
    return @{
        @"interface": resolvedIf,
        @"local_ip": AGFormatIPv4(localIp),
        @"cidr": [NSString stringWithFormat:@"%@/%d", AGFormatIPv4(netAddr), scanPrefix],
        @"scanned_count": @(hostCount),
        @"alive_count": @(hosts.count),
        @"duration_ms": @(elapsed),
        @"hosts": hosts
    };
}

- (nullable NSDictionary *)scanPortsOnHost:(NSString *)host
                                  portSpec:(nullable NSString *)portSpec
                                 timeoutMs:(int)timeoutMs
                                     iface:(nullable NSString *)iface
                                     error:(NSError **)error {
    double t0 = AGNowMs();
    if (host.length == 0) {
        if (error) *error = [NSError errorWithDomain:@"AGLanScanner" code:3 userInfo:@{NSLocalizedDescriptionKey: @"Missing target host"}];
        return nil;
    }
    if (timeoutMs <= 0) timeoutMs = 800;
    if (timeoutMs < 200) timeoutMs = 200;
    if (timeoutMs > 5000) timeoutMs = 5000;

    NSError *specErr = nil;
    NSArray<NSNumber *> *ports = AGParsePortSpec(portSpec ?: @"", &specErr);
    if (!ports) {
        if (error) *error = specErr;
        return nil;
    }

    // Resolve host to IPv4
    struct addrinfo hints, *res = NULL;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_INET;
    hints.ai_socktype = SOCK_STREAM;
    int gai = getaddrinfo(host.UTF8String, NULL, &hints, &res);
    if (gai != 0 || !res) {
        if (error) {
            *error = [NSError errorWithDomain:@"AGLanScanner" code:4 userInfo:@{
                NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Failed to resolve host %@: %s", host, gai_strerror(gai)]
            }];
        }
        return nil;
    }
    struct sockaddr_in targetAddr;
    memcpy(&targetAddr, res->ai_addr, sizeof(targetAddr));
    freeaddrinfo(res);

    char ipBuf[INET_ADDRSTRLEN] = {0};
    inet_ntop(AF_INET, &targetAddr.sin_addr, ipBuf, sizeof(ipBuf));
    NSString *resolvedIp = [NSString stringWithUTF8String:ipBuf];

    unsigned int ifidx = (iface.length > 0) ? if_nametoindex(iface.UTF8String) : 0;

    NSMutableArray<NSDictionary *> *openPorts = [NSMutableArray array];
    NSUInteger closedCount = 0;
    NSUInteger filteredCount = 0;

    const NSUInteger batchSize = 64;
    NSUInteger total = ports.count;

    for (NSUInteger offset = 0; offset < total; offset += batchSize) {
        NSUInteger count = MIN(batchSize, total - offset);
        struct pollfd pfds[64];
        uint16_t batchPorts[64];
        double startMs[64];
        BOOL done[64];
        NSUInteger active = 0;

        for (NSUInteger i = 0; i < count; i++) {
            uint16_t port = (uint16_t)[ports[offset + i] unsignedShortValue];
            batchPorts[i] = port;
            done[i] = NO;
            pfds[i].fd = -1;
            pfds[i].events = POLLOUT;
            pfds[i].revents = 0;

            int s = socket(AF_INET, SOCK_STREAM, 0);
            if (s < 0) {
                done[i] = YES;
                filteredCount++;
                continue;
            }
            if (ifidx > 0) {
                setsockopt(s, IPPROTO_IP, IP_BOUND_IF, &ifidx, sizeof(ifidx));
            }
            int fl = fcntl(s, F_GETFL, 0);
            if (fl >= 0) fcntl(s, F_SETFL, fl | O_NONBLOCK);

            struct sockaddr_in dst = targetAddr;
            dst.sin_port = htons(port);
            startMs[i] = AGNowMs();

            int rc = connect(s, (struct sockaddr *)&dst, sizeof(dst));
            if (rc == 0) {
                double rtt = round((AGNowMs() - startMs[i]) * 10.0) / 10.0;
                [openPorts addObject:@{
                    @"port": @(port),
                    @"service": AGServiceNameForPort(port),
                    @"rtt_ms": @(rtt)
                }];
                close(s);
                done[i] = YES;
            } else if (errno == EINPROGRESS) {
                pfds[i].fd = s;
                active++;
            } else {
                if (errno == ECONNREFUSED) closedCount++;
                else filteredCount++;
                close(s);
                done[i] = YES;
            }
        }

        double deadline = AGNowMs() + (double)timeoutMs;
        while (active > 0) {
            double rem = deadline - AGNowMs();
            if (rem <= 0) break;
            int pr = poll(pfds, (nfds_t)count, (int)rem);
            if (pr < 0 && errno == EINTR) continue;
            if (pr <= 0) break;

            for (NSUInteger i = 0; i < count; i++) {
                if (done[i] || pfds[i].fd < 0) continue;
                if (pfds[i].revents & (POLLOUT | POLLERR | POLLHUP)) {
                    int soErr = 0;
                    socklen_t errLen = sizeof(soErr);
                    if (getsockopt(pfds[i].fd, SOL_SOCKET, SO_ERROR, &soErr, &errLen) == 0 && soErr == 0) {
                        double rtt = round((AGNowMs() - startMs[i]) * 10.0) / 10.0;
                        [openPorts addObject:@{
                            @"port": @(batchPorts[i]),
                            @"service": AGServiceNameForPort(batchPorts[i]),
                            @"rtt_ms": @(rtt)
                        }];
                    } else if (soErr == ECONNREFUSED) {
                        closedCount++;
                    } else {
                        filteredCount++;
                    }
                    close(pfds[i].fd);
                    pfds[i].fd = -1;
                    done[i] = YES;
                    active--;
                }
            }
        }

        for (NSUInteger i = 0; i < count; i++) {
            if (!done[i] && pfds[i].fd >= 0) {
                close(pfds[i].fd);
                pfds[i].fd = -1;
                filteredCount++;
            }
        }
    }

    [openPorts sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"port"] compare:b[@"port"]];
    }];

    double elapsed = round((AGNowMs() - t0) * 10.0) / 10.0;
    return @{
        @"host": host,
        @"resolved_ip": resolvedIp,
        @"interface": iface ?: @"",
        @"scanned_count": @(total),
        @"open_count": @(openPorts.count),
        @"closed_count": @(closedCount),
        @"filtered_count": @(filteredCount),
        @"duration_ms": @(elapsed),
        @"open_ports": openPorts
    };
}

@end
