#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// IPv4 routing table entries (destination, prefix, gateway, interface, flags).
FOUNDATION_EXPORT NSArray<NSDictionary *> *AGListRoutes(void);

/// Longest-prefix route lookup for an IPv4 destination (like `ip route get <ip>`).
FOUNDATION_EXPORT NSDictionary *AGRouteGet(NSString *dstIp);

/// Current system DNS resolver configuration (`nameservers`, `search`).
FOUNDATION_EXPORT NSDictionary *AGGetDnsInfo(void);

/// Flush iOS DNS cache by sending SIGHUP to mDNSResponder.
FOUNDATION_EXPORT BOOL AGFlushDnsCache(NSError **error);

/// Toggle interface UP/DOWN via SIOCSIFFLAGS (like `ip link set <if> up|down`).
FOUNDATION_EXPORT BOOL AGSetLinkUp(NSString *ifname, BOOL up, NSError **error);

/// ARP / Neighbor table for a specific interface or all interfaces (empty string).
FOUNDATION_EXPORT NSArray<NSDictionary *> *AGListNeighbors(NSString * _Nullable ifnameFilter);

/// Concurrent TCP RTT probe across all active uplink-capable adapters.
FOUNDATION_EXPORT NSArray<NSDictionary *> *AGProbeAllUplinks(NSString * _Nullable host, uint16_t port);

NS_ASSUME_NONNULL_END
