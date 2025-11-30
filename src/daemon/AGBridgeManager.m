#import "AGBridgeManager.h"
#import "AGConfig.h"
#import "AGLog.h"
#import "AGNetworkMonitor.h"
#import "AGPaths.h"
#import <fcntl.h>
#import <net/if.h>
#import <spawn.h>
#import <sys/wait.h>
#import <unistd.h>

extern char **environ;

static NSString *AGResolveToolPath(NSString *relPath) {
    NSString *jb = jbroot(relPath);
    if (access(jb.UTF8String, X_OK) == 0) return jb;
    if (access(relPath.UTF8String, X_OK) == 0) return relPath;
    return jb;
}

static NSString *AGRunCommandStdout(NSString *execPath, NSArray<NSString *> *args, int *outExitCode) {
    execPath = AGResolveToolPath(execPath);
    int pipefd[2];
    if (pipe(pipefd) != 0) {
        if (outExitCode) *outExitCode = -1;
        return @"";
    }

    int devnull = open("/dev/null", O_WRONLY);
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addclose(&actions, pipefd[0]);
    posix_spawn_file_actions_adddup2(&actions, pipefd[1], STDOUT_FILENO);
    if (devnull >= 0) {
        posix_spawn_file_actions_adddup2(&actions, devnull, STDERR_FILENO);
        posix_spawn_file_actions_addclose(&actions, devnull);
    }
    posix_spawn_file_actions_addclose(&actions, pipefd[1]);

    NSUInteger argc = args.count + 1;
    char **argv = (char **)calloc(argc + 1, sizeof(char *));
    if (!argv) {
        posix_spawn_file_actions_destroy(&actions);
        close(pipefd[0]);
        close(pipefd[1]);
        if (devnull >= 0) close(devnull);
        if (outExitCode) *outExitCode = -1;
        return @"";
    }
    argv[0] = (char *)execPath.UTF8String;
    for (NSUInteger i = 0; i < args.count; i++) {
        argv[i + 1] = (char *)args[i].UTF8String;
    }

    pid_t pid = -1;
    int rc = posix_spawn(&pid, execPath.UTF8String, &actions, NULL, argv, environ);
    posix_spawn_file_actions_destroy(&actions);
    close(pipefd[1]);
    if (devnull >= 0) close(devnull);
    free(argv);

    if (rc != 0 || pid < 0) {
        close(pipefd[0]);
        if (outExitCode) *outExitCode = rc ?: -1;
        return @"";
    }

    NSMutableData *buf = [NSMutableData data];
    char chunk[4096];
    ssize_t n = 0;
    while ((n = read(pipefd[0], chunk, sizeof(chunk))) > 0) {
        [buf appendBytes:chunk length:(NSUInteger)n];
        if (buf.length > 512 * 1024) break;
    }
    close(pipefd[0]);

    int status = 0;
    pid_t wp = 0;
    do {
        wp = waitpid(pid, &status, 0);
    } while (wp < 0 && errno == EINTR);
    if (outExitCode) {
        *outExitCode = (wp == pid && WIFEXITED(status)) ? WEXITSTATUS(status) : -1;
    }
    return [[NSString alloc] initWithData:buf encoding:NSUTF8StringEncoding] ?: @"";
}

static NSString *AGNormalizeMAC(NSString *raw) {
    if (raw.length == 0 || [raw isEqualToString:@"(incomplete)"]) return @"";
    NSArray<NSString *> *parts = [raw componentsSeparatedByString:@":"];
    if (parts.count != 6) return [raw lowercaseString];
    NSMutableArray<NSString *> *padded = [NSMutableArray arrayWithCapacity:6];
    for (NSString *p in parts) {
        if (p.length == 1) [padded addObject:[@"0" stringByAppendingString:[p lowercaseString]]];
        else [padded addObject:[p lowercaseString]];
    }
    return [padded componentsJoinedByString:@":"];
}

