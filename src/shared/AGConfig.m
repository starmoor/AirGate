#import "AGConfig.h"
#import "AGPaths.h"
#import <arpa/inet.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <net/if_dl.h>
#import <netinet/in.h>
#import <sys/ioctl.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <unistd.h>

NSDictionary *AGConfigDefault(void) {
    return @{
        @"version": @1,
        @"enabled": @YES,
        @"uplink": @{
            @"mode": @"wifi",
            @"interface": @"",
            @"allow_offline_cellular": @NO,
            @"failover_enabled": @NO,
            @"fallback_interface": @"pdp_ip0",
            @"excluded_utuns": @[]
        },
        @"hotspot": @{
            @"max_hosts": @0,
            @"keep_wifi_connected": @YES,
            @"carplay_yield": @YES,
            @"auto_off_idle_sec": @0,
            @"band": @"auto"
        },
        @"telemetry": @{
            @"enabled": @NO,
            @"interval_ms": @2000
        },
        @"firewall": @{
            @"blocked_ips": @[]
        },
        @"redirect": @{
            @"enabled": @NO,
            @"rules": @[]
        },
        @"dns_override": @{
            @"enabled": @NO,
            @"server": @"",
            @"port": @53
        },
        @"port_forwards": @[],
        @"clients": @{
            @"aliases": @{}
        },
        @"gateway": @{
            @"ip_ttl": @0,
            @"bridge_mss_reduce": @(-1),
            @"tcp_ecn_out": @(-1),
            @"tcp_ecn_in": @(-1),
            @"tcp_fastopen": @(-1),
            @"tcp_autorcvbufmax": @0,
            @"tcp_autosndbufmax": @0
        },
        @"network": @{
            @"static_routes": @[],
            @"static_arp": @[],
            @"static_dhcp_leases": @[],
            @"mac_overrides": @{},
            @"mdns_reflector_enabled": @NO
        },
        @"power": @{
            @"mode": @"system",
            @"low_battery_threshold": @0,
            @"pause_heavy_on_lpm": @YES,
            @"disable_hotspot_on_lpm": @NO
        },
        @"subnet_router": @{
            @"enabled": @NO,
            @"inbound_if": @"auto",
            @"targets": @[@"en0"],
            @"masquerade": @YES
        },
        @"natpmp": @{
            @"enabled": @NO,
            @"listen_if": @"bridge100",
            @"external_if": @"auto",
            @"max_leases": @64,
            @"max_lifetime_sec": @7200
        },
        @"upnp": @{
            @"enabled": @NO,
            @"listen_if": @"bridge100",
            @"external_if": @"auto",
            @"http_port": @5352,
            @"max_leases": @64,
            @"max_lifetime_sec": @7200
        },
        @"usb_wan": @{
            @"enabled": @NO,
            @"mode": @"nat",
            @"auto_hotspot": @YES
        },
        @"local_dns": @{
            @"enabled": @NO,
            @"domain": @"lan",
            @"listen_port": @5354,
            @"upstream": @"223.5.5.5",
            @"auto_dhcp_hosts": @YES,
            @"hosts": @{}
        },
        @"ipv6_gateway": @{
            @"enabled": @NO,
            @"upstream_if": @"auto"
        },
        @"wifi_keepalive": @{
            @"mode": @"off"
        },
        @"capture": @{
            @"enabled": @NO
        }
    };
}

NSDictionary *AGConfigMerge(NSDictionary *base, NSDictionary *patch) {
    NSMutableDictionary *merged = [base mutableCopy];
    for (NSString *key in patch) {
        id patchVal = patch[key];
        id baseVal = merged[key];
        if ([baseVal isKindOfClass:[NSDictionary class]] && [patchVal isKindOfClass:[NSDictionary class]]) {
            merged[key] = AGConfigMerge(baseVal, patchVal);
        } else {
            merged[key] = patchVal;
        }
    }
    return [merged copy];
}

#import <os/lock.h>

static os_unfair_lock gConfigCacheLock = OS_UNFAIR_LOCK_INIT;
static NSDictionary *gCachedConfig = nil;
static struct timespec gCachedMtime = {0, 0};
static off_t gCachedSize = -1;
static ino_t gCachedIno = 0;

