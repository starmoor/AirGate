#import "AGDhcpConfigManager.h"
#import "AGRouteArpManager.h"
#import "AGLog.h"
#import <arpa/inet.h>
#import <dlfcn.h>
#import <errno.h>
#import <net/if.h>
#import <netinet/in.h>
#import <signal.h>
#import <sys/ioctl.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <unistd.h>

// SystemConfiguration dynamic function pointers (bypass iOS SDK API_UNAVAILABLE headers)
typedef CFTypeRef (*ag_sc_store_create_fn)(CFAllocatorRef, CFStringRef, void *, void *);
typedef CFPropertyListRef (*ag_sc_store_copy_fn)(CFTypeRef, CFStringRef);
typedef Boolean (*ag_sc_store_notify_fn)(CFTypeRef, CFStringRef);
typedef CFTypeRef (*ag_sc_prefs_create_fn)(CFAllocatorRef, CFStringRef, CFStringRef);
typedef Boolean (*ag_sc_prefs_lock_fn)(CFTypeRef, Boolean);
typedef Boolean (*ag_sc_prefs_unlock_fn)(CFTypeRef);
typedef CFPropertyListRef (*ag_sc_prefs_get_fn)(CFTypeRef, CFStringRef);
typedef Boolean (*ag_sc_prefs_set_fn)(CFTypeRef, CFStringRef, CFPropertyListRef);
typedef Boolean (*ag_sc_prefs_commit_fn)(CFTypeRef);
typedef Boolean (*ag_sc_prefs_apply_fn)(CFTypeRef);

