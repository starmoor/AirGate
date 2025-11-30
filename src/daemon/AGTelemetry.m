#import "AGTelemetry.h"
#import "AGConfig.h"
#import "AGLog.h"
#import "AGNetworkMonitor.h"
#import "AGRouteCompat.h"
#import <arpa/inet.h>
#import <fcntl.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <notify.h>
#import <sys/ioctl.h>
#import <unistd.h>

@interface AGClientStat : NSObject
@property (nonatomic, assign) uint64_t rxBytes;      // Client download total (dst == client)
@property (nonatomic, assign) uint64_t txBytes;      // Client upload total (src == client)
@property (nonatomic, assign) uint64_t prevRxBytes;
@property (nonatomic, assign) uint64_t prevTxBytes;
@property (nonatomic, assign) uint64_t rxBps;        // Client download speed
@property (nonatomic, assign) uint64_t txBps;        // Client upload speed
@end

@implementation AGClientStat
@end

@implementation AGTelemetry {
    dispatch_queue_t _queue;
    dispatch_source_t _timer;
    uint64_t _intervalMs;
    BOOL _enabled;

    // Interface-level counters (bridge100 + uplink)
    uint64_t _lastBridgeRx;
    uint64_t _lastBridgeTx;
    uint64_t _lastUplinkRx;
    uint64_t _lastUplinkTx;
    NSString *_lastUplinkName;
    double _lastSampleTs;

    uint64_t _bridgeRxBps;     // Raw bridge100 RX (client upload)
    uint64_t _bridgeTxBps;     // Raw bridge100 TX (client download)
    uint64_t _uplinkRxBps;
    uint64_t _uplinkTxBps;
    uint64_t _sessionBridgeRx; // Raw bridge100 RX total (client upload)
    uint64_t _sessionBridgeTx; // Raw bridge100 TX total (client download)

    // Lightweight per-client BPF accounting on bridge100 (only open while telemetry + bridge100 active)
    int _bpfFd;
    uint8_t *_bpfBuf;
    u_int _bpfBufLen;
    uint32_t _bridgeIp;
    uint32_t _bridgeMask;
    NSDictionary *_cachedConfig;
    NSMutableDictionary<NSString *, AGClientStat *> *_clientStats;
    int _netChangeToken;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.telemetry", DISPATCH_QUEUE_SERIAL);
        _intervalMs = 2000;
        _bpfFd = -1;
        _bridgeIp = (172u << 24) | (20u << 16) | (10u << 8) | 1u;
        _bridgeMask = 0xFFFFFF00u;
        _netChangeToken = NOTIFY_TOKEN_INVALID;
        _clientStats = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)dealloc {
    if (_netChangeToken != NOTIFY_TOKEN_INVALID) {
        notify_cancel(_netChangeToken);
        _netChangeToken = NOTIFY_TOKEN_INVALID;
    }
    if (_timer) {
        dispatch_source_cancel(_timer);
        _timer = nil;
    }
    if (_bpfFd >= 0) {
        close(_bpfFd);
        _bpfFd = -1;
    }
    if (_bpfBuf) {
        free(_bpfBuf);
        _bpfBuf = NULL;
    }
}

- (BOOL)running {
    __block BOOL isRunning = NO;
    dispatch_sync(_queue, ^{
        isRunning = (self->_timer != nil);
    });
    return isRunning;
}

- (void)registerBridgeWatcherLocked {
    if (_netChangeToken != NOTIFY_TOKEN_INVALID) return;
    __weak typeof(self) weakSelf = self;
    notify_register_dispatch("com.apple.system.config.network_change", &_netChangeToken, _queue, ^(int token) {
        (void)token;
        [weakSelf syncTimerForBridgeLocked];
    });
}

- (void)unregisterBridgeWatcherLocked {
    if (_netChangeToken != NOTIFY_TOKEN_INVALID) {
        notify_cancel(_netChangeToken);
        _netChangeToken = NOTIFY_TOKEN_INVALID;
    }
}

- (void)syncTimerForBridgeLocked {
    if (!_enabled) {
        [self unregisterBridgeWatcherLocked];
        [self stopTimerLocked];
        return;
    }
    [self registerBridgeWatcherLocked];
    if (!_timer) {
        [self startTimerLocked];
    }
    if (if_nametoindex("bridge100") == 0) {
        [self closeBpfLocked];
        _bridgeRxBps = 0;
        _bridgeTxBps = 0;
    }
}

