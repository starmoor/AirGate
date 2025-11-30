#import "AGNatPmpServer.h"
#import "AGConfig.h"
#import "AGLog.h"
#import <arpa/inet.h>
#import <fcntl.h>
#import <net/if.h>
#import <net/if_dl.h>
#import <netinet/in.h>
#import <stdatomic.h>
#import <sys/socket.h>
#import <time.h>
#import <unistd.h>

static const uint16_t kAGNatPmpPort = 5351;

static NSTimeInterval AGNatPmpMonotonicSec(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (NSTimeInterval)ts.tv_sec + (NSTimeInterval)ts.tv_nsec / 1e9;
}

static uint16_t AGReadBe16(const uint8_t *p) {
    uint16_t v = 0;
    memcpy(&v, p, sizeof(v));
    return ntohs(v);
}

static uint32_t AGReadBe32(const uint8_t *p) {
    uint32_t v = 0;
    memcpy(&v, p, sizeof(v));
    return ntohl(v);
}

@interface AGNatPmpLease : NSObject
@property (nonatomic, copy) NSString *clientIp;
@property (nonatomic, copy) NSString *proto; // @"udp" or @"tcp"
@property (nonatomic, assign) uint16_t internalPort;
@property (nonatomic, assign) uint16_t externalPort;
@property (nonatomic, copy) NSString *externalIf;
@property (nonatomic, assign) NSTimeInterval createdAt;
@property (nonatomic, assign) NSTimeInterval expiresAt;
@property (nonatomic, assign) uint32_t lifetimeSec;
@property (nonatomic, copy) NSString *protocolVersion; // @"natpmp" or @"pcp"
@end

@implementation AGNatPmpLease
@end

@implementation AGNatPmpServer {
    dispatch_queue_t _queue;
    int _sockFd;
    dispatch_source_t _readSrc;
    dispatch_source_t _expiryTimer;
    _Atomic(BOOL) _active;
    NSTimeInterval _epochStart;
    NSMutableArray<AGNatPmpLease *> *_leases;
    NSDictionary *_lastConfig;
    NSString *_listenIf;
    NSString *_externalIfCfg;
    NSUInteger _maxLeases;
    uint32_t _maxLifetimeSec;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.natpmp", DISPATCH_QUEUE_SERIAL);
        _sockFd = -1;
        atomic_init(&_active, NO);
        _epochStart = AGNatPmpMonotonicSec();
        _leases = [NSMutableArray array];
        _listenIf = @"bridge100";
        _externalIfCfg = @"auto";
        _maxLeases = 64;
        _maxLifetimeSec = 7200;
    }
    return self;
}

- (void)dealloc {
    if (_expiryTimer) {
        dispatch_source_cancel(_expiryTimer);
        _expiryTimer = nil;
    }
    if (_readSrc) {
        dispatch_source_cancel(_readSrc);
        _readSrc = nil;
    } else if (_sockFd >= 0) {
        close(_sockFd);
    }
    _sockFd = -1;
    atomic_store(&_active, NO);
}

- (BOOL)active {
    return atomic_load(&_active);
}

- (uint32_t)currentEpoch {
    NSTimeInterval dt = AGNatPmpMonotonicSec() - _epochStart;
    return dt > 0 ? (uint32_t)dt : 0;
}

- (void)applyConfig:(NSDictionary *)config {
    dispatch_sync(_queue, ^{
        _lastConfig = [config copy];
        BOOL globalEnabled = [config[@"enabled"] boolValue];
        NSDictionary *cfg = [config[@"natpmp"] isKindOfClass:[NSDictionary class]] ? config[@"natpmp"] : nil;
        BOOL wantEnabled = globalEnabled && [cfg[@"enabled"] boolValue];

        _listenIf = ([cfg[@"listen_if"] isKindOfClass:[NSString class]] && [cfg[@"listen_if"] length] > 0)
                    ? cfg[@"listen_if"] : @"bridge100";
        _externalIfCfg = ([cfg[@"external_if"] isKindOfClass:[NSString class]] && [cfg[@"external_if"] length] > 0)
                         ? cfg[@"external_if"] : @"auto";
        NSUInteger maxL = [cfg[@"max_leases"] unsignedIntegerValue];
        _maxLeases = (maxL >= 1 && maxL <= 512) ? maxL : 64;
        uint32_t maxLife = (uint32_t)[cfg[@"max_lifetime_sec"] unsignedIntValue];
        _maxLifetimeSec = (maxLife >= 60 && maxLife <= 86400) ? maxLife : 7200;

        BOOL isActive = atomic_load(&_active);
        if (wantEnabled && !isActive) {
            [self startLocked];
        } else if (!wantEnabled && isActive) {
            [self stopLocked];
        }
    });
}

