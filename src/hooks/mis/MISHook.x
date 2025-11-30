#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <net/if.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <substrate.h>
#import <time.h>
#import "AGConfig.h"
#import "AGLog.h"

// Exact ABI verified from iOS 17.2 /usr/libexec/misd ObjC type encoding:
// i24@0:8^{mis_ctinterface_tethering_status=BBBI{mis_ctinterface_ct_conn_status=ii[16c]}}16
static const char *kAGExpectedStatusTypeSubstr = "{mis_ctinterface_tethering_status=BBBI{mis_ctinterface_ct_conn_status=ii[16c]}}";

typedef struct {
    int state;
    int pdp_idx;
    char ifname[16];
} ag_mis_ct_conn_status_t;

typedef struct {
    bool carrier_enabled;
    bool user_auth;
    bool conn_avail;
    uint32_t max_hosts;
    ag_mis_ct_conn_status_t conn_status;
} ag_mis_tethering_status_t;

static BOOL gStatusAbiValid = NO;

static os_unfair_lock gStateLock = OS_UNFAIR_LOCK_INIT;
typedef void (*AGMISEventCallbackFn)(int event, void *info, void *arg);
static AGMISEventCallbackFn gEventCallback = NULL;
static void *gEventCallbackArg = NULL;
static dispatch_queue_t gMisQueue = nil;
static BOOL gHotspotRequested = NO;
static BOOL gCtEverActive = NO;
static BOOL gSyntheticActive = NO;

static void AGResetOfflineStateLocked(void) {
    gHotspotRequested = NO;
    gCtEverActive = NO;
    gSyntheticActive = NO;
}

static void AGResetOfflineState(void) {
    os_unfair_lock_lock(&gStateLock);
    AGResetOfflineStateLocked();
    os_unfair_lock_unlock(&gStateLock);
}

static NSString *AGResolveOfflineNonCellularUplink(NSDictionary *cfg) {
    if (!gStatusAbiValid) return nil;
    if (![cfg[@"enabled"] boolValue] || ![cfg[@"uplink"][@"allow_offline_cellular"] boolValue]) {
        return nil;
    }
    NSString *resolved = AGResolveUplinkInterface(cfg);
    if (resolved.length == 0 || [resolved hasPrefix:@"pdp_ip"]) {
        return nil;
    }
    if (if_nametoindex(resolved.UTF8String) == 0) {
        return nil;
    }
    return resolved;
}

static void AGPatchTetheringStatus(ag_mis_tethering_status_t *status, NSDictionary *cfg, NSString *resolved, BOOL forceActiveState) {
    if (!status || resolved.length == 0) return;
    status->carrier_enabled = true;
    status->user_auth = true;
    status->conn_avail = true;
    if (forceActiveState) {
        status->conn_status.state = 3; // MIS connection active
    }
    NSUInteger maxHosts = [cfg[@"hotspot"][@"max_hosts"] unsignedIntegerValue];
    if (maxHosts > 0) {
        status->max_hosts = (uint32_t)maxHosts;
    } else if (status->max_hosts == 0) {
        status->max_hosts = 5;
    }
    strlcpy(status->conn_status.ifname, resolved.UTF8String, sizeof(status->conn_status.ifname));
}

typedef CFPropertyListRef (*AGSCPreferencesGetValueFn)(void *prefs, CFStringRef key);
static AGSCPreferencesGetValueFn orig_SCPreferencesGetValue = NULL;

static time_t gLastAirplaneBypassLogTime = 0;
static NSString *gLastAirplaneBypassUplink = nil;

static CFPropertyListRef hook_SCPreferencesGetValue(void *prefs, CFStringRef key) {
    if (gStatusAbiValid && key && CFEqual(key, CFSTR("AirplaneMode"))) {
        NSDictionary *cfg = AGConfigLoad();
        NSString *resolved = AGResolveOfflineNonCellularUplink(cfg);
        if (resolved) {
            time_t now = time(NULL);
            BOOL shouldLog = NO;
            os_unfair_lock_lock(&gStateLock);
            if (![gLastAirplaneBypassUplink isEqualToString:resolved] || (now - gLastAirplaneBypassLogTime) >= 60) {
                gLastAirplaneBypassUplink = [resolved copy];
                gLastAirplaneBypassLogTime = now;
                shouldLog = YES;
            }
            os_unfair_lock_unlock(&gStateLock);
            if (shouldLog) {
                AGLog(@"Offline-cellular bypass: AirplaneMode -> FALSE (uplink=%@)", resolved);
            }
            return kCFBooleanFalse;
        }
    }
    return orig_SCPreferencesGetValue ? orig_SCPreferencesGetValue(prefs, key) : NULL;
}

%hook CoreTelephonyClient

- (instancetype)initWithQueue:(dispatch_queue_t)queue {
    if (queue) {
        os_unfair_lock_lock(&gStateLock);
        if (!gMisQueue) {
            gMisQueue = queue;
        }
        os_unfair_lock_unlock(&gStateLock);
    }
    return %orig;
}

