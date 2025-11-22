#import "AGNetConfigManager.h"
#import "AGLog.h"
#import "AGRouteCompat.h"
#import <arpa/inet.h>
#import <dlfcn.h>
#import <errno.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <net/if_dl.h>
#import <netinet/in.h>
#import <signal.h>
#import <sys/ioctl.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <unistd.h>

#ifndef ROUNDUP
#define ROUNDUP(a) ((a) > 0 ? (1 + (((a) - 1) | (sizeof(uint32_t) - 1))) : sizeof(uint32_t))
#endif

// SystemConfiguration dynamic function pointers (bypass iOS SDK API_UNAVAILABLE headers)
typedef CFTypeRef (*ag_sc_store_create_fn)(CFAllocatorRef, CFStringRef, void *, void *);
typedef CFPropertyListRef (*ag_sc_store_copy_fn)(CFTypeRef, CFStringRef);
typedef Boolean (*ag_sc_store_notify_fn)(CFTypeRef, CFStringRef);
typedef CFTypeRef (*ag_sc_prefs_create_fn)(CFAllocatorRef, CFStringRef, CFStringRef);
typedef CFPropertyListRef (*ag_sc_prefs_get_fn)(CFTypeRef, CFStringRef);
typedef Boolean (*ag_sc_prefs_set_fn)(CFTypeRef, CFStringRef, CFPropertyListRef);
typedef Boolean (*ag_sc_prefs_commit_fn)(CFTypeRef);
typedef Boolean (*ag_sc_prefs_apply_fn)(CFTypeRef);

static NSError *AGNetCfgError(NSInteger code, NSString *msg) {
    return [NSError errorWithDomain:@"AirGateNetConfig"
                               code:code
                           userInfo:@{ NSLocalizedDescriptionKey: msg ?: @"Network config error" }];
}

static BOOL AGParseMacBytes(NSString *macStr, uint8_t outBytes[6]) {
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

static NSString *AGFormatMacBytes(const uint8_t b[6]) {
    return [NSString stringWithFormat:@"%02x:%02x:%02x:%02x:%02x:%02x",
            b[0], b[1], b[2], b[3], b[4], b[5]];
}

static BOOL AGParseCidr(NSString *cidr, struct in_addr *outAddr, int *outPrefix) {
    if (![cidr isKindOfClass:[NSString class]] || cidr.length == 0) return NO;
    NSArray<NSString *> *parts = [cidr componentsSeparatedByString:@"/"];
    if (parts.count > 2) return NO;
    NSString *ipStr = parts[0];
    int prefix = 32;
    if (parts.count == 2) {
        char *endp = NULL;
        long p = strtol(parts[1].UTF8String, &endp, 10);
        if (!endp || *endp != '\0' || p < 0 || p > 32) return NO;
        prefix = (int)p;
    }
    struct in_addr addr;
    if (inet_pton(AF_INET, ipStr.UTF8String, &addr) != 1) return NO;
    uint32_t mask = (prefix == 0) ? 0 : htonl(0xFFFFFFFFu << (32 - prefix));
    addr.s_addr &= mask;
    *outAddr = addr;
    *outPrefix = prefix;
    return YES;
}

static NSString *AGCurrentInterfaceMac(NSString *ifname) {
    if (!ifname.length) return nil;
    struct ifaddrs *ifap = NULL;
    if (getifaddrs(&ifap) != 0) return nil;
    NSString *result = nil;
    for (struct ifaddrs *ifa = ifap; ifa; ifa = ifa->ifa_next) {
        if (!ifa->ifa_name || !ifa->ifa_addr) continue;
        if (ifa->ifa_addr->sa_family != AF_LINK) continue;
        if (strcmp(ifa->ifa_name, ifname.UTF8String) != 0) continue;
        struct sockaddr_dl *sdl = (struct sockaddr_dl *)ifa->ifa_addr;
        if (sdl->sdl_alen == 6) {
            const uint8_t *ll = (const uint8_t *)LLADDR(sdl);
            result = AGFormatMacBytes(ll);
            break;
        }
    }
    freeifaddrs(ifap);
    return result;
}

static pid_t AGFindPidByName(const char *procName) {
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0 };
    size_t len = 0;
    if (sysctl(mib, 4, NULL, &len, NULL, 0) != 0 || len == 0) return -1;
    struct kinfo_proc *procs = malloc(len);
    if (!procs) return -1;
    pid_t found = -1;
    if (sysctl(mib, 4, procs, &len, NULL, 0) == 0) {
        size_t count = len / sizeof(struct kinfo_proc);
        for (size_t i = 0; i < count; i++) {
            if (strcmp(procs[i].kp_proc.p_comm, procName) == 0) {
                found = procs[i].kp_proc.p_pid;
                break;
            }
        }
    }
    free(procs);
    return found;
}

static NSString *AGDhcpdLeasesPath(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:@"/rootfs/var/db/dhcpd_leases"]) return @"/rootfs/var/db/dhcpd_leases";
    if ([fm fileExistsAtPath:@"/var/db/dhcpd_leases"]) return @"/var/db/dhcpd_leases";
    if ([fm fileExistsAtPath:@"/rootfs/var/db"]) return @"/rootfs/var/db/dhcpd_leases";
    return @"/var/db/dhcpd_leases";
}

