#import "AGPfStateInspector.h"
#import <arpa/inet.h>
#import <errno.h>
#import <fcntl.h>
#import <net/if.h>
#import <netinet/in.h>
#import <sys/ioctl.h>
#import <unistd.h>

// XNU 10002 (iOS 17) /dev/pf DIOCGETSTATES ABI (verified 297 bytes on arm64e)
#define AG_PF_PACKED __attribute__((__packed__))
#define AG_PF_DIR_OUT 2

struct ag_pf_addr {
    union {
        struct in_addr _v4addr;
        struct in6_addr _v6addr;
        uint8_t _addr8[16];
    } pfa;
};

union ag_pf_state_xport {
    uint16_t port;
    uint16_t call_id;
    uint32_t spi;
};

struct ag_pfsync_state_scrub {
    uint16_t pfss_flags;
    uint8_t pfss_ttl;
    uint8_t scrub_flag;
    uint32_t pfss_ts_mod;
} AG_PF_PACKED;

struct ag_pfsync_state_host {
    struct ag_pf_addr addr;
    union ag_pf_state_xport xport;
    uint16_t pad[2];
} AG_PF_PACKED;

struct ag_pfsync_state_peer {
    struct ag_pfsync_state_scrub scrub;
    uint32_t seqlo, seqhi, seqdiff;
    uint16_t max_win, mss;
    uint8_t state, wscale;
    uint8_t pad[6];
} AG_PF_PACKED;

struct ag_pf_hook_desc_head { void *a; void *b; };

struct ag_pfsync_state {
    uint32_t id[2];
    char ifname[IFNAMSIZ];
    struct ag_pfsync_state_host lan;
    struct ag_pfsync_state_host gwy;
    struct ag_pfsync_state_host ext_lan;
    struct ag_pfsync_state_host ext_gwy;
    struct ag_pfsync_state_peer src;
    struct ag_pfsync_state_peer dst;
    struct ag_pf_addr rt_addr;
    struct ag_pf_hook_desc_head unlink_hooks;
    uint32_t rule, anchor, nat_rule;
    uint64_t creation, expire;
    uint32_t packets[2][2];
    uint32_t bytes[2][2];
    uint32_t creatorid;
    uint16_t tag;
    sa_family_t af_lan, af_gwy;
    uint8_t proto, direction, log, allow_opts, timeout, sync_flags, updates, proto_variant, __pad;
    uint32_t flowhash;
} AG_PF_PACKED;

struct ag_pfioc_states {
    int ps_len;
    union {
        caddr_t psu_buf;
        struct ag_pfsync_state *psu_states;
    } ps_u __attribute__((aligned(8)));
};

#define AG_DIOCGETSTATES _IOWR('D', 25, struct ag_pfioc_states)

static const size_t kAGMaxStateBufBytes = 8 * 1024 * 1024;

static NSError *AGPfInspectorError(NSString *msg) {
    return [NSError errorWithDomain:@"AirGatePF"
                               code:-32004
                           userInfo:@{ NSLocalizedDescriptionKey: msg ?: @"PF state query failed" }];
}

static NSString *AGFormatPfAddr(struct ag_pf_addr a, sa_family_t af) {
    char buf[INET6_ADDRSTRLEN] = {0};
    if (af == AF_INET) {
        if (inet_ntop(AF_INET, &a.pfa._v4addr, buf, sizeof(buf))) {
            return [NSString stringWithUTF8String:buf];
        }
    } else if (af == AF_INET6) {
        if (inet_ntop(AF_INET6, &a.pfa._v6addr, buf, sizeof(buf))) {
            return [NSString stringWithUTF8String:buf];
        }
    }
    return @"";
}

static NSString *AGPfProtoName(uint8_t proto) {
    switch (proto) {
        case IPPROTO_TCP: return @"tcp";
        case IPPROTO_UDP: return @"udp";
        case IPPROTO_ICMP: return @"icmp";
        case IPPROTO_ICMPV6: return @"icmp6";
        default: return [NSString stringWithFormat:@"%u", proto];
    }
}