- (void)stop {
    dispatch_sync(_queue, ^{
        [self stopLocked];
    });
}

- (void)clearLeases {
    dispatch_sync(_queue, ^{
        if (_leases.count == 0) return;
        [_leases removeAllObjects];
        [self stopExpiryTimerLocked];
        [self notifyLeasesChangedLocked];
    });
}

- (NSString *)resolveExternalInterfaceLocked {
    if (![_externalIfCfg isEqualToString:@"auto"] && _externalIfCfg.length > 0 &&
        if_nametoindex(_externalIfCfg.UTF8String) != 0) {
        return _externalIfCfg;
    }
    NSString *uplink = _lastConfig ? AGResolveUplinkInterface(_lastConfig) : nil;
    if (uplink.length > 0) return uplink;
    for (NSDictionary *info in AGListInterfaces()) {
        if ([info[@"name"] isEqualToString:@"en0"] && [info[@"ipv4"] length] > 0) return @"en0";
    }
    for (NSDictionary *info in AGListInterfaces()) {
        if ([info[@"kind"] isEqualToString:@"cellular"] && [info[@"ipv4"] length] > 0) return info[@"name"];
    }
    return @"en0";
}

- (NSString *)resolveExternalIPv4ForInterface:(NSString *)ifname {
    for (NSDictionary *info in AGListInterfaces()) {
        if ([info[@"name"] isEqualToString:ifname] && [info[@"ipv4"] length] > 0) {
            return info[@"ipv4"];
        }
    }
    return @"0.0.0.0";
}

- (void)startLocked {
    int fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (fd < 0) {
        AGLog(@"NAT-PMP: socket() failed: %s", strerror(errno));
        return;
    }
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &one, sizeof(one));
    setsockopt(fd, IPPROTO_IP, IP_RECVIF, &one, sizeof(one));
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) {
        fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    }

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(kAGNatPmpPort);
    addr.sin_addr.s_addr = htonl(INADDR_ANY);

    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        AGLog(@"NAT-PMP: bind(:%u) failed: %s", kAGNatPmpPort, strerror(errno));
        close(fd);
        return;
    }

    _sockFd = fd;
    _epochStart = AGNatPmpMonotonicSec();
    atomic_store(&_active, YES);

    _readSrc = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, _queue);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(_readSrc, ^{
        [weakSelf handleReadableLocked];
    });
    dispatch_source_set_cancel_handler(_readSrc, ^{
        close(fd);
    });
    dispatch_resume(_readSrc);
    AGLog(@"NAT-PMP/PCP server listening on UDP :%u (listen_if=%@)", kAGNatPmpPort, _listenIf);
}

- (void)stopLocked {
    [self stopExpiryTimerLocked];
    if (_readSrc) {
        dispatch_source_cancel(_readSrc);
        _readSrc = nil;
    } else if (_sockFd >= 0) {
        close(_sockFd);
    }
    _sockFd = -1;
    BOOL hadLeases = (_leases.count > 0);
    [_leases removeAllObjects];
    atomic_store(&_active, NO);
    if (hadLeases) {
        [self notifyLeasesChangedLocked];
    }
    AGLog(@"NAT-PMP/PCP server stopped");
}

- (void)ensureExpiryTimerLocked {
    if (_expiryTimer || _leases.count == 0) return;
    _expiryTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_timer(_expiryTimer,
                              dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC),
                              30 * NSEC_PER_SEC,
                              2 * NSEC_PER_SEC);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(_expiryTimer, ^{
        [weakSelf sweepExpiredLocked];
    });
    dispatch_resume(_expiryTimer);
}

- (void)stopExpiryTimerLocked {
    if (_expiryTimer) {
        dispatch_source_cancel(_expiryTimer);
        _expiryTimer = nil;
    }
}

- (void)sweepExpiredLocked {
    NSTimeInterval now = AGNatPmpMonotonicSec();
    NSUInteger before = _leases.count;
    NSMutableIndexSet *expired = [NSMutableIndexSet indexSet];
    [_leases enumerateObjectsUsingBlock:^(AGNatPmpLease *l, NSUInteger idx, BOOL *stop) {
        if (l.expiresAt <= now) [expired addIndex:idx];
    }];
    if (expired.count > 0) {
        [_leases removeObjectsAtIndexes:expired];
        if (_leases.count == 0) [self stopExpiryTimerLocked];
        if (_leases.count != before) [self notifyLeasesChangedLocked];
    }
}