@implementation AGNetConfigManager {
    dispatch_queue_t _queue;
    int _routeSeq;
    NSMutableArray<NSDictionary *> *_appliedRoutes;
    NSMutableArray<NSDictionary *> *_appliedArp;
    NSMutableDictionary<NSString *, NSString *> *_originalMacs;
    NSMutableSet<NSString *> *_pinnedDhcpMacs;

    void *_scHandle;
    ag_sc_store_create_fn _scStoreCreate;
    ag_sc_store_copy_fn _scStoreCopy;
    ag_sc_store_notify_fn _scStoreNotify;
    ag_sc_prefs_create_fn _scPrefsCreate;
    ag_sc_prefs_get_fn _scPrefsGet;
    ag_sc_prefs_set_fn _scPrefsSet;
    ag_sc_prefs_commit_fn _scPrefsCommit;
    ag_sc_prefs_apply_fn _scPrefsApply;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.netcfg", DISPATCH_QUEUE_SERIAL);
        _routeSeq = 1;
        _appliedRoutes = [NSMutableArray array];
        _appliedArp = [NSMutableArray array];
        _originalMacs = [NSMutableDictionary dictionary];
        _pinnedDhcpMacs = [NSMutableSet set];
        [self loadSystemConfiguration];
    }
    return self;
}

- (void)dealloc {
    if (_scHandle) {
        dlclose(_scHandle);
        _scHandle = NULL;
    }
}

- (void)loadSystemConfiguration {
    _scHandle = dlopen("/System/Library/Frameworks/SystemConfiguration.framework/SystemConfiguration", RTLD_LAZY);
    if (!_scHandle) {
        AGLog(@"SystemConfiguration dlopen failed: %s", dlerror());
        return;
    }
    _scStoreCreate = (ag_sc_store_create_fn)dlsym(_scHandle, "SCDynamicStoreCreate");
    _scStoreCopy   = (ag_sc_store_copy_fn)dlsym(_scHandle, "SCDynamicStoreCopyValue");
    _scStoreNotify = (ag_sc_store_notify_fn)dlsym(_scHandle, "SCDynamicStoreNotifyValue");
    _scPrefsCreate = (ag_sc_prefs_create_fn)dlsym(_scHandle, "SCPreferencesCreate");
    _scPrefsGet    = (ag_sc_prefs_get_fn)dlsym(_scHandle, "SCPreferencesGetValue");
    _scPrefsSet    = (ag_sc_prefs_set_fn)dlsym(_scHandle, "SCPreferencesSetValue");
    _scPrefsCommit = (ag_sc_prefs_commit_fn)dlsym(_scHandle, "SCPreferencesCommitChanges");
    _scPrefsApply  = (ag_sc_prefs_apply_fn)dlsym(_scHandle, "SCPreferencesApplyChanges");
}

#pragma mark - Config Lifecycle

- (void)applyConfig:(NSDictionary *)config {
    dispatch_async(_queue, ^{
        BOOL enabled = [config[@"enabled"] boolValue];
        NSDictionary *net = [config[@"network"] isKindOfClass:[NSDictionary class]] ? config[@"network"] : @{};
        if (!enabled) {
            [self restoreDefaultsLocked];
            return;
        }

        // 1. Sync static routes
        NSArray *desiredRoutes = [net[@"static_routes"] isKindOfClass:[NSArray class]] ? net[@"static_routes"] : @[];
        for (NSDictionary *oldR in [self->_appliedRoutes copy]) {
            if (![desiredRoutes containsObject:oldR]) {
                [self routeOp:NO dst:oldR[@"dst"] gateway:oldR[@"gateway"] interface:oldR[@"interface"] error:nil];
                [self->_appliedRoutes removeObject:oldR];
            }
        }
        for (NSDictionary *r in desiredRoutes) {
            if (![r isKindOfClass:[NSDictionary class]]) continue;
            NSError *err = nil;
            if ([self routeOp:YES dst:r[@"dst"] gateway:r[@"gateway"] interface:r[@"interface"] error:&err]) {
                if (![self->_appliedRoutes containsObject:r]) {
                    [self->_appliedRoutes addObject:r];
                }
            } else {
                AGLog(@"Apply static route %@ failed: %@", r[@"dst"], err.localizedDescription);
            }
        }

        // 2. Sync static ARP entries
        NSArray *desiredArp = [net[@"static_arp"] isKindOfClass:[NSArray class]] ? net[@"static_arp"] : @[];
        for (NSDictionary *oldA in [self->_appliedArp copy]) {
            if (![desiredArp containsObject:oldA]) {
                [self arpOp:NO ip:oldA[@"ip"] mac:oldA[@"mac"] interface:oldA[@"interface"] error:nil];
                [self->_appliedArp removeObject:oldA];
            }
        }
        for (NSDictionary *a in desiredArp) {
            if (![a isKindOfClass:[NSDictionary class]]) continue;
            NSError *err = nil;
            if ([self arpOp:YES ip:a[@"ip"] mac:a[@"mac"] interface:a[@"interface"] error:&err]) {
                if (![self->_appliedArp containsObject:a]) {
                    [self->_appliedArp addObject:a];
                }
            } else {
                AGLog(@"Apply static ARP %@ -> %@ failed: %@", a[@"ip"], a[@"mac"], err.localizedDescription);
            }
        }

        // 3. Sync MAC overrides
        NSDictionary *desiredMacs = [net[@"mac_overrides"] isKindOfClass:[NSDictionary class]] ? net[@"mac_overrides"] : @{};
        for (NSString *ifname in [self->_originalMacs allKeys]) {
            if (!desiredMacs[ifname]) {
                [self restoreMacLocked:ifname error:nil];
            }
        }
        for (NSString *ifname in desiredMacs) {
            NSString *mac = desiredMacs[ifname];
            if ([mac isKindOfClass:[NSString class]] && mac.length > 0) {
                [self setMacLocked:mac onInterface:ifname error:nil];
            }
        }

        // 4. Sync static DHCP leases
        NSArray *leases = [net[@"static_dhcp_leases"] isKindOfClass:[NSArray class]] ? net[@"static_dhcp_leases"] : @[];
        if (leases.count > 0 || self->_pinnedDhcpMacs.count > 0) {
            [self syncStaticDhcpLeasesLocked:leases error:nil];
        }
    });
}

