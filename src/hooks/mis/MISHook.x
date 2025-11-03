#import <Foundation/Foundation.h>
#import <net/if.h>
#import "AGConfig.h"
#import "AGLog.h"

%hook misCTClientSharedInstance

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
    if ([cfg[@"enabled"] boolValue] && [cfg[@"uplink"][@"allow_offline_cellular"] boolValue]) {
        NSString *resolved = AGResolveUplinkInterface(cfg);
        if (resolved.length > 0 && enabled) {
            *enabled = YES;
            AGLog(@"Offline-cellular bypass: isDataPlanEnabled -> YES (uplink=%@)", resolved);
            return 0;
        }
    }
    return ret;
}

- (void)activateTethering:(BOOL)active {
    AGLog(@"activateTethering:%d", active);
    %orig;
}

%end

%ctor {
    AGLogInit(@"mis");
    AGLog(@"AirGateMIS loaded (pid=%d)", getpid());
    %init;
}
