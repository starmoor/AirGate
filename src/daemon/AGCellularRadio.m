#import "AGCellularRadio.h"
#import "AGLog.h"
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>

static const char *AGCTStripTypeQualifiers(const char *t) {
    while (t && *t && strchr("rnNoORV", *t)) t++;
    return t ?: "";
}

static id AGCTMsgObj(id obj, const char *selName) {
    if (!obj) return nil;
    SEL sel = sel_registerName(selName);
    Method m = class_getInstanceMethod(object_getClass(obj), sel);
    if (!m) return nil;
    char *retType = method_copyReturnType(m);
    if (!retType) return nil;
    char code = AGCTStripTypeQualifiers(retType)[0];
    free(retType);
    if (code != '@') return nil;
    return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
}

static NSInteger AGCTMsgInt(id obj, const char *selName, NSInteger fallback) {
    if (!obj) return fallback;
    SEL sel = sel_registerName(selName);
    Method m = class_getInstanceMethod(object_getClass(obj), sel);
    if (!m) return fallback;
    char *retType = method_copyReturnType(m);
    if (!retType) return fallback;
    char code = AGCTStripTypeQualifiers(retType)[0];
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

static BOOL AGCTMsgBool(id obj, const char *selName, BOOL fallback) {
    if (!obj) return fallback;
    SEL sel = sel_registerName(selName);
    Method m = class_getInstanceMethod(object_getClass(obj), sel);
    if (!m) return fallback;
    char *retType = method_copyReturnType(m);
    if (!retType) return fallback;
    char code = AGCTStripTypeQualifiers(retType)[0];
    free(retType);
    switch (code) {
        case 'B': return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel);
        case 'c': return ((signed char (*)(id, SEL))objc_msgSend)(obj, sel) != 0;
        case 'C': return ((unsigned char (*)(id, SEL))objc_msgSend)(obj, sel) != 0;
        case 's': return ((short (*)(id, SEL))objc_msgSend)(obj, sel) != 0;
        case 'S': return ((unsigned short (*)(id, SEL))objc_msgSend)(obj, sel) != 0;
        case 'i': return ((int (*)(id, SEL))objc_msgSend)(obj, sel) != 0;
        case 'I': return ((unsigned int (*)(id, SEL))objc_msgSend)(obj, sel) != 0;
        case 'l': return ((long (*)(id, SEL))objc_msgSend)(obj, sel) != 0;
        case 'L': return ((unsigned long (*)(id, SEL))objc_msgSend)(obj, sel) != 0;
        case 'q': return ((long long (*)(id, SEL))objc_msgSend)(obj, sel) != 0;
        case 'Q': return ((unsigned long long (*)(id, SEL))objc_msgSend)(obj, sel) != 0;
        default:  return fallback;
    }
}

static NSString *AGCTFormatRAT(NSString *raw) {
    if (!raw.length) return @"Unknown";
    if ([raw isEqualToString:@"CTRadioAccessTechnologyNR"]) return @"5G SA";
    if ([raw isEqualToString:@"CTRadioAccessTechnologyNRNSA"]) return @"5G NSA";
    if ([raw isEqualToString:@"CTRadioAccessTechnologyLTE"]) return @"LTE (4G)";
    if ([raw isEqualToString:@"CTRadioAccessTechnologyWCDMA"] ||
        [raw isEqualToString:@"CTRadioAccessTechnologyHSDPA"] ||
        [raw isEqualToString:@"CTRadioAccessTechnologyHSUPA"]) return @"3G (UMTS)";
    if ([raw isEqualToString:@"CTRadioAccessTechnologyEdge"]) return @"2G (EDGE)";
    if ([raw isEqualToString:@"CTRadioAccessTechnologyGPRS"]) return @"2G (GPRS)";
    if ([raw hasPrefix:@"CTRadioAccessTechnology"]) {
        return [raw substringFromIndex:[@"CTRadioAccessTechnology" length]];
    }
    return raw;
}

