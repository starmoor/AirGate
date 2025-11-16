#import "AGDnsSnooper.h"
#import "AGLog.h"
#import "AGRouteCompat.h"
#import <arpa/inet.h>
#import <fcntl.h>
#import <net/if.h>
#import <sys/ioctl.h>
#import <unistd.h>

static const NSUInteger kAGMaxDnsLogs = 200;

@implementation AGDnsSnooper {
    dispatch_queue_t _queue;
    dispatch_source_t _readSource;
    dispatch_source_t _timeoutTimer;
    int _bpfFd;
    uint8_t *_buf;
    u_int _bufLen;
    NSString *_interface;
    time_t _startTime;
    uint64_t _totalQueries;
    NSMutableArray<NSDictionary *> *_logs;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.dnssnoop", DISPATCH_QUEUE_SERIAL);
        _bpfFd = -1;
        _logs = [NSMutableArray array];
    }
    return self;
}

- (BOOL)active {
    return _bpfFd >= 0;
}

- (NSDictionary *)status {
    __block NSDictionary *st = nil;
    dispatch_sync(_queue, ^{
        st = @{
            @"active": @(self->_bpfFd >= 0),
            @"interface": self->_interface ?: @"",
            @"total_queries": @(self->_totalQueries),
            @"buffered": @(self->_logs.count),
            @"elapsed_sec": self->_bpfFd >= 0 ? @(time(NULL) - self->_startTime) : @0
        };
    });
    return st;
}

- (NSArray<NSDictionary *> *)recentLogs:(NSUInteger)limit {
    __block NSArray *res = nil;
    dispatch_sync(_queue, ^{
        if (limit == 0 || limit >= self->_logs.count) {
            res = [self->_logs copy];
        } else {
            res = [self->_logs subarrayWithRange:NSMakeRange(self->_logs.count - limit, limit)];
        }
    });
    return res ?: @[];
}

- (void)clearLogs {
    dispatch_sync(_queue, ^{
        [self->_logs removeAllObjects];
    });
}

- (BOOL)startOnInterface:(NSString *)ifname timeoutSec:(NSUInteger)timeoutSec error:(NSError **)error {
    __block BOOL ok = NO;
    __block NSError *localErr = nil;

    dispatch_sync(_queue, ^{
        if (self->_bpfFd >= 0) {
            [self stopLocked];
        }

        NSString *iface = (ifname.length > 0) ? ifname : @"bridge100";
        if (if_nametoindex(iface.UTF8String) == 0) {
            localErr = [NSError errorWithDomain:@"AirGateDnsSnoop" code:-32001
                                       userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Interface not found: %@", iface] }];
            return;
        }

        int fd = -1;
        for (int i = 0; i < 32; i++) {
            char dev[32];
            snprintf(dev, sizeof(dev), "/dev/bpf%d", i);
            fd = open(dev, O_RDONLY | O_NONBLOCK);
            if (fd >= 0) break;
        }
        if (fd < 0) {
            localErr = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno
                                       userInfo:@{ NSLocalizedDescriptionKey: @"No available /dev/bpf device" }];
            return;
        }

        u_int bufLen = 32768;
        (void)ioctl(fd, AG_BIOCSBLEN, &bufLen);
        if (ioctl(fd, AG_BIOCGBLEN, &bufLen) < 0 || bufLen == 0) bufLen = 32768;

        struct ifreq ifr;
        memset(&ifr, 0, sizeof(ifr));
        strlcpy(ifr.ifr_name, iface.UTF8String, sizeof(ifr.ifr_name));
        if (ioctl(fd, AG_BIOCSETIF, &ifr) < 0) {
            int e = errno;
            close(fd);
            localErr = [NSError errorWithDomain:NSPOSIXErrorDomain code:e
                                       userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"BIOCSETIF(%@) failed: %s", iface, strerror(e)] }];
            return;
        }

        u_int immediate = 1;
        (void)ioctl(fd, AG_BIOCIMMEDIATE, &immediate);

        self->_bpfFd = fd;
        self->_bufLen = bufLen;
        self->_buf = (uint8_t *)malloc(bufLen);
        self->_interface = [iface copy];
        self->_startTime = time(NULL);
        self->_totalQueries = 0;

        __weak typeof(self) weakSelf = self;
        self->_readSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, self->_queue);
        dispatch_source_set_event_handler(self->_readSource, ^{
            [weakSelf drainBpfLocked];
        });
        dispatch_resume(self->_readSource);

        NSUInteger limitSec = (timeoutSec > 0 && timeoutSec <= 1800) ? timeoutSec : 300;
        self->_timeoutTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self->_queue);
        dispatch_source_set_timer(self->_timeoutTimer,
                                  dispatch_time(DISPATCH_TIME_NOW, (int64_t)(limitSec * NSEC_PER_SEC)),
                                  DISPATCH_TIME_FOREVER,
                                  NSEC_PER_SEC);
        dispatch_source_set_event_handler(self->_timeoutTimer, ^{
            AGLog(@"DNS snooper auto-stopped after %lus timeout", (unsigned long)limitSec);
            [weakSelf stopLocked];
        });
        dispatch_resume(self->_timeoutTimer);

        AGLog(@"DNS snooper started on %@ (timeout=%lus)", iface, (unsigned long)limitSec);
        ok = YES;
    });

    if (!ok && error) *error = localErr;
    return ok;
}

