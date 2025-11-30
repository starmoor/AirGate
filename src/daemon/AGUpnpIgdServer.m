#import "AGUpnpIgdServer.h"
#import "AGUpnpXml.h"
#import "AGConfig.h"
#import "AGLog.h"
#import <arpa/inet.h>
#import <errno.h>
#import <fcntl.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <netinet/in.h>
#import <stdatomic.h>
#import <sys/socket.h>
#import <sys/time.h>
#import <time.h>
#import <unistd.h>

#define AG_SSDP_MCAST_ADDR "239.255.255.250"
#define AG_SSDP_PORT 1900

static const NSUInteger kAGUpnpMaxBodyBytes = 32768;
static const NSUInteger kAGUpnpMaxHeaderBytes = 8192;
static const long kAGUpnpMaxConcurrentHttp = 8;

static NSTimeInterval AGUpnpMonotonicSec(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (NSTimeInterval)ts.tv_sec + (NSTimeInterval)ts.tv_nsec / 1e9;
}

static NSString *AGResolveIfIpv4(NSString *ifname) {
    if (ifname.length == 0) return nil;
    for (NSDictionary *info in AGListInterfaces()) {
        if ([info[@"name"] isEqualToString:ifname] && [info[@"ipv4"] length] > 0) return info[@"ipv4"];
    }
    return nil;
}

static BOOL AGIsPeerOnInterfaceSubnet(NSString *peerIp, NSString *ifName) {
    if ([peerIp isEqualToString:@"127.0.0.1"]) return YES;
    if (peerIp.length == 0 || ifName.length == 0) return NO;
    struct in_addr peerAddr;
    if (inet_pton(AF_INET, peerIp.UTF8String, &peerAddr) != 1) return NO;

    struct ifaddrs *ifap = NULL;
    if (getifaddrs(&ifap) != 0) return NO;
    BOOL allowed = NO;
    for (struct ifaddrs *ifa = ifap; ifa != NULL; ifa = ifa->ifa_next) {
        if (!ifa->ifa_name || !ifa->ifa_addr || !ifa->ifa_netmask) continue;
        if (ifa->ifa_addr->sa_family != AF_INET || strcmp(ifa->ifa_name, ifName.UTF8String) != 0) continue;
        struct sockaddr_in *ifSin = (struct sockaddr_in *)ifa->ifa_addr;
        struct sockaddr_in *maskSin = (struct sockaddr_in *)ifa->ifa_netmask;
        if ((peerAddr.s_addr & maskSin->sin_addr.s_addr) == (ifSin->sin_addr.s_addr & maskSin->sin_addr.s_addr)) {
            allowed = YES;
            break;
        }
    }
    freeifaddrs(ifap);
    return allowed;
}

@interface AGUpnpLease : NSObject
@property (nonatomic, copy) NSString *proto;
@property (nonatomic, assign) uint16_t extPort;
@property (nonatomic, assign) uint16_t intPort;
@property (nonatomic, copy) NSString *clientIp;
@property (nonatomic, copy) NSString *desc;
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, assign) uint32_t lifetimeSec;
@property (nonatomic, assign) NSTimeInterval expiresAt;
@end

@implementation AGUpnpLease
@end

@implementation AGUpnpIgdServer {
    dispatch_queue_t _queue;
    dispatch_queue_t _httpWorkQueue;
    dispatch_semaphore_t _httpSem;
    _Atomic(BOOL) _active;
    BOOL _enabled;
    NSDictionary *_lastConfig;
    NSString *_listenIf;
    NSString *_listenIp;
    NSString *_externalIf;
    uint16_t _httpPort;
    uint16_t _boundHttpPort;
    NSUInteger _maxLeases;
    uint32_t _maxLifetimeSec;
    NSTimeInterval _startedAt;

    int _ssdpFd;
    dispatch_source_t _ssdpSource;
    int _httpFd;
    dispatch_source_t _httpSource;
    dispatch_source_t _pruneTimer;

    NSMutableDictionary<NSString *, AGUpnpLease *> *_leases;
    uint64_t _ssdpReplies;
    uint64_t _soapRequests;
    NSString *_lastError;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.upnp", DISPATCH_QUEUE_SERIAL);
        _httpWorkQueue = dispatch_queue_create("com.starmoor.airgate.upnp.http", DISPATCH_QUEUE_CONCURRENT);
        _httpSem = dispatch_semaphore_create(kAGUpnpMaxConcurrentHttp);
        atomic_init(&_active, NO);
        _ssdpFd = -1;
        _httpFd = -1;
        _listenIf = @"bridge100";
        _externalIf = @"auto";
        _httpPort = 5352;
        _maxLeases = 64;
        _maxLifetimeSec = 7200;
        _leases = [NSMutableDictionary dictionary];
        _lastError = @"";
    }
    return self;
}

