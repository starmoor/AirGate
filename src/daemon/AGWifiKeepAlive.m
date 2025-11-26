#import "AGWifiKeepAlive.h"
#import "AGLog.h"
#import <dlfcn.h>
#import <net/if.h>
#import <notify.h>
#import <sys/ioctl.h>
#import <sys/socket.h>
#import <unistd.h>

typedef uint32_t AG_IOPMAssertionID;
typedef int32_t  AG_IOReturn;
typedef AG_IOReturn (*AG_IOPMAssertionCreateWithName_fn)(CFStringRef type, uint32_t level, CFStringRef name, AG_IOPMAssertionID *outId);
typedef AG_IOReturn (*AG_IOPMAssertionRelease_fn)(AG_IOPMAssertionID assertionId);

typedef CFTypeRef (*AG_WiFiManagerClientCreate_fn)(CFAllocatorRef allocator, int flags);
typedef void (*AG_WiFiManagerClientSetType_fn)(CFTypeRef client, int type);
typedef void (*AG_WiFiManagerClientSetWoWState_fn)(CFTypeRef client, BOOL enabled);

static AG_IOPMAssertionCreateWithName_fn pIOPMAssertionCreateWithName = NULL;
static AG_IOPMAssertionRelease_fn        pIOPMAssertionRelease = NULL;
static AG_WiFiManagerClientCreate_fn     pWiFiManagerClientCreate = NULL;
static AG_WiFiManagerClientSetType_fn    pWiFiManagerClientSetType = NULL;
static AG_WiFiManagerClientSetWoWState_fn pWiFiManagerClientSetWoWState = NULL;

static const uint32_t kAGAssertionLevelOn = 255;
static const int      kAGWiFiClientTypeBackground = 2;

static void AGLoadKeepAliveSymbols(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
        if (iokit) {
            pIOPMAssertionCreateWithName = (AG_IOPMAssertionCreateWithName_fn)dlsym(iokit, "IOPMAssertionCreateWithName");
            pIOPMAssertionRelease        = (AG_IOPMAssertionRelease_fn)dlsym(iokit, "IOPMAssertionRelease");
        }
        void *mwifi = dlopen("/System/Library/PrivateFrameworks/MobileWiFi.framework/MobileWiFi", RTLD_LAZY);
        if (mwifi) {
            pWiFiManagerClientCreate      = (AG_WiFiManagerClientCreate_fn)dlsym(mwifi, "WiFiManagerClientCreate");
            pWiFiManagerClientSetType     = (AG_WiFiManagerClientSetType_fn)dlsym(mwifi, "WiFiManagerClientSetType");
            pWiFiManagerClientSetWoWState = (AG_WiFiManagerClientSetWoWState_fn)dlsym(mwifi, "WiFiManagerClientSetWoWState");
        }
    });
}

static BOOL AGIsIfUpRunning(const char *ifname) {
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

@implementation AGWifiKeepAlive {
    dispatch_queue_t _queue;
    BOOL _globalEnabled;
    NSString *_mode; // "off" | "hotspot" | "always"
    BOOL _suspendedByPowerGuard;

    BOOL _engaged;
    time_t _engagedSince;
    AG_IOPMAssertionID _sysAssertionId;
    BOOL _sysAssertionActive;
    AG_IOPMAssertionID _netAssertionId;
    BOOL _netAssertionActive;
    CFTypeRef _wifiClient;
    BOOL _wifiWowRequested;

    int _netChangeToken;
    int _lockToken;
    NSString *_lastError;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.wifikeyalive", DISPATCH_QUEUE_SERIAL);
        _mode = @"off";
        _netChangeToken = NOTIFY_TOKEN_INVALID;
        _lockToken = NOTIFY_TOKEN_INVALID;
        _lastError = @"";
        AGLoadKeepAliveSymbols();
    }
    return self;
}

- (void)dealloc {
    [self stop];
}

- (BOOL)active {
    return _engaged;
}

