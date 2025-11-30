#import <Foundation/Foundation.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#import <mach-o/loader.h>
#import <net/if.h>
#import <sys/ioctl.h>
#import <sys/socket.h>
#import <unistd.h>
#if __has_feature(ptrauth_calls) || __has_feature(ptrauth_returns)
#import <ptrauth.h>
#endif
#import <substrate.h>
#import "AGConfig.h"
#import "AGLog.h"

typedef void (*AGWiFiDisassociateFn)(void *mgr, void *dev, int reason);
static AGWiFiDisassociateFn orig_WiFiDeviceManagerDisassociate = NULL;

typedef void (*AGWiFiSetInterfaceRankFn)(void *mgr, void *network, int override, int rank);
static AGWiFiSetInterfaceRankFn orig_WiFiDeviceManagerSetInterfaceRank = NULL;

static uintptr_t gConcurrencyRetAddrs[8];
static size_t gConcurrencyRetCount = 0;

static BOOL AGIsConcurrencyCaller(uintptr_t retAddr) {
    for (size_t i = 0; i < gConcurrencyRetCount; i++) {
        if (gConcurrencyRetAddrs[i] == retAddr) return YES;
    }
    return NO;
}

static BOOL AGIsInterfaceActiveFlags(int fd, const char *ifname) {
    struct ifreq ifr;
    memset(&ifr, 0, sizeof(ifr));
    strlcpy(ifr.ifr_name, ifname, sizeof(ifr.ifr_name));
    if (ioctl(fd, SIOCGIFFLAGS, &ifr) == 0) {
        return ((ifr.ifr_flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING));
    }
    return NO;
}

static BOOL AGIsSoftAPActive(void) {
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) return NO;
    BOOL active = AGIsInterfaceActiveFlags(fd, "bridge100") || AGIsInterfaceActiveFlags(fd, "ap1");
    close(fd);
    return active;
}

static void hook_WiFiDeviceManagerDisassociate(void *mgr, void *dev, int reason) {
    // 0x3ef (1007): SoftAP / MIS tethering-triggered STA disassociation
    if (reason == 0x3ef) {
        NSDictionary *cfg = AGConfigLoad();
        BOOL enabled = [cfg[@"enabled"] boolValue];
        BOOL keepWifi = [cfg[@"hotspot"][@"keep_wifi_connected"] boolValue];
        if (enabled && keepWifi) {
            AGLog(@"Suppressed SoftAP/MIS STA disassociate (reason=0x3ef)");
            return;
        }
    }
    if (orig_WiFiDeviceManagerDisassociate) {
        orig_WiFiDeviceManagerDisassociate(mgr, dev, reason);
    }
}

static void hook_WiFiDeviceManagerSetInterfaceRank(void *mgr, void *network, int override, int rank) {
    // On dual-band STA+SoftAP devices, wifid keeps en0 associated during Personal Hotspot
    // but demotes en0 to kSCNetworkServicePrimaryRankNever (3) with reason "Concurrency",
    // which causes configd/IPMonitor to make pdp_ip0 primary (status bar shows 5G instead of Wi-Fi).
    if (network != NULL && override == 1 && rank == 3) {
        NSDictionary *cfg = AGConfigLoad();
        BOOL enabled = [cfg[@"enabled"] boolValue];
        BOOL keepWifi = [cfg[@"hotspot"][@"keep_wifi_connected"] boolValue];
        if (enabled && keepWifi) {
            void *ra = __builtin_return_address(0);
#if __has_feature(ptrauth_returns)
            ra = ptrauth_strip(ra, ptrauth_key_return_address);
#endif
            BOOL isConcurrency = (gConcurrencyRetCount > 0)
                ? AGIsConcurrencyCaller((uintptr_t)ra)
                : AGIsSoftAPActive();
            if (isConcurrency) {
                AGLog(@"Overrode SoftAP concurrency interface rank (3 -> 0) to keep en0 primary");
                rank = 0; // kSCNetworkServicePrimaryRankDefault
            }
        }
    }
    if (orig_WiFiDeviceManagerSetInterfaceRank) {
        orig_WiFiDeviceManagerSetInterfaceRank(mgr, network, override, rank);
    }
}

