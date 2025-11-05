#import "AGRpcServer.h"
#import "AGConfig.h"
#import "AGLog.h"
#import "AGNetworkMonitor.h"
#import "AGPaths.h"
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/un.h>
#import <unistd.h>

@implementation AGRpcServer {
    int _listenFd;
    dispatch_source_t _acceptSource;
    dispatch_queue_t _queue;
    NSString *_socketPath;
    time_t _startTime;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _listenFd = -1;
        _queue = dispatch_queue_create("com.starmoor.airgate.rpc", DISPATCH_QUEUE_SERIAL);
        _startTime = time(NULL);
    }
    return self;
}

- (BOOL)startAtPath:(NSString *)socketPath error:(NSError **)error {
    _socketPath = [socketPath copy];
    NSString *dir = [socketPath stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];

    unlink(socketPath.UTF8String);

    _listenFd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (_listenFd < 0) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        return NO;
    }

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strlcpy(addr.sun_path, socketPath.UTF8String, sizeof(addr.sun_path));

    if (bind(_listenFd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        int e = errno;
        close(_listenFd);
        _listenFd = -1;
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:e userInfo:nil];
        return NO;
    }

    chmod(socketPath.UTF8String, 0666);

    if (listen(_listenFd, 16) != 0) {
        int e = errno;
        close(_listenFd);
        _listenFd = -1;
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:e userInfo:nil];
        return NO;
    }

    _acceptSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)_listenFd, 0, _queue);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(_acceptSource, ^{
        [weakSelf acceptClient];
    });
    dispatch_resume(_acceptSource);
    AGLog(@"RPC server listening on %@", socketPath);
    return YES;
}

- (void)stop {
    if (_acceptSource) {
        dispatch_source_cancel(_acceptSource);
        _acceptSource = nil;
    }
    if (_listenFd >= 0) {
        close(_listenFd);
        _listenFd = -1;
    }
    if (_socketPath) {
        unlink(_socketPath.UTF8String);
    }
}

- (void)acceptClient {
    int clientFd = accept(_listenFd, NULL, NULL);
    if (clientFd < 0) return;

    struct timeval tv = { .tv_sec = 5, .tv_usec = 0 };
    setsockopt(clientFd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(clientFd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    NSMutableData *buf = [NSMutableData data];
    char chunk[4096];
    ssize_t n = 0;
    while ((n = read(clientFd, chunk, sizeof(chunk))) > 0) {
        [buf appendBytes:chunk length:(NSUInteger)n];
        if (memchr(chunk, '\n', (size_t)n) != NULL || buf.length > 65536) {
            break;
        }
    }

    if (buf.length > 0) {
        NSDictionary *resp = [self handleRequestData:buf];
        NSData *outData = [NSJSONSerialization dataWithJSONObject:resp options:0 error:nil];
        if (outData) {
            NSMutableData *line = [outData mutableCopy];
            [line appendBytes:"\n" length:1];
            (void)write(clientFd, line.bytes, line.length);
        }
    }
    close(clientFd);
}

- (NSDictionary *)errorResponse:(id)reqId code:(NSInteger)code message:(NSString *)msg {
    return @{
        @"jsonrpc": @"2.0",
        @"id": reqId ?: [NSNull null],
        @"error": @{ @"code": @(code), @"message": msg ?: @"error" }
    };
}

- (NSDictionary *)okResponse:(id)reqId result:(id)result {
    return @{
        @"jsonrpc": @"2.0",
        @"id": reqId ?: [NSNull null],
        @"result": result ?: @{}
    };
}

- (NSDictionary *)handleRequestData:(NSData *)data {
    NSError *err = nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&err];
    if (![obj isKindOfClass:[NSDictionary class]]) {
        return [self errorResponse:nil code:-32600 message:@"Invalid JSON-RPC request"];
    }

    id reqId = obj[@"id"];
    NSString *method = obj[@"method"];
    NSDictionary *params = [obj[@"params"] isKindOfClass:[NSDictionary class]] ? obj[@"params"] : @{};
    if (![method isKindOfClass:[NSString class]]) {
        return [self errorResponse:reqId code:-32600 message:@"Missing method"];
    }

    if ([method isEqualToString:@"system.ping"]) {
        return [self okResponse:reqId result:@{
            @"pong": @YES,
            @"version": @AG_VERSION,
            @"platform": @"ios",
            @"pid": @(getpid()),
            @"uptime_sec": @(time(NULL) - _startTime)
        }];
    }

    if ([method isEqualToString:@"network.interfaces"]) {
        return [self okResponse:reqId result:@{ @"interfaces": AGListInterfaces() }];
    }

    if ([method isEqualToString:@"gateway.status"]) {
        NSDictionary *cfg = AGConfigLoad();
        return [self okResponse:reqId result:AGBuildGatewayStatus(cfg)];
    }

    if ([method isEqualToString:@"clients.list"]) {
        return [self okResponse:reqId result:@{ @"clients": AGListBridgeClients() }];
    }

    if ([method isEqualToString:@"config.get"]) {
        return [self okResponse:reqId result:AGConfigLoad()];
    }

    if ([method isEqualToString:@"config.set"]) {
        NSDictionary *cur = AGConfigLoad();
        NSDictionary *updated = AGConfigMerge(cur, params);
        NSError *saveErr = nil;
        if (!AGConfigSave(updated, &saveErr)) {
            return [self errorResponse:reqId code:-32003 message:saveErr.localizedDescription ?: @"Failed to save config"];
        }
        NSString *resolved = AGResolveUplinkInterface(updated) ?: @"";
        AGLog(@"Config updated via RPC (mode=%@, resolved=%@)", updated[@"uplink"][@"mode"], resolved);
        return [self okResponse:reqId result:@{
            @"config": updated,
            @"resolved_uplink": resolved
        }];
    }

    return [self errorResponse:reqId code:-32601 message:[NSString stringWithFormat:@"Method not found: %@", method]];
}

@end
