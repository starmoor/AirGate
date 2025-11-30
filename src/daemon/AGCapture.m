#import "AGCapture.h"
#import "AGLog.h"
#import "AGPaths.h"
#import "AGRouteCompat.h"
#import <fcntl.h>
#import <net/if.h>
#import <sys/ioctl.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <unistd.h>

#pragma pack(push, 1)
typedef struct {
    uint32_t magic;
    uint16_t version_major;
    uint16_t version_minor;
    int32_t  thiszone;
    uint32_t sigfigs;
    uint32_t snaplen;
    uint32_t network;
} ag_pcap_hdr_t;

typedef struct {
    uint32_t ts_sec;
    uint32_t ts_usec;
    uint32_t incl_len;
    uint32_t orig_len;
} ag_pcaprec_hdr_t;
#pragma pack(pop)

static BOOL AGWriteAll(int fd, const void *buf, size_t len) {
    const uint8_t *p = (const uint8_t *)buf;
    size_t remaining = len;
    while (remaining > 0) {
        ssize_t w = write(fd, p, remaining);
        if (w < 0) {
            if (errno == EINTR) continue;
            return NO;
        }
        if (w == 0) return NO;
        p += w;
        remaining -= (size_t)w;
    }
    return YES;
}

static NSString *AGValidateCapturePath(NSString *path, BOOL allowEmpty, BOOL forDelete, NSError **error) {
    NSString *baseDir = [jbroot(@"/var/tmp") stringByStandardizingPath];
    NSString *stdPath = nil;

    if (path.length == 0) {
        if (!allowEmpty) {
            if (error) {
                *error = [NSError errorWithDomain:@"AirGateCapture" code:-32602
                                         userInfo:@{ NSLocalizedDescriptionKey: @"Invalid capture file path" }];
            }
            return nil;
        }
        NSString *genName = [NSString stringWithFormat:@"airgate-%ld.pcap", (long)time(NULL)];
        stdPath = [baseDir stringByAppendingPathComponent:genName];
    } else {
        stdPath = [path stringByStandardizingPath];
        NSString *parent = [stdPath stringByDeletingLastPathComponent];
        NSString *name = [stdPath lastPathComponent];
        BOOL validName = ([name hasPrefix:@"airgate-"] &&
                          [name hasSuffix:@".pcap"] &&
                          name.length > [@"airgate-.pcap" length] &&
                          ![name containsString:@"/"] &&
                          ![name containsString:@".."]);
        char resolvedBase[PATH_MAX];
        char resolvedParent[PATH_MAX];
        BOOL sameDir = (realpath(baseDir.UTF8String, resolvedBase) != NULL &&
                        realpath(parent.UTF8String, resolvedParent) != NULL &&
                        strcmp(resolvedBase, resolvedParent) == 0);
        if (!sameDir || !validName) {
            if (error) {
                *error = [NSError errorWithDomain:@"AirGateCapture" code:-32602
                                         userInfo:@{ NSLocalizedDescriptionKey: @"Invalid capture file path: must be airgate-*.pcap under /var/tmp" }];
            }
            return nil;
        }
        stdPath = [baseDir stringByAppendingPathComponent:name];
    }

    struct stat st;
    if (lstat(stdPath.UTF8String, &st) == 0) {
        if (S_ISLNK(st.st_mode)) {
            if (error) {
                *error = [NSError errorWithDomain:@"AirGateCapture" code:-32602
                                         userInfo:@{ NSLocalizedDescriptionKey: @"Symlink capture paths are not allowed" }];
            }
            return nil;
        }
        if (!S_ISREG(st.st_mode)) {
            if (error) {
                *error = [NSError errorWithDomain:@"AirGateCapture" code:-32602
                                         userInfo:@{ NSLocalizedDescriptionKey: @"Capture path is not a regular file" }];
            }
            return nil;
        }
    } else if (forDelete && errno != ENOENT) {
        int e = errno;
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:e
                                     userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Cannot stat capture file: %s", strerror(e)] }];
        }
        return nil;
    }

    return stdPath;
}

