#import "AGConfig.h"
#import "AGLog.h"
#import "AGPaths.h"
#import <arpa/inet.h>
#import <errno.h>
#import <fcntl.h>
#import <ifaddrs.h>
#import <limits.h>
#import <net/if.h>
#import <net/if_dl.h>
#import <netinet/in.h>
#import <os/lock.h>
#import <stdlib.h>
#import <string.h>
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

static BOOL AGValueMatchesSchemaType(id val, id schemaVal) {
    if (!val || val == [NSNull null]) return NO;
    if ([schemaVal isKindOfClass:[NSDictionary class]]) {
        return [val isKindOfClass:[NSDictionary class]];
    }
    if ([schemaVal isKindOfClass:[NSNumber class]]) {
        return [val isKindOfClass:[NSNumber class]];
    }
    if ([schemaVal isKindOfClass:[NSArray class]]) {
        return [val isKindOfClass:[NSArray class]];
    }
    if ([schemaVal isKindOfClass:[NSString class]]) {
        return [val isKindOfClass:[NSString class]];
    }
    return YES;
}

static NSDictionary *AGConfigMergeWithSchema(NSDictionary *base, NSDictionary *patch, NSDictionary *schema) {
    NSMutableDictionary *merged = [base isKindOfClass:[NSDictionary class]]
        ? [base mutableCopy]
        : [NSMutableDictionary dictionary];
    if (![patch isKindOfClass:[NSDictionary class]]) {
        return [merged copy];
    }

    BOOL isFreeFormMap = ([schema isKindOfClass:[NSDictionary class]] && schema.count == 0);
    for (id rawKey in patch) {
        if (![rawKey isKindOfClass:[NSString class]]) continue;
        NSString *key = (NSString *)rawKey;
        id patchVal = patch[key];
        if (!patchVal || patchVal == [NSNull null]) continue;

        id baseVal = merged[key];
        if (isFreeFormMap) {
            merged[key] = patchVal;
            continue;
        }

        id schemaVal = [schema isKindOfClass:[NSDictionary class]] ? schema[key] : nil;
        if (schemaVal) {
            if (!AGValueMatchesSchemaType(patchVal, schemaVal)) {
                continue;
            }
            if ([schemaVal isKindOfClass:[NSDictionary class]]) {
                NSDictionary *subBase = [baseVal isKindOfClass:[NSDictionary class]]
                    ? baseVal
                    : (NSDictionary *)schemaVal;
                merged[key] = AGConfigMergeWithSchema(subBase, patchVal, schemaVal);
            } else {
                merged[key] = patchVal;
            }
        } else if (baseVal) {
            if (!AGValueMatchesSchemaType(patchVal, baseVal)) {
                continue;
            }
            if ([baseVal isKindOfClass:[NSDictionary class]]) {
                merged[key] = AGConfigMergeWithSchema(baseVal, patchVal, nil);
            } else {
                merged[key] = patchVal;
            }
        } else {
            merged[key] = patchVal;
        }
    }
    return [merged copy];
}

NSDictionary *AGConfigMerge(NSDictionary *base, NSDictionary *patch) {
    return AGConfigMergeWithSchema(base, patch, AGConfigDefault());
}