- (void)applyConfig:(NSDictionary *)config {
    NSDictionary *cfgCopy = [config copy];
    dispatch_async(_queue, ^{
        self->_cachedConfig = cfgCopy;
        BOOL en = [cfgCopy[@"enabled"] boolValue] && [cfgCopy[@"telemetry"][@"enabled"] boolValue];
        uint64_t iv = [cfgCopy[@"telemetry"][@"interval_ms"] unsignedLongLongValue];
        if (iv < 500) iv = 2000;
        if (iv > 30000) iv = 30000;

        BOOL intervalChanged = (iv != self->_intervalMs);
        self->_enabled = en;
        self->_intervalMs = iv;

        if (!en) {
            [self unregisterBridgeWatcherLocked];
            [self stopTimerLocked];
            return;
        }
        if (intervalChanged && self->_timer) {
            [self stopTimerLocked];
        }
        [self syncTimerForBridgeLocked];
    });
}

- (void)stop {
    dispatch_sync(_queue, ^{
        self->_enabled = NO;
        [self unregisterBridgeWatcherLocked];
        [self stopTimerLocked];
    });
}

- (void)closeBpfLocked {
    if (_bpfFd >= 0) {
        close(_bpfFd);
        _bpfFd = -1;
    }
    if (_bpfBuf) {
        free(_bpfBuf);
        _bpfBuf = NULL;
        _bpfBufLen = 0;
    }
}

- (void)openBpfIfNeededLocked {
    if (_bpfFd >= 0) return;
    if (if_nametoindex("bridge100") == 0) return;

    int fd = -1;
    for (int i = 0; i < 32; i++) {
        char dev[32];
        snprintf(dev, sizeof(dev), "/dev/bpf%d", i);
        fd = open(dev, O_RDONLY | O_NONBLOCK);
        if (fd >= 0) break;
    }
    if (fd < 0) return;

    u_int bufLen = 32768;
    (void)ioctl(fd, AG_BIOCSBLEN, &bufLen);
    if (ioctl(fd, AG_BIOCGBLEN, &bufLen) < 0 || bufLen == 0) bufLen = 32768;

    struct ifreq ifr;
    memset(&ifr, 0, sizeof(ifr));
    strlcpy(ifr.ifr_name, "bridge100", sizeof(ifr.ifr_name));
    if (ioctl(fd, AG_BIOCSETIF, &ifr) < 0) {
        close(fd);
        return;
    }

    // Immediate=1 ensures non-blocking read() drains available frames immediately on timer tick.
    u_int immediate = 1;
    (void)ioctl(fd, AG_BIOCIMMEDIATE, &immediate);

    uint8_t *buf = (uint8_t *)malloc(bufLen);
    if (!buf) {
        close(fd);
        return;
    }

    _bpfFd = fd;
    _bpfBufLen = bufLen;
    _bpfBuf = buf;
    AGLog(@"Per-client BPF accounting opened on bridge100 (buf=%u)", bufLen);
}

static BOOL AGReadBridgeIPv4Subnet(uint32_t *outIpHost, uint32_t *outMaskHost) {
    struct ifaddrs *ifaddr = NULL;
    if (getifaddrs(&ifaddr) != 0 || !ifaddr) return NO;
    BOOL found = NO;
    for (struct ifaddrs *ifa = ifaddr; ifa != NULL; ifa = ifa->ifa_next) {
        if (!ifa->ifa_name || !ifa->ifa_addr || !ifa->ifa_netmask) continue;
        if (ifa->ifa_addr->sa_family != AF_INET || ifa->ifa_netmask->sa_family != AF_INET) continue;
        if (strcmp(ifa->ifa_name, "bridge100") != 0) continue;
        uint32_t ip = ntohl(((struct sockaddr_in *)ifa->ifa_addr)->sin_addr.s_addr);
        uint32_t mask = ntohl(((struct sockaddr_in *)ifa->ifa_netmask)->sin_addr.s_addr);
        if (ip != 0 && mask != 0) {
            if (outIpHost) *outIpHost = ip;
            if (outMaskHost) *outMaskHost = mask;
            found = YES;
            break;
        }
    }
    freeifaddrs(ifaddr);
    return found;
}

