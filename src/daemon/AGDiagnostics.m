#import "AGDiagnostics.h"
#import "AGLog.h"
#import <arpa/inet.h>
#import <errno.h>
#import <fcntl.h>
#import <ifaddrs.h>
#import <math.h>
#import <net/if.h>
#import <netdb.h>
#import <netinet/in.h>
#import <netinet/ip.h>
#import <netinet/ip_icmp.h>
#import <poll.h>
#import <sys/socket.h>
#import <time.h>
#import <unistd.h>

static double AGDiagNowMs(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1e6;
}

static uint16_t AGIcmpChecksum(const void *buf, size_t len) {
    const uint16_t *data = (const uint16_t *)buf;
    uint32_t sum = 0;
    while (len > 1) {
        sum += *data++;
        len -= 2;
    }
    if (len == 1) {
        sum += *(const uint8_t *)data;
    }
    sum = (sum >> 16) + (sum & 0xFFFF);
    sum += (sum >> 16);
    return (uint16_t)(~sum);
}

static BOOL AGDiagResolveIPv4(NSString *host, struct sockaddr_in *outAddr, NSString **outIP) {
    if (!host.length) return NO;
    struct addrinfo hints;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_INET;
    hints.ai_socktype = SOCK_RAW;
    struct addrinfo *res = NULL;
    if (getaddrinfo(host.UTF8String, NULL, &hints, &res) != 0 || !res) return NO;
    BOOL ok = NO;
    for (struct addrinfo *p = res; p; p = p->ai_next) {
        if (p->ai_family == AF_INET && p->ai_addrlen >= sizeof(struct sockaddr_in)) {
            memcpy(outAddr, p->ai_addr, sizeof(struct sockaddr_in));
            char ipBuf[INET_ADDRSTRLEN] = {0};
            if (inet_ntop(AF_INET, &outAddr->sin_addr, ipBuf, sizeof(ipBuf))) {
                if (outIP) *outIP = [NSString stringWithUTF8String:ipBuf];
            }
            ok = YES;
            break;
        }
    }
    freeaddrinfo(res);
    return ok;
}

static NSString *AGBroadcastForInterface(NSString *iface) {
    if (!iface.length) return nil;
    struct ifaddrs *ifap = NULL;
    if (getifaddrs(&ifap) != 0 || !ifap) return nil;
    NSString *bcast = nil;
    for (struct ifaddrs *ifa = ifap; ifa; ifa = ifa->ifa_next) {
        if (!ifa->ifa_name || !ifa->ifa_addr) continue;
        if (ifa->ifa_addr->sa_family != AF_INET) continue;
        if (strcmp(ifa->ifa_name, iface.UTF8String) != 0) continue;
        if ((ifa->ifa_flags & IFF_BROADCAST) && ifa->ifa_dstaddr && ifa->ifa_dstaddr->sa_family == AF_INET) {
            char buf[INET_ADDRSTRLEN] = {0};
            struct sockaddr_in *sin = (struct sockaddr_in *)ifa->ifa_dstaddr;
            if (inet_ntop(AF_INET, &sin->sin_addr, buf, sizeof(buf))) {
                bcast = [NSString stringWithUTF8String:buf];
                break;
            }
        }
    }
    freeifaddrs(ifap);
    return bcast;
}

@implementation AGDiagnostics

