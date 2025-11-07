#import "AGTelemetry.h"
#import "AGConfig.h"
#import "AGLog.h"
#import "AGNetworkMonitor.h"
#import <ifaddrs.h>
#import <net/if.h>
#import <roothide.h>

@implementation AGTelemetry {
    dispatch_queue_t _queue;
    dispatch_source_t _timer;
    uint64_t _intervalMs;
    BOOL _enabled;

    uint64_t _lastBridgeRx;
    uint64_t _lastBridgeTx;
    uint64_t _lastUplinkRx;
    uint64_t _lastUplinkTx;
    double _lastSampleTs;

    uint64_t _bridgeRxBps;
    uint64_t _bridgeTxBps;
    uint64_t _uplinkRxBps;
    uint64_t _uplinkTxBps;
    uint64_t _sessionBridgeRx;
    uint64_t _sessionBridgeTx;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.telemetry", DISPATCH_QUEUE_SERIAL);
        _intervalMs = 2000;
    }
    return self;
}

- (BOOL)running {
    return _timer != nil;
}

- (void)applyConfig:(NSDictionary *)config {
    dispatch_async(_queue, ^{
        BOOL en = [config[@"enabled"] boolValue] && [config[@"telemetry"][@"enabled"] boolValue];
        uint64_t iv = [config[@"telemetry"][@"interval_ms"] unsignedLongLongValue];
        if (iv < 500) iv = 2000;
        if (iv > 30000) iv = 30000;

        self->_enabled = en;
        self->_intervalMs = iv;

        if (!en) {
            [self stopTimerLocked];
            return;
        }
        [self startTimerLocked];
    });
}

- (void)stop {
    dispatch_sync(_queue, ^{
        self->_enabled = NO;
        [self stopTimerLocked];
    });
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
    // Low-power guard: if bridge100 does not exist, skip work immediately.
    if (if_nametoindex("bridge100") == 0) {
        _bridgeRxBps = 0;
        _bridgeTxBps = 0;
        _lastSampleTs = 0;
        return;
    }

    uint64_t bRx = 0, bTx = 0;
    BOOL hasBridge = AGReadInterfaceBytes("bridge100", &bRx, &bTx);

    NSDictionary *cfg = AGConfigLoad();
    NSString *uplink = AGResolveUplinkInterface(cfg) ?: @"pdp_ip0";
    uint64_t uRx = 0, uTx = 0;
    BOOL hasUplink = AGReadInterfaceBytes(uplink.UTF8String, &uRx, &uTx);

    double now = CFAbsoluteTimeGetCurrent();
    if (_lastSampleTs > 0 && now > _lastSampleTs) {
        double dt = now - _lastSampleTs;
        if (hasBridge && bRx >= _lastBridgeRx && bTx >= _lastBridgeTx) {
            uint64_t dRx = bRx - _lastBridgeRx;
            uint64_t dTx = bTx - _lastBridgeTx;
            _bridgeRxBps = (uint64_t)((double)dRx / dt);
            _bridgeTxBps = (uint64_t)((double)dTx / dt);
            _sessionBridgeRx += dRx;
            _sessionBridgeTx += dTx;
        }
        if (hasUplink && uRx >= _lastUplinkRx && uTx >= _lastUplinkTx) {
            _uplinkRxBps = (uint64_t)((double)(uRx - _lastUplinkRx) / dt);
            _uplinkTxBps = (uint64_t)((double)(uTx - _lastUplinkTx) / dt);
        }
    }

    if (hasBridge) {
        _lastBridgeRx = bRx;
        _lastBridgeTx = bTx;
    }
    if (hasUplink) {
        _lastUplinkRx = uRx;
        _lastUplinkTx = uTx;
    }
    _lastSampleTs = now;
}

+ (NSDictionary<NSString *, NSDictionary *> *)parseDhcpLeases {
    // On iOS, bootpd writes leases to /var/db/dhcpd_leases on real rootfs.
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

- (NSArray<NSDictionary *> *)clientsWithConfig:(NSDictionary *)config {
    NSArray<NSDictionary *> *arpClients = AGListBridgeClients();
    NSDictionary<NSString *, NSDictionary *> *leases = [AGTelemetry parseDhcpLeases];
    NSArray<NSString *> *blocked = config[@"firewall"][@"blocked_ips"] ?: @[];
    NSSet<NSString *> *blockedSet = [NSSet setWithArray:blocked];

    NSMutableArray<NSDictionary *> *out = [NSMutableArray arrayWithCapacity:arpClients.count];
    for (NSDictionary *c in arpClients) {
        NSString *ip = c[@"ip"] ?: @"";
        NSDictionary *lease = leases[ip];
        NSString *hostname = lease[@"name"] ?: @"";
        [out addObject:@{
            @"ip": ip,
            @"mac": c[@"mac"] ?: @"",
            @"hostname": hostname,
            @"interface": c[@"interface"] ?: @"bridge100",
            @"blocked": @([blockedSet containsObject:ip])
        }];
    }
    return out;
}

- (NSDictionary *)trafficSnapshot {
    __block NSDictionary *snap = nil;
    dispatch_sync(_queue, ^{
        snap = @{
            @"enabled": @(self->_enabled),
            @"running": @(self->_timer != nil),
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
