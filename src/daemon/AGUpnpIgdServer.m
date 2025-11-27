#import "AGUpnpIgdServer.h"
#import "AGConfig.h"
#import "AGLog.h"
#import <arpa/inet.h>
#import <errno.h>
#import <net/if.h>
#import <netinet/in.h>
#import <sys/socket.h>
#import <sys/time.h>
#import <unistd.h>

#define AG_SSDP_MCAST_ADDR "239.255.255.250"
#define AG_SSDP_PORT 1900
#define AG_UPNP_UDN "uuid:41697247-6174-6549-4744-000000000001"

@interface AGUpnpLease : NSObject
@property (nonatomic, copy) NSString *proto;         // @"tcp" or @"udp"
@property (nonatomic, assign) uint16_t extPort;
@property (nonatomic, assign) uint16_t intPort;
@property (nonatomic, copy) NSString *clientIp;
@property (nonatomic, copy) NSString *desc;
@property (nonatomic, assign) uint32_t lifetimeSec;
@property (nonatomic, assign) NSTimeInterval expiresAt;
@end

@implementation AGUpnpLease
@end

static NSString *AGExtractXmlTag(NSString *xml, NSString *tag) {
    if (xml.length == 0 || tag.length == 0) return @"";
    // Match <Tag ...>value</Tag> or <ns:Tag ...>value</ns:Tag> case-insensitively
    NSString *pattern = [NSString stringWithFormat:@"<(?:[A-Za-z0-9_\\-]+:)?%@\\b[^>]*>(.*?)</(?:[A-Za-z0-9_\\-]+:)?%@>", tag, tag];
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern
                                                                        options:NSRegularExpressionCaseInsensitive | NSRegularExpressionDotMatchesLineSeparators
                                                                          error:nil];
    NSTextCheckingResult *m = [re firstMatchInString:xml options:0 range:NSMakeRange(0, xml.length)];
    if (!m || m.numberOfRanges < 2) return @"";
    NSString *val = [xml substringWithRange:[m rangeAtIndex:1]];
    return [val stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *AGXmlEscape(NSString *s) {
    if (!s) return @"";
    NSMutableString *out = [s mutableCopy];
    [out replaceOccurrencesOfString:@"&" withString:@"&amp;" options:0 range:NSMakeRange(0, out.length)];
    [out replaceOccurrencesOfString:@"<" withString:@"&lt;" options:0 range:NSMakeRange(0, out.length)];
    [out replaceOccurrencesOfString:@">" withString:@"&gt;" options:0 range:NSMakeRange(0, out.length)];
    return out;
}

static NSString *AGResolveIfIpv4(NSString *ifname) {
    if (ifname.length == 0) return nil;
    for (NSDictionary *info in AGListInterfaces()) {
        if ([info[@"name"] isEqualToString:ifname] && [info[@"ipv4"] length] > 0) {
            return info[@"ipv4"];
        }
    }
    return nil;
}

@implementation AGUpnpIgdServer {
    dispatch_queue_t _queue;
    BOOL _enabled;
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
        _ssdpFd = -1;
        _httpFd = -1;
        _listenIf = @"bridge100";
        _externalIf = @"auto";
        _httpPort = 5352;
        _boundHttpPort = 0;
        _maxLeases = 64;
        _maxLifetimeSec = 7200;
        _leases = [NSMutableDictionary dictionary];
        _lastError = @"";
    }
    return self;
}

- (void)dealloc {
    [self stop];
}

- (BOOL)active {
    return (_ssdpFd >= 0 && _httpFd >= 0);
}