- (void)dealloc {
    if (_pruneTimer) {
        dispatch_source_cancel(_pruneTimer);
        _pruneTimer = nil;
    }
    if (_ssdpSource) {
        dispatch_source_cancel(_ssdpSource);
        _ssdpSource = nil;
    } else if (_ssdpFd >= 0) {
        close(_ssdpFd);
    }
    _ssdpFd = -1;

    if (_httpSource) {
        dispatch_source_cancel(_httpSource);
        _httpSource = nil;
    } else if (_httpFd >= 0) {
        close(_httpFd);
    }
    _httpFd = -1;
    atomic_store(&_active, NO);
}

- (BOOL)active {
    return atomic_load(&_active);
}

- (void)applyConfig:(NSDictionary *)config {
    dispatch_sync(_queue, ^{
        _lastConfig = [config copy];
        NSDictionary *upnp = [config[@"upnp"] isKindOfClass:[NSDictionary class]] ? config[@"upnp"] : @{};
        BOOL wantEnabled = [config[@"enabled"] boolValue] && [upnp[@"enabled"] boolValue];
        NSString *wantListen = ([upnp[@"listen_if"] isKindOfClass:[NSString class]] && [upnp[@"listen_if"] length] > 0)
                               ? upnp[@"listen_if"] : @"bridge100";
        NSString *wantExt = ([upnp[@"external_if"] isKindOfClass:[NSString class]] && [upnp[@"external_if"] length] > 0)
                            ? upnp[@"external_if"] : @"auto";
        NSInteger wantPort = [upnp[@"http_port"] integerValue];
        if (wantPort < 1024 || wantPort > 65535) wantPort = 5352;
        NSInteger wantMaxLeases = [upnp[@"max_leases"] integerValue];
        if (wantMaxLeases < 1 || wantMaxLeases > 256) wantMaxLeases = 64;
        NSInteger wantMaxLife = [upnp[@"max_lifetime_sec"] integerValue];
        if (wantMaxLife < 60 || wantMaxLife > 86400) wantMaxLife = 7200;

        BOOL needRestart = (wantEnabled != _enabled) || ![wantListen isEqualToString:_listenIf] || (uint16_t)wantPort != _httpPort;
        _enabled = wantEnabled;
        _listenIf = wantListen;
        _externalIf = wantExt;
        _httpPort = (uint16_t)wantPort;
        _maxLeases = (NSUInteger)wantMaxLeases;
        _maxLifetimeSec = (uint32_t)wantMaxLife;

        if (!_enabled) {
            [self stopLocked];
            if (_leases.count > 0) {
                [_leases removeAllObjects];
                [self notifyPfLocked];
            }
            return;
        }
        if (needRestart || _ssdpFd < 0 || _httpFd < 0) {
            [self stopLocked];
            [self startLocked];
        }
    });
}

- (void)stop {
    dispatch_sync(_queue, ^{
        _enabled = NO;
        [self stopLocked];
        if (_leases.count > 0) {
            [_leases removeAllObjects];
            [self notifyPfLocked];
        }
    });
}

- (void)clearLeases {
    dispatch_sync(_queue, ^{
        [_leases removeAllObjects];
        [self notifyPfLocked];
    });
}

- (NSString *)resolvedExternalIfLocked {
    if (_externalIf.length > 0 && ![_externalIf isEqualToString:@"auto"]) return _externalIf;
    NSString *up = _lastConfig ? AGResolveUplinkInterface(_lastConfig) : nil;
    return up.length > 0 ? up : @"en0";
}

- (NSString *)resolvedExternalIpLocked {
    return AGResolveIfIpv4([self resolvedExternalIfLocked]) ?: @"0.0.0.0";
}

