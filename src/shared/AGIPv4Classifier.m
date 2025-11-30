#import "AGIPv4Classifier.h"
#import <arpa/inet.h>

AGIPv4Kind AGClassifyIPv4Kind(NSString * _Nullable ip) {
    if (![ip isKindOfClass:[NSString class]] || ip.length < 7) {
        return AGIPv4KindInvalid;
    }
    struct in_addr addr;
    if (inet_pton(AF_INET, ip.UTF8String, &addr) != 1) {
        return AGIPv4KindInvalid;
    }
    uint32_t v = ntohl(addr.s_addr);
    // 0.0.0.0/8 — RFC 1122 "This host on this network" (unspecified / non-routable)
    if ((v & 0xFF000000u) == 0) return AGIPv4KindInvalid;
    if (v == 0xFFFFFFFFu) return AGIPv4KindBroadcast;

    // 198.18.0.0/15 — RFC 2544 benchmark / Surge, Shadowrocket, Clash Fake-IP
    if ((v & 0xFFFE0000u) == 0xC6120000u) return AGIPv4KindFakeIP;
    // 100.64.0.0/10 — RFC 6598 CGNAT / Tailscale
    if ((v & 0xFFC00000u) == 0x64400000u) return AGIPv4KindCGNAT;
    // 169.254.0.0/16 — Link-Local (APIPA)
    if ((v & 0xFFFF0000u) == 0xA9FE0000u) return AGIPv4KindLinkLocal;
    // 127.0.0.0/8 — Loopback
    if ((v & 0xFF000000u) == 0x7F000000u) return AGIPv4KindLoopback;
    // 172.20.10.0/24 — iOS Personal Hotspot bridge LAN
    if ((v & 0xFFFFFF00u) == 0xAC140A00u) return AGIPv4KindHotspotLAN;
    // 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16 — RFC 1918 Private
    if ((v & 0xFF000000u) == 0x0A000000u) return AGIPv4KindPrivate;
    if ((v & 0xFFF00000u) == 0xAC100000u) return AGIPv4KindPrivate;
    if ((v & 0xFFFF0000u) == 0xC0A80000u) return AGIPv4KindPrivate;
    // 224.0.0.0/4 — Multicast
    if ((v & 0xF0000000u) == 0xE0000000u) return AGIPv4KindMulticast;
    // 240.0.0.0/4 — Reserved
    if ((v & 0xF0000000u) == 0xF0000000u) return AGIPv4KindInvalid;

    return AGIPv4KindPublic;
}

NSDictionary<NSString *, id> *AGClassifyIPv4(NSString * _Nullable ip) {
    AGIPv4Kind k = AGClassifyIPv4Kind(ip);
    switch (k) {
        case AGIPv4KindFakeIP:
            return @{ @"kind": @"fake_ip", @"high_signal": @YES, @"tag_short": @"Fake-IP", @"tag_zh": @"Fake-IP", @"tag_en": @"Fake-IP" };
        case AGIPv4KindCGNAT:
            return @{ @"kind": @"cgnat", @"high_signal": @YES, @"tag_short": @"CGNAT", @"tag_zh": @"CGNAT", @"tag_en": @"CGNAT" };
        case AGIPv4KindLinkLocal:
            return @{ @"kind": @"link_local", @"high_signal": @YES, @"tag_short": @"Link-Local", @"tag_zh": @"无DHCP", @"tag_en": @"Link-Local" };
        case AGIPv4KindLoopback:
            return @{ @"kind": @"loopback", @"high_signal": @YES, @"tag_short": @"Loopback", @"tag_zh": @"回环", @"tag_en": @"Loopback" };
        case AGIPv4KindHotspotLAN:
            return @{ @"kind": @"hotspot_lan", @"high_signal": @NO, @"tag_short": @"LAN", @"tag_zh": @"热点内网", @"tag_en": @"Hotspot LAN" };
        case AGIPv4KindPrivate:
            return @{ @"kind": @"private", @"high_signal": @NO, @"tag_short": @"LAN", @"tag_zh": @"内网", @"tag_en": @"Private" };
        case AGIPv4KindMulticast:
            return @{ @"kind": @"multicast", @"high_signal": @YES, @"tag_short": @"Multicast", @"tag_zh": @"组播", @"tag_en": @"Multicast" };
        case AGIPv4KindBroadcast:
            return @{ @"kind": @"broadcast", @"high_signal": @YES, @"tag_short": @"Broadcast", @"tag_zh": @"广播", @"tag_en": @"Broadcast" };
        case AGIPv4KindPublic:
            return @{ @"kind": @"public", @"high_signal": @YES, @"tag_short": @"Public", @"tag_zh": @"公网", @"tag_en": @"Public" };
        case AGIPv4KindInvalid:
        default:
            return @{ @"kind": @"invalid", @"high_signal": @NO, @"tag_short": @"", @"tag_zh": @"", @"tag_en": @"" };
    }
}

