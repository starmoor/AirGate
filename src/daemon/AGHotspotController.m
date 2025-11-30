#import "AGHotspotController.h"
#import "AGLog.h"
#import "AGNetworkMonitor.h"
#import <dlfcn.h>
#import <net/if.h>
#import <notify.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <sys/ioctl.h>
#import <sys/socket.h>
#import <sys/sysctl.h>
#import <time.h>
#import <unistd.h>

static uint64_t AGMonotonicSeconds(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) == 0 && ts.tv_sec > 0) {
        return (uint64_t)ts.tv_sec;
    }
    return 0;
}

static NSString *AGNormalizeSoftAPBand(NSString *band) {
    if (![band isKindOfClass:[NSString class]]) return nil;
    NSString *b = [band lowercaseString];
    if ([b isEqualToString:@"2.4ghz"] || [b isEqualToString:@"2.4g"] || [b isEqualToString:@"compat"]) {
        return @"2.4ghz";
    }
    if ([b isEqualToString:@"5ghz"] || [b isEqualToString:@"5g"] || [b isEqualToString:@"auto"]) {
        return @"5ghz";
    }
    return nil;
}

static BOOL AGIsInterfaceUpRunning(const char *ifname) {
    if (!ifname || !ifname[0]) return NO;
    int s = socket(AF_INET, SOCK_DGRAM, 0);
    if (s < 0) return NO;
    struct ifreq ifr;
    memset(&ifr, 0, sizeof(ifr));
    strlcpy(ifr.ifr_name, ifname, sizeof(ifr.ifr_name));
    BOOL ok = (ioctl(s, SIOCGIFFLAGS, &ifr) == 0)
              && ((ifr.ifr_flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING));
    close(s);
    return ok;
}

typedef void *(*ag_netrb_create_fn)(dispatch_queue_t queue, id options, void *callback);
typedef BOOL (*ag_netrb_set_state_fn)(void *client, uint32_t state);
typedef BOOL (*ag_netrb_get_state_fn)(void *client, uint32_t *state, uint32_t *reason);
typedef void (*ag_netrb_destroy_fn)(void *client);

typedef CFTypeRef (*ag_wifi_mgr_create_fn)(CFAllocatorRef allocator, int flags);
typedef BOOL (*ag_wifi_get_mis_fn)(CFTypeRef manager);
typedef void (*ag_wifi_set_mis_fn)(CFTypeRef manager, BOOL enabled);
typedef void (*ag_wifi_set_mis_disc_fn)(CFTypeRef manager, BOOL enabled, int reason);
typedef CFStringRef (*ag_wifi_copy_mis_pw_fn)(CFTypeRef manager);
typedef void (*ag_wifi_set_mis_pw_fn)(CFTypeRef manager, CFStringRef password);

static const uint32_t kAGNetrbStateDisabled = 1022;
static const uint32_t kAGNetrbStateEnabled  = 1023;

// CoreWiFi CWFChannelBand values verified on iOS 17.2 wifid
static const NSInteger kAGCWFChannelBand2GHz = 1;
static const NSInteger kAGCWFChannelBand5GHz = 2;

@implementation AGHotspotController {
    dispatch_queue_t _queue;
    dispatch_source_t _timer;
    NSUInteger _autoOffIdleSec;
    uint64_t _idleSince;
    uint64_t _lastEnableRequestedAt;
    BOOL _carPlayYieldEnabled;
    BOOL _carPlayActive;
    BOOL _bandDirty;
    NSString *_lastAppliedBand;

    void *_netrbHandle;
    ag_netrb_create_fn _fnCreate;
    ag_netrb_set_state_fn _fnSetState;
    ag_netrb_get_state_fn _fnGetState;
    ag_netrb_destroy_fn _fnDestroy;

    void *_wifiHandle;
    ag_wifi_mgr_create_fn _fnWifiCreate;
    ag_wifi_get_mis_fn _fnWifiGetMis;
    ag_wifi_get_mis_fn _fnWifiGetMisDisc;
    ag_wifi_set_mis_fn _fnWifiSetMis;
    ag_wifi_set_mis_disc_fn _fnWifiSetMisDisc;
    ag_wifi_copy_mis_pw_fn _fnWifiCopyMisPw;
    ag_wifi_set_mis_pw_fn _fnWifiSetMisPw;

    void *_coreWifiHandle;
    void *_carKitHandle;
    id _carSessionStatus;
    int _carPlayNotifyToken;
    int _netChangeToken;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.hotspot", DISPATCH_QUEUE_SERIAL);
        _carPlayNotifyToken = -1;
        _netChangeToken = NOTIFY_TOKEN_INVALID;
        [self loadFrameworks];
    }
    return self;
}

