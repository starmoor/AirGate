#import "AGRouteArpManager.h"
#import "AGLog.h"
#import "AGRouteCompat.h"
#import <arpa/inet.h>
#import <errno.h>
#import <net/if.h>
#import <net/if_dl.h>
#import <sys/socket.h>
#import <unistd.h>

NSError *AGNetCfgError(NSInteger code, NSString *msg) {
    return [NSError errorWithDomain:@"AirGateNetConfig"
                               code:code
                           userInfo:@{ NSLocalizedDescriptionKey: msg ?: @"Network config error" }];
}

BOOL AGParseMacBytes(NSString *macStr, uint8_t outBytes[6]) {
    if (![macStr isKindOfClass:[NSString class]]) return NO;
    NSString *trimmed = [macStr stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSArray<NSString *> *parts = [trimmed componentsSeparatedByString:@":"];
    if (parts.count != 6) {
        parts = [trimmed componentsSeparatedByString:@"-"];
        if (parts.count != 6) return NO;
    }
    for (int i = 0; i < 6; i++) {
        if (parts[i].length == 0 || parts[i].length > 2) return NO;
        char *endp = NULL;
        unsigned long v = strtoul(parts[i].UTF8String, &endp, 16);
        if (!endp || *endp != '\0' || v > 0xFF) return NO;
        outBytes[i] = (uint8_t)v;
    }
    return YES;
}

NSString *AGFormatMacBytes(const uint8_t b[6]) {
    return [NSString stringWithFormat:@"%02x:%02x:%02x:%02x:%02x:%02x",
            b[0], b[1], b[2], b[3], b[4], b[5]];
}

BOOL AGParseCidr(NSString *cidr, struct in_addr *outAddr, int *outPrefix) {
    if (![cidr isKindOfClass:[NSString class]] || cidr.length == 0) return NO;
    NSString *trimmed = [cidr stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return NO;
    NSArray<NSString *> *parts = [trimmed componentsSeparatedByString:@"/"];
    if (parts.count > 2) return NO;
    NSString *ipStr = parts[0];
    if (ipStr.length == 0) return NO;

    int prefix = 32;
    if (parts.count == 2) {
        NSString *pStr = parts[1];
        if (pStr.length == 0 || pStr.length > 2) return NO;
        for (NSUInteger i = 0; i < pStr.length; i++) {
            unichar c = [pStr characterAtIndex:i];
            if (c < '0' || c > '9') return NO;
        }
        long p = [pStr integerValue];
        if (p < 0 || p > 32) return NO;
        prefix = (int)p;
    }

    struct in_addr addr;
    if (inet_pton(AF_INET, ipStr.UTF8String, &addr) != 1) return NO;
    uint32_t mask = (prefix == 0) ? 0 : htonl(0xFFFFFFFFu << (32 - prefix));
    addr.s_addr &= mask;
    if (outAddr) *outAddr = addr;
    if (outPrefix) *outPrefix = prefix;
    return YES;
}

static NSString *AGTrimString(id val) {
    if (![val isKindOfClass:[NSString class]]) return @"";
    return [(NSString *)val stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSDictionary *AGCanonicalRouteEntry(NSString *dst, NSString *gateway, NSString *ifname) {
    NSString *normDst = AGTrimString(dst);
    struct in_addr addr;
    int prefix = 32;
    if (AGParseCidr(normDst, &addr, &prefix)) {
        char buf[INET_ADDRSTRLEN] = {0};
        if (inet_ntop(AF_INET, &addr, buf, sizeof(buf))) {
            normDst = [NSString stringWithFormat:@"%s/%d", buf, prefix];
        }
    }
    return @{
        @"dst": normDst,
        @"gateway": AGTrimString(gateway),
        @"interface": AGTrimString(ifname)
    };
}

static NSDictionary *AGCanonicalArpEntry(NSString *ip, NSString *mac, NSString *ifname) {
    NSString *normIp = AGTrimString(ip);
    NSString *normMac = @"";
    uint8_t macBytes[6];
    if (AGParseMacBytes(mac, macBytes)) {
        normMac = AGFormatMacBytes(macBytes);
    }
    return @{
        @"ip": normIp,
        @"mac": normMac,
        @"interface": AGTrimString(ifname)
    };
}

@implementation AGRouteArpManager {
    dispatch_queue_t _queue;
    int _routeSeq;
    NSMutableArray<NSDictionary *> *_appliedRoutes;
    NSMutableArray<NSDictionary *> *_appliedArp;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.netcfg.route", DISPATCH_QUEUE_SERIAL);
        _routeSeq = 1;
        _appliedRoutes = [NSMutableArray array];
        _appliedArp = [NSMutableArray array];
    }
    return self;
}

#pragma mark - Config Sync & Restore

- (void)syncStaticRoutes:(NSArray<NSDictionary *> *)desiredRoutes {
    dispatch_sync(_queue, ^{
        NSMutableArray<NSDictionary *> *canonicalDesired = [NSMutableArray array];
        for (NSDictionary *r in desiredRoutes) {
            if (![r isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *canon = AGCanonicalRouteEntry(r[@"dst"], r[@"gateway"], r[@"interface"]);
            if ([canon[@"dst"] length] > 0 && ![canonicalDesired containsObject:canon]) {
                [canonicalDesired addObject:canon];
            }
        }

        for (NSDictionary *oldR in [self->_appliedRoutes copy]) {
            if (![canonicalDesired containsObject:oldR]) {
                [self routeOpLocked:NO dst:oldR[@"dst"] gateway:oldR[@"gateway"] interface:oldR[@"interface"] existed:NULL error:nil];
                [self->_appliedRoutes removeObject:oldR];
            }
        }

        for (NSDictionary *r in canonicalDesired) {
            if ([self->_appliedRoutes containsObject:r]) continue;
            BOOL existed = NO;
            NSError *err = nil;
            if ([self routeOpLocked:YES dst:r[@"dst"] gateway:r[@"gateway"] interface:r[@"interface"] existed:&existed error:&err]) {
                if (!existed) {
                    [self->_appliedRoutes addObject:r];
                } else {
                    AGLog(@"Static route %@ already existed externally; leaving unmanaged", r[@"dst"]);
                }
            } else {
                AGLog(@"Apply static route %@ failed: %@", r[@"dst"], err.localizedDescription);
            }
        }
    });
}

- (void)syncStaticArp:(NSArray<NSDictionary *> *)desiredArp {
    dispatch_sync(_queue, ^{
        NSMutableArray<NSDictionary *> *canonicalDesired = [NSMutableArray array];
        for (NSDictionary *a in desiredArp) {
            if (![a isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *canon = AGCanonicalArpEntry(a[@"ip"], a[@"mac"], a[@"interface"]);
            if ([canon[@"ip"] length] > 0 && [canon[@"mac"] length] > 0 && ![canonicalDesired containsObject:canon]) {
                [canonicalDesired addObject:canon];
            }
        }

        for (NSDictionary *oldA in [self->_appliedArp copy]) {
            if (![canonicalDesired containsObject:oldA]) {
                [self arpOpLocked:NO ip:oldA[@"ip"] mac:oldA[@"mac"] interface:oldA[@"interface"] error:nil];
                [self->_appliedArp removeObject:oldA];
            }
        }

        for (NSDictionary *a in canonicalDesired) {
            if ([self->_appliedArp containsObject:a]) continue;
            NSError *err = nil;
            if ([self arpOpLocked:YES ip:a[@"ip"] mac:a[@"mac"] interface:a[@"interface"] error:&err]) {
                [self->_appliedArp addObject:a];
            } else {
                AGLog(@"Apply static ARP %@ -> %@ failed: %@", a[@"ip"], a[@"mac"], err.localizedDescription);
            }
        }
    });
}

- (void)restoreDefaults {
    dispatch_sync(_queue, ^{
        for (NSDictionary *r in [self->_appliedRoutes copy]) {
            [self routeOpLocked:NO dst:r[@"dst"] gateway:r[@"gateway"] interface:r[@"interface"] existed:NULL error:nil];
        }
        [self->_appliedRoutes removeAllObjects];

        for (NSDictionary *a in [self->_appliedArp copy]) {
            [self arpOpLocked:NO ip:a[@"ip"] mac:a[@"mac"] interface:a[@"interface"] error:nil];
        }
        [self->_appliedArp removeAllObjects];
    });
}

#pragma mark - Static IPv4 Routes (PF_ROUTE)

- (BOOL)routeOpLocked:(BOOL)add
                  dst:(NSString *)dst
              gateway:(NSString *)gateway
            interface:(NSString *)ifname
              existed:(BOOL *)outExisted
                error:(NSError **)error {
    if (outExisted) *outExisted = NO;

    struct in_addr dstAddr;
    int prefix = 32;
    if (!AGParseCidr(dst, &dstAddr, &prefix)) {
        if (error) *error = AGNetCfgError(-32602, @"Invalid destination CIDR (expected e.g. 10.8.0.0/16)");
        return NO;
    }

    NSString *gwStr = AGTrimString(gateway);
    NSString *ifStr = AGTrimString(ifname);
    BOOL hasGw = (gwStr.length > 0);
    BOOL hasIf = (ifStr.length > 0);
    if (add && !hasGw && !hasIf) {
        if (error) *error = AGNetCfgError(-32602, @"Static route requires gateway IP or interface");
        return NO;
    }

    struct in_addr gwAddr;
    if (hasGw && inet_pton(AF_INET, gwStr.UTF8String, &gwAddr) != 1) {
        if (error) *error = AGNetCfgError(-32602, @"Invalid gateway IPv4 address");
        return NO;
    }

    unsigned int ifIndex = 0;
    if (hasIf) {
        ifIndex = if_nametoindex(ifStr.UTF8String);
        if (ifIndex == 0 && add) {
            if (error) *error = AGNetCfgError(-32003, [NSString stringWithFormat:@"Interface not found: %@", ifStr]);
            return NO;
        }
    }

    int fd = socket(PF_ROUTE, SOCK_RAW, AF_INET);
    if (fd < 0) {
        if (error) *error = AGNetCfgError(-32004, [NSString stringWithFormat:@"PF_ROUTE socket failed: %s", strerror(errno)]);
        return NO;
    }

    uint8_t buf[512];
    memset(buf, 0, sizeof(buf));
    struct ag_rt_msghdr *rtm = (struct ag_rt_msghdr *)buf;
    rtm->rtm_version = RTM_VERSION;
    rtm->rtm_type = add ? RTM_ADD : RTM_DELETE;
    rtm->rtm_pid = getpid();
    rtm->rtm_seq = _routeSeq++;
    rtm->rtm_flags = RTF_UP | RTF_STATIC;
    if (prefix == 32) rtm->rtm_flags |= RTF_HOST;
    if (hasGw) rtm->rtm_flags |= RTF_GATEWAY;
    if (ifIndex > 0) rtm->rtm_index = (u_short)ifIndex;

    uint8_t *cp = buf + sizeof(struct ag_rt_msghdr);

    // RTA_DST
    struct sockaddr_in sinDst;
    memset(&sinDst, 0, sizeof(sinDst));
    sinDst.sin_len = sizeof(sinDst);
    sinDst.sin_family = AF_INET;
    sinDst.sin_addr = dstAddr;
    memcpy(cp, &sinDst, sizeof(sinDst));
    cp += ROUNDUP(sinDst.sin_len);
    rtm->rtm_addrs |= RTA_DST;

    // RTA_GATEWAY (IP gateway or interface link sockaddr_dl)
    if (hasGw) {
        struct sockaddr_in sinGw;
        memset(&sinGw, 0, sizeof(sinGw));
        sinGw.sin_len = sizeof(sinGw);
        sinGw.sin_family = AF_INET;
        sinGw.sin_addr = gwAddr;
        memcpy(cp, &sinGw, sizeof(sinGw));
        cp += ROUNDUP(sinGw.sin_len);
        rtm->rtm_addrs |= RTA_GATEWAY;
    } else if (hasIf && ifIndex > 0) {
        struct sockaddr_dl sdl;
        memset(&sdl, 0, sizeof(sdl));
        sdl.sdl_len = sizeof(sdl);
        sdl.sdl_family = AF_LINK;
        sdl.sdl_index = (u_short)ifIndex;
        memcpy(cp, &sdl, sizeof(sdl));
        cp += ROUNDUP(sdl.sdl_len);
        rtm->rtm_addrs |= RTA_GATEWAY;
    }

    // RTA_NETMASK (for non-/32 routes)
    if (prefix < 32) {
        struct sockaddr_in sinMask;
        memset(&sinMask, 0, sizeof(sinMask));
        sinMask.sin_len = sizeof(sinMask);
        sinMask.sin_family = AF_INET;
        sinMask.sin_addr.s_addr = (prefix == 0) ? 0 : htonl(0xFFFFFFFFu << (32 - prefix));
        memcpy(cp, &sinMask, sizeof(sinMask));
        cp += ROUNDUP(sinMask.sin_len);
        rtm->rtm_addrs |= RTA_NETMASK;
    }

    rtm->rtm_msglen = (u_short)(cp - buf);
    ssize_t n = write(fd, buf, rtm->rtm_msglen);
    int savedErrno = errno;
    close(fd);

    if (n < 0) {
        if (add && savedErrno == EEXIST) {
            if (outExisted) *outExisted = YES;
            return YES;
        }
        if (!add && savedErrno == ESRCH) {
            return YES;
        }
        if (error) {
            *error = AGNetCfgError(-32004, [NSString stringWithFormat:@"route %@ %@ failed: %s",
                                            add ? @"add" : @"delete", dst, strerror(savedErrno)]);
        }
        return NO;
    }

    AGLog(@"Static route %@: %@ via %@/%@", add ? @"added" : @"deleted", dst,
          hasGw ? gwStr : @"-", hasIf ? ifStr : @"-");
    return YES;
}

- (BOOL)addStaticRouteDst:(NSString *)dst gateway:(NSString *)gateway interface:(NSString *)ifname error:(NSError **)error {
    __block BOOL ok = NO;
    __block NSError *localErr = nil;
    dispatch_sync(_queue, ^{
        BOOL existed = NO;
        ok = [self routeOpLocked:YES dst:dst gateway:gateway interface:ifname existed:&existed error:&localErr];
        if (ok && !existed) {
            NSDictionary *entry = AGCanonicalRouteEntry(dst, gateway, ifname);
            if (![self->_appliedRoutes containsObject:entry]) {
                [self->_appliedRoutes addObject:entry];
            }
        }
    });
    if (!ok && error) *error = localErr;
    return ok;
}

- (BOOL)setUnmanagedDefaultGateway:(NSString *)gateway interface:(NSString *)ifname error:(NSError **)error {
    __block BOOL ok = NO;
    __block NSError *localErr = nil;
    dispatch_sync(_queue, ^{
        BOOL existed = NO;
        ok = [self routeOpLocked:YES dst:@"0.0.0.0/0" gateway:gateway interface:ifname existed:&existed error:&localErr];
        if (ok && existed) {
            // Default route already exists in kernel (e.g. Wi-Fi/Cellular); do not silently mask it
            // and never record into _appliedRoutes so AirGate config sync won't wipe it.
            ok = NO;
            localErr = AGNetCfgError(-32004, [NSString stringWithFormat:@"default route 0.0.0.0/0 already exists; cannot install unmanaged gateway %@", gateway]);
        }
    });
    if (!ok && error) *error = localErr;
    return ok;
}

- (BOOL)deleteStaticRouteDst:(NSString *)dst gateway:(NSString *)gateway interface:(NSString *)ifname error:(NSError **)error {
    __block BOOL ok = NO;
    __block NSError *localErr = nil;
    dispatch_sync(_queue, ^{
        ok = [self routeOpLocked:NO dst:dst gateway:gateway interface:ifname existed:NULL error:&localErr];
        if (ok) {
            NSDictionary *canon = AGCanonicalRouteEntry(dst, gateway, ifname);
            NSString *normDst = canon[@"dst"];
            NSString *normGw = canon[@"gateway"];
            NSString *normIf = canon[@"interface"];
            NSMutableArray<NSDictionary *> *toRemove = [NSMutableArray array];
            for (NSDictionary *tracked in self->_appliedRoutes) {
                if (![tracked[@"dst"] isEqualToString:normDst]) continue;
                if (normGw.length > 0 && ![tracked[@"gateway"] isEqualToString:normGw]) continue;
                if (normIf.length > 0 && ![tracked[@"interface"] isEqualToString:normIf]) continue;
                [toRemove addObject:tracked];
            }
            [self->_appliedRoutes removeObjectsInArray:toRemove];
        }
    });
    if (!ok && error) *error = localErr;
    return ok;
}

#pragma mark - Static ARP Bindings (PF_ROUTE)

- (BOOL)arpOpLocked:(BOOL)add ip:(NSString *)ip mac:(NSString *)mac interface:(NSString *)ifname error:(NSError **)error {
    NSString *ipStr = AGTrimString(ip);
    struct in_addr ipAddr;
    if (ipStr.length == 0 || inet_pton(AF_INET, ipStr.UTF8String, &ipAddr) != 1) {
        if (error) *error = AGNetCfgError(-32602, @"Invalid IPv4 address for ARP entry");
        return NO;
    }

    uint8_t macBytes[6] = {0};
    if (add && !AGParseMacBytes(mac, macBytes)) {
        if (error) *error = AGNetCfgError(-32602, @"Invalid MAC address (expected xx:xx:xx:xx:xx:xx)");
        return NO;
    }

    NSString *ifStr = AGTrimString(ifname);
    unsigned int ifIndex = (ifStr.length > 0) ? if_nametoindex(ifStr.UTF8String) : 0;

    int fd = socket(PF_ROUTE, SOCK_RAW, AF_INET);
    if (fd < 0) {
        if (error) *error = AGNetCfgError(-32004, [NSString stringWithFormat:@"PF_ROUTE socket failed: %s", strerror(errno)]);
        return NO;
    }

    uint8_t buf[512];
    memset(buf, 0, sizeof(buf));
    struct ag_rt_msghdr *rtm = (struct ag_rt_msghdr *)buf;
    rtm->rtm_version = RTM_VERSION;
    rtm->rtm_type = add ? RTM_ADD : RTM_DELETE;
    rtm->rtm_pid = getpid();
    rtm->rtm_seq = _routeSeq++;
    rtm->rtm_flags = RTF_HOST | RTF_STATIC | RTF_LLINFO;
    if (ifIndex > 0) rtm->rtm_index = (u_short)ifIndex;

    uint8_t *cp = buf + sizeof(struct ag_rt_msghdr);

    // RTA_DST (sockaddr_inarp)
    struct ag_sockaddr_inarp sin;
    memset(&sin, 0, sizeof(sin));
    sin.sin_len = sizeof(sin);
    sin.sin_family = AF_INET;
    sin.sin_addr = ipAddr;
    memcpy(cp, &sin, sizeof(sin));
    cp += ROUNDUP(sin.sin_len);
    rtm->rtm_addrs |= RTA_DST;

    if (add) {
        struct sockaddr_dl sdl;
        memset(&sdl, 0, sizeof(sdl));
        sdl.sdl_len = sizeof(sdl);
        sdl.sdl_family = AF_LINK;
        sdl.sdl_type = IFT_ETHER;
        sdl.sdl_index = (u_short)ifIndex;
        sdl.sdl_alen = 6;
        memcpy(LLADDR(&sdl), macBytes, 6);
        memcpy(cp, &sdl, sizeof(sdl));
        cp += ROUNDUP(sdl.sdl_len);
        rtm->rtm_addrs |= RTA_GATEWAY;
    }

    rtm->rtm_msglen = (u_short)(cp - buf);
    ssize_t n = write(fd, buf, rtm->rtm_msglen);
    int savedErrno = errno;
    close(fd);

    if (n < 0) {
        if (add && savedErrno == EEXIST) {
            [self arpOpLocked:NO ip:ipStr mac:nil interface:ifStr error:nil];
            int fd2 = socket(PF_ROUTE, SOCK_RAW, AF_INET);
            if (fd2 >= 0) {
                rtm->rtm_seq = _routeSeq++;
                n = write(fd2, buf, rtm->rtm_msglen);
                savedErrno = errno;
                close(fd2);
            }
        }
        if (n < 0 && !(!add && savedErrno == ESRCH)) {
            if (error) {
                *error = AGNetCfgError(-32004, [NSString stringWithFormat:@"ARP %@ %@ failed: %s",
                                                add ? @"add" : @"delete", ipStr, strerror(savedErrno)]);
            }
            return NO;
        }
    }

    AGLog(@"Static ARP %@: %@ -> %@", add ? @"added" : @"deleted", ipStr, mac ?: @"-");
    return YES;
}

- (BOOL)addStaticArpIp:(NSString *)ip mac:(NSString *)mac interface:(NSString *)ifname error:(NSError **)error {
    __block BOOL ok = NO;
    __block NSError *localErr = nil;
    dispatch_sync(_queue, ^{
        ok = [self arpOpLocked:YES ip:ip mac:mac interface:ifname error:&localErr];
        if (ok) {
            NSDictionary *entry = AGCanonicalArpEntry(ip, mac, ifname);
            if (![self->_appliedArp containsObject:entry]) {
                [self->_appliedArp addObject:entry];
            }
        }
    });
    if (!ok && error) *error = localErr;
    return ok;
}

- (BOOL)deleteStaticArpIp:(NSString *)ip error:(NSError **)error {
    __block BOOL ok = NO;
    __block NSError *localErr = nil;
    dispatch_sync(_queue, ^{
        ok = [self arpOpLocked:NO ip:ip mac:nil interface:nil error:&localErr];
        if (ok) {
            NSString *normIp = AGTrimString(ip);
            NSMutableArray<NSDictionary *> *toRemove = [NSMutableArray array];
            for (NSDictionary *tracked in self->_appliedArp) {
                if ([tracked[@"ip"] isEqualToString:normIp]) {
                    [toRemove addObject:tracked];
                }
            }
            [self->_appliedArp removeObjectsInArray:toRemove];
        }
    });
    if (!ok && error) *error = localErr;
    return ok;
}

@end