@interface AGCaptureStreamSession : NSObject
@property (nonatomic, copy) NSString *interface;
@property (nonatomic, copy) void (^onFinish)(AGCaptureStreamSession *session);
- (instancetype)initWithInterface:(NSString *)iface
                            bpfFd:(int)bpfFd
                         clientFd:(int)clientFd
                              buf:(uint8_t *)buf
                           bufLen:(u_int)bufLen
                          snaplen:(uint32_t)snaplen
                       timeoutSec:(NSUInteger)timeoutSec;
- (void)start;
- (void)stopWithNotify:(BOOL)notify;
@end

@implementation AGCaptureStreamSession {
    dispatch_queue_t _queue;
    dispatch_source_t _bpfSource;
    dispatch_source_t _clientSource;
    dispatch_source_t _timeoutTimer;
    int _bpfFd;
    int _clientFd;
    uint8_t *_buf;
    u_int _bufLen;
    uint32_t _snaplen;
    NSUInteger _timeoutSec;
    BOOL _stopped;
    uint64_t _packets;
    uint64_t _bytes;
}

- (instancetype)initWithInterface:(NSString *)iface
                            bpfFd:(int)bpfFd
                         clientFd:(int)clientFd
                              buf:(uint8_t *)buf
                           bufLen:(u_int)bufLen
                          snaplen:(uint32_t)snaplen
                       timeoutSec:(NSUInteger)timeoutSec {
    self = [super init];
    if (self) {
        _interface = [iface copy];
        _bpfFd = bpfFd;
        _clientFd = clientFd;
        _bufLen = bufLen;
        _buf = buf;
        _snaplen = snaplen;
        _timeoutSec = timeoutSec;
        _queue = dispatch_queue_create("com.starmoor.airgate.capture.stream", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (void)dealloc {
    if (_timeoutTimer) {
        dispatch_source_cancel(_timeoutTimer);
        _timeoutTimer = nil;
    }
    if (_bpfSource) {
        dispatch_source_cancel(_bpfSource);
        _bpfSource = nil;
        _bpfFd = -1;
    } else if (_bpfFd >= 0) {
        close(_bpfFd);
        _bpfFd = -1;
    }
    if (_clientSource) {
        dispatch_source_cancel(_clientSource);
        _clientSource = nil;
        _clientFd = -1;
    } else if (_clientFd >= 0) {
        close(_clientFd);
        _clientFd = -1;
    }
    if (_buf) {
        free(_buf);
        _buf = NULL;
    }
}

- (void)start {
    dispatch_async(_queue, ^{
        if (self->_stopped) return;
        __weak typeof(self) weakSelf = self;

        int bpfFd = self->_bpfFd;
        self->_bpfSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)bpfFd, 0, self->_queue);
        dispatch_source_set_event_handler(self->_bpfSource, ^{
            [weakSelf drainBpfLocked];
        });
        dispatch_source_set_cancel_handler(self->_bpfSource, ^{
            if (bpfFd >= 0) close(bpfFd);
        });
        dispatch_resume(self->_bpfSource);

        int clientFd = self->_clientFd;
        self->_clientSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)clientFd, 0, self->_queue);
        dispatch_source_set_event_handler(self->_clientSource, ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || strongSelf->_clientFd < 0) return;
            char tmp[64];
            ssize_t r = recv(strongSelf->_clientFd, tmp, sizeof(tmp), MSG_DONTWAIT);
            if (r == 0 || (r < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR)) {
                [strongSelf stopLockedWithNotify:YES];
            }
        });
        dispatch_source_set_cancel_handler(self->_clientSource, ^{
            if (clientFd >= 0) close(clientFd);
        });
        dispatch_resume(self->_clientSource);

        if (self->_timeoutSec > 0) {
            self->_timeoutTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self->_queue);
            dispatch_source_set_timer(self->_timeoutTimer,
                                      dispatch_time(DISPATCH_TIME_NOW, (int64_t)(self->_timeoutSec * NSEC_PER_SEC)),
                                      DISPATCH_TIME_FOREVER,
                                      NSEC_PER_SEC);
            dispatch_source_set_event_handler(self->_timeoutTimer, ^{
                [weakSelf stopLockedWithNotify:YES];
            });
            dispatch_resume(self->_timeoutTimer);
        }
    });
}