- (void)dealloc {
    [self unregisterBridgeWatcherLocked];
    [self stopTimerLocked];
    [self teardownCarPlayObserverLocked];
    if (_netrbHandle) { dlclose(_netrbHandle); _netrbHandle = NULL; }
    if (_wifiHandle) { dlclose(_wifiHandle); _wifiHandle = NULL; }
    if (_coreWifiHandle) { dlclose(_coreWifiHandle); _coreWifiHandle = NULL; }
    if (_carKitHandle) { dlclose(_carKitHandle); _carKitHandle = NULL; }
}

- (void)loadFrameworks {
    _netrbHandle = dlopen("/System/Library/PrivateFrameworks/Netrb.framework/Netrb", RTLD_LAZY);
    if (_netrbHandle) {
        _fnCreate   = (ag_netrb_create_fn)dlsym(_netrbHandle, "_NETRBClientCreate");
        _fnSetState = (ag_netrb_set_state_fn)dlsym(_netrbHandle, "_NETRBClientSetGlobalServiceState");
        _fnGetState = (ag_netrb_get_state_fn)dlsym(_netrbHandle, "_NETRBClientGetGlobalServiceState");
        _fnDestroy  = (ag_netrb_destroy_fn)dlsym(_netrbHandle, "_NETRBClientDestroy");
    } else {
        AGLog(@"Netrb.framework dlopen failed: %s", dlerror());
    }

    _wifiHandle = dlopen("/System/Library/PrivateFrameworks/MobileWiFi.framework/MobileWiFi", RTLD_LAZY);
    if (_wifiHandle) {
        _fnWifiCreate     = (ag_wifi_mgr_create_fn)dlsym(_wifiHandle, "WiFiManagerClientCreate");
        _fnWifiGetMis     = (ag_wifi_get_mis_fn)dlsym(_wifiHandle, "WiFiManagerClientGetMISState");
        _fnWifiGetMisDisc = (ag_wifi_get_mis_fn)dlsym(_wifiHandle, "WiFiManagerClientGetMISDiscoveryState");
        _fnWifiSetMis     = (ag_wifi_set_mis_fn)dlsym(_wifiHandle, "WiFiManagerClientSetMISState");
        _fnWifiSetMisDisc = (ag_wifi_set_mis_disc_fn)dlsym(_wifiHandle, "WiFiManagerClientSetMISDiscoveryState");
        _fnWifiCopyMisPw  = (ag_wifi_copy_mis_pw_fn)dlsym(_wifiHandle, "WiFiManagerClientCopyMisPassword");
        _fnWifiSetMisPw   = (ag_wifi_set_mis_pw_fn)dlsym(_wifiHandle, "WiFiManagerClientSetMisPassword");
    } else {
        AGLog(@"MobileWiFi.framework dlopen failed: %s", dlerror());
    }

    _coreWifiHandle = dlopen("/System/Library/PrivateFrameworks/CoreWiFi.framework/CoreWiFi", RTLD_LAZY);
    _carKitHandle = dlopen("/System/Library/PrivateFrameworks/CarKit.framework/CarKit", RTLD_LAZY);
}

#pragma mark - Wireless CarPlay Observer (Event-Driven, Zero Polling)