- (void)notifyLeasesChangedLocked {
    NSMutableArray<NSDictionary *> *pfRules = [NSMutableArray arrayWithCapacity:_leases.count];
    for (AGNatPmpLease *l in _leases) {
        [pfRules addObject:@{
            @"enabled": @YES,
            @"in_iface": l.externalIf ?: @"en0",
            @"proto": l.proto ?: @"tcp",
            @"listen_port": @(l.externalPort),
            @"target_ip": l.clientIp ?: @"",
            @"target_port": @(l.internalPort)
        }];
    }
    void (^cb)(NSArray<NSDictionary *> *) = self.onLeasesChanged;
    if (cb) {
        NSArray *snapshot = [pfRules copy];
        dispatch_async(dispatch_get_main_queue(), ^{
            cb(snapshot);
        });
    }
}

- (BOOL)isAllowedClientIP:(NSString *)ip {
    // Allow loopback (for CLI self-test) and RFC1918 / hotspot bridge100 clients
    if ([ip isEqualToString:@"127.0.0.1"]) return YES;
    if ([ip hasPrefix:@"172.20.10."] || [ip hasPrefix:@"192.168."] || [ip hasPrefix:@"10."]) return YES;
    return NO;
}

- (uint16_t)allocatePortForProto:(NSString *)proto requested:(uint16_t)reqPort {
    BOOL (^isFree)(uint16_t) = ^BOOL(uint16_t p) {
        if (p == 0 || p == kAGNatPmpPort) return NO;
        for (AGNatPmpLease *l in _leases) {
            if ([l.proto isEqualToString:proto] && l.externalPort == p) {
                return NO;
            }
        }
        return YES;
    };
    if (reqPort > 0 && isFree(reqPort)) return reqPort;
    for (uint16_t p = 10000; p < 60000; p++) {
        if (isFree(p)) return p;
    }
    return 0;
}

- (uint16_t)upsertLeaseForClient:(NSString *)clientIp
                           proto:(NSString *)proto
                    internalPort:(uint16_t)intPort
                   requestedPort:(uint16_t)reqExtPort
                        lifetime:(uint32_t)reqLifetime
                         version:(NSString *)ver
                 grantedLifetime:(uint32_t *)outLifetime
                       resultOut:(uint16_t *)outResult {
    NSTimeInterval now = AGNatPmpMonotonicSec();
    [self sweepExpiredLocked];

    // Lifetime == 0 => delete mapping(s)
    if (reqLifetime == 0) {
        BOOL changed = NO;
        NSMutableIndexSet *toRemove = [NSMutableIndexSet indexSet];
        [_leases enumerateObjectsUsingBlock:^(AGNatPmpLease *l, NSUInteger idx, BOOL *stop) {
            if (![l.clientIp isEqualToString:clientIp]) return;
            if (proto && ![l.proto isEqualToString:proto]) return;
            if (intPort == 0 && reqExtPort == 0) {
                [toRemove addIndex:idx];
            } else if (l.internalPort == intPort) {
                [toRemove addIndex:idx];
            }
        }];
        if (toRemove.count > 0) {
            [_leases removeObjectsAtIndexes:toRemove];
            changed = YES;
        }
        if (_leases.count == 0) [self stopExpiryTimerLocked];
        if (changed) [self notifyLeasesChangedLocked];
        if (outLifetime) *outLifetime = 0;
        if (outResult) *outResult = 0;
        return 0;
    }

    if (intPort == 0 || proto.length == 0) {
        if (outLifetime) *outLifetime = 0;
        if (outResult) *outResult = 4; // Out of resources / bad request
        return 0;
    }

    uint32_t granted = reqLifetime > _maxLifetimeSec ? _maxLifetimeSec : reqLifetime;
    NSString *extIf = [self resolveExternalInterfaceLocked];

    // Check existing lease for same client + proto + internalPort
    for (AGNatPmpLease *l in _leases) {
        if ([l.clientIp isEqualToString:clientIp] && [l.proto isEqualToString:proto] && l.internalPort == intPort) {
            BOOL ifChanged = ![l.externalIf isEqualToString:extIf];
            l.lifetimeSec = granted;
            l.expiresAt = now + granted;
            l.externalIf = extIf;
            if (ifChanged) {
                [self notifyLeasesChangedLocked];
            }
            if (outLifetime) *outLifetime = granted;
            if (outResult) *outResult = 0;
            return l.externalPort;
        }
    }

    if (_leases.count >= _maxLeases) {
        if (outLifetime) *outLifetime = 0;
        if (outResult) *outResult = 4; // Out of resources
        return 0;
    }

    uint16_t extPort = [self allocatePortForProto:proto requested:(reqExtPort ?: intPort)];
    if (extPort == 0) {
        if (outLifetime) *outLifetime = 0;
        if (outResult) *outResult = 4;
        return 0;
    }

    AGNatPmpLease *lease = [[AGNatPmpLease alloc] init];
    lease.clientIp = clientIp;
    lease.proto = proto;
    lease.internalPort = intPort;
    lease.externalPort = extPort;
    lease.externalIf = extIf;
    lease.createdAt = now;
    lease.expiresAt = now + granted;
    lease.lifetimeSec = granted;
    lease.protocolVersion = ver;
    [_leases addObject:lease];
    [self ensureExpiryTimerLocked];
    [self notifyLeasesChangedLocked];

    if (self.onEvent) {
        NSDictionary *ev = @{
            @"client_ip": clientIp,
            @"proto": proto,
            @"internal_port": @(intPort),
            @"external_port": @(extPort),
            @"external_if": extIf,
            @"lifetime_sec": @(granted),
            @"protocol": ver
        };
        void (^evCb)(NSString *, NSDictionary *) = self.onEvent;
        dispatch_async(dispatch_get_main_queue(), ^{
            evCb(@"natpmp.lease", ev);
        });
    }

    if (outLifetime) *outLifetime = granted;
    if (outResult) *outResult = 0;
    return extPort;
}

