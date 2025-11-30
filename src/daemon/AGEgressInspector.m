#import "AGEgressInspector.h"
#import "AGLog.h"
#import <arpa/inet.h>
#import <errno.h>
#import <fcntl.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <netdb.h>
#import <netinet/in.h>
#import <poll.h>
#import <sys/socket.h>
#import <sys/time.h>
#import <time.h>
#import <unistd.h>

static double AGNowMs(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1e6;
}

static double AGNowSec(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

static BOOL AGSkipDnsName(const uint8_t *resp, size_t n, size_t *ioOff) {
    size_t off = *ioOff;
    while (off < n) {
        uint8_t b = resp[off];
        if (b == 0) {
            *ioOff = off + 1;
            return YES;
        }
        if ((b & 0xC0) == 0xC0) {
            if (off + 2 > n) return NO;
            *ioOff = off + 2;
            return YES;
        }
        if ((b & 0xC0) != 0) return NO;
        off += 1 + (size_t)b;
        if (off > n) return NO;
    }
    return NO;
}

static NSString *AGLocalIPv4ForInterface(NSString *iface) {
    if (!iface.length) return nil;
    struct ifaddrs *ifap = NULL;
    if (getifaddrs(&ifap) != 0 || !ifap) return nil;
    NSString *result = nil;
    for (struct ifaddrs *ifa = ifap; ifa; ifa = ifa->ifa_next) {
        if (!ifa->ifa_name || !ifa->ifa_addr) continue;
        if (ifa->ifa_addr->sa_family != AF_INET) continue;
        if (strcmp(ifa->ifa_name, iface.UTF8String) != 0) continue;
        char buf[INET_ADDRSTRLEN] = {0};
        struct sockaddr_in *sin = (struct sockaddr_in *)ifa->ifa_addr;
        if (inet_ntop(AF_INET, &sin->sin_addr, buf, sizeof(buf))) {
            result = [NSString stringWithUTF8String:buf];
            break;
        }
    }
    freeifaddrs(ifap);
    return result;
}

static BOOL AGDnsQueryIPv4Bound(const char *host, const char *dnsServer, unsigned int ifindex,
                                int timeoutMs, struct in_addr *outAddr) {
    // Build minimal DNS A-record query
    uint8_t q[512];
    memset(q, 0, sizeof(q));
    uint16_t txid = (uint16_t)arc4random();
    q[0] = (uint8_t)(txid >> 8); q[1] = (uint8_t)(txid & 0xFF);
    q[2] = 0x01; q[3] = 0x00; // RD=1
    q[4] = 0x00; q[5] = 0x01; // QDCOUNT=1
    size_t pos = 12;
    const char *p = host;
    while (*p) {
        const char *dot = strchr(p, '.');
        size_t len = dot ? (size_t)(dot - p) : strlen(p);
        if (len == 0 || len > 63) return NO;
        if (pos + len + 6 > sizeof(q)) return NO;
        q[pos++] = (uint8_t)len;
        memcpy(q + pos, p, len);
        pos += len;
        if (!dot) break;
        p = dot + 1;
    }
    if (pos + 5 > sizeof(q)) return NO;
    q[pos++] = 0x00;
    q[pos++] = 0x00; q[pos++] = 0x01; // QTYPE=A
    q[pos++] = 0x00; q[pos++] = 0x01; // QCLASS=IN

    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) return NO;
    int fl = fcntl(fd, F_GETFL, 0);
    if (fl >= 0) fcntl(fd, F_SETFL, fl | O_NONBLOCK);
    if (ifindex > 0) {
        setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &ifindex, sizeof(ifindex));
    }
    struct sockaddr_in srv;
    memset(&srv, 0, sizeof(srv));
    srv.sin_family = AF_INET;
    srv.sin_port = htons(53);
    if (inet_pton(AF_INET, dnsServer, &srv.sin_addr) != 1) {
        close(fd);
        return NO;
    }

    if (sendto(fd, q, pos, 0, (struct sockaddr *)&srv, sizeof(srv)) != (ssize_t)pos) {
        close(fd);
        return NO;
    }

    uint8_t resp[512];
    double deadline = AGNowMs() + timeoutMs;
    ssize_t n = -1;
    while (1) {
        double rem = deadline - AGNowMs();
        if (rem <= 0) break;
        struct pollfd pfd = { .fd = fd, .events = POLLIN };
        int pr = poll(&pfd, 1, (int)rem);
        if (pr < 0 && errno == EINTR) continue;
        if (pr <= 0) break;
        n = recvfrom(fd, resp, sizeof(resp), 0, NULL, NULL);
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)) continue;
        break;
    }
    close(fd);
    if (n < 12) return NO;
    if (resp[0] != q[0] || resp[1] != q[1]) return NO;
    uint16_t ancount = (uint16_t)((resp[6] << 8) | resp[7]);
    if (ancount == 0) return NO;

    // Skip question
    size_t off = 12;
    if (!AGSkipDnsName(resp, (size_t)n, &off)) return NO;
    if (off + 4 > (size_t)n) return NO;
    off += 4; // QTYPE + QCLASS

    for (uint16_t i = 0; i < ancount && off < (size_t)n; i++) {
        if (!AGSkipDnsName(resp, (size_t)n, &off)) break;
        if (off + 10 > (size_t)n) break;
        uint16_t rtype = (uint16_t)((resp[off] << 8) | resp[off + 1]);
        uint16_t rdlen = (uint16_t)((resp[off + 8] << 8) | resp[off + 9]);
        off += 10;
        if (off + rdlen > (size_t)n) break;
        if (rtype == 1 && rdlen == 4) {
            memcpy(&outAddr->s_addr, resp + off, 4);
            return YES;
        }
        off += rdlen;
    }
    return NO;
}