- (void)setupCarPlayObserverLocked {
    if (!_carSessionStatus) {
        Class carCls = NSClassFromString(@"CARSessionStatus");
        if (carCls) {
            _carSessionStatus = [[carCls alloc] init];
            if ([_carSessionStatus respondsToSelector:@selector(addSessionObserver:)]) {
                ((void (*)(id, SEL, id))objc_msgSend)(_carSessionStatus, @selector(addSessionObserver:), self);
            }
            _carPlayActive = [self queryCarPlayActiveLocked];
        }
    }

    if (_carPlayNotifyToken == -1) {
        __weak typeof(self) weakSelf = self;
        notify_register_dispatch("com.apple.carkit.connectionchanged", &_carPlayNotifyToken, _queue, ^(int token) {
            (void)token;
            [weakSelf handleCarPlayStateChangedLocked];
        });
    }
}

- (void)teardownCarPlayObserverLocked {
    if (_carPlayNotifyToken != -1) {
        notify_cancel(_carPlayNotifyToken);
        _carPlayNotifyToken = -1;
    }
    if (_carSessionStatus) {
        if ([_carSessionStatus respondsToSelector:@selector(removeSessionObserver:)]) {
            ((void (*)(id, SEL, id))objc_msgSend)(_carSessionStatus, @selector(removeSessionObserver:), self);
        }
        _carSessionStatus = nil;
    }
    _carPlayActive = NO;
}

- (BOOL)queryCarPlayActiveLocked {
    if (_carSessionStatus && [_carSessionStatus respondsToSelector:@selector(currentSession)]) {
        id session = ((id (*)(id, SEL))objc_msgSend)(_carSessionStatus, @selector(currentSession));
        return (session != nil);
    }
    return NO;
}

// CARSessionObserving callbacks
- (void)sessionDidConnect:(id)session {
    (void)session;
    dispatch_async(_queue, ^{
        [self handleCarPlayStateChangedLocked];
    });
}

- (void)sessionDidDisconnect:(id)session {
    (void)session;
    dispatch_async(_queue, ^{
        [self handleCarPlayStateChangedLocked];
    });
}

- (void)handleCarPlayStateChangedLocked {
    BOOL nowActive = [self queryCarPlayActiveLocked];
    BOOL changed = (nowActive != _carPlayActive);
    _carPlayActive = nowActive;
    if (!changed) return;

    AGLog(@"CarPlay session state changed: active=%d (yield=%d)", nowActive, _carPlayYieldEnabled);
    if (nowActive && _carPlayYieldEnabled && [self hotspotServiceEnabledLocked]) {
        AGLog(@"CarPlay active: yielding Personal Hotspot");
        NSError *err = nil;
        BOOL ok = [self disableHotspotLocked:&err];
        void (^evCb)(NSString *, NSDictionary *) = self.onEvent;
        if (evCb) {
            evCb(@"hotspot.carplay_yielded", @{
                @"carplay_active": @YES,
                @"hotspot_disabled": @(ok)
            });
        }
    }
}

- (BOOL)carPlayActive {
    __block BOOL v = NO;
    dispatch_sync(_queue, ^{
        self->_carPlayActive = [self queryCarPlayActiveLocked];
        v = self->_carPlayActive;
    });
    return v;
}

- (BOOL)carPlayYieldEnabled {
    __block BOOL v = NO;
    dispatch_sync(_queue, ^{ v = self->_carPlayYieldEnabled; });
    return v;
}

#pragma mark - Auto-Off & Config

- (NSUInteger)autoOffIdleSec {
    __block NSUInteger v = 0;
    dispatch_sync(_queue, ^{ v = self->_autoOffIdleSec; });
    return v;
}

- (NSUInteger)currentIdleSec {
    __block NSUInteger v = 0;
    dispatch_sync(_queue, ^{
        if (self->_idleSince > 0) {
            uint64_t now = AGMonotonicSeconds();
            v = (now > self->_idleSince) ? (NSUInteger)(now - self->_idleSince) : 0;
        }
    });
    return v;
}

- (void)restoreSoftAPBandLocked {
    if (!_bandDirty) {
        _lastAppliedBand = nil;
        return;
    }
    if ([self setSoftAPBandLocked:@"5ghz" error:nil]) {
        AGLog(@"Restored SoftAP band to system default (5ghz)");
    }
    _bandDirty = NO;
    _lastAppliedBand = nil;
}

- (void)restoreDefaults {
    dispatch_sync(_queue, ^{
        [self restoreSoftAPBandLocked];
    });
}

