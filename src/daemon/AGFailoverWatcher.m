#import "AGFailoverWatcher.h"
#import "AGConfig.h"
#import "AGLog.h"
#import "AGNetworkMonitor.h"
#import <net/if.h>
#import <notify.h>
#import <stdatomic.h>

@implementation AGFailoverWatcher {
    dispatch_queue_t _queue;
    dispatch_queue_t _probeQueue;
    dispatch_source_t _timer;
    int _netChangeToken;
    BOOL _enabled;
    NSString *_uplinkMode;
    NSString *_fallbackIface;
    NSUInteger _consecutiveFailures;
    time_t _failoverSince;
    BOOL _probeInFlight;
    uint64_t _generation;
    _Atomic(BOOL) _timerActive;
    _Atomic(BOOL) _failoverTriggeredFlag;
    NSString *_originalMode;
    NSString *_originalInterface;
    NSString *_activeFallback;
    NSString *_lastReason;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.failover", DISPATCH_QUEUE_SERIAL);
        _probeQueue = dispatch_queue_create("com.starmoor.airgate.failover.probe", DISPATCH_QUEUE_CONCURRENT);
        _netChangeToken = NOTIFY_TOKEN_INVALID;
        _uplinkMode = @"native";
        _fallbackIface = @"pdp_ip0";
        _originalMode = @"";
        _originalInterface = @"";
        _activeFallback = @"";
        _lastReason = @"";
    }
    return self;
}

- (void)dealloc {
    if (_netChangeToken != NOTIFY_TOKEN_INVALID) {
        notify_cancel(_netChangeToken);
        _netChangeToken = NOTIFY_TOKEN_INVALID;
    }
    if (_timer) {
        dispatch_source_cancel(_timer);
        _timer = nil;
    }
}

- (void)registerBridgeWatcherLocked {
    if (_netChangeToken != NOTIFY_TOKEN_INVALID) return;
    __weak typeof(self) weakSelf = self;
    notify_register_dispatch("com.apple.system.config.network_change", &_netChangeToken, _queue, ^(int token) {
        (void)token;
        [weakSelf syncTimerForBridgeLocked];
    });
}

- (void)unregisterBridgeWatcherLocked {
    if (_netChangeToken != NOTIFY_TOKEN_INVALID) {
        notify_cancel(_netChangeToken);
        _netChangeToken = NOTIFY_TOKEN_INVALID;
    }
}

- (void)syncTimerForBridgeLocked {
    if (!_enabled || atomic_load(&_failoverTriggeredFlag) || [_uplinkMode isEqualToString:@"native"]) {
        [self unregisterBridgeWatcherLocked];
        [self stopTimerLocked];
        return;
    }
    [self registerBridgeWatcherLocked];
    if (if_nametoindex("bridge100") != 0) {
        [self startTimerLocked];
    } else {
        [self stopTimerLocked];
        _consecutiveFailures = 0;
    }
}

- (BOOL)active {
    return atomic_load(&_timerActive);
}

- (BOOL)failoverTriggered {
    return atomic_load(&_failoverTriggeredFlag);
}

- (NSString *)originalMode {
    __block NSString *v = @"";
    dispatch_sync(_queue, ^{ v = [self->_originalMode copy] ?: @""; });
    return v;
}

- (NSString *)originalInterface {
    __block NSString *v = @"";
    dispatch_sync(_queue, ^{ v = [self->_originalInterface copy] ?: @""; });
    return v;
}

- (NSString *)activeFallback {
    __block NSString *v = @"";
    dispatch_sync(_queue, ^{ v = [self->_activeFallback copy] ?: @""; });
    return v;
}

- (NSString *)lastReason {
    __block NSString *v = @"";
    dispatch_sync(_queue, ^{ v = [self->_lastReason copy] ?: @""; });
    return v;
}