@implementation AGBridgeManager {
    dispatch_queue_t _queue;
    NSMutableSet<NSString *> *_attachedMembers;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.bridge", DISPATCH_QUEUE_SERIAL);
        _attachedMembers = [NSMutableSet set];
    }
    return self;
}

- (NSSet<NSString *> *)attachedMembersSnapshot {
    __block NSSet<NSString *> *snap = nil;
    dispatch_sync(_queue, ^{
        snap = [self->_attachedMembers copy];
    });
    return snap ?: [NSSet set];
}

- (NSArray<NSDictionary *> *)listIPv6NeighborsForInterface:(NSString *)ifnameFilter {
    int rc = 0;
    NSString *out = AGRunCommandStdout(@"/usr/sbin/ndp", @[@"-an"], &rc);
    if (out.length == 0) return @[];

    NSMutableArray<NSDictionary *> *list = [NSMutableArray array];
    NSArray<NSString *> *lines = [out componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    for (NSString *rawLine in lines) {
        NSString *line = [rawLine stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (line.length == 0 || [line hasPrefix:@"Neighbor"]) continue;

        NSArray<NSString *> *cols = [line componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        NSMutableArray<NSString *> *toks = [NSMutableArray array];
        for (NSString *c in cols) {
            if (c.length > 0) [toks addObject:c];
        }
        if (toks.count < 3) continue;

        NSString *ip6 = toks[0];
        NSString *macRaw = toks[1];
        NSString *netif = toks[2];
        NSString *expire = toks.count > 3 ? toks[3] : @"";
        NSString *state = toks.count > 4 ? toks[4] : @"";
        NSString *flags = toks.count > 5 ? toks[5] : @"";

        if (ifnameFilter.length > 0 && ![netif isEqualToString:ifnameFilter]) continue;

        [list addObject:@{
            @"ipv6": ip6,
            @"mac": AGNormalizeMAC(macRaw),
            @"incomplete": @([macRaw isEqualToString:@"(incomplete)"]),
            @"interface": netif,
            @"expire": expire,
            @"state": state,
            @"flags": flags
        }];
    }
    return list;
}

- (NSDictionary *)bridgeInfoWithConfig:(NSDictionary *)config {
    NSSet<NSString *> *attachedSnap = [self attachedMembersSnapshot];
    int rc = 0;
    NSString *out = AGRunCommandStdout(@"/usr/sbin/ifconfig", @[@"bridge100"], &rc);
    if (rc != 0 || out.length == 0) {
        return @{
            @"name": @"bridge100",
            @"active": @NO,
            @"members": @[],
            @"mac_table": @[],
            @"ipv6_neighbors": @[],
            @"attached_usb_members": attachedSnap.allObjects ?: @[]
        };
    }

    // Build MAC -> IPv4 / IPv6 / alias lookup tables
    NSMutableDictionary<NSString *, NSString *> *macToV4 = [NSMutableDictionary dictionary];
    for (NSDictionary *c in AGListBridgeClients()) {
        NSString *m = AGNormalizeMAC(c[@"mac"]);
        if (m.length > 0 && [c[@"ip"] length] > 0) macToV4[m] = c[@"ip"];
    }

    NSArray<NSDictionary *> *ndpBridge = [self listIPv6NeighborsForInterface:@"bridge100"];
    NSMutableDictionary<NSString *, NSString *> *macToV6 = [NSMutableDictionary dictionary];
    for (NSDictionary *n in ndpBridge) {
        NSString *m = n[@"mac"];
        NSString *v6 = n[@"ipv6"];
        if (m.length > 0 && v6.length > 0) {
            if (!macToV6[m] || ![v6 hasPrefix:@"fe80:"]) {
                macToV6[m] = v6;
            }
        }
    }

    NSDictionary *aliases = [config[@"clients"][@"aliases"] isKindOfClass:[NSDictionary class]]
                            ? config[@"clients"][@"aliases"] : @{};

    BOOL active = NO;
    NSInteger mtu = 0;
    NSString *bridgeMac = @"";
    NSString *ipv4 = @"";
    NSString *ipv6 = @"";
    NSInteger maxaddr = 0;
    NSInteger timeout = 0;
    BOOL ipfilter = NO;
    BOOL routermode4 = NO;
    BOOL routermode6 = NO;
    NSMutableArray<NSDictionary *> *members = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *macTable = [NSMutableArray array];

    BOOL inAddrCache = NO;
    NSArray<NSString *> *lines = [out componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    for (NSString *rawLine in lines) {
        NSString *line = [rawLine stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (line.length == 0) continue;

        if ([line hasPrefix:@"bridge100:"]) {
            active = ([line containsString:@"UP"] && [line containsString:@"RUNNING"]);
            NSRange mr = [line rangeOfString:@"mtu "];
            if (mr.location != NSNotFound) {
                mtu = [[line substringFromIndex:NSMaxRange(mr)] integerValue];
            }
            continue;
        }

        if ([line hasPrefix:@"Address cache:"]) {
            inAddrCache = YES;
            continue;
        }
        if (inAddrCache) {
            // Address cache entries look like: "4c:49:e3:d7:f1:8b Vlan1 ap1 1151 flags=0<>"
            if ([line containsString:@"flags="] && [line containsString:@":"]) {
                NSArray<NSString *> *parts = [line componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                NSMutableArray<NSString *> *toks = [NSMutableArray array];
                for (NSString *p in parts) if (p.length > 0) [toks addObject:p];
                if (toks.count >= 4) {
                    NSString *mac = AGNormalizeMAC(toks[0]);
                    NSString *vlan = toks[1];
                    NSString *port = toks[2];
                    NSInteger age = [toks[3] integerValue];
                    [macTable addObject:@{
                        @"mac": mac,
                        @"vlan": vlan,
                        @"port": port,
                        @"age": @(age),
                        @"ipv4": macToV4[mac] ?: @"",
                        @"ipv6": macToV6[mac] ?: @"",
                        @"alias": aliases[mac] ?: @""
                    }];
                    continue;
                }
            }
            inAddrCache = NO;
        }

        if ([line hasPrefix:@"ether "]) {
            bridgeMac = AGNormalizeMAC([[line substringFromIndex:6] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]);
        } else if ([line hasPrefix:@"inet "] && ipv4.length == 0) {
            NSArray *toks = [line componentsSeparatedByString:@" "];
            if (toks.count >= 2) ipv4 = toks[1];
        } else if ([line hasPrefix:@"inet6 "]) {
            NSArray *toks = [line componentsSeparatedByString:@" "];
            if (toks.count >= 2) {
                NSString *v6 = toks[1];
                if (ipv6.length == 0 || ![v6 hasPrefix:@"fe80:"]) ipv6 = v6;
            }
        } else if ([line containsString:@"maxaddr "]) {
            NSRange r1 = [line rangeOfString:@"maxaddr "];
            if (r1.location != NSNotFound) maxaddr = [[line substringFromIndex:NSMaxRange(r1)] integerValue];
            NSRange r2 = [line rangeOfString:@"timeout "];
            if (r2.location != NSNotFound) timeout = [[line substringFromIndex:NSMaxRange(r2)] integerValue];
        } else if ([line hasPrefix:@"ipfilter "]) {
            ipfilter = [line containsString:@"enabled"];
        } else if ([line hasPrefix:@"routermode4:"]) {
            routermode4 = [line containsString:@"enabled"];
        } else if ([line hasPrefix:@"routermode6:"]) {
            routermode6 = [line containsString:@"enabled"];
        } else if ([line hasPrefix:@"member: "]) {
            // "member: ap1 flags=3<LEARNING,DISCOVER>"
            NSArray *toks = [line componentsSeparatedByString:@" "];
            if (toks.count >= 2) {
                NSString *mName = toks[1];
                NSString *mFlags = toks.count >= 3 ? toks[2] : @"";
                [members addObject:@{
                    @"name": mName,
                    @"flags": mFlags,
                    @"managed": @([attachedSnap containsObject:mName])
                }];
            }
        }
    }

    return @{
        @"name": @"bridge100",
        @"active": @(active),
        @"mtu": @(mtu),
        @"mac": bridgeMac,
        @"ipv4": ipv4,
        @"ipv6": ipv6,
        @"maxaddr": @(maxaddr),
        @"timeout": @(timeout),
        @"ipfilter": @(ipfilter),
        @"routermode4": @(routermode4),
        @"routermode6": @(routermode6),
        @"members": members,
        @"mac_table": macTable,
        @"ipv6_neighbors": ndpBridge,
        @"attached_usb_members": attachedSnap.allObjects ?: @[]
    };
}

- (BOOL)setBridgeMember:(NSString *)ifname attached:(BOOL)attach error:(NSError **)error {
    if (ifname.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"AirGateBridge"
                                         code:-32602
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Interface not found" }];
        }
        return NO;
    }

    // Protect core system interfaces from accidental L2 bridge loops
    if ([ifname isEqualToString:@"en0"] ||
        [ifname isEqualToString:@"ap1"] ||
        [ifname isEqualToString:@"bridge100"] ||
        [ifname hasPrefix:@"lo"] ||
        [ifname hasPrefix:@"pdp_ip"] ||
        [ifname hasPrefix:@"utun"]) {
        if (error) {
            *error = [NSError errorWithDomain:@"AirGateBridge"
                                         code:-32602
                                     userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Interface %@ cannot be bridged as an L2 member", ifname] }];
        }
        return NO;
    }

    BOOL ifaceExists = (if_nametoindex(ifname.UTF8String) != 0);
    BOOL bridgeExists = (if_nametoindex("bridge100") != 0);

    if (!attach && (!ifaceExists || !bridgeExists)) {
        dispatch_sync(_queue, ^{
            [self->_attachedMembers removeObject:ifname];
        });
        AGLog(@"Bridge member deletem: %@ already absent (iface=%d, bridge=%d), cleared tracking",
              ifname, ifaceExists, bridgeExists);
        return YES;
    }

    if (!ifaceExists) {
        if (error) {
            *error = [NSError errorWithDomain:@"AirGateBridge"
                                         code:-32602
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Interface not found" }];
        }
        return NO;
    }

    if (!bridgeExists) {
        if (error) {
            *error = [NSError errorWithDomain:@"AirGateBridge"
                                         code:-32004
                                     userInfo:@{ NSLocalizedDescriptionKey: @"bridge100 is not active (enable Personal Hotspot first)" }];
        }
        return NO;
    }

    NSString *op = attach ? @"addm" : @"deletem";
    int rc = 0;
    (void)AGRunCommandStdout(@"/usr/sbin/ifconfig", @[@"bridge100", op, ifname], &rc);
    if (rc != 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"AirGateBridge"
                                         code:-32004
                                     userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"ifconfig bridge100 %@ %@ failed (rc=%d)", op, ifname, rc] }];
        }
        return NO;
    }

    dispatch_sync(_queue, ^{
        if (attach) {
            [self->_attachedMembers addObject:ifname];
        } else {
            [self->_attachedMembers removeObject:ifname];
        }
    });
    AGLog(@"Bridge member %@: %@", op, ifname);
    return YES;
}

- (void)detachTrackedMembers {
    __block NSArray<NSString *> *list = nil;
    dispatch_sync(_queue, ^{
        list = self->_attachedMembers.allObjects;
        [self->_attachedMembers removeAllObjects];
    });
    for (NSString *ifname in list) {
        if (if_nametoindex("bridge100") != 0 && if_nametoindex(ifname.UTF8String) != 0) {
            int rc = 0;
            (void)AGRunCommandStdout(@"/usr/sbin/ifconfig", @[@"bridge100", @"deletem", ifname], &rc);
            AGLog(@"Bridge detached tracked member %@ (rc=%d)", ifname, rc);
        }
    }
}

@end