- (void)applyConfig:(NSDictionary *)config {
    dispatch_async(_queue, ^{
        BOOL enabled = [config[@"enabled"] boolValue];
        NSUInteger idleSec = enabled ? [config[@"hotspot"][@"auto_off_idle_sec"] unsignedIntegerValue] : 0;
        if (idleSec == 0 || idleSec != self->_autoOffIdleSec) {
            self->_idleSince = 0;
        }
        self->_autoOffIdleSec = idleSec;
        self->_carPlayYieldEnabled = enabled && [config[@"hotspot"][@"carplay_yield"] boolValue];

        if (self->_carPlayYieldEnabled) {
            [self setupCarPlayObserverLocked];
        } else {
            [self teardownCarPlayObserverLocked];
        }

        [self syncIdleTimerForBridgeLocked];

        // Sync SoftAP band with CoreWiFi:
        // - Normalize aliases ("2.4g"/"compat" -> "2.4ghz", "5g"/"auto" -> "5ghz").
        // - When disabled or switched back to "auto", restore 5ghz if AirGate dirtied the band.
        NSString *rawBand = [config[@"hotspot"][@"band"] isKindOfClass:[NSString class]] ? config[@"hotspot"][@"band"] : @"auto";
        BOOL isAuto = [[rawBand lowercaseString] isEqualToString:@"auto"];
        NSString *normBand = AGNormalizeSoftAPBand(rawBand) ?: @"5ghz";
        if (!enabled) {
            [self restoreSoftAPBandLocked];
        } else if (isAuto) {
            if (self->_bandDirty) {
                [self restoreSoftAPBandLocked];
            }
        } else if (![normBand isEqualToString:self->_lastAppliedBand]) {
            [self setSoftAPBandLocked:normBand error:nil];
        }
    });
}

- (void)registerBridgeWatcherLocked {
    if (_netChangeToken != NOTIFY_TOKEN_INVALID) return;
    __weak typeof(self) weakSelf = self;
    notify_register_dispatch("com.apple.system.config.network_change", &_netChangeToken, _queue, ^(int token) {
        (void)token;
        [weakSelf syncIdleTimerForBridgeLocked];
    });
}

- (void)unregisterBridgeWatcherLocked {
    if (_netChangeToken != NOTIFY_TOKEN_INVALID) {
        notify_cancel(_netChangeToken);
        _netChangeToken = NOTIFY_TOKEN_INVALID;
    }
}

- (void)syncIdleTimerForBridgeLocked {
    if (_autoOffIdleSec == 0) {
        [self unregisterBridgeWatcherLocked];
        [self stopTimerLocked];
        _idleSince = 0;
        return;
    }
    [self registerBridgeWatcherLocked];
    if (if_nametoindex("bridge100") != 0) {
        if (!_timer) [self startTimerLocked];
    } else {
        [self stopTimerLocked];
        _idleSince = 0;
    }
}

- (void)stop {
    dispatch_sync(_queue, ^{
        [self unregisterBridgeWatcherLocked];
        [self stopTimerLocked];
        [self teardownCarPlayObserverLocked];
        [self restoreSoftAPBandLocked];
        self->_idleSince = 0;
    });
}

- (void)stopTimerLocked {
    if (_timer) {
        dispatch_source_cancel(_timer);
        _timer = nil;
    }
}

- (void)startTimerLocked {
    [self stopTimerLocked];
    // Low-power 30s check with 5s leeway
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_timer(_timer,
                              dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC),
                              30 * NSEC_PER_SEC,
                              5 * NSEC_PER_SEC);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(_timer, ^{
        [weakSelf checkIdleLocked];
    });
    dispatch_resume(_timer);
    AGLog(@"Hotspot auto-off watcher started (idle=%lus)", (unsigned long)_autoOffIdleSec);
}

