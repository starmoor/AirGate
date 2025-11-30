#import "AGWiFiRadio.h"
#import "AGLog.h"
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>

static const char *AGStripObjCTypeQualifiers(const char *t) {
    while (t && *t && strchr("rnNoORV", *t)) t++;
    return t ?: "";
}

static id AGMsgObj(id obj, const char *selName) {
    if (!obj) return nil;
    SEL sel = sel_registerName(selName);
    Method m = class_getInstanceMethod(object_getClass(obj), sel);
    if (!m) return nil;
    char *retType = method_copyReturnType(m);
    if (!retType) return nil;
    char code = AGStripObjCTypeQualifiers(retType)[0];
    free(retType);
    if (code != '@') return nil;
    return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
}

static NSInteger AGMsgInt(id obj, const char *selName, NSInteger fallback) {
    if (!obj) return fallback;
    SEL sel = sel_registerName(selName);
    Method m = class_getInstanceMethod(object_getClass(obj), sel);
    if (!m) return fallback;
    char *retType = method_copyReturnType(m);
    if (!retType) return fallback;
    char code = AGStripObjCTypeQualifiers(retType)[0];
    free(retType);
    switch (code) {
        case 'B': return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel) ? 1 : 0;
        case 'c': return (NSInteger)((signed char (*)(id, SEL))objc_msgSend)(obj, sel);
        case 'C': return (NSInteger)((unsigned char (*)(id, SEL))objc_msgSend)(obj, sel);
        case 's': return (NSInteger)((short (*)(id, SEL))objc_msgSend)(obj, sel);
        case 'S': return (NSInteger)((unsigned short (*)(id, SEL))objc_msgSend)(obj, sel);
        case 'i': return (NSInteger)((int (*)(id, SEL))objc_msgSend)(obj, sel);
        case 'I': return (NSInteger)((unsigned int (*)(id, SEL))objc_msgSend)(obj, sel);
        case 'l': return (NSInteger)((long (*)(id, SEL))objc_msgSend)(obj, sel);
        case 'L': return (NSInteger)((unsigned long (*)(id, SEL))objc_msgSend)(obj, sel);
        case 'q': return (NSInteger)((long long (*)(id, SEL))objc_msgSend)(obj, sel);
        case 'Q': return (NSInteger)((unsigned long long (*)(id, SEL))objc_msgSend)(obj, sel);
        default:  return fallback;
    }
}

static double AGMsgDouble(id obj, const char *selName, double fallback) {
    if (!obj) return fallback;
    SEL sel = sel_registerName(selName);
    Method m = class_getInstanceMethod(object_getClass(obj), sel);
    if (!m) return fallback;
    char *retType = method_copyReturnType(m);
    if (!retType) return fallback;
    char code = AGStripObjCTypeQualifiers(retType)[0];
    free(retType);
    if (code == 'd') {
        return ((double (*)(id, SEL))objc_msgSend)(obj, sel);
    }
    if (code == 'f') {
        return (double)((float (*)(id, SEL))objc_msgSend)(obj, sel);
    }
    return fallback;
}

static NSString *AGFormatPHYMode(NSInteger mode) {
    if (mode & 512) return @"802.11be (Wi-Fi 7)";
    if (mode & 256) return @"802.11ax (Wi-Fi 6)";
    if (mode & 16)  return @"802.11ac (Wi-Fi 5)";
    if (mode & 8)   return @"802.11n (Wi-Fi 4)";
    if (mode & 4)   return @"802.11g";
    if (mode & 2)   return @"802.11b";
    if (mode & 1)   return @"802.11a";
    return mode == 0 ? @"None" : [NSString stringWithFormat:@"0x%lx", (long)mode];
}

static NSString *AGFormatBand(NSInteger band) {
    switch (band) {
        case 1: return @"2.4GHz";
        case 2: return @"5GHz";
        case 3: return @"6GHz";
        default: return @"Unknown";
    }
}

static NSString *AGFormatSecurity(NSInteger sec) {
    if (sec == 0 || sec == 512) return @"Open";
    if (sec & 128) return @"WPA3 Personal";
    if (sec & 256) return @"WPA3 Enterprise";
    if (sec & 64)  return @"WPA2/WPA3 Personal";
    if (sec & 32)  return @"WPA2 Enterprise";
    if ((sec & 16) && (sec & 4)) return @"WPA/WPA2 Personal";
    if (sec & 16)  return @"WPA2 Personal";
    if (sec & 8)   return @"WPA Enterprise";
    if (sec & 4)   return @"WPA Personal";
    if (sec & 1)   return @"WEP";
    return [NSString stringWithFormat:@"0x%lx", (long)sec];
}

static NSArray<NSNumber *> *AGParsePerAntennaRSSI(id raw) {
    if (![raw isKindOfClass:[NSData class]]) return @[];
    NSData *data = (NSData *)raw;
    if (data.length < 32) return @[];
    const int32_t *words = (const int32_t *)data.bytes;
    int32_t count = words[1];
    if (count <= 0 || count > 4) return @[];
    NSMutableArray<NSNumber *> *out = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
    for (int32_t i = 0; i < count; i++) {
        int32_t rssi = words[3 + i];
        if (rssi < 0 && rssi > -130) {
            [out addObject:@(rssi)];
        }
    }
    return out;
}