- (void)startLocked {
    _lastError = @"";
    NSString *ip = AGResolveIfIpv4(_listenIf);
    if (ip.length == 0) ip = [_listenIf isEqualToString:@"bridge100"] ? @"172.20.10.1" : @"0.0.0.0";
    _listenIp = ip;

    int hfd = socket(AF_INET, SOCK_STREAM, 0);
    if (hfd < 0) {
        _lastError = [NSString stringWithFormat:@"http socket failed: %s", strerror(errno)];
        AGLog(@"UPnP IGD: %@", _lastError);
        return;
    }
    int one = 1;
    setsockopt(hfd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    setsockopt(hfd, SOL_SOCKET, SO_REUSEPORT, &one, sizeof(one));
    int hflags = fcntl(hfd, F_GETFL, 0);
    if (hflags >= 0) fcntl(hfd, F_SETFL, hflags | O_NONBLOCK);

    struct sockaddr_in haddr = {0};
    haddr.sin_family = AF_INET;
    haddr.sin_port = htons(_httpPort);
    haddr.sin_addr.s_addr = INADDR_ANY;

    if (bind(hfd, (struct sockaddr *)&haddr, sizeof(haddr)) != 0) {
        if (errno == EADDRINUSE) {
            haddr.sin_port = 0;
            if (bind(hfd, (struct sockaddr *)&haddr, sizeof(haddr)) != 0) {
                _lastError = [NSString stringWithFormat:@"http bind fallback failed: %s", strerror(errno)];
                AGLog(@"UPnP IGD: %@", _lastError);
                close(hfd);
                return;
            }
        } else {
            _lastError = [NSString stringWithFormat:@"http bind :%u failed: %s", _httpPort, strerror(errno)];
            AGLog(@"UPnP IGD: %@", _lastError);
            close(hfd);
            return;
        }
    }
    if (listen(hfd, 16) != 0) {
        _lastError = [NSString stringWithFormat:@"http listen failed: %s", strerror(errno)];
        AGLog(@"UPnP IGD: %@", _lastError);
        close(hfd);
        return;
    }
    struct sockaddr_in actualAddr;
    socklen_t actualLen = sizeof(actualAddr);
    _boundHttpPort = (getsockname(hfd, (struct sockaddr *)&actualAddr, &actualLen) == 0)
                     ? ntohs(actualAddr.sin_port) : _httpPort;

    int sfd = socket(AF_INET, SOCK_DGRAM, 0);
    if (sfd < 0) {
        _lastError = [NSString stringWithFormat:@"ssdp socket failed: %s", strerror(errno)];
        AGLog(@"UPnP IGD: %@", _lastError);
        close(hfd);
        return;
    }
    setsockopt(sfd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    setsockopt(sfd, SOL_SOCKET, SO_REUSEPORT, &one, sizeof(one));
    int sflags = fcntl(sfd, F_GETFL, 0);
    if (sflags >= 0) fcntl(sfd, F_SETFL, sflags | O_NONBLOCK);

    struct sockaddr_in saddr = {0};
    saddr.sin_family = AF_INET;
    saddr.sin_port = htons(AG_SSDP_PORT);
    saddr.sin_addr.s_addr = INADDR_ANY;
    if (bind(sfd, (struct sockaddr *)&saddr, sizeof(saddr)) != 0) {
        _lastError = [NSString stringWithFormat:@"ssdp bind :1900 failed: %s", strerror(errno)];
        AGLog(@"UPnP IGD: %@", _lastError);
        close(sfd);
        close(hfd);
        return;
    }

    struct ip_mreq mreq = {0};
    inet_pton(AF_INET, AG_SSDP_MCAST_ADDR, &mreq.imr_multiaddr);
    if (inet_pton(AF_INET, _listenIp.UTF8String, &mreq.imr_interface) != 1) {
        mreq.imr_interface.s_addr = INADDR_ANY;
    }
    if (setsockopt(sfd, IPPROTO_IP, IP_ADD_MEMBERSHIP, &mreq, sizeof(mreq)) != 0) {
        mreq.imr_interface.s_addr = INADDR_ANY;
        setsockopt(sfd, IPPROTO_IP, IP_ADD_MEMBERSHIP, &mreq, sizeof(mreq));
    }
    struct in_addr mcastIf;
    if (inet_pton(AF_INET, _listenIp.UTF8String, &mcastIf) == 1) {
        setsockopt(sfd, IPPROTO_IP, IP_MULTICAST_IF, &mcastIf, sizeof(mcastIf));
    }
    unsigned char ttl = 2;
    setsockopt(sfd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, sizeof(ttl));

    _httpFd = hfd;
    _ssdpFd = sfd;
    _startedAt = AGUpnpMonotonicSec();
    atomic_store(&_active, YES);

    __weak typeof(self) weakSelf = self;
    _ssdpSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)sfd, 0, _queue);
    dispatch_source_set_event_handler(_ssdpSource, ^{ [weakSelf handleSsdpReadableLocked]; });
    dispatch_source_set_cancel_handler(_ssdpSource, ^{ close(sfd); });
    dispatch_resume(_ssdpSource);

    _httpSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)hfd, 0, _queue);
    dispatch_source_set_event_handler(_httpSource, ^{ [weakSelf handleHttpAcceptLocked]; });
    dispatch_source_set_cancel_handler(_httpSource, ^{ close(hfd); });
    dispatch_resume(_httpSource);

    [self syncPruneTimerLocked];
    [self sendSsdpNotifyLocked:YES];
    AGLog(@"UPnP IGD started on %@ (%@:%u, ext=%@)", _listenIf, _listenIp, _boundHttpPort, _externalIf);
}

