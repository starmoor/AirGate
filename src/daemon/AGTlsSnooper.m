#import "AGTlsSnooper.h"
#import "AGLog.h"
#import "AGRouteCompat.h"
#import <arpa/inet.h>
#import <fcntl.h>
#import <net/if.h>
#import <sys/ioctl.h>
#import <unistd.h>

static const NSUInteger kAGMaxTlsLogs = 200;
static const u_int kAGDltNull = 0;
static const u_int kAGDltRaw = 12;

@implementation AGTlsSnooper {
    dispatch_queue_t _queue;
    dispatch_source_t _readSource;
    dispatch_source_t _timeoutTimer;
    int _bpfFd;
    uint8_t *_buf;
    u_int _bufLen;
    u_int _dlt;
    NSString *_interface;
    time_t _startTime;
    uint64_t _totalHellos;
    NSMutableArray<NSDictionary *> *_logs;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.tlssnoop", DISPATCH_QUEUE_SERIAL);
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
            @"total_hellos": @(self->_totalHellos),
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
            localErr = [NSError errorWithDomain:@"AirGateTlsSnoop" code:-32001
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

        u_int bufLen = 65536;
        (void)ioctl(fd, AG_BIOCSBLEN, &bufLen);
        if (ioctl(fd, AG_BIOCGBLEN, &bufLen) < 0 || bufLen == 0) bufLen = 65536;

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
        self->_totalHellos = 0;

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
            AGLog(@"TLS SNI snooper auto-stopped after %lus timeout", (unsigned long)limitSec);
            [weakSelf stopLocked];
        });
        dispatch_resume(self->_timeoutTimer);

        AGLog(@"TLS SNI snooper started on %@ (dlt=%u, timeout=%lus)", iface, dlt, (unsigned long)limitSec);
        ok = YES;
    });

    if (!ok && error) *error = localErr;
    return ok;
}

static NSString *AGParseTlsClientHelloSNI(const uint8_t *data, uint32_t len, NSString **outVersion) {
    // TLS record header: 5 bytes; Handshake header: 4 bytes; ClientHello fixed: 2 (ver) + 32 (random) = 34 bytes
    if (len < 43) return nil;
    if (data[0] != 0x16) return nil; // Handshake record
    if (data[1] != 0x03) return nil; // TLS 1.x record layer
    uint16_t recLen = ((uint16_t)data[3] << 8) | data[4];
    if (recLen < 38) return nil;
    uint32_t avail = (5 + (uint32_t)recLen < len) ? (5 + (uint32_t)recLen) : len;

    if (data[5] != 0x01) return nil; // ClientHello
    uint32_t pos = 9;
    if (pos + 34 > avail) return nil;

    uint16_t clientVer = ((uint16_t)data[pos] << 8) | data[pos + 1];
    pos += 34; // client_version (2) + random (32)

    // Session ID
    if (pos + 1 > avail) return nil;
    uint8_t sidLen = data[pos++];
    if (pos + sidLen > avail) return nil;
    pos += sidLen;

    // Cipher Suites
    if (pos + 2 > avail) return nil;
    uint16_t csLen = ((uint16_t)data[pos] << 8) | data[pos + 1];
    pos += 2;
    if (pos + csLen > avail) return nil;
    pos += csLen;

    // Compression Methods
    if (pos + 1 > avail) return nil;
    uint8_t compLen = data[pos++];
    if (pos + compLen > avail) return nil;
    pos += compLen;

    // Extensions
    if (pos + 2 > avail) return nil;
    uint16_t extTotalLen = ((uint16_t)data[pos] << 8) | data[pos + 1];
    pos += 2;
    uint32_t extEnd = pos + extTotalLen;
    if (extEnd > avail) extEnd = avail;

    NSString *sni = nil;
    BOOL hasTls13 = NO;

    while (pos + 4 <= extEnd) {
        uint16_t extType = ((uint16_t)data[pos] << 8) | data[pos + 1];
        uint16_t extLen = ((uint16_t)data[pos + 2] << 8) | data[pos + 3];
        pos += 4;
        if (pos + extLen > extEnd) break;

        if (extType == 0x0000 && extLen >= 5) { // server_name
            uint16_t listLen = ((uint16_t)data[pos] << 8) | data[pos + 1];
            uint32_t sPos = pos + 2;
            uint32_t sEnd = sPos + listLen;
            if (sEnd > pos + extLen) sEnd = pos + extLen;
            while (sPos + 3 <= sEnd) {
                uint8_t nameType = data[sPos];
                uint16_t nameLen = ((uint16_t)data[sPos + 1] << 8) | data[sPos + 2];
                sPos += 3;
                if (sPos + nameLen > sEnd) break;
                if (nameType == 0x00 && nameLen > 0 && nameLen <= 255) {
                    sni = [[NSString alloc] initWithBytes:data + sPos length:nameLen encoding:NSASCIIStringEncoding];
                    break;
                }
                sPos += nameLen;
            }
        } else if (extType == 0x002b && extLen >= 3) { // supported_versions
            uint8_t vLen = data[pos];
            for (uint32_t vPos = pos + 1; vPos + 2 <= pos + 1 + vLen && vPos + 2 <= pos + extLen; vPos += 2) {
                if (data[vPos] == 0x03 && data[vPos + 1] == 0x04) {
                    hasTls13 = YES;
                    break;
                }
            }
        }
        pos += extLen;
    }

    if (outVersion) {
        if (hasTls13) {
            *outVersion = @"TLS 1.3";
        } else if (clientVer == 0x0303) {
            *outVersion = @"TLS 1.2";
        } else if (clientVer == 0x0302) {
            *outVersion = @"TLS 1.1";
        } else if (clientVer == 0x0301) {
            *outVersion = @"TLS 1.0";
        } else {
            *outVersion = @"TLS";
        }
    }
    return sni;
}