static void AGLoadCoreWiFiOnce(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *handle = dlopen("/System/Library/PrivateFrameworks/CoreWiFi.framework/CoreWiFi", RTLD_LAZY);
        if (!handle) {
            AGLog(@"AGWiFiRadio: CoreWiFi dlopen failed: %s", dlerror());
        }
    });
}

@implementation AGWiFiRadio {
    dispatch_queue_t _queue;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.wifiradio", DISPATCH_QUEUE_SERIAL);
        AGLoadCoreWiFiOnce();
    }
    return self;
}

- (id)createActivatedInterface {
    Class cls = NSClassFromString(@"CWFInterface");
    if (!cls) return nil;
    id iface = [[cls alloc] init];
    if (!iface) return nil;
    SEL actSel = sel_registerName("activate");
    if ([iface respondsToSelector:actSel]) {
        ((void (*)(id, SEL))objc_msgSend)(iface, actSel);
    }
    return iface;
}

- (void)invalidateInterface:(id)iface {
    if (!iface) return;
    SEL invSel = sel_registerName("invalidate");
    if ([iface respondsToSelector:invSel]) {
        ((void (*)(id, SEL))objc_msgSend)(iface, invSel);
    }
}

- (NSDictionary *)radioInfo {
    __block NSDictionary *result = nil;
    dispatch_sync(_queue, ^{
        id iface = [self createActivatedInterface];
        if (!iface) {
            result = @{ @"available": @NO };
            return;
        }

        NSString *ifName = [AGMsgObj(iface, "interfaceName") description] ?: @"en0";
        NSString *ssid = [AGMsgObj(iface, "networkName") description] ?: @"";
        NSString *bssid = [AGMsgObj(iface, "BSSID") description] ?: @"";
        NSString *country = [AGMsgObj(iface, "countryCode") description] ?: @"";

        NSInteger rssi = AGMsgInt(iface, "RSSI", 0);
        NSInteger noise = AGMsgInt(iface, "noise", 0);
        NSInteger snr = (rssi != 0 && noise != 0) ? (rssi - noise) : 0;
        NSInteger cca = AGMsgInt(iface, "CCA", 0);

        double txRate = AGMsgDouble(iface, "txRate", 0.0);
        double rxRate = AGMsgDouble(iface, "rxRate", 0.0);
        NSInteger txPower = AGMsgInt(iface, "txPower", 0);
        NSInteger mcs = AGMsgInt(iface, "MCSIndex", -1);
        NSInteger txNss = AGMsgInt(iface, "txNSS", 0);
        NSInteger maxNss = AGMsgInt(iface, "maxNSSForAP", 0);
        NSInteger guardInterval = AGMsgInt(iface, "guardInterval", 0);
        NSInteger phyRaw = AGMsgInt(iface, "PHYMode", 0);
        NSInteger secRaw = AGMsgInt(iface, "securityType", 0);

        NSArray<NSNumber *> *perAnt = AGParsePerAntennaRSSI(AGMsgObj(iface, "perAntennaRSSI"));

        id chanObj = AGMsgObj(iface, "channel");
        NSInteger chNum = chanObj ? AGMsgInt(chanObj, "channel", 0) : 0;
        NSInteger chBand = chanObj ? AGMsgInt(chanObj, "band", 0) : 0;
        NSInteger chWidth = chanObj ? AGMsgInt(chanObj, "width", 0) : 0;
        NSString *chLabel = chanObj ? ([chanObj description] ?: @"") : @"";

        NSDictionary *awdlInfo = @{};
        id awdl = AGMsgObj(iface, "AWDL");
        if (awdl) {
            NSString *awdlIf = [AGMsgObj(awdl, "interfaceName") description] ?: @"awdl0";
            id peerDb = AGMsgObj(awdl, "AWDLPeerDatabase");
            NSUInteger peerCount = [peerDb respondsToSelector:@selector(count)] ? [peerDb count] : 0;
            NSString *masterCh = [AGMsgObj(awdl, "AWDLMasterChannel") description] ?: @"";
            awdlInfo = @{
                @"interface": awdlIf,
                @"peer_count": @(peerCount),
                @"master_channel": masterCh
            };
        }

        [self invalidateInterface:iface];

        BOOL connected = (ssid.length > 0 || rssi < 0);
        result = @{
            @"available": @YES,
            @"interface": ifName,
            @"connected": @(connected),
            @"ssid": ssid,
            @"bssid": bssid,
            @"country_code": country,
            @"rssi": @(rssi),
            @"noise": @(noise),
            @"snr": @(snr),
            @"cca": @(cca),
            @"per_antenna_rssi": perAnt,
            @"tx_rate_mbps": @(txRate),
            @"rx_rate_mbps": @(rxRate),
            @"tx_power_dbm": @(txPower),
            @"mcs_index": @(mcs),
            @"tx_nss": @(txNss),
            @"max_nss": @(maxNss),
            @"guard_interval": @(guardInterval),
            @"phy_mode": AGFormatPHYMode(phyRaw),
            @"phy_mode_raw": @(phyRaw),
            @"security": AGFormatSecurity(secRaw),
            @"security_raw": @(secRaw),
            @"channel": @{
                @"number": @(chNum),
                @"band": AGFormatBand(chBand),
                @"band_raw": @(chBand),
                @"width_mhz": @(chWidth),
                @"label": chLabel
            },
            @"awdl": awdlInfo
        };
    });
    return result ?: @{ @"available": @NO };
}