%end

%hook misCTClientSharedInstance

- (BOOL)registerCellularDataStatusNotification:(BOOL)enable
                                      callback:(AGMISEventCallbackFn)cb
                                   callbackArg:(void *)arg {
    BOOL ret = %orig;
    os_unfair_lock_lock(&gStateLock);
    if (enable && ret) {
        gEventCallback = cb;
        gEventCallbackArg = arg;
    } else if (!enable) {
        gEventCallback = NULL;
        gEventCallbackArg = NULL;
        gHotspotRequested = NO;
        gCtEverActive = NO;
        gSyntheticActive = NO;
    }
    os_unfair_lock_unlock(&gStateLock);
    return ret;
}

- (int)getTetheringInterfaceName:(char *)ifname {
    int origRet = %orig;
    NSDictionary *cfg = AGConfigLoad();
    if (![cfg[@"enabled"] boolValue]) {
        AGResetOfflineState();
        return origRet;
    }

    char origName[IFNAMSIZ] = {0};
    if (origRet == 0 && ifname) {
        strlcpy(origName, ifname, sizeof(origName));
    }

    NSString *resolved = AGResolveUplinkInterface(cfg);
    if (ifname && resolved.length > 0 && if_nametoindex(resolved.UTF8String) != 0) {
        strlcpy(ifname, resolved.UTF8String, IFNAMSIZ);
        AGLog(@"Uplink override: %@ (orig=%s ret=%d)", resolved, origName, origRet);
        return 0;
    }

    AGLog(@"Uplink passthrough: %s (ret=%d)", origName, origRet);
    return origRet;
}

- (unsigned long long)misPdpMaxHosts {
    unsigned long long orig = %orig;
    NSDictionary *cfg = AGConfigLoad();
    if ([cfg[@"enabled"] boolValue]) {
        NSUInteger maxHosts = [cfg[@"hotspot"][@"max_hosts"] unsignedIntegerValue];
        if (maxHosts > 0) {
            AGLog(@"MaxHosts override: %lu (orig=%llu)", (unsigned long)maxHosts, orig);
            return (unsigned long long)maxHosts;
        }
    }
    return orig;
}

- (int)isDataPlanEnabled:(BOOL *)enabled {
    int ret = %orig;
    if (ret == 0 && enabled && *enabled) {
        return ret;
    }
    NSDictionary *cfg = AGConfigLoad();
    NSString *resolved = AGResolveOfflineNonCellularUplink(cfg);
    if (resolved && enabled) {
        *enabled = YES;
        AGLog(@"Offline-cellular bypass: isDataPlanEnabled -> YES (uplink=%@)", resolved);
        return 0;
    }
    return ret;
}

- (int)getTetheringStatus:(ag_mis_tethering_status_t *)status {
    int ret = %orig;
    if (!status) return ret;

    NSDictionary *cfg = AGConfigLoad();
    if (![cfg[@"enabled"] boolValue]) {
        AGResetOfflineState();
        return ret;
    }

    os_unfair_lock_lock(&gStateLock);
    BOOL synth = gSyntheticActive;
    os_unfair_lock_unlock(&gStateLock);

    BOOL ctUnavailable = (ret != 0 || !status->carrier_enabled || !status->user_auth || !status->conn_avail);
    if (!ctUnavailable && !synth) {
        return ret;
    }

    NSString *resolved = AGResolveOfflineNonCellularUplink(cfg);
    if (resolved) {
        AGPatchTetheringStatus(status, cfg, resolved, synth);
        AGLog(@"Offline-cellular bypass: getTetheringStatus patched (uplink=%@, origRet=%d, synth=%d)", resolved, ret, synth);
        return 0;
    }
    return ret;
}

- (void)convertTetheringStatus:(ag_mis_tethering_status_t *)status CTStatus:(id)ctStatus {
    %orig;
    if (!status) return;

    NSDictionary *cfg = AGConfigLoad();
    if (![cfg[@"enabled"] boolValue]) {
        AGResetOfflineState();
        return;
    }

    os_unfair_lock_lock(&gStateLock);
    BOOL req = gHotspotRequested;
    BOOL everActive = gCtEverActive;
    BOOL synth = gSyntheticActive;
    if (req && !synth && status->conn_avail && status->conn_status.state == 3) {
        gCtEverActive = YES;
        everActive = YES;
    }
    os_unfair_lock_unlock(&gStateLock);

    BOOL ctDropped = (!status->conn_avail || (everActive && status->conn_status.state != 3));
    if (!synth && !(req && ctDropped)) {
        return;
    }

    NSString *resolved = AGResolveOfflineNonCellularUplink(cfg);
    if (resolved) {
        if (!synth && req && ctDropped) {
            os_unfair_lock_lock(&gStateLock);
            gSyntheticActive = YES;
            os_unfair_lock_unlock(&gStateLock);
            AGLog(@"Offline-cellular bypass: cellular dropped during active hotspot -> synthetic hold (uplink=%@)", resolved);
        }
        AGPatchTetheringStatus(status, cfg, resolved, YES);
    }
}