- (void)drainPerClientBpfLockedWithDt:(double)dt {
    if (_bpfFd < 0 || !_bpfBuf) return;

    uint32_t gwIp = _bridgeIp;
    uint32_t mask = _bridgeMask;
    uint32_t net = gwIp & mask;
    uint32_t bcast = net | (~mask);

    // Drain up to 8 buffers per tick to keep CPU bounded
    for (int pass = 0; pass < 8; pass++) {
        ssize_t n = read(_bpfFd, _bpfBuf, _bpfBufLen);
        if (n < 0) {
            if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
                [self closeBpfLocked];
            }
            break;
        }
        if (n == 0) break;

        uint8_t *ptr = _bpfBuf;
        uint8_t *end = _bpfBuf + n;
        while ((size_t)(end - ptr) >= sizeof(struct ag_bpf_hdr)) {
            struct ag_bpf_hdr *bh = (struct ag_bpf_hdr *)ptr;
            size_t avail = (size_t)(end - ptr);
            if (bh->bh_hdrlen < sizeof(struct ag_bpf_hdr) ||
                bh->bh_hdrlen > avail ||
                bh->bh_caplen > avail - bh->bh_hdrlen) {
                break;
            }

            const uint8_t *pkt = ptr + bh->bh_hdrlen;
            uint32_t caplen = bh->bh_caplen;
            uint32_t datalen = bh->bh_datalen;

            // Ethernet (14B) + IPv4 (20B)
            if (caplen >= 34 && pkt[12] == 0x08 && pkt[13] == 0x00) {
                const uint8_t *ip = pkt + 14;
                if ((ip[0] >> 4) == 4) {
                    uint16_t ipLen = (uint16_t)((ip[2] << 8) | ip[3]);
                    uint64_t bytes = (ipLen > 0) ? ipLen : datalen;

                    uint32_t srcHost = ((uint32_t)ip[12] << 24) | ((uint32_t)ip[13] << 16) | ((uint32_t)ip[14] << 8) | (uint32_t)ip[15];
                    uint32_t dstHost = ((uint32_t)ip[16] << 24) | ((uint32_t)ip[17] << 16) | ((uint32_t)ip[18] << 8) | (uint32_t)ip[19];

                    if ((srcHost & mask) == net && srcHost != gwIp && srcHost != net && srcHost != bcast) {
                        char ipStrBuf[INET_ADDRSTRLEN] = {0};
                        if (inet_ntop(AF_INET, ip + 12, ipStrBuf, sizeof(ipStrBuf))) {
                            NSString *srcIp = [NSString stringWithUTF8String:ipStrBuf];
                            AGClientStat *st = _clientStats[srcIp];
                            if (!st) { st = [[AGClientStat alloc] init]; _clientStats[srcIp] = st; }
                            st.txBytes += bytes; // client upload
                        }
                    }
                    if ((dstHost & mask) == net && dstHost != gwIp && dstHost != net && dstHost != bcast) {
                        char ipStrBuf[INET_ADDRSTRLEN] = {0};
                        if (inet_ntop(AF_INET, ip + 16, ipStrBuf, sizeof(ipStrBuf))) {
                            NSString *dstIp = [NSString stringWithUTF8String:ipStrBuf];
                            AGClientStat *st = _clientStats[dstIp];
                            if (!st) { st = [[AGClientStat alloc] init]; _clientStats[dstIp] = st; }
                            st.rxBytes += bytes; // client download
                        }
                    }
                }
            }

            size_t step = AG_BPF_WORDALIGN((size_t)bh->bh_hdrlen + (size_t)bh->bh_caplen);
            if (step == 0 || step > avail) break;
            ptr += step;
        }
    }

    if (dt > 0.1) {
        for (AGClientStat *st in _clientStats.allValues) {
            uint64_t dRx = (st.rxBytes >= st.prevRxBytes) ? (st.rxBytes - st.prevRxBytes) : 0;
            uint64_t dTx = (st.txBytes >= st.prevTxBytes) ? (st.txBytes - st.prevTxBytes) : 0;
            st.rxBps = (uint64_t)((double)dRx / dt);
            st.txBps = (uint64_t)((double)dTx / dt);
            st.prevRxBytes = st.rxBytes;
            st.prevTxBytes = st.txBytes;
        }
    }
}

