#import "AGRpcServer.h"
#import "AGLog.h"
#import <errno.h>
#import <fcntl.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/un.h>
#import <unistd.h>

static const NSUInteger kAGMaxRequestBytes = 65536;
static const NSUInteger kAGMaxSubscribers = 16;
static const long kAGMaxConcurrentWorkers = 16;

static BOOL AGWriteAllFd(int fd, const void *buf, size_t len) {
    const uint8_t *ptr = (const uint8_t *)buf;
    size_t written = 0;
    while (written < len) {
        ssize_t w = write(fd, ptr + written, len - written);
        if (w < 0) {
            if (errno == EINTR) continue;
            return NO;
        }
        if (w == 0) {
            return NO;
        }
        written += (size_t)w;
    }
    return YES;
}

@implementation AGRpcServer {
    int _listenFd;
    dispatch_source_t _acceptSource;
    dispatch_queue_t _acceptQueue;
    dispatch_queue_t _workerQueue;
    dispatch_semaphore_t _workerSem;
    dispatch_queue_t _subQueue;
    dispatch_queue_t _configQueue;
    NSString *_socketPath;
    time_t _startTime;
    BOOL _stopped;
    NSMutableArray<NSNumber *> *_subscribers;
    NSDictionary<NSString *, AGRpcHandler> *_handlers;
    NSArray<NSString *> *_sortedMethods;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _listenFd = -1;
        _acceptQueue = dispatch_queue_create("com.starmoor.airgate.rpc.accept", DISPATCH_QUEUE_SERIAL);
        _workerQueue = dispatch_queue_create("com.starmoor.airgate.rpc.worker", DISPATCH_QUEUE_CONCURRENT);
        _workerSem = dispatch_semaphore_create(kAGMaxConcurrentWorkers);
        _subQueue = dispatch_queue_create("com.starmoor.airgate.rpc.sub", DISPATCH_QUEUE_SERIAL);
        _configQueue = dispatch_queue_create("com.starmoor.airgate.rpc.config", DISPATCH_QUEUE_SERIAL);
        _startTime = time(NULL);
        _stopped = NO;
        _subscribers = [NSMutableArray array];

        NSMutableDictionary<NSString *, AGRpcHandler> *map = [NSMutableDictionary dictionary];
        [self registerSystemHandlers:map];
        [self registerNetworkHandlers:map];
        [self registerServiceHandlers:map];
        _handlers = [map copy];
        _sortedMethods = [[_handlers allKeys] sortedArrayUsingSelector:@selector(compare:)];
    }
    return self;
}

- (time_t)startTime {
    return _startTime;
}

- (NSArray<NSString *> *)registeredMethodNames {
    return _sortedMethods ?: @[];
}

- (NSUInteger)subscriberCount {
    __block NSUInteger count = 0;
    dispatch_sync(_subQueue, ^{
        count = self->_subscribers.count;
    });
    return count;
}

- (NSDictionary *)performConfigMutation:(NSDictionary *(^)(void))block {
    __block NSDictionary *result = nil;
    dispatch_sync(_configQueue, ^{
        if (block) {
            result = block();
        }
    });
    return result;
}

- (BOOL)startAtPath:(NSString *)socketPath error:(NSError **)error {
    NSString *dir = [socketPath stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];

    unlink(socketPath.UTF8String);

    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        return NO;
    }

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    if (strlcpy(addr.sun_path, socketPath.UTF8String, sizeof(addr.sun_path)) >= sizeof(addr.sun_path)) {
        close(fd);
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:ENAMETOOLONG userInfo:nil];
        return NO;
    }

    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        int e = errno;
        close(fd);
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:e userInfo:nil];
        return NO;
    }

    chmod(socketPath.UTF8String, 0666);

    if (listen(fd, 16) != 0) {
        int e = errno;
        close(fd);
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:e userInfo:nil];
        return NO;
    }

    dispatch_sync(_subQueue, ^{
        self->_stopped = NO;
    });

    dispatch_sync(_acceptQueue, ^{
        self->_socketPath = [socketPath copy];
        self->_listenFd = fd;
        self->_acceptSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, self->_acceptQueue);
        __weak typeof(self) weakSelf = self;
        dispatch_source_set_event_handler(self->_acceptSource, ^{
            [weakSelf acceptClient];
        });
        dispatch_source_set_cancel_handler(self->_acceptSource, ^{
            if (fd >= 0) {
                close(fd);
            }
        });
        dispatch_resume(self->_acceptSource);
    });

    AGLog(@"RPC server listening on %@", socketPath);
    return YES;
}

- (void)stop {
    dispatch_sync(_acceptQueue, ^{
        if (self->_acceptSource) {
            dispatch_source_cancel(self->_acceptSource);
            self->_acceptSource = nil;
            self->_listenFd = -1;
        } else if (self->_listenFd >= 0) {
            close(self->_listenFd);
            self->_listenFd = -1;
        }
        if (self->_socketPath) {
            unlink(self->_socketPath.UTF8String);
            self->_socketPath = nil;
        }
    });

    dispatch_sync(_subQueue, ^{
        self->_stopped = YES;
        for (NSNumber *fdNum in self->_subscribers) {
            close(fdNum.intValue);
        }
        [self->_subscribers removeAllObjects];
    });
}