- (void)drainBpfLocked {
    if (_stopped || _bpfFd < 0 || _clientFd < 0 || !_buf) return;
    ssize_t n = read(_bpfFd, _buf, _bufLen);
    if (n < 0) {
        if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
            AGLog(@"Capture stream BPF read error on %@: %s", _interface, strerror(errno));
            [self stopLockedWithNotify:YES];
        }
        return;
    }
    if (n == 0) return;

    NSMutableData *batch = [NSMutableData dataWithCapacity:(NSUInteger)n + 512];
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

        uint32_t inclLen = MIN(bh->bh_caplen, _snaplen);
        ag_pcaprec_hdr_t rh = {
            .ts_sec = (uint32_t)bh->bh_tstamp.tv_sec,
            .ts_usec = (uint32_t)bh->bh_tstamp.tv_usec,
            .incl_len = inclLen,
            .orig_len = bh->bh_datalen
        };
        [batch appendBytes:&rh length:sizeof(rh)];
        [batch appendBytes:(ptr + bh->bh_hdrlen) length:inclLen];
        _packets++;
        _bytes += sizeof(rh) + inclLen;

        size_t step = AG_BPF_WORDALIGN((size_t)bh->bh_hdrlen + (size_t)bh->bh_caplen);
        if (step == 0 || step > avail) break;
        ptr += step;
    }

    if (batch.length > 0 && !AGWriteAll(_clientFd, batch.bytes, batch.length)) {
        [self stopLockedWithNotify:YES];
    }
}

- (void)stopLockedWithNotify:(BOOL)notify {
    if (_stopped) return;
    _stopped = YES;
    if (_timeoutTimer) {
        dispatch_source_cancel(_timeoutTimer);
        _timeoutTimer = nil;
    }
    if (_bpfSource) {
        dispatch_source_cancel(_bpfSource);
        _bpfSource = nil;
        _bpfFd = -1;
    } else if (_bpfFd >= 0) {
        close(_bpfFd);
        _bpfFd = -1;
    }
    if (_clientSource) {
        dispatch_source_cancel(_clientSource);
        _clientSource = nil;
        _clientFd = -1;
    } else if (_clientFd >= 0) {
        close(_clientFd);
        _clientFd = -1;
    }
    AGLog(@"Capture stream stopped on %@ (packets=%llu, bytes=%llu)", _interface, _packets, _bytes);
    void (^cb)(AGCaptureStreamSession *) = _onFinish;
    _onFinish = nil;
    if (notify && cb) cb(self);
}

- (void)stopWithNotify:(BOOL)notify {
    dispatch_async(_queue, ^{
        [self stopLockedWithNotify:notify];
    });
}

@end

@implementation AGCapture {
    dispatch_queue_t _queue;
    dispatch_source_t _readSource;
    dispatch_source_t _timeoutTimer;
    int _bpfFd;
    FILE *_outFp;
    uint8_t *_buf;
    u_int _bufLen;

    NSString *_interface;
    NSString *_outputPath;
    uint64_t _packetsCaptured;
    uint64_t _bytesWritten;
    uint64_t _maxBytes;
    time_t _startTime;
    NSMutableArray<AGCaptureStreamSession *> *_streams;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.capture", DISPATCH_QUEUE_SERIAL);
        _bpfFd = -1;
        _streams = [NSMutableArray array];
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
    if (_outFp) {
        fclose(_outFp);
        _outFp = NULL;
    }
    if (_buf) {
        free(_buf);
        _buf = NULL;
    }
    for (AGCaptureStreamSession *s in _streams) {
        [s stopWithNotify:NO];
    }
    [_streams removeAllObjects];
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
            @"output_path": self->_outputPath ?: @"",
            @"packets": @(self->_packetsCaptured),
            @"bytes": @(self->_bytesWritten),
            @"elapsed_sec": self->_bpfFd >= 0 ? @(time(NULL) - self->_startTime) : @0,
            @"active_streams": @(self->_streams.count)
        };
    });
    return st;
}