static BOOL AGValidatePatchWithSchema(NSDictionary *patch, NSDictionary *schema, NSString *prefix, NSError **error) {
    if (![patch isKindOfClass:[NSDictionary class]]) {
        if (error) {
            NSString *desc = prefix.length > 0
                ? [NSString stringWithFormat:@"Field '%@' must be an object", prefix]
                : @"Config patch must be a JSON object";
            *error = [NSError errorWithDomain:@"AirGateConfig"
                                         code:1
                                     userInfo:@{ NSLocalizedDescriptionKey: desc }];
        }
        return NO;
    }

    BOOL isFreeFormMap = ([schema isKindOfClass:[NSDictionary class]] && schema.count == 0);
    for (id rawKey in patch) {
        if (![rawKey isKindOfClass:[NSString class]]) {
            if (error) {
                *error = [NSError errorWithDomain:@"AirGateConfig"
                                             code:1
                                         userInfo:@{ NSLocalizedDescriptionKey: @"Config keys must be strings" }];
            }
            return NO;
        }
        NSString *key = (NSString *)rawKey;
        NSString *fieldPath = prefix.length > 0
            ? [NSString stringWithFormat:@"%@.%@", prefix, key]
            : key;
        id val = patch[key];
        if (!val || val == [NSNull null]) {
            if (error) {
                *error = [NSError errorWithDomain:@"AirGateConfig"
                                             code:1
                                         userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Field '%@' must not be null", fieldPath] }];
            }
            return NO;
        }
        if (isFreeFormMap) {
            continue;
        }

        id schemaVal = [schema isKindOfClass:[NSDictionary class]] ? schema[key] : nil;
        if (!schemaVal) {
            continue;
        }
        if ([schemaVal isKindOfClass:[NSDictionary class]]) {
            if (![val isKindOfClass:[NSDictionary class]]) {
                if (error) {
                    *error = [NSError errorWithDomain:@"AirGateConfig"
                                                 code:1
                                             userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Field '%@' must be an object", fieldPath] }];
                }
                return NO;
            }
            if (!AGValidatePatchWithSchema(val, schemaVal, fieldPath, error)) {
                return NO;
            }
        } else if ([schemaVal isKindOfClass:[NSNumber class]]) {
            if (![val isKindOfClass:[NSNumber class]]) {
                if (error) {
                    *error = [NSError errorWithDomain:@"AirGateConfig"
                                                 code:1
                                             userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Field '%@' must be a number or boolean", fieldPath] }];
                }
                return NO;
            }
        } else if ([schemaVal isKindOfClass:[NSArray class]]) {
            if (![val isKindOfClass:[NSArray class]]) {
                if (error) {
                    *error = [NSError errorWithDomain:@"AirGateConfig"
                                                 code:1
                                             userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Field '%@' must be an array", fieldPath] }];
                }
                return NO;
            }
        } else if ([schemaVal isKindOfClass:[NSString class]]) {
            if (![val isKindOfClass:[NSString class]]) {
                if (error) {
                    *error = [NSError errorWithDomain:@"AirGateConfig"
                                                 code:1
                                             userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Field '%@' must be a string", fieldPath] }];
                }
                return NO;
            }
        }
    }
    return YES;
}

BOOL AGConfigValidatePatch(NSDictionary *patch, NSError **error) {
    return AGValidatePatchWithSchema(patch, AGConfigDefault(), @"", error);
}

static os_unfair_lock gConfigCacheLock = OS_UNFAIR_LOCK_INIT;
static NSDictionary *gCachedConfig = nil;
static struct timespec gCachedMtime = {0, 0};
static off_t gCachedSize = -1;
static ino_t gCachedIno = 0;

static NSDictionary *AGConfigFallbackOrCached(void) {
    os_unfair_lock_lock(&gConfigCacheLock);
    NSDictionary *cached = gCachedConfig;
    os_unfair_lock_unlock(&gConfigCacheLock);
    if (cached) {
        return cached;
    }
    NSMutableDictionary *safe = [AGConfigDefault() mutableCopy];
    safe[@"enabled"] = @NO;
    return [safe copy];
}

NSDictionary *AGConfigLoad(void) {
    NSString *path = AGConfigPath();
    int fd = open(path.UTF8String, O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        int e = errno;
        if (e == ENOENT) {
            os_unfair_lock_lock(&gConfigCacheLock);
            gCachedConfig = nil;
            gCachedSize = -1;
            gCachedIno = 0;
            os_unfair_lock_unlock(&gConfigCacheLock);
            return AGConfigDefault();
        }
        AGLog(@"AGConfigLoad: failed to open %@: %s", path, strerror(e));
        return AGConfigFallbackOrCached();
    }

    struct stat st;
    if (fstat(fd, &st) != 0) {
        int e = errno;
        close(fd);
        AGLog(@"AGConfigLoad: fstat failed for %@: %s", path, strerror(e));
        return AGConfigFallbackOrCached();
    }

    os_unfair_lock_lock(&gConfigCacheLock);
    if (gCachedConfig &&
        gCachedSize == st.st_size &&
        gCachedIno == st.st_ino &&
        gCachedMtime.tv_sec == st.st_mtimespec.tv_sec &&
        gCachedMtime.tv_nsec == st.st_mtimespec.tv_nsec) {
        NSDictionary *hit = gCachedConfig;
        os_unfair_lock_unlock(&gConfigCacheLock);
        close(fd);
        return hit;
    }
    os_unfair_lock_unlock(&gConfigCacheLock);

    NSUInteger cap = (st.st_size > 0 && st.st_size < 4 * 1024 * 1024) ? (NSUInteger)st.st_size : 4096;
    NSMutableData *data = [NSMutableData dataWithCapacity:cap];
    uint8_t buf[8192];
    int readErr = 0;
    for (;;) {
        ssize_t n = read(fd, buf, sizeof(buf));
        if (n > 0) {
            [data appendBytes:buf length:(NSUInteger)n];
        } else if (n == 0) {
            break;
        } else {
            if (errno == EINTR) continue;
            readErr = errno;
            break;
        }
    }
    close(fd);

    if (readErr != 0) {
        AGLog(@"AGConfigLoad: read failed for %@: %s", path, strerror(readErr));
        return AGConfigFallbackOrCached();
    }

    NSError *jsonErr = nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonErr];
    if (![obj isKindOfClass:[NSDictionary class]]) {
        AGLog(@"AGConfigLoad: failed to parse %@: %@", path, jsonErr.localizedDescription ?: @"root is not an object");
        return AGConfigFallbackOrCached();
    }

    NSDictionary *defaults = AGConfigDefault();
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

    NSString *tmpTemplate = [path stringByAppendingString:@".tmp.XXXXXX"];
    char tmpPath[PATH_MAX];
    if (strlcpy(tmpPath, tmpTemplate.UTF8String, sizeof(tmpPath)) >= sizeof(tmpPath)) {
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:ENAMETOOLONG userInfo:nil];
        }
        return NO;
    }

    int fd = mkstemp(tmpPath);
    if (fd < 0) {
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        }
        return NO;
    }

    const uint8_t *bytes = (const uint8_t *)data.bytes;
    size_t remaining = (size_t)data.length;
    while (remaining > 0) {
        ssize_t w = write(fd, bytes, remaining);
        if (w < 0) {
            if (errno == EINTR) continue;
            int e = errno;
            close(fd);
            unlink(tmpPath);
            if (error) {
                *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:e userInfo:nil];
            }
            return NO;
        }
        bytes += w;
        remaining -= (size_t)w;
    }

    if (fchmod(fd, 0644) != 0 || fsync(fd) != 0) {
        int e = errno;
        close(fd);
        unlink(tmpPath);
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:e userInfo:nil];
        }
        return NO;
    }

    if (close(fd) != 0) {
        int e = errno;
        unlink(tmpPath);
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:e userInfo:nil];
        }
        return NO;
    }

    if (rename(tmpPath, path.UTF8String) != 0) {
        int e = errno;
        unlink(tmpPath);
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:e userInfo:nil];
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
                NSString *v4 = [NSString stringWithUTF8String:buf];
                NSString *existingV4 = entry[@"ipv4"];
                BOOL preferNew = (existingV4.length == 0) ||
                                 (AGIsLinkLocalV4(existingV4) && !AGIsLinkLocalV4(v4));
                if (preferNew) {
                    entry[@"ipv4"] = v4;
                    if (ifa->ifa_netmask && ifa->ifa_netmask->sa_family == AF_INET) {
                        uint32_t mask = ntohl(((struct sockaddr_in *)ifa->ifa_netmask)->sin_addr.s_addr);
                        entry[@"ipv4_prefix"] = @(__builtin_popcount(mask));
                    } else {
                        entry[@"ipv4_prefix"] = @0;
                    }
                }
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

static BOOL AGIsInterfaceUpAndRunning(NSArray<NSDictionary *> *ifaces, NSString *name) {
    if (name.length == 0) return NO;
    for (NSDictionary *info in ifaces) {
        if ([info[@"name"] isEqualToString:name]) {
            return [info[@"up"] boolValue] && [info[@"running"] boolValue];
        }
    }
    return NO;
}

NSString *AGResolveUplinkInterface(NSDictionary *config) {
    if (![config[@"enabled"] boolValue]) return nil;

    NSDictionary *uplink = config[@"uplink"];
    NSString *mode = uplink[@"mode"] ?: @"native";
    NSString *explicitIf = uplink[@"interface"] ?: @"";

    if ([mode isEqualToString:@"native"]) return nil;

    NSArray<NSDictionary *> *ifaces = AGListInterfaces();

    if ([mode isEqualToString:@"interface"]) {
        if (AGIsInterfaceUpAndRunning(ifaces, explicitIf)) {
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
        if (AGIsInterfaceUpAndRunning(ifaces, explicitIf)) {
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
        if (AGIsInterfaceUpAndRunning(ifaces, explicitIf)) {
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
