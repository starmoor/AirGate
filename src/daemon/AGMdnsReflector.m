#import "AGMdnsReflector.h"
#import "AGConfig.h"
#import "AGLog.h"
#import <arpa/inet.h>
#import <net/if.h>
#import <net/if_dl.h>
#import <notify.h>
#import <netinet/in.h>
#import <stdatomic.h>
#import <sys/socket.h>
#import <time.h>
#import <unistd.h>

static NSString *const kAGMdnsGroup = @"224.0.0.251";
static const uint16_t kAGMdnsPort = 5353;
static const NSUInteger kAGDedupSlots = 64;

typedef struct {
    uint64_t hash;
    uint64_t tsMs;
} AGMdnsDedupSlot;

static uint64_t AGNowMs(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000ULL + (uint64_t)(ts.tv_nsec / 1000000ULL);
}

static uint64_t AGFnv1a64(const uint8_t *buf, size_t len) {
    uint64_t h = 14695981039346656037ULL;
    for (size_t i = 0; i < len; i++) {
        h ^= buf[i];
        h *= 1099511628211ULL;
    }
    return h;
}

@implementation AGMdnsReflector {
    dispatch_queue_t _queue;
    dispatch_source_t _readSource;
    dispatch_source_t _healthTimer;
    int _netChangeToken;
    int _sockFd;
    _Atomic(BOOL) _enabled;
    _Atomic(BOOL) _active;
    BOOL _paused;
    NSDictionary *_lastConfig;

    NSString *_lanIf;
    NSString *_wanIf;
    unsigned int _lanIndex;
    unsigned int _wanIndex;
    struct in_addr _lanAddr;
    struct in_addr _wanAddr;
    struct in_addr _mdnsGroupAddr;

    uint64_t _lanToWan;
    uint64_t _wanToLan;
    uint64_t _droppedLoops;

    AGMdnsDedupSlot _dedup[kAGDedupSlots];
    NSUInteger _dedupCursor;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.mdns", DISPATCH_QUEUE_SERIAL);
        _netChangeToken = NOTIFY_TOKEN_INVALID;
        _sockFd = -1;
        atomic_init(&_enabled, NO);
        atomic_init(&_active, NO);
        inet_pton(AF_INET, kAGMdnsGroup.UTF8String, &_mdnsGroupAddr);
    }
    return self;
}

- (void)dealloc {
    if (_netChangeToken != NOTIFY_TOKEN_INVALID) {
        notify_cancel(_netChangeToken);
        _netChangeToken = NOTIFY_TOKEN_INVALID;
    }
    if (_healthTimer) {
        dispatch_source_cancel(_healthTimer);
        _healthTimer = nil;
    }
    if (_readSource) {
        dispatch_source_cancel(_readSource);
        _readSource = nil;
    } else if (_sockFd >= 0) {
        close(_sockFd);
    }
    _sockFd = -1;
    atomic_store(&_active, NO);
}

- (BOOL)enabled {
    return atomic_load(&_enabled);
}

- (BOOL)active {
    return atomic_load(&_active);
}

- (NSDictionary *)status {
    __block NSDictionary *st = nil;
    dispatch_sync(_queue, ^{
        st = @{
            @"enabled": @(atomic_load(&self->_enabled)),
            @"paused": @(self->_paused),
            @"active": @(atomic_load(&self->_active)),
            @"lan_interface": self->_lanIf ?: @"",
            @"wan_interface": self->_wanIf ?: @"",
            @"lan_to_wan_packets": @(self->_lanToWan),
            @"wan_to_lan_packets": @(self->_wanToLan),
            @"dropped_loops": @(self->_droppedLoops)
        };
    });
    return st;
}

- (void)registerBridgeWatcherLocked {
    if (_netChangeToken != NOTIFY_TOKEN_INVALID) return;
    __weak typeof(self) weakSelf = self;
    notify_register_dispatch("com.apple.system.config.network_change", &_netChangeToken, _queue, ^(int token) {
        (void)token;
        [weakSelf reconcileLocked];
    });
}

- (void)unregisterBridgeWatcherLocked {
    if (_netChangeToken != NOTIFY_TOKEN_INVALID) {
        notify_cancel(_netChangeToken);
        _netChangeToken = NOTIFY_TOKEN_INVALID;
    }
}