- (void)registerWatchersLocked {
    __weak typeof(self) weakSelf = self;
    if (_netChangeToken == NOTIFY_TOKEN_INVALID) {
        notify_register_dispatch("com.apple.system.config.network_change", &_netChangeToken, _queue, ^(int token) {
            (void)token;
            [weakSelf evaluateLocked];
        });
    }
    if (_lockToken == NOTIFY_TOKEN_INVALID) {
        notify_register_dispatch("com.apple.springboard.lockstate", &_lockToken, _queue, ^(int token) {
            (void)token;
            [weakSelf evaluateLocked];
        });
    }
}

- (void)unregisterWatchersLocked {
    if (_netChangeToken != NOTIFY_TOKEN_INVALID) {
        notify_cancel(_netChangeToken);
        _netChangeToken = NOTIFY_TOKEN_INVALID;
    }
    if (_lockToken != NOTIFY_TOKEN_INVALID) {
        notify_cancel(_lockToken);
        _lockToken = NOTIFY_TOKEN_INVALID;
    }
}

- (BOOL)isScreenLockedLocked {
    int tok = _lockToken;
    BOOL tempTok = NO;
    if (tok == NOTIFY_TOKEN_INVALID) {
        if (notify_register_check("com.apple.springboard.lockstate", &tok) != NOTIFY_STATUS_OK) {
            return NO;
        }
        tempTok = YES;
    }
    uint64_t state = 0;
    notify_get_state(tok, &state);
    if (tempTok) notify_cancel(tok);
    return (state != 0);
}

- (void)engageLocked {
    if (_engaged) return;
    _lastError = @"";

    // 1. IOKit PreventUserIdleSystemSleep assertion
    if (pIOPMAssertionCreateWithName) {
        AG_IOPMAssertionID sid = 0;
        AG_IOReturn rc = pIOPMAssertionCreateWithName(
            CFSTR("PreventUserIdleSystemSleep"),
            kAGAssertionLevelOn,
            CFSTR("AirGate Wi-Fi Keep-Alive"),
            &sid
        );
        if (rc == 0) {
            _sysAssertionId = sid;
            _sysAssertionActive = YES;
        } else {
            _lastError = [NSString stringWithFormat:@"PreventUserIdleSystemSleep rc=0x%x", rc];
        }

        // 2. IOKit NetworkClientActive assertion (best-effort)
        AG_IOPMAssertionID nid = 0;
        AG_IOReturn nrc = pIOPMAssertionCreateWithName(
            CFSTR("NetworkClientActive"),
            kAGAssertionLevelOn,
            CFSTR("AirGate Wi-Fi Keep-Alive"),
            &nid
        );
        if (nrc == 0) {
            _netAssertionId = nid;
            _netAssertionActive = YES;
        }
    } else {
        _lastError = @"IOPMAssertionCreateWithName unavailable";
    }

    // 3. MobileWiFi background + WoW client
    if (pWiFiManagerClientCreate && !_wifiClient) {
        _wifiClient = pWiFiManagerClientCreate(kCFAllocatorDefault, 0);
        if (_wifiClient) {
            if (pWiFiManagerClientSetType) {
                pWiFiManagerClientSetType(_wifiClient, kAGWiFiClientTypeBackground);
            }
            if (pWiFiManagerClientSetWoWState) {
                pWiFiManagerClientSetWoWState(_wifiClient, YES);
                _wifiWowRequested = YES;
            }
        }
    }

    _engaged = (_sysAssertionActive || _netAssertionActive || _wifiClient != NULL);
    if (_engaged) {
        _engagedSince = time(NULL);
        AGLog(@"WiFiKeepAlive engaged (mode=%@, sysAssert=%d[%u], netAssert=%d[%u], wifiClient=%d, wow=%d)",
              _mode, _sysAssertionActive, _sysAssertionId, _netAssertionActive, _netAssertionId,
              _wifiClient != NULL, _wifiWowRequested);
        if (self.onEvent) {
            self.onEvent(@"wifi_keepalive.changed", @{
                @"mode": _mode ?: @"off",
                @"active": @YES
            });
        }
    }
}