- (void)applyConfig:(NSDictionary *)config {
    dispatch_sync(_queue, ^{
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

        BOOL needRestart = (wantEnabled != _enabled) ||
                           ![wantListen isEqualToString:_listenIf] ||
                           (uint16_t)wantPort != _httpPort;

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
    if (_externalIf.length > 0 && ![_externalIf isEqualToString:@"auto"]) {
        return _externalIf;
    }
    NSDictionary *cfg = AGConfigLoad();
    NSString *up = AGResolveUplinkInterface(cfg);
    if (up.length > 0) return up;
    return @"en0";
}

- (NSString *)resolvedExternalIpLocked {
    NSString *extIf = [self resolvedExternalIfLocked];
    NSString *ip = AGResolveIfIpv4(extIf);
    return ip ?: @"0.0.0.0";
}

- (void)startLocked {
    _lastError = @"";
    NSString *ip = AGResolveIfIpv4(_listenIf);
    if (ip.length == 0) {
        // Bind on 0.0.0.0 if listen_if has no IPv4 yet, fallback to 172.20.10.1 for bridge100
        ip = [_listenIf isEqualToString:@"bridge100"] ? @"172.20.10.1" : @"0.0.0.0";
    }
    _listenIp = ip;

    // 1. Open HTTP/SOAP TCP listener
    int hfd = socket(AF_INET, SOCK_STREAM, 0);
    if (hfd < 0) {
        _lastError = [NSString stringWithFormat:@"http socket failed: %s", strerror(errno)];
        AGLog(@"UPnP IGD: %@", _lastError);
        return;
    }
    int one = 1;
    setsockopt(hfd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    setsockopt(hfd, SOL_SOCKET, SO_REUSEPORT, &one, sizeof(one));

    struct sockaddr_in haddr;
    memset(&haddr, 0, sizeof(haddr));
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
    if (getsockname(hfd, (struct sockaddr *)&actualAddr, &actualLen) == 0) {
        _boundHttpPort = ntohs(actualAddr.sin_port);
    } else {
        _boundHttpPort = _httpPort;
    }

    // 2. Open SSDP UDP 1900 multicast socket
    int sfd = socket(AF_INET, SOCK_DGRAM, 0);
    if (sfd < 0) {
        _lastError = [NSString stringWithFormat:@"ssdp socket failed: %s", strerror(errno)];
        AGLog(@"UPnP IGD: %@", _lastError);
        close(hfd);
        return;
    }
    setsockopt(sfd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    setsockopt(sfd, SOL_SOCKET, SO_REUSEPORT, &one, sizeof(one));

    struct sockaddr_in saddr;
    memset(&saddr, 0, sizeof(saddr));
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

    struct ip_mreq mreq;
    memset(&mreq, 0, sizeof(mreq));
    inet_pton(AF_INET, AG_SSDP_MCAST_ADDR, &mreq.imr_multiaddr);
    if (inet_pton(AF_INET, _listenIp.UTF8String, &mreq.imr_interface) != 1) {
        mreq.imr_interface.s_addr = INADDR_ANY;
    }
    if (setsockopt(sfd, IPPROTO_IP, IP_ADD_MEMBERSHIP, &mreq, sizeof(mreq)) != 0) {
        // Fallback to INADDR_ANY membership if listen_if isn't active yet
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
    _startedAt = [[NSDate date] timeIntervalSince1970];

    __weak typeof(self) weakSelf = self;
    _ssdpSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)_ssdpFd, 0, _queue);
    dispatch_source_set_event_handler(_ssdpSource, ^{
        [weakSelf handleSsdpReadableLocked];
    });
    dispatch_resume(_ssdpSource);

    _httpSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)_httpFd, 0, _queue);
    dispatch_source_set_event_handler(_httpSource, ^{
        [weakSelf handleHttpAcceptLocked];
    });
    dispatch_resume(_httpSource);

    [self syncPruneTimerLocked];
    [self sendSsdpNotifyLocked:YES];
    AGLog(@"UPnP IGD started on %@ (%@:%u, ext=%@)", _listenIf, _listenIp, _httpPort, _externalIf);
}

- (void)stopLocked {
    if (_ssdpFd >= 0) {
        [self sendSsdpNotifyLocked:NO];
    }
    if (_pruneTimer) {
        dispatch_source_cancel(_pruneTimer);
        _pruneTimer = nil;
    }
    if (_ssdpSource) {
        dispatch_source_cancel(_ssdpSource);
        _ssdpSource = nil;
    }
    if (_httpSource) {
        dispatch_source_cancel(_httpSource);
        _httpSource = nil;
    }
    if (_ssdpFd >= 0) {
        close(_ssdpFd);
        _ssdpFd = -1;
    }
    if (_httpFd >= 0) {
        close(_httpFd);
        _httpFd = -1;
    }
}

- (NSString *)currentLocationUrlLocked {
    NSString *ip = AGResolveIfIpv4(_listenIf) ?: _listenIp;
    if (ip.length == 0 || [ip isEqualToString:@"0.0.0.0"]) ip = @"172.20.10.1";
    uint16_t p = (_boundHttpPort > 0) ? _boundHttpPort : _httpPort;
    return [NSString stringWithFormat:@"http://%@:%u/rootDesc.xml", ip, p];
}

- (void)sendSsdpNotifyLocked:(BOOL)alive {
    if (_ssdpFd < 0) return;
    struct sockaddr_in maddr;
    memset(&maddr, 0, sizeof(maddr));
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
        NSString *msg;
        if (alive) {
            msg = [NSString stringWithFormat:
                   @"NOTIFY * HTTP/1.1\r\n"
                   @"HOST: 239.255.255.250:1900\r\n"
                   @"CACHE-CONTROL: max-age=1800\r\n"
                   @"LOCATION: %@\r\n"
                   @"NT: %@\r\n"
                   @"NTS: ssdp:alive\r\n"
                   @"SERVER: iOS/17 UPnP/1.0 AirGate/0.2\r\n"
                   @"USN: %s::%@\r\n\r\n", loc, nt, AG_UPNP_UDN, nt];
        } else {
            msg = [NSString stringWithFormat:
                   @"NOTIFY * HTTP/1.1\r\n"
                   @"HOST: 239.255.255.250:1900\r\n"
                   @"NT: %@\r\n"
                   @"NTS: ssdp:byebye\r\n"
                   @"USN: %s::%@\r\n\r\n", nt, AG_UPNP_UDN, nt];
        }
        NSData *d = [msg dataUsingEncoding:NSUTF8StringEncoding];
        (void)sendto(_ssdpFd, d.bytes, d.length, 0, (struct sockaddr *)&maddr, sizeof(maddr));
    }
}

