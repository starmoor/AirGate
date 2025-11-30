#import "AGLocalDnsServer.h"
#import "AGLog.h"
#import <arpa/inet.h>
#import <netinet/in.h>
#import <stdatomic.h>
#import <stdlib.h>
#import <sys/socket.h>
#import <time.h>
#import <unistd.h>

static const NSUInteger kAGMaxPendingQueries = 128;
static const uint64_t kAGPendingTimeoutMs = 5000;

typedef struct {
    BOOL inUse;
    uint16_t upTxId;
    uint16_t origTxId;
    struct sockaddr_in clientAddr;
    uint64_t tsMs;
} AGPendingDnsQuery;

static uint64_t AGDnsNowMs(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000ULL + (uint64_t)(ts.tv_nsec / 1000000ULL);
}

static NSString *AGSanitizeHostLabel(NSString *raw) {
    if (![raw isKindOfClass:[NSString class]] || raw.length == 0) return nil;
    NSString *lower = [raw.lowercaseString stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < lower.length; i++) {
        unichar c = [lower characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-') {
            [out appendFormat:@"%C", c];
        } else if (c == ' ' || c == '_') {
            if (out.length > 0 && ![out hasSuffix:@"-"]) [out appendString:@"-"];
        }
    }
    while ([out hasPrefix:@"-"]) [out deleteCharactersInRange:NSMakeRange(0, 1)];
    while ([out hasSuffix:@"-"]) [out deleteCharactersInRange:NSMakeRange(out.length - 1, 1)];
    return out.length > 0 ? out : nil;
}

static BOOL AGParseQuestion(const uint8_t *buf, size_t len,
                            NSString **outQname, uint16_t *outQtype, size_t *outQuestionEnd) {
    if (len < 17) return NO;
    uint16_t qdcount = (uint16_t)((buf[4] << 8) | buf[5]);
    if (qdcount < 1) return NO;

    size_t pos = 12;
    BOOL terminated = NO;
    NSMutableArray<NSString *> *labels = [NSMutableArray array];
    while (pos < len) {
        uint8_t l = buf[pos++];
        if (l == 0) {
            terminated = YES;
            break;
        }
        if ((l & 0xC0) != 0 || pos + l > len) return NO;
        NSString *lbl = [[NSString alloc] initWithBytes:buf + pos length:l encoding:NSUTF8StringEncoding];
        if (!lbl) return NO;
        [labels addObject:lbl];
        pos += l;
    }
    if (!terminated || pos + 4 > len) return NO;
    uint16_t qtype = (uint16_t)((buf[pos] << 8) | buf[pos + 1]);
    if (outQname) *outQname = [[labels componentsJoinedByString:@"."] lowercaseString];
    if (outQtype) *outQtype = qtype;
    if (outQuestionEnd) *outQuestionEnd = pos + 4;
    return YES;
}

@implementation AGLocalDnsServer {
    dispatch_queue_t _queue;
    int _listenFd;
    int _upstreamFd;
    dispatch_source_t _listenSource;
    dispatch_source_t _upstreamSource;

    _Atomic(BOOL) _enabled;
    _Atomic(BOOL) _active;
    NSString *_domain;
    _Atomic(uint16_t) _listenPort;
    NSString *_upstreamIp;
    struct sockaddr_in _upstreamAddr;
    BOOL _autoDhcpHosts;

    NSDictionary<NSString *, NSString *> *_configuredHosts;
    // lowercased fqdn -> { @"v4": @"...", @"v6": @"..." }
    NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, NSString *> *> *_table;

    AGPendingDnsQuery _pending[kAGMaxPendingQueries];

    uint64_t _localHits;
    uint64_t _forwardedQueries;
    uint64_t _nxdomainLocal;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.localdns", DISPATCH_QUEUE_SERIAL);
        _listenFd = -1;
        _upstreamFd = -1;
        atomic_init(&_enabled, NO);
        atomic_init(&_active, NO);
        atomic_init(&_listenPort, 5354);
        _domain = @"lan";
        _upstreamIp = @"223.5.5.5";
        _autoDhcpHosts = YES;
        _configuredHosts = @{};
        _table = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)dealloc {
    if (_listenSource) {
        dispatch_source_cancel(_listenSource);
        _listenSource = nil;
    } else if (_listenFd >= 0) {
        close(_listenFd);
    }
    _listenFd = -1;

    if (_upstreamSource) {
        dispatch_source_cancel(_upstreamSource);
        _upstreamSource = nil;
    } else if (_upstreamFd >= 0) {
        close(_upstreamFd);
    }
    _upstreamFd = -1;
    atomic_store(&_active, NO);
}