- (void)applyConfig:(NSDictionary *)config {
    dispatch_async(_queue, ^{
        BOOL en = [config[@"enabled"] boolValue] && [config[@"uplink"][@"failover_enabled"] boolValue];
        NSString *fb = [config[@"uplink"][@"fallback_interface"] isKindOfClass:[NSString class]]
                       && [config[@"uplink"][@"fallback_interface"] length] > 0
                       ? config[@"uplink"][@"fallback_interface"] : @"pdp_ip0";
        NSString *mode = [config[@"uplink"][@"mode"] isKindOfClass:[NSString class]]
                         && [config[@"uplink"][@"mode"] length] > 0
                         ? config[@"uplink"][@"mode"] : @"native";
        self->_enabled = en;
        self->_fallbackIface = [fb copy];
        self->_uplinkMode = [mode copy];

        if (!en) {
            self->_generation++;
            [self unregisterBridgeWatcherLocked];
            [self stopTimerLocked];
            self->_consecutiveFailures = 0;
            atomic_store(&self->_failoverTriggeredFlag, NO);
            self->_activeFallback = @"";
            self->_lastReason = @"";
            self->_failoverSince = 0;
            return;
        }
        [self syncTimerForBridgeLocked];
    });
}

- (void)resetState {
    dispatch_async(_queue, ^{
        self->_generation++;
        [self unregisterBridgeWatcherLocked];
        [self stopTimerLocked];
        self->_enabled = NO;
        self->_consecutiveFailures = 0;
        atomic_store(&self->_failoverTriggeredFlag, NO);
        self->_originalMode = @"";
        self->_originalInterface = @"";
        self->_activeFallback = @"";
        self->_lastReason = @"";
        self->_failoverSince = 0;
    });
}

- (void)stop {
    dispatch_sync(_queue, ^{
        self->_generation++;
        self->_enabled = NO;
        [self unregisterBridgeWatcherLocked];
        [self stopTimerLocked];
    });
}

- (NSDictionary *)status {
    __block NSDictionary *st = nil;
    dispatch_sync(_queue, ^{
        st = @{
            @"enabled": @(self->_enabled),
            @"watching": @(self->_timer != nil),
            @"triggered": @(atomic_load(&self->_failoverTriggeredFlag)),
            @"fallback_interface": self->_fallbackIface ?: @"pdp_ip0",
            @"active_fallback": self->_activeFallback ?: @"",
            @"original_mode": self->_originalMode ?: @"",
            @"original_interface": self->_originalInterface ?: @"",
            @"reason": self->_lastReason ?: @"",
            @"since": @(self->_failoverSince)
        };
    });
    return st;
}

- (void)startTimerLocked {
    if (_timer) return;
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_timer(_timer,
                              dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC),
                              10 * NSEC_PER_SEC,
                              2 * NSEC_PER_SEC);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(_timer, ^{
        [weakSelf checkTickLocked];
    });
    dispatch_resume(_timer);
    atomic_store(&_timerActive, YES);
    AGLog(@"FailoverWatcher started (fallback=%@)", _fallbackIface);
}

- (void)stopTimerLocked {
    if (_timer) {
        dispatch_source_cancel(_timer);
        _timer = nil;
    }
    atomic_store(&_timerActive, NO);
}