static BOOL AGResolveIPv4(const char *host, uint16_t port, unsigned int ifindex, struct sockaddr_in *outAddr) {
    memset(outAddr, 0, sizeof(*outAddr));
    outAddr->sin_family = AF_INET;
    outAddr->sin_port = htons(port);

    // Direct IP literal?
    if (inet_pton(AF_INET, host, &outAddr->sin_addr) == 1) {
        return YES;
    }

    // When bound to a specific interface, resolve via direct UDP DNS on that interface
    // to bypass VPN Fake-IP (198.18.0.0/15) returned by system getaddrinfo().
    if (ifindex > 0) {
        static const char *kDnsServers[] = { "223.5.5.5", "119.29.29.29", "1.1.1.1" };
        for (size_t i = 0; i < sizeof(kDnsServers) / sizeof(kDnsServers[0]); i++) {
            if (AGDnsQueryIPv4Bound(host, kDnsServers[i], ifindex, 1200, &outAddr->sin_addr)) {
                return YES;
            }
        }
    }

    struct addrinfo hints;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_INET;
    hints.ai_socktype = SOCK_STREAM;
    struct addrinfo *res = NULL;
    if (getaddrinfo(host, NULL, &hints, &res) != 0 || !res) return NO;
    BOOL ok = NO;
    for (struct addrinfo *p = res; p; p = p->ai_next) {
        if (p->ai_family == AF_INET && p->ai_addrlen >= sizeof(struct sockaddr_in)) {
            memcpy(outAddr, p->ai_addr, sizeof(struct sockaddr_in));
            outAddr->sin_port = htons(port);
            ok = YES;
            break;
        }
    }
    freeaddrinfo(res);
    return ok;
}