- (BOOL)enabled { return atomic_load(&_enabled); }
- (BOOL)active { return atomic_load(&_active); }
- (uint16_t)listenPort { return atomic_load(&_listenPort); }

- (NSDictionary *)status {
    __block NSDictionary *st = nil;
    dispatch_sync(_queue, ^{
        NSMutableDictionary *eff = [NSMutableDictionary dictionary];
        for (NSString *k in self->_table) {
            NSDictionary *entry = self->_table[k];
            eff[k] = entry[@"v4"] ?: entry[@"v6"] ?: @"";
        }
        st = @{
            @"enabled": @(atomic_load(&self->_enabled)),
            @"active": @(atomic_load(&self->_active)),
            @"domain": self->_domain ?: @"lan",
            @"listen_port": @(atomic_load(&self->_listenPort)),
            @"upstream": self->_upstreamIp ?: @"",
            @"auto_dhcp_hosts": @(self->_autoDhcpHosts),
            @"host_count": @(self->_table.count),
            @"hosts": self->_configuredHosts ?: @{},
            @"effective_hosts": eff,
            @"local_hits": @(self->_localHits),
            @"forwarded_queries": @(self->_forwardedQueries),
            @"nxdomain_local": @(self->_nxdomainLocal)
        };
    });
    return st;
}

- (void)applyConfig:(NSDictionary *)config {
    dispatch_async(_queue, ^{
        BOOL globalOn = [config[@"enabled"] boolValue];
        NSDictionary *ld = [config[@"local_dns"] isKindOfClass:[NSDictionary class]] ? config[@"local_dns"] : @{};
        BOOL on = globalOn && [ld[@"enabled"] boolValue];

        NSString *dom = [ld[@"domain"] isKindOfClass:[NSString class]] ? ld[@"domain"] : @"lan";
        dom = [[dom stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" ."]] lowercaseString];
        if (dom.length == 0) dom = @"lan";

        NSInteger port = [ld[@"listen_port"] integerValue];
        if (port < 1024 || port > 65535) port = 5354;

        NSString *up = [ld[@"upstream"] isKindOfClass:[NSString class]] ? ld[@"upstream"] : @"";
        if (up.length == 0) {
            NSString *ov = config[@"dns_override"][@"server"];
            up = ([ov isKindOfClass:[NSString class]] && ov.length > 0) ? ov : @"223.5.5.5";
        }
        BOOL autoDhcp = !ld[@"auto_dhcp_hosts"] || [ld[@"auto_dhcp_hosts"] boolValue];
        NSDictionary *hosts = [ld[@"hosts"] isKindOfClass:[NSDictionary class]] ? ld[@"hosts"] : @{};
        NSArray *dhcpLeases = [config[@"network"][@"static_dhcp_leases"] isKindOfClass:[NSArray class]]
                              ? config[@"network"][@"static_dhcp_leases"] : @[];

        BOOL needRestart = (self->_listenFd >= 0 && (uint16_t)port != atomic_load(&self->_listenPort));
        atomic_store(&self->_enabled, on);
        self->_domain = [dom copy];
        atomic_store(&self->_listenPort, (uint16_t)port);
        self->_upstreamIp = [up copy];
        self->_autoDhcpHosts = autoDhcp;
        self->_configuredHosts = [hosts copy];

        memset(&self->_upstreamAddr, 0, sizeof(self->_upstreamAddr));
        self->_upstreamAddr.sin_family = AF_INET;
        self->_upstreamAddr.sin_port = htons(53);
        if (inet_pton(AF_INET, self->_upstreamIp.UTF8String, &self->_upstreamAddr.sin_addr) != 1) {
            inet_pton(AF_INET, "223.5.5.5", &self->_upstreamAddr.sin_addr);
        }

        [self rebuildTableWithHosts:hosts dhcpLeases:dhcpLeases];

        if (!on) {
            [self stopLocked];
            return;
        }
        if (needRestart) {
            [self stopLocked];
        }
        if (self->_listenFd < 0) {
            [self startLocked];
        }
    });
}

