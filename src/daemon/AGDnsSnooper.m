#import "AGDnsSnooper.h"
#import "AGLog.h"
#import "AGRouteCompat.h"
#import <arpa/inet.h>
#import <fcntl.h>
#import <net/if.h>
#import <sys/ioctl.h>
#import <unistd.h>

static const NSUInteger kAGMaxDnsLogs = 200;
static const u_int kAGDltNull = 0;
static const u_int kAGDltRaw = 12;

@implementation AGDnsSnooper {
    dispatch_queue_t _queue;
    dispatch_source_t _readSource;
    dispatch_source_t _timeoutTimer;
    int _bpfFd;
    uint8_t *_buf;
    u_int _bufLen;
    u_int _dlt;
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
        _dlt = AG_DLT_EN10MB;
        _logs = [NSMutableArray array];
    }
    return self;
}

- (void)dealloc {
    if (_timeoutTimer) {
        dispatch_source_cancel(_timeoutTimer);
        _timeoutTimer = nil;
    }
    if (_readSource) {
        dispatch_source_cancel(_readSource);
        _readSource = nil;
        _bpfFd = -1;
    } else if (_bpfFd >= 0) {
        close(_bpfFd);
        _bpfFd = -1;
    }
    if (_buf) {
        free(_buf);
        _buf = NULL;
    }
}

- (BOOL)active {
    __block BOOL isActive = NO;
    dispatch_sync(_queue, ^{
        isActive = (self->_bpfFd >= 0);
    });
    return isActive;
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

        u_int dlt = AG_DLT_EN10MB;
        if (ioctl(fd, AG_BIOCGDLT, &dlt) < 0) {
            dlt = AG_DLT_EN10MB;
        }

        uint8_t *buf = (uint8_t *)malloc(bufLen);
        if (!buf) {
            close(fd);
            localErr = [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOMEM
                                       userInfo:@{ NSLocalizedDescriptionKey: @"Failed to allocate BPF buffer" }];
            return;
        }

        self->_bpfFd = fd;
        self->_bufLen = bufLen;
        self->_buf = buf;
        self->_dlt = dlt;
        self->_interface = [iface copy];
        self->_startTime = time(NULL);
        self->_totalQueries = 0;

        __weak typeof(self) weakSelf = self;
        int bpfFd = fd;
        self->_readSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)bpfFd, 0, self->_queue);
        dispatch_source_set_event_handler(self->_readSource, ^{
            [weakSelf drainBpfLocked];
        });
        dispatch_source_set_cancel_handler(self->_readSource, ^{
            if (bpfFd >= 0) close(bpfFd);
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
    if (n < 0) {
        if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
            AGLog(@"DNS snooper BPF read error on %@: %s", _interface, strerror(errno));
            [self stopLocked];
        }
        return;
    }
    if (n == 0) return;

    uint8_t *ptr = _buf;
    uint8_t *end = _buf + n;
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

        const uint8_t *ip = NULL;
        uint32_t ipLen = 0;
        int ipVer = 0;

        if (_dlt == AG_DLT_EN10MB && caplen >= 14) {
            uint16_t ethType = ((uint16_t)pkt[12] << 8) | pkt[13];
            if (ethType == 0x0800) {
                ip = pkt + 14;
                ipLen = caplen - 14;
                ipVer = 4;
            } else if (ethType == 0x86DD) {
                ip = pkt + 14;
                ipLen = caplen - 14;
                ipVer = 6;
            }
        } else if (_dlt == kAGDltNull && caplen >= 4) {
            uint32_t fam = 0;
            memcpy(&fam, pkt, 4);
            if (fam == AF_INET) {
                ip = pkt + 4;
                ipLen = caplen - 4;
                ipVer = 4;
            } else if (fam == AF_INET6) {
                ip = pkt + 4;
                ipLen = caplen - 4;
                ipVer = 6;
            }
        } else if (_dlt == kAGDltRaw && caplen >= 20) {
            uint8_t v = pkt[0] >> 4;
            if (v == 4 || v == 6) {
                ip = pkt;
                ipLen = caplen;
                ipVer = v;
            }
        }

        const uint8_t *udp = NULL;
        uint32_t udpLen = 0;
        char srcBuf[INET6_ADDRSTRLEN] = {0};

        if (ipVer == 4 && ipLen >= 20) {
            uint8_t ihl = (ip[0] & 0x0F) * 4;
            if (ip[9] == 17 && ihl >= 20 && ihl + 8 + 12 <= ipLen) {
                udp = ip + ihl;
                udpLen = ipLen - ihl;
                inet_ntop(AF_INET, ip + 12, srcBuf, sizeof(srcBuf));
            }
        } else if (ipVer == 6 && ipLen >= 40) {
            if (ip[6] == 17 && 40 + 8 + 12 <= ipLen) {
                udp = ip + 40;
                udpLen = ipLen - 40;
                inet_ntop(AF_INET6, ip + 8, srcBuf, sizeof(srcBuf));
            }
        }

        if (udp && udpLen >= 20) {
            uint16_t dstPort = ((uint16_t)udp[2] << 8) | udp[3];
            if (dstPort == 53) {
                const uint8_t *dns = udp + 8;
                uint32_t dnsLen = udpLen - 8;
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
                        AGDnsSnoopEventBlock cb = [self.onQuery copy];
                        if (cb) {
                            dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
                                cb(entry);
                            });
                        }
                    }
                }
            }
        }

        size_t step = AG_BPF_WORDALIGN((size_t)bh->bh_hdrlen + (size_t)bh->bh_caplen);
        if (step == 0 || step > avail) break;
        ptr += step;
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
        _bpfFd = -1;
    } else if (_bpfFd >= 0) {
        close(_bpfFd);
        _bpfFd = -1;
    }
    if (_buf) {
        free(_buf);
        _buf = NULL;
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