- (void)releaseLocked {
    BOOL wasEngaged = _engaged;

    if (_sysAssertionActive && pIOPMAssertionRelease) {
        pIOPMAssertionRelease(_sysAssertionId);
    }
    _sysAssertionId = 0;
    _sysAssertionActive = NO;

    if (_netAssertionActive && pIOPMAssertionRelease) {
        pIOPMAssertionRelease(_netAssertionId);
    }
    _netAssertionId = 0;
    _netAssertionActive = NO;

    if (_wifiClient) {
        if (_wifiWowRequested && pWiFiManagerClientSetWoWState) {
            pWiFiManagerClientSetWoWState(_wifiClient, NO);
        }
        CFRelease(_wifiClient);
        _wifiClient = NULL;
    }
    _wifiWowRequested = NO;
    _engaged = NO;
    _engagedSince = 0;

    if (wasEngaged) {
        AGLog(@"WiFiKeepAlive released (mode=%@, powerGuard=%d)", _mode, _suspendedByPowerGuard);
        if (self.onEvent) {
            self.onEvent(@"wifi_keepalive.changed", @{
                @"mode": _mode ?: @"off",
                @"active": @NO
            });
        }
    }
}

- (void)evaluateLocked {
    BOOL wantWatch = _globalEnabled && ![_mode isEqualToString:@"off"];
    if (wantWatch) {
        [self registerWatchersLocked];
    } else {
        [self unregisterWatchersLocked];
    }

    BOOL shouldEngage = NO;
    if (_globalEnabled && !_suspendedByPowerGuard) {
        if ([_mode isEqualToString:@"always"]) {
            shouldEngage = YES;
        } else if ([_mode isEqualToString:@"hotspot"]) {
            shouldEngage = (if_nametoindex("bridge100") != 0 && AGIsIfUpRunning("bridge100"));
        }
    }

    if (shouldEngage) {
        [self engageLocked];
    } else {
        [self releaseLocked];
    }
}

- (void)applyConfig:(NSDictionary *)config {
    dispatch_sync(_queue, ^{
        self->_globalEnabled = [config[@"enabled"] boolValue];
        NSDictionary *ka = [config[@"wifi_keepalive"] isKindOfClass:[NSDictionary class]] ? config[@"wifi_keepalive"] : @{};
        NSString *m = [ka[@"mode"] isKindOfClass:[NSString class]] ? ka[@"mode"] : @"off";
        if ([m isEqualToString:@"always"] || [m isEqualToString:@"hotspot"]) {
            self->_mode = m;
        } else {
            self->_mode = @"off";
        }
        [self evaluateLocked];
    });
}

- (void)setSuspendedByPowerGuard:(BOOL)suspended {
    dispatch_sync(_queue, ^{
        self->_suspendedByPowerGuard = suspended;
        [self evaluateLocked];
    });
}

- (void)reevaluate {
    dispatch_async(_queue, ^{
        [self evaluateLocked];
    });
}

- (void)stop {
    dispatch_sync(_queue, ^{
        self->_mode = @"off";
        self->_suspendedByPowerGuard = NO;
        [self unregisterWatchersLocked];
        [self releaseLocked];
    });
}

- (NSDictionary *)status {
    __block NSDictionary *st = nil;
    dispatch_sync(_queue, ^{
        BOOL hotspotUp = (if_nametoindex("bridge100") != 0 && AGIsIfUpRunning("bridge100"));
        BOOL en0Up = AGIsIfUpRunning("en0");
        st = @{
            @"mode": self->_mode ?: @"off",
            @"active": @(self->_engaged),
            @"suspended_by_power_guard": @(self->_suspendedByPowerGuard),
            @"sys_assertion_active": @(self->_sysAssertionActive),
            @"sys_assertion_id": @(self->_sysAssertionId),
            @"net_assertion_active": @(self->_netAssertionActive),
            @"net_assertion_id": @(self->_netAssertionId),
            @"wifi_client_active": @(self->_wifiClient != NULL),
            @"wow_enabled": @(self->_wifiWowRequested),
            @"hotspot_active": @(hotspotUp),
            @"en0_up": @(en0Up),
            @"screen_locked": @([self isScreenLockedLocked]),
            @"active_since_ts": @((long long)self->_engagedSince),
            @"last_error": self->_lastError ?: @""
        };
    });
    return st;
}

@end