static NSDictionary *AGHttpJsonGetBound(const char *host, uint16_t port, const char *path,
                                        unsigned int ifindex, int timeoutMs) {
    struct sockaddr_in addr;
    if (!AGResolveIPv4(host, port, ifindex, &addr)) return nil;

    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return nil;

    if (ifindex > 0) {
        setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &ifindex, sizeof(ifindex));
    }

    int flags = fcntl(fd, F_GETFL, 0);
    fcntl(fd, F_SETFL, flags | O_NONBLOCK);

    int rc = connect(fd, (struct sockaddr *)&addr, sizeof(addr));
    if (rc < 0 && errno != EINPROGRESS) {
        close(fd);
        return nil;
    }

    if (rc < 0) {
        double deadline = AGNowMs() + timeoutMs;
        int pr = 0;
        while (1) {
            double rem = deadline - AGNowMs();
            if (rem <= 0) { pr = 0; break; }
            struct pollfd pfd = { .fd = fd, .events = POLLOUT };
            pr = poll(&pfd, 1, (int)rem);
            if (pr < 0 && errno == EINTR) continue;
            break;
        }
        int soErr = 0;
        socklen_t soLen = sizeof(soErr);
        if (pr <= 0 || getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen) != 0 || soErr != 0) {
            close(fd);
            return nil;
        }
    }

    // Back to blocking with socket timeouts
    fcntl(fd, F_SETFL, flags);
    struct timeval tv;
    tv.tv_sec = timeoutMs / 1000;
    tv.tv_usec = (timeoutMs % 1000) * 1000;
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    char req[512];
    int reqLen = snprintf(req, sizeof(req),
                          "GET %s HTTP/1.0\r\n"
                          "Host: %s\r\n"
                          "User-Agent: AirGate/0.2\r\n"
                          "Accept: application/json\r\n"
                          "Connection: close\r\n\r\n",
                          path, host);
    if (reqLen <= 0 || (size_t)reqLen >= sizeof(req)) {
        close(fd);
        return nil;
    }

    size_t sentTotal = 0;
    while (sentTotal < (size_t)reqLen) {
        ssize_t w = send(fd, req + sentTotal, (size_t)reqLen - sentTotal, 0);
        if (w < 0) {
            if (errno == EINTR) continue;
            close(fd);
            return nil;
        }
        if (w == 0) {
            close(fd);
            return nil;
        }
        sentTotal += (size_t)w;
    }

    NSMutableData *buf = [NSMutableData data];
    char chunk[2048];
    for (;;) {
        ssize_t n = recv(fd, chunk, sizeof(chunk), 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (n == 0) break;
        [buf appendBytes:chunk length:(NSUInteger)n];
        if (buf.length > 65536) break;
    }
    close(fd);

    if (buf.length == 0) return nil;
    NSData *sep = [@"\r\n\r\n" dataUsingEncoding:NSASCIIStringEncoding];
    NSRange r = [buf rangeOfData:sep options:0 range:NSMakeRange(0, buf.length)];
    if (r.location == NSNotFound) return nil;

    NSData *headerData = [buf subdataWithRange:NSMakeRange(0, r.location)];
    NSString *headerStr = [[NSString alloc] initWithData:headerData encoding:NSASCIIStringEncoding];
    if (!headerStr) return nil;
    NSRange eol = [headerStr rangeOfString:@"\r\n"];
    NSString *statusLine = (eol.location != NSNotFound) ? [headerStr substringToIndex:eol.location] : headerStr;
    NSArray<NSString *> *statusParts = [statusLine componentsSeparatedByString:@" "];
    if (statusParts.count < 2 || ![statusParts[0] hasPrefix:@"HTTP/"]) return nil;
    NSInteger statusCode = [statusParts[1] integerValue];
    if (statusCode < 200 || statusCode >= 300) return nil;

    NSData *body = [buf subdataWithRange:NSMakeRange(NSMaxRange(r), buf.length - NSMaxRange(r))];
    if (body.length == 0) return nil;

    id obj = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
    return [obj isKindOfClass:[NSDictionary class]] ? obj : nil;
}

typedef struct {
    BOOL ok;
    char ip[INET_ADDRSTRLEN];
    uint16_t port;
} AGStunResult;

static AGStunResult AGStunProbeSocket(int fd, const char *host, uint16_t port, unsigned int ifindex, int timeoutMs) {
    AGStunResult res;
    memset(&res, 0, sizeof(res));

    struct sockaddr_in srv;
    if (!AGResolveIPv4(host, port, ifindex, &srv)) return res;

    // RFC 5389 Binding Request (20 bytes)
    uint8_t req[20];
    req[0] = 0x00; req[1] = 0x01; // Binding Request
    req[2] = 0x00; req[3] = 0x00; // Message Length = 0
    req[4] = 0x21; req[5] = 0x12; req[6] = 0xA4; req[7] = 0x42; // Magic Cookie
    arc4random_buf(req + 8, 12); // Transaction ID

    if (sendto(fd, req, sizeof(req), 0, (struct sockaddr *)&srv, sizeof(srv)) != sizeof(req)) {
        return res;
    }

    double deadline = AGNowMs() + timeoutMs;
    uint8_t resp[512];
    while (1) {
        double rem = deadline - AGNowMs();
        if (rem <= 0) break;
        struct pollfd pfd = { .fd = fd, .events = POLLIN };
        int pr = poll(&pfd, 1, (int)rem);
        if (pr < 0 && errno == EINTR) continue;
        if (pr <= 0) break;

        ssize_t n = recvfrom(fd, resp, sizeof(resp), 0, NULL, NULL);
        if (n < 0) {
            if (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) continue;
            break;
        }
        if (n < 20) continue;
        // Verify Binding Success Response (0x0101) and Transaction ID
        if (resp[0] != 0x01 || resp[1] != 0x01) continue;
        if (memcmp(resp + 8, req + 8, 12) != 0) continue;

        uint16_t msgLen = (uint16_t)((resp[2] << 8) | resp[3]);
        size_t limit = (size_t)(20 + msgLen);
        if (limit > (size_t)n) limit = (size_t)n;

        size_t pos = 20;
        while (pos + 4 <= limit) {
            uint16_t attrType = (uint16_t)((resp[pos] << 8) | resp[pos + 1]);
            uint16_t attrLen = (uint16_t)((resp[pos + 2] << 8) | resp[pos + 3]);
            pos += 4;
            if (pos + attrLen > limit) break;

            if ((attrType == 0x0020 || attrType == 0x0001) && attrLen >= 8 && resp[pos + 1] == 0x01) {
                uint16_t rawPort = (uint16_t)((resp[pos + 2] << 8) | resp[pos + 3]);
                uint32_t rawIP = 0;
                memcpy(&rawIP, resp + pos + 4, 4);
                if (attrType == 0x0020) {
                    // XOR with magic cookie
                    rawPort ^= 0x2112;
                    uint32_t cookie = htonl(0x2112A442);
                    rawIP ^= cookie;
                }
                struct in_addr ina;
                ina.s_addr = rawIP;
                if (inet_ntop(AF_INET, &ina, res.ip, sizeof(res.ip))) {
                    res.port = rawPort;
                    res.ok = YES;
                    return res;
                }
            }
            pos += (attrLen + 3) & ~3u;
        }
    }
    return res;
}