static pid_t AGFindPidByName(const char *procName) {
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0 };
    size_t len = 0;
    if (sysctl(mib, 4, NULL, &len, NULL, 0) != 0 || len == 0) return -1;

    // Add headroom for processes spawned between size query and fetch; retry once on ENOMEM
    size_t allocLen = len + (len / 4) + sizeof(struct kinfo_proc) * 16;
    struct kinfo_proc *procs = NULL;
    size_t fetchedLen = 0;

    for (int attempt = 0; attempt < 2; attempt++) {
        procs = malloc(allocLen);
        if (!procs) return -1;
        fetchedLen = allocLen;
        if (sysctl(mib, 4, procs, &fetchedLen, NULL, 0) == 0) {
            break;
        }
        int e = errno;
        free(procs);
        procs = NULL;
        if (e == ENOMEM && attempt == 0) {
            allocLen = allocLen * 2;
            continue;
        }
        return -1;
    }

    pid_t found = -1;
    size_t count = fetchedLen / sizeof(struct kinfo_proc);
    for (size_t i = 0; i < count; i++) {
        if (strcmp(procs[i].kp_proc.p_comm, procName) == 0) {
            found = procs[i].kp_proc.p_pid;
            break;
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

static NSString *AGSanitizeLeaseName(NSString *raw) {
    if (![raw isKindOfClass:[NSString class]] || raw.length == 0) return @"";
    NSMutableString *clean = [NSMutableString stringWithCapacity:MIN(raw.length, (NSUInteger)63)];
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    for (NSUInteger i = 0; i < raw.length && clean.length < 63; i++) {
        unichar c = [raw characterAtIndex:i];
        if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
            (c >= '0' && c <= '9') || c == '.' || c == '_' || c == '-') {
            [clean appendFormat:@"%C", c];
        } else if ([ws characterIsMember:c]) {
            if (clean.length > 0 && [clean characterAtIndex:clean.length - 1] != '-') {
                [clean appendString:@"-"];
            }
        }
    }
    return clean;
}

@implementation AGDhcpConfigManager {
    dispatch_queue_t _scQueue;
    AGRouteArpManager *_routeArpManager;
    NSMutableSet<NSString *> *_pinnedDhcpMacs;

    void *_scHandle;
    ag_sc_store_create_fn _scStoreCreate;
    ag_sc_store_copy_fn _scStoreCopy;
    ag_sc_store_notify_fn _scStoreNotify;
    ag_sc_prefs_create_fn _scPrefsCreate;
    ag_sc_prefs_lock_fn _scPrefsLock;
    ag_sc_prefs_unlock_fn _scPrefsUnlock;
    ag_sc_prefs_get_fn _scPrefsGet;
    ag_sc_prefs_set_fn _scPrefsSet;
    ag_sc_prefs_commit_fn _scPrefsCommit;
    ag_sc_prefs_apply_fn _scPrefsApply;
}

- (instancetype)init {
    return [self initWithRouteArpManager:nil];
}

- (instancetype)initWithRouteArpManager:(AGRouteArpManager *)routeArpManager {
    self = [super init];
    if (self) {
        _scQueue = dispatch_queue_create("com.starmoor.airgate.netcfg.dhcp", DISPATCH_QUEUE_SERIAL);
        _routeArpManager = routeArpManager;
        _pinnedDhcpMacs = [NSMutableSet set];
        [self loadSystemConfiguration];
        [self seedPinnedDhcpMacsFromDisk];
    }
    return self;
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
    _scPrefsLock   = (ag_sc_prefs_lock_fn)dlsym(_scHandle, "SCPreferencesLock");
    _scPrefsUnlock = (ag_sc_prefs_unlock_fn)dlsym(_scHandle, "SCPreferencesUnlock");
    _scPrefsGet    = (ag_sc_prefs_get_fn)dlsym(_scHandle, "SCPreferencesGetValue");
    _scPrefsSet    = (ag_sc_prefs_set_fn)dlsym(_scHandle, "SCPreferencesSetValue");
    _scPrefsCommit = (ag_sc_prefs_commit_fn)dlsym(_scHandle, "SCPreferencesCommitChanges");
    _scPrefsApply  = (ag_sc_prefs_apply_fn)dlsym(_scHandle, "SCPreferencesApplyChanges");
}

- (void)seedPinnedDhcpMacsFromDisk {
    NSString *existing = [NSString stringWithContentsOfFile:AGDhcpdLeasesPath() encoding:NSUTF8StringEncoding error:nil];
    if (existing.length == 0) return;

    BOOL inBlock = NO;
    BOOL isPinned = NO;
    NSString *curMac = nil;
    for (NSString *line in [existing componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([trimmed isEqualToString:@"{"]) {
            inBlock = YES;
            isPinned = NO;
            curMac = nil;
        } else if ([trimmed isEqualToString:@"}"] && inBlock) {
            if (isPinned && curMac.length > 0) {
                [_pinnedDhcpMacs addObject:curMac];
            }
            inBlock = NO;
        } else if (inBlock) {
            if ([trimmed hasPrefix:@"hw_address="]) {
                NSString *v = [trimmed substringFromIndex:11];
                NSRange comma = [v rangeOfString:@","];
                if (comma.location != NSNotFound) v = [v substringFromIndex:comma.location + 1];
                uint8_t mb[6];
                curMac = AGParseMacBytes(v, mb) ? AGFormatMacBytes(mb) : [v lowercaseString];
            } else if ([trimmed caseInsensitiveCompare:@"lease=0x7fffffff"] == NSOrderedSame) {
                isPinned = YES;
            }
        }
    }
}

#pragma mark - DHCP Client Info & Control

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
    __block NSMutableDictionary *out = nil;
    dispatch_sync(_scQueue, ^{
        out = [@{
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
        if (!ifname.length || !self->_scStoreCreate || !self->_scStoreCopy) return;

        CFTypeRef store = self->_scStoreCreate(kCFAllocatorDefault, CFSTR("AirGate"), NULL, NULL);
        if (store) {
            NSString *ipv4Key = [NSString stringWithFormat:@"State:/Network/Interface/%@/IPv4", ifname];
            CFPropertyListRef ipv4Val = self->_scStoreCopy(store, (__bridge CFStringRef)ipv4Key);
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
            CFPropertyListRef dhcpVal = self->_scStoreCopy(store, (__bridge CFStringRef)dhcpKey);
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
            CFPropertyListRef dnsVal = self->_scStoreCopy(store, (__bridge CFStringRef)dnsKey);
            if (dnsVal && CFGetTypeID(dnsVal) == CFDictionaryGetTypeID()) {
                NSDictionary *d = (__bridge NSDictionary *)dnsVal;
                if ([d[@"ServerAddresses"] isKindOfClass:[NSArray class]]) {
                    out[@"dns"] = d[@"ServerAddresses"];
                }
            }
            if (dnsVal) CFRelease(dnsVal);
            CFRelease(store);
        }

        if (self->_scPrefsCreate && self->_scPrefsGet) {
            CFTypeRef prefs = self->_scPrefsCreate(kCFAllocatorDefault, CFSTR("AirGate"), NULL);
            if (prefs) {
                NSString *sid = [self findServiceIdForInterface:ifname prefs:prefs];
                if (sid) {
                    out[@"managed"] = @YES;
                    out[@"service_id"] = sid;
                    NSDictionary *services = (__bridge NSDictionary *)self->_scPrefsGet(prefs, CFSTR("NetworkServices"));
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
    });
    return out;
}

- (BOOL)renewDhcpClientOnInterface:(NSString *)ifname error:(NSError **)error {
    if (![ifname isKindOfClass:[NSString class]] || ifname.length == 0) {
        if (error) *error = AGNetCfgError(-32602, @"Missing interface name");
        return NO;
    }
    __block BOOL triggered = NO;
    dispatch_sync(_scQueue, ^{
        if (self->_scStoreCreate && self->_scStoreNotify) {
            CFTypeRef store = self->_scStoreCreate(kCFAllocatorDefault, CFSTR("AirGate"), NULL, NULL);
            if (store) {
                NSString *key = [NSString stringWithFormat:@"State:/Network/Interface/%@/RefreshConfiguration", ifname];
                if (self->_scStoreNotify(store, (__bridge CFStringRef)key)) {
                    triggered = YES;
                }
                CFRelease(store);
            }
        }
        if (self->_scPrefsCreate && self->_scPrefsApply) {
            CFTypeRef prefs = self->_scPrefsCreate(kCFAllocatorDefault, CFSTR("AirGate"), NULL);
            if (prefs) {
                BOOL locked = self->_scPrefsLock ? self->_scPrefsLock(prefs, true) : YES;
                if (locked) {
                    if ([self findServiceIdForInterface:ifname prefs:prefs]) {
                        if (self->_scPrefsApply(prefs)) triggered = YES;
                    }
                    if (self->_scPrefsUnlock) self->_scPrefsUnlock(prefs);
                }
                CFRelease(prefs);
            }
        }
    });
    if (!triggered) {
        if (error) *error = AGNetCfgError(-32004, @"SystemConfiguration refresh unavailable");
        return NO;
    }
    AGLog(@"DHCP client refresh triggered on %@", ifname);
    return YES;
}

- (BOOL)setStaticIpv4IoctlOnInterface:(NSString *)ifname
                                   ip:(NSString *)ip
                              netmask:(NSString *)netmask
                               router:(NSString *)router
                                error:(NSError **)error {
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

    if ([router isKindOfClass:[NSString class]] && router.length > 0) {
        NSError *routeErr = nil;
        if (!_routeArpManager || ![_routeArpManager setUnmanagedDefaultGateway:router interface:ifname error:&routeErr]) {
            NSString *detail = routeErr.localizedDescription ?: @"route manager unavailable";
            if (error) {
                *error = AGNetCfgError(-32004, [NSString stringWithFormat:@"Static IP %@/%@ applied via ioctl on %@, but default router %@ failed: %@",
                                                ip, netmask, ifname, router, detail]);
            }
            return NO;
        }
    }

    AGLog(@"Static IPv4 applied via ioctl on %@: %@/%@ gw=%@", ifname, ip, netmask, router.length > 0 ? router : @"-");
    return YES;
}

- (BOOL)setDhcpClientStaticOnInterface:(NSString *)ifname
                                    ip:(NSString *)ip
                               netmask:(NSString *)netmask
                                router:(NSString *)router
                                 error:(NSError **)error {
    struct in_addr testAddr;
    if (![ifname isKindOfClass:[NSString class]] || ifname.length == 0 || ifname.length >= IFNAMSIZ) {
        if (error) *error = AGNetCfgError(-32602, @"Invalid interface name");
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

    __block BOOL handledBySC = NO;
    __block BOOL scOk = NO;
    __block NSError *scErr = nil;

    dispatch_sync(_scQueue, ^{
        if (!self->_scPrefsCreate || !self->_scPrefsGet || !self->_scPrefsSet || !self->_scPrefsCommit || !self->_scPrefsApply) {
            return;
        }
        CFTypeRef prefs = self->_scPrefsCreate(kCFAllocatorDefault, CFSTR("AirGate"), NULL);
        if (!prefs) return;

        BOOL locked = self->_scPrefsLock ? self->_scPrefsLock(prefs, true) : YES;
        if (!locked) {
            CFRelease(prefs);
            return;
        }

        NSString *sid = [self findServiceIdForInterface:ifname prefs:prefs];
        if (sid) {
            handledBySC = YES;
            NSMutableDictionary *services = [(__bridge NSDictionary *)self->_scPrefsGet(prefs, CFSTR("NetworkServices")) mutableCopy];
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
            scOk = self->_scPrefsSet(prefs, CFSTR("NetworkServices"), (__bridge CFPropertyListRef)services)
                   && self->_scPrefsCommit(prefs)
                   && self->_scPrefsApply(prefs);
            if (!scOk) {
                scErr = AGNetCfgError(-32004, @"Failed to commit static IPv4 config via SCPreferences");
            }
        }
        if (self->_scPrefsUnlock) self->_scPrefsUnlock(prefs);
        CFRelease(prefs);
    });

    if (handledBySC) {
        if (scOk) {
            AGLog(@"Static IPv4 applied via SCPreferences on %@: %@/%@ gw=%@", ifname, ip, mask, router ?: @"-");
            return YES;
        }
        if (error) *error = scErr;
        return NO;
    }

    // Fallback for unmanaged interfaces (e.g. raw USB Ethernet)
    return [self setStaticIpv4IoctlOnInterface:ifname ip:ip netmask:mask router:router error:error];
}

- (BOOL)setDhcpClientAutoOnInterface:(NSString *)ifname error:(NSError **)error {
    if (![ifname isKindOfClass:[NSString class]] || ifname.length == 0) {
        if (error) *error = AGNetCfgError(-32602, @"Missing interface name");
        return NO;
    }
    __block BOOL ok = NO;
    __block NSError *localErr = nil;

    dispatch_sync(_scQueue, ^{
        if (!self->_scPrefsCreate || !self->_scPrefsGet || !self->_scPrefsSet || !self->_scPrefsCommit || !self->_scPrefsApply) {
            localErr = AGNetCfgError(-32004, @"SystemConfiguration unavailable");
            return;
        }
        CFTypeRef prefs = self->_scPrefsCreate(kCFAllocatorDefault, CFSTR("AirGate"), NULL);
        if (!prefs) {
            localErr = AGNetCfgError(-32004, @"SCPreferencesCreate failed");
            return;
        }
        BOOL locked = self->_scPrefsLock ? self->_scPrefsLock(prefs, true) : YES;
        if (!locked) {
            CFRelease(prefs);
            localErr = AGNetCfgError(-32004, @"SCPreferencesLock failed");
            return;
        }

        NSString *sid = [self findServiceIdForInterface:ifname prefs:prefs];
        if (!sid) {
            if (self->_scPrefsUnlock) self->_scPrefsUnlock(prefs);
            CFRelease(prefs);
            localErr = AGNetCfgError(-32003, [NSString stringWithFormat:@"No SystemConfiguration service for %@", ifname]);
            return;
        }

        NSMutableDictionary *services = [(__bridge NSDictionary *)self->_scPrefsGet(prefs, CFSTR("NetworkServices")) mutableCopy];
        NSMutableDictionary *svc = [services[sid] mutableCopy];
        svc[@"IPv4"] = @{ @"ConfigMethod": @"DHCP" };
        services[sid] = svc;
        ok = self->_scPrefsSet(prefs, CFSTR("NetworkServices"), (__bridge CFPropertyListRef)services)
             && self->_scPrefsCommit(prefs)
             && self->_scPrefsApply(prefs);
        if (self->_scPrefsUnlock) self->_scPrefsUnlock(prefs);
        CFRelease(prefs);

        if (!ok) {
            localErr = AGNetCfgError(-32004, @"Failed to commit DHCP config");
        }
    });

    if (!ok) {
        if (error) *error = localErr;
        return NO;
    }
    AGLog(@"DHCP client set to Auto on %@", ifname);
    return YES;
}

#pragma mark - Hotspot Static DHCP Leases (bootpd /var/db/dhcpd_leases)

- (BOOL)hasPinnedDhcpLeases {
    __block BOOL has = NO;
    dispatch_sync(_scQueue, ^{
        has = (self->_pinnedDhcpMacs.count > 0);
    });
    return has;
}

- (BOOL)syncStaticDhcpLeases:(NSArray<NSDictionary *> *)leases error:(NSError **)error {
    __block BOOL ok = NO;
    __block NSError *localErr = nil;
    dispatch_sync(_scQueue, ^{
        ok = [self syncStaticDhcpLeasesLocked:leases error:&localErr];
    });
    if (!ok && error) *error = localErr;
    return ok;
}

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

        // Deduplicate by MAC and IP
        if ([targetMacs containsObject:normMac] || [targetIps containsObject:ip]) {
            AGLog(@"Skipping duplicate static DHCP lease: %@ -> %@", normMac, ip);
            continue;
        }

        NSString *name = AGSanitizeLeaseName(item[@"name"]);
        [validLeases addObject:@{ @"mac": normMac, @"ip": ip, @"name": name }];
        [targetMacs addObject:normMac];
        [targetIps addObject:ip];
    }

    NSString *path = AGDhcpdLeasesPath();
    NSString *existing = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";

    // Parse existing { ... } blocks and drop conflicts or AirGate-pinned entries (including lease=0x7fffffff across restarts)
    NSMutableArray<NSString *> *keptBlocks = [NSMutableArray array];
    NSMutableArray<NSString *> *curLines = nil;
    NSString *curMac = nil;
    NSString *curIp = nil;
    BOOL curIsPinnedLease = NO;
    for (NSString *line in [existing componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([trimmed isEqualToString:@"{"]) {
            curLines = [NSMutableArray arrayWithObject:@"{"];
            curMac = nil;
            curIp = nil;
            curIsPinnedLease = NO;
        } else if ([trimmed isEqualToString:@"}"] && curLines) {
            [curLines addObject:@"}"];
            BOOL drop = curIsPinnedLease
                        || (curMac && ([targetMacs containsObject:curMac] || [_pinnedDhcpMacs containsObject:curMac]))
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
                uint8_t mb[6];
                curMac = AGParseMacBytes(v, mb) ? AGFormatMacBytes(mb) : [v lowercaseString];
            } else if ([trimmed hasPrefix:@"ip_address="]) {
                curIp = [trimmed substringFromIndex:11];
            } else if ([trimmed caseInsensitiveCompare:@"lease=0x7fffffff"] == NSOrderedSame) {
                curIsPinnedLease = YES;
            }
        }
    }

    for (NSDictionary *entry in validLeases) {
        NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithObject:@"{"];
        NSString *safeName = entry[@"name"];
        if (safeName.length > 0) {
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

@end
