#import <Foundation/Foundation.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#import <mach-o/loader.h>
#import <substrate.h>
#import "AGConfig.h"
#import "AGLog.h"

typedef void (*AGWiFiDisassociateFn)(void *mgr, void *dev, int reason);
static AGWiFiDisassociateFn orig_WiFiDeviceManagerDisassociate = NULL;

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

static void *AGLocateDisassociateFunction(void) {
    const struct mach_header_64 *hdr = NULL;
    uint32_t imgCount = _dyld_image_count();
    for (uint32_t idx = 0; idx < imgCount; idx++) {
        const struct mach_header_64 *h = (const struct mach_header_64 *)_dyld_get_image_header(idx);
        if (h && h->filetype == MH_EXECUTE) {
            hdr = h;
            break;
        }
    }
    if (!hdr) return NULL;

    unsigned long cstr_size = 0;
    uint8_t *cstr = getsectiondata(hdr, "__TEXT", "__cstring", &cstr_size);
    unsigned long text_size = 0;
    uint32_t *text = (uint32_t *)getsectiondata(hdr, "__TEXT", "__text", &text_size);
    if (!cstr || !text) return NULL;

    const char *needle = "WiFiDeviceManagerDisassociate";
    size_t nlen = strlen(needle);
    uintptr_t str_addr = 0;
    for (unsigned long i = 0; i + nlen < cstr_size; i++) {
        if (memcmp(cstr + i, needle, nlen) == 0 && cstr[i + nlen] == '\0') {
            if (i == 0 || cstr[i - 1] == '\0') {
                str_addr = (uintptr_t)(cstr + i);
                break;
            }
        }
    }
    if (!str_addr) return NULL;

    uintptr_t target_page = str_addr & ~0xFFFULL;
    uint32_t target_off = (uint32_t)(str_addr & 0xFFFULL);
    unsigned long count = text_size / sizeof(uint32_t);

    for (unsigned long i = 0; i + 1 < count; i++) {
        uint32_t insn = text[i];
        if ((insn & 0x9F000000U) != 0x90000000U) continue;
        uint32_t rd = insn & 0x1FU;
        int64_t immlo = (insn >> 29) & 0x3U;
        int64_t immhi = (insn >> 5) & 0x7FFFFU;
        int64_t imm = (immhi << 2) | immlo;
        if (imm & (1LL << 20)) imm |= ~((1LL << 21) - 1);
        uintptr_t pc = (uintptr_t)&text[i];
        if (((pc & ~0xFFFULL) + (imm << 12)) != target_page) continue;

        uint32_t next = text[i + 1];
        if ((next & 0xFFC00000U) != 0x91000000U) continue;
        uint32_t rn = (next >> 5) & 0x1FU;
        uint32_t imm12 = (next >> 10) & 0xFFFU;
        if (rn == rd && imm12 == target_off) {
            for (unsigned long back = 1; back <= 80 && back <= i; back++) {
                if (text[i - back] == 0xD503237FU) { // pacibsp
                    return (void *)&text[i - back];
                }
            }
        }
    }
    return NULL;
}

%ctor {
    AGLogInit(@"wifi");
    AGLog(@"AirGateWiFi loaded (pid=%d)", getpid());
    void *fn = AGLocateDisassociateFunction();
    if (fn) {
        MSHookFunction(fn, (void *)hook_WiFiDeviceManagerDisassociate, (void **)&orig_WiFiDeviceManagerDisassociate);
        AGLog(@"Hooked WiFiDeviceManagerDisassociate at %p", fn);
    } else {
        AGLog(@"Failed to locate WiFiDeviceManagerDisassociate");
    }
}