- (void)stopLocked {
    if (_ssdpFd >= 0) [self sendSsdpNotifyLocked:NO];
    if (_pruneTimer) {
        dispatch_source_cancel(_pruneTimer);
        _pruneTimer = nil;
    }
    if (_ssdpSource) {
        dispatch_source_cancel(_ssdpSource);
        _ssdpSource = nil;
    } else if (_ssdpFd >= 0) {
        close(_ssdpFd);
    }
    _ssdpFd = -1;

    if (_httpSource) {
        dispatch_source_cancel(_httpSource);
        _httpSource = nil;
    } else if (_httpFd >= 0) {
        close(_httpFd);
    }
    _httpFd = -1;
    atomic_store(&_active, NO);
}

- (NSString *)currentLocationUrlLocked {
    NSString *ip = AGResolveIfIpv4(_listenIf) ?: _listenIp;
    if (ip.length == 0 || [ip isEqualToString:@"0.0.0.0"]) ip = @"172.20.10.1";
    uint16_t p = (_boundHttpPort > 0) ? _boundHttpPort : _httpPort;
    return [NSString stringWithFormat:@"http://%@:%u/rootDesc.xml", ip, p];
}

- (void)sendSsdpNotifyLocked:(BOOL)alive {
    if (_ssdpFd < 0) return;
    struct sockaddr_in maddr = {0};
    maddr.sin_family = AF_INET;
    maddr.sin_port = htons(AG_SSDP_PORT);
    inet_pton(AF_INET, AG_SSDP_MCAST_ADDR, &maddr.sin_addr);

    NSString *loc = [self currentLocationUrlLocked];
    NSArray<NSString *> *nts = @[
        @"upnp:rootdevice",
        @"urn:schemas-upnp-org:device:InternetGatewayDevice:1",
        @"urn:schemas-upnp-org:service:WANIPConnection:1"
    ];
    for (NSString *nt in nts) {
        NSData *d = AGUpnpSsdpNotifyPacket(alive, loc, nt);
        (void)sendto(_ssdpFd, d.bytes, d.length, MSG_DONTWAIT, (struct sockaddr *)&maddr, sizeof(maddr));
    }
}