- (void)stopTimerLocked {
    if (_timer) {
        dispatch_source_cancel(_timer);
        _timer = nil;
        _bridgeRxBps = 0;
        _bridgeTxBps = 0;
        _uplinkRxBps = 0;
        _uplinkTxBps = 0;
        _lastSampleTs = 0;
        [self closeBpfLocked];
        for (AGClientStat *st in _clientStats.allValues) {
            st.rxBps = 0;
            st.txBps = 0;
        }
        AGLog(@"Telemetry sampler stopped");
    }
}

- (void)startTimerLocked {
    [self stopTimerLocked];
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_timer(_timer,
                              dispatch_time(DISPATCH_TIME_NOW, 0),
                              _intervalMs * NSEC_PER_MSEC,
                              250 * NSEC_PER_MSEC);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(_timer, ^{
        [weakSelf sampleCountersLocked];
    });
    dispatch_resume(_timer);
    AGLog(@"Telemetry sampler started (interval=%llums)", _intervalMs);
}

static BOOL AGReadInterfaceBytes(const char *ifname, uint64_t *rxOut, uint64_t *txOut) {
    struct ifaddrs *ifaddr = NULL;
    if (getifaddrs(&ifaddr) != 0 || !ifaddr) return NO;
    BOOL found = NO;
    for (struct ifaddrs *ifa = ifaddr; ifa != NULL; ifa = ifa->ifa_next) {
        if (!ifa->ifa_name || !ifa->ifa_addr || ifa->ifa_addr->sa_family != AF_LINK) continue;
        if (strcmp(ifa->ifa_name, ifname) == 0 && ifa->ifa_data) {
            struct if_data *ifd = (struct if_data *)ifa->ifa_data;
            *rxOut = ifd->ifi_ibytes;
            *txOut = ifd->ifi_obytes;
            found = YES;
            break;
        }
    }
    freeifaddrs(ifaddr);
    return found;
}

- (void)sampleCountersLocked {
    BOOL bridgePresent = (if_nametoindex("bridge100") != 0);
    if (bridgePresent) {
        uint32_t bIp = 0, bMask = 0;
        if (AGReadBridgeIPv4Subnet(&bIp, &bMask)) {
            _bridgeIp = bIp;
            _bridgeMask = bMask;
        }
        [self openBpfIfNeededLocked];
    } else {
        [self closeBpfLocked];
        _bridgeRxBps = 0;
        _bridgeTxBps = 0;
        _lastBridgeRx = 0;
        _lastBridgeTx = 0;
    }

    uint64_t bRx = 0, bTx = 0;
    BOOL hasBridge = bridgePresent && AGReadInterfaceBytes("bridge100", &bRx, &bTx);

    NSDictionary *cfg = _cachedConfig ?: AGConfigLoad();
    NSString *uplink = AGResolveUplinkInterface(cfg) ?: @"pdp_ip0";
    BOOL uplinkChanged = (_lastUplinkName == nil || ![_lastUplinkName isEqualToString:uplink]);
    uint64_t uRx = 0, uTx = 0;
    BOOL hasUplink = AGReadInterfaceBytes(uplink.UTF8String, &uRx, &uTx);

    double now = CFAbsoluteTimeGetCurrent();
    double dt = (_lastSampleTs > 0 && now > _lastSampleTs) ? (now - _lastSampleTs) : 0.0;
    if (dt > 0.0) {
        if (hasBridge && _lastBridgeRx > 0 && bRx >= _lastBridgeRx && bTx >= _lastBridgeTx) {
            uint64_t dRx = bRx - _lastBridgeRx;
            uint64_t dTx = bTx - _lastBridgeTx;
            _bridgeRxBps = (uint64_t)((double)dRx / dt);
            _bridgeTxBps = (uint64_t)((double)dTx / dt);
            _sessionBridgeRx += dRx;
            _sessionBridgeTx += dTx;
        }
        if (hasUplink && !uplinkChanged && uRx >= _lastUplinkRx && uTx >= _lastUplinkTx) {
            _uplinkRxBps = (uint64_t)((double)(uRx - _lastUplinkRx) / dt);
            _uplinkTxBps = (uint64_t)((double)(uTx - _lastUplinkTx) / dt);
        } else {
            _uplinkRxBps = 0;
            _uplinkTxBps = 0;
        }
    }

    if (bridgePresent) {
        [self drainPerClientBpfLockedWithDt:dt];
    }

    if (hasBridge) {
        _lastBridgeRx = bRx;
        _lastBridgeTx = bTx;
    }
    if (hasUplink) {
        _lastUplinkRx = uRx;
        _lastUplinkTx = uTx;
        _lastUplinkName = [uplink copy];
    }
    _lastSampleTs = now;
}