- (void)checkTickLocked {
    // Check triggered/disabled first before reading config to uphold idle-zero-timer invariant.
    if (atomic_load(&_failoverTriggeredFlag) || !_enabled) {
        [self unregisterBridgeWatcherLocked];
        [self stopTimerLocked];
        return;
    }

    // Stop timer completely when hotspot bridge disappears; network_change will re-arm.
    if (if_nametoindex("bridge100") == 0) {
        _consecutiveFailures = 0;
        [self stopTimerLocked];
        return;
    }

    if (_probeInFlight) return;

    NSDictionary *cfg = AGConfigLoad();
    if (![cfg[@"enabled"] boolValue] || ![cfg[@"uplink"][@"failover_enabled"] boolValue]) {
        [self unregisterBridgeWatcherLocked];
        [self stopTimerLocked];
        return;
    }

    NSString *mode = [cfg[@"uplink"][@"mode"] isKindOfClass:[NSString class]] ? cfg[@"uplink"][@"mode"] : @"native";
    _uplinkMode = [mode copy];
    if ([mode isEqualToString:@"native"]) {
        [self unregisterBridgeWatcherLocked];
        [self stopTimerLocked];
        return;
    }

    NSString *resolved = AGResolveUplinkInterface(cfg);

    // Don't failover if we are already on the fallback interface
    if (resolved.length > 0 && [resolved isEqualToString:_fallbackIface]) {
        _consecutiveFailures = 0;
        return;
    }

    if (resolved.length == 0) {
        [self handleProbeResultLocked:NO reason:@"no_active_uplink" mode:mode config:cfg];
        return;
    }

    // Run AGProbeInterface off _queue so status/stop never stall for 2.5s.
    _probeInFlight = YES;
    NSString *probeIf = [resolved copy];
    NSString *probeMode = [mode copy];
    uint64_t gen = _generation;
    __weak typeof(self) weakSelf = self;
    dispatch_async(_probeQueue, ^{
        NSDictionary *probe = AGProbeInterface(probeIf, @"223.5.5.5", 443);
        BOOL healthy = [probe[@"ok"] boolValue];
        NSString *reason = healthy ? nil : [NSString stringWithFormat:@"probe_failed:%@", probeIf];
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        dispatch_async(strongSelf->_queue, ^{
            strongSelf->_probeInFlight = NO;
            if (strongSelf->_generation != gen || !strongSelf->_enabled || atomic_load(&strongSelf->_failoverTriggeredFlag)) {
                return;
            }
            if (if_nametoindex("bridge100") == 0) {
                strongSelf->_consecutiveFailures = 0;
                [strongSelf stopTimerLocked];
                return;
            }
            NSDictionary *latestCfg = AGConfigLoad();
            [strongSelf handleProbeResultLocked:healthy reason:reason mode:probeMode config:latestCfg];
        });
    });
}

- (void)handleProbeResultLocked:(BOOL)healthy reason:(NSString *)reason mode:(NSString *)mode config:(NSDictionary *)cfg {
    if (healthy) {
        _consecutiveFailures = 0;
        return;
    }

    _consecutiveFailures++;
    AGLog(@"Failover check failed (%lu/2): %@", (unsigned long)_consecutiveFailures, reason ?: @"unknown");
    if (_consecutiveFailures < 2) return;

    // Verify fallback interface exists before switching
    NSString *targetMode = [_fallbackIface isEqualToString:@"pdp_ip0"] ? @"native" : @"interface";
    NSString *targetIf = [_fallbackIface isEqualToString:@"pdp_ip0"] ? @"" : _fallbackIface;
    if (![targetMode isEqualToString:@"native"] && if_nametoindex(_fallbackIface.UTF8String) == 0) {
        AGLog(@"Failover aborted: fallback interface %@ not present", _fallbackIface);
        return;
    }

    _originalMode = [mode copy];
    _originalInterface = [cfg[@"uplink"][@"interface"] isKindOfClass:[NSString class]] ? [cfg[@"uplink"][@"interface"] copy] : @"";
    atomic_store(&_failoverTriggeredFlag, YES);
    _activeFallback = [_fallbackIface copy];
    _lastReason = [reason copy] ?: @"uplink_unreachable";
    _failoverSince = time(NULL);
    _consecutiveFailures = 0;
    [self unregisterBridgeWatcherLocked];
    [self stopTimerLocked];

    NSDictionary *updated = AGConfigMerge(cfg, @{
        @"uplink": @{
            @"mode": targetMode,
            @"interface": targetIf
        }
    });
    AGConfigSave(updated, nil);
    AGLog(@"Failover triggered: %@ -> %@ (reason=%@)", _originalMode, _activeFallback, _lastReason);

    void (^mutCb)(NSDictionary *) = self.onConfigMutated;
    if (mutCb) {
        dispatch_async(dispatch_get_main_queue(), ^{
            mutCb(updated);
        });
    }

    AGFailoverEventBlock cb = self.onEvent;
    if (cb) {
        NSDictionary *ev = @{
            @"from_mode": _originalMode ?: @"",
            @"to_fallback": _activeFallback ?: @"",
            @"reason": _lastReason ?: @""
        };
        dispatch_async(dispatch_get_main_queue(), ^{
            cb(@"failover.triggered", ev);
        });
    }
}

@end