NSDictionary *AGConfigLoad(void) {
    NSString *path = AGConfigPath();
    struct stat st;
    if (stat(path.UTF8String, &st) != 0) {
        os_unfair_lock_lock(&gConfigCacheLock);
        gCachedConfig = nil;
        gCachedSize = -1;
        gCachedIno = 0;
        os_unfair_lock_unlock(&gConfigCacheLock);
        return AGConfigDefault();
    }

    os_unfair_lock_lock(&gConfigCacheLock);
    if (gCachedConfig &&
        gCachedSize == st.st_size &&
        gCachedIno == st.st_ino &&
        gCachedMtime.tv_sec == st.st_mtimespec.tv_sec &&
        gCachedMtime.tv_nsec == st.st_mtimespec.tv_nsec) {
        NSDictionary *hit = gCachedConfig;
        os_unfair_lock_unlock(&gConfigCacheLock);
        return hit;
    }
    os_unfair_lock_unlock(&gConfigCacheLock);

    NSDictionary *defaults = AGConfigDefault();
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return defaults;

    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![obj isKindOfClass:[NSDictionary class]]) return defaults;
    NSDictionary *merged = AGConfigMerge(defaults, obj);

    os_unfair_lock_lock(&gConfigCacheLock);
    gCachedConfig = merged;
    gCachedMtime = st.st_mtimespec;
    gCachedSize = st.st_size;
    gCachedIno = st.st_ino;
    os_unfair_lock_unlock(&gConfigCacheLock);
    return merged;
}

BOOL AGConfigSave(NSDictionary *config, NSError **error) {
    NSString *path = AGConfigPath();
    NSString *dir = [path stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];

    NSData *data = [NSJSONSerialization dataWithJSONObject:config
                                                   options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                                     error:error];
    if (!data) return NO;

    NSString *tmpPath = [path stringByAppendingString:@".tmp"];
    if (![data writeToFile:tmpPath options:0 error:error]) return NO;
    chmod(tmpPath.UTF8String, 0644);
    if (rename(tmpPath.UTF8String, path.UTF8String) != 0) {
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        }
        return NO;
    }

    struct stat st;
    if (stat(path.UTF8String, &st) == 0) {
        NSDictionary *merged = AGConfigMerge(AGConfigDefault(), config);
        os_unfair_lock_lock(&gConfigCacheLock);
        gCachedConfig = merged;
        gCachedMtime = st.st_mtimespec;
        gCachedSize = st.st_size;
        gCachedIno = st.st_ino;
        os_unfair_lock_unlock(&gConfigCacheLock);
    }
    return YES;
}

static NSString *AGClassifyInterface(NSString *name) {
    if ([name isEqualToString:@"en0"]) return @"wifi";
    if ([name hasPrefix:@"ap"]) return @"ap";
    if ([name hasPrefix:@"bridge"]) return @"bridge";
    if ([name hasPrefix:@"pdp_ip"]) return @"cellular";
    if ([name hasPrefix:@"utun"] || [name hasPrefix:@"ipsec"]) return @"vpn";
    if ([name hasPrefix:@"en"] || [name hasPrefix:@"anpi"]) return @"usb";
    if ([name hasPrefix:@"lo"]) return @"loopback";
    return @"other";
}

static BOOL AGIsLinkLocalV4(NSString *ip) {
    return [ip hasPrefix:@"169.254."] || [ip hasPrefix:@"127."];
}