- (BOOL)startOnInterface:(NSString *)ifname
              outputPath:(NSString *)outputPath
              timeoutSec:(NSUInteger)timeoutSec
                maxBytes:(uint64_t)maxBytes
                   error:(NSError **)error {
    __block BOOL ok = NO;
    __block NSError *localErr = nil;

    dispatch_sync(_queue, ^{
        if (self->_bpfFd >= 0) {
            [self stopLocked];
        }

        NSString *outPath = AGValidateCapturePath(outputPath, YES, NO, &localErr);
        if (!outPath) {
            return;
        }

        NSString *iface = (ifname.length > 0) ? ifname : @"bridge100";
        if (if_nametoindex(iface.UTF8String) == 0) {
            localErr = [NSError errorWithDomain:@"AirGateCapture" code:-32001 userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Interface not found: %@", iface] }];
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
            localErr = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:@{ NSLocalizedDescriptionKey: @"No available /dev/bpf device" }];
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
            localErr = [NSError errorWithDomain:NSPOSIXErrorDomain code:e userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"BIOCSETIF(%@) failed: %s", iface, strerror(e)] }];
            return;
        }

        u_int immediate = 1;
        (void)ioctl(fd, AG_BIOCIMMEDIATE, &immediate);
        u_int dlt = AG_DLT_EN10MB;
        (void)ioctl(fd, AG_BIOCGDLT, &dlt);

        uint8_t *buf = (uint8_t *)malloc(bufLen);
        if (!buf) {
            close(fd);
            localErr = [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOMEM userInfo:@{ NSLocalizedDescriptionKey: @"Failed to allocate BPF capture buffer" }];
            return;
        }

        int outFd = open(outPath.UTF8String, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0644);
        if (outFd < 0) {
            int e = errno;
            free(buf);
            close(fd);
            localErr = [NSError errorWithDomain:NSPOSIXErrorDomain code:e userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Cannot open %@: %s", outPath, strerror(e)] }];
            return;
        }
        FILE *fp = fdopen(outFd, "wb");
        if (!fp) {
            int e = errno;
            close(outFd);
            free(buf);
            close(fd);
            localErr = [NSError errorWithDomain:NSPOSIXErrorDomain code:e userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Cannot open %@: %s", outPath, strerror(e)] }];
            return;
        }
        chmod(outPath.UTF8String, 0644);

        ag_pcap_hdr_t gh = {
            .magic = 0xa1b2c3d4,
            .version_major = 2,
            .version_minor = 4,
            .thiszone = 0,
            .sigfigs = 0,
            .snaplen = 65535,
            .network = dlt
        };
        if (fwrite(&gh, sizeof(gh), 1, fp) != 1 || fflush(fp) != 0) {
            int e = errno;
            fclose(fp);
            free(buf);
            close(fd);
            localErr = [NSError errorWithDomain:NSPOSIXErrorDomain code:e userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Failed to write pcap header to %@: %s", outPath, strerror(e)] }];
            return;
        }

        self->_bpfFd = fd;
        self->_outFp = fp;
        self->_bufLen = bufLen;
        self->_buf = buf;
        self->_interface = [iface copy];
        self->_outputPath = [outPath copy];
        self->_packetsCaptured = 0;
        self->_bytesWritten = sizeof(gh);
        self->_maxBytes = (maxBytes > 0) ? maxBytes : (20ULL * 1024 * 1024);
        self->_startTime = time(NULL);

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

        NSUInteger limitSec = (timeoutSec > 0 && timeoutSec <= 600) ? timeoutSec : 60;
        self->_timeoutTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self->_queue);
        dispatch_source_set_timer(self->_timeoutTimer,
                                  dispatch_time(DISPATCH_TIME_NOW, (int64_t)(limitSec * NSEC_PER_SEC)),
                                  DISPATCH_TIME_FOREVER,
                                  NSEC_PER_SEC);
        dispatch_source_set_event_handler(self->_timeoutTimer, ^{
            AGLog(@"Capture auto-stopped after %lus timeout", (unsigned long)limitSec);
            [weakSelf stopLocked];
        });
        dispatch_resume(self->_timeoutTimer);

        AGLog(@"Capture started on %@ -> %@ (dlt=%u, timeout=%lus, max=%lluB)",
              iface, outPath, dlt, (unsigned long)limitSec, self->_maxBytes);
        ok = YES;
    });

    if (!ok && error) *error = localErr;
    return ok;
}

