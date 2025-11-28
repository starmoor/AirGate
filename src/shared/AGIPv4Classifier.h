#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, AGIPv4Kind) {
    AGIPv4KindInvalid = 0,
    AGIPv4KindFakeIP,       // 198.18.0.0/15 (RFC 2544 / Proxy Fake-IP)
    AGIPv4KindCGNAT,        // 100.64.0.0/10 (RFC 6598 / Tailscale / Carrier NAT)
    AGIPv4KindLinkLocal,    // 169.254.0.0/16 (APIPA / No DHCP)
    AGIPv4KindLoopback,     // 127.0.0.0/8
    AGIPv4KindHotspotLAN,   // 172.20.10.0/24 (iOS Personal Hotspot)
    AGIPv4KindPrivate,      // 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16
    AGIPv4KindMulticast,    // 224.0.0.0/4
    AGIPv4KindBroadcast,    // 255.255.255.255
    AGIPv4KindPublic        // Routable public IPv4
};

/// Fast offline bitwise classification of an IPv4 address string.
AGIPv4Kind AGClassifyIPv4Kind(NSString * _Nullable ip);

/// Structured classification dictionary: { kind, high_signal, tag_short, tag_zh, tag_en }.
NSDictionary<NSString *, id> *AGClassifyIPv4(NSString * _Nullable ip);

/// Returns a compact badge ONLY for high-signal IPv4 types (Fake-IP, CGNAT, Link-Local, Loopback, Multicast, Public).
/// Returns nil for ordinary RFC1918 / hotspot LAN addresses to avoid visual noise.
NSString * _Nullable AGIPv4HighSignalTag(NSString * _Nullable ip, BOOL zh);

/// Same as AGIPv4HighSignalTag, optionally suppressing the "Public" tag when public IPs are expected.
NSString * _Nullable AGIPv4DiagnosticTag(NSString * _Nullable ip, BOOL zh, BOOL includePublic);

/// Normalize an ISO 3166-1 alpha-2 code or common English country name to uppercase 2-letter code (or empty string).
NSString *AGNormalizeCountryCode(NSString * _Nullable codeOrName);

/// Convert an ISO 3166-1 alpha-2 code (or common country name) into a regional indicator flag emoji, e.g. "🇯🇵".
NSString *AGCountryFlagEmoji(NSString * _Nullable codeOrName);

/// Build a compact country badge such as "🇯🇵 JP" from country code / country name.
NSString *AGCountryBadge(NSString * _Nullable countryCode, NSString * _Nullable countryName);

NS_ASSUME_NONNULL_END