- (void)handleSsdpReadableLocked {
    if (_ssdpFd < 0) return;
    char buf[2048];
    struct sockaddr_in from;
    socklen_t fromLen = sizeof(from);
    ssize_t n = recvfrom(_ssdpFd, buf, sizeof(buf) - 1, 0, (struct sockaddr *)&from, &fromLen);
    if (n <= 0) return;
    buf[n] = '\0';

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
    if (st.length == 0) return;

    NSArray<NSString *> *replyTargets = nil;
    if ([st isEqualToString:@"ssdp:all"]) {
        replyTargets = @[
            @"upnp:rootdevice",
            @"urn:schemas-upnp-org:device:InternetGatewayDevice:1",
            @"urn:schemas-upnp-org:service:WANIPConnection:1"
        ];
    } else if ([st isEqualToString:@"upnp:rootdevice"] ||
               [st isEqualToString:@"urn:schemas-upnp-org:device:InternetGatewayDevice:1"] ||
               [st isEqualToString:@"urn:schemas-upnp-org:device:WANDevice:1"] ||
               [st isEqualToString:@"urn:schemas-upnp-org:device:WANConnectionDevice:1"] ||
               [st isEqualToString:@"urn:schemas-upnp-org:service:WANIPConnection:1"] ||
               [st isEqualToString:@"urn:schemas-upnp-org:service:WANCommonInterfaceConfig:1"] ||
               [st isEqualToString:@AG_UPNP_UDN]) {
        replyTargets = @[st];
    } else {
        return;
    }

    NSString *loc = [self currentLocationUrlLocked];
    for (NSString *target in replyTargets) {
        NSString *usn = [target isEqualToString:@AG_UPNP_UDN]
                        ? @AG_UPNP_UDN
                        : [NSString stringWithFormat:@"%s::%@", AG_UPNP_UDN, target];
        NSString *resp = [NSString stringWithFormat:
                          @"HTTP/1.1 200 OK\r\n"
                          @"CACHE-CONTROL: max-age=1800\r\n"
                          @"EXT:\r\n"
                          @"LOCATION: %@\r\n"
                          @"SERVER: iOS/17 UPnP/1.0 AirGate/0.2\r\n"
                          @"ST: %@\r\n"
                          @"USN: %@\r\n\r\n", loc, target, usn];
        NSData *d = [resp dataUsingEncoding:NSUTF8StringEncoding];
        (void)sendto(_ssdpFd, d.bytes, d.length, 0, (struct sockaddr *)&from, fromLen);
        _ssdpReplies++;
    }
}

