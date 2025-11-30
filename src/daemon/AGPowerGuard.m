#import "AGPowerGuard.h"
#import "AGLog.h"
#import <dlfcn.h>
#import <notify.h>
#import <stdatomic.h>

typedef CFTypeRef (*AG_IOPSCopyPowerSourcesInfo_fn)(void);
typedef CFArrayRef (*AG_IOPSCopyPowerSourcesList_fn)(CFTypeRef blob);
typedef CFDictionaryRef (*AG_IOPSGetPowerSourceDescription_fn)(CFTypeRef blob, CFTypeRef ps);

static AG_IOPSCopyPowerSourcesInfo_fn pIOPSCopyPowerSourcesInfo = NULL;
static AG_IOPSCopyPowerSourcesList_fn pIOPSCopyPowerSourcesList = NULL;
static AG_IOPSGetPowerSourceDescription_fn pIOPSGetPowerSourceDescription = NULL;

static void AGLoadIOKitPower(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
        if (!h) return;
        pIOPSCopyPowerSourcesInfo = (AG_IOPSCopyPowerSourcesInfo_fn)dlsym(h, "IOPSCopyPowerSourcesInfo");
        pIOPSCopyPowerSourcesList = (AG_IOPSCopyPowerSourcesList_fn)dlsym(h, "IOPSCopyPowerSourcesList");
        pIOPSGetPowerSourceDescription = (AG_IOPSGetPowerSourceDescription_fn)dlsym(h, "IOPSGetPowerSourceDescription");
    });
}

@implementation AGPowerGuard {
    dispatch_queue_t _queue;
    BOOL _globalEnabled;
    NSString *_mode; // "system" | "custom"
    NSInteger _lowBatteryThreshold; // 0 = off/follow system
    BOOL _pauseHeavyOnLpm;
    BOOL _disableHotspotOnLpm;

    int _lpmToken;
    int _pctToken;
    int _srcToken;

    BOOL _lowPowerMode;
    NSInteger _batteryPercent; // -1 if unknown
    BOOL _charging;

    _Atomic(BOOL) _triggered;
    BOOL _pausedHeavy;
    BOOL _disabledHotspot;
    NSString *_triggerReason;
    NSMutableArray<NSString *> *_pausedModules;
    time_t _lastActionTs;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.powerguard", DISPATCH_QUEUE_SERIAL);
        _mode = @"system";
        _lpmToken = NOTIFY_TOKEN_INVALID;
        _pctToken = NOTIFY_TOKEN_INVALID;
        _srcToken = NOTIFY_TOKEN_INVALID;
        _batteryPercent = -1;
        _pausedModules = [NSMutableArray array];
        AGLoadIOKitPower();
    }
    return self;
}

- (void)dealloc {
    [self unregisterNotifications];
}

- (BOOL)triggered {
    return atomic_load(&_triggered);
}

- (void)registerNotifications {
    __weak typeof(self) weakSelf = self;
    if (_lpmToken == NOTIFY_TOKEN_INVALID) {
        notify_register_dispatch("com.apple.system.lowpowermode", &_lpmToken, _queue, ^(int token) {
            (void)token;
            [weakSelf sampleAndEvaluateLocked];
        });
    }
    if (_pctToken == NOTIFY_TOKEN_INVALID) {
        notify_register_dispatch("com.apple.system.powersources.percent", &_pctToken, _queue, ^(int token) {
            (void)token;
            [weakSelf sampleAndEvaluateLocked];
        });
    }
    if (_srcToken == NOTIFY_TOKEN_INVALID) {
        notify_register_dispatch("com.apple.system.powersources.source", &_srcToken, _queue, ^(int token) {
            (void)token;
            [weakSelf sampleAndEvaluateLocked];
        });
    }
}