- (void)stop {
    dispatch_sync(_queue, ^{
        atomic_store(&self->_enabled, NO);
        [self stopLocked];
    });
}

- (void)registerHost:(NSString *)name ip:(NSString *)ip overwrite:(BOOL)overwrite {
    NSString *clean = [[name stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" ."]] lowercaseString];
    if (clean.length == 0 || ip.length == 0) return;

    struct in_addr a4;
    struct in6_addr a6;
    NSString *field = nil;
    if (inet_pton(AF_INET, ip.UTF8String, &a4) == 1) {
        field = @"v4";
    } else if (inet_pton(AF_INET6, ip.UTF8String, &a6) == 1) {
        field = @"v6";
    } else {
        return;
    }

    NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithObject:clean];
    if (![clean containsString:@"."] && _domain.length > 0) {
        [keys addObject:[NSString stringWithFormat:@"%@.%@", clean, _domain]];
    }
    for (NSString *k in keys) {
        NSMutableDictionary *entry = _table[k];
        if (!entry) {
            entry = [NSMutableDictionary dictionary];
            _table[k] = entry;
        }
        if (overwrite || !entry[field]) {
            entry[field] = ip;
        }
    }
}

- (void)rebuildTableWithHosts:(NSDictionary *)hosts dhcpLeases:(NSArray *)leases {
    [_table removeAllObjects];
    // 1. Auto-register static DHCP leases first (lower priority than explicit hosts)
    if (_autoDhcpHosts) {
        for (id item in leases) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSString *name = AGSanitizeHostLabel(item[@"name"]);
            NSString *ip = [item[@"ip"] isKindOfClass:[NSString class]] ? item[@"ip"] : nil;
            if (name.length > 0 && ip.length > 0) {
                [self registerHost:name ip:ip overwrite:NO];
            }
        }
    }
    // 2. Register explicit static host overrides
    for (id key in hosts) {
        if (![key isKindOfClass:[NSString class]]) continue;
        id val = hosts[key];
        if ([val isKindOfClass:[NSString class]]) {
            [self registerHost:(NSString *)key ip:(NSString *)val overwrite:YES];
        }
    }
}

- (void)startLocked {
    uint16_t port = atomic_load(&_listenPort);
    int lfd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (lfd < 0) {
        AGLog(@"LocalDNS socket() failed: %s", strerror(errno));
        return;
    }
    int one = 1;
    setsockopt(lfd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    addr.sin_addr.s_addr = htonl(INADDR_ANY);
    if (bind(lfd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        AGLog(@"LocalDNS bind(:%u) failed: %s", port, strerror(errno));
        close(lfd);
        return;
    }

    int ufd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (ufd < 0) {
        AGLog(@"LocalDNS upstream socket() failed: %s", strerror(errno));
        close(lfd);
        return;
    }

    _listenFd = lfd;
    _upstreamFd = ufd;
    memset(_pending, 0, sizeof(_pending));

    __weak typeof(self) weakSelf = self;
    _listenSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)lfd, 0, _queue);
    dispatch_source_set_event_handler(_listenSource, ^{
        [weakSelf handleClientPacketLocked];
    });
    dispatch_source_set_cancel_handler(_listenSource, ^{
        close(lfd);
    });
    dispatch_resume(_listenSource);

    _upstreamSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)ufd, 0, _queue);
    dispatch_source_set_event_handler(_upstreamSource, ^{
        [weakSelf handleUpstreamPacketLocked];
    });
    dispatch_source_set_cancel_handler(_upstreamSource, ^{
        close(ufd);
    });
    dispatch_resume(_upstreamSource);

    atomic_store(&_active, YES);
    AGLog(@"LocalDNS active on :%u (domain=.%@, hosts=%lu, upstream=%@)",
          port, _domain, (unsigned long)_table.count, _upstreamIp);
}