- (void)checkIdleLocked {
    if (_autoOffIdleSec == 0) {
        [self stopTimerLocked];
        return;
    }

    if (if_nametoindex("bridge100") == 0) {
        _idleSince = 0;
        [self stopTimerLocked];
        return;
    }

    NSArray *clients = AGListBridgeClients();
    if (clients.count > 0) {
        _idleSince = 0;
        return;
    }

    uint64_t now = AGMonotonicSeconds();
    if (_idleSince == 0) {
        _idleSince = now;
        return;
    }

    if (now >= _idleSince && (NSUInteger)(now - _idleSince) >= _autoOffIdleSec) {
        AGLog(@"Hotspot idle for %llus (limit=%lus), auto-disabling Personal Hotspot",
              (unsigned long long)(now - _idleSince), (unsigned long)_autoOffIdleSec);
        NSError *err = nil;
        if (![self disableHotspotLocked:&err]) {
            AGLog(@"Auto-disable hotspot failed: %@", err.localizedDescription);
        }
        _idleSince = 0;
    }
}

#pragma mark - Hotspot Service Toggle

- (void)setWifiMisEnabled:(BOOL)enabled {
    if (!_fnWifiCreate) return;
    CFTypeRef mgr = _fnWifiCreate(kCFAllocatorDefault, 0);
    if (!mgr) {
        AGLog(@"WiFiManagerClientCreate returned NULL");
        return;
    }
    if (enabled) {
        if (_fnWifiSetMis) _fnWifiSetMis(mgr, YES);
        if (_fnWifiSetMisDisc) _fnWifiSetMisDisc(mgr, YES, 1);
    } else {
        if (_fnWifiSetMisDisc) _fnWifiSetMisDisc(mgr, NO, 1);
        if (_fnWifiSetMis) _fnWifiSetMis(mgr, NO);
    }
    CFRelease(mgr);
    AGLog(@"MobileWiFi MIS state set to %d", enabled);
}

- (BOOL)setHotspotEnabledLocked:(BOOL)enabled error:(NSError **)error {
    if (!enabled) {
        [self setWifiMisEnabled:NO];
    }

    if (!_fnCreate || !_fnSetState || !_fnDestroy) {
        if (error) {
            *error = [NSError errorWithDomain:@"AirGateHotspot"
                                         code:-32004
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Netrb.framework unavailable" }];
        }
        return NO;
    }

    void *client = _fnCreate(NULL, nil, NULL);
    if (!client) {
        if (error) {
            *error = [NSError errorWithDomain:@"AirGateHotspot"
                                         code:-32004
                                     userInfo:@{ NSLocalizedDescriptionKey: @"_NETRBClientCreate returned NULL" }];
        }
        return NO;
    }

    uint32_t targetState = enabled ? kAGNetrbStateEnabled : kAGNetrbStateDisabled;
    BOOL ok = _fnSetState(client, targetState);
    _fnDestroy(client);

    if (ok && enabled) {
        _lastEnableRequestedAt = AGMonotonicSeconds();
        [self setWifiMisEnabled:YES];
    } else if (!enabled) {
        _lastEnableRequestedAt = 0;
    }

    if (!ok && error) {
        *error = [NSError errorWithDomain:@"AirGateHotspot"
                                     code:-32004
                                 userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"_NETRBClientSetGlobalServiceState(%u) failed", targetState] }];
    } else if (ok) {
        AGLog(@"Personal Hotspot %@ via Netrb + MobileWiFi", enabled ? @"enabled" : @"disabled");
    }
    return ok;
}

- (BOOL)disableHotspotLocked:(NSError **)error {
    return [self setHotspotEnabledLocked:NO error:error];
}

- (BOOL)setHotspotEnabled:(BOOL)enabled error:(NSError **)error {
    __block BOOL ok = NO;
    __block NSError *localErr = nil;
    dispatch_sync(_queue, ^{
        ok = [self setHotspotEnabledLocked:enabled error:&localErr];
    });
    if (!ok && error) *error = localErr;
    return ok;
}

- (BOOL)disableHotspot:(NSError **)error {
    return [self setHotspotEnabled:NO error:error];
}