- (void)sendPcpErrorTo:(const struct sockaddr_in *)peer
               peerLen:(socklen_t)peerLen
                opcode:(uint8_t)op
            resultCode:(uint8_t)resultCode
                 epoch:(uint32_t)epochNet {
    uint8_t resp[24];
    memset(resp, 0, sizeof(resp));
    resp[0] = 2;
    resp[1] = (uint8_t)(0x80 | (op & 0x7F));
    resp[3] = resultCode;
    memcpy(resp + 8, &epochNet, 4);
    sendto(_sockFd, resp, sizeof(resp), MSG_DONTWAIT, (const struct sockaddr *)peer, peerLen);
}

- (void)handleReadableLocked {
    if (_sockFd < 0) return;

    uint8_t buf[128];
    uint8_t cbuf[256];
    struct sockaddr_in peer;
    struct iovec iov = { .iov_base = buf, .iov_len = sizeof(buf) };
    struct msghdr msg;
    memset(&msg, 0, sizeof(msg));
    msg.msg_name = &peer;
    msg.msg_namelen = sizeof(peer);
    msg.msg_iov = &iov;
    msg.msg_iovlen = 1;
    msg.msg_control = cbuf;
    msg.msg_controllen = sizeof(cbuf);

    ssize_t n = recvmsg(_sockFd, &msg, MSG_DONTWAIT);
    if (n < 2) return;

    char ipBuf[INET_ADDRSTRLEN] = {0};
    inet_ntop(AF_INET, &peer.sin_addr, ipBuf, sizeof(ipBuf));
    NSString *clientIp = [NSString stringWithUTF8String:ipBuf];
    if (![self isAllowedClientIP:clientIp]) return;

    // Verify ingress interface matches _listenIf (except loopback 127.0.0.1)
    if (![clientIp isEqualToString:@"127.0.0.1"]) {
        unsigned int inIfIdx = 0;
        for (struct cmsghdr *cm = CMSG_FIRSTHDR(&msg); cm != NULL; cm = CMSG_NXTHDR(&msg, cm)) {
            if (cm->cmsg_level == IPPROTO_IP && cm->cmsg_type == IP_RECVIF) {
                struct sockaddr_dl *sdl = (struct sockaddr_dl *)CMSG_DATA(cm);
                inIfIdx = sdl->sdl_index;
                break;
            }
        }
        unsigned int listenIdx = _listenIf.length > 0 ? if_nametoindex(_listenIf.UTF8String) : 0;
        if (listenIdx == 0 || inIfIdx != listenIdx) return;
    }

    uint8_t ver = buf[0];
    uint8_t op = buf[1];
    uint32_t epoch = htonl([self currentEpoch]);
    socklen_t peerLen = sizeof(peer);

    if (ver == 0) {
        // NAT-PMP v0 (RFC 6886)
        if (op == 0 && n >= 2) {
            uint8_t resp[12];
            memset(resp, 0, sizeof(resp));
            resp[0] = 0;
            resp[1] = 128;
            memcpy(resp + 4, &epoch, 4);
            NSString *extIf = [self resolveExternalInterfaceLocked];
            NSString *extIp = [self resolveExternalIPv4ForInterface:extIf];
            struct in_addr extAddr;
            memset(&extAddr, 0, sizeof(extAddr));
            inet_pton(AF_INET, extIp.UTF8String, &extAddr);
            memcpy(resp + 8, &extAddr.s_addr, 4);
            sendto(_sockFd, resp, sizeof(resp), MSG_DONTWAIT, (struct sockaddr *)&peer, peerLen);
            return;
        }
        if ((op == 1 || op == 2) && n >= 12) {
            uint16_t intPort = AGReadBe16(buf + 4);
            uint16_t reqExtPort = AGReadBe16(buf + 6);
            uint32_t reqLifetime = AGReadBe32(buf + 8);
            NSString *proto = (op == 1) ? @"udp" : @"tcp";

            uint32_t granted = 0;
            uint16_t resCode = 0;
            uint16_t mappedExt = [self upsertLeaseForClient:clientIp
                                                      proto:proto
                                               internalPort:intPort
                                              requestedPort:reqExtPort
                                                   lifetime:reqLifetime
                                                    version:@"natpmp"
                                            grantedLifetime:&granted
                                                  resultOut:&resCode];

            uint8_t resp[16];
            memset(resp, 0, sizeof(resp));
            resp[0] = 0;
            resp[1] = (uint8_t)(op + 128);
            uint16_t rcNet = htons(resCode);
            uint16_t intNet = htons(intPort);
            uint16_t extNet = htons(mappedExt);
            uint32_t lifeNet = htonl(granted);
            memcpy(resp + 2, &rcNet, 2);
            memcpy(resp + 4, &epoch, 4);
            memcpy(resp + 8, &intNet, 2);
            memcpy(resp + 10, &extNet, 2);
            memcpy(resp + 12, &lifeNet, 4);
            sendto(_sockFd, resp, sizeof(resp), MSG_DONTWAIT, (struct sockaddr *)&peer, peerLen);
            return;
        }
    } else if (ver == 2) {
        // PCP v2 (RFC 6887)
        if ((op & 0x80) != 0) return; // Ignore responses
        if (n < 24 || (n % 4) != 0) return;

        // Validate 128-bit Client IP (bytes 8..23) against ::ffff:<peer>
        uint8_t expectedClientIp[16] = {0};
        expectedClientIp[10] = 0xFF;
        expectedClientIp[11] = 0xFF;
        memcpy(expectedClientIp + 12, &peer.sin_addr.s_addr, 4);
        if (memcmp(buf + 8, expectedClientIp, 16) != 0) {
            [self sendPcpErrorTo:&peer peerLen:peerLen opcode:op resultCode:12 epoch:epoch]; // ADDRESS_MISMATCH
            return;
        }

        if (op != 1) {
            [self sendPcpErrorTo:&peer peerLen:peerLen opcode:op resultCode:4 epoch:epoch]; // UNSUPP_OPCODE
            return;
        }
        if (n < 60) {
            [self sendPcpErrorTo:&peer peerLen:peerLen opcode:op resultCode:3 epoch:epoch]; // MALFORMED_REQUEST
            return;
        }

        uint32_t reqLifetime = AGReadBe32(buf + 4);
        uint8_t ipProto = buf[36];
        uint16_t intPort = AGReadBe16(buf + 40);
        uint16_t reqExtPort = AGReadBe16(buf + 42);

        NSString *proto = nil;
        if (ipProto == IPPROTO_UDP) {
            proto = @"udp";
        } else if (ipProto == IPPROTO_TCP) {
            proto = @"tcp";
        } else if (ipProto == 0) {
            if (intPort != 0) {
                [self sendPcpErrorTo:&peer peerLen:peerLen opcode:op resultCode:3 epoch:epoch]; // MALFORMED_REQUEST
                return;
            }
            if (reqLifetime != 0) {
                [self sendPcpErrorTo:&peer peerLen:peerLen opcode:op resultCode:11 epoch:epoch]; // UNSUPP_PROTOCOL
                return;
            }
            // ipProto == 0 && intPort == 0 && reqLifetime == 0 => delete all mappings for clientIp
            proto = nil;
        } else {
            [self sendPcpErrorTo:&peer peerLen:peerLen opcode:op resultCode:11 epoch:epoch]; // UNSUPP_PROTOCOL
            return;
        }

        uint32_t granted = 0;
        uint16_t resCode = 0;
        uint16_t mappedExt = [self upsertLeaseForClient:clientIp
                                                  proto:proto
                                           internalPort:intPort
                                          requestedPort:reqExtPort
                                               lifetime:reqLifetime
                                                version:@"pcp"
                                        grantedLifetime:&granted
                                              resultOut:&resCode];

        uint8_t resp[60];
        memset(resp, 0, sizeof(resp));
        resp[0] = 2;
        resp[1] = 129; // R=1 | MAP(1)
        resp[3] = (uint8_t)(resCode == 0 ? 0 : 8); // 8 = NO_RESOURCES
        uint32_t lifeNet = htonl(granted);
        memcpy(resp + 4, &lifeNet, 4);
        memcpy(resp + 8, &epoch, 4);
        // Copy 12-byte mapping nonce
        memcpy(resp + 24, buf + 24, 12);
        resp[36] = ipProto;
        uint16_t intNet = htons(intPort);
        uint16_t extNet = htons(mappedExt);
        memcpy(resp + 40, &intNet, 2);
        memcpy(resp + 42, &extNet, 2);
        // Mapped IPv4-mapped IPv6 address (::ffff:a.b.c.d)
        resp[54] = 0xff;
        resp[55] = 0xff;
        NSString *extIf = [self resolveExternalInterfaceLocked];
        NSString *extIp = [self resolveExternalIPv4ForInterface:extIf];
        struct in_addr extAddr;
        memset(&extAddr, 0, sizeof(extAddr));
        inet_pton(AF_INET, extIp.UTF8String, &extAddr);
        memcpy(resp + 56, &extAddr.s_addr, 4);
        sendto(_sockFd, resp, sizeof(resp), MSG_DONTWAIT, (struct sockaddr *)&peer, peerLen);
    } else {
        // Unsupported version: reply with UNSUPP_VERSION (1)
        if (n >= 24) {
            [self sendPcpErrorTo:&peer peerLen:peerLen opcode:op resultCode:1 epoch:epoch];
        } else {
            // RFC 6886 §3.5: 8-byte UNSUPP_VERSION response (vers=0, opcode=0, result=1, epoch)
            uint8_t resp[8];
            memset(resp, 0, sizeof(resp));
            resp[0] = 0;
            resp[1] = 0;
            uint16_t rcNet = htons(1); // UNSUPP_VERSION
            memcpy(resp + 2, &rcNet, 2);
            memcpy(resp + 4, &epoch, 4);
            sendto(_sockFd, resp, sizeof(resp), MSG_DONTWAIT, (struct sockaddr *)&peer, peerLen);
        }
    }
}