- (void)stopLocked {
    if (_listenSource) {
        dispatch_source_cancel(_listenSource);
        _listenSource = nil;
    } else if (_listenFd >= 0) {
        close(_listenFd);
    }
    _listenFd = -1;

    if (_upstreamSource) {
        dispatch_source_cancel(_upstreamSource);
        _upstreamSource = nil;
    } else if (_upstreamFd >= 0) {
        close(_upstreamFd);
    }
    _upstreamFd = -1;

    atomic_store(&_active, NO);
    memset(_pending, 0, sizeof(_pending));
}

- (void)sendLocalReplyForQuery:(const uint8_t *)req
                   questionEnd:(size_t)qEnd
                         qtype:(uint16_t)qtype
                         entry:(NSDictionary<NSString *, NSString *> *)entry
                         rcode:(uint8_t)rcode
                            to:(struct sockaddr_in *)clientAddr {
    NSMutableData *resp = [NSMutableData dataWithCapacity:qEnd + 64];
    uint8_t hdr[12] = {0};
    hdr[0] = req[0];
    hdr[1] = req[1];
    hdr[2] = (uint8_t)(0x84 | (req[2] & 0x01)); // QR=1, AA=1, preserve RD
    hdr[3] = (uint8_t)(0x80 | (rcode & 0x0F));  // RA=1, RCODE
    hdr[4] = 0; hdr[5] = 1;                     // QDCOUNT = 1

    uint16_t ancount = 0;
    NSMutableData *answers = [NSMutableData data];

    if (rcode == 0 && entry) {
        NSString *v4 = entry[@"v4"];
        NSString *v6 = entry[@"v6"];
        if ((qtype == 1 || qtype == 255) && v4.length > 0) {
            struct in_addr a4;
            if (inet_pton(AF_INET, v4.UTF8String, &a4) == 1) {
                uint8_t rr[16] = {
                    0xC0, 0x0C,       // Name ptr to offset 12
                    0x00, 0x01,       // Type A
                    0x00, 0x01,       // Class IN
                    0x00, 0x00, 0x00, 0x3C, // TTL 60s
                    0x00, 0x04,       // RDLENGTH 4
                    0, 0, 0, 0
                };
                memcpy(rr + 12, &a4, 4);
                [answers appendBytes:rr length:16];
                ancount++;
            }
        }
        if ((qtype == 28 || qtype == 255) && v6.length > 0) {
            struct in6_addr a6;
            if (inet_pton(AF_INET6, v6.UTF8String, &a6) == 1) {
                uint8_t rr[28] = {
                    0xC0, 0x0C,       // Name ptr to offset 12
                    0x00, 0x1C,       // Type AAAA
                    0x00, 0x01,       // Class IN
                    0x00, 0x00, 0x00, 0x3C, // TTL 60s
                    0x00, 0x10        // RDLENGTH 16
                };
                memcpy(rr + 12, &a6, 16);
                [answers appendBytes:rr length:28];
                ancount++;
            }
        }
    }

    hdr[6] = (uint8_t)(ancount >> 8);
    hdr[7] = (uint8_t)(ancount & 0xFF);
    [resp appendBytes:hdr length:12];
    [resp appendBytes:req + 12 length:qEnd - 12];
    [resp appendData:answers];

    sendto(_listenFd, resp.bytes, resp.length, MSG_DONTWAIT,
           (struct sockaddr *)clientAddr, sizeof(*clientAddr));
}

- (uint16_t)generateUpstreamTxIdLocked:(uint64_t)nowMs {
    for (int attempt = 0; attempt < 16; attempt++) {
        uint16_t cand = (uint16_t)(arc4random_uniform(65535) + 1);
        BOOL collision = NO;
        for (NSUInteger i = 0; i < kAGMaxPendingQueries; i++) {
            if (_pending[i].inUse && (nowMs - _pending[i].tsMs) <= kAGPendingTimeoutMs &&
                _pending[i].upTxId == cand) {
                collision = YES;
                break;
            }
        }
        if (!collision) return cand;
    }
    return (uint16_t)(arc4random_uniform(65535) + 1);
}