- (void)restoreDefaults {
    dispatch_sync(_queue, ^{
        [self restoreDefaultsLocked];
    });
}

- (void)restoreDefaultsLocked {
    for (NSDictionary *r in [self->_appliedRoutes copy]) {
        [self routeOp:NO dst:r[@"dst"] gateway:r[@"gateway"] interface:r[@"interface"] error:nil];
    }
    [self->_appliedRoutes removeAllObjects];

    for (NSDictionary *a in [self->_appliedArp copy]) {
        [self arpOp:NO ip:a[@"ip"] mac:a[@"mac"] interface:a[@"interface"] error:nil];
    }
    [self->_appliedArp removeAllObjects];

    for (NSString *ifname in [self->_originalMacs allKeys]) {
        [self restoreMacLocked:ifname error:nil];
    }
    [self->_originalMacs removeAllObjects];

    if (self->_pinnedDhcpMacs.count > 0) {
        [self syncStaticDhcpLeasesLocked:@[] error:nil];
    }
}

#pragma mark - Static IPv4 Routes (PF_ROUTE)

- (BOOL)routeOp:(BOOL)add
            dst:(NSString *)dst
        gateway:(NSString *)gateway
      interface:(NSString *)ifname
          error:(NSError **)error {
    struct in_addr dstAddr;
    int prefix = 32;
    if (!AGParseCidr(dst, &dstAddr, &prefix)) {
        if (error) *error = AGNetCfgError(-32602, @"Invalid destination CIDR (expected e.g. 10.8.0.0/16)");
        return NO;
    }

    BOOL hasGw = ([gateway isKindOfClass:[NSString class]] && gateway.length > 0);
    BOOL hasIf = ([ifname isKindOfClass:[NSString class]] && ifname.length > 0);
    if (add && !hasGw && !hasIf) {
        if (error) *error = AGNetCfgError(-32602, @"Static route requires gateway IP or interface");
        return NO;
    }

    struct in_addr gwAddr;
    if (hasGw && inet_pton(AF_INET, gateway.UTF8String, &gwAddr) != 1) {
        if (error) *error = AGNetCfgError(-32602, @"Invalid gateway IPv4 address");
        return NO;
    }

    unsigned int ifIndex = 0;
    if (hasIf) {
        ifIndex = if_nametoindex(ifname.UTF8String);
        if (ifIndex == 0 && add) {
            if (error) *error = AGNetCfgError(-32003, [NSString stringWithFormat:@"Interface not found: %@", ifname]);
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

    AGLog(@"Static route %@: %@ via %@/%@", add ? @"added" : @"deleted", dst, gateway ?: @"-", ifname ?: @"-");
    return YES;
}

- (BOOL)addStaticRouteDst:(NSString *)dst gateway:(NSString *)gateway interface:(NSString *)ifname error:(NSError **)error {
    __block BOOL ok = NO;
    __block NSError *localErr = nil;
    dispatch_sync(_queue, ^{
        ok = [self routeOp:YES dst:dst gateway:gateway interface:ifname error:&localErr];
        if (ok) {
            NSDictionary *entry = @{ @"dst": dst ?: @"", @"gateway": gateway ?: @"", @"interface": ifname ?: @"" };
            if (![self->_appliedRoutes containsObject:entry]) [self->_appliedRoutes addObject:entry];
        }
    });
    if (!ok && error) *error = localErr;
    return ok;
}

- (BOOL)deleteStaticRouteDst:(NSString *)dst gateway:(NSString *)gateway interface:(NSString *)ifname error:(NSError **)error {
    __block BOOL ok = NO;
    __block NSError *localErr = nil;
    dispatch_sync(_queue, ^{
        ok = [self routeOp:NO dst:dst gateway:gateway interface:ifname error:&localErr];
    });
    if (!ok && error) *error = localErr;
    return ok;
}

#pragma mark - Static ARP Bindings (PF_ROUTE)

- (BOOL)arpOp:(BOOL)add ip:(NSString *)ip mac:(NSString *)mac interface:(NSString *)ifname error:(NSError **)error {
    struct in_addr ipAddr;
    if (![ip isKindOfClass:[NSString class]] || inet_pton(AF_INET, ip.UTF8String, &ipAddr) != 1) {
        if (error) *error = AGNetCfgError(-32602, @"Invalid IPv4 address for ARP entry");
        return NO;
    }

    uint8_t macBytes[6] = {0};
    if (add && !AGParseMacBytes(mac, macBytes)) {
        if (error) *error = AGNetCfgError(-32602, @"Invalid MAC address (expected xx:xx:xx:xx:xx:xx)");
        return NO;
    }

    unsigned int ifIndex = 0;
    if ([ifname isKindOfClass:[NSString class]] && ifname.length > 0) {
        ifIndex = if_nametoindex(ifname.UTF8String);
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
            // Delete existing dynamic/static entry then re-add
            [self arpOp:NO ip:ip mac:nil interface:ifname error:nil];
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
                                                add ? @"add" : @"delete", ip, strerror(savedErrno)]);
            }
            return NO;
        }
    }

    AGLog(@"Static ARP %@: %@ -> %@", add ? @"added" : @"deleted", ip, mac ?: @"-");
    return YES;
}

