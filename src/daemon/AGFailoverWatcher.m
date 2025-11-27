#import "AGFailoverWatcher.h"
#import "AGConfig.h"
#import "AGLog.h"
#import "AGNetworkMonitor.h"
#import <net/if.h>
#import <notify.h>

@implementation AGFailoverWatcher {
    dispatch_queue_t _queue;
    dispatch_source_t _timer;
    int _netChangeToken;
    BOOL _enabled;
    NSString *_fallbackIface;
    NSUInteger _consecutiveFailures;
    time_t _failoverSince;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.failover", DISPATCH_QUEUE_SERIAL);
        _netChangeToken = NOTIFY_TOKEN_INVALID;
        _fallbackIface = @"pdp_ip0";
        _originalMode = @"";
        _originalInterface = @"";
        _activeFallback = @"";
        _lastReason = @"";
    }
    return self;
}

- (void)dealloc {
    [self stop];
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
    if (!_enabled) {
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
    return _timer != nil;
}

- (void)applyConfig:(NSDictionary *)config {
    dispatch_async(_queue, ^{
        BOOL en = [config[@"enabled"] boolValue] && [config[@"uplink"][@"failover_enabled"] boolValue];
        NSString *fb = [config[@"uplink"][@"fallback_interface"] isKindOfClass:[NSString class]]
                       && [config[@"uplink"][@"fallback_interface"] length] > 0
                       ? config[@"uplink"][@"fallback_interface"] : @"pdp_ip0";
        self->_enabled = en;
        self->_fallbackIface = fb;

        if (!en) {
            [self unregisterBridgeWatcherLocked];
            [self stopTimerLocked];
            self->_consecutiveFailures = 0;
            self->_failoverTriggered = NO;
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
        [self unregisterBridgeWatcherLocked];
        [self stopTimerLocked];
        self->_enabled = NO;
        self->_consecutiveFailures = 0;
        self->_failoverTriggered = NO;
        self->_originalMode = @"";
        self->_originalInterface = @"";
        self->_activeFallback = @"";
        self->_lastReason = @"";
        self->_failoverSince = 0;
    });
}

- (void)stop {
    dispatch_sync(_queue, ^{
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
            @"triggered": @(self->_failoverTriggered),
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
    AGLog(@"FailoverWatcher started (fallback=%@)", _fallbackIface);
}

- (void)stopTimerLocked {
    if (_timer) {
        dispatch_source_cancel(_timer);
        _timer = nil;
    }
}

- (void)checkTickLocked {
    // Stop timer completely when hotspot bridge disappears; network_change will re-arm.
    if (if_nametoindex("bridge100") == 0) {
        _consecutiveFailures = 0;
        [self stopTimerLocked];
        return;
    }

    NSDictionary *cfg = AGConfigLoad();
    if (![cfg[@"enabled"] boolValue] || ![cfg[@"uplink"][@"failover_enabled"] boolValue]) {
        [self stopTimerLocked];
        return;
    }

    NSString *mode = cfg[@"uplink"][@"mode"] ?: @"wifi";
    if ([mode isEqualToString:@"native"]) return;

    NSString *resolved = AGResolveUplinkInterface(cfg);

    // If already failed over, check if fallback is still needed
    if (_failoverTriggered) {
        return;
    }

    // Don't failover if we are already on the fallback interface
    if (resolved.length > 0 && [resolved isEqualToString:_fallbackIface]) {
        _consecutiveFailures = 0;
        return;
    }

    BOOL healthy = NO;
    NSString *reason = nil;
    if (resolved.length == 0) {
        reason = @"no_active_uplink";
    } else {
        NSDictionary *probe = AGProbeInterface(resolved, @"223.5.5.5", 443);
        if ([probe[@"ok"] boolValue]) {
            healthy = YES;
        } else {
            reason = [NSString stringWithFormat:@"probe_failed:%@", resolved];
        }
    }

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
    _failoverTriggered = YES;
    _activeFallback = [_fallbackIface copy];
    _lastReason = [reason copy] ?: @"uplink_unreachable";
    _failoverSince = time(NULL);
    _consecutiveFailures = 0;

    NSDictionary *updated = AGConfigMerge(cfg, @{
        @"uplink": @{
            @"mode": targetMode,
            @"interface": targetIf
        }
    });
    AGConfigSave(updated, nil);
    AGLog(@"Failover triggered: %@ -> %@ (reason=%@)", _originalMode, _activeFallback, _lastReason);

    AGFailoverEventBlock cb = self.onEvent;
    if (cb) {
        cb(@"failover.triggered", @{
            @"from_mode": _originalMode ?: @"",
            @"to_fallback": _activeFallback ?: @"",
            @"reason": _lastReason ?: @""
        });
    }
}

@end