+ (NSDictionary<NSString *, NSDictionary *> *)parseDhcpLeases {
    NSString *path = @"/var/db/dhcpd_leases";
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        path = @"/rootfs/var/db/dhcpd_leases";
    }
    NSString *content = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    if (!content) return @{};

    NSMutableDictionary<NSString *, NSDictionary *> *byIp = [NSMutableDictionary dictionary];
    NSMutableDictionary *cur = nil;

    for (NSString *rawLine in [content componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *line = [rawLine stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([line isEqualToString:@"{"]) {
            cur = [NSMutableDictionary dictionary];
        } else if ([line isEqualToString:@"}"]) {
            if (cur[@"ip_address"]) {
                byIp[cur[@"ip_address"]] = [cur copy];
            }
            cur = nil;
        } else if (cur && [line containsString:@"="]) {
            NSRange eq = [line rangeOfString:@"="];
            NSString *k = [line substringToIndex:eq.location];
            NSString *v = [line substringFromIndex:eq.location + 1];
            cur[k] = v;
        }
    }
    return byIp;
}

static BOOL AGIsLocallyAdministeredMac(NSString *mac) {
    if (mac.length < 2) return NO;
    unsigned int firstByte = 0;
    if (sscanf(mac.UTF8String, "%2x", &firstByte) != 1) return NO;
    return (firstByte & 0x02) != 0;
}

static NSString *AGLookupMacVendor(NSString *mac) {
    if (mac.length < 8) return @"";
    if (AGIsLocallyAdministeredMac(mac)) return @"Private MAC";
    NSString *oui = [[mac substringToIndex:8] lowercaseString];
    static NSDictionary<NSString *, NSString *> *table = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        table = @{
            // Apple
            @"00:03:93": @"Apple", @"00:1c:b3": @"Apple", @"00:25:00": @"Apple",
            @"04:0c:ce": @"Apple", @"10:dd:b1": @"Apple", @"14:10:9f": @"Apple",
            @"28:cf:e9": @"Apple", @"3c:15:c2": @"Apple", @"40:a6:d9": @"Apple",
            @"5c:f9:38": @"Apple", @"60:03:08": @"Apple", @"70:56:81": @"Apple",
            @"78:31:c1": @"Apple", @"80:e6:50": @"Apple", @"8c:85:90": @"Apple",
            @"98:01:a7": @"Apple", @"a4:83:e7": @"Apple", @"ac:bc:32": @"Apple",
            @"b8:e8:56": @"Apple", @"c8:2a:14": @"Apple", @"d0:81:7a": @"Apple",
            @"dc:a9:04": @"Apple", @"e0:ac:cb": @"Apple", @"f0:18:98": @"Apple",
            // Xiaomi
            @"0c:1d:af": @"Xiaomi", @"14:f6:5a": @"Xiaomi", @"28:6c:07": @"Xiaomi",
            @"34:80:b3": @"Xiaomi", @"50:64:2b": @"Xiaomi", @"64:09:80": @"Xiaomi",
            @"74:23:44": @"Xiaomi", @"78:11:dc": @"Xiaomi", @"8c:be:be": @"Xiaomi",
            @"98:fa:e3": @"Xiaomi", @"c4:0b:cb": @"Xiaomi", @"f8:a4:5f": @"Xiaomi",
            // Huawei
            @"00:e0:fc": @"Huawei", @"24:09:95": @"Huawei", @"48:46:fb": @"Huawei",
            @"70:8c:b6": @"Huawei", @"88:ce:fa": @"Huawei", @"c8:d1:5e": @"Huawei",
            // Samsung
            @"00:12:47": @"Samsung", @"34:23:ba": @"Samsung", @"50:01:bb": @"Samsung",
            @"78:47:1d": @"Samsung", @"94:35:0a": @"Samsung", @"cc:07:ab": @"Samsung",
            // Intel / PC
            @"00:1b:21": @"Intel", @"3c:a9:f4": @"Intel", @"48:51:b7": @"Intel",
            @"80:86:f2": @"Intel", @"a4:4c:c8": @"Dell", @"54:ee:75": @"Lenovo",
            @"00:e0:4c": @"Realtek", @"52:54:00": @"QEMU/KVM",
            // SBC / IoT / Console
            @"b8:27:eb": @"Raspberry Pi", @"dc:a6:32": @"Raspberry Pi", @"e4:5f:01": @"Raspberry Pi",
            @"24:0a:c4": @"Espressif", @"30:ae:a4": @"Espressif",
            @"00:1d:bc": @"Nintendo", @"7c:bb:8a": @"Nintendo", @"00:24:8d": @"Sony"
        };
    });
    return table[oui] ?: @"";
}