static NSString *AGCTFormatIndicator(NSInteger ind) {
    switch (ind) {
        case 0: return @"None";
        case 1: return @"GPRS";
        case 2: return @"EDGE";
        case 3: return @"3G";
        case 4: return @"4G";
        case 5: return @"LTE";
        case 6: return @"5G E";
        case 7: return @"LTE+";
        case 8: return @"5G";
        case 9: return @"5G+";
        case 10: return @"5G UW";
        case 11: return @"5G UC";
        default: return [NSString stringWithFormat:@"%ld", (long)ind];
    }
}

static NSString *AGCTFormatCellRAT(NSString *raw) {
    if (!raw.length) return @"";
    if ([raw containsString:@"NR"]) return @"NR";
    if ([raw containsString:@"LTE"]) return @"LTE";
    if ([raw containsString:@"UMTS"] || [raw containsString:@"UTRAN"]) return @"UMTS";
    if ([raw containsString:@"GSM"]) return @"GSM";
    return raw;
}

static double AGCTBandwidthMHzFromRB(NSInteger rb) {
    switch (rb) {
        case 6:   return 1.4;
        case 15:  return 3.0;
        case 25:  return 5.0;
        case 50:  return 10.0;
        case 75:  return 15.0;
        case 100: return 20.0;
        default:  return 0.0;
    }
}

static NSDictionary *AGCTParseCellDict(NSDictionary *raw) {
    if (![raw isKindOfClass:[NSDictionary class]]) return nil;
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    NSString *cellType = [raw[@"kCTCellMonitorCellType"] isKindOfClass:[NSString class]] ? raw[@"kCTCellMonitorCellType"] : @"";
    d[@"serving"] = @([cellType containsString:@"Serving"]);
    NSString *cellRat = [raw[@"kCTCellMonitorCellRadioAccessTechnology"] isKindOfClass:[NSString class]]
        ? AGCTFormatCellRAT(raw[@"kCTCellMonitorCellRadioAccessTechnology"]) : @"";
    if (cellRat.length) d[@"rat"] = cellRat;

    NSNumber *cellId = raw[@"kCTCellMonitorCellId"];
    if ([cellId isKindOfClass:[NSNumber class]] && cellId.longLongValue > 0) {
        d[@"cell_id"] = cellId;
    }
    NSNumber *pid = raw[@"kCTCellMonitorPID"];
    if ([pid isKindOfClass:[NSNumber class]]) {
        d[@"pci"] = pid;
    }
    NSNumber *tac = raw[@"kCTCellMonitorTAC"];
    if ([tac isKindOfClass:[NSNumber class]] && tac.longLongValue > 0) {
        d[@"tac"] = tac;
    }
    NSNumber *band = raw[@"kCTCellMonitorBandInfo"];
    if ([band isKindOfClass:[NSNumber class]] && band.integerValue > 0) {
        d[@"band"] = band;
    }
    NSNumber *arfcn = raw[@"kCTCellMonitorUARFCN"] ?: raw[@"kCTCellMonitorNRARFCN"];
    if ([arfcn isKindOfClass:[NSNumber class]] && arfcn.integerValue > 0) {
        d[@"earfcn"] = arfcn;
    }
    NSNumber *bw = raw[@"kCTCellMonitorBandwidth"];
    if ([bw isKindOfClass:[NSNumber class]] && bw.integerValue > 0) {
        d[@"bandwidth_rb"] = bw;
        double mhz = AGCTBandwidthMHzFromRB(bw.integerValue);
        if (mhz > 0) d[@"bandwidth_mhz"] = @(mhz);
    }
    NSNumber *dep = raw[@"kCTCellMonitorDeploymentType"];
    if ([dep isKindOfClass:[NSNumber class]]) {
        d[@"deployment_type"] = dep;
    }
    NSNumber *mcc = raw[@"kCTCellMonitorMCC"];
    NSNumber *mnc = raw[@"kCTCellMonitorMNC"];
    if ([mcc isKindOfClass:[NSNumber class]] && mcc.integerValue > 0) d[@"mcc"] = mcc.stringValue;
    if ([mnc isKindOfClass:[NSNumber class]]) d[@"mnc"] = [NSString stringWithFormat:@"%02ld", (long)mnc.integerValue];
    NSNumber *rsrp = raw[@"kCTCellMonitorRSRP"];
    if ([rsrp isKindOfClass:[NSNumber class]] && rsrp.integerValue < 0 && rsrp.integerValue > -160) {
        d[@"rsrp"] = rsrp;
    }
    NSNumber *rsrq = raw[@"kCTCellMonitorRSRQ"];
    if ([rsrq isKindOfClass:[NSNumber class]] && rsrq.integerValue < 0 && rsrq.integerValue > -50) {
        d[@"rsrq"] = rsrq;
    }
    return d;
}

