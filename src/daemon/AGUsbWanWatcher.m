#import "AGUsbWanWatcher.h"
#import "AGBridgeManager.h"
#import "AGConfig.h"
#import "AGHotspotController.h"
#import "AGLog.h"
#import <CoreFoundation/CoreFoundation.h>
#import <dlfcn.h>
#import <net/if.h>
#import <stdatomic.h>

typedef const void *AGDynamicStoreRef;
typedef struct {
    CFIndex version;
    void *info;
    const void *(*retain)(const void *info);
    void (*release)(const void *info);
    CFStringRef (*copyDescription)(const void *info);
} AGDynamicStoreContext;
typedef void (*AGDynamicStoreCallBack)(AGDynamicStoreRef store, CFArrayRef changedKeys, void *info);
typedef AGDynamicStoreRef (*AGSCDynamicStoreCreate_t)(CFAllocatorRef, CFStringRef, AGDynamicStoreCallBack, AGDynamicStoreContext *);
typedef Boolean (*AGSCDynamicStoreSetNotificationKeys_t)(AGDynamicStoreRef, CFArrayRef, CFArrayRef);
typedef Boolean (*AGSCDynamicStoreSetDispatchQueue_t)(AGDynamicStoreRef, dispatch_queue_t);

@implementation AGUsbWanWatcher {
    dispatch_queue_t _queue;
    void *_scHandle;
    AGSCDynamicStoreCreate_t _scCreate;
    AGSCDynamicStoreSetNotificationKeys_t _scSetKeys;
    AGSCDynamicStoreSetDispatchQueue_t _scSetQueue;
    AGDynamicStoreRef _store;
    _Atomic(BOOL) _enabledFlag;
    _Atomic(BOOL) _engagedFlag;
    NSString *_mode; // @"nat" or @"bridge"
    NSString *_engagedMode;
    BOOL _autoHotspot;
    NSString *_activeUsbIf;
    NSString *_activeUsbIp;
    NSString *_savedUplinkMode;
    NSString *_savedUplinkIf;
    BOOL _hasSavedUplink;
}

static void AGUsbWanStoreCallback(AGDynamicStoreRef store, CFArrayRef changedKeys, void *info) {
    (void)store;
    (void)changedKeys;
    AGUsbWanWatcher *watcher = (__bridge AGUsbWanWatcher *)info;
    if (!atomic_load(&watcher->_enabledFlag)) return;
    [watcher evaluateLocked];
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.usbwan", DISPATCH_QUEUE_SERIAL);
        _mode = @"nat";
        _autoHotspot = YES;
    }
    return self;
}

- (void)dealloc {
    if (_store) {
        if (_scSetQueue) _scSetQueue(_store, NULL);
        CFRelease(_store);
        _store = NULL;
    }
    if (_scHandle) {
        dlclose(_scHandle);
        _scHandle = NULL;
    }
}

- (BOOL)enabled {
    return atomic_load(&_enabledFlag);
}

- (BOOL)engaged {
    return atomic_load(&_engagedFlag);
}

- (void)applyConfig:(NSDictionary *)config {
    dispatch_sync(_queue, ^{
        BOOL globalEnabled = [config[@"enabled"] boolValue];
        NSDictionary *cfg = config[@"usb_wan"];
        BOOL wantEnabled = globalEnabled && [cfg isKindOfClass:[NSDictionary class]] && [cfg[@"enabled"] boolValue];

        NSString *m = [cfg[@"mode"] isKindOfClass:[NSString class]] ? cfg[@"mode"] : @"nat";
        NSString *newMode = ([m isEqualToString:@"bridge"]) ? @"bridge" : @"nat";
        BOOL newAutoHotspot = !cfg[@"auto_hotspot"] || [cfg[@"auto_hotspot"] boolValue];

        BOOL curEnabled = atomic_load(&self->_enabledFlag);
        BOOL curEngaged = atomic_load(&self->_engagedFlag);

        if (wantEnabled && curEnabled && curEngaged && ![newMode isEqualToString:self->_mode]) {
            [self disengageLocked];
        }

        self->_mode = newMode;
        self->_autoHotspot = newAutoHotspot;

        if (wantEnabled && !curEnabled) {
            atomic_store(&self->_enabledFlag, YES);
            [self startWatcherLocked];
            [self evaluateLocked];
        } else if (!wantEnabled && curEnabled) {
            atomic_store(&self->_enabledFlag, NO);
            [self stopWatcherLocked];
            [self disengageLocked];
        } else if (wantEnabled) {
            [self evaluateLocked];
        }
    });
}

- (void)stop {
    dispatch_sync(_queue, ^{
        atomic_store(&self->_enabledFlag, NO);
        [self stopWatcherLocked];
        [self disengageLocked];
    });
}

