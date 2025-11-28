#import "AGAppDataStore.h"
#import "AGAdapterHelper.h"
#import "AGRpcClient.h"

NSNotificationName const AGDataStoreDidUpdateNotification = @"AGDataStoreDidUpdateNotification";

@interface AGAppDataStore ()
@property (nonatomic, assign) BOOL daemonReachable;
@property (nonatomic, copy, nullable) NSString *lastError;
@property (nonatomic, assign) BOOL isRefreshing;
@property (nonatomic, assign) BOOL inForeground;

@property (nonatomic, strong, nullable) NSDictionary *daemonPing;
@property (nonatomic, strong, nullable) NSDictionary *gatewayStatus;
@property (nonatomic, strong, nullable) NSDictionary *config;
@property (nonatomic, strong, nullable) NSDictionary *topology;
@property (nonatomic, strong) NSArray<NSDictionary *> *interfaces;
@property (nonatomic, strong) NSArray<NSDictionary *> *clients;
@property (nonatomic, strong, nullable) NSDictionary *captureStatus;

@property (nonatomic, strong, nullable) NSTimer *telemetryTimer;
@property (nonatomic, strong) dispatch_queue_t rpcQueue;
@end

@implementation AGAppDataStore

+ (instancetype)shared {
    static AGAppDataStore *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[AGAppDataStore alloc] init];
    });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _interfaces = @[];
        _clients = @[];
        _inForeground = YES;
        _rpcQueue = dispatch_queue_create("com.starmoor.airgate.datastore", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (void)refreshAllWithCompletion:(void (^)(void))completion {
    if (self.isRefreshing) {
        if (completion) dispatch_async(dispatch_get_main_queue(), completion);
        return;
    }
    self.isRefreshing = YES;

    dispatch_async(self.rpcQueue, ^{
        NSError *stErr = nil;
        NSDictionary *stResp = AGRpcCall(@"gateway.status", @{}, &stErr);
        NSDictionary *st = [stResp[@"result"] isKindOfClass:[NSDictionary class]] ? stResp[@"result"] : nil;
        BOOL ok = (st != nil && stErr == nil);

        NSDictionary *ping = ok ? AGRpcCall(@"system.ping", @{}, nil)[@"result"] : nil;
        NSDictionary *cfg  = ok ? AGRpcCall(@"config.get", @{}, nil)[@"result"] : nil;
        NSDictionary *topo = ok ? AGRpcCall(@"network.topology", @{}, nil)[@"result"] : nil;
        NSArray *ifs       = ok ? AGRpcCall(@"network.interfaces", @{}, nil)[@"result"][@"interfaces"] : @[];
        NSArray *cls       = ok ? AGRpcCall(@"clients.list", @{}, nil)[@"result"][@"clients"] : @[];
        NSDictionary *cap  = ok ? AGRpcCall(@"capture.status", @{}, nil)[@"result"] : nil;

        NSString *errMsg = ok ? nil : (AGExtractRpcError(stResp, stErr) ?: AGL(@"无法连接 airgated 守护进程", @"Cannot connect to airgated"));

        dispatch_async(dispatch_get_main_queue(), ^{
            self.isRefreshing = NO;
            self.daemonReachable = ok;
            self.lastError = errMsg;
            if (ok) {
                self.daemonPing = [ping isKindOfClass:[NSDictionary class]] ? ping : self.daemonPing;
                self.gatewayStatus = st;
                self.config = [cfg isKindOfClass:[NSDictionary class]] ? cfg : self.config;
                self.topology = [topo isKindOfClass:[NSDictionary class]] ? topo : self.topology;
                self.interfaces = [ifs isKindOfClass:[NSArray class]] ? ifs : @[];
                self.clients = [cls isKindOfClass:[NSArray class]] ? cls : @[];
                self.captureStatus = [cap isKindOfClass:[NSDictionary class]] ? cap : nil;
            }
            [self syncTelemetryTimer];
            [[NSNotificationCenter defaultCenter] postNotificationName:AGDataStoreDidUpdateNotification object:self];
            if (completion) completion();
        });
    });
}

- (void)refreshFastStatusWithCompletion:(void (^)(void))completion {
    dispatch_async(self.rpcQueue, ^{
        NSError *err = nil;
        NSDictionary *stResp = AGRpcCall(@"gateway.status", @{}, &err);
        NSDictionary *st = [stResp[@"result"] isKindOfClass:[NSDictionary class]] ? stResp[@"result"] : nil;
        BOOL ok = (st != nil && err == nil);
        NSDictionary *topo = ok ? AGRpcCall(@"network.topology", @{}, nil)[@"result"] : nil;
        NSArray *cls = ok ? AGRpcCall(@"clients.list", @{}, nil)[@"result"][@"clients"] : nil;

        dispatch_async(dispatch_get_main_queue(), ^{
            self.daemonReachable = ok;
            if (ok) {
                self.gatewayStatus = st;
                if ([topo isKindOfClass:[NSDictionary class]]) self.topology = topo;
                if ([cls isKindOfClass:[NSArray class]]) self.clients = cls;
            }
            [self syncTelemetryTimer];
            [[NSNotificationCenter defaultCenter] postNotificationName:AGDataStoreDidUpdateNotification object:self];
            if (completion) completion();
        });
    });
}

- (void)syncTelemetryTimer {
    BOOL telemetryOn = [self.config[@"telemetry"][@"enabled"] boolValue] || [self.gatewayStatus[@"telemetry_enabled"] boolValue];
    BOOL shouldRun = self.inForeground && self.daemonReachable && telemetryOn;
    if (shouldRun && !self.telemetryTimer) {
        __weak typeof(self) weakSelf = self;
        self.telemetryTimer = [NSTimer scheduledTimerWithTimeInterval:2.5 repeats:YES block:^(NSTimer *timer) {
            [weakSelf refreshFastStatusWithCompletion:nil];
        }];
        self.telemetryTimer.tolerance = 0.4;
    } else if (!shouldRun && self.telemetryTimer) {
        [self.telemetryTimer invalidate];
        self.telemetryTimer = nil;
    }
}

- (void)handleEnterForeground {
    self.inForeground = YES;
    [self refreshAllWithCompletion:nil];
}

- (void)handleEnterBackground {
    self.inForeground = NO;
    [self.telemetryTimer invalidate];
    self.telemetryTimer = nil;
}

@end