- (NSArray<NSDictionary *> *)clientsWithConfig:(NSDictionary *)config {
    NSArray<NSDictionary *> *arpClients = AGListBridgeClients();
    NSDictionary<NSString *, NSDictionary *> *leases = [AGTelemetry parseDhcpLeases];
    NSArray<NSString *> *blocked = config[@"firewall"][@"blocked_ips"] ?: @[];
    NSSet<NSString *> *blockedSet = [NSSet setWithArray:blocked];
    NSDictionary *aliases = [config[@"clients"][@"aliases"] isKindOfClass:[NSDictionary class]]
                            ? config[@"clients"][@"aliases"] : @{};

    __block NSDictionary<NSString *, NSDictionary *> *statsCopy = nil;
    dispatch_sync(_queue, ^{
        NSMutableDictionary *m = [NSMutableDictionary dictionaryWithCapacity:self->_clientStats.count];
        for (NSString *ip in self->_clientStats) {
            AGClientStat *st = self->_clientStats[ip];
            m[ip] = @{
                @"rx_bps": @(st.rxBps),
                @"tx_bps": @(st.txBps),
                @"rx_bytes": @(st.rxBytes),
                @"tx_bytes": @(st.txBytes)
            };
        }
        statsCopy = m;
    });

    NSMutableArray<NSDictionary *> *out = [NSMutableArray arrayWithCapacity:arpClients.count];
    for (NSDictionary *c in arpClients) {
        NSString *ip = c[@"ip"] ?: @"";
        NSString *mac = [c[@"mac"] lowercaseString] ?: @"";
        NSDictionary *lease = leases[ip];
        NSString *hostname = lease[@"name"] ?: @"";
        NSString *alias = [aliases[mac] isKindOfClass:[NSString class]] ? aliases[mac] : @"";
        NSString *leaseHex = lease[@"lease"] ?: @"";
        unsigned long long leaseEpoch = 0;
        if ([leaseHex hasPrefix:@"0x"]) {
            sscanf(leaseHex.UTF8String, "0x%llx", &leaseEpoch);
        }
        NSDictionary *st = statsCopy[ip];
        [out addObject:@{
            @"ip": ip,
            @"mac": mac,
            @"hostname": hostname,
            @"alias": alias,
            @"vendor": AGLookupMacVendor(mac),
            @"locally_administered": @(AGIsLocallyAdministeredMac(mac)),
            @"interface": c[@"interface"] ?: @"bridge100",
            @"blocked": @([blockedSet containsObject:ip]),
            @"lease_expiry": @(leaseEpoch),
            @"rx_bps": st[@"rx_bps"] ?: @0,
            @"tx_bps": st[@"tx_bps"] ?: @0,
            @"rx_bytes": st[@"rx_bytes"] ?: @0,
            @"tx_bytes": st[@"tx_bytes"] ?: @0
        }];
    }
    return out;
}

- (NSDictionary *)trafficSnapshot {
    __block NSDictionary *snap = nil;
    dispatch_sync(_queue, ^{
        // On bridge100: TX (outbound to clients) = client download, RX (inbound from clients) = client upload.
        snap = @{
            @"enabled": @(self->_enabled),
            @"running": @(self->_timer != nil),
            @"client_down_bps": @(self->_bridgeTxBps),
            @"client_up_bps": @(self->_bridgeRxBps),
            @"session_down_bytes": @(self->_sessionBridgeTx),
            @"session_up_bytes": @(self->_sessionBridgeRx),
            @"bridge_rx_bps": @(self->_bridgeRxBps),
            @"bridge_tx_bps": @(self->_bridgeTxBps),
            @"uplink_rx_bps": @(self->_uplinkRxBps),
            @"uplink_tx_bps": @(self->_uplinkTxBps),
            @"session_rx_bytes": @(self->_sessionBridgeRx),
            @"session_tx_bytes": @(self->_sessionBridgeTx)
        };
    });
    return snap;
}

@end