- (NSDictionary<NSString *, id> *)pingHost:(NSString *)host
                                 interface:(nullable NSString *)iface
                                     count:(NSInteger)count
                                intervalMs:(NSInteger)intervalMs
                                 timeoutMs:(NSInteger)timeoutMs {
    if (!host.length) {
        return @{@"ok": @NO, @"error": @"host is required"};
    }
    if (count <= 0) count = 4;
    if (count > 20) count = 20;
    if (intervalMs <= 0) intervalMs = 250;
    if (intervalMs < 50) intervalMs = 50;
    if (intervalMs > 2000) intervalMs = 2000;
    if (timeoutMs <= 0) timeoutMs = 1500;
    if (timeoutMs < 200) timeoutMs = 200;
    if (timeoutMs > 5000) timeoutMs = 5000;

    unsigned int ifindex = 0;
    if (iface.length) {
        ifindex = if_nametoindex(iface.UTF8String);
        if (ifindex == 0) {
            return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"Unknown interface: %@", iface]};
        }
    }

    struct sockaddr_in dst;
    NSString *resolvedIP = nil;
    if (!AGDiagResolveIPv4(host, &dst, &resolvedIP)) {
        return @{@"ok": @NO, @"host": host, @"error": @"DNS resolution failed"};
    }

    int fd = socket(AF_INET, SOCK_RAW, IPPROTO_ICMP);
    if (fd < 0) {
        return @{@"ok": @NO, @"host": host, @"error": [NSString stringWithFormat:@"socket failed: %s", strerror(errno)]};
    }
    int fdFlags = fcntl(fd, F_GETFL, 0);
    if (fdFlags >= 0) fcntl(fd, F_SETFL, fdFlags | O_NONBLOCK);
    if (ifindex > 0) {
        setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &ifindex, sizeof(ifindex));
    }

    uint16_t icmpID = (uint16_t)((getpid() ^ arc4random()) & 0xFFFF);
    if (icmpID == 0) icmpID = 0x4147;

    NSMutableArray<NSDictionary *> *replies = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
    NSInteger sent = 0, received = 0;
    double minRtt = 1e9, maxRtt = 0.0, sumRtt = 0.0;
    double prevRtt = -1.0, jitterSum = 0.0;
    NSInteger jitterCount = 0;

    uint8_t pkt[64];
    uint8_t rx[1024];

    for (NSInteger seq = 1; seq <= count; seq++) {
        memset(pkt, 0, sizeof(pkt));
        struct icmp *icp = (struct icmp *)pkt;
        icp->icmp_type = ICMP_ECHO;
        icp->icmp_code = 0;
        icp->icmp_id = htons(icmpID);
        icp->icmp_seq = htons((uint16_t)seq);
        for (size_t i = 8; i < sizeof(pkt); i++) pkt[i] = (uint8_t)(i & 0xFF);
        icp->icmp_cksum = AGIcmpChecksum(pkt, sizeof(pkt));

        double t0 = AGDiagNowMs();
        ssize_t wr = sendto(fd, pkt, sizeof(pkt), 0, (struct sockaddr *)&dst, sizeof(dst));
        sent++;

        BOOL gotReply = NO;
        double rttMs = 0.0;
        int ttl = 0;

        if (wr == (ssize_t)sizeof(pkt)) {
            double deadline = t0 + timeoutMs;
            while (1) {
                double rem = deadline - AGDiagNowMs();
                if (rem <= 0) break;
                struct pollfd pfd = { .fd = fd, .events = POLLIN };
                int pr = poll(&pfd, 1, (int)rem);
                if (pr < 0 && errno == EINTR) continue;
                if (pr <= 0) break;

                struct sockaddr_in from;
                socklen_t fromLen = sizeof(from);
                ssize_t n = recvfrom(fd, rx, sizeof(rx), 0, (struct sockaddr *)&from, &fromLen);
                if (n < 0) {
                    if (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) continue;
                    break;
                }
                if (n < (ssize_t)(sizeof(struct ip) + 8)) continue;

                struct ip *ipHdr = (struct ip *)rx;
                size_t ipHdrLen = (size_t)ipHdr->ip_hl * 4;
                if (ipHdrLen < 20 || (size_t)n < ipHdrLen + 8) continue;

                struct icmp *ricmp = (struct icmp *)(rx + ipHdrLen);
                if (ricmp->icmp_type == ICMP_ECHOREPLY &&
                    ntohs(ricmp->icmp_id) == icmpID &&
                    ntohs(ricmp->icmp_seq) == (uint16_t)seq) {
                    rttMs = AGDiagNowMs() - t0;
                    ttl = ipHdr->ip_ttl;
                    gotReply = YES;
                    break;
                }
            }
        }

        if (gotReply) {
            received++;
            if (rttMs < minRtt) minRtt = rttMs;
            if (rttMs > maxRtt) maxRtt = rttMs;
            sumRtt += rttMs;
            if (prevRtt >= 0.0) {
                jitterSum += fabs(rttMs - prevRtt);
                jitterCount++;
            }
            prevRtt = rttMs;
            [replies addObject:@{
                @"seq": @(seq),
                @"ok": @YES,
                @"rtt_ms": @(round(rttMs * 100.0) / 100.0),
                @"ttl": @(ttl),
            }];
        } else {
            [replies addObject:@{
                @"seq": @(seq),
                @"ok": @NO,
            }];
        }

        if (seq < count) {
            double elapsed = AGDiagNowMs() - t0;
            double waitMs = (double)intervalMs - elapsed;
            if (waitMs > 5.0) {
                usleep((useconds_t)(waitMs * 1000.0));
            }
        }
    }

    close(fd);

    double lossPct = sent > 0 ? ((double)(sent - received) * 100.0 / (double)sent) : 100.0;
    double avgRtt = received > 0 ? (sumRtt / (double)received) : 0.0;
    double jitterMs = jitterCount > 0 ? (jitterSum / (double)jitterCount) : 0.0;

    return @{
        @"ok": @(received > 0),
        @"host": host,
        @"resolved_ip": resolvedIP ?: @"",
        @"interface": iface.length ? iface : @"default",
        @"sent": @(sent),
        @"received": @(received),
        @"loss_pct": @(round(lossPct * 10.0) / 10.0),
        @"min_ms": @(received > 0 ? round(minRtt * 100.0) / 100.0 : 0.0),
        @"avg_ms": @(received > 0 ? round(avgRtt * 100.0) / 100.0 : 0.0),
        @"max_ms": @(received > 0 ? round(maxRtt * 100.0) / 100.0 : 0.0),
        @"jitter_ms": @(jitterCount > 0 ? round(jitterMs * 100.0) / 100.0 : 0.0),
        @"replies": replies,
    };
}