NSString * _Nullable AGIPv4DiagnosticTag(NSString * _Nullable ip, BOOL zh, BOOL includePublic) {
    AGIPv4Kind k = AGClassifyIPv4Kind(ip);
    switch (k) {
        case AGIPv4KindFakeIP:    return @"Fake-IP";
        case AGIPv4KindCGNAT:     return @"CGNAT";
        case AGIPv4KindLinkLocal: return zh ? @"无DHCP" : @"Link-Local";
        case AGIPv4KindLoopback:  return zh ? @"回环" : @"Loopback";
        case AGIPv4KindMulticast: return zh ? @"组播" : @"Multicast";
        case AGIPv4KindPublic:    return includePublic ? (zh ? @"公网" : @"Public") : nil;
        default:                  return nil;
    }
}

NSString * _Nullable AGIPv4HighSignalTag(NSString * _Nullable ip, BOOL zh) {
    return AGIPv4DiagnosticTag(ip, zh, YES);
}

NSString *AGNormalizeCountryCode(NSString * _Nullable codeOrName) {
    if (![codeOrName isKindOfClass:[NSString class]]) return @"";
    NSString *trimmed = [codeOrName stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return @"";

    if (trimmed.length == 2) {
        NSString *up = [trimmed uppercaseString];
        unichar c0 = [up characterAtIndex:0];
        unichar c1 = [up characterAtIndex:1];
        if (c0 >= 'A' && c0 <= 'Z' && c1 >= 'A' && c1 <= 'Z') {
            return up;
        }
    }

    static NSDictionary<NSString *, NSString *> *kNameMap = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        kNameMap = @{
            @"china": @"CN",
            @"hong kong": @"HK",
            @"macau": @"MO",
            @"macao": @"MO",
            @"taiwan": @"TW",
            @"japan": @"JP",
            @"singapore": @"SG",
            @"south korea": @"KR",
            @"korea": @"KR",
            @"republic of korea": @"KR",
            @"united states": @"US",
            @"united states of america": @"US",
            @"usa": @"US",
            @"canada": @"CA",
            @"united kingdom": @"GB",
            @"uk": @"GB",
            @"germany": @"DE",
            @"france": @"FR",
            @"netherlands": @"NL",
            @"australia": @"AU",
            @"switzerland": @"CH",
            @"sweden": @"SE",
            @"norway": @"NO",
            @"finland": @"FI",
            @"ireland": @"IE",
            @"italy": @"IT",
            @"spain": @"ES",
            @"poland": @"PL",
            @"russia": @"RU",
            @"india": @"IN",
            @"thailand": @"TH",
            @"vietnam": @"VN",
            @"malaysia": @"MY",
            @"indonesia": @"ID",
            @"philippines": @"PH",
            @"turkey": @"TR",
            @"brazil": @"BR",
            @"mexico": @"MX",
            @"united arab emirates": @"AE",
            @"israel": @"IL",
            @"new zealand": @"NZ",
            @"south africa": @"ZA",
        };
    });
    return kNameMap[[trimmed lowercaseString]] ?: @"";
}

NSString *AGCountryFlagEmoji(NSString * _Nullable codeOrName) {
    NSString *code = AGNormalizeCountryCode(codeOrName);
    if (code.length != 2) return @"";
    uint32_t base = 0x1F1E6;
    uint32_t u0 = base + ((uint32_t)[code characterAtIndex:0] - 'A');
    uint32_t u1 = base + ((uint32_t)[code characterAtIndex:1] - 'A');
    uint32_t pair[2] = { u0, u1 };
    return [[NSString alloc] initWithBytes:pair length:sizeof(pair) encoding:NSUTF32LittleEndianStringEncoding] ?: @"";
}

NSString *AGCountryBadge(NSString * _Nullable countryCode, NSString * _Nullable countryName) {
    NSString *code = AGNormalizeCountryCode(countryCode);
    if (code.length == 0) {
        code = AGNormalizeCountryCode(countryName);
    }
    if (code.length != 2) {
        return ([countryName isKindOfClass:[NSString class]] && countryName.length > 0) ? countryName : @"";
    }
    NSString *flag = AGCountryFlagEmoji(code);
    return flag.length > 0 ? [NSString stringWithFormat:@"%@ %@", flag, code] : code;
}