static NSString *AGDnsQTypeName(uint16_t qtype) {
    switch (qtype) {
        case 1:  return @"A";
        case 2:  return @"NS";
        case 5:  return @"CNAME";
        case 12: return @"PTR";
        case 15: return @"MX";
        case 16: return @"TXT";
        case 28: return @"AAAA";
        case 33: return @"SRV";
        case 64: return @"SVCB";
        case 65: return @"HTTPS";
        default: return [NSString stringWithFormat:@"TYPE%u", qtype];
    }
}

- (void)drainBpfLocked {
    if (_bpfFd < 0 || !_buf) return;
    ssize_t n = read(_bpfFd, _buf, _bufLen);
    if (n <= 0) return;

    uint8_t *ptr = _buf;
    uint8_t *end = _buf + n;
    while (ptr + sizeof(struct ag_bpf_hdr) <= end) {
        struct ag_bpf_hdr *bh = (struct ag_bpf_hdr *)ptr;
        if (bh->bh_hdrlen == 0 || ptr + bh->bh_hdrlen + bh->bh_caplen > end) break;

        const uint8_t *pkt = ptr + bh->bh_hdrlen;
        uint32_t caplen = bh->bh_caplen;

        // Ethernet (14B) + IPv4 (20B+) + UDP (8B) + DNS Header (12B)
        if (caplen >= 54 && pkt[12] == 0x08 && pkt[13] == 0x00) {
            const uint8_t *ip = pkt + 14;
            uint8_t ihl = (ip[0] & 0x0F) * 4;
            uint8_t proto = ip[9];
            if (proto == 17 && ihl >= 20 && 14 + ihl + 8 + 12 <= caplen) {
                const uint8_t *udp = ip + ihl;
                uint16_t dstPort = ((uint16_t)udp[2] << 8) | udp[3];
                if (dstPort == 53) {
                    const uint8_t *dns = udp + 8;
                    uint32_t dnsLen = caplen - (14 + ihl + 8);
                    // QR bit == 0 means Query, QDCOUNT >= 1
                    uint16_t flags = ((uint16_t)dns[2] << 8) | dns[3];
                    uint16_t qdcount = ((uint16_t)dns[4] << 8) | dns[5];
                    if ((flags & 0x8000) == 0 && qdcount >= 1) {
                        NSMutableString *qname = [NSMutableString string];
                        uint32_t pos = 12;
                        while (pos < dnsLen) {
                            uint8_t labLen = dns[pos++];
                            if (labLen == 0) break;
                            if (labLen > 63 || pos + labLen > dnsLen) {
                                qname = nil;
                                break;
                            }
                            if (qname.length > 0) [qname appendString:@"."];
                            NSString *seg = [[NSString alloc] initWithBytes:dns + pos length:labLen encoding:NSASCIIStringEncoding];
                            if (!seg) { qname = nil; break; }
                            [qname appendString:seg];
                            pos += labLen;
                        }
                        if (qname.length > 0 && pos + 4 <= dnsLen) {
                            uint16_t qtype = ((uint16_t)dns[pos] << 8) | dns[pos + 1];
                            char srcBuf[INET_ADDRSTRLEN] = {0};
                            inet_ntop(AF_INET, ip + 12, srcBuf, sizeof(srcBuf));
                            NSDictionary *entry = @{
                                @"ts": @((long long)bh->bh_tstamp.tv_sec),
                                @"client_ip": [NSString stringWithUTF8String:srcBuf],
                                @"domain": qname,
                                @"qtype": AGDnsQTypeName(qtype)
                            };
                            _totalQueries++;
                            [_logs addObject:entry];
                            if (_logs.count > kAGMaxDnsLogs) {
                                [_logs removeObjectAtIndex:0];
                            }
                            AGDnsSnoopEventBlock cb = self.onQuery;
                            if (cb) cb(entry);
                        }
                    }
                }
            }
        }
        ptr += AG_BPF_WORDALIGN(bh->bh_hdrlen + bh->bh_caplen);
    }
}

- (void)stopLocked {
    if (_timeoutTimer) {
        dispatch_source_cancel(_timeoutTimer);
        _timeoutTimer = nil;
    }
    if (_readSource) {
        dispatch_source_cancel(_readSource);
        _readSource = nil;
    }
    if (_bpfFd >= 0) {
        close(_bpfFd);
        _bpfFd = -1;
    }
    if (_buf) {
        free(_buf);
        _buf = nil;
    }
}

- (NSDictionary *)stop {
    __block NSDictionary *st = nil;
    dispatch_sync(_queue, ^{
        [self stopLocked];
        st = @{
            @"active": @NO,
            @"interface": self->_interface ?: @"",
            @"total_queries": @(self->_totalQueries),
            @"buffered": @(self->_logs.count)
        };
    });
    return st;
}

@end