- (void)applyConfig:(NSDictionary *)config {
    dispatch_async(_queue, ^{
        self->_lastConfig = [config copy];
        self->_paused = NO;
        BOOL globalOn = [config[@"enabled"] boolValue];
        BOOL mdnsOn = [config[@"network"][@"mdns_reflector_enabled"] boolValue];
        BOOL on = (globalOn && mdnsOn);
        atomic_store(&self->_enabled, on);
        if (!on) {
            [self stopLocked];
            return;
        }
        [self registerBridgeWatcherLocked];
        [self reconcileLocked];
    });
}

- (void)pause {
    dispatch_async(_queue, ^{
        self->_paused = YES;
        [self stopLocked];
    });
}

- (void)stop {
    dispatch_sync(_queue, ^{
        atomic_store(&self->_enabled, NO);
        self->_paused = NO;
        [self stopLocked];
    });
}

- (void)ensureHealthTimerLocked {
    if (_healthTimer) return;
    __weak typeof(self) weakSelf = self;
    _healthTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_timer(_healthTimer,
                              dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC),
                              15 * NSEC_PER_SEC,
                              2 * NSEC_PER_SEC);
    dispatch_source_set_event_handler(_healthTimer, ^{
        [weakSelf reconcileLocked];
    });
    dispatch_resume(_healthTimer);
}

- (void)stopHealthTimerLocked {
    if (_healthTimer) {
        dispatch_source_cancel(_healthTimer);
        _healthTimer = nil;
    }
}

- (void)closeSocketLocked {
    if (_readSource) {
        dispatch_source_cancel(_readSource);
        _readSource = nil;
    } else if (_sockFd >= 0) {
        close(_sockFd);
    }
    _sockFd = -1;
    atomic_store(&_active, NO);
}

- (void)stopLocked {
    [self unregisterBridgeWatcherLocked];
    [self stopHealthTimerLocked];
    [self closeSocketLocked];
    _lanIf = nil;
    _wanIf = nil;
    _lanIndex = 0;
    _wanIndex = 0;
    memset(&_lanAddr, 0, sizeof(_lanAddr));
    memset(&_wanAddr, 0, sizeof(_wanAddr));
}