- (void)startWatcherLocked {
    if (_store) return;
    if (!_scHandle) {
        _scHandle = dlopen("/System/Library/Frameworks/SystemConfiguration.framework/SystemConfiguration", RTLD_LAZY);
        if (_scHandle) {
            _scCreate = (AGSCDynamicStoreCreate_t)dlsym(_scHandle, "SCDynamicStoreCreate");
            _scSetKeys = (AGSCDynamicStoreSetNotificationKeys_t)dlsym(_scHandle, "SCDynamicStoreSetNotificationKeys");
            _scSetQueue = (AGSCDynamicStoreSetDispatchQueue_t)dlsym(_scHandle, "SCDynamicStoreSetDispatchQueue");
        }
    }
    if (!_scCreate || !_scSetKeys || !_scSetQueue) {
        AGLog(@"USB WAN: SCDynamicStore SPI unavailable");
        return;
    }
    AGDynamicStoreContext ctx = { 0, (__bridge void *)self, NULL, NULL, NULL };
    _store = _scCreate(kCFAllocatorDefault, CFSTR("com.starmoor.airgate.usbwan"), AGUsbWanStoreCallback, &ctx);
    if (!_store) {
        AGLog(@"USB WAN: SCDynamicStoreCreate failed");
        return;
    }
    CFStringRef pattern = CFSTR("State:/Network/Interface/[^/]+/IPv4");
    CFArrayRef patterns = CFArrayCreate(kCFAllocatorDefault, (const void **)&pattern, 1, &kCFTypeArrayCallBacks);
    _scSetKeys(_store, NULL, patterns);
    CFRelease(patterns);
    _scSetQueue(_store, _queue);
    AGLog(@"USB WAN watcher started (mode=%@, auto_hotspot=%d)", _mode, _autoHotspot);
}

- (void)stopWatcherLocked {
    if (_store) {
        if (_scSetQueue) _scSetQueue(_store, NULL);
        CFRelease(_store);
        _store = NULL;
        AGLog(@"USB WAN watcher stopped");
    }
}

- (NSDictionary *)findActiveUsbEthernet {
    for (NSDictionary *info in AGListInterfaces()) {
        if (![info[@"kind"] isEqualToString:@"usb"]) continue;
        if (![info[@"up"] boolValue] || ![info[@"running"] boolValue]) continue;
        NSString *ip = info[@"ipv4"];
        if (ip.length == 0 || [ip hasPrefix:@"169.254."] || [ip hasPrefix:@"127."]) continue;
        return info;
    }
    return nil;
}

- (void)evaluateLocked {
    NSDictionary *usb = [self findActiveUsbEthernet];
    BOOL isEngaged = atomic_load(&_engagedFlag);
    if (usb) {
        NSString *ifname = usb[@"name"];
        NSString *ip = usb[@"ipv4"];
        if (!isEngaged || ![_activeUsbIf isEqualToString:ifname]) {
            [self engageWithInterfaceLocked:ifname ipv4:ip];
        } else {
            _activeUsbIp = [ip copy];
        }
    } else if (isEngaged) {
        [self disengageLocked];
    }
}