- (void)unregisterNotifications {
    if (_lpmToken != NOTIFY_TOKEN_INVALID) {
        notify_cancel(_lpmToken);
        _lpmToken = NOTIFY_TOKEN_INVALID;
    }
    if (_pctToken != NOTIFY_TOKEN_INVALID) {
        notify_cancel(_pctToken);
        _pctToken = NOTIFY_TOKEN_INVALID;
    }
    if (_srcToken != NOTIFY_TOKEN_INVALID) {
        notify_cancel(_srcToken);
        _srcToken = NOTIFY_TOKEN_INVALID;
    }
}

- (void)sampleHardwareStateLocked {
    // Low Power Mode: use Darwin notify state as authoritative when available,
    // falling back to NSProcessInfo only if notify_get_state fails.
    BOOL lpm = NO;
    BOOL gotNotify = NO;
    if (_lpmToken != NOTIFY_TOKEN_INVALID) {
        uint64_t state = 0;
        if (notify_get_state(_lpmToken, &state) == NOTIFY_STATUS_OK) {
            lpm = (state != 0);
            gotNotify = YES;
        }
    }
    if (!gotNotify) {
        lpm = [NSProcessInfo processInfo].isLowPowerModeEnabled;
    }
    _lowPowerMode = lpm;

    // Battery percent & charging state via IOKit
    NSInteger pct = -1;
    BOOL charging = NO;
    if (pIOPSCopyPowerSourcesInfo && pIOPSCopyPowerSourcesList && pIOPSGetPowerSourceDescription) {
        CFTypeRef blob = pIOPSCopyPowerSourcesInfo();
        if (blob) {
            CFArrayRef list = pIOPSCopyPowerSourcesList(blob);
            if (list) {
                CFIndex cnt = CFArrayGetCount(list);
                for (CFIndex i = 0; i < cnt; i++) {
                    CFDictionaryRef desc = pIOPSGetPowerSourceDescription(blob, CFArrayGetValueAtIndex(list, i));
                    if (!desc) continue;
                    NSDictionary *d = (__bridge NSDictionary *)desc;
                    NSNumber *cur = d[@"Current Capacity"];
                    NSNumber *max = d[@"Max Capacity"];
                    if (cur && max && max.integerValue > 0) {
                        pct = (cur.integerValue * 100) / max.integerValue;
                    } else if (cur) {
                        pct = cur.integerValue;
                    }
                    NSString *stateStr = d[@"Power Source State"];
                    BOOL isCharging = [d[@"Is Charging"] boolValue];
                    charging = isCharging || [stateStr isEqualToString:@"AC Power"];
                    break;
                }
                CFRelease(list);
            }
            CFRelease(blob);
        }
    }
    _batteryPercent = pct;
    _charging = charging;
}

- (void)applyConfig:(NSDictionary *)config {
    dispatch_async(_queue, ^{
        self->_globalEnabled = [config[@"enabled"] boolValue];
        NSDictionary *p = [config[@"power"] isKindOfClass:[NSDictionary class]] ? config[@"power"] : @{};
        NSString *mode = [p[@"mode"] isKindOfClass:[NSString class]] ? p[@"mode"] : @"system";
        self->_mode = ([mode isEqualToString:@"custom"]) ? @"custom" : @"system";
        self->_lowBatteryThreshold = [p[@"low_battery_threshold"] integerValue];
        if (self->_lowBatteryThreshold < 0) self->_lowBatteryThreshold = 0;
        if (self->_lowBatteryThreshold > 50) self->_lowBatteryThreshold = 50;
        self->_pauseHeavyOnLpm = p[@"pause_heavy_on_lpm"] ? [p[@"pause_heavy_on_lpm"] boolValue] : YES;
        self->_disableHotspotOnLpm = p[@"disable_hotspot_on_lpm"] ? [p[@"disable_hotspot_on_lpm"] boolValue] : NO;

        BOOL wantWatch = self->_globalEnabled
                         && [self->_mode isEqualToString:@"custom"]
                         && (self->_pauseHeavyOnLpm || self->_disableHotspotOnLpm);
        if (wantWatch) {
            [self registerNotifications];
            [self sampleAndEvaluateLocked];
        } else {
            [self unregisterNotifications];
            if (atomic_load(&self->_triggered)) {
                BOOL needRestoreHeavy = self->_pausedHeavy;
                atomic_store(&self->_triggered, NO);
                self->_pausedHeavy = NO;
                self->_disabledHotspot = NO;
                self->_triggerReason = nil;
                [self->_pausedModules removeAllObjects];
                self->_lastActionTs = time(NULL);
                AGLog(@"PowerGuard disarmed and cleared");
                NSArray<NSString *> *(^stateCb)(BOOL, BOOL, BOOL, NSString *) = self.onStateChanged;
                void (^clearCb)(void) = self.onClear;
                if (stateCb) {
                    (void)stateCb(NO, NO, needRestoreHeavy, @"");
                } else if (needRestoreHeavy && clearCb) {
                    clearCb();
                }
                void (^evCb)(NSString *, NSDictionary *) = self.onEvent;
                if (evCb) {
                    evCb(@"power.guard_cleared", @{
                        @"battery_percent": @(self->_batteryPercent),
                        @"charging": @(self->_charging),
                        @"low_power_mode": @(self->_lowPowerMode)
                    });
                }
            }
        }
    });
}