static NSString *AGPfStateName(uint8_t proto, uint8_t srcSt, uint8_t dstSt) {
    if (proto == IPPROTO_TCP) {
        static const char *tcpNames[] = {
            "CLOSED", "LISTEN", "SYN_SENT", "SYN_RCVD", "ESTABLISHED",
            "CLOSE_WAIT", "FIN_WAIT_1", "CLOSING", "LAST_ACK", "FIN_WAIT_2", "TIME_WAIT"
        };
        uint8_t s = srcSt < 11 ? srcSt : 0;
        uint8_t d = dstSt < 11 ? dstSt : 0;
        if (s == 4 && d == 4) return @"ESTABLISHED";
        if (s == 10 || d == 10) return @"TIME_WAIT";
        return [NSString stringWithFormat:@"%s:%s", tcpNames[s], tcpNames[d]];
    }
    if (proto == IPPROTO_UDP) {
        if (srcSt >= 2 || dstSt >= 2) return @"MULTIPLE";
        if (srcSt == 1 || dstSt == 1) return @"SINGLE";
        return @"NO_TRAFFIC";
    }
    return [NSString stringWithFormat:@"%u:%u", srcSt, dstSt];
}

static uint64_t AGPfReadCounter64(const uint32_t pair[2]) {
    // XNU pf_state_counter stores high 32-bit word in pair[0], low 32-bit word in pair[1] (host order)
    return ((uint64_t)pair[0] << 32) | (uint64_t)pair[1];
}

@implementation AGPfStateInspector