- (NSDictionary *)scanNearbyAPsWithError:(NSError **)error {
    __block NSDictionary *result = nil;
    __block NSError *localErr = nil;

    dispatch_sync(_queue, ^{
        id iface = [self createActivatedInterface];
        Class paramCls = NSClassFromString(@"CWFScanParameters");
        SEL scanSel = sel_registerName("performScanWithParameters:error:");
        if (!iface || !paramCls || ![iface respondsToSelector:scanSel]) {
            [self invalidateInterface:iface];
            localErr = [NSError errorWithDomain:@"AirGateWiFiRadio"
                                           code:-32004
                                       userInfo:@{ NSLocalizedDescriptionKey: @"CoreWiFi scan API unavailable" }];
            return;
        }

        id params = [[paramCls alloc] init];
        NSError *scanErr = nil;
        id rawResults = ((id (*)(id, SEL, id, NSError **))objc_msgSend)(iface, scanSel, params, &scanErr);
        [self invalidateInterface:iface];

        if (scanErr && !rawResults) {
            localErr = scanErr;
            return;
        }

        NSMutableArray<NSDictionary *> *networks = [NSMutableArray array];
        // channelKey ("2.4GHz:1") -> @{ channel, band, band_raw, ap_count, strongest_rssi }
        NSMutableDictionary<NSString *, NSMutableDictionary *> *chanAgg = [NSMutableDictionary dictionary];

        if ([rawResults conformsToProtocol:@protocol(NSFastEnumeration)]) {
            for (id r in rawResults) {
                NSString *ssid = [AGMsgObj(r, "networkName") description] ?: @"";
                NSString *bssid = [AGMsgObj(r, "BSSID") description] ?: @"";
                NSInteger rssi = AGMsgInt(r, "RSSI", -100);
                NSInteger noise = AGMsgInt(r, "noise", 0);
                NSInteger secRaw = AGMsgInt(r, "strongestSupportedSecurityType", 0);

                id chObj = AGMsgObj(r, "channel");
                NSInteger chNum = chObj ? AGMsgInt(chObj, "channel", 0) : 0;
                NSInteger chBand = chObj ? AGMsgInt(chObj, "band", 0) : 0;
                NSInteger chWidth = chObj ? AGMsgInt(chObj, "width", 0) : 0;
                NSString *bandStr = AGFormatBand(chBand);

                [networks addObject:@{
                    @"ssid": ssid,
                    @"bssid": bssid,
                    @"rssi": @(rssi),
                    @"noise": @(noise),
                    @"channel": @(chNum),
                    @"band": bandStr,
                    @"band_raw": @(chBand),
                    @"width_mhz": @(chWidth),
                    @"security": AGFormatSecurity(secRaw),
                    @"security_raw": @(secRaw)
                }];

                if (chNum > 0) {
                    NSString *key = [NSString stringWithFormat:@"%ld:%ld", (long)chBand, (long)chNum];
                    NSMutableDictionary *entry = chanAgg[key];
                    if (!entry) {
                        entry = [@{
                            @"channel": @(chNum),
                            @"band": bandStr,
                            @"band_raw": @(chBand),
                            @"ap_count": @(1),
                            @"strongest_rssi": @(rssi)
                        } mutableCopy];
                        chanAgg[key] = entry;
                    } else {
                        entry[@"ap_count"] = @([entry[@"ap_count"] integerValue] + 1);
                        if (rssi > [entry[@"strongest_rssi"] integerValue]) {
                            entry[@"strongest_rssi"] = @(rssi);
                        }
                    }
                }
            }
        }

        [networks sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            return [b[@"rssi"] compare:a[@"rssi"]];
        }];

        NSArray<NSDictionary *> *channels = [[chanAgg allValues] sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            NSComparisonResult br = [a[@"band_raw"] compare:b[@"band_raw"]];
            if (br != NSOrderedSame) return br;
            return [a[@"channel"] compare:b[@"channel"]];
        }];

        result = @{
            @"count": @(networks.count),
            @"networks": networks,
            @"channels": channels
        };
    });

    if (!result && error) {
        *error = localErr ?: [NSError errorWithDomain:@"AirGateWiFiRadio"
                                                 code:-32004
                                             userInfo:@{ NSLocalizedDescriptionKey: @"Wi-Fi scan failed" }];
    }
    return result;
}

@end