- (void)stop {
    dispatch_sync(_queue, ^{
        [self unregisterNotifications];
        atomic_store(&self->_triggered, NO);
        self->_pausedHeavy = NO;
        self->_disabledHotspot = NO;
        self->_triggerReason = nil;
        [self->_pausedModules removeAllObjects];
    });
}

- (void)sampleAndEvaluateLocked {
    [self sampleHardwareStateLocked];

    BOOL shouldTrigger = NO;
    NSString *reason = nil;

    if (_globalEnabled && [_mode isEqualToString:@"custom"] && (_pauseHeavyOnLpm || _disableHotspotOnLpm)) {
        if (_lowPowerMode) {
            shouldTrigger = YES;
            reason = @"low_power_mode";
        } else if (_lowBatteryThreshold > 0 && !_charging && _batteryPercent >= 0 && _batteryPercent <= _lowBatteryThreshold) {
            shouldTrigger = YES;
            reason = [NSString stringWithFormat:@"low_battery_%ld", (long)_batteryPercent];
        }
    }

    BOOL wasTriggered = atomic_load(&_triggered);
    BOOL wantPauseHeavy = shouldTrigger && _pauseHeavyOnLpm;
    BOOL wantDisableHotspot = shouldTrigger && _disableHotspotOnLpm;

    if (shouldTrigger && !wasTriggered) {
        atomic_store(&_triggered, YES);
        _pausedHeavy = wantPauseHeavy;
        _disabledHotspot = wantDisableHotspot;
        _triggerReason = reason;
        _lastActionTs = time(NULL);
        NSArray<NSString *> *paused = @[];
        NSArray<NSString *> *(^stateCb)(BOOL, BOOL, BOOL, NSString *) = self.onStateChanged;
        NSArray<NSString *> *(^trigCb)(BOOL, BOOL, NSString *) = self.onTrigger;
        if (stateCb) {
            paused = stateCb(wantPauseHeavy, wantDisableHotspot, NO, reason) ?: @[];
        } else if (trigCb) {
            paused = trigCb(wantPauseHeavy, wantDisableHotspot, reason) ?: @[];
        }
        [_pausedModules setArray:paused];
        AGLog(@"PowerGuard triggered (reason=%@, battery=%ld%%, lpm=%d, paused=%@)",
              reason, (long)_batteryPercent, _lowPowerMode, [_pausedModules componentsJoinedByString:@","]);
        void (^evCb)(NSString *, NSDictionary *) = self.onEvent;
        if (evCb) {
            evCb(@"power.guard_triggered", @{
                @"reason": reason ?: @"",
                @"battery_percent": @(_batteryPercent),
                @"low_power_mode": @(_lowPowerMode),
                @"paused_modules": [_pausedModules copy]
            });
        }
    } else if (shouldTrigger && wasTriggered) {
        BOOL needPauseHeavy = wantPauseHeavy && !_pausedHeavy;
        BOOL needRestoreHeavy = !wantPauseHeavy && _pausedHeavy;
        BOOL needDisableHotspot = wantDisableHotspot && !_disabledHotspot;
        _triggerReason = reason;
        if (needPauseHeavy || needRestoreHeavy || needDisableHotspot) {
            _pausedHeavy = wantPauseHeavy;
            _disabledHotspot = wantDisableHotspot;
            _lastActionTs = time(NULL);
            NSArray<NSString *> *deltaPaused = @[];
            NSArray<NSString *> *(^stateCb)(BOOL, BOOL, BOOL, NSString *) = self.onStateChanged;
            NSArray<NSString *> *(^trigCb)(BOOL, BOOL, NSString *) = self.onTrigger;
            void (^clearCb)(void) = self.onClear;
            if (stateCb) {
                deltaPaused = stateCb(needPauseHeavy, needDisableHotspot, needRestoreHeavy, reason) ?: @[];
            } else {
                if (needRestoreHeavy && clearCb) {
                    clearCb();
                }
                if ((needPauseHeavy || needDisableHotspot) && trigCb) {
                    deltaPaused = trigCb(needPauseHeavy, needDisableHotspot, reason) ?: @[];
                }
            }
            if (needRestoreHeavy) {
                BOOL hadHotspot = [_pausedModules containsObject:@"hotspot"];
                [_pausedModules removeAllObjects];
                if (hadHotspot && _disabledHotspot) {
                    [_pausedModules addObject:@"hotspot"];
                }
            }
            for (NSString *mod in deltaPaused) {
                if (![_pausedModules containsObject:mod]) {
                    [_pausedModules addObject:mod];
                }
            }
            AGLog(@"PowerGuard reconciled while triggered (pauseHeavy=%d, disableHotspot=%d, restoreHeavy=%d, paused=%@)",
                  needPauseHeavy, needDisableHotspot, needRestoreHeavy, [_pausedModules componentsJoinedByString:@","]);
        }
    } else if (!shouldTrigger && wasTriggered) {
        BOOL needRestoreHeavy = _pausedHeavy;
        atomic_store(&_triggered, NO);
        _pausedHeavy = NO;
        _disabledHotspot = NO;
        _triggerReason = nil;
        [_pausedModules removeAllObjects];
        _lastActionTs = time(NULL);
        AGLog(@"PowerGuard cleared (battery=%ld%%, charging=%d, lpm=%d)",
              (long)_batteryPercent, _charging, _lowPowerMode);
        NSArray<NSString *> *(^stateCb)(BOOL, BOOL, BOOL, NSString *) = self.onStateChanged;
        void (^clearCb)(void) = self.onClear;
        if (stateCb) {
            (void)stateCb(NO, NO, needRestoreHeavy, @"");
        } else if (needRestoreHeavy && clearCb) {
            clearCb();
        }
        void (^evCb)(NSString *, NSDictionary *) = self.onEvent;
        if (evCb) {
            evCb(@"power.guard_cleared", @{
                @"battery_percent": @(_batteryPercent),
                @"charging": @(_charging),
                @"low_power_mode": @(_lowPowerMode)
            });
        }
    }
}

- (NSDictionary *)status {
    __block NSDictionary *st = nil;
    dispatch_sync(_queue, ^{
        [self sampleHardwareStateLocked];
        st = @{
            @"mode": self->_mode ?: @"system",
            @"low_battery_threshold": @(self->_lowBatteryThreshold),
            @"pause_heavy_on_lpm": @(self->_pauseHeavyOnLpm),
            @"disable_hotspot_on_lpm": @(self->_disableHotspotOnLpm),
            @"low_power_mode": @(self->_lowPowerMode),
            @"battery_percent": @(self->_batteryPercent),
            @"charging": @(self->_charging),
            @"triggered": @(atomic_load(&self->_triggered)),
            @"trigger_reason": self->_triggerReason ?: @"",
            @"paused_modules": [self->_pausedModules copy] ?: @[],
            @"last_action_ts": @((long long)self->_lastActionTs)
        };
    });
    return st;
}

@end