- (void)engageWithInterfaceLocked:(NSString *)ifname ipv4:(NSString *)ip {
    // When switching between two USB adapters in bridge mode, detach the previous adapter first.
    if (atomic_load(&_engagedFlag) && [_engagedMode isEqualToString:@"bridge"] &&
        _activeUsbIf.length > 0 && ![_activeUsbIf isEqualToString:ifname]) {
        AGBridgeManager *bm = self.bridgeManager;
        if (bm) {
            [bm setBridgeMember:_activeUsbIf attached:NO error:nil];
            AGLog(@"USB WAN bridge detached previous adapter %@ before attaching %@", _activeUsbIf, ifname);
        }
        atomic_store(&_engagedFlag, NO);
        _engagedMode = nil;
        _activeUsbIf = nil;
        _activeUsbIp = nil;
    }

    AGHotspotController *hs = self.hotspotController;
    if ([_mode isEqualToString:@"bridge"]) {
        // In bridge mode, bridge100 must exist before attaching the USB adapter.
        // If auto_hotspot is enabled and bridge100 is absent, start hotspot first and wait
        // for bridge100 to appear (SCDynamicStore will re-trigger evaluateLocked).
        if (if_nametoindex("bridge100") == 0) {
            if (_autoHotspot && hs && ![hs hotspotServiceEnabled]) {
                NSError *hsErr = nil;
                [hs setHotspotEnabled:YES error:&hsErr];
                if (hsErr) {
                    AGLog(@"USB WAN auto-hotspot failed: %@", hsErr.localizedDescription);
                } else {
                    AGLog(@"USB WAN bridge mode waiting for bridge100 after starting Personal Hotspot");
                }
            }
            return;
        }

        AGBridgeManager *bm = self.bridgeManager;
        if (!bm) return;
        NSError *err = nil;
        if (![bm setBridgeMember:ifname attached:YES error:&err]) {
            AGLog(@"USB WAN bridge attach %@ failed: %@", ifname, err.localizedDescription);
            return;
        }
        _activeUsbIf = [ifname copy];
        _activeUsbIp = [ip copy];
        _engagedMode = @"bridge";
        atomic_store(&_engagedFlag, YES);
        AGLog(@"USB WAN attached: %@ (%@), mode=bridge", ifname, ip);
    } else {
        // NAT router mode: save previous uplink & switch to this USB interface
        NSDictionary *cfg = AGConfigLoad();
        if (!_hasSavedUplink) {
            _savedUplinkMode = [cfg[@"uplink"][@"mode"] copy] ?: @"wifi";
            _savedUplinkIf = [cfg[@"uplink"][@"interface"] copy] ?: @"";
            _hasSavedUplink = YES;
        }
        NSDictionary *merged = AGConfigMerge(cfg, @{
            @"uplink": @{
                @"mode": @"usb",
                @"interface": ifname
            }
        });
        _activeUsbIf = [ifname copy];
        _activeUsbIp = [ip copy];
        _engagedMode = @"nat";
        atomic_store(&_engagedFlag, YES);
        AGLog(@"USB WAN attached: %@ (%@), mode=nat", ifname, ip);

        void (^mutCb)(NSDictionary *) = self.onConfigMutated;
        if (AGConfigSave(merged, nil) && mutCb) {
            dispatch_async(dispatch_get_main_queue(), ^{
                mutCb(merged);
            });
        }

        if (_autoHotspot && hs && ![hs hotspotServiceEnabled]) {
            NSError *hsErr = nil;
            [hs setHotspotEnabled:YES error:&hsErr];
            if (hsErr) AGLog(@"USB WAN auto-hotspot failed: %@", hsErr.localizedDescription);
        }
    }

    void (^evCb)(NSString *, NSDictionary *) = self.onEvent;
    if (evCb) {
        NSDictionary *ev = @{
            @"interface": ifname,
            @"ipv4": ip ?: @"",
            @"mode": _engagedMode ?: _mode
        };
        dispatch_async(dispatch_get_main_queue(), ^{
            evCb(@"usb_wan.attached", ev);
        });
    }
}

- (void)disengageLocked {
    if (!atomic_load(&_engagedFlag)) return;
    NSString *prevIf = _activeUsbIf ?: @"";
    NSString *modeUsed = _engagedMode ?: _mode;
    AGLog(@"USB WAN detached: %@ (mode=%@)", prevIf, modeUsed);

    AGBridgeManager *bm = self.bridgeManager;
    if ([modeUsed isEqualToString:@"bridge"] && prevIf.length > 0 && bm) {
        [bm setBridgeMember:prevIf attached:NO error:nil];
    } else if (_hasSavedUplink) {
        NSDictionary *cfg = AGConfigLoad();
        NSDictionary *merged = AGConfigMerge(cfg, @{
            @"uplink": @{
                @"mode": _savedUplinkMode ?: @"wifi",
                @"interface": _savedUplinkIf ?: @""
            }
        });
        void (^mutCb)(NSDictionary *) = self.onConfigMutated;
        if (AGConfigSave(merged, nil) && mutCb) {
            dispatch_async(dispatch_get_main_queue(), ^{
                mutCb(merged);
            });
        }
    }

    atomic_store(&_engagedFlag, NO);
    _engagedMode = nil;
    _activeUsbIf = nil;
    _activeUsbIp = nil;
    _hasSavedUplink = NO;
    _savedUplinkMode = nil;
    _savedUplinkIf = nil;

    void (^evCb)(NSString *, NSDictionary *) = self.onEvent;
    if (evCb) {
        NSDictionary *ev = @{ @"interface": prevIf };
        dispatch_async(dispatch_get_main_queue(), ^{
            evCb(@"usb_wan.detached", ev);
        });
    }
}

- (NSDictionary *)status {
    __block NSDictionary *out = nil;
    dispatch_sync(_queue, ^{
        out = @{
            @"enabled": @(atomic_load(&self->_enabledFlag)),
            @"engaged": @(atomic_load(&self->_engagedFlag)),
            @"mode": self->_mode ?: @"nat",
            @"auto_hotspot": @(self->_autoHotspot),
            @"usb_iface": self->_activeUsbIf ?: @"",
            @"usb_ipv4": self->_activeUsbIp ?: @"",
            @"saved_uplink_mode": self->_savedUplinkMode ?: @""
        };
    });
    return out;
}

@end