- (void)handleClientPacketLocked {
    if (_listenFd < 0) return;

    uint8_t buf[2048];
    struct sockaddr_in clientAddr;
    socklen_t clientLen = sizeof(clientAddr);
    ssize_t n = recvfrom(_listenFd, buf, sizeof(buf), MSG_DONTWAIT,
                         (struct sockaddr *)&clientAddr, &clientLen);
    if (n < 12) return;
    if ((buf[2] & 0x80) != 0) return; // Ignore responses

    NSString *qname = nil;
    uint16_t qtype = 0;
    size_t qEnd = 0;
    if (AGParseQuestion(buf, (size_t)n, &qname, &qtype, &qEnd)) {
        NSDictionary<NSString *, NSString *> *entry = _table[qname];
        if (entry) {
            _localHits++;
            [self sendLocalReplyForQuery:buf questionEnd:qEnd qtype:qtype entry:entry rcode:0 to:&clientAddr];
            return;
        }
        NSString *domSuffix = [@"." stringByAppendingString:_domain];
        if ([qname isEqualToString:_domain] || [qname hasSuffix:domSuffix]) {
            _nxdomainLocal++;
            [self sendLocalReplyForQuery:buf questionEnd:qEnd qtype:qtype entry:nil rcode:3 to:&clientAddr];
            return;
        }
    }

    // Forward to upstream DNS
    if (_upstreamFd < 0) return;
    uint64_t now = AGDnsNowMs();
    NSInteger slot = -1;
    NSInteger oldestSlot = 0;
    uint64_t oldestTs = UINT64_MAX;
    for (NSUInteger i = 0; i < kAGMaxPendingQueries; i++) {
        if (!_pending[i].inUse || (now - _pending[i].tsMs) > kAGPendingTimeoutMs) {
            slot = (NSInteger)i;
            break;
        }
        if (_pending[i].tsMs < oldestTs) {
            oldestTs = _pending[i].tsMs;
            oldestSlot = (NSInteger)i;
        }
    }
    if (slot < 0) slot = oldestSlot;

    uint16_t origTx = (uint16_t)((buf[0] << 8) | buf[1]);
    uint16_t upTx = [self generateUpstreamTxIdLocked:now];

    buf[0] = (uint8_t)(upTx >> 8);
    buf[1] = (uint8_t)(upTx & 0xFF);
    if (sendto(_upstreamFd, buf, (size_t)n, MSG_DONTWAIT,
               (struct sockaddr *)&_upstreamAddr, sizeof(_upstreamAddr)) > 0) {
        _pending[slot].inUse = YES;
        _pending[slot].upTxId = upTx;
        _pending[slot].origTxId = origTx;
        _pending[slot].clientAddr = clientAddr;
        _pending[slot].tsMs = now;
        _forwardedQueries++;
    }
}

- (void)handleUpstreamPacketLocked {
    if (_upstreamFd < 0 || _listenFd < 0) return;

    uint8_t buf[2048];
    struct sockaddr_in from;
    socklen_t fromLen = sizeof(from);
    ssize_t n = recvfrom(_upstreamFd, buf, sizeof(buf), MSG_DONTWAIT,
                         (struct sockaddr *)&from, &fromLen);
    if (n < 12) return;
    if (from.sin_family != AF_INET ||
        from.sin_addr.s_addr != _upstreamAddr.sin_addr.s_addr ||
        from.sin_port != _upstreamAddr.sin_port) {
        return;
    }

    uint16_t upTx = (uint16_t)((buf[0] << 8) | buf[1]);
    for (NSUInteger i = 0; i < kAGMaxPendingQueries; i++) {
        if (_pending[i].inUse && _pending[i].upTxId == upTx) {
            buf[0] = (uint8_t)(_pending[i].origTxId >> 8);
            buf[1] = (uint8_t)(_pending[i].origTxId & 0xFF);
            sendto(_listenFd, buf, (size_t)n, MSG_DONTWAIT,
                   (struct sockaddr *)&_pending[i].clientAddr, sizeof(_pending[i].clientAddr));
            _pending[i].inUse = NO;
            return;
        }
    }
}

@end
