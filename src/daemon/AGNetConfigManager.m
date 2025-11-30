#import "AGNetConfigManager.h"
#import "AGRouteArpManager.h"
#import "AGDhcpConfigManager.h"
#import "AGLog.h"
#import "AGRouteCompat.h"
#import <errno.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <net/if_dl.h>
#import <sys/ioctl.h>
#import <sys/socket.h>
#import <unistd.h>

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

@implementation AGNetConfigManager {
    dispatch_queue_t _queue;
    AGRouteArpManager *_routeArp;
    AGDhcpConfigManager *_dhcp;
    NSMutableDictionary<NSString *, NSString *> *_originalMacs;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.netcfg", DISPATCH_QUEUE_SERIAL);
        _routeArp = [[AGRouteArpManager alloc] init];
        _dhcp = [[AGDhcpConfigManager alloc] initWithRouteArpManager:_routeArp];
        _originalMacs = [NSMutableDictionary dictionary];
    }
    return self;
}

#pragma mark - Config Lifecycle

- (void)applyConfig:(NSDictionary *)config {
    NSDictionary *cfgCopy = [config copy];
    dispatch_async(_queue, ^{
        BOOL enabled = [cfgCopy[@"enabled"] boolValue];
        NSDictionary *net = [cfgCopy[@"network"] isKindOfClass:[NSDictionary class]] ? cfgCopy[@"network"] : @{};
        if (!enabled) {
            [self restoreDefaultsLocked];
            return;
        }

        // 1. Sync static routes
        NSArray *desiredRoutes = [net[@"static_routes"] isKindOfClass:[NSArray class]] ? net[@"static_routes"] : @[];
        [self->_routeArp syncStaticRoutes:desiredRoutes];

        // 2. Sync static ARP entries
        NSArray *desiredArp = [net[@"static_arp"] isKindOfClass:[NSArray class]] ? net[@"static_arp"] : @[];
        [self->_routeArp syncStaticArp:desiredArp];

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
        if (leases.count > 0 || [self->_dhcp hasPinnedDhcpLeases]) {
            [self->_dhcp syncStaticDhcpLeases:leases error:nil];
        }
    });
}

- (void)restoreDefaults {
    dispatch_sync(_queue, ^{
        [self restoreDefaultsLocked];
    });
}

- (void)restoreDefaultsLocked {
    [_routeArp restoreDefaults];

    for (NSString *ifname in [_originalMacs allKeys]) {
        [self restoreMacLocked:ifname error:nil];
    }
    [_originalMacs removeAllObjects];

    if ([_dhcp hasPinnedDhcpLeases]) {
        [_dhcp syncStaticDhcpLeases:@[] error:nil];
    }
}

#pragma mark - Static IPv4 Routes & ARP (Delegated)

- (BOOL)addStaticRouteDst:(NSString *)dst gateway:(NSString *)gateway interface:(NSString *)ifname error:(NSError **)error {
    return [_routeArp addStaticRouteDst:dst gateway:gateway interface:ifname error:error];
}

- (BOOL)deleteStaticRouteDst:(NSString *)dst gateway:(NSString *)gateway interface:(NSString *)ifname error:(NSError **)error {
    return [_routeArp deleteStaticRouteDst:dst gateway:gateway interface:ifname error:error];
}

- (BOOL)addStaticArpIp:(NSString *)ip mac:(NSString *)mac interface:(NSString *)ifname error:(NSError **)error {
    return [_routeArp addStaticArpIp:ip mac:mac interface:ifname error:error];
}

- (BOOL)deleteStaticArpIp:(NSString *)ip error:(NSError **)error {
    return [_routeArp deleteStaticArpIp:ip error:error];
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

    // Record original MAC only after SIOCSIFLLADDR succeeds
    if (!_originalMacs[ifname]) {
        _originalMacs[ifname] = currentMac;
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

#pragma mark - DHCP Client & Hotspot Static Leases (Delegated)

- (NSDictionary *)dhcpClientInfoForInterface:(NSString *)ifname {
    return [_dhcp dhcpClientInfoForInterface:ifname];
}

- (BOOL)renewDhcpClientOnInterface:(NSString *)ifname error:(NSError **)error {
    return [_dhcp renewDhcpClientOnInterface:ifname error:error];
}

- (BOOL)setDhcpClientStaticOnInterface:(NSString *)ifname
                                    ip:(NSString *)ip
                               netmask:(NSString *)netmask
                                router:(NSString *)router
                                 error:(NSError **)error {
    return [_dhcp setDhcpClientStaticOnInterface:ifname ip:ip netmask:netmask router:router error:error];
}

- (BOOL)setDhcpClientAutoOnInterface:(NSString *)ifname error:(NSError **)error {
    return [_dhcp setDhcpClientAutoOnInterface:ifname error:error];
}

- (BOOL)syncStaticDhcpLeases:(NSArray<NSDictionary *> *)leases error:(NSError **)error {
    return [_dhcp syncStaticDhcpLeases:leases error:error];
}

@end