- (void)handleSsdpReadableLocked {
    if (_ssdpFd < 0) return;
    char buf[2048];
    struct sockaddr_in from;
    socklen_t fromLen = sizeof(from);
    ssize_t n = recvfrom(_ssdpFd, buf, sizeof(buf) - 1, MSG_DONTWAIT, (struct sockaddr *)&from, &fromLen);
    if (n <= 0) return;
    buf[n] = '\0';

    char fromIpBuf[INET_ADDRSTRLEN] = {0};
    inet_ntop(AF_INET, &from.sin_addr, fromIpBuf, sizeof(fromIpBuf));
    if (!AGIsPeerOnInterfaceSubnet([NSString stringWithUTF8String:fromIpBuf], _listenIf)) return;

    NSString *req = [[NSString alloc] initWithBytes:buf length:(NSUInteger)n encoding:NSUTF8StringEncoding];
    if (!req || ![req hasPrefix:@"M-SEARCH"]) return;

    NSString *st = nil;
    for (NSString *line in [req componentsSeparatedByString:@"\n"]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([[trimmed lowercaseString] hasPrefix:@"st:"]) {
            st = [[trimmed substringFromIndex:3] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            break;
        }
    }
    NSArray<NSString *> *replyTargets = st.length > 0 ? AGUpnpSsdpReplyTargets(st) : nil;
    if (!replyTargets) return;

    NSString *loc = [self currentLocationUrlLocked];
    for (NSString *target in replyTargets) {
        NSData *d = AGUpnpSsdpSearchReplyPacket(loc, target);
        (void)sendto(_ssdpFd, d.bytes, d.length, MSG_DONTWAIT, (struct sockaddr *)&from, fromLen);
        _ssdpReplies++;
    }
}

- (void)handleHttpAcceptLocked {
    if (_httpFd < 0) return;
    struct sockaddr_in cli;
    socklen_t cliLen = sizeof(cli);
    int cfd = accept(_httpFd, (struct sockaddr *)&cli, &cliLen);
    if (cfd < 0) return;

    if (dispatch_semaphore_wait(_httpSem, DISPATCH_TIME_NOW) != 0) {
        close(cfd);
        return;
    }

    int one = 1;
    setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    struct timeval tv = { .tv_sec = 2, .tv_usec = 0 };
    setsockopt(cfd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(cfd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    char cliIpBuf[INET_ADDRSTRLEN] = {0};
    inet_ntop(AF_INET, &cli.sin_addr, cliIpBuf, sizeof(cliIpBuf));
    NSString *peerIp = [NSString stringWithUTF8String:cliIpBuf];
    NSString *listenIf = [_listenIf copy];
    dispatch_semaphore_t sem = _httpSem;
    __weak typeof(self) weakSelf = self;

    dispatch_async(_httpWorkQueue, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf) [strongSelf handleHttpConnection:cfd peerIp:peerIp listenIf:listenIf];
        close(cfd);
        dispatch_semaphore_signal(sem);
    });
}

- (void)sendHttpResponse:(int)fd status:(NSString *)status contentType:(NSString *)ct body:(NSString *)body {
    NSData *resp = AGUpnpHttpResponseData(status, ct, body);
    (void)AGUpnpSendAll(fd, resp.bytes, resp.length);
}

- (void)handleHttpConnection:(int)cfd peerIp:(NSString *)peerIp listenIf:(NSString *)listenIf {
    if (!AGIsPeerOnInterfaceSubnet(peerIp, listenIf)) {
        [self sendHttpResponse:cfd status:@"403 Forbidden" contentType:@"text/plain" body:@"Forbidden"];
        return;
    }

    NSDictionary *req = AGUpnpReadHttpRequest(cfd, kAGUpnpMaxHeaderBytes, kAGUpnpMaxBodyBytes);
    if (!req) return;
    if (req[@"error_status"]) {
        [self sendHttpResponse:cfd status:req[@"error_status"] contentType:@"text/plain" body:req[@"error_body"] ?: @"Error"];
        return;
    }

    NSString *method = req[@"method"];
    NSString *path = req[@"path"];
    if ([method isEqualToString:@"GET"]) {
        if ([path isEqualToString:@"/rootDesc.xml"]) {
            [self sendHttpResponse:cfd status:@"200 OK" contentType:@"text/xml; charset=\"utf-8\"" body:AGUpnpRootDescXml()];
        } else if ([path isEqualToString:@"/WANIPCn.xml"]) {
            [self sendHttpResponse:cfd status:@"200 OK" contentType:@"text/xml; charset=\"utf-8\"" body:AGUpnpWanIpScpdXml()];
        } else {
            [self sendHttpResponse:cfd status:@"404 Not Found" contentType:@"text/plain" body:@"Not Found"];
        }
        return;
    }

    if (![method isEqualToString:@"POST"] || ![path isEqualToString:@"/ctl/IPConn"]) {
        [self sendHttpResponse:cfd status:@"404 Not Found" contentType:@"text/plain" body:@"Not Found"];
        return;
    }

    NSString *soapAction = AGUpnpExtractSoapAction(req[@"headers"]);
    NSString *body = req[@"body"] ?: @"";
    __block NSArray<NSString *> *soapResp = nil;
    dispatch_sync(_queue, ^{
        soapResp = [self executeSoapActionLocked:soapAction body:body peerIp:peerIp];
    });
    if (soapResp.count >= 2) {
        [self sendHttpResponse:cfd status:soapResp[0] contentType:@"text/xml; charset=\"utf-8\"" body:soapResp[1]];
    }
}

- (void)emitEventLocked:(NSString *)eventType data:(NSDictionary *)data {
    void (^cb)(NSString *, NSDictionary *) = self.onEvent;
    if (!cb) return;
    NSDictionary *snap = [data copy];
    dispatch_async(dispatch_get_main_queue(), ^{ cb(eventType, snap); });
}

- (NSArray<NSString *> *)executeSoapActionLocked:(NSString *)soapAction
                                            body:(NSString *)body
                                          peerIp:(NSString *)peerIp {
    _soapRequests++;
    [self pruneExpiredLocked];

    NSArray<NSString *> *(^ok)(NSString *) = ^NSArray<NSString *> *(NSString *inner) {
        return @[@"200 OK", AGUpnpSoapResponseXml(soapAction, inner)];
    };
    NSArray<NSString *> *(^fault)(int, NSString *) = ^NSArray<NSString *> *(int code, NSString *desc) {
        return @[@"500 Internal Server Error", AGUpnpSoapFaultXml(code, desc)];
    };

    if ([soapAction isEqualToString:@"GetExternalIPAddress"]) {
        return ok([NSString stringWithFormat:@"<NewExternalIPAddress>%@</NewExternalIPAddress>", [self resolvedExternalIpLocked]]);
    }

    if ([soapAction isEqualToString:@"GetStatusInfo"]) {
        NSUInteger uptime = (NSUInteger)MAX(0.0, AGUpnpMonotonicSec() - _startedAt);
        return ok([NSString stringWithFormat:@"<NewConnectionStatus>Connected</NewConnectionStatus><NewLastConnectionError>ERROR_NONE</NewLastConnectionError><NewUptime>%lu</NewUptime>", (unsigned long)uptime]);
    }

    if ([soapAction isEqualToString:@"AddPortMapping"]) {
        if (AGExtractXmlTag(body, @"NewRemoteHost").length > 0) return fault(726, @"RemoteHostOnlySupportsWildcard");
        NSString *proto = AGUpnpParseStrictProto(AGExtractXmlTag(body, @"NewProtocol"));
        NSInteger extPort = 0, intPort = 0, dur = 0;
        BOOL extOk = AGUpnpParseStrictInt(AGExtractXmlTag(body, @"NewExternalPort"), &extPort);
        BOOL intOk = AGUpnpParseStrictInt(AGExtractXmlTag(body, @"NewInternalPort"), &intPort);
        NSString *durStr = AGExtractXmlTag(body, @"NewLeaseDuration");
        BOOL durOk = (durStr.length == 0) ? YES : AGUpnpParseStrictInt(durStr, &dur);
        if (!proto || !extOk || !intOk || !durOk || extPort < 1 || extPort > 65535 || intPort < 1 || intPort > 65535 || dur < 0) {
            return fault(402, @"Invalid Args");
        }

        NSString *enStr = [AGExtractXmlTag(body, @"NewEnabled") lowercaseString];
        BOOL mappingEnabled = YES;
        if (enStr.length == 0 || [enStr isEqualToString:@"1"] || [enStr isEqualToString:@"true"]) {
            mappingEnabled = YES;
        } else if ([enStr isEqualToString:@"0"] || [enStr isEqualToString:@"false"]) {
            mappingEnabled = NO;
        } else {
            return fault(402, @"Invalid Args");
        }

        NSString *clientIp = AGExtractXmlTag(body, @"NewInternalClient");
        if (clientIp.length == 0) clientIp = peerIp;
        struct in_addr chk;
        if (inet_pton(AF_INET, clientIp.UTF8String, &chk) != 1) return fault(402, @"Invalid Args");
        if (![peerIp isEqualToString:@"127.0.0.1"] && ![clientIp isEqualToString:peerIp]) {
            return fault(606, @"Action not authorized");
        }

        NSString *key = [NSString stringWithFormat:@"%@:%ld", proto, (long)extPort];
        AGUpnpLease *existing = _leases[key];
        if (existing && (![existing.clientIp isEqualToString:clientIp] ||
                         (![peerIp isEqualToString:@"127.0.0.1"] && ![existing.clientIp isEqualToString:peerIp]))) {
            return fault(718, @"ConflictInMappingEntry");
        }
        if (!existing && _leases.count >= _maxLeases) return fault(501, @"Action Failed (Max Leases)");

        uint32_t life = (dur == 0 || (uint32_t)dur > _maxLifetimeSec) ? _maxLifetimeSec : (uint32_t)dur;
        AGUpnpLease *lease = existing ?: [[AGUpnpLease alloc] init];
        lease.proto = proto;
        lease.extPort = (uint16_t)extPort;
        lease.intPort = (uint16_t)intPort;
        lease.clientIp = clientIp;
        lease.desc = AGExtractXmlTag(body, @"NewPortMappingDescription") ?: @"";
        lease.enabled = mappingEnabled;
        lease.lifetimeSec = life;
        lease.expiresAt = AGUpnpMonotonicSec() + life;
        _leases[key] = lease;

        [self notifyPfLocked];
        [self emitEventLocked:@"upnp.lease" data:@{
            @"action": @"add", @"proto": proto, @"ext_port": @(extPort), @"int_port": @(intPort),
            @"client_ip": clientIp, @"enabled": @(mappingEnabled), @"desc": lease.desc, @"lifetime_sec": @(life)
        }];
        return ok(@"");
    }

    if ([soapAction isEqualToString:@"DeletePortMapping"]) {
        if (AGExtractXmlTag(body, @"NewRemoteHost").length > 0) return fault(726, @"RemoteHostOnlySupportsWildcard");
        NSString *proto = AGUpnpParseStrictProto(AGExtractXmlTag(body, @"NewProtocol"));
        NSInteger extPort = 0;
        if (!proto || !AGUpnpParseStrictInt(AGExtractXmlTag(body, @"NewExternalPort"), &extPort) || extPort < 1 || extPort > 65535) {
            return fault(402, @"Invalid Args");
        }
        NSString *key = [NSString stringWithFormat:@"%@:%ld", proto, (long)extPort];
        AGUpnpLease *existing = _leases[key];
        if (!existing) return fault(714, @"NoSuchEntryInArray");
        if (![peerIp isEqualToString:@"127.0.0.1"] && ![existing.clientIp isEqualToString:peerIp]) {
            return fault(606, @"Action not authorized");
        }
        [_leases removeObjectForKey:key];
        [self notifyPfLocked];
        [self emitEventLocked:@"upnp.lease" data:@{ @"action": @"delete", @"proto": proto, @"ext_port": @(extPort) }];
        return ok(@"");
    }

    if ([soapAction isEqualToString:@"GetSpecificPortMappingEntry"]) {
        if (AGExtractXmlTag(body, @"NewRemoteHost").length > 0) return fault(726, @"RemoteHostOnlySupportsWildcard");
        NSString *proto = AGUpnpParseStrictProto(AGExtractXmlTag(body, @"NewProtocol"));
        NSInteger extPort = 0;
        if (!proto || !AGUpnpParseStrictInt(AGExtractXmlTag(body, @"NewExternalPort"), &extPort) || extPort < 1 || extPort > 65535) {
            return fault(402, @"Invalid Args");
        }
        AGUpnpLease *l = _leases[[NSString stringWithFormat:@"%@:%ld", proto, (long)extPort]];
        if (!l) return fault(714, @"NoSuchEntryInArray");
        NSInteger rem = (NSInteger)MAX(0.0, l.expiresAt - AGUpnpMonotonicSec());
        return ok(AGUpnpSpecificEntryXml(l.intPort, l.clientIp, l.enabled, l.desc, rem));
    }

    if ([soapAction isEqualToString:@"GetGenericPortMappingEntry"]) {
        NSInteger idx = 0;
        if (!AGUpnpParseStrictInt(AGExtractXmlTag(body, @"NewPortMappingIndex"), &idx) || idx < 0) {
            return fault(402, @"Invalid Args");
        }
        NSArray<NSString *> *keys = [_leases.allKeys sortedArrayUsingSelector:@selector(compare:)];
        if ((NSUInteger)idx >= keys.count) return fault(713, @"SpecifiedArrayIndexInvalid");
        AGUpnpLease *l = _leases[keys[(NSUInteger)idx]];
        NSInteger rem = (NSInteger)MAX(0.0, l.expiresAt - AGUpnpMonotonicSec());
        return ok(AGUpnpGenericEntryXml(l.extPort, l.proto, l.intPort, l.clientIp, l.enabled, l.desc, rem));
    }

    return fault(401, @"Invalid Action");
}

- (void)syncPruneTimerLocked {
    BOOL wantTimer = (_enabled && _ssdpFd >= 0 && _leases.count > 0);
    if (wantTimer && !_pruneTimer) {
        __weak typeof(self) weakSelf = self;
        _pruneTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
        dispatch_source_set_timer(_pruneTimer, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), 30 * NSEC_PER_SEC, 2 * NSEC_PER_SEC);
        dispatch_source_set_event_handler(_pruneTimer, ^{ [weakSelf pruneExpiredLocked]; });
        dispatch_resume(_pruneTimer);
    } else if (!wantTimer && _pruneTimer) {
        dispatch_source_cancel(_pruneTimer);
        _pruneTimer = nil;
    }
}