- (void)drainBpfLocked {
    if (_bpfFd < 0 || !_buf) return;
    ssize_t n = read(_bpfFd, _buf, _bufLen);
    if (n < 0) {
        if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
            AGLog(@"TLS snooper BPF read error on %@: %s", _interface, strerror(errno));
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

        const uint8_t *tcp = NULL;
        uint32_t tcpLen = 0;
        char srcBuf[INET6_ADDRSTRLEN] = {0};
        char dstBuf[INET6_ADDRSTRLEN] = {0};

        if (ipVer == 4 && ipLen >= 20) {
            uint8_t ihl = (ip[0] & 0x0F) * 4;
            if (ip[9] == 6 && ihl >= 20 && ihl + 20 <= ipLen) {
                tcp = ip + ihl;
                tcpLen = ipLen - ihl;
                inet_ntop(AF_INET, ip + 12, srcBuf, sizeof(srcBuf));
                inet_ntop(AF_INET, ip + 16, dstBuf, sizeof(dstBuf));
            }
        } else if (ipVer == 6 && ipLen >= 40) {
            if (ip[6] == 6 && 40 + 20 <= ipLen) {
                tcp = ip + 40;
                tcpLen = ipLen - 40;
                inet_ntop(AF_INET6, ip + 8, srcBuf, sizeof(srcBuf));
                inet_ntop(AF_INET6, ip + 24, dstBuf, sizeof(dstBuf));
            }
        }

        if (tcp && tcpLen >= 20) {
            uint8_t dataOff = (tcp[12] >> 4) * 4;
            if (dataOff >= 20 && dataOff + 43 <= tcpLen) {
                uint16_t dstPort = ((uint16_t)tcp[2] << 8) | tcp[3];
                const uint8_t *payload = tcp + dataOff;
                uint32_t payloadLen = tcpLen - dataOff;
                NSString *tlsVer = nil;
                NSString *sni = AGParseTlsClientHelloSNI(payload, payloadLen, &tlsVer);
                if (sni.length > 0) {
                    NSDictionary *entry = @{
                        @"ts": @((long long)bh->bh_tstamp.tv_sec),
                        @"client_ip": [NSString stringWithUTF8String:srcBuf],
                        @"dst_ip": [NSString stringWithUTF8String:dstBuf],
                        @"dst_port": @(dstPort),
                        @"sni": sni,
                        @"tls_version": tlsVer ?: @"TLS"
                    };
                    _totalHellos++;
                    [_logs addObject:entry];
                    if (_logs.count > kAGMaxTlsLogs) {
                        [_logs removeObjectAtIndex:0];
                    }
                    AGTlsSnoopEventBlock cb = [self.onHello copy];
                    if (cb) {
                        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
                            cb(entry);
                        });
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
            @"total_hellos": @(self->_totalHellos),
            @"buffered": @(self->_logs.count)
        };
    });
    return st;
}

@end
