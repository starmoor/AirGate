#import "AGHotspotController.h"
#import "AGLog.h"
#import "AGNetworkMonitor.h"
#import <dlfcn.h>
#import <net/if.h>
#import <sys/ioctl.h>
#import <sys/socket.h>
#import <unistd.h>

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

static const uint32_t kAGNetrbStateDisabled = 1022;
static const uint32_t kAGNetrbStateEnabled  = 1023;

@implementation AGHotspotController {
    dispatch_queue_t _queue;
    dispatch_source_t _timer;
    NSUInteger _autoOffIdleSec;
    time_t _idleSince;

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
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.hotspot", DISPATCH_QUEUE_SERIAL);
        [self loadFrameworks];
    }
    return self;
}

- (void)dealloc {
    [self stop];
    if (_netrbHandle) {
        dlclose(_netrbHandle);
        _netrbHandle = NULL;
    }
    if (_wifiHandle) {
        dlclose(_wifiHandle);
        _wifiHandle = NULL;
    }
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
    } else {
        AGLog(@"MobileWiFi.framework dlopen failed: %s", dlerror());
    }
}

- (NSUInteger)autoOffIdleSec {
    __block NSUInteger v = 0;
    dispatch_sync(_queue, ^{ v = self->_autoOffIdleSec; });
    return v;
}

- (NSUInteger)currentIdleSec {
    __block NSUInteger v = 0;
    dispatch_sync(_queue, ^{
        if (self->_idleSince > 0) {
            time_t now = time(NULL);
            v = (now > self->_idleSince) ? (NSUInteger)(now - self->_idleSince) : 0;
        }
    });
    return v;
}

- (void)applyConfig:(NSDictionary *)config {
    dispatch_async(_queue, ^{
        BOOL enabled = [config[@"enabled"] boolValue];
        NSUInteger idleSec = enabled ? [config[@"hotspot"][@"auto_off_idle_sec"] unsignedIntegerValue] : 0;
        self->_autoOffIdleSec = idleSec;
        self->_idleSince = 0;

        if (idleSec == 0) {
            [self stopTimerLocked];
            return;
        }
        [self startTimerLocked];
    });
}

- (void)stop {
    dispatch_sync(_queue, ^{
        [self stopTimerLocked];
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
    if (_autoOffIdleSec == 0) return;

    // If hotspot bridge is not up, reset idle timer
    if (if_nametoindex("bridge100") == 0) {
        _idleSince = 0;
        return;
    }

    NSArray *clients = AGListBridgeClients();
    if (clients.count > 0) {
        _idleSince = 0;
        return;
    }

    time_t now = time(NULL);
    if (_idleSince == 0) {
        _idleSince = now;
        return;
    }

    if ((NSUInteger)(now - _idleSince) >= _autoOffIdleSec) {
        AGLog(@"Hotspot idle for %lds (limit=%lus), auto-disabling Personal Hotspot",
              (long)(now - _idleSince), (unsigned long)_autoOffIdleSec);
        NSError *err = nil;
        if (![self disableHotspotLocked:&err]) {
            AGLog(@"Auto-disable hotspot failed: %@", err.localizedDescription);
        }
        _idleSince = 0;
    }
}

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
        [self setWifiMisEnabled:YES];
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

- (BOOL)hotspotServiceEnabled {
    __block BOOL enabled = NO;
    dispatch_sync(_queue, ^{
        BOOL netrbOn = NO;
        if (self->_fnCreate && self->_fnGetState && self->_fnDestroy) {
            void *client = self->_fnCreate(NULL, nil, NULL);
            if (client) {
                uint32_t state = 0, reason = 0;
                if (self->_fnGetState(client, &state, &reason)) {
                    netrbOn = (state == kAGNetrbStateEnabled);
                }
                self->_fnDestroy(client);
            }
        }
        BOOL ifaceUp = AGIsInterfaceUpRunning("bridge100") || AGIsInterfaceUpRunning("ap1");
        enabled = netrbOn && ifaceUp;
    });
    return enabled;
}

@end