- (NSDictionary<NSString *, id> *)tracerouteHost:(NSString *)host
                                       interface:(nullable NSString *)iface
                                         maxHops:(NSInteger)maxHops
                                       timeoutMs:(NSInteger)timeoutMs {
    if (!host.length) {
        return @{@"ok": @NO, @"error": @"host is required"};
    }
    if (maxHops <= 0) maxHops = 20;
    if (maxHops > 30) maxHops = 30;
    if (timeoutMs <= 0) timeoutMs = 1000;
    if (timeoutMs < 300) timeoutMs = 300;
    if (timeoutMs > 3000) timeoutMs = 3000;

    unsigned int ifindex = 0;
    if (iface.length) {
        ifindex = if_nametoindex(iface.UTF8String);
        if (ifindex == 0) {
            return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"Unknown interface: %@", iface]};
        }
    }

    struct sockaddr_in dst;
    NSString *resolvedIP = nil;
    if (!AGDiagResolveIPv4(host, &dst, &resolvedIP)) {
        return @{@"ok": @NO, @"host": host, @"error": @"DNS resolution failed"};
    }

    int fd = socket(AF_INET, SOCK_RAW, IPPROTO_ICMP);
    if (fd < 0) {
        return @{@"ok": @NO, @"host": host, @"error": [NSString stringWithFormat:@"socket failed: %s", strerror(errno)]};
    }
    int fdFlags = fcntl(fd, F_GETFL, 0);
    if (fdFlags >= 0) fcntl(fd, F_SETFL, fdFlags | O_NONBLOCK);
    if (ifindex > 0) {
        setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &ifindex, sizeof(ifindex));
    }

    uint16_t icmpID = (uint16_t)((getpid() ^ arc4random()) & 0xFFFF);
    if (icmpID == 0) icmpID = 0x5452;

    NSMutableArray<NSDictionary *> *hops = [NSMutableArray array];
    BOOL reached = NO;
    NSInteger consecutiveTimeouts = 0;

    uint8_t pkt[40];
    uint8_t rx[1024];

    for (NSInteger ttl = 1; ttl <= maxHops; ttl++) {
        int ttlVal = (int)ttl;
        setsockopt(fd, IPPROTO_IP, IP_TTL, &ttlVal, sizeof(ttlVal));

        memset(pkt, 0, sizeof(pkt));
        struct icmp *icp = (struct icmp *)pkt;
        icp->icmp_type = ICMP_ECHO;
        icp->icmp_code = 0;
        icp->icmp_id = htons(icmpID);
        icp->icmp_seq = htons((uint16_t)ttl);
        icp->icmp_cksum = AGIcmpChecksum(pkt, sizeof(pkt));

        double t0 = AGDiagNowMs();
        ssize_t wr = sendto(fd, pkt, sizeof(pkt), 0, (struct sockaddr *)&dst, sizeof(dst));

        BOOL gotHop = NO;
        NSString *hopIP = @"*";
        double rttMs = 0.0;

        if (wr == (ssize_t)sizeof(pkt)) {
            double deadline = t0 + timeoutMs;
            while (1) {
                double rem = deadline - AGDiagNowMs();
                if (rem <= 0) break;
                struct pollfd pfd = { .fd = fd, .events = POLLIN };
                int pr = poll(&pfd, 1, (int)rem);
                if (pr < 0 && errno == EINTR) continue;
                if (pr <= 0) break;

                struct sockaddr_in from;
                socklen_t fromLen = sizeof(from);
                ssize_t n = recvfrom(fd, rx, sizeof(rx), 0, (struct sockaddr *)&from, &fromLen);
                if (n < 0) {
                    if (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) continue;
                    break;
                }
                if (n < (ssize_t)(sizeof(struct ip) + 8)) continue;

                struct ip *ipHdr = (struct ip *)rx;
                size_t ipHdrLen = (size_t)ipHdr->ip_hl * 4;
                if (ipHdrLen < 20 || (size_t)n < ipHdrLen + 8) continue;

                struct icmp *ricmp = (struct icmp *)(rx + ipHdrLen);
                if (ricmp->icmp_type == ICMP_ECHOREPLY &&
                    ntohs(ricmp->icmp_id) == icmpID &&
                    ntohs(ricmp->icmp_seq) == (uint16_t)ttl) {
                    rttMs = AGDiagNowMs() - t0;
                    char ipBuf[INET_ADDRSTRLEN] = {0};
                    inet_ntop(AF_INET, &from.sin_addr, ipBuf, sizeof(ipBuf));
                    hopIP = [NSString stringWithUTF8String:ipBuf];
                    gotHop = YES;
                    reached = YES;
                    break;
                }
                if (ricmp->icmp_type == ICMP_TIMXCEED || ricmp->icmp_type == ICMP_UNREACH) {
                    // Inner IP header starts at offset ipHdrLen + 8
                    size_t innerOff = ipHdrLen + 8;
                    if ((size_t)n < innerOff + 20) continue;
                    struct ip *innerIP = (struct ip *)(rx + innerOff);
                    size_t innerIPLen = (size_t)innerIP->ip_hl * 4;
                    if (innerIP->ip_p != IPPROTO_ICMP || innerIPLen < 20 || (size_t)n < innerOff + innerIPLen + 8) continue;
                    struct icmp *innerIcmp = (struct icmp *)(rx + innerOff + innerIPLen);
                    if (ntohs(innerIcmp->icmp_id) == icmpID &&
                        ntohs(innerIcmp->icmp_seq) == (uint16_t)ttl) {
                        rttMs = AGDiagNowMs() - t0;
                        char ipBuf[INET_ADDRSTRLEN] = {0};
                        inet_ntop(AF_INET, &from.sin_addr, ipBuf, sizeof(ipBuf));
                        hopIP = [NSString stringWithUTF8String:ipBuf];
                        gotHop = YES;
                        if (ricmp->icmp_type == ICMP_UNREACH &&
                            from.sin_addr.s_addr == dst.sin_addr.s_addr) {
                            reached = YES;
                        }
                        break;
                    }
                }
            }
        }

        if (gotHop) {
            consecutiveTimeouts = 0;
            [hops addObject:@{
                @"hop": @(ttl),
                @"ip": hopIP,
                @"rtt_ms": @(round(rttMs * 100.0) / 100.0),
                @"timeout": @NO,
            }];
            if (reached) break;
        } else {
            consecutiveTimeouts++;
            [hops addObject:@{
                @"hop": @(ttl),
                @"ip": @"*",
                @"timeout": @YES,
            }];
            if (ttl >= 8 && consecutiveTimeouts >= 4) {
                break;
            }
        }
    }

    close(fd);
    return @{
        @"ok": @YES,
        @"host": host,
        @"resolved_ip": resolvedIP ?: @"",
        @"interface": iface.length ? iface : @"default",
        @"reached": @(reached),
        @"hop_count": @(hops.count),
        @"hops": hops,
    };
}

