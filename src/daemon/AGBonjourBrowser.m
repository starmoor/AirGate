#import "AGBonjourBrowser.h"
#import "AGConfig.h"
#import "AGLog.h"
#import <arpa/inet.h>
#import <net/if.h>
#import <net/if_dl.h>
#import <netinet/in.h>
#import <poll.h>
#import <sys/socket.h>
#import <time.h>
#import <unistd.h>

static NSString *const kAGBonjourGroup = @"224.0.0.251";
static const uint16_t kAGBonjourPort = 5353;

static uint64_t AGBonjourNowMs(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000ULL + (uint64_t)(ts.tv_nsec / 1000000ULL);
}

static NSString *AGNormalizeDomain(NSString *name) {
    if (name.length == 0) return @"";
    NSString *s = [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    while ([s hasSuffix:@"."]) {
        s = [s substringToIndex:s.length - 1];
    }
    return s;
}

static NSString *AGNormalizeServiceType(NSString *raw) {
    NSString *s = AGNormalizeDomain(raw);
    if (s.length == 0) return nil;
    if (![s.lowercaseString hasSuffix:@".local"]) {
        s = [s stringByAppendingString:@".local"];
    }
    return s;
}

static BOOL AGParseDnsName(const uint8_t *buf, size_t len, size_t offset,
                           NSString **outName, size_t *outNextOffset) {
    NSMutableArray<NSString *> *labels = [NSMutableArray array];
    size_t pos = offset;
    size_t endOffset = 0;
    size_t uncompressedLen = 0;
    BOOL jumped = NO;
    BOOL terminated = NO;
    int jumps = 0;

    while (pos < len) {
        uint8_t c = buf[pos];
        if (c == 0) {
            if (!jumped) endOffset = pos + 1;
            terminated = YES;
            break;
        }
        if ((c & 0xC0) == 0xC0) {
            if (pos + 1 >= len) return NO;
            uint16_t ptr = (uint16_t)(((c & 0x3F) << 8) | buf[pos + 1]);
            if (ptr >= len || ++jumps > 16) return NO;
            if (!jumped) {
                endOffset = pos + 2;
                jumped = YES;
            }
            pos = ptr;
            continue;
        }
        if ((c & 0xC0) != 0) return NO;
        pos++;
        if (pos + c > len) return NO;
        uncompressedLen += (size_t)c + 1;
        if (uncompressedLen > 255) return NO;
        NSString *label = [[NSString alloc] initWithBytes:buf + pos length:c encoding:NSUTF8StringEncoding];
        if (!label) {
            label = [[NSString alloc] initWithBytes:buf + pos length:c encoding:NSISOLatin1StringEncoding] ?: @"";
        }
        [labels addObject:label];
        pos += c;
    }

    if (!terminated) return NO;
    if (outName) *outName = [labels componentsJoinedByString:@"."];
    if (outNextOffset) *outNextOffset = endOffset;
    return YES;
}

static NSData *AGBuildMdnsQuery(NSString *qname, uint16_t qtype, uint16_t txId) {
    NSString *clean = AGNormalizeDomain(qname);
    if (clean.length == 0) return nil;

    NSMutableData *pkt = [NSMutableData dataWithLength:12];
    uint8_t *hdr = (uint8_t *)pkt.mutableBytes;
    hdr[0] = (uint8_t)(txId >> 8);
    hdr[1] = (uint8_t)(txId & 0xFF);
    // Standard query, QDCOUNT = 1
    hdr[4] = 0;
    hdr[5] = 1;

    NSArray<NSString *> *parts = [clean componentsSeparatedByString:@"."];
    for (NSString *part in parts) {
        NSData *utf8 = [part dataUsingEncoding:NSUTF8StringEncoding];
        if (utf8.length == 0 || utf8.length > 63) return nil;
        uint8_t l = (uint8_t)utf8.length;
        [pkt appendBytes:&l length:1];
        [pkt appendData:utf8];
    }
    uint8_t zero = 0;
    [pkt appendBytes:&zero length:1];

    // QTYPE + QCLASS (IN with QU bit 0x8001 for unicast reply)
    uint8_t tail[4] = {
        (uint8_t)(qtype >> 8), (uint8_t)(qtype & 0xFF),
        0x80, 0x01
    };
    [pkt appendBytes:tail length:4];
    return pkt;
}

@implementation AGBonjourBrowser

+ (NSArray<NSString *> *)defaultServiceTypes {
    return @[
        @"_airplay._tcp.local",
        @"_raop._tcp.local",
        @"_hap._tcp.local",
        @"_matter._tcp.local",
        @"_matterc._udp.local",
        @"_smb._tcp.local",
        @"_ssh._tcp.local",
        @"_http._tcp.local",
        @"_ipp._tcp.local"
    ];
}

- (NSDictionary *)browseWithTypes:(NSArray<NSString *> *)types timeoutMs:(NSInteger)timeoutMs {
    if (timeoutMs <= 0) timeoutMs = 1500;
    if (timeoutMs < 500) timeoutMs = 500;
    if (timeoutMs > 5000) timeoutMs = 5000;

    NSMutableArray<NSString *> *serviceTypes = [NSMutableArray array];
    if (types.count > 0) {
        for (id item in types) {
            if ([item isKindOfClass:[NSString class]]) {
                NSString *norm = AGNormalizeServiceType(item);
                if (norm.length > 0 && ![serviceTypes containsObject:norm]) {
                    [serviceTypes addObject:norm];
                }
            }
        }
    }
    if (serviceTypes.count == 0) {
        [serviceTypes addObjectsFromArray:[AGBonjourBrowser defaultServiceTypes]];
    }

    // Collect active LAN/Wi-Fi/USB multicast-capable interfaces
    NSArray<NSDictionary *> *ifaces = AGListInterfaces();
    NSMutableArray<NSDictionary *> *activeIfs = [NSMutableArray array];
    NSMutableDictionary<NSNumber *, NSString *> *idxToName = [NSMutableDictionary dictionary];

    for (NSDictionary *info in ifaces) {
        NSString *name = info[@"name"];
        NSString *kind = info[@"kind"];
        NSString *v4 = info[@"ipv4"];
        if (![info[@"up"] boolValue] || ![info[@"running"] boolValue] || v4.length == 0) continue;
        if ([v4 hasPrefix:@"127."] || [v4 hasPrefix:@"169.254."]) continue;
        if (!([kind isEqualToString:@"wifi"] || [kind isEqualToString:@"bridge"] || [kind isEqualToString:@"usb"])) {
            continue;
        }
        unsigned int idx = if_nametoindex(name.UTF8String);
        struct in_addr addr;
        if (idx > 0 && inet_pton(AF_INET, v4.UTF8String, &addr) == 1) {
            [activeIfs addObject:@{ @"name": name, @"ipv4": v4, @"idx": @(idx) }];
            idxToName[@(idx)] = name;
        }
    }

    if (activeIfs.count == 0) {
        return @{
            @"services": @[],
            @"count": @0,
            @"interfaces": @[],
            @"queried_types": serviceTypes,
            @"duration_ms": @0
        };
    }

    int fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (fd < 0) {
        AGLog(@"Bonjour browser socket() failed: %s", strerror(errno));
        return @{
            @"services": @[],
            @"count": @0,
            @"error": [NSString stringWithUTF8String:strerror(errno)]
        };
    }

    int one = 1;
    unsigned char ttl = 255;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    setsockopt(fd, IPPROTO_IP, IP_RECVIF, &one, sizeof(one));
    setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, sizeof(ttl));

    // Bind ephemeral port: per RFC 6762 §6.7, responders send direct unicast replies to our port.
    struct sockaddr_in bindAddr;
    memset(&bindAddr, 0, sizeof(bindAddr));
    bindAddr.sin_family = AF_INET;
    bindAddr.sin_port = htons(0);
    bindAddr.sin_addr.s_addr = htonl(INADDR_ANY);
    if (bind(fd, (struct sockaddr *)&bindAddr, sizeof(bindAddr)) < 0) {
        close(fd);
        return @{ @"services": @[], @"count": @0, @"error": @"bind failed" };
    }

    struct sockaddr_in mcastDst;
    memset(&mcastDst, 0, sizeof(mcastDst));
    mcastDst.sin_family = AF_INET;
    mcastDst.sin_port = htons(kAGBonjourPort);
    inet_pton(AF_INET, kAGBonjourGroup.UTF8String, &mcastDst.sin_addr);

    __block uint16_t txSeq = 1;
    void (^sendQueryAllIfs)(NSString *, uint16_t) = ^(NSString *qname, uint16_t qtype) {
        NSData *pkt = AGBuildMdnsQuery(qname, qtype, txSeq++);
        if (!pkt) return;
        for (NSDictionary *ifInfo in activeIfs) {
            struct in_addr outAddr;
            inet_pton(AF_INET, [ifInfo[@"ipv4"] UTF8String], &outAddr);
            if (setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &outAddr, sizeof(outAddr)) == 0) {
                sendto(fd, pkt.bytes, pkt.length, 0, (struct sockaddr *)&mcastDst, sizeof(mcastDst));
            }
        }
    };

    // Parsed DNS-SD tables
    // instanceFull (lowercased) -> { full_name, name, type, interface }
    NSMutableDictionary<NSString *, NSMutableDictionary *> *instances = [NSMutableDictionary dictionary];
    // instanceFull (lowercased) -> { host, port }
    NSMutableDictionary<NSString *, NSDictionary *> *srvMap = [NSMutableDictionary dictionary];
    // instanceFull (lowercased) -> @[ "k=v", ... ]
    NSMutableDictionary<NSString *, NSArray<NSString *> *> *txtMap = [NSMutableDictionary dictionary];
    // host (lowercased) -> ipv4
    NSMutableDictionary<NSString *, NSString *> *aMap = [NSMutableDictionary dictionary];
    // host (lowercased) -> ipv6
    NSMutableDictionary<NSString *, NSString *> *aaaaMap = [NSMutableDictionary dictionary];

    uint64_t startMs = AGBonjourNowMs();
    uint64_t endMs = startMs + (uint64_t)timeoutMs;
    uint64_t pass2At = startMs + (uint64_t)MIN(450, timeoutMs / 3);
    BOOL pass2Sent = NO;

    // Pass 1: PTR queries for all requested service types
    for (NSString *stype in serviceTypes) {
        sendQueryAllIfs(stype, 12); // PTR
    }

    uint8_t buf[9000];
    uint8_t cbuf[256];

    while (1) {
        uint64_t now = AGBonjourNowMs();
        if (now >= endMs) break;

        if (!pass2Sent && now >= pass2At) {
            pass2Sent = YES;
            // Pass 2: resolve missing SRV/TXT for discovered instances, and A for SRV hosts
            for (NSString *lc in instances) {
                NSString *fullName = instances[lc][@"full_name"] ?: lc;
                if (!srvMap[lc]) sendQueryAllIfs(fullName, 33); // SRV
                if (!txtMap[lc]) sendQueryAllIfs(fullName, 16); // TXT
            }
            for (NSDictionary *srv in srvMap.allValues) {
                NSString *host = srv[@"host"];
                if (host.length > 0 && !aMap[host.lowercaseString]) {
                    sendQueryAllIfs(host, 1); // A
                }
            }
        }

        uint64_t waitMs = endMs - now;
        if (!pass2Sent && pass2At > now && (pass2At - now) < waitMs) {
            waitMs = pass2At - now;
        }
        if (waitMs > 100) waitMs = 100;

        struct pollfd pfd = { .fd = fd, .events = POLLIN, .revents = 0 };
        int pr = poll(&pfd, 1, (int)waitMs);
        if (pr <= 0 || !(pfd.revents & POLLIN)) continue;

        struct sockaddr_in srcAddr;
        struct iovec iov = { .iov_base = buf, .iov_len = sizeof(buf) };
        struct msghdr msg;
        memset(&msg, 0, sizeof(msg));
        msg.msg_name = &srcAddr;
        msg.msg_namelen = sizeof(srcAddr);
        msg.msg_iov = &iov;
        msg.msg_iovlen = 1;
        msg.msg_control = cbuf;
        msg.msg_controllen = sizeof(cbuf);

        ssize_t n = recvmsg(fd, &msg, MSG_DONTWAIT);
        if (n < 12) continue;

        // Must be a DNS response (QR bit = 1)
        if ((buf[2] & 0x80) == 0) continue;

        NSString *inIfName = @"";
        for (struct cmsghdr *cm = CMSG_FIRSTHDR(&msg); cm != NULL; cm = CMSG_NXTHDR(&msg, cm)) {
            if (cm->cmsg_level == IPPROTO_IP && cm->cmsg_type == IP_RECVIF) {
                struct sockaddr_dl *sdl = (struct sockaddr_dl *)CMSG_DATA(cm);
                NSString *mapped = idxToName[@(sdl->sdl_index)];
                if (mapped) inIfName = mapped;
                break;
            }
        }

        uint16_t qdcount = (uint16_t)((buf[4] << 8) | buf[5]);
        uint16_t ancount = (uint16_t)((buf[6] << 8) | buf[7]);
        uint16_t nscount = (uint16_t)((buf[8] << 8) | buf[9]);
        uint16_t arcount = (uint16_t)((buf[10] << 8) | buf[11]);

        size_t pos = 12;
        BOOL ok = YES;
        for (uint16_t i = 0; i < qdcount; i++) {
            size_t next = 0;
            if (!AGParseDnsName(buf, (size_t)n, pos, nil, &next) || next + 4 > (size_t)n) {
                ok = NO;
                break;
            }
            pos = next + 4;
        }
        if (!ok) continue;

        uint32_t totalRRs = (uint32_t)ancount + nscount + arcount;
        for (uint32_t i = 0; i < totalRRs; i++) {
            NSString *rrName = nil;
            size_t next = 0;
            if (!AGParseDnsName(buf, (size_t)n, pos, &rrName, &next) || next + 10 > (size_t)n) {
                break;
            }
            uint16_t rtype = (uint16_t)((buf[next] << 8) | buf[next + 1]);
            uint16_t rdlen = (uint16_t)((buf[next + 8] << 8) | buf[next + 9]);
            size_t rdataPos = next + 10;
            if (rdataPos + rdlen > (size_t)n) break;

            NSString *normOwner = AGNormalizeDomain(rrName);
            NSString *lcOwner = normOwner.lowercaseString;

            if (rtype == 12) { // PTR
                NSString *target = nil;
                size_t ptrEnd = 0;
                if (AGParseDnsName(buf, (size_t)n, rdataPos, &target, &ptrEnd) &&
                    ptrEnd <= rdataPos + rdlen && target.length > 0) {
                    NSString *normTarget = AGNormalizeDomain(target);
                    NSString *lcTarget = normTarget.lowercaseString;
                    if (!instances[lcTarget]) {
                        NSString *displayName = normTarget;
                        NSString *suffix = [@"." stringByAppendingString:normOwner];
                        if ([lcTarget hasSuffix:suffix.lowercaseString] && normTarget.length > suffix.length) {
                            displayName = [normTarget substringToIndex:normTarget.length - suffix.length];
                        }
                        instances[lcTarget] = [@{
                            @"full_name": normTarget,
                            @"name": displayName,
                            @"type": normOwner,
                            @"interface": inIfName ?: @""
                        } mutableCopy];
                    }
                }
            } else if (rtype == 33 && rdlen >= 6) { // SRV
                uint16_t port = (uint16_t)((buf[rdataPos + 4] << 8) | buf[rdataPos + 5]);
                NSString *targetHost = nil;
                size_t srvEnd = 0;
                if (AGParseDnsName(buf, (size_t)n, rdataPos + 6, &targetHost, &srvEnd) &&
                    srvEnd <= rdataPos + rdlen && targetHost.length > 0) {
                    srvMap[lcOwner] = @{
                        @"host": AGNormalizeDomain(targetHost),
                        @"port": @(port)
                    };
                }
            } else if (rtype == 16) { // TXT
                NSMutableArray<NSString *> *txts = [NSMutableArray array];
                size_t tp = rdataPos;
                size_t tend = rdataPos + rdlen;
                while (tp < tend) {
                    uint8_t slen = buf[tp++];
                    if (tp + slen > tend) break;
                    if (slen > 0) {
                        NSString *s = [[NSString alloc] initWithBytes:buf + tp length:slen encoding:NSUTF8StringEncoding];
                        if (s.length > 0) [txts addObject:s];
                    }
                    tp += slen;
                }
                if (txts.count > 0) txtMap[lcOwner] = txts;
            } else if (rtype == 1 && rdlen == 4) { // A
                char ipStr[INET_ADDRSTRLEN] = {0};
                if (inet_ntop(AF_INET, buf + rdataPos, ipStr, sizeof(ipStr))) {
                    aMap[lcOwner] = [NSString stringWithUTF8String:ipStr];
                }
            } else if (rtype == 28 && rdlen == 16) { // AAAA
                char ipStr[INET6_ADDRSTRLEN] = {0};
                if (inet_ntop(AF_INET6, buf + rdataPos, ipStr, sizeof(ipStr))) {
                    NSString *v6 = [NSString stringWithUTF8String:ipStr];
                    if (![v6.lowercaseString hasPrefix:@"fe80:"] || !aaaaMap[lcOwner]) {
                        aaaaMap[lcOwner] = v6;
                    }
                }
            }

            pos = rdataPos + rdlen;
        }
    }

    close(fd);

    NSMutableArray<NSDictionary *> *results = [NSMutableArray array];
    for (NSString *lc in instances) {
        NSDictionary *meta = instances[lc];
        NSString *fullName = meta[@"full_name"] ?: lc;
        NSDictionary *srv = srvMap[lc];
        NSString *host = srv[@"host"] ?: @"";
        NSNumber *port = srv[@"port"] ?: @0;
        NSString *v4 = host.length > 0 ? (aMap[host.lowercaseString] ?: @"") : @"";
        NSString *v6 = host.length > 0 ? (aaaaMap[host.lowercaseString] ?: @"") : @"";
        NSArray<NSString *> *txt = txtMap[lc] ?: @[];

        [results addObject:@{
            @"name": meta[@"name"] ?: fullName,
            @"type": meta[@"type"] ?: @"",
            @"host": host,
            @"port": port,
            @"ipv4": v4,
            @"ipv6": v6,
            @"interface": meta[@"interface"] ?: @"",
            @"txt": txt
        }];
    }

    [results sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSComparisonResult r = [a[@"type"] compare:b[@"type"]];
        if (r != NSOrderedSame) return r;
        return [a[@"name"] compare:b[@"name"] options:NSCaseInsensitiveSearch];
    }];

    NSMutableArray<NSString *> *ifNames = [NSMutableArray array];
    for (NSDictionary *ifInfo in activeIfs) {
        [ifNames addObject:ifInfo[@"name"]];
    }

    uint64_t elapsed = AGBonjourNowMs() - startMs;
    return @{
        @"services": results,
        @"count": @(results.count),
        @"interfaces": ifNames,
        @"queried_types": serviceTypes,
        @"duration_ms": @(elapsed)
    };
}

@end