- (void)pruneExpiredLocked {
    NSTimeInterval now = AGUpnpMonotonicSec();
    NSMutableArray<NSString *> *expired = [NSMutableArray array];
    for (NSString *k in _leases) {
        if (_leases[k].expiresAt <= now) [expired addObject:k];
    }
    if (expired.count > 0) {
        [_leases removeObjectsForKeys:expired];
        [self notifyPfLocked];
    } else {
        [self syncPruneTimerLocked];
    }
}

- (void)notifyPfLocked {
    [self syncPruneTimerLocked];
    void (^cb)(NSArray<NSDictionary *> *) = self.onLeasesChanged;
    if (!cb) return;
    NSString *extIf = [self resolvedExternalIfLocked];
    NSMutableArray<NSDictionary *> *pf = [NSMutableArray arrayWithCapacity:_leases.count];
    for (NSString *k in _leases) {
        AGUpnpLease *l = _leases[k];
        if (!l.enabled) continue;
        [pf addObject:@{
            @"enabled": @YES, @"in_iface": extIf, @"proto": l.proto,
            @"listen_port": @(l.extPort), @"target_ip": l.clientIp, @"target_port": @(l.intPort)
        }];
    }
    NSArray *snapshot = [pf copy];
    dispatch_async(dispatch_get_main_queue(), ^{ cb(snapshot); });
}