- (void)reconcileLocked {
    if (!atomic_load(&_enabled) || _paused) return;

    // Zero timer & socket overhead when hotspot bridge is inactive; network_change will re-arm.
    if (if_nametoindex("bridge100") == 0) {
        [self stopHealthTimerLocked];
        [self closeSocketLocked];
        _lanIf = nil;
        _wanIf = nil;
        _lanIndex = 0;
        _wanIndex = 0;
        return;
    }

    NSArray<NSDictionary *> *ifaces = AGListInterfaces();
    NSString *resolvedWan = AGResolveUplinkInterface(_lastConfig ?: AGConfigLoad());

    // Find active LAN (bridge100) and multicast-capable WAN (en0 or USB en*)
    NSString *lanIf = nil, *wanIf = nil;
    struct in_addr lanAddr = {0}, wanAddr = {0};

    for (NSDictionary *info in ifaces) {
        NSString *name = info[@"name"];
        NSString *v4 = info[@"ipv4"];
        if (![info[@"up"] boolValue] || ![info[@"running"] boolValue] || v4.length == 0) continue;

        if ([name isEqualToString:@"bridge100"]) {
            if (inet_pton(AF_INET, v4.UTF8String, &lanAddr) == 1) {
                lanIf = name;
            }
        }
    }

    // Prefer resolved uplink if it's Ethernet/Wi-Fi (multicast capable), else fall back to en0
    NSArray<NSString *> *wanCandidates = resolvedWan.length > 0 ? @[resolvedWan, @"en0"] : @[@"en0"];
    for (NSString *cand in wanCandidates) {
        if ([cand isEqualToString:@"bridge100"] || [cand hasPrefix:@"pdp_ip"] || [cand hasPrefix:@"utun"] || [cand hasPrefix:@"ipsec"]) {
            continue;
        }
        for (NSDictionary *info in ifaces) {
            if (![info[@"name"] isEqualToString:cand]) continue;
            if (![info[@"up"] boolValue] || ![info[@"running"] boolValue]) continue;
            NSString *v4 = info[@"ipv4"];
            if (v4.length == 0 || [v4 hasPrefix:@"169.254."] || [v4 hasPrefix:@"127."]) continue;
            if (inet_pton(AF_INET, v4.UTF8String, &wanAddr) == 1) {
                wanIf = cand;
                break;
            }
        }
        if (wanIf) break;
    }

    if (!lanIf || !wanIf) {
        // One side is not ready (e.g. cellular uplink); stop health timer and rely on network_change.
        [self stopHealthTimerLocked];
        [self closeSocketLocked];
        _lanIf = lanIf;
        _wanIf = wanIf;
        _lanIndex = lanIf ? if_nametoindex(lanIf.UTF8String) : 0;
        _wanIndex = wanIf ? if_nametoindex(wanIf.UTF8String) : 0;
        return;
    }

    unsigned int lanIdx = if_nametoindex(lanIf.UTF8String);
    unsigned int wanIdx = if_nametoindex(wanIf.UTF8String);
    if (_sockFd >= 0
        && lanIdx == _lanIndex && wanIdx == _wanIndex
        && lanAddr.s_addr == _lanAddr.s_addr && wanAddr.s_addr == _wanAddr.s_addr) {
        [self ensureHealthTimerLocked];
        return; // Unchanged
    }

    // Rebuild socket with fresh multicast memberships
    [self closeSocketLocked];

    int fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (fd < 0) {
        AGLog(@"mDNS reflector socket() failed: %s", strerror(errno));
        return;
    }

    int one = 1;
    unsigned char zero = 0;
    unsigned char ttl = 255;
    if (setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one)) < 0) {
        AGLog(@"mDNS reflector SO_REUSEADDR failed: %s", strerror(errno));
    }
    if (setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &one, sizeof(one)) < 0) {
        AGLog(@"mDNS reflector SO_REUSEPORT failed: %s", strerror(errno));
    }
    if (setsockopt(fd, IPPROTO_IP, IP_RECVIF, &one, sizeof(one)) < 0) {
        AGLog(@"mDNS reflector IP_RECVIF failed: %s", strerror(errno));
        close(fd);
        return;
    }
    if (setsockopt(fd, IPPROTO_IP, IP_RECVDSTADDR, &one, sizeof(one)) < 0) {
        AGLog(@"mDNS reflector IP_RECVDSTADDR failed: %s", strerror(errno));
        close(fd);
        return;
    }
    if (setsockopt(fd, IPPROTO_IP, IP_MULTICAST_LOOP, &zero, sizeof(zero)) < 0) {
        AGLog(@"mDNS reflector IP_MULTICAST_LOOP failed: %s", strerror(errno));
    }
    if (setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, sizeof(ttl)) < 0) {
        AGLog(@"mDNS reflector IP_MULTICAST_TTL failed: %s", strerror(errno));
    }

    struct sockaddr_in bindAddr;
    memset(&bindAddr, 0, sizeof(bindAddr));
    bindAddr.sin_family = AF_INET;
    bindAddr.sin_port = htons(kAGMdnsPort);
    bindAddr.sin_addr.s_addr = htonl(INADDR_ANY);
    if (bind(fd, (struct sockaddr *)&bindAddr, sizeof(bindAddr)) < 0) {
        AGLog(@"mDNS reflector bind(:5353) failed: %s", strerror(errno));
        close(fd);
        return;
    }

    struct ip_mreq mreq;
    memset(&mreq, 0, sizeof(mreq));
    mreq.imr_multiaddr = _mdnsGroupAddr;

    mreq.imr_interface = lanAddr;
    if (setsockopt(fd, IPPROTO_IP, IP_ADD_MEMBERSHIP, &mreq, sizeof(mreq)) < 0) {
        AGLog(@"mDNS reflector join %@ failed: %s", lanIf, strerror(errno));
        close(fd);
        return;
    }
    mreq.imr_interface = wanAddr;
    if (setsockopt(fd, IPPROTO_IP, IP_ADD_MEMBERSHIP, &mreq, sizeof(mreq)) < 0) {
        AGLog(@"mDNS reflector join %@ failed: %s", wanIf, strerror(errno));
        close(fd);
        return;
    }

    _sockFd = fd;
    _lanIf = [lanIf copy];
    _wanIf = [wanIf copy];
    _lanIndex = lanIdx;
    _wanIndex = wanIdx;
    _lanAddr = lanAddr;
    _wanAddr = wanAddr;

    __weak typeof(self) weakSelf = self;
    _readSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, _queue);
    dispatch_source_set_event_handler(_readSource, ^{
        [weakSelf handlePacketLocked];
    });
    dispatch_source_set_cancel_handler(_readSource, ^{
        close(fd);
    });
    dispatch_resume(_readSource);

    atomic_store(&_active, (lanIdx > 0 && wanIdx > 0));
    [self ensureHealthTimerLocked];
    AGLog(@"mDNS reflector active: %@ <-> %@", lanIf, wanIf);
}