@implementation AGEgressInspector {
    NSMutableDictionary<NSString *, NSDictionary<NSString *, id> *> *_cache;
    NSMutableDictionary<NSString *, NSNumber *> *_cacheTs;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _cache = [NSMutableDictionary dictionary];
        _cacheTs = [NSMutableDictionary dictionary];
    }
    return self;
}

- (nullable NSDictionary<NSString *, id> *)cachedEgressForInterface:(nullable NSString *)iface maxAgeSec:(NSTimeInterval)maxAgeSec {
    NSString *key = iface.length ? iface : @"default";
    @synchronized (self) {
        NSDictionary<NSString *, id> *entry = _cache[key];
        NSNumber *ts = _cacheTs[key];
        if (!entry || !ts) return nil;
        if (maxAgeSec > 0 && (AGNowSec() - ts.doubleValue) > maxAgeSec) {
            return nil;
        }
        return entry;
    }
}

- (NSDictionary<NSString *, id> *)inspectInterface:(nullable NSString *)iface {
    double startMs = AGNowMs();
    unsigned int ifindex = 0;
    if (iface.length) {
        ifindex = if_nametoindex(iface.UTF8String);
        if (ifindex == 0) {
            return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"Unknown interface: %@", iface]};
        }
    }

    NSString *localIP = iface.length ? (AGLocalIPv4ForInterface(iface) ?: @"") : @"";

    // 1. Public IP + ISP/ASN/Geo via ip-api.com (bound to ifindex)
    NSDictionary *geo = AGHttpJsonGetBound("ip-api.com", 80,
                                           "/json/?fields=status,country,countryCode,regionName,city,isp,org,as,query",
                                           ifindex, 3500);
    NSString *publicIP = @"";
    NSString *isp = @"";
    NSString *org = @"";
    NSString *asn = @"";
    NSString *country = @"";
    NSString *countryCode = @"";
    NSString *region = @"";
    NSString *city = @"";
    if ([geo[@"status"] isEqualToString:@"success"]) {
        if ([geo[@"query"] isKindOfClass:[NSString class]]) publicIP = geo[@"query"];
        if ([geo[@"isp"] isKindOfClass:[NSString class]]) isp = geo[@"isp"];
        if ([geo[@"org"] isKindOfClass:[NSString class]]) org = geo[@"org"];
        if ([geo[@"as"] isKindOfClass:[NSString class]]) asn = geo[@"as"];
        if ([geo[@"country"] isKindOfClass:[NSString class]]) country = geo[@"country"];
        if ([geo[@"countryCode"] isKindOfClass:[NSString class]]) countryCode = geo[@"countryCode"];
        if ([geo[@"regionName"] isKindOfClass:[NSString class]]) region = geo[@"regionName"];
        if ([geo[@"city"] isKindOfClass:[NSString class]]) city = geo[@"city"];
    }

    // 2. STUN NAT mapping check from one shared local UDP socket
    NSString *natType = @"UDP Blocked / Unreachable";
    NSString *mappedIP = @"";
    NSInteger mappedPort = 0;
    NSInteger stunOkCount = 0;
    uint16_t localPort = 0;
    NSMutableArray<NSDictionary *> *stunResults = [NSMutableArray array];

    int ufd = socket(AF_INET, SOCK_DGRAM, 0);
    if (ufd >= 0) {
        int ufl = fcntl(ufd, F_GETFL, 0);
        if (ufl >= 0) fcntl(ufd, F_SETFL, ufl | O_NONBLOCK);
        if (ifindex > 0) {
            setsockopt(ufd, IPPROTO_IP, IP_BOUND_IF, &ifindex, sizeof(ifindex));
        }
        struct sockaddr_in bindAddr;
        memset(&bindAddr, 0, sizeof(bindAddr));
        bindAddr.sin_family = AF_INET;
        bindAddr.sin_addr.s_addr = INADDR_ANY;
        bindAddr.sin_port = 0;
        if (bind(ufd, (struct sockaddr *)&bindAddr, sizeof(bindAddr)) == 0) {
            struct sockaddr_in localSin;
            socklen_t lLen = sizeof(localSin);
            if (getsockname(ufd, (struct sockaddr *)&localSin, &lLen) == 0) {
                localPort = ntohs(localSin.sin_port);
            }

            static const struct { const char *host; uint16_t port; } kStunServers[] = {
                { "stun.miwifi.com", 3478 },
                { "stun.chat.bilibili.com", 3478 },
                { "stun.hitv.com", 3478 },
                { "stun.cloudflare.com", 3478 },
                { "stun.l.google.com", 19302 },
            };

            AGStunResult r[2];
            memset(r, 0, sizeof(r));
            for (size_t i = 0; i < sizeof(kStunServers) / sizeof(kStunServers[0]) && stunOkCount < 2; i++) {
                AGStunResult sr = AGStunProbeSocket(ufd, kStunServers[i].host, kStunServers[i].port, ifindex, 1200);
                if (sr.ok) {
                    r[stunOkCount] = sr;
                    stunOkCount++;
                    [stunResults addObject:@{
                        @"server": [NSString stringWithFormat:@"%s:%u", kStunServers[i].host, kStunServers[i].port],
                        @"mapped_ip": [NSString stringWithUTF8String:sr.ip],
                        @"mapped_port": @(sr.port),
                    }];
                }
            }

            if (stunOkCount >= 1) {
                mappedIP = [NSString stringWithUTF8String:r[0].ip];
                mappedPort = r[0].port;
                if (!publicIP.length) publicIP = mappedIP;

                if (localIP.length && [localIP isEqualToString:mappedIP] && localPort == r[0].port) {
                    natType = @"Open Internet (No NAT)";
                } else if (stunOkCount >= 2) {
                    BOOL sameIP = (strcmp(r[0].ip, r[1].ip) == 0);
                    BOOL samePort = (r[0].port == r[1].port);
                    if (sameIP && samePort) {
                        natType = @"Cone NAT (Endpoint-Independent)";
                    } else {
                        natType = @"Symmetric NAT (Endpoint-Dependent)";
                    }
                } else {
                    natType = @"NAT Detected (Single STUN)";
                }
            }
        }
        close(ufd);
    }

    double elapsedMs = AGNowMs() - startMs;
    NSDictionary<NSString *, id> *result = @{
        @"ok": @(publicIP.length > 0 || stunOkCount > 0),
        @"interface": iface.length ? iface : @"default",
        @"local_ip": localIP,
        @"public_ip": publicIP,
        @"isp": isp,
        @"org": org,
        @"asn": asn,
        @"country": country,
        @"country_code": countryCode,
        @"region": region,
        @"city": city,
        @"nat_type": natType,
        @"stun_mapped_ip": mappedIP,
        @"stun_mapped_port": @(mappedPort),
        @"stun_servers_ok": @(stunOkCount),
        @"stun_probes": stunResults,
        @"elapsed_ms": @(round(elapsedMs * 10.0) / 10.0),
        @"cached_at": @((long long)time(NULL)),
    };
    if ([result[@"ok"] boolValue]) {
        NSString *key = iface.length ? iface : @"default";
        @synchronized (self) {
            _cache[key] = result;
            _cacheTs[key] = @(AGNowSec());
        }
    }
    return result;
}

@end
