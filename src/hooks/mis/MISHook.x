#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <net/if.h>
#import <substrate.h>
#import "AGConfig.h"
#import "AGLog.h"

// Exact ABI verified from iOS 17.2 /usr/libexec/misd ObjC type encoding:
// i24@0:8^{mis_ctinterface_tethering_status=BBBI{mis_ctinterface_ct_conn_status=ii[16c]}}16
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

static NSString *AGResolveOfflineNonCellularUplink(NSDictionary *cfg) {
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

static void AGPatchTetheringStatus(ag_mis_tethering_status_t *status, NSDictionary *cfg, NSString *resolved) {
    if (!status || resolved.length == 0) return;
    status->carrier_enabled = true;
    status->user_auth = true;
    status->conn_avail = true;
    status->conn_status.state = 3; // MIS connection active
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

typedef void (*AGMISEventCallbackFn)(int event, void *info, void *arg);
static AGMISEventCallbackFn gEventCallback = NULL;
static void *gEventCallbackArg = NULL;
static dispatch_queue_t gMisQueue = nil;
static BOOL gSyntheticActive = NO;

static CFPropertyListRef hook_SCPreferencesGetValue(void *prefs, CFStringRef key) {
    if (key && CFEqual(key, CFSTR("AirplaneMode"))) {
        NSDictionary *cfg = AGConfigLoad();
        if ([cfg[@"enabled"] boolValue] && [cfg[@"uplink"][@"allow_offline_cellular"] boolValue]) {
            AGLog(@"Offline-cellular bypass: AirplaneMode -> FALSE");
            return kCFBooleanFalse;
        }
    }
    return orig_SCPreferencesGetValue ? orig_SCPreferencesGetValue(prefs, key) : NULL;
}

%hook CoreTelephonyClient

- (instancetype)initWithQueue:(dispatch_queue_t)queue {
    if (queue && !gMisQueue) {
        gMisQueue = queue;
    }
    return %orig;
}

%end

%hook misCTClientSharedInstance

- (BOOL)registerCellularDataStatusNotification:(BOOL)enable
                                      callback:(AGMISEventCallbackFn)cb
                                   callbackArg:(void *)arg {
    BOOL ret = %orig;
    if (enable && ret) {
        gEventCallback = cb;
        gEventCallbackArg = arg;
    } else if (!enable) {
        gEventCallback = NULL;
        gEventCallbackArg = NULL;
    }
    return ret;
}

- (int)getTetheringInterfaceName:(char *)ifname {
    int origRet = %orig;
    char origName[IFNAMSIZ] = {0};
    if (origRet == 0 && ifname) {
        strlcpy(origName, ifname, sizeof(origName));
    }

    NSDictionary *cfg = AGConfigLoad();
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
    NSDictionary *cfg = AGConfigLoad();
    NSString *resolved = AGResolveOfflineNonCellularUplink(cfg);
    if (resolved && enabled) {
        *enabled = YES;
        AGLog(@"Offline-cellular bypass: isDataPlanEnabled -> YES (uplink=%@)", resolved);
        return 0;
    }
    return ret;
}

- (int)getTetheringStatusSync:(ag_mis_tethering_status_t *)status {
    int ret = %orig;
    NSDictionary *cfg = AGConfigLoad();
    NSString *resolved = AGResolveOfflineNonCellularUplink(cfg);
    if (resolved && status) {
        if (ret != 0 || !status->carrier_enabled || !status->user_auth || !status->conn_avail || status->conn_status.state != 3 || status->conn_status.ifname[0] == '\0') {
            AGPatchTetheringStatus(status, cfg, resolved);
            AGLog(@"Offline-cellular bypass: getTetheringStatusSync patched (uplink=%@, origRet=%d)", resolved, ret);
            return 0;
        }
    }
    return ret;
}

- (int)getTetheringStatus:(ag_mis_tethering_status_t *)status {
    int ret = %orig;
    NSDictionary *cfg = AGConfigLoad();
    NSString *resolved = AGResolveOfflineNonCellularUplink(cfg);
    if (resolved && status) {
        if (ret != 0 || !status->carrier_enabled || !status->user_auth || !status->conn_avail || status->conn_status.state != 3 || status->conn_status.ifname[0] == '\0') {
            AGPatchTetheringStatus(status, cfg, resolved);
            AGLog(@"Offline-cellular bypass: getTetheringStatus patched (uplink=%@, origRet=%d)", resolved, ret);
            return 0;
        }
    }
    return ret;
}

- (int)setTetheringActive:(BOOL)active {
    int ret = %orig;
    if (ret != 0) {
        NSDictionary *cfg = AGConfigLoad();
        NSString *resolved = AGResolveOfflineNonCellularUplink(cfg);
        if (resolved) {
            AGLog(@"Offline-cellular bypass: setTetheringActive:%d suppressed CT error %d (uplink=%@)", active, ret, resolved);
            return 0;
        }
    }
    return ret;
}

- (void)convertTetheringStatus:(ag_mis_tethering_status_t *)status CTStatus:(id)ctStatus {
    %orig;
    if (gSyntheticActive && status) {
        NSDictionary *cfg = AGConfigLoad();
        NSString *resolved = AGResolveOfflineNonCellularUplink(cfg);
        if (resolved) {
            AGPatchTetheringStatus(status, cfg, resolved);
        }
    }
}

- (void)convertConnectionStatus:(id)ctConn ctInterfaceConnStatus:(ag_mis_ct_conn_status_t *)outStatus {
    %orig;
    if (gSyntheticActive && outStatus) {
        NSDictionary *cfg = AGConfigLoad();
        NSString *resolved = AGResolveOfflineNonCellularUplink(cfg);
        if (resolved) {
            outStatus->state = 3;
            strlcpy(outStatus->ifname, resolved.UTF8String, sizeof(outStatus->ifname));
        }
    }
}

- (int)activateTethering:(BOOL)active {
    if (!active) {
        gSyntheticActive = NO;
    }
    int ret = %orig;
    if (ret != 0) {
        NSDictionary *cfg = AGConfigLoad();
        NSString *resolved = AGResolveOfflineNonCellularUplink(cfg);
        if (resolved) {
            AGLog(@"Offline-cellular bypass: activateTethering:%d CT failed (%d) -> 0 (uplink=%@)", active, ret, resolved);
            if (active) {
                gSyntheticActive = YES;
                dispatch_queue_t q = gMisQueue ?: dispatch_get_main_queue();
                NSString *uplinkCopy = [resolved copy];
                NSDictionary *cfgCopy = [cfg copy];
                dispatch_async(q, ^{
                    if (!gSyntheticActive || !gEventCallback || !gEventCallbackArg) {
                        return;
                    }
                    ag_mis_tethering_status_t st;
                    memset(&st, 0, sizeof(st));
                    AGPatchTetheringStatus(&st, cfgCopy, uplinkCopy);
                    AGLog(@"Offline-cellular bypass: synthetic tethering_status (state=3, uplink=%@)", uplinkCopy);
                    gEventCallback(1, &st, gEventCallbackArg);
                });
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
    void *scPrefFn = dlsym(RTLD_DEFAULT, "SCPreferencesGetValue");
    if (scPrefFn) {
        MSHookFunction(scPrefFn, (void *)hook_SCPreferencesGetValue, (void **)&orig_SCPreferencesGetValue);
        AGLog(@"Hooked SCPreferencesGetValue at %p", scPrefFn);
    }
    %init;
}
