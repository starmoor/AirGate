#import "AGUsbWanWatcher.h"
#import "AGBridgeManager.h"
#import "AGConfig.h"
#import "AGHotspotController.h"
#import "AGLog.h"
#import <CoreFoundation/CoreFoundation.h>
#import <dlfcn.h>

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
    NSString *_mode; // @"nat" or @"bridge"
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
    [watcher evaluateInterfaces];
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
    [self stop];
}

- (void)applyConfig:(NSDictionary *)config {
    dispatch_sync(_queue, ^{
        BOOL globalEnabled = [config[@"enabled"] boolValue];
        NSDictionary *cfg = config[@"usb_wan"];
        BOOL wantEnabled = globalEnabled && [cfg isKindOfClass:[NSDictionary class]] && [cfg[@"enabled"] boolValue];

        NSString *m = [cfg[@"mode"] isKindOfClass:[NSString class]] ? cfg[@"mode"] : @"nat";
        _mode = ([m isEqualToString:@"bridge"]) ? @"bridge" : @"nat";
        _autoHotspot = !cfg[@"auto_hotspot"] || [cfg[@"auto_hotspot"] boolValue];

        if (wantEnabled && !_enabled) {
            _enabled = YES;
            [self startWatcherLocked];
            [self evaluateLocked];
        } else if (!wantEnabled && _enabled) {
            _enabled = NO;
            [self stopWatcherLocked];
            [self disengageLocked];
        } else if (_enabled) {
            [self evaluateLocked];
        }
    });
}

- (void)stop {
    dispatch_sync(_queue, ^{
        _enabled = NO;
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

- (void)evaluateInterfaces {
    dispatch_async(_queue, ^{
        if (!_enabled) return;
        [self evaluateLocked];
    });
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
    if (usb) {
        NSString *ifname = usb[@"name"];
        NSString *ip = usb[@"ipv4"];
        if (!_engaged || ![_activeUsbIf isEqualToString:ifname]) {
            [self engageWithInterfaceLocked:ifname ipv4:ip];
        } else {
            _activeUsbIp = ip;
        }
    } else if (_engaged) {
        [self disengageLocked];
    }
}

- (void)engageWithInterfaceLocked:(NSString *)ifname ipv4:(NSString *)ip {
    AGLog(@"USB WAN attached: %@ (%@), mode=%@", ifname, ip, _mode);
    _activeUsbIf = [ifname copy];
    _activeUsbIp = [ip copy];
    _engaged = YES;

    if ([_mode isEqualToString:@"bridge"]) {
        NSError *err = nil;
        if (self.bridgeManager) {
            [self.bridgeManager setBridgeMember:ifname attached:YES error:&err];
            if (err) AGLog(@"USB WAN bridge attach %@ failed: %@", ifname, err.localizedDescription);
        }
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
        if (AGConfigSave(merged, nil) && self.onConfigMutated) {
            void (^cb)(NSDictionary *) = self.onConfigMutated;
            dispatch_async(dispatch_get_main_queue(), ^{
                cb(merged);
            });
        }
    }

    if (_autoHotspot && self.hotspotController && ![self.hotspotController hotspotServiceEnabled]) {
        NSError *hsErr = nil;
        [self.hotspotController setHotspotEnabled:YES error:&hsErr];
        if (hsErr) AGLog(@"USB WAN auto-hotspot failed: %@", hsErr.localizedDescription);
    }

    if (self.onEvent) {
        NSDictionary *ev = @{
            @"interface": ifname,
            @"ipv4": ip ?: @"",
            @"mode": _mode
        };
        void (^evCb)(NSString *, NSDictionary *) = self.onEvent;
        dispatch_async(dispatch_get_main_queue(), ^{
            evCb(@"usb_wan.attached", ev);
        });
    }
}

- (void)disengageLocked {
    if (!_engaged) return;
    NSString *prevIf = _activeUsbIf ?: @"";
    AGLog(@"USB WAN detached: %@ (mode=%@)", prevIf, _mode);

    if ([_mode isEqualToString:@"bridge"] && prevIf.length > 0 && self.bridgeManager) {
        [self.bridgeManager setBridgeMember:prevIf attached:NO error:nil];
    } else if (_hasSavedUplink) {
        NSDictionary *cfg = AGConfigLoad();
        NSDictionary *merged = AGConfigMerge(cfg, @{
            @"uplink": @{
                @"mode": _savedUplinkMode ?: @"wifi",
                @"interface": _savedUplinkIf ?: @""
            }
        });
        if (AGConfigSave(merged, nil) && self.onConfigMutated) {
            void (^cb)(NSDictionary *) = self.onConfigMutated;
            dispatch_async(dispatch_get_main_queue(), ^{
                cb(merged);
            });
        }
    }

    _engaged = NO;
    _activeUsbIf = nil;
    _activeUsbIp = nil;
    _hasSavedUplink = NO;
    _savedUplinkMode = nil;
    _savedUplinkIf = nil;

    if (self.onEvent) {
        NSDictionary *ev = @{ @"interface": prevIf };
        void (^evCb)(NSString *, NSDictionary *) = self.onEvent;
        dispatch_async(dispatch_get_main_queue(), ^{
            evCb(@"usb_wan.detached", ev);
        });
    }
}

- (NSDictionary *)status {
    __block NSDictionary *out = nil;
    dispatch_sync(_queue, ^{
        out = @{
            @"enabled": @(_enabled),
            @"engaged": @(_engaged),
            @"mode": _mode ?: @"nat",
            @"auto_hotspot": @(_autoHotspot),
            @"usb_iface": _activeUsbIf ?: @"",
            @"usb_ipv4": _activeUsbIp ?: @"",
            @"saved_uplink_mode": _savedUplinkMode ?: @""
        };
    });
    return out;
}

@end