- (NSDictionary<NSString *, id> *)sendWakeOnLanMac:(NSString *)mac
                                         interface:(nullable NSString *)iface
                                         broadcast:(nullable NSString *)broadcast
                                              port:(NSInteger)port {
    if (!mac.length) {
        return @{@"ok": @NO, @"error": @"mac is required"};
    }
    NSString *norm = [[mac stringByReplacingOccurrencesOfString:@"-" withString:@":"] lowercaseString];
    NSArray<NSString *> *parts = [norm componentsSeparatedByString:@":"];
    if (parts.count != 6) {
        return @{@"ok": @NO, @"error": @"Invalid MAC format (expected AA:BB:CC:DD:EE:FF)"};
    }
    uint8_t macBytes[6];
    for (int i = 0; i < 6; i++) {
        unsigned int v = 0;
        NSScanner *sc = [NSScanner scannerWithString:parts[i]];
        if (![sc scanHexInt:&v] || !sc.isAtEnd || v > 0xFF) {
            return @{@"ok": @NO, @"error": @"Invalid hex byte in MAC"};
        }
        macBytes[i] = (uint8_t)v;
    }

    if (port <= 0 || port > 65535) port = 9;

    NSString *targetIface = iface.length ? iface : nil;
    unsigned int ifindex = 0;
    if (targetIface.length) {
        ifindex = if_nametoindex(targetIface.UTF8String);
        if (ifindex == 0) {
            return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"Unknown interface: %@", targetIface]};
        }
    }

    NSString *targetBroadcast = broadcast.length ? broadcast : nil;
    if (!targetBroadcast.length && targetIface.length) {
        targetBroadcast = AGBroadcastForInterface(targetIface);
    }
    if (!targetBroadcast.length) {
        targetBroadcast = @"255.255.255.255";
    }

    struct sockaddr_in dst;
    memset(&dst, 0, sizeof(dst));
    dst.sin_family = AF_INET;
    dst.sin_port = htons((uint16_t)port);
    if (inet_pton(AF_INET, targetBroadcast.UTF8String, &dst.sin_addr) != 1) {
        return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"Invalid broadcast IP: %@", targetBroadcast]};
    }

    // Magic packet: 6x 0xFF + 16x 6-byte MAC = 102 bytes
    uint8_t magic[102];
    memset(magic, 0xFF, 6);
    for (int i = 0; i < 16; i++) {
        memcpy(magic + 6 + i * 6, macBytes, 6);
    }

    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) {
        return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"socket failed: %s", strerror(errno)]};
    }
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &one, sizeof(one));
    if (ifindex > 0) {
        setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &ifindex, sizeof(ifindex));
    }

    ssize_t sent = sendto(fd, magic, sizeof(magic), 0, (struct sockaddr *)&dst, sizeof(dst));
    int err = errno;
    close(fd);

    if (sent != sizeof(magic)) {
        return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"sendto failed: %s", strerror(err)]};
    }

    return @{
        @"ok": @YES,
        @"sent": @YES,
        @"mac": norm,
        @"interface": targetIface.length ? targetIface : @"default",
        @"broadcast": targetBroadcast,
        @"port": @(port),
        @"bytes": @(102),
    };
}

@end