- (void)handleHttpAcceptLocked {
    if (_httpFd < 0) return;
    struct sockaddr_in cli;
    socklen_t cliLen = sizeof(cli);
    int cfd = accept(_httpFd, (struct sockaddr *)&cli, &cliLen);
    if (cfd < 0) return;

    struct timeval tv = { .tv_sec = 2, .tv_usec = 0 };
    setsockopt(cfd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(cfd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    char cliIpBuf[INET_ADDRSTRLEN] = {0};
    inet_ntop(AF_INET, &cli.sin_addr, cliIpBuf, sizeof(cliIpBuf));
    NSString *peerIp = [NSString stringWithUTF8String:cliIpBuf];

    NSMutableData *raw = [NSMutableData data];
    char chunk[4096];
    NSUInteger expectedTotal = 0;
    NSRange headerEnd = NSMakeRange(NSNotFound, 0);

    while (raw.length < 32768) {
        ssize_t n = recv(cfd, chunk, sizeof(chunk), 0);
        if (n <= 0) break;
        [raw appendBytes:chunk length:(NSUInteger)n];
        if (headerEnd.location == NSNotFound) {
            NSData *sep = [@"\r\n\r\n" dataUsingEncoding:NSUTF8StringEncoding];
            headerEnd = [raw rangeOfData:sep options:0 range:NSMakeRange(0, raw.length)];
            if (headerEnd.location != NSNotFound) {
                NSString *hdrs = [[NSString alloc] initWithBytes:raw.bytes length:headerEnd.location encoding:NSUTF8StringEncoding] ?: @"";
                NSUInteger contentLen = 0;
                for (NSString *line in [hdrs componentsSeparatedByString:@"\r\n"]) {
                    if ([[line lowercaseString] hasPrefix:@"content-length:"]) {
                        contentLen = (NSUInteger)[[[line substringFromIndex:15] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] integerValue];
                    }
                }
                expectedTotal = headerEnd.location + 4 + contentLen;
            }
        }
        if (expectedTotal > 0 && raw.length >= expectedTotal) break;
    }

    if (headerEnd.location != NSNotFound) {
        NSString *hdrs = [[NSString alloc] initWithBytes:raw.bytes length:headerEnd.location encoding:NSUTF8StringEncoding] ?: @"";
        NSUInteger bodyOff = headerEnd.location + 4;
        NSString *body = (raw.length > bodyOff)
                         ? ([[NSString alloc] initWithBytes:(const uint8_t *)raw.bytes + bodyOff length:(raw.length - bodyOff) encoding:NSUTF8StringEncoding] ?: @"")
                         : @"";
        [self dispatchHttpRequestLocked:hdrs body:body peerIp:peerIp fd:cfd];
    }
    close(cfd);
}

- (void)sendHttpResponse:(int)fd status:(NSString *)status contentType:(NSString *)ct body:(NSString *)body {
    NSData *bodyData = [body dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
    NSString *hdr = [NSString stringWithFormat:
                     @"HTTP/1.1 %@\r\n"
                     @"Content-Type: %@\r\n"
                     @"Content-Length: %lu\r\n"
                     @"Connection: close\r\n"
                     @"Server: iOS/17 UPnP/1.0 AirGate/0.2\r\n\r\n",
                     status, ct, (unsigned long)bodyData.length];
    NSData *hdrData = [hdr dataUsingEncoding:NSUTF8StringEncoding];
    (void)send(fd, hdrData.bytes, hdrData.length, 0);
    if (bodyData.length > 0) (void)send(fd, bodyData.bytes, bodyData.length, 0);
}

- (NSString *)rootDescXmlLocked {
    return [NSString stringWithFormat:
            @"<?xml version=\"1.0\"?>\n"
            @"<root xmlns=\"urn:schemas-upnp-org:device-1-0\">\n"
            @"  <specVersion><major>1</major><minor>0</minor></specVersion>\n"
            @"  <device>\n"
            @"    <deviceType>urn:schemas-upnp-org:device:InternetGatewayDevice:1</deviceType>\n"
            @"    <friendlyName>AirGate Gateway</friendlyName>\n"
            @"    <manufacturer>AirGate</manufacturer>\n"
            @"    <modelName>AirGate IGD</modelName>\n"
            @"    <UDN>%s</UDN>\n"
            @"    <deviceList>\n"
            @"      <device>\n"
            @"        <deviceType>urn:schemas-upnp-org:device:WANDevice:1</deviceType>\n"
            @"        <friendlyName>WANDevice</friendlyName>\n"
            @"        <UDN>%s-wan</UDN>\n"
            @"        <deviceList>\n"
            @"          <device>\n"
            @"            <deviceType>urn:schemas-upnp-org:device:WANConnectionDevice:1</deviceType>\n"
            @"            <friendlyName>WANConnectionDevice</friendlyName>\n"
            @"            <UDN>%s-wancd</UDN>\n"
            @"            <serviceList>\n"
            @"              <service>\n"
            @"                <serviceType>urn:schemas-upnp-org:service:WANIPConnection:1</serviceType>\n"
            @"                <serviceId>urn:upnp-org:serviceId:WANIPConn1</serviceId>\n"
            @"                <controlURL>/ctl/IPConn</controlURL>\n"
            @"                <eventSubURL>/evt/IPConn</eventSubURL>\n"
            @"                <SCPDURL>/WANIPCn.xml</SCPDURL>\n"
            @"              </service>\n"
            @"            </serviceList>\n"
            @"          </device>\n"
            @"        </deviceList>\n"
            @"      </device>\n"
            @"    </deviceList>\n"
            @"  </device>\n"
            @"</root>\n", AG_UPNP_UDN, AG_UPNP_UDN, AG_UPNP_UDN];
}

- (NSString *)wanIpScpdXml {
    return @"<?xml version=\"1.0\"?>\n"
           @"<scpd xmlns=\"urn:schemas-upnp-org:service-1-0\">\n"
           @"  <specVersion><major>1</major><minor>0</minor></specVersion>\n"
           @"  <actionList>\n"
           @"    <action><name>GetExternalIPAddress</name><argumentList><argument><name>NewExternalIPAddress</name><direction>out</direction><relatedStateVariable>ExternalIPAddress</relatedStateVariable></argument></argumentList></action>\n"
           @"    <action><name>GetStatusInfo</name><argumentList><argument><name>NewConnectionStatus</name><direction>out</direction><relatedStateVariable>ConnectionStatus</relatedStateVariable></argument><argument><name>NewLastConnectionError</name><direction>out</direction><relatedStateVariable>LastConnectionError</relatedStateVariable></argument><argument><name>NewUptime</name><direction>out</direction><relatedStateVariable>Uptime</relatedStateVariable></argument></argumentList></action>\n"
           @"    <action><name>AddPortMapping</name><argumentList><argument><name>NewRemoteHost</name><direction>in</direction><relatedStateVariable>RemoteHost</relatedStateVariable></argument><argument><name>NewExternalPort</name><direction>in</direction><relatedStateVariable>ExternalPort</relatedStateVariable></argument><argument><name>NewProtocol</name><direction>in</direction><relatedStateVariable>PortMappingProtocol</relatedStateVariable></argument><argument><name>NewInternalPort</name><direction>in</direction><relatedStateVariable>InternalPort</relatedStateVariable></argument><argument><name>NewInternalClient</name><direction>in</direction><relatedStateVariable>InternalClient</relatedStateVariable></argument><argument><name>NewEnabled</name><direction>in</direction><relatedStateVariable>PortMappingEnabled</relatedStateVariable></argument><argument><name>NewPortMappingDescription</name><direction>in</direction><relatedStateVariable>PortMappingDescription</relatedStateVariable></argument><argument><name>NewLeaseDuration</name><direction>in</direction><relatedStateVariable>PortMappingLeaseDuration</relatedStateVariable></argument></argumentList></action>\n"
           @"    <action><name>DeletePortMapping</name><argumentList><argument><name>NewRemoteHost</name><direction>in</direction><relatedStateVariable>RemoteHost</relatedStateVariable></argument><argument><name>NewExternalPort</name><direction>in</direction><relatedStateVariable>ExternalPort</relatedStateVariable></argument><argument><name>NewProtocol</name><direction>in</direction><relatedStateVariable>PortMappingProtocol</relatedStateVariable></argument></argumentList></action>\n"
           @"    <action><name>GetSpecificPortMappingEntry</name><argumentList><argument><name>NewRemoteHost</name><direction>in</direction><relatedStateVariable>RemoteHost</relatedStateVariable></argument><argument><name>NewExternalPort</name><direction>in</direction><relatedStateVariable>ExternalPort</relatedStateVariable></argument><argument><name>NewProtocol</name><direction>in</direction><relatedStateVariable>PortMappingProtocol</relatedStateVariable></argument><argument><name>NewInternalPort</name><direction>out</direction><relatedStateVariable>InternalPort</relatedStateVariable></argument><argument><name>NewInternalClient</name><direction>out</direction><relatedStateVariable>InternalClient</relatedStateVariable></argument><argument><name>NewEnabled</name><direction>out</direction><relatedStateVariable>PortMappingEnabled</relatedStateVariable></argument><argument><name>NewPortMappingDescription</name><direction>out</direction><relatedStateVariable>PortMappingDescription</relatedStateVariable></argument><argument><name>NewLeaseDuration</name><direction>out</direction><relatedStateVariable>PortMappingLeaseDuration</relatedStateVariable></argument></argumentList></action>\n"
           @"    <action><name>GetGenericPortMappingEntry</name><argumentList><argument><name>NewPortMappingIndex</name><direction>in</direction><relatedStateVariable>PortMappingNumberOfEntries</relatedStateVariable></argument><argument><name>NewRemoteHost</name><direction>out</direction><relatedStateVariable>RemoteHost</relatedStateVariable></argument><argument><name>NewExternalPort</name><direction>out</direction><relatedStateVariable>ExternalPort</relatedStateVariable></argument><argument><name>NewProtocol</name><direction>out</direction><relatedStateVariable>PortMappingProtocol</relatedStateVariable></argument><argument><name>NewInternalPort</name><direction>out</direction><relatedStateVariable>InternalPort</relatedStateVariable></argument><argument><name>NewInternalClient</name><direction>out</direction><relatedStateVariable>InternalClient</relatedStateVariable></argument><argument><name>NewEnabled</name><direction>out</direction><relatedStateVariable>PortMappingEnabled</relatedStateVariable></argument><argument><name>NewPortMappingDescription</name><direction>out</direction><relatedStateVariable>PortMappingDescription</relatedStateVariable></argument><argument><name>NewLeaseDuration</name><direction>out</direction><relatedStateVariable>PortMappingLeaseDuration</relatedStateVariable></argument></argumentList></action>\n"
           @"  </actionList>\n"
           @"</scpd>\n";
}

- (void)sendSoapResponse:(int)fd action:(NSString *)action innerXml:(NSString *)inner {
    NSString *xml = [NSString stringWithFormat:
                     @"<?xml version=\"1.0\"?>\n"
                     @"<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">"
                     @"<s:Body><u:%@Response xmlns:u=\"urn:schemas-upnp-org:service:WANIPConnection:1\">%@</u:%@Response></s:Body>"
                     @"</s:Envelope>\n", action, inner ?: @"", action];
    [self sendHttpResponse:fd status:@"200 OK" contentType:@"text/xml; charset=\"utf-8\"" body:xml];
}

- (void)sendSoapFault:(int)fd code:(int)code desc:(NSString *)desc {
    NSString *xml = [NSString stringWithFormat:
                     @"<?xml version=\"1.0\"?>\n"
                     @"<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">"
                     @"<s:Body><s:Fault><faultcode>s:Client</faultcode><faultstring>UPnPError</faultstring>"
                     @"<detail><UPnPError xmlns=\"urn:schemas-upnp-org:control-1-0\"><errorCode>%d</errorCode><errorDescription>%@</errorDescription></UPnPError></detail>"
                     @"</s:Fault></s:Body></s:Envelope>\n", code, AGXmlEscape(desc)];
    [self sendHttpResponse:fd status:@"500 Internal Server Error" contentType:@"text/xml; charset=\"utf-8\"" body:xml];
}

- (void)dispatchHttpRequestLocked:(NSString *)headers body:(NSString *)body peerIp:(NSString *)peerIp fd:(int)fd {
    NSArray<NSString *> *lines = [headers componentsSeparatedByString:@"\r\n"];
    if (lines.count == 0) return;
    NSArray<NSString *> *reqParts = [lines[0] componentsSeparatedByString:@" "];
    if (reqParts.count < 2) return;
    NSString *method = reqParts[0];
    NSString *path = reqParts[1];

    if ([method isEqualToString:@"GET"]) {
        if ([path isEqualToString:@"/rootDesc.xml"]) {
            [self sendHttpResponse:fd status:@"200 OK" contentType:@"text/xml; charset=\"utf-8\"" body:[self rootDescXmlLocked]];
        } else if ([path isEqualToString:@"/WANIPCn.xml"]) {
            [self sendHttpResponse:fd status:@"200 OK" contentType:@"text/xml; charset=\"utf-8\"" body:[self wanIpScpdXml]];
        } else {
            [self sendHttpResponse:fd status:@"404 Not Found" contentType:@"text/plain" body:@"Not Found"];
        }
        return;
    }

    if (![method isEqualToString:@"POST"] || ![path isEqualToString:@"/ctl/IPConn"]) {
        [self sendHttpResponse:fd status:@"404 Not Found" contentType:@"text/plain" body:@"Not Found"];
        return;
    }

    _soapRequests++;
    NSString *soapAction = @"";
    for (NSString *line in lines) {
        if ([[line lowercaseString] hasPrefix:@"soapaction:"]) {
            soapAction = [[line substringFromIndex:11] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" \t\""]];
            NSRange hash = [soapAction rangeOfString:@"#"];
            if (hash.location != NSNotFound) {
                soapAction = [soapAction substringFromIndex:hash.location + 1];
            }
            break;
        }
    }

    [self pruneExpiredLocked];

    if ([soapAction isEqualToString:@"GetExternalIPAddress"]) {
        NSString *extIp = [self resolvedExternalIpLocked];
        [self sendSoapResponse:fd action:soapAction innerXml:[NSString stringWithFormat:@"<NewExternalIPAddress>%@</NewExternalIPAddress>", extIp]];
        return;
    }

    if ([soapAction isEqualToString:@"GetStatusInfo"]) {
        NSUInteger uptime = (NSUInteger)MAX(0, [[NSDate date] timeIntervalSince1970] - _startedAt);
        NSString *inner = [NSString stringWithFormat:@"<NewConnectionStatus>Connected</NewConnectionStatus><NewLastConnectionError>ERROR_NONE</NewLastConnectionError><NewUptime>%lu</NewUptime>", (unsigned long)uptime];
        [self sendSoapResponse:fd action:soapAction innerXml:inner];
        return;
    }

    if ([soapAction isEqualToString:@"AddPortMapping"]) {
        NSString *proto = [[AGExtractXmlTag(body, @"NewProtocol") lowercaseString] isEqualToString:@"udp"] ? @"udp" : @"tcp";
        NSInteger extPort = [AGExtractXmlTag(body, @"NewExternalPort") integerValue];
        NSInteger intPort = [AGExtractXmlTag(body, @"NewInternalPort") integerValue];
        NSString *clientIp = AGExtractXmlTag(body, @"NewInternalClient");
        if (clientIp.length == 0) clientIp = peerIp;
        NSString *desc = AGExtractXmlTag(body, @"NewPortMappingDescription");
        NSInteger dur = [AGExtractXmlTag(body, @"NewLeaseDuration") integerValue];

        struct in_addr chk;
        if (extPort < 1 || extPort > 65535 || intPort < 1 || intPort > 65535 || inet_pton(AF_INET, clientIp.UTF8String, &chk) != 1) {
            [self sendSoapFault:fd code:402 desc:@"Invalid Args"];
            return;
        }

        NSString *key = [NSString stringWithFormat:@"%@:%ld", proto, (long)extPort];
        AGUpnpLease *existing = _leases[key];
        if (existing && ![existing.clientIp isEqualToString:clientIp]) {
            [self sendSoapFault:fd code:718 desc:@"ConflictInMappingEntry"];
            return;
        }
        if (!existing && _leases.count >= _maxLeases) {
            [self sendSoapFault:fd code:501 desc:@"Action Failed (Max Leases)"];
            return;
        }

        uint32_t life = (dur <= 0 || (uint32_t)dur > _maxLifetimeSec) ? _maxLifetimeSec : (uint32_t)dur;
        AGUpnpLease *lease = existing ?: [[AGUpnpLease alloc] init];
        lease.proto = proto;
        lease.extPort = (uint16_t)extPort;
        lease.intPort = (uint16_t)intPort;
        lease.clientIp = clientIp;
        lease.desc = desc ?: @"";
        lease.lifetimeSec = life;
        lease.expiresAt = [[NSDate date] timeIntervalSince1970] + life;
        _leases[key] = lease;

        [self notifyPfLocked];
        if (self.onEvent) {
            self.onEvent(@"upnp.lease", @{
                @"action": @"add",
                @"proto": proto,
                @"ext_port": @(extPort),
                @"int_port": @(intPort),
                @"client_ip": clientIp,
                @"desc": lease.desc,
                @"lifetime_sec": @(life)
            });
        }
        [self sendSoapResponse:fd action:soapAction innerXml:@""];
        return;
    }

    if ([soapAction isEqualToString:@"DeletePortMapping"]) {
        NSString *proto = [[AGExtractXmlTag(body, @"NewProtocol") lowercaseString] isEqualToString:@"udp"] ? @"udp" : @"tcp";
        NSInteger extPort = [AGExtractXmlTag(body, @"NewExternalPort") integerValue];
        NSString *key = [NSString stringWithFormat:@"%@:%ld", proto, (long)extPort];
        AGUpnpLease *existing = _leases[key];
        if (!existing) {
            [self sendSoapFault:fd code:714 desc:@"NoSuchEntryInArray"];
            return;
        }
        [_leases removeObjectForKey:key];
        [self notifyPfLocked];
        if (self.onEvent) {
            self.onEvent(@"upnp.lease", @{
                @"action": @"delete",
                @"proto": proto,
                @"ext_port": @(extPort)
            });
        }
        [self sendSoapResponse:fd action:soapAction innerXml:@""];
        return;
    }

    if ([soapAction isEqualToString:@"GetSpecificPortMappingEntry"]) {
        NSString *proto = [[AGExtractXmlTag(body, @"NewProtocol") lowercaseString] isEqualToString:@"udp"] ? @"udp" : @"tcp";
        NSInteger extPort = [AGExtractXmlTag(body, @"NewExternalPort") integerValue];
        NSString *key = [NSString stringWithFormat:@"%@:%ld", proto, (long)extPort];
        AGUpnpLease *l = _leases[key];
        if (!l) {
            [self sendSoapFault:fd code:714 desc:@"NoSuchEntryInArray"];
            return;
        }
        NSInteger rem = (NSInteger)MAX(0, l.expiresAt - [[NSDate date] timeIntervalSince1970]);
        NSString *inner = [NSString stringWithFormat:
                           @"<NewInternalPort>%u</NewInternalPort>"
                           @"<NewInternalClient>%@</NewInternalClient>"
                           @"<NewEnabled>1</NewEnabled>"
                           @"<NewPortMappingDescription>%@</NewPortMappingDescription>"
                           @"<NewLeaseDuration>%ld</NewLeaseDuration>",
                           l.intPort, l.clientIp, AGXmlEscape(l.desc), (long)rem];
        [self sendSoapResponse:fd action:soapAction innerXml:inner];
        return;
    }

    if ([soapAction isEqualToString:@"GetGenericPortMappingEntry"]) {
        NSInteger idx = [AGExtractXmlTag(body, @"NewPortMappingIndex") integerValue];
        NSArray<NSString *> *keys = [_leases.allKeys sortedArrayUsingSelector:@selector(compare:)];
        if (idx < 0 || (NSUInteger)idx >= keys.count) {
            [self sendSoapFault:fd code:713 desc:@"SpecifiedArrayIndexInvalid"];
            return;
        }
        AGUpnpLease *l = _leases[keys[(NSUInteger)idx]];
        NSInteger rem = (NSInteger)MAX(0, l.expiresAt - [[NSDate date] timeIntervalSince1970]);
        NSString *inner = [NSString stringWithFormat:
                           @"<NewRemoteHost></NewRemoteHost>"
                           @"<NewExternalPort>%u</NewExternalPort>"
                           @"<NewProtocol>%@</NewProtocol>"
                           @"<NewInternalPort>%u</NewInternalPort>"
                           @"<NewInternalClient>%@</NewInternalClient>"
                           @"<NewEnabled>1</NewEnabled>"
                           @"<NewPortMappingDescription>%@</NewPortMappingDescription>"
                           @"<NewLeaseDuration>%ld</NewLeaseDuration>",
                           l.extPort, [l.proto uppercaseString], l.intPort, l.clientIp, AGXmlEscape(l.desc), (long)rem];
        [self sendSoapResponse:fd action:soapAction innerXml:inner];
        return;
    }

    [self sendSoapFault:fd code:401 desc:@"Invalid Action"];
}

- (void)syncPruneTimerLocked {
    BOOL wantTimer = (_enabled && _ssdpFd >= 0 && _leases.count > 0);
    if (wantTimer && !_pruneTimer) {
        __weak typeof(self) weakSelf = self;
        _pruneTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
        dispatch_source_set_timer(_pruneTimer, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), 30 * NSEC_PER_SEC, 2 * NSEC_PER_SEC);
        dispatch_source_set_event_handler(_pruneTimer, ^{
            [weakSelf pruneExpiredLocked];
        });
        dispatch_resume(_pruneTimer);
    } else if (!wantTimer && _pruneTimer) {
        dispatch_source_cancel(_pruneTimer);
        _pruneTimer = nil;
    }
}

- (void)pruneExpiredLocked {
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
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
    if (!self.onLeasesChanged) return;
    NSString *extIf = [self resolvedExternalIfLocked];
    NSMutableArray<NSDictionary *> *pf = [NSMutableArray arrayWithCapacity:_leases.count];
    for (NSString *k in _leases) {
        AGUpnpLease *l = _leases[k];
        [pf addObject:@{
            @"enabled": @YES,
            @"in_iface": extIf,
            @"proto": l.proto,
            @"listen_port": @(l.extPort),
            @"target_ip": l.clientIp,
            @"target_port": @(l.intPort)
        }];
    }
    self.onLeasesChanged([pf copy]);
}

- (NSDictionary *)status {
    __block NSDictionary *res = nil;
    dispatch_sync(_queue, ^{
        [self pruneExpiredLocked];
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        NSMutableArray<NSDictionary *> *list = [NSMutableArray arrayWithCapacity:_leases.count];
        for (NSString *k in [_leases.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            AGUpnpLease *l = _leases[k];
            NSInteger rem = (NSInteger)MAX(0, l.expiresAt - now);
            [list addObject:@{
                @"proto": l.proto,
                @"ext_port": @(l.extPort),
                @"int_port": @(l.intPort),
                @"client_ip": l.clientIp,
                @"desc": l.desc ?: @"",
                @"remaining_sec": @(rem)
            }];
        }
        res = @{
            @"enabled": @(_enabled),
            @"active": @(_ssdpFd >= 0 && _httpFd >= 0),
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