NSArray<NSDictionary *> *AGListInterfaces(void) {
    struct ifaddrs *ifaddr = NULL;
    if (getifaddrs(&ifaddr) != 0 || !ifaddr) return @[];

    NSMutableDictionary<NSString *, NSMutableDictionary *> *map = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *order = [NSMutableArray array];

    for (struct ifaddrs *ifa = ifaddr; ifa != NULL; ifa = ifa->ifa_next) {
        if (!ifa->ifa_name) continue;
        NSString *name = [NSString stringWithUTF8String:ifa->ifa_name];
        NSMutableDictionary *entry = map[name];
        if (!entry) {
            BOOL up = (ifa->ifa_flags & IFF_UP) != 0;
            BOOL running = (ifa->ifa_flags & IFF_RUNNING) != 0;
            BOOL p2p = (ifa->ifa_flags & IFF_POINTOPOINT) != 0;
            entry = [@{
                @"name": name,
                @"kind": AGClassifyInterface(name),
                @"up": @(up),
                @"running": @(running),
                @"point_to_point": @(p2p),
                @"ipv4": @"",
                @"ipv4_prefix": @0,
                @"ipv6": @"",
                @"mac": @"",
                @"mtu": @0,
                @"rx_bytes": @0,
                @"tx_bytes": @0,
                @"rx_packets": @0,
                @"tx_packets": @0,
                @"rx_errors": @0,
                @"tx_errors": @0
            } mutableCopy];
            map[name] = entry;
            [order addObject:name];
        }

        if (!ifa->ifa_addr) continue;
        sa_family_t family = ifa->ifa_addr->sa_family;

        if (family == AF_INET) {
            char buf[INET_ADDRSTRLEN] = {0};
            struct sockaddr_in *sin = (struct sockaddr_in *)ifa->ifa_addr;
            if (inet_ntop(AF_INET, &sin->sin_addr, buf, sizeof(buf))) {
                entry[@"ipv4"] = [NSString stringWithUTF8String:buf];
            }
            if (ifa->ifa_netmask && ifa->ifa_netmask->sa_family == AF_INET) {
                uint32_t mask = ntohl(((struct sockaddr_in *)ifa->ifa_netmask)->sin_addr.s_addr);
                entry[@"ipv4_prefix"] = @(__builtin_popcount(mask));
            }
        } else if (family == AF_INET6) {
            char buf[INET6_ADDRSTRLEN] = {0};
            struct sockaddr_in6 *sin6 = (struct sockaddr_in6 *)ifa->ifa_addr;
            if (inet_ntop(AF_INET6, &sin6->sin6_addr, buf, sizeof(buf))) {
                NSString *v6 = [NSString stringWithUTF8String:buf];
                // Prefer non-link-local IPv6
                if ([entry[@"ipv6"] length] == 0 || ![v6 hasPrefix:@"fe80:"]) {
                    entry[@"ipv6"] = v6;
                }
            }
        } else if (family == AF_LINK) {
            struct sockaddr_dl *sdl = (struct sockaddr_dl *)ifa->ifa_addr;
            if (sdl->sdl_alen == 6) {
                const unsigned char *mac = (const unsigned char *)LLADDR(sdl);
                entry[@"mac"] = [NSString stringWithFormat:@"%02x:%02x:%02x:%02x:%02x:%02x",
                                 mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]];
            }
            if (ifa->ifa_data) {
                struct if_data *ifd = (struct if_data *)ifa->ifa_data;
                entry[@"mtu"] = @(ifd->ifi_mtu);
                entry[@"rx_bytes"] = @(ifd->ifi_ibytes);
                entry[@"tx_bytes"] = @(ifd->ifi_obytes);
                entry[@"rx_packets"] = @(ifd->ifi_ipackets);
                entry[@"tx_packets"] = @(ifd->ifi_opackets);
                entry[@"rx_errors"] = @(ifd->ifi_ierrors);
                entry[@"tx_errors"] = @(ifd->ifi_oerrors);
            }
        }
    }

    freeifaddrs(ifaddr);

    NSMutableArray *result = [NSMutableArray arrayWithCapacity:order.count];
    for (NSString *name in order) {
        [result addObject:[map[name] copy]];
    }
    return result;
}

static NSString *AGFindActiveByKind(NSArray<NSDictionary *> *ifaces, NSString *kind, BOOL requireNonLinkLocalV4) {
    for (NSDictionary *info in ifaces) {
        if (![info[@"kind"] isEqualToString:kind]) continue;
        if (![info[@"up"] boolValue] || ![info[@"running"] boolValue]) continue;
        NSString *v4 = info[@"ipv4"];
        if (v4.length == 0) continue;
        if (requireNonLinkLocalV4 && AGIsLinkLocalV4(v4)) continue;
        return info[@"name"];
    }
    return nil;
}