- (BOOL)addStaticArpIp:(NSString *)ip mac:(NSString *)mac interface:(NSString *)ifname error:(NSError **)error {
    __block BOOL ok = NO;
    __block NSError *localErr = nil;
    dispatch_sync(_queue, ^{
        ok = [self arpOp:YES ip:ip mac:mac interface:ifname error:&localErr];
        if (ok) {
            NSDictionary *entry = @{ @"ip": ip ?: @"", @"mac": mac ?: @"", @"interface": ifname ?: @"" };
            if (![self->_appliedArp containsObject:entry]) [self->_appliedArp addObject:entry];
        }
    });
    if (!ok && error) *error = localErr;
    return ok;
}

- (BOOL)deleteStaticArpIp:(NSString *)ip error:(NSError **)error {
    __block BOOL ok = NO;
    __block NSError *localErr = nil;
    dispatch_sync(_queue, ^{
        ok = [self arpOp:NO ip:ip mac:nil interface:nil error:&localErr];
    });
    if (!ok && error) *error = localErr;
    return ok;
}

#pragma mark - Interface MAC Address Modification (SIOCSIFLLADDR)

+ (NSString *)randomLocalMac {
    uint8_t b[6];
    arc4random_buf(b, sizeof(b));
    b[0] = (uint8_t)((b[0] & 0xFE) | 0x02); // unicast, locally administered
    return AGFormatMacBytes(b);
}

- (BOOL)setMacLocked:(NSString *)mac onInterface:(NSString *)ifname error:(NSError **)error {
    if (![ifname isKindOfClass:[NSString class]] || ifname.length == 0 || ifname.length >= IFNAMSIZ) {
        if (error) *error = AGNetCfgError(-32602, @"Invalid interface name");
        return NO;
    }
    uint8_t macBytes[6] = {0};
    if (!AGParseMacBytes(mac, macBytes)) {
        if (error) *error = AGNetCfgError(-32602, @"Invalid MAC address (expected xx:xx:xx:xx:xx:xx)");
        return NO;
    }
    if ((macBytes[0] & 0x01) != 0) {
        if (error) *error = AGNetCfgError(-32602, @"Multicast MAC address not allowed (first octet must be even)");
        return NO;
    }

    NSString *currentMac = AGCurrentInterfaceMac(ifname);
    if (!currentMac) {
        if (error) *error = AGNetCfgError(-32003, [NSString stringWithFormat:@"Interface %@ has no Ethernet MAC", ifname]);
        return NO;
    }
    NSString *normTarget = AGFormatMacBytes(macBytes);
    if ([currentMac caseInsensitiveCompare:normTarget] == NSOrderedSame) {
        return YES;
    }

    if (!_originalMacs[ifname]) {
        _originalMacs[ifname] = currentMac;
    }

    int s = socket(AF_INET, SOCK_DGRAM, 0);
    if (s < 0) {
        if (error) *error = AGNetCfgError(-32004, @"socket failed");
        return NO;
    }
    struct ifreq ifr;
    memset(&ifr, 0, sizeof(ifr));
    strlcpy(ifr.ifr_name, ifname.UTF8String, sizeof(ifr.ifr_name));
    ifr.ifr_addr.sa_len = 6;
    ifr.ifr_addr.sa_family = AF_LINK;
    memcpy(ifr.ifr_addr.sa_data, macBytes, 6);

    int rc = ioctl(s, SIOCSIFLLADDR, &ifr);
    int savedErrno = errno;
    close(s);

    if (rc != 0) {
        if (error) {
            *error = AGNetCfgError(-32004, [NSString stringWithFormat:@"SIOCSIFLLADDR on %@ failed: %s", ifname, strerror(savedErrno)]);
        }
        return NO;
    }

    AGLog(@"MAC changed on %@: %@ -> %@", ifname, currentMac, normTarget);
    return YES;
}