- (BOOL)isRecentDuplicate:(uint64_t)hash nowMs:(uint64_t)nowMs {
    for (NSUInteger i = 0; i < kAGDedupSlots; i++) {
        if (_dedup[i].hash == hash && nowMs >= _dedup[i].tsMs && (nowMs - _dedup[i].tsMs) < 500) {
            return YES;
        }
    }
    _dedup[_dedupCursor].hash = hash;
    _dedup[_dedupCursor].tsMs = nowMs;
    _dedupCursor = (_dedupCursor + 1) % kAGDedupSlots;
    return NO;
}

- (void)handlePacketLocked {
    if (_sockFd < 0) return;

    uint8_t buf[9000];
    uint8_t cbuf[256];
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

    ssize_t n = recvmsg(_sockFd, &msg, MSG_DONTWAIT);
    if (n <= 12) return; // Too short for a valid DNS/mDNS header

    // Ignore packets originating from our own local interface IPs
    if (srcAddr.sin_addr.s_addr == _lanAddr.s_addr || srcAddr.sin_addr.s_addr == _wanAddr.s_addr) {
        return;
    }

    unsigned int inIfIdx = 0;
    struct in_addr dstIp = {0};
    BOOL hasDstIp = NO;
    for (struct cmsghdr *cm = CMSG_FIRSTHDR(&msg); cm != NULL; cm = CMSG_NXTHDR(&msg, cm)) {
        if (cm->cmsg_level == IPPROTO_IP && cm->cmsg_type == IP_RECVIF) {
            struct sockaddr_dl *sdl = (struct sockaddr_dl *)CMSG_DATA(cm);
            inIfIdx = sdl->sdl_index;
        } else if (cm->cmsg_level == IPPROTO_IP && cm->cmsg_type == IP_RECVDSTADDR &&
                   cm->cmsg_len >= CMSG_LEN(sizeof(struct in_addr))) {
            memcpy(&dstIp, CMSG_DATA(cm), sizeof(dstIp));
            hasDstIp = YES;
        }
    }

    // Only reflect multicast mDNS packets destined for 224.0.0.251 (never unicast 5353 packets)
    if (!hasDstIp || dstIp.s_addr != _mdnsGroupAddr.s_addr) return;
    if (inIfIdx != _lanIndex && inIfIdx != _wanIndex) return;

    uint64_t h = AGFnv1a64(buf, (size_t)n);
    if ([self isRecentDuplicate:h nowMs:AGNowMs()]) {
        _droppedLoops++;
        return;
    }

    struct in_addr outAddr = (inIfIdx == _lanIndex) ? _wanAddr : _lanAddr;
    if (setsockopt(_sockFd, IPPROTO_IP, IP_MULTICAST_IF, &outAddr, sizeof(outAddr)) < 0) {
        return;
    }

    struct sockaddr_in dstAddr;
    memset(&dstAddr, 0, sizeof(dstAddr));
    dstAddr.sin_family = AF_INET;
    dstAddr.sin_port = htons(kAGMdnsPort);
    dstAddr.sin_addr = _mdnsGroupAddr;

    if (sendto(_sockFd, buf, (size_t)n, MSG_DONTWAIT, (struct sockaddr *)&dstAddr, sizeof(dstAddr)) > 0) {
        if (inIfIdx == _lanIndex) _lanToWan++;
        else _wanToLan++;
    }
}

@end