static void AGLoadCoreTelephonyOnce(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *handle = dlopen("/System/Library/Frameworks/CoreTelephony.framework/CoreTelephony", RTLD_LAZY);
        if (!handle) {
            AGLog(@"AGCellularRadio: CoreTelephony dlopen failed: %s", dlerror());
        }
    });
}

@implementation AGCellularRadio {
    dispatch_queue_t _queue;
    dispatch_queue_t _ctQueue;
    id _ctClient;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.starmoor.airgate.cellular", DISPATCH_QUEUE_SERIAL);
        _ctQueue = dispatch_queue_create("com.starmoor.airgate.ct.req", DISPATCH_QUEUE_SERIAL);
        AGLoadCoreTelephonyOnce();
    }
    return self;
}

- (NSDictionary<NSString *, id> *)radioInfo {
    __block NSDictionary<NSString *, id> *result = nil;
    dispatch_sync(_queue, ^{
        result = [self queryRadioInfoLocked];
    });
    return result ?: @{@"available": @NO, @"error": @"CoreTelephony unavailable"};
}

- (NSDictionary<NSString *, id> *)queryRadioInfoLocked {
    if (!_ctClient) {
        Class ctcCls = NSClassFromString(@"CoreTelephonyClient");
        if (!ctcCls) {
            return @{@"available": @NO, @"error": @"CoreTelephonyClient class unavailable"};
        }
        SEL initSel = sel_registerName("initWithQueue:");
        if (![ctcCls instancesRespondToSelector:initSel]) {
            return @{@"available": @NO, @"error": @"CoreTelephonyClient initWithQueue unsupported"};
        }
        _ctClient = ((id (*)(id, SEL, dispatch_queue_t))objc_msgSend)([ctcCls alloc], initSel, _ctQueue);
        if (!_ctClient) {
            return @{@"available": @NO, @"error": @"Failed to create CoreTelephonyClient"};
        }
    }
    id client = _ctClient;

    NSError *subErr = nil;
    id subInfo = nil;
    SEL subSel = sel_registerName("getSubscriptionInfoWithError:");
    if ([client respondsToSelector:subSel]) {
        subInfo = ((id (*)(id, SEL, NSError **))objc_msgSend)(client, subSel, &subErr);
    }
    NSArray *subs = AGCTMsgObj(subInfo, "subscriptionsInUse");
    if (![subs isKindOfClass:[NSArray class]] || subs.count == 0) {
        subs = AGCTMsgObj(subInfo, "subscriptions");
    }
    if (![subs isKindOfClass:[NSArray class]] || subs.count == 0) {
        return @{
            @"available": @YES,
            @"sim_count": @0,
            @"sims": @[],
        };
    }

    Class descCls = NSClassFromString(@"CTServiceDescriptor");
    NSMutableArray<NSDictionary *> *sims = [NSMutableArray arrayWithCapacity:subs.count];
    NSDictionary *primarySim = nil;

    for (id ctx in subs) {
        NSMutableDictionary *sim = [NSMutableDictionary dictionary];
        NSInteger slotId = AGCTMsgInt(ctx, "slotID", 0);
        sim[@"slot"] = @(slotId);

        NSString *label = AGCTMsgObj(ctx, "label");
        if ([label isKindOfClass:[NSString class]] && label.length) {
            sim[@"label"] = label;
        }
        id dpObj = AGCTMsgObj(ctx, "userDataPreferred");
        BOOL dataPref = [dpObj isKindOfClass:[NSNumber class]] ? [dpObj boolValue] : NO;
        sim[@"data_preferred"] = @(dataPref);

        // Operator name
        SEL opSel = sel_registerName("getOperatorName:error:");
        if ([client respondsToSelector:opSel]) {
            NSError *e = nil;
            id op = ((id (*)(id, SEL, id, NSError **))objc_msgSend)(client, opSel, ctx, &e);
            if ([op isKindOfClass:[NSString class]] && [(NSString *)op length]) {
                sim[@"carrier"] = op;
            }
        }

        // Data status
        SEL dsSel = sel_registerName("getDataStatus:error:");
        if ([client respondsToSelector:dsSel]) {
            NSError *e = nil;
            id ds = ((id (*)(id, SEL, id, NSError **))objc_msgSend)(client, dsSel, ctx, &e);
            if (ds) {
                sim[@"attached"] = @(AGCTMsgBool(ds, "attached", NO));
                sim[@"data_sim"] = @(AGCTMsgBool(ds, "dataSim", NO));
                NSInteger ind = AGCTMsgInt(ds, "indicator", 0);
                sim[@"indicator"] = AGCTFormatIndicator(ind);
                sim[@"in_home_country"] = @(AGCTMsgBool(ds, "inHomeCountry", YES));
                sim[@"roaming"] = @(!AGCTMsgBool(ds, "inHomeCountry", YES));
                sim[@"new_radio_coverage"] = @(AGCTMsgBool(ds, "newRadioCoverage", NO));
                sim[@"active_contexts"] = @(AGCTMsgInt(ds, "activeContexts", 0));
            }
        }

        // IMS status (VoLTE / VoNR)
        SEL imsSel = sel_registerName("getIMSRegistrationStatus:error:");
        if ([client respondsToSelector:imsSel]) {
            NSError *e = nil;
            id ims = ((id (*)(id, SEL, id, NSError **))objc_msgSend)(client, imsSel, ctx, &e);
            if (ims) {
                sim[@"ims_voice"] = @(AGCTMsgBool(ims, "isRegisteredForVoice", NO));
                sim[@"ims_sms"] = @(AGCTMsgBool(ims, "isRegisteredForSMS", NO));
            }
        }

        // Signal bars
        SEL sigSel = sel_registerName("getSignalStrengthInfo:error:");
        if ([client respondsToSelector:sigSel]) {
            NSError *e = nil;
            id sig = ((id (*)(id, SEL, id, NSError **))objc_msgSend)(client, sigSel, ctx, &e);
            if (sig) {
                NSNumber *bars = AGCTMsgObj(sig, "displayBars") ?: AGCTMsgObj(sig, "bars");
                NSNumber *maxBars = AGCTMsgObj(sig, "maxDisplayBars");
                if ([bars isKindOfClass:[NSNumber class]]) sim[@"bars"] = bars;
                if ([maxBars isKindOfClass:[NSNumber class]]) sim[@"max_bars"] = maxBars;
            }
        }

        // Descriptor-based SPIs (RSRP, SNR, RAT, NR status)
        id desc = nil;
        if (descCls && [descCls respondsToSelector:sel_registerName("descriptorWithSubscriptionContext:")]) {
            desc = ((id (*)(id, SEL, id))objc_msgSend)(descCls, sel_registerName("descriptorWithSubscriptionContext:"), ctx);
        }
        if (desc) {
            SEL ratSel = sel_registerName("getCurrentRat:error:");
            if ([client respondsToSelector:ratSel]) {
                NSError *e = nil;
                id rat = ((id (*)(id, SEL, id, NSError **))objc_msgSend)(client, ratSel, desc, &e);
                if ([rat isKindOfClass:[NSString class]] && [(NSString *)rat length]) {
                    sim[@"rat_raw"] = rat;
                    sim[@"rat"] = AGCTFormatRAT(rat);
                }
            }

            SEL measSel = sel_registerName("getSignalStrengthMeasurements:error:");
            if ([client respondsToSelector:measSel]) {
                NSError *e = nil;
                id m = ((id (*)(id, SEL, id, NSError **))objc_msgSend)(client, measSel, desc, &e);
                if (m) {
                    NSNumber *rsrp = AGCTMsgObj(m, "rsrp");
                    NSNumber *rsrq = AGCTMsgObj(m, "rsrq");
                    NSNumber *snr = AGCTMsgObj(m, "snr");
                    NSNumber *rssi = AGCTMsgObj(m, "rssi");
                    if ([rsrp isKindOfClass:[NSNumber class]]) sim[@"rsrp"] = rsrp;
                    if ([rsrq isKindOfClass:[NSNumber class]]) sim[@"rsrq"] = rsrq;
                    if ([snr isKindOfClass:[NSNumber class]]) sim[@"snr"] = snr;
                    if ([rssi isKindOfClass:[NSNumber class]]) sim[@"rssi"] = rssi;
                }
            }

            SEL nrSel = sel_registerName("getNRStatus:error:");
            if ([client respondsToSelector:nrSel]) {
                NSError *e = nil;
                id nr = ((id (*)(id, SEL, id, NSError **))objc_msgSend)(client, nrSel, desc, &e);
                if (nr) {
                    sim[@"nr_sa_disabled"] = @(AGCTMsgBool(nr, "isSADisabled", NO));
                    sim[@"nr_nsa_disabled"] = @(AGCTMsgBool(nr, "isNSADisabled", NO));
                }
            }
        }

        // Serving & neighbor cell info (async with bounded timeout)
        SEL cellSel = sel_registerName("copyCellInfo:completion:");
        if ([client respondsToSelector:cellSel]) {
            dispatch_semaphore_t sem = dispatch_semaphore_create(0);
            __block id cellInfoObj = nil;
            ((void (*)(id, SEL, id, void (^)(id, NSError *)))objc_msgSend)(client, cellSel, ctx, ^(id info, NSError *e) {
                cellInfoObj = info;
                dispatch_semaphore_signal(sem);
            });
            long timedOut = dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
            id completedCellInfo = (timedOut == 0) ? cellInfoObj : nil;

            NSArray *rawCells = completedCellInfo ? AGCTMsgObj(completedCellInfo, "legacyInfo") : nil;
            if (completedCellInfo && ![rawCells isKindOfClass:[NSArray class]]) {
                // Fallback KVC on "legacyInfo" or "info"
                @try {
                    rawCells = [completedCellInfo valueForKey:@"legacyInfo"];
                } @catch (NSException *ex) {
                    rawCells = nil;
                }
            }
            if ([rawCells isKindOfClass:[NSArray class]] && rawCells.count > 0) {
                NSDictionary *serving = nil;
                NSMutableArray *neighbors = [NSMutableArray array];
                for (id item in rawCells) {
                    NSDictionary *parsed = AGCTParseCellDict(item);
                    if (!parsed) continue;
                    if ([parsed[@"serving"] boolValue] && !serving) {
                        serving = parsed;
                    } else {
                        [neighbors addObject:parsed];
                    }
                }
                if (serving) {
                    sim[@"serving_cell"] = serving;
                    if (!sim[@"mcc"] && serving[@"mcc"]) sim[@"mcc"] = serving[@"mcc"];
                    if (!sim[@"mnc"] && serving[@"mnc"]) sim[@"mnc"] = serving[@"mnc"];
                }
                if (neighbors.count > 0) {
                    sim[@"neighbor_cells"] = neighbors;
                }
            }
        }

        [sims addObject:sim];
        if (!primarySim && (dataPref || [sim[@"data_sim"] boolValue])) {
            primarySim = sim;
        }
    }

    if (!primarySim && sims.count > 0) {
        primarySim = sims.firstObject;
    }

    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    out[@"available"] = @YES;
    out[@"sim_count"] = @(sims.count);
    out[@"sims"] = sims;
    if (primarySim) {
        out[@"primary"] = primarySim;
    }
    return out;
}

@end