+ (nullable NSArray<NSDictionary *> *)snapshotStatesWithFilter:(nullable NSDictionary *)filter
                                                           error:(NSError **)error {
    int fd = open("/dev/pf", O_RDONLY);
    if (fd < 0) {
        if (error) {
            *error = AGPfInspectorError([NSString stringWithFormat:@"open(/dev/pf) failed: %s", strerror(errno)]);
        }
        return nil;
    }

    struct ag_pfioc_states ps;
    memset(&ps, 0, sizeof(ps));
    if (ioctl(fd, AG_DIOCGETSTATES, &ps) != 0) {
        int e = errno;
        close(fd);
        if (error) {
            *error = AGPfInspectorError([NSString stringWithFormat:@"DIOCGETSTATES(size) failed: %s", strerror(e)]);
        }
        return nil;
    }

    if (ps.ps_len <= 0) {
        close(fd);
        return @[];
    }

    // Add headroom in case new states arrive between the two ioctls; retry once if table grew
    size_t allocLen = (size_t)ps.ps_len + sizeof(struct ag_pfsync_state) * 32;
    if (allocLen > kAGMaxStateBufBytes) allocLen = kAGMaxStateBufBytes;
    void *buf = NULL;

    for (int attempt = 0; attempt < 2; attempt++) {
        buf = calloc(1, allocLen);
        if (!buf) {
            close(fd);
            if (error) *error = AGPfInspectorError(@"Out of memory");
            return nil;
        }

        ps.ps_len = (int)allocLen;
        ps.ps_u.psu_buf = (caddr_t)buf;
        if (ioctl(fd, AG_DIOCGETSTATES, &ps) != 0) {
            int e = errno;
            free(buf);
            close(fd);
            if (error) {
                *error = AGPfInspectorError([NSString stringWithFormat:@"DIOCGETSTATES(fetch) failed: %s", strerror(e)]);
            }
            return nil;
        }

        if (ps.ps_len <= 0) {
            free(buf);
            close(fd);
            return @[];
        }

        if ((size_t)ps.ps_len > allocLen && attempt == 0 && allocLen < kAGMaxStateBufBytes) {
            size_t nextLen = (size_t)ps.ps_len + sizeof(struct ag_pfsync_state) * 64;
            if (nextLen > kAGMaxStateBufBytes) nextLen = kAGMaxStateBufBytes;
            free(buf);
            buf = NULL;
            allocLen = nextLen;
            continue;
        }
        break;
    }
    close(fd);

    // Clamp to allocated buffer to prevent heap over-read if kernel reports more bytes than buffer holds
    size_t validBytes = (ps.ps_len > 0) ? MIN((size_t)ps.ps_len, allocLen) : 0;
    size_t count = validBytes / sizeof(struct ag_pfsync_state);

    NSString *fIface = [filter[@"iface"] isKindOfClass:[NSString class]] ? filter[@"iface"] : @"";
    NSString *fProto = [filter[@"proto"] isKindOfClass:[NSString class]] ? [filter[@"proto"] lowercaseString] : @"";
    NSString *fIp = [filter[@"ip"] isKindOfClass:[NSString class]] ? filter[@"ip"] : @"";
    BOOL natOnly = [filter[@"nat_only"] boolValue];
    NSUInteger limit = [filter[@"limit"] unsignedIntegerValue];
    if (limit == 0 || limit > 500) limit = 200;

    NSMutableArray<NSDictionary *> *out = [NSMutableArray arrayWithCapacity:MIN(count, limit)];
    const struct ag_pfsync_state *states = (const struct ag_pfsync_state *)buf;

    for (size_t i = 0; i < count; i++) {
        const struct ag_pfsync_state *st = &states[i];
        char ifBuf[IFNAMSIZ + 1] = {0};
        memcpy(ifBuf, st->ifname, IFNAMSIZ);
        NSString *ifname = [NSString stringWithUTF8String:ifBuf] ?: @"";
        NSString *proto = AGPfProtoName(st->proto);

        if (fIface.length > 0 && ![ifname isEqualToString:fIface]) continue;
        if (fProto.length > 0 && ![proto isEqualToString:fProto]) continue;

        NSString *lanIp = AGFormatPfAddr(st->lan.addr, st->af_lan);
        NSString *gwyIp = AGFormatPfAddr(st->gwy.addr, st->af_gwy);
        NSString *extIp = AGFormatPfAddr(st->ext_lan.addr, st->af_lan);
        uint16_t lanPort = ntohs(st->lan.xport.port);
        uint16_t gwyPort = ntohs(st->gwy.xport.port);
        uint16_t extPort = ntohs(st->ext_lan.xport.port);

        BOOL isNat = (![lanIp isEqualToString:gwyIp]) || (lanPort != gwyPort);
        if (natOnly && !isNat) continue;

        if (fIp.length > 0 &&
            ![lanIp isEqualToString:fIp] &&
            ![gwyIp isEqualToString:fIp] &&
            ![extIp isEqualToString:fIp]) {
            continue;
        }

        uint64_t pktsOut = AGPfReadCounter64(st->packets[0]);
        uint64_t pktsIn  = AGPfReadCounter64(st->packets[1]);
        uint64_t bytesOut = AGPfReadCounter64(st->bytes[0]);
        uint64_t bytesIn  = AGPfReadCounter64(st->bytes[1]);

        [out addObject:@{
            @"iface": ifname,
            @"proto": proto,
            @"family": (st->af_lan == AF_INET6) ? @"ipv6" : @"ipv4",
            @"direction": (st->direction == AG_PF_DIR_OUT) ? @"out" : @"in",
            @"src_ip": lanIp,
            @"src_port": @(lanPort),
            @"nat_ip": gwyIp,
            @"nat_port": @(gwyPort),
            @"dst_ip": extIp,
            @"dst_port": @(extPort),
            @"is_nat": @(isNat),
            @"state": AGPfStateName(st->proto, st->src.state, st->dst.state),
            @"packets_out": @(pktsOut),
            @"packets_in": @(pktsIn),
            @"bytes_out": @(bytesOut),
            @"bytes_in": @(bytesIn),
            @"total_bytes": @(bytesOut + bytesIn),
            @"expire": @(st->expire)
        }];
    }
    free(buf);

    // Sort by NAT first, then total bytes descending
    [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        BOOL na = [a[@"is_nat"] boolValue], nb = [b[@"is_nat"] boolValue];
        if (na != nb) return na ? NSOrderedAscending : NSOrderedDescending;
        uint64_t ba = [a[@"total_bytes"] unsignedLongLongValue];
        uint64_t bb = [b[@"total_bytes"] unsignedLongLongValue];
        if (ba != bb) return (ba > bb) ? NSOrderedAscending : NSOrderedDescending;
        return [a[@"src_ip"] compare:b[@"src_ip"]];
    }];

    if (out.count > limit) {
        return [out subarrayWithRange:NSMakeRange(0, limit)];
    }
    return out;
}

@end