- (BOOL)restoreMacLocked:(NSString *)ifname error:(NSError **)error {
    NSString *orig = _originalMacs[ifname];
    if (!orig) {
        if (error) *error = AGNetCfgError(-32003, @"No saved original MAC for interface");
        return NO;
    }
    BOOL ok = [self setMacLocked:orig onInterface:ifname error:error];
    if (ok) {
        [_originalMacs removeObjectForKey:ifname];
    }
    return ok;
}

- (BOOL)setMacAddress:(NSString *)mac onInterface:(NSString *)ifname error:(NSError **)error {
    __block BOOL ok = NO;
    __block NSError *localErr = nil;
    dispatch_sync(_queue, ^{
        ok = [self setMacLocked:mac onInterface:ifname error:&localErr];
    });
    if (!ok && error) *error = localErr;
    return ok;
}

- (BOOL)restoreMacOnInterface:(NSString *)ifname error:(NSError **)error {
    __block BOOL ok = NO;
    __block NSError *localErr = nil;
    dispatch_sync(_queue, ^{
        ok = [self restoreMacLocked:ifname error:&localErr];
    });
    if (!ok && error) *error = localErr;
    return ok;
}

- (NSDictionary<NSString *, NSString *> *)originalMacs {
    __block NSDictionary *copy = nil;
    dispatch_sync(_queue, ^{ copy = [self->_originalMacs copy]; });
    return copy ?: @{};
}

#pragma mark - DHCP Client Info & Control (SystemConfiguration + SIOCAIFADDR)