- (void)convertConnectionStatus:(id)ctConn ctInterfaceConnStatus:(ag_mis_ct_conn_status_t *)outStatus {
    %orig;
    if (!outStatus) return;

    NSDictionary *cfg = AGConfigLoad();
    if (![cfg[@"enabled"] boolValue]) {
        AGResetOfflineState();
        return;
    }

    os_unfair_lock_lock(&gStateLock);
    BOOL req = gHotspotRequested;
    BOOL everActive = gCtEverActive;
    BOOL synth = gSyntheticActive;
    if (req && !synth && outStatus->state == 3) {
        gCtEverActive = YES;
        everActive = YES;
    }
    os_unfair_lock_unlock(&gStateLock);

    BOOL ctDropped = (everActive && outStatus->state != 3);
    if (!synth && !(req && ctDropped)) {
        return;
    }

    NSString *resolved = AGResolveOfflineNonCellularUplink(cfg);
    if (resolved) {
        if (!synth && req && ctDropped) {
            os_unfair_lock_lock(&gStateLock);
            gSyntheticActive = YES;
            os_unfair_lock_unlock(&gStateLock);
            AGLog(@"Offline-cellular bypass: connection dropped during active hotspot -> synthetic hold (uplink=%@)", resolved);
        }
        outStatus->state = 3;
        strlcpy(outStatus->ifname, resolved.UTF8String, sizeof(outStatus->ifname));
    }
}

- (int)activateTethering:(BOOL)active {
    NSDictionary *cfg = AGConfigLoad();
    if (![cfg[@"enabled"] boolValue]) {
        AGResetOfflineState();
        return %orig;
    }

    os_unfair_lock_lock(&gStateLock);
    gHotspotRequested = active;
    if (!active) {
        gCtEverActive = NO;
        gSyntheticActive = NO;
    }
    os_unfair_lock_unlock(&gStateLock);

    int ret = %orig;
    if (ret != 0) {
        NSString *resolved = AGResolveOfflineNonCellularUplink(cfg);
        if (resolved) {
            AGLog(@"Offline-cellular bypass: activateTethering:%d CT failed (%d) -> 0 (uplink=%@)", active, ret, resolved);
            if (active) {
                dispatch_queue_t q = nil;
                os_unfair_lock_lock(&gStateLock);
                gSyntheticActive = YES;
                q = gMisQueue;
                os_unfair_lock_unlock(&gStateLock);

                if (!q) {
                    AGLog(@"Offline-cellular bypass: gMisQueue not captured; skipping synthetic callback");
                } else {
                    NSString *uplinkCopy = [resolved copy];
                    NSDictionary *cfgCopy = [cfg copy];
                    dispatch_async(q, ^{
                        os_unfair_lock_lock(&gStateLock);
                        BOOL stillActive = gSyntheticActive;
                        AGMISEventCallbackFn cb = gEventCallback;
                        void *cbArg = gEventCallbackArg;
                        os_unfair_lock_unlock(&gStateLock);

                        if (!stillActive || !cb || !cbArg) {
                            return;
                        }
                        ag_mis_tethering_status_t st;
                        memset(&st, 0, sizeof(st));
                        AGPatchTetheringStatus(&st, cfgCopy, uplinkCopy, YES);
                        AGLog(@"Offline-cellular bypass: synthetic tethering_status (state=3, uplink=%@)", uplinkCopy);
                        cb(1, &st, cbArg);
                    });
                }
            }
            return 0;
        }
    }
    AGLog(@"activateTethering:%d (ret=%d)", active, ret);
    return ret;
}

%end

%ctor {
    AGLogInit(@"mis");
    AGLog(@"AirGateMIS loaded (pid=%d)", getpid());

    Class misCls = objc_getClass("misCTClientSharedInstance");
    Method statusMethod = misCls ? class_getInstanceMethod(misCls, @selector(getTetheringStatus:)) : NULL;
    const char *enc = statusMethod ? method_getTypeEncoding(statusMethod) : NULL;
    if (enc && strstr(enc, kAGExpectedStatusTypeSubstr) != NULL) {
        gStatusAbiValid = YES;
        AGLog(@"Verified mis_ctinterface_tethering_status ABI");
    } else {
        gStatusAbiValid = NO;
        AGLog(@"WARNING: mis_ctinterface_tethering_status ABI mismatch (%s); offline-cellular bypass disabled", enc ?: "null");
    }

    void *scPrefFn = dlsym(RTLD_DEFAULT, "SCPreferencesGetValue");
    if (scPrefFn) {
        MSHookFunction(scPrefFn, (void *)hook_SCPreferencesGetValue, (void **)&orig_SCPreferencesGetValue);
        AGLog(@"Hooked SCPreferencesGetValue at %p", scPrefFn);
    }
    %init;
}