- (void)drainBpfLocked {
    if (_bpfFd < 0 || !_outFp || !_buf) return;
    ssize_t n = read(_bpfFd, _buf, _bufLen);
    if (n < 0) {
        if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
            AGLog(@"Capture BPF read error on %@: %s", _interface, strerror(errno));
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

        uint32_t inclLen = MIN(bh->bh_caplen, 65535u);
        ag_pcaprec_hdr_t rh = {
            .ts_sec = (uint32_t)bh->bh_tstamp.tv_sec,
            .ts_usec = (uint32_t)bh->bh_tstamp.tv_usec,
            .incl_len = inclLen,
            .orig_len = bh->bh_datalen
        };
        if (fwrite(&rh, sizeof(rh), 1, _outFp) != 1 ||
            (inclLen > 0 && fwrite(ptr + bh->bh_hdrlen, 1, inclLen, _outFp) != inclLen)) {
            AGLog(@"Capture write error on %@: %s", _outputPath, strerror(errno));
            [self stopLocked];
            return;
        }
        _packetsCaptured++;
        _bytesWritten += sizeof(rh) + inclLen;

        size_t step = AG_BPF_WORDALIGN((size_t)bh->bh_hdrlen + (size_t)bh->bh_caplen);
        if (step == 0 || step > avail) break;
        ptr += step;
        if (_bytesWritten >= _maxBytes) {
            AGLog(@"Capture reached max size (%llu bytes), stopping", _maxBytes);
            [self stopLocked];
            return;
        }
    }
    if (fflush(_outFp) != 0) {
        AGLog(@"Capture flush error on %@: %s", _outputPath, strerror(errno));
        [self stopLocked];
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
    if (_outFp) {
        fclose(_outFp);
        _outFp = NULL;
    }
    if (_buf) {
        free(_buf);
        _buf = NULL;
    }
}

- (BOOL)startStreamOnInterface:(NSString *)ifname
                       snaplen:(uint32_t)snaplen
                    timeoutSec:(NSUInteger)timeoutSec
                      clientFd:(int)clientFd
              handshakeBuilder:(NSData *(^)(NSDictionary *meta))handshakeBuilder
                         error:(NSError **)error {
    __block BOOL ok = NO;
    __block NSError *localErr = nil;

    dispatch_sync(_queue, ^{
        if (self->_streams.count >= 4) {
            localErr = [NSError errorWithDomain:@"AirGateCapture"
                                           code:-32004
                                       userInfo:@{ NSLocalizedDescriptionKey: @"Too many active capture streams (max 4)" }];
            return;
        }

        NSString *iface = (ifname.length > 0) ? ifname : @"bridge100";
        if (if_nametoindex(iface.UTF8String) == 0) {
            localErr = [NSError errorWithDomain:@"AirGateCapture"
                                           code:-32001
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
            localErr = [NSError errorWithDomain:NSPOSIXErrorDomain
                                           code:errno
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
            localErr = [NSError errorWithDomain:NSPOSIXErrorDomain
                                           code:e
                                       userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"BIOCSETIF(%@) failed: %s", iface, strerror(e)] }];
            return;
        }

        u_int immediate = 1;
        (void)ioctl(fd, AG_BIOCIMMEDIATE, &immediate);
        u_int dlt = AG_DLT_EN10MB;
        (void)ioctl(fd, AG_BIOCGDLT, &dlt);

        uint8_t *buf = (uint8_t *)malloc(bufLen);
        if (!buf) {
            close(fd);
            localErr = [NSError errorWithDomain:NSPOSIXErrorDomain
                                           code:ENOMEM
                                       userInfo:@{ NSLocalizedDescriptionKey: @"Failed to allocate BPF stream buffer" }];
            return;
        }

        uint32_t clampedSnap = (snaplen == 0) ? 65535 : MIN(MAX(snaplen, 64u), 65535u);
        NSDictionary *meta = @{
            @"streaming": @YES,
            @"interface": iface,
            @"dlt": @(dlt),
            @"snaplen": @(clampedSnap),
            @"timeout_sec": @(timeoutSec)
        };

        NSData *handshake = handshakeBuilder ? handshakeBuilder(meta) : nil;
        ag_pcap_hdr_t gh = {
            .magic = 0xa1b2c3d4,
            .version_major = 2,
            .version_minor = 4,
            .thiszone = 0,
            .sigfigs = 0,
            .snaplen = clampedSnap,
            .network = dlt
        };

        NSMutableData *prelude = [NSMutableData dataWithCapacity:handshake.length + sizeof(gh)];
        if (handshake.length > 0) {
            [prelude appendData:handshake];
        }
        [prelude appendBytes:&gh length:sizeof(gh)];
        if (!AGWriteAll(clientFd, prelude.bytes, prelude.length)) {
            int e = errno;
            free(buf);
            close(fd);
            localErr = [NSError errorWithDomain:NSPOSIXErrorDomain
                                           code:e
                                       userInfo:@{ NSLocalizedDescriptionKey: @"Failed to write stream handshake and pcap header" }];
            return;
        }

        AGCaptureStreamSession *session = [[AGCaptureStreamSession alloc] initWithInterface:iface
                                                                                      bpfFd:fd
                                                                                   clientFd:clientFd
                                                                                        buf:buf
                                                                                     bufLen:bufLen
                                                                                    snaplen:clampedSnap
                                                                                 timeoutSec:timeoutSec];
        __weak typeof(self) weakSelf = self;
        session.onFinish = ^(AGCaptureStreamSession *finished) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) return;
            dispatch_async(strongSelf->_queue, ^{
                [strongSelf->_streams removeObject:finished];
            });
        };
        [self->_streams addObject:session];
        [session start];
        AGLog(@"Capture stream started on %@ (dlt=%u, snaplen=%u, timeout=%lus, active_streams=%lu)",
              iface, dlt, clampedSnap, (unsigned long)timeoutSec, (unsigned long)self->_streams.count);
        ok = YES;
    });

    if (!ok && error) *error = localErr;
    return ok;
}

