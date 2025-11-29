#pragma once

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

BOOL AGAppIsZh(void);
BOOL AGAppIsRu(void);
NSString *AGL(NSString *zh, NSString *en);
NSString *AGL3(NSString *zh, NSString *en, NSString *ru);

/// Human-readable adapter title, e.g. "Wi-Fi", "VPN 隧道", "个人热点网桥".
NSString *AGAdapterDisplayName(NSDictionary *iface);

/// Short human-readable label with interface ID, e.g. "VPN 隧道 (utun13)".
NSString *AGAdapterShortLabel(NSString *ifname, NSArray<NSDictionary *> * _Nullable ifaces);

/// Human-readable uplink mode title.
NSString *AGUplinkModeTitle(NSString *mode);

/// Concise purpose/description of what this kernel interface does.
NSString *AGAdapterPurpose(NSDictionary *iface);

/// Grouping bucket for All Interfaces view: 0=Active, 1=System/Background, 2=Idle/Unconfigured.
NSInteger AGAdapterGroupBucket(NSDictionary *iface, NSString * _Nullable resolvedUplink);

/// Whether this adapter belongs in the primary Windows-style adapter list (hides lo0/awdl0/idle system utuns).
BOOL AGIsPrimaryAdapter(NSDictionary *iface, NSString * _Nullable resolvedUplink);

/// Whether this adapter can be manually pinned as hotspot uplink.
BOOL AGCanBeUplinkAdapter(NSDictionary *iface);

/// Role badge text for an adapter ("当前出口", "共享输出", "已连接", "仅链路本地", "未连接").
NSString *AGAdapterRoleBadge(NSDictionary *iface, NSString * _Nullable resolvedUplink, BOOL hotspotActive);

/// Subtitle line for an adapter row (interface ID + IP + role).
NSString *AGAdapterSubtitle(NSDictionary *iface, NSString * _Nullable resolvedUplink, BOOL hotspotActive);

/// Concise UI label for daemon hotspot_stage ("off", "starting_ap", "waiting_bridge", "no_forwarding", "ready").
NSString *AGHotspotStageTitle(NSString * _Nullable stage);

/// Concise diagnostic message when a hotspot toggle times out without reaching target state.
NSString *AGHotspotStageStallMessage(NSString * _Nullable stage, BOOL targetOn);

/// Extract a human-readable error message from a JSON-RPC response or transport NSError; nil on success.
NSString * _Nullable AGExtractRpcError(NSDictionary * _Nullable resp, NSError * _Nullable transportErr);

/// Present a concise error alert on the main queue.
void AGPresentErrorAlert(UIViewController * _Nullable vc, NSString *title, NSString *message);

NS_ASSUME_NONNULL_END