- (NSDictionary *)status {
    __block NSDictionary *res = nil;
    dispatch_sync(_queue, ^{
        [self pruneExpiredLocked];
        NSTimeInterval now = AGUpnpMonotonicSec();
        NSMutableArray<NSDictionary *> *list = [NSMutableArray arrayWithCapacity:_leases.count];
        for (NSString *k in [_leases.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            AGUpnpLease *l = _leases[k];
            NSInteger rem = (NSInteger)MAX(0.0, l.expiresAt - now);
            [list addObject:@{
                @"proto": l.proto, @"ext_port": @(l.extPort), @"int_port": @(l.intPort),
                @"client_ip": l.clientIp, @"enabled": @(l.enabled),
                @"desc": l.desc ?: @"", @"remaining_sec": @(rem)
            }];
        }
        res = @{
            @"enabled": @(_enabled),
            @"active": @(atomic_load(&_active)),
            @"listen_if": _listenIf ?: @"bridge100",
            @"external_if": [self resolvedExternalIfLocked],
            @"external_ip": [self resolvedExternalIpLocked],
            @"http_port": @((_boundHttpPort > 0 && _httpFd >= 0) ? _boundHttpPort : _httpPort),
            @"location": (_httpFd >= 0) ? [self currentLocationUrlLocked] : @"",
            @"max_leases": @(_maxLeases),
            @"max_lifetime_sec": @(_maxLifetimeSec),
            @"lease_count": @(list.count),
            @"ssdp_replies": @(_ssdpReplies),
            @"soap_requests": @(_soapRequests),
            @"last_error": _lastError ?: @"",
            @"leases": list
        };
    });
    return res;
}

@end