static const struct mach_header_64 *AGMainExecutableHeader(void) {
    uint32_t imgCount = _dyld_image_count();
    for (uint32_t idx = 0; idx < imgCount; idx++) {
        const struct mach_header_64 *h = (const struct mach_header_64 *)_dyld_get_image_header(idx);
        if (h && h->filetype == MH_EXECUTE) {
            return h;
        }
    }
    return NULL;
}

static uintptr_t AGFindCStringAddr(const struct mach_header_64 *hdr, const char *needle) {
    unsigned long cstr_size = 0;
    uint8_t *cstr = getsectiondata(hdr, "__TEXT", "__cstring", &cstr_size);
    if (!cstr) return 0;

    size_t nlen = strlen(needle);
    for (unsigned long i = 0; i + nlen < cstr_size; i++) {
        if (memcmp(cstr + i, needle, nlen) == 0 && cstr[i + nlen] == '\0') {
            if (i == 0 || cstr[i - 1] == '\0') {
                return (uintptr_t)(cstr + i);
            }
        }
    }
    return 0;
}

static BOOL AGIsAdrpAddToAddr(const uint32_t *text, unsigned long count, unsigned long i, uintptr_t targetPage, uint32_t targetOff) {
    uint32_t insn = text[i];
    if ((insn & 0x9F000000U) != 0x90000000U) return NO;
    uint32_t rd = insn & 0x1FU;
    int64_t immlo = (insn >> 29) & 0x3U;
    int64_t immhi = (insn >> 5) & 0x7FFFFU;
    int64_t imm = (immhi << 2) | immlo;
    if (imm & (1LL << 20)) imm |= ~((1LL << 21) - 1);
    uintptr_t pc = (uintptr_t)&text[i];
    if (((pc & ~0xFFFULL) + (imm << 12)) != targetPage) return NO;

    // Allow up to 4 intervening instructions between ADRP and matching ADD.
    for (unsigned long delta = 1; delta <= 5 && i + delta < count; delta++) {
        uint32_t next = text[i + delta];
        if ((next & 0xFFC00000U) == 0x91000000U) {
            uint32_t rn = (next >> 5) & 0x1FU;
            uint32_t imm12 = (next >> 10) & 0xFFFU;
            if (rn == rd && imm12 == targetOff) {
                return YES;
            }
        }
        // Stop if rd is overwritten by another ADRP.
        if ((next & 0x9F000000U) == 0x90000000U && (next & 0x1FU) == rd) {
            break;
        }
    }
    return NO;
}

static void *AGLocateFunctionByCString(const char *needle) {
    const struct mach_header_64 *hdr = AGMainExecutableHeader();
    if (!hdr) return NULL;

    uintptr_t str_addr = AGFindCStringAddr(hdr, needle);
    unsigned long text_size = 0;
    uint32_t *text = (uint32_t *)getsectiondata(hdr, "__TEXT", "__text", &text_size);
    if (!str_addr || !text) return NULL;

    uintptr_t target_page = str_addr & ~0xFFFULL;
    uint32_t target_off = (uint32_t)(str_addr & 0xFFFULL);
    unsigned long count = text_size / sizeof(uint32_t);

    for (unsigned long i = 0; i + 1 < count; i++) {
        if (!AGIsAdrpAddToAddr(text, count, i, target_page, target_off)) continue;
        // Prefer arm64e pacibsp prologue when present.
        for (unsigned long back = 1; back <= 80 && back <= i; back++) {
            if (text[i - back] == 0xD503237FU) { // pacibsp
                return (void *)&text[i - back];
            }
        }
        // Fallback for standard arm64 prologues: stp x29, x30, [sp, ...]
        for (unsigned long back = 1; back <= 80 && back <= i; back++) {
            unsigned long idx = i - back;
            uint32_t insn = text[idx];
            if ((insn & 0xFFC07FFFU) == 0xA9807BFDU) { // stp x29, x30, [sp, #imm]!
                return (void *)&text[idx];
            }
            if ((insn & 0xFFC07FFFU) == 0xA9007BFDU) { // stp x29, x30, [sp, #imm]
                unsigned long start = idx;
                for (unsigned long pback = 1; pback <= 8 && pback <= idx; pback++) {
                    uint32_t prev = text[idx - pback];
                    if ((prev & 0xFF8003FFU) == 0xD10003FFU || // sub sp, sp, #imm
                        (prev & 0xFFC003E0U) == 0xA98003E0U) { // stp xA, xB, [sp, #imm]!
                        start = idx - pback;
                        break;
                    }
                }
                return (void *)&text[start];
            }
        }
    }
    return NULL;
}