- (NSString *)findServiceIdForInterface:(NSString *)ifname prefs:(CFTypeRef)prefs {
    if (!prefs || !_scPrefsGet) return nil;
    NSDictionary *services = (__bridge NSDictionary *)_scPrefsGet(prefs, CFSTR("NetworkServices"));
    if (![services isKindOfClass:[NSDictionary class]]) return nil;
    for (NSString *sid in services) {
        NSDictionary *svc = services[sid];
        if (![svc isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *iface = svc[@"Interface"];
        if ([iface isKindOfClass:[NSDictionary class]] &&
            [iface[@"DeviceName"] isKindOfClass:[NSString class]] &&
            [iface[@"DeviceName"] isEqualToString:ifname]) {
            return sid;
        }
    }
    return nil;
}

- (NSDictionary *)dhcpClientInfoForInterface:(NSString *)ifname {
    NSMutableDictionary *out = [@{
        @"interface": ifname ?: @"",
        @"method": @"unknown",
        @"managed": @NO,
        @"ip": @"",
        @"netmask": @"",
        @"router": @"",
        @"dhcp_server": @"",
        @"dns": @[],
        @"lease_duration": @0
    } mutableCopy];
    if (!ifname.length || !_scStoreCreate || !_scStoreCopy) return out;

    CFTypeRef store = _scStoreCreate(kCFAllocatorDefault, CFSTR("AirGate"), NULL, NULL);
    if (store) {
        NSString *ipv4Key = [NSString stringWithFormat:@"State:/Network/Interface/%@/IPv4", ifname];
        CFPropertyListRef ipv4Val = _scStoreCopy(store, (__bridge CFStringRef)ipv4Key);
        if (ipv4Val && CFGetTypeID(ipv4Val) == CFDictionaryGetTypeID()) {
            NSDictionary *d = (__bridge NSDictionary *)ipv4Val;
            NSArray *addrs = d[@"Addresses"];
            NSArray *masks = d[@"SubnetMasks"];
            if ([addrs isKindOfClass:[NSArray class]] && addrs.count > 0) out[@"ip"] = addrs[0];
            if ([masks isKindOfClass:[NSArray class]] && masks.count > 0) out[@"netmask"] = masks[0];
            if ([d[@"Router"] isKindOfClass:[NSString class]]) out[@"router"] = d[@"Router"];
        }
        if (ipv4Val) CFRelease(ipv4Val);

        NSString *dhcpKey = [NSString stringWithFormat:@"State:/Network/Interface/%@/DHCP", ifname];
        CFPropertyListRef dhcpVal = _scStoreCopy(store, (__bridge CFStringRef)dhcpKey);
        if (dhcpVal && CFGetTypeID(dhcpVal) == CFDictionaryGetTypeID()) {
            NSDictionary *d = (__bridge NSDictionary *)dhcpVal;
            out[@"method"] = @"dhcp";
            if ([d[@"ServerIdentifier"] isKindOfClass:[NSData class]]) {
                NSData *srv = d[@"ServerIdentifier"];
                if (srv.length == 4) {
                    char buf[INET_ADDRSTRLEN] = {0};
                    inet_ntop(AF_INET, srv.bytes, buf, sizeof(buf));
                    out[@"dhcp_server"] = [NSString stringWithUTF8String:buf];
                }
            }
            if ([d[@"LeaseDuration"] isKindOfClass:[NSNumber class]]) {
                out[@"lease_duration"] = d[@"LeaseDuration"];
            }
        }
        if (dhcpVal) CFRelease(dhcpVal);

        NSString *dnsKey = [NSString stringWithFormat:@"State:/Network/Interface/%@/DNS", ifname];
        CFPropertyListRef dnsVal = _scStoreCopy(store, (__bridge CFStringRef)dnsKey);
        if (dnsVal && CFGetTypeID(dnsVal) == CFDictionaryGetTypeID()) {
            NSDictionary *d = (__bridge NSDictionary *)dnsVal;
            if ([d[@"ServerAddresses"] isKindOfClass:[NSArray class]]) {
                out[@"dns"] = d[@"ServerAddresses"];
            }
        }
        if (dnsVal) CFRelease(dnsVal);
        CFRelease(store);
    }

    if (_scPrefsCreate && _scPrefsGet) {
        CFTypeRef prefs = _scPrefsCreate(kCFAllocatorDefault, CFSTR("AirGate"), NULL);
        if (prefs) {
            NSString *sid = [self findServiceIdForInterface:ifname prefs:prefs];
            if (sid) {
                out[@"managed"] = @YES;
                out[@"service_id"] = sid;
                NSDictionary *services = (__bridge NSDictionary *)_scPrefsGet(prefs, CFSTR("NetworkServices"));
                NSDictionary *ipv4Cfg = services[sid][@"IPv4"];
                if ([ipv4Cfg isKindOfClass:[NSDictionary class]]) {
                    NSString *cm = ipv4Cfg[@"ConfigMethod"];
                    if ([cm isKindOfClass:[NSString class]]) {
                        out[@"method"] = [cm lowercaseString];
                    }
                }
            }
            CFRelease(prefs);
        }
    }
    return out;
}

- (BOOL)renewDhcpClientOnInterface:(NSString *)ifname error:(NSError **)error {
    if (![ifname isKindOfClass:[NSString class]] || ifname.length == 0) {
        if (error) *error = AGNetCfgError(-32602, @"Missing interface name");
        return NO;
    }
    BOOL triggered = NO;
    if (_scStoreCreate && _scStoreNotify) {
        CFTypeRef store = _scStoreCreate(kCFAllocatorDefault, CFSTR("AirGate"), NULL, NULL);
        if (store) {
            NSString *key = [NSString stringWithFormat:@"State:/Network/Interface/%@/RefreshConfiguration", ifname];
            if (_scStoreNotify(store, (__bridge CFStringRef)key)) {
                triggered = YES;
            }
            CFRelease(store);
        }
    }
    if (_scPrefsCreate && _scPrefsApply) {
        CFTypeRef prefs = _scPrefsCreate(kCFAllocatorDefault, CFSTR("AirGate"), NULL);
        if (prefs) {
            if ([self findServiceIdForInterface:ifname prefs:prefs]) {
                if (_scPrefsApply(prefs)) triggered = YES;
            }
            CFRelease(prefs);
        }
    }
    if (!triggered && error) {
        *error = AGNetCfgError(-32004, @"SystemConfiguration refresh unavailable");
        return NO;
    }
    AGLog(@"DHCP client refresh triggered on %@", ifname);
    return YES;
}

- (BOOL)setStaticIpv4IoctlOnInterface:(NSString *)ifname ip:(NSString *)ip netmask:(NSString *)netmask error:(NSError **)error {
    struct in_addr ipAddr, maskAddr;
    if (inet_pton(AF_INET, ip.UTF8String, &ipAddr) != 1 || inet_pton(AF_INET, netmask.UTF8String, &maskAddr) != 1) {
        if (error) *error = AGNetCfgError(-32602, @"Invalid IPv4 address or netmask");
        return NO;
    }
    int s = socket(AF_INET, SOCK_DGRAM, 0);
    if (s < 0) {
        if (error) *error = AGNetCfgError(-32004, @"socket failed");
        return NO;
    }
    struct ifaliasreq ifra;
    memset(&ifra, 0, sizeof(ifra));
    strlcpy(ifra.ifra_name, ifname.UTF8String, sizeof(ifra.ifra_name));

    struct sockaddr_in *sin = (struct sockaddr_in *)&ifra.ifra_addr;
    sin->sin_len = sizeof(*sin);
    sin->sin_family = AF_INET;
    sin->sin_addr = ipAddr;

    struct sockaddr_in *smask = (struct sockaddr_in *)&ifra.ifra_mask;
    smask->sin_len = sizeof(*smask);
    smask->sin_family = AF_INET;
    smask->sin_addr = maskAddr;

    struct sockaddr_in *sbcast = (struct sockaddr_in *)&ifra.ifra_broadaddr;
    sbcast->sin_len = sizeof(*sbcast);
    sbcast->sin_family = AF_INET;
    sbcast->sin_addr.s_addr = ipAddr.s_addr | ~maskAddr.s_addr;

    int rc = ioctl(s, SIOCAIFADDR, &ifra);
    int savedErrno = errno;
    close(s);
    if (rc != 0) {
        if (error) *error = AGNetCfgError(-32004, [NSString stringWithFormat:@"SIOCAIFADDR on %@ failed: %s", ifname, strerror(savedErrno)]);
        return NO;
    }
    AGLog(@"Static IPv4 applied via ioctl on %@: %@/%@", ifname, ip, netmask);
    return YES;
}

- (BOOL)setDhcpClientStaticOnInterface:(NSString *)ifname
                                    ip:(NSString *)ip
                               netmask:(NSString *)netmask
                                router:(NSString *)router
                                 error:(NSError **)error {
    struct in_addr testAddr;
    if (![ifname isKindOfClass:[NSString class]] || ifname.length == 0) {
        if (error) *error = AGNetCfgError(-32602, @"Missing interface name");
        return NO;
    }
    if (![ip isKindOfClass:[NSString class]] || inet_pton(AF_INET, ip.UTF8String, &testAddr) != 1) {
        if (error) *error = AGNetCfgError(-32602, @"Invalid IPv4 address");
        return NO;
    }
    NSString *mask = ([netmask isKindOfClass:[NSString class]] && netmask.length > 0) ? netmask : @"255.255.255.0";
    if (inet_pton(AF_INET, mask.UTF8String, &testAddr) != 1) {
        if (error) *error = AGNetCfgError(-32602, @"Invalid subnet mask");
        return NO;
    }
    if ([router isKindOfClass:[NSString class]] && router.length > 0 && inet_pton(AF_INET, router.UTF8String, &testAddr) != 1) {
        if (error) *error = AGNetCfgError(-32602, @"Invalid router IPv4 address");
        return NO;
    }

    if (_scPrefsCreate && _scPrefsGet && _scPrefsSet && _scPrefsCommit && _scPrefsApply) {
        CFTypeRef prefs = _scPrefsCreate(kCFAllocatorDefault, CFSTR("AirGate"), NULL);
        if (prefs) {
            NSString *sid = [self findServiceIdForInterface:ifname prefs:prefs];
            if (sid) {
                NSMutableDictionary *services = [(__bridge NSDictionary *)_scPrefsGet(prefs, CFSTR("NetworkServices")) mutableCopy];
                NSMutableDictionary *svc = [services[sid] mutableCopy];
                NSMutableDictionary *ipv4 = [@{
                    @"ConfigMethod": @"Manual",
                    @"Addresses": @[ip],
                    @"SubnetMasks": @[mask]
                } mutableCopy];
                if ([router isKindOfClass:[NSString class]] && router.length > 0) {
                    ipv4[@"Router"] = router;
                }
                svc[@"IPv4"] = ipv4;
                services[sid] = svc;
                BOOL ok = _scPrefsSet(prefs, CFSTR("NetworkServices"), (__bridge CFPropertyListRef)services)
                          && _scPrefsCommit(prefs)
                          && _scPrefsApply(prefs);
                CFRelease(prefs);
                if (ok) {
                    AGLog(@"Static IPv4 applied via SCPreferences on %@: %@/%@ gw=%@", ifname, ip, mask, router ?: @"-");
                    return YES;
                }
            } else {
                CFRelease(prefs);
            }
        }
    }

    // Fallback for unmanaged interfaces (e.g. raw USB Ethernet)
    return [self setStaticIpv4IoctlOnInterface:ifname ip:ip netmask:mask error:error];
}

- (BOOL)setDhcpClientAutoOnInterface:(NSString *)ifname error:(NSError **)error {
    if (![ifname isKindOfClass:[NSString class]] || ifname.length == 0) {
        if (error) *error = AGNetCfgError(-32602, @"Missing interface name");
        return NO;
    }
    if (!_scPrefsCreate || !_scPrefsGet || !_scPrefsSet || !_scPrefsCommit || !_scPrefsApply) {
        if (error) *error = AGNetCfgError(-32004, @"SystemConfiguration unavailable");
        return NO;
    }
    CFTypeRef prefs = _scPrefsCreate(kCFAllocatorDefault, CFSTR("AirGate"), NULL);
    if (!prefs) {
        if (error) *error = AGNetCfgError(-32004, @"SCPreferencesCreate failed");
        return NO;
    }
    NSString *sid = [self findServiceIdForInterface:ifname prefs:prefs];
    if (!sid) {
        CFRelease(prefs);
        if (error) *error = AGNetCfgError(-32003, [NSString stringWithFormat:@"No SystemConfiguration service for %@", ifname]);
        return NO;
    }
    NSMutableDictionary *services = [(__bridge NSDictionary *)_scPrefsGet(prefs, CFSTR("NetworkServices")) mutableCopy];
    NSMutableDictionary *svc = [services[sid] mutableCopy];
    svc[@"IPv4"] = @{ @"ConfigMethod": @"DHCP" };
    services[sid] = svc;
    BOOL ok = _scPrefsSet(prefs, CFSTR("NetworkServices"), (__bridge CFPropertyListRef)services)
              && _scPrefsCommit(prefs)
              && _scPrefsApply(prefs);
    CFRelease(prefs);
    if (!ok) {
        if (error) *error = AGNetCfgError(-32004, @"Failed to commit DHCP config");
        return NO;
    }
    AGLog(@"DHCP client set to Auto on %@", ifname);
    return YES;
}

#pragma mark - Hotspot Static DHCP Leases (bootpd /var/db/dhcpd_leases)

- (BOOL)syncStaticDhcpLeasesLocked:(NSArray<NSDictionary *> *)leases error:(NSError **)error {
    NSMutableArray<NSDictionary *> *validLeases = [NSMutableArray array];
    NSMutableSet<NSString *> *targetMacs = [NSMutableSet set];
    NSMutableSet<NSString *> *targetIps = [NSMutableSet set];

    for (NSDictionary *item in leases) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        uint8_t macBytes[6];
        NSString *rawMac = item[@"mac"];
        NSString *ip = item[@"ip"];
        if (!AGParseMacBytes(rawMac, macBytes)) continue;
        struct in_addr ipAddr;
        if (![ip isKindOfClass:[NSString class]] || inet_pton(AF_INET, ip.UTF8String, &ipAddr) != 1) continue;
        NSString *normMac = AGFormatMacBytes(macBytes);
        NSString *name = [item[@"name"] isKindOfClass:[NSString class]] ? item[@"name"] : @"";
        [validLeases addObject:@{ @"mac": normMac, @"ip": ip, @"name": name }];
        [targetMacs addObject:normMac];
        [targetIps addObject:ip];
    }

    NSString *path = AGDhcpdLeasesPath();
    NSString *existing = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";

    // Parse existing { ... } blocks and drop conflicts or previously AirGate-pinned entries
    NSMutableArray<NSString *> *keptBlocks = [NSMutableArray array];
    NSMutableArray<NSString *> *curLines = nil;
    NSString *curMac = nil;
    NSString *curIp = nil;
    for (NSString *line in [existing componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([trimmed isEqualToString:@"{"]) {
            curLines = [NSMutableArray arrayWithObject:@"{"];
            curMac = nil;
            curIp = nil;
        } else if ([trimmed isEqualToString:@"}"] && curLines) {
            [curLines addObject:@"}"];
            BOOL drop = (curMac && ([targetMacs containsObject:curMac] || [_pinnedDhcpMacs containsObject:curMac]))
                        || (curIp && [targetIps containsObject:curIp]);
            if (!drop) {
                [keptBlocks addObject:[curLines componentsJoinedByString:@"\n"]];
            }
            curLines = nil;
        } else if (curLines) {
            [curLines addObject:line];
            if ([trimmed hasPrefix:@"hw_address="]) {
                NSString *v = [trimmed substringFromIndex:11];
                NSRange comma = [v rangeOfString:@","];
                if (comma.location != NSNotFound) v = [v substringFromIndex:comma.location + 1];
                curMac = [v lowercaseString];
            } else if ([trimmed hasPrefix:@"ip_address="]) {
                curIp = [trimmed substringFromIndex:11];
            }
        }
    }

    for (NSDictionary *entry in validLeases) {
        NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithObject:@"{"];
        NSString *name = entry[@"name"];
        if (name.length > 0) {
            NSString *safeName = [[name componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] componentsJoinedByString:@"-"];
            [lines addObject:[NSString stringWithFormat:@"\tname=%@", safeName]];
        }
        [lines addObject:[NSString stringWithFormat:@"\tip_address=%@", entry[@"ip"]]];
        [lines addObject:[NSString stringWithFormat:@"\thw_address=1,%@", entry[@"mac"]]];
        [lines addObject:[NSString stringWithFormat:@"\tidentifier=1,%@", entry[@"mac"]]];
        [lines addObject:@"\tlease=0x7fffffff"];
        [lines addObject:@"}"];
        [keptBlocks addObject:[lines componentsJoinedByString:@"\n"]];
    }

    NSString *finalContent = keptBlocks.count > 0
        ? [[keptBlocks componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"]
        : @"";
    NSString *tmpPath = [path stringByAppendingString:@".airgate.tmp"];
    NSError *writeErr = nil;
    if (![finalContent writeToFile:tmpPath atomically:NO encoding:NSUTF8StringEncoding error:&writeErr]) {
        if (error) *error = AGNetCfgError(-32004, writeErr.localizedDescription ?: @"Failed to write dhcpd_leases");
        return NO;
    }
    chmod(tmpPath.UTF8String, 0644);
    if (rename(tmpPath.UTF8String, path.UTF8String) != 0) {
        unlink(tmpPath.UTF8String);
        if (error) *error = AGNetCfgError(-32004, [NSString stringWithFormat:@"rename dhcpd_leases failed: %s", strerror(errno)]);
        return NO;
    }

    [_pinnedDhcpMacs removeAllObjects];
    [_pinnedDhcpMacs unionSet:targetMacs];

    pid_t bootpdPid = AGFindPidByName("bootpd");
    if (bootpdPid > 0) {
        kill(bootpdPid, SIGHUP);
        AGLog(@"Synced %lu static DHCP leases to %@ and sent SIGHUP to bootpd (pid=%d)",
              (unsigned long)validLeases.count, path, bootpdPid);
    } else {
        AGLog(@"Synced %lu static DHCP leases to %@ (bootpd not running)", (unsigned long)validLeases.count, path);
    }
    return YES;
}

- (BOOL)syncStaticDhcpLeases:(NSArray<NSDictionary *> *)leases error:(NSError **)error {
    __block BOOL ok = NO;
    __block NSError *localErr = nil;
    dispatch_sync(_queue, ^{
        ok = [self syncStaticDhcpLeasesLocked:leases error:&localErr];
    });
    if (!ok && error) *error = localErr;
    return ok;
}

@end