- (void)publishEvent:(NSString *)type data:(NSDictionary *)data {
    dispatch_async(_subQueue, ^{
        if (self->_stopped || self->_subscribers.count == 0) return;
        NSDictionary *note = @{
            @"jsonrpc": @"2.0",
            @"method": @"event",
            @"params": @{
                @"type": type ?: @"unknown",
                @"ts": @((long long)time(NULL)),
                @"data": data ?: @{}
            }
        };
        NSData *json = [NSJSONSerialization dataWithJSONObject:note options:0 error:nil];
        if (!json) return;
        NSMutableData *line = [json mutableCopy];
        [line appendBytes:"\n" length:1];

        NSMutableIndexSet *dead = [NSMutableIndexSet indexSet];
        for (NSUInteger i = 0; i < self->_subscribers.count; i++) {
            int fd = self->_subscribers[i].intValue;
            ssize_t w = send(fd, line.bytes, line.length, MSG_DONTWAIT);
            if (w < (ssize_t)line.length) {
                close(fd);
                [dead addIndex:i];
            }
        }
        if (dead.count > 0) {
            [self->_subscribers removeObjectsAtIndexes:dead];
        }
    });
}

- (void)acceptClient {
    if (_listenFd < 0) return;
    int clientFd = accept(_listenFd, NULL, NULL);
    if (clientFd < 0) return;

    __weak typeof(self) weakSelf = self;
    dispatch_async(_workerQueue, ^{
        __strong typeof(self) strongSelf = weakSelf;
        if (!strongSelf) {
            close(clientFd);
            return;
        }
        dispatch_semaphore_wait(strongSelf->_workerSem, DISPATCH_TIME_FOREVER);
        @autoreleasepool {
            [strongSelf handleClientFd:clientFd];
        }
        dispatch_semaphore_signal(strongSelf->_workerSem);
    });
}

- (void)handleClientFd:(int)clientFd {
    int nosig = 1;
    setsockopt(clientFd, SOL_SOCKET, SO_NOSIGPIPE, &nosig, sizeof(nosig));

    struct timeval tv = { .tv_sec = 5, .tv_usec = 0 };
    setsockopt(clientFd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(clientFd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    NSMutableData *buf = [NSMutableData data];
    char chunk[4096];
    BOOL tooLarge = NO;
    for (;;) {
        ssize_t n = read(clientFd, chunk, sizeof(chunk));
        if (n > 0) {
            void *nl = memchr(chunk, '\n', (size_t)n);
            if (nl != NULL) {
                NSUInteger upto = (NSUInteger)((char *)nl - chunk);
                if (buf.length + upto > kAGMaxRequestBytes) {
                    tooLarge = YES;
                } else {
                    [buf appendBytes:chunk length:upto];
                }
                break;
            }
            if (buf.length + (NSUInteger)n > kAGMaxRequestBytes) {
                tooLarge = YES;
                break;
            }
            [buf appendBytes:chunk length:(NSUInteger)n];
        } else if (n == 0) {
            break;
        } else {
            if (errno == EINTR) continue;
            break;
        }
    }

    BOOL keepOpen = NO;
    BOOL handoff = NO;
    NSDictionary *resp = nil;
    if (tooLarge) {
        resp = [self errorResponse:nil code:-32600 message:@"Request too large"];
    } else if (buf.length > 0) {
        resp = [self handleRequestData:buf clientFd:clientFd keepOpen:&keepOpen handoff:&handoff];
    }

    BOOL wroteOk = YES;
    if (!handoff && resp) {
        NSData *outData = [NSJSONSerialization dataWithJSONObject:resp options:0 error:nil];
        if (outData) {
            NSMutableData *line = [outData mutableCopy];
            [line appendBytes:"\n" length:1];
            wroteOk = AGWriteAllFd(clientFd, line.bytes, line.length);
        }
    }

    if (handoff) {
        return;
    }
    if (keepOpen && wroteOk) {
        dispatch_sync(_subQueue, ^{
            if (self->_stopped) {
                close(clientFd);
                return;
            }
            if (self->_subscribers.count >= kAGMaxSubscribers) {
                close(self->_subscribers[0].intValue);
                [self->_subscribers removeObjectAtIndex:0];
            }
            int flags = fcntl(clientFd, F_GETFL, 0);
            if (flags >= 0) {
                fcntl(clientFd, F_SETFL, flags | O_NONBLOCK);
            }
            [self->_subscribers addObject:@(clientFd)];
        });
    } else {
        close(clientFd);
    }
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

- (NSDictionary *)handleRequestData:(NSData *)data
                           clientFd:(int)clientFd
                           keepOpen:(BOOL *)keepOpen
                            handoff:(BOOL *)handoff {
    if (keepOpen) *keepOpen = NO;
    if (handoff) *handoff = NO;

    id reqId = nil;
    NSString *method = nil;
    @try {
        NSError *err = nil;
        id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&err];
        if (![obj isKindOfClass:[NSDictionary class]]) {
            return [self errorResponse:nil code:-32600 message:@"Invalid JSON-RPC request"];
        }

        reqId = obj[@"id"];
        id rawMethod = obj[@"method"];
        if (![rawMethod isKindOfClass:[NSString class]]) {
            return [self errorResponse:reqId code:-32600 message:@"Missing method"];
        }
        method = (NSString *)rawMethod;
        NSDictionary *params = [obj[@"params"] isKindOfClass:[NSDictionary class]] ? obj[@"params"] : @{};

        AGRpcHandler handler = _handlers[method];
        if (!handler) {
            return [self errorResponse:reqId code:-32601 message:[NSString stringWithFormat:@"Method not found: %@", method]];
        }
        return handler(reqId, params, clientFd, keepOpen, handoff);
    } @catch (NSException *ex) {
        AGLog(@"RPC exception in %@: %@ (%@)", method ?: @"<unknown>", ex.name, ex.reason);
        return [self errorResponse:reqId
                              code:-32603
                           message:[NSString stringWithFormat:@"Internal error: %@", ex.reason ?: ex.name]];
    }
}

@end