NSString *AGResolveUplinkInterface(NSDictionary *config) {
    if (![config[@"enabled"] boolValue]) return nil;

    NSDictionary *uplink = config[@"uplink"];
    NSString *mode = uplink[@"mode"] ?: @"native";
    NSString *explicitIf = uplink[@"interface"] ?: @"";

    if ([mode isEqualToString:@"native"]) return nil;

    NSArray<NSDictionary *> *ifaces = AGListInterfaces();

    if ([mode isEqualToString:@"interface"]) {
        if (explicitIf.length > 0 && if_nametoindex(explicitIf.UTF8String) != 0) {
            return explicitIf;
        }
        return nil;
    }
    if ([mode isEqualToString:@"wifi"]) {
        return AGFindActiveByKind(ifaces, @"wifi", YES);
    }
    NSArray *rawExcluded = uplink[@"excluded_utuns"];
    NSSet<NSString *> *excludedUtuns = [rawExcluded isKindOfClass:[NSArray class]]
        ? [NSSet setWithArray:rawExcluded] : [NSSet set];

    if ([mode isEqualToString:@"vpn"]) {
        if (explicitIf.length > 0 && if_nametoindex(explicitIf.UTF8String) != 0) {
            return explicitIf;
        }
        // Prefer utun* with an assigned IPv4 not in excluded_utuns (reserves role separation for managed tunnels)
        for (NSDictionary *info in ifaces) {
            NSString *name = info[@"name"];
            if (![name hasPrefix:@"utun"]) continue;
            if ([excludedUtuns containsObject:name]) continue;
            if (![info[@"up"] boolValue] || ![info[@"running"] boolValue]) continue;
            if ([info[@"ipv4"] length] > 0) return name;
        }
        return nil;
    }
    if ([mode isEqualToString:@"usb"]) {
        if (explicitIf.length > 0 && if_nametoindex(explicitIf.UTF8String) != 0) {
            return explicitIf;
        }
        return AGFindActiveByKind(ifaces, @"usb", YES);
    }
    if ([mode isEqualToString:@"auto"]) {
        NSString *usb = AGFindActiveByKind(ifaces, @"usb", YES);
        if (usb) return usb;
        for (NSDictionary *info in ifaces) {
            NSString *name = info[@"name"];
            if ([name hasPrefix:@"utun"] && ![excludedUtuns containsObject:name] &&
                [info[@"up"] boolValue] && [info[@"running"] boolValue] && [info[@"ipv4"] length] > 0) {
                return name;
            }
        }
        NSString *wifi = AGFindActiveByKind(ifaces, @"wifi", YES);
        if (wifi) return wifi;
        return nil;
    }
    return nil;
}

NSArray<NSDictionary *> *AGListUtunInterfaces(NSDictionary *config) {
    NSArray *rawExcluded = config[@"uplink"][@"excluded_utuns"];
    NSSet<NSString *> *excludedUtuns = [rawExcluded isKindOfClass:[NSArray class]]
        ? [NSSet setWithArray:rawExcluded] : [NSSet set];
    NSString *srInbound = config[@"subnet_router"][@"inbound_if"] ?: @"auto";

    NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
    for (NSDictionary *info in AGListInterfaces()) {
        NSString *name = info[@"name"];
        if (![name hasPrefix:@"utun"]) continue;
        if (![info[@"up"] boolValue] || ![info[@"running"] boolValue]) continue;
        NSString *v4 = info[@"ipv4"] ?: @"";
        NSString *v6 = info[@"ipv6"] ?: @"";
        BOOL hasGlobalV6 = (v6.length > 0 && ![v6 hasPrefix:@"fe80:"]);
        if (v4.length == 0 && !hasGlobalV6) continue;

        BOOL excluded = [excludedUtuns containsObject:name];
        NSString *role = excluded ? @"excluded" : @"external_vpn";
        if ([srInbound isEqualToString:name]) {
            role = excluded ? @"subnet_inbound_only" : @"subnet_inbound";
        }
        [out addObject:@{
            @"name": name,
            @"ipv4": v4,
            @"ipv6": v6,
            @"role": role,
            @"excluded_from_uplink": @(excluded)
        }];
    }
    return [out copy];
}