static void AGLocateConcurrencyCallSites(void *rankFn) {
    const struct mach_header_64 *hdr = AGMainExecutableHeader();
    if (!hdr || !rankFn) return;

    uintptr_t str_addr = AGFindCStringAddr(hdr, " Concurrency");
    unsigned long text_size = 0;
    uint32_t *text = (uint32_t *)getsectiondata(hdr, "__TEXT", "__text", &text_size);
    if (!str_addr || !text) return;

    uintptr_t target_page = str_addr & ~0xFFFULL;
    uint32_t target_off = (uint32_t)(str_addr & 0xFFFULL);
    uintptr_t rankAddr = (uintptr_t)rankFn;
    unsigned long count = text_size / sizeof(uint32_t);

    for (unsigned long i = 0; i + 1 < count && gConcurrencyRetCount < 8; i++) {
        if (!AGIsAdrpAddToAddr(text, count, i, target_page, target_off)) continue;
        // Walk backward up to 24 instructions to find `bl __WiFiDeviceManagerSetInterfaceRank`
        for (unsigned long back = 1; back <= 24 && back <= i; back++) {
            uint32_t insn = text[i - back];
            if ((insn & 0xFC000000U) != 0x94000000U) continue; // BL
            int64_t imm26 = (int64_t)(insn & 0x03FFFFFFU);
            if (imm26 & (1LL << 25)) imm26 |= ~((1LL << 26) - 1);
            uintptr_t pc = (uintptr_t)&text[i - back];
            if (pc + (imm26 << 2) == rankAddr) {
                gConcurrencyRetAddrs[gConcurrencyRetCount++] = (uintptr_t)&text[i - back + 1];
                break;
            }
        }
    }
}

%ctor {
    AGLogInit(@"wifi");
    AGLog(@"AirGateWiFi loaded (pid=%d)", getpid());
    void *disassocFn = AGLocateFunctionByCString("WiFiDeviceManagerDisassociate");
    if (disassocFn) {
        MSHookFunction(disassocFn, (void *)hook_WiFiDeviceManagerDisassociate, (void **)&orig_WiFiDeviceManagerDisassociate);
        AGLog(@"Hooked WiFiDeviceManagerDisassociate at %p", disassocFn);
    } else {
        AGLog(@"Failed to locate WiFiDeviceManagerDisassociate");
    }
    void *rankFn = AGLocateFunctionByCString("__WiFiDeviceManagerSetInterfaceRank");
    if (rankFn) {
        AGLocateConcurrencyCallSites(rankFn);
        MSHookFunction(rankFn, (void *)hook_WiFiDeviceManagerSetInterfaceRank, (void **)&orig_WiFiDeviceManagerSetInterfaceRank);
        AGLog(@"Hooked __WiFiDeviceManagerSetInterfaceRank at %p (concurrency call sites=%zu)", rankFn, gConcurrencyRetCount);
    } else {
        AGLog(@"Failed to locate __WiFiDeviceManagerSetInterfaceRank");
    }
}