- (NSDictionary *)hotspotStageInfoLocked {
    BOOL netrbOn = NO;
    if (_fnCreate && _fnGetState && _fnDestroy) {
        void *client = _fnCreate(NULL, nil, NULL);
        if (client) {
            uint32_t state = 0, reason = 0;
            if (_fnGetState(client, &state, &reason)) {
                netrbOn = (state == kAGNetrbStateEnabled);
            }
            _fnDestroy(client);
        }
    }
    BOOL ap1Up = AGIsInterfaceUpRunning("ap1");
    BOOL bridgeUp = AGIsInterfaceUpRunning("bridge100");
    int ipFwd = 0;
    size_t fwdLen = sizeof(ipFwd);
    sysctlbyname("net.inet.ip.forwarding", &ipFwd, &fwdLen, NULL, 0);

    uint64_t now = AGMonotonicSeconds();
    BOOL recentlyRequested = (_lastEnableRequestedAt > 0 && now >= _lastEnableRequestedAt && (now - _lastEnableRequestedAt) <= 15);

    NSString *stage = @"off";
    if (bridgeUp) {
        _lastEnableRequestedAt = 0;
        stage = (ipFwd != 0) ? @"ready" : @"no_forwarding";
    } else if (ap1Up) {
        stage = @"waiting_bridge";
    } else if (netrbOn && recentlyRequested) {
        stage = @"starting_ap";
    }

    return @{
        @"stage": stage,
        @"netrb_on": @(netrbOn),
        @"ap1_up": @(ap1Up),
        @"bridge_active": @(bridgeUp),
        @"ip_forwarding": @(ipFwd != 0)
    };
}

- (NSDictionary *)hotspotStageInfo {
    __block NSDictionary *info = nil;
    dispatch_sync(_queue, ^{
        info = [self hotspotStageInfoLocked];
    });
    return info ?: @{ @"stage": @"off", @"netrb_on": @NO, @"ap1_up": @NO, @"bridge_active": @NO, @"ip_forwarding": @NO };
}

- (BOOL)hotspotServiceEnabledLocked {
    NSDictionary *info = [self hotspotStageInfoLocked];
    BOOL netrbOn = [info[@"netrb_on"] boolValue];
    BOOL ifaceUp = [info[@"bridge_active"] boolValue] || [info[@"ap1_up"] boolValue];
    return netrbOn && ifaceUp;
}

- (BOOL)hotspotServiceEnabled {
    __block BOOL enabled = NO;
    dispatch_sync(_queue, ^{
        enabled = [self hotspotServiceEnabledLocked];
    });
    return enabled;
}

#pragma mark - Hotspot Wireless Parameters (Password & Band)

- (NSString *)copyHotspotPassword {
    __block NSString *result = nil;
    dispatch_sync(_queue, ^{
        if (!self->_fnWifiCreate || !self->_fnWifiCopyMisPw) return;
        CFTypeRef mgr = self->_fnWifiCreate(kCFAllocatorDefault, 0);
        if (!mgr) return;
        CFStringRef pw = self->_fnWifiCopyMisPw(mgr);
        if (pw) {
            result = [(__bridge NSString *)pw copy];
            CFRelease(pw);
        }
        CFRelease(mgr);
    });
    return result;
}