- (void)stopAllStreams {
    dispatch_sync(_queue, ^{
        NSArray<AGCaptureStreamSession *> *copy = [self->_streams copy];
        [self->_streams removeAllObjects];
        for (AGCaptureStreamSession *s in copy) {
            [s stopWithNotify:NO];
        }
    });
}

- (NSDictionary *)stop {
    __block NSDictionary *st = nil;
    dispatch_sync(_queue, ^{
        [self stopLocked];
        st = @{
            @"active": @NO,
            @"interface": self->_interface ?: @"",
            @"output_path": self->_outputPath ?: @"",
            @"packets": @(self->_packetsCaptured),
            @"bytes": @(self->_bytesWritten)
        };
        AGLog(@"Capture stopped (packets=%llu, bytes=%llu)", self->_packetsCaptured, self->_bytesWritten);
    });
    return st;
}

- (NSArray<NSDictionary *> *)listCaptureFiles {
    NSString *dir = jbroot(@"/var/tmp");
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:dir error:nil] ?: @[];
    NSMutableArray<NSDictionary *> *out = [NSMutableArray array];

    for (NSString *name in items) {
        if (![name hasPrefix:@"airgate-"] || ![name hasSuffix:@".pcap"]) continue;
        NSString *full = [dir stringByAppendingPathComponent:name];
        NSDictionary *attr = [fm attributesOfItemAtPath:full error:nil];
        NSDate *mtime = attr[NSFileModificationDate];
        [out addObject:@{
            @"name": name,
            @"path": full,
            @"bytes": attr[NSFileSize] ?: @0,
            @"mtime": @((long long)(mtime ? [mtime timeIntervalSince1970] : 0))
        }];
    }
    [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [b[@"mtime"] compare:a[@"mtime"]];
    }];
    return out;
}

- (BOOL)deleteCaptureFile:(NSString *)path error:(NSError **)error {
    NSString *stdPath = AGValidateCapturePath(path, NO, YES, error);
    if (!stdPath) {
        return NO;
    }
    return [[NSFileManager defaultManager] removeItemAtPath:stdPath error:error];
}

@end