- (NSDictionary *)status {
    __block NSDictionary *out = nil;
    dispatch_sync(_queue, ^{
        [self sweepExpiredLocked];
        NSTimeInterval now = AGNatPmpMonotonicSec();
        NSMutableArray<NSDictionary *> *list = [NSMutableArray arrayWithCapacity:_leases.count];
        for (AGNatPmpLease *l in _leases) {
            NSInteger rem = (NSInteger)(l.expiresAt - now);
            if (rem < 0) rem = 0;
            [list addObject:@{
                @"client_ip": l.clientIp ?: @"",
                @"proto": l.proto ?: @"tcp",
                @"internal_port": @(l.internalPort),
                @"external_port": @(l.externalPort),
                @"external_if": l.externalIf ?: @"",
                @"remaining_sec": @(rem),
                @"lifetime_sec": @(l.lifetimeSec),
                @"protocol": l.protocolVersion ?: @"natpmp"
            }];
        }
        NSString *extIf = [self resolveExternalInterfaceLocked];
        NSString *extIp = [self resolveExternalIPv4ForInterface:extIf];
        out = @{
            @"enabled": @(atomic_load(&_active)),
            @"port": @(kAGNatPmpPort),
            @"listen_if": _listenIf ?: @"bridge100",
            @"external_if": extIf ?: @"",
            @"external_ip": extIp ?: @"",
            @"max_leases": @(_maxLeases),
            @"max_lifetime_sec": @(_maxLifetimeSec),
            @"active_leases": @(list.count),
            @"leases": list
        };
    });
    return out;
}

@end