- (BOOL)setHotspotPassword:(NSString *)password error:(NSError **)error {
    if (![password isKindOfClass:[NSString class]] || password.length < 8 || password.length > 63) {
        if (error) {
            *error = [NSError errorWithDomain:@"AirGateHotspot"
                                         code:-32602
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Password must be 8-63 characters (WPA2/WPA3)" }];
        }
        return NO;
    }

    __block BOOL ok = NO;
    __block NSError *localErr = nil;
    dispatch_sync(_queue, ^{
        if (!self->_fnWifiCreate || !self->_fnWifiSetMisPw) {
            localErr = [NSError errorWithDomain:@"AirGateHotspot"
                                           code:-32004
                                       userInfo:@{ NSLocalizedDescriptionKey: @"MobileWiFi password API unavailable" }];
            return;
        }
        CFTypeRef mgr = self->_fnWifiCreate(kCFAllocatorDefault, 0);
        if (!mgr) {
            localErr = [NSError errorWithDomain:@"AirGateHotspot"
                                           code:-32004
                                       userInfo:@{ NSLocalizedDescriptionKey: @"WiFiManagerClientCreate failed" }];
            return;
        }
        self->_fnWifiSetMisPw(mgr, (__bridge CFStringRef)password);
        CFRelease(mgr);
        AGLog(@"Hotspot password updated via MobileWiFi (len=%lu)", (unsigned long)password.length);
        ok = YES;
    });
    if (!ok && error) *error = localErr;
    return ok;
}

- (BOOL)setSoftAPBandLocked:(NSString *)band error:(NSError **)error {
    NSString *norm = AGNormalizeSoftAPBand(band);
    if (!norm) {
        if (error) {
            *error = [NSError errorWithDomain:@"AirGateHotspot"
                                         code:-32602
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Band must be 2.4ghz or 5ghz" }];
        }
        return NO;
    }
    NSInteger cwfBand = [norm isEqualToString:@"2.4ghz"] ? kAGCWFChannelBand2GHz : kAGCWFChannelBand5GHz;

    Class cwfCls = NSClassFromString(@"CWFInterface");
    if (!cwfCls) {
        if (error) {
            *error = [NSError errorWithDomain:@"AirGateHotspot"
                                         code:-32004
                                     userInfo:@{ NSLocalizedDescriptionKey: @"CoreWiFi CWFInterface unavailable" }];
        }
        return NO;
    }

    id cwf = [[cwfCls alloc] init];
    if (!cwf || ![cwf respondsToSelector:@selector(updateSoftAPBand:)]) {
        if (error) {
            *error = [NSError errorWithDomain:@"AirGateHotspot"
                                         code:-32004
                                     userInfo:@{ NSLocalizedDescriptionKey: @"updateSoftAPBand: unavailable" }];
        }
        return NO;
    }

    if ([cwf respondsToSelector:@selector(activate)]) {
        ((void (*)(id, SEL))objc_msgSend)(cwf, @selector(activate));
    }
    BOOL ok = ((BOOL (*)(id, SEL, NSInteger))objc_msgSend)(cwf, @selector(updateSoftAPBand:), cwfBand);
    if ([cwf respondsToSelector:@selector(invalidate)]) {
        ((void (*)(id, SEL))objc_msgSend)(cwf, @selector(invalidate));
    }

    AGLog(@"CoreWiFi updateSoftAPBand(%ld -> %@) = %d", (long)cwfBand, norm, ok);
    if (ok) {
        _lastAppliedBand = norm;
        _bandDirty = [norm isEqualToString:@"2.4ghz"];
    } else if (error) {
        *error = [NSError errorWithDomain:@"AirGateHotspot"
                                     code:-32004
                                 userInfo:@{ NSLocalizedDescriptionKey: @"CoreWiFi updateSoftAPBand failed" }];
    }
    return ok;
}

- (BOOL)setSoftAPBand:(NSString *)band error:(NSError **)error {
    __block BOOL ok = NO;
    __block NSError *localErr = nil;
    dispatch_sync(_queue, ^{
        ok = [self setSoftAPBandLocked:band error:&localErr];
    });
    if (!ok && error) *error = localErr;
    return ok;
}

- (NSDictionary *)wirelessInfoWithConfig:(NSDictionary *)config {
    NSString *pw = [self copyHotspotPassword] ?: @"";
    NSString *band = [config[@"hotspot"][@"band"] isKindOfClass:[NSString class]] ? config[@"hotspot"][@"band"] : @"auto";
    NSUInteger maxHosts = [config[@"hotspot"][@"max_hosts"] unsignedIntegerValue];
    return @{
        @"password": pw,
        @"password_len": @(pw.length),
        @"band": band,
        @"maximize_compatibility": @([band isEqualToString:@"2.4ghz"]),
        @"security": [band isEqualToString:@"2.4ghz"] ? @"WPA2" : @"WPA2/WPA3",
        @"max_hosts": @(maxHosts),
        @"keep_wifi_connected": @([config[@"hotspot"][@"keep_wifi_connected"] boolValue]),
        @"carplay_yield": @([config[@"hotspot"][@"carplay_yield"] boolValue]),
        @"carplay_active": @([self carPlayActive]),
        @"auto_off_idle_sec": @([config[@"hotspot"][@"auto_off_idle_sec"] unsignedIntegerValue])
    };
}

@end
