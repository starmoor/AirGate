#import "AGAdapterHelper.h"
#import "AGIPv4Classifier.h"

BOOL AGAppIsZh(void) {
    NSString *lang = [NSLocale preferredLanguages].firstObject ?: @"en";
    return [lang hasPrefix:@"zh"];
}

BOOL AGAppIsRu(void) {
    NSString *lang = [NSLocale preferredLanguages].firstObject ?: @"en";
    return [lang hasPrefix:@"ru"];
}

NSString *AGL(NSString *zh, NSString *en) {
    return AGAppIsZh() ? zh : en;
}

NSString *AGL3(NSString *zh, NSString *en, NSString *ru) {
    if (AGAppIsZh()) return zh;
    if (AGAppIsRu()) return ru;
    return en;
}

static BOOL AGIsLinkLocalV4(NSString *ip) {
    return [ip hasPrefix:@"169.254."] || [ip hasPrefix:@"127."];
}

NSString *AGAdapterDisplayName(NSDictionary *iface) {
    NSString *name = iface[@"name"] ?: @"";
    NSString *kind = iface[@"kind"] ?: @"other";

    if ([name isEqualToString:@"en0"] || [kind isEqualToString:@"wifi"]) {
        return @"Wi-Fi";
    }
    if ([name isEqualToString:@"bridge100"] || [kind isEqualToString:@"bridge"]) {
        return AGL(@"个人热点网桥", @"Hotspot Bridge");
    }
    if ([kind isEqualToString:@"ap"]) {
        return AGL(@"热点无线射频", @"Hotspot Radio (AP)");
    }
    if ([kind isEqualToString:@"cellular"]) {
        return [name isEqualToString:@"pdp_ip0"]
            ? AGL(@"蜂窝移动数据", @"Cellular Data")
            : AGL(@"蜂窝辅助通道", @"Cellular Aux");
    }
    if ([kind isEqualToString:@"vpn"]) {
        if ([name hasPrefix:@"utun"]) {
            NSString *v4 = iface[@"ipv4"] ?: @"";
            if ([v4 hasPrefix:@"198.18."]) {
                return AGL(@"代理 / VPN 隧道", @"Proxy / VPN Tunnel");
            }
            return AGL(@"VPN 隧道", @"VPN Tunnel");
        }
        return AGL(@"IPSec 隧道", @"IPSec Tunnel");
    }
    if ([kind isEqualToString:@"usb"]) {
        return AGL(@"USB 网卡 / 共享", @"USB Ethernet");
    }
    if ([kind isEqualToString:@"loopback"]) {
        return AGL(@"本地回环", @"Loopback");
    }
    if ([name hasPrefix:@"awdl"]) {
        return @"AirDrop / AWDL";
    }
    return name;
}

NSString *AGAdapterShortLabel(NSString *ifname, NSArray<NSDictionary *> *ifaces) {
    if (ifname.length == 0) return AGL(@"蜂窝数据 (默认)", @"Cellular (Default)");
    for (NSDictionary *info in ifaces) {
        if ([info[@"name"] isEqualToString:ifname]) {
            return [NSString stringWithFormat:@"%@ (%@)", AGAdapterDisplayName(info), ifname];
        }
    }
    if ([ifname isEqualToString:@"en0"]) return @"Wi-Fi (en0)";
    if ([ifname hasPrefix:@"utun"]) return [NSString stringWithFormat:@"%@ (%@)", AGL(@"VPN 隧道", @"VPN Tunnel"), ifname];
    if ([ifname hasPrefix:@"pdp_ip"]) return [NSString stringWithFormat:@"%@ (%@)", AGL(@"蜂窝数据", @"Cellular"), ifname];
    if ([ifname hasPrefix:@"bridge"]) return [NSString stringWithFormat:@"%@ (%@)", AGL(@"热点网桥", @"Hotspot Bridge"), ifname];
    return ifname;
}

NSString *AGUplinkModeTitle(NSString *mode) {
    if ([mode isEqualToString:@"auto"])      return AGL(@"自动切换", @"Auto");
    if ([mode isEqualToString:@"wifi"])      return @"Wi-Fi";
    if ([mode isEqualToString:@"vpn"])       return AGL(@"VPN / 代理隧道", @"VPN / Proxy");
    if ([mode isEqualToString:@"usb"])       return AGL(@"USB 网卡", @"USB Ethernet");
    if ([mode isEqualToString:@"native"])    return AGL(@"蜂窝数据 (系统默认)", @"Cellular (Native)");
    if ([mode isEqualToString:@"interface"]) return AGL(@"指定网卡", @"Pinned Adapter");
    return mode ?: @"auto";
}

NSString *AGAdapterPurpose(NSDictionary *iface) {
    NSString *name = iface[@"name"] ?: @"";
    NSString *kind = iface[@"kind"] ?: @"other";
    NSString *v4 = iface[@"ipv4"] ?: @"";

    if ([name isEqualToString:@"en0"]) return AGL(@"Wi-Fi 无线物理网卡", @"Wi-Fi physical NIC");
    if ([name isEqualToString:@"bridge100"]) return AGL(@"个人热点二层共享网桥", @"Personal Hotspot L2 bridge");
    if ([kind isEqualToString:@"ap"]) return AGL(@"个人热点无线射频接口", @"Hotspot SoftAP radio");
    if ([name isEqualToString:@"pdp_ip0"]) return AGL(@"主蜂窝数据通道", @"Primary cellular data");
    if ([kind isEqualToString:@"cellular"]) return AGL(@"VoLTE / IMS 运营商辅助通道", @"VoLTE / IMS signaling channel");
    if ([name hasPrefix:@"utun"]) {
        if ([v4 hasPrefix:@"198.18."]) return AGL(@"代理软件 TUN 虚拟网卡 (Fake-IP)", @"Proxy TUN virtual NIC (Fake-IP)");
        if (v4.length > 0) return AGL(@"用户态 VPN / 隧道接口", @"Active VPN / tunnel interface");
        return AGL(@"系统后台隧道 (iCloud / 推送)", @"System background tunnel");
    }
    if ([name hasPrefix:@"ipsec"]) return AGL(@"IPSec 加密隧道 (Wi-Fi 通话 / VoLTE)", @"IPSec tunnel (Wi-Fi Calling / VoLTE)");
    if ([name hasPrefix:@"awdl"] || [name hasPrefix:@"llw"]) return AGL(@"Apple 无线直连 (AirDrop / AirPlay)", @"Apple Wireless Direct Link");
    if ([name hasPrefix:@"anpi"]) return AGL(@"USB 内部控制总线", @"Apple USB internal control");
    if ([kind isEqualToString:@"usb"]) return AGL(@"外接 USB 网卡或有线共享", @"USB Ethernet / wired tethering");
    if ([kind isEqualToString:@"loopback"]) return AGL(@"本机内部回环", @"Local loopback");
    return AGL(@"系统网络接口", @"System interface");
}

NSInteger AGAdapterGroupBucket(NSDictionary *iface, NSString *resolvedUplink) {
    NSString *name = iface[@"name"] ?: @"";
    NSString *v4 = iface[@"ipv4"] ?: @"";
    NSString *v6 = iface[@"ipv6"] ?: @"";
    BOOL up = [iface[@"up"] boolValue] && [iface[@"running"] boolValue];

    // Bucket 0: Active primary / user-facing interfaces
    if (AGIsPrimaryAdapter(iface, resolvedUplink) && up) return 0;
    if ([name isEqualToString:@"ap1"] && up) return 0;

    // Bucket 2: Idle / completely unconfigured (down OR no IPv4 & no IPv6)
    if (!up || (v4.length == 0 && v6.length == 0)) return 2;

    // Bucket 1: System & background active channels (awdl0, pdp_ip2/3, ipsec*, system utun*, lo0)
    return 1;
}

BOOL AGIsPrimaryAdapter(NSDictionary *iface, NSString *resolvedUplink) {
    NSString *name = iface[@"name"] ?: @"";
    NSString *kind = iface[@"kind"] ?: @"other";
    NSString *v4 = iface[@"ipv4"] ?: @"";
    BOOL up = [iface[@"up"] boolValue] && [iface[@"running"] boolValue];

    // Always show the currently selected uplink
    if (resolvedUplink.length > 0 && [name isEqualToString:resolvedUplink]) return YES;

    // Primary hardware & hotspot adapters
    if ([name isEqualToString:@"en0"]) return YES;
    if ([name isEqualToString:@"bridge100"]) return YES;
    if ([name isEqualToString:@"pdp_ip0"]) return YES;

    // Active VPN tunnels with an assigned IPv4 (e.g. Shadowrocket/WireGuard/Tailscale)
    if ([name hasPrefix:@"utun"] && up && v4.length > 0) return YES;

    // USB Ethernet adapters (en1/en2/... when present and up with IPv4)
    if ([kind isEqualToString:@"usb"] && [name hasPrefix:@"en"] && up && v4.length > 0) return YES;

    return NO;
}

BOOL AGCanBeUplinkAdapter(NSDictionary *iface) {
    NSString *kind = iface[@"kind"] ?: @"other";
    return [kind isEqualToString:@"wifi"]
        || [kind isEqualToString:@"vpn"]
        || [kind isEqualToString:@"usb"]
        || [kind isEqualToString:@"cellular"];
}

NSString *AGAdapterRoleBadge(NSDictionary *iface, NSString *resolvedUplink, BOOL hotspotActive) {
    NSString *name = iface[@"name"] ?: @"";
    NSString *kind = iface[@"kind"] ?: @"other";
    NSString *v4 = iface[@"ipv4"] ?: @"";
    BOOL up = [iface[@"up"] boolValue] && [iface[@"running"] boolValue];

    if (resolvedUplink.length > 0 && [name isEqualToString:resolvedUplink]) {
        return AGL(@"当前出口", @"Active Uplink");
    }
    if ([name isEqualToString:@"pdp_ip0"] && resolvedUplink.length == 0 && up) {
        return AGL(@"默认出口", @"Default Uplink");
    }
    if ([kind isEqualToString:@"bridge"]) {
        return hotspotActive ? AGL(@"共享输出中", @"Sharing Active") : AGL(@"未开启", @"Inactive");
    }
    if (!up) {
        return AGL(@"未启用", @"Down");
    }
    if (v4.length == 0) {
        return AGL(@"无 IPv4", @"No IPv4");
    }
    if (AGIsLinkLocalV4(v4)) {
        return AGL(@"仅链路本地", @"Link-Local");
    }
    return AGL(@"就绪", @"Ready");
}

NSString *AGAdapterSubtitle(NSDictionary *iface, NSString *resolvedUplink, BOOL hotspotActive) {
    NSString *name = iface[@"name"] ?: @"";
    NSString *v4 = iface[@"ipv4"] ?: @"";
    NSInteger prefix = [iface[@"ipv4_prefix"] integerValue];
    NSString *role = AGAdapterRoleBadge(iface, resolvedUplink, hotspotActive);
    if (v4.length > 0) {
        NSString *addr = (prefix > 0) ? [NSString stringWithFormat:@"%@/%ld", v4, (long)prefix] : v4;
        NSString *tag = AGIPv4DiagnosticTag(v4, AGAppIsZh(), YES);
        if (tag.length > 0) {
            return [NSString stringWithFormat:@"%@ · %@ [%@] · %@", name, addr, tag, role];
        }
        return [NSString stringWithFormat:@"%@ · %@ · %@", name, addr, role];
    }
    return [NSString stringWithFormat:@"%@ · %@", name, role];
}

NSString *AGHotspotStageTitle(NSString *stage) {
    if ([stage isEqualToString:@"starting_ap"]) return AGL(@"启动广播中…", @"Starting AP…");
    if ([stage isEqualToString:@"waiting_bridge"]) return AGL(@"等待桥接…", @"Waiting Bridge…");
    if ([stage isEqualToString:@"no_forwarding"]) return AGL(@"未开启转发", @"No Forwarding");
    if ([stage isEqualToString:@"ready"]) return AGL(@"运行中", @"Ready");
    return AGL(@"未开启", @"Off");
}

NSString *AGHotspotStageStallMessage(NSString *stage, BOOL targetOn) {
    if (!targetOn) {
        return AGL(@"个人热点未能及时关闭，请稍后重试。", @"Personal Hotspot did not stop in time.");
    }
    if ([stage isEqualToString:@"waiting_bridge"]) {
        return AGL(@"热点广播已启动，但系统未建立桥接。请检查蜂窝状态或「无蜂窝时允许开启热点」选项。",
                   @"SoftAP is broadcasting, but bridge100 did not come up. Check cellular or offline-cellular setting.");
    }
    if ([stage isEqualToString:@"no_forwarding"]) {
        return AGL(@"热点桥接已建立，但系统未开启 IP 转发，客户端将无法上网。",
                   @"bridge100 is up, but kernel IP forwarding is disabled.");
    }
    if ([stage isEqualToString:@"starting_ap"]) {
        return AGL(@"已请求开启热点，但系统无线热点接口未拉起。",
                   @"Hotspot service requested, but SoftAP interface did not come up.");
    }
    return AGL(@"系统拒绝或未响应个人热点开启请求。",
               @"System did not start Personal Hotspot.");
}

NSString *AGExtractRpcError(NSDictionary *resp, NSError *transportErr) {
    if (transportErr) {
        return transportErr.localizedDescription ?: AGL(@"无法连接 airgated 守护进程", @"Cannot reach airgated");
    }
    if (![resp isKindOfClass:[NSDictionary class]]) {
        return AGL(@"无法连接 airgated 守护进程", @"Cannot reach airgated");
    }
    NSDictionary *rpcErr = resp[@"error"];
    if ([rpcErr isKindOfClass:[NSDictionary class]]) {
        NSString *msg = [rpcErr[@"message"] isKindOfClass:[NSString class]] ? rpcErr[@"message"] : nil;
        return msg.length > 0 ? msg : AGL(@"操作失败", @"Operation failed");
    }
    return nil;
}

void AGPresentErrorAlert(UIViewController *vc, NSString *title, NSString *message) {
    if (!vc || message.length == 0) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (vc.presentedViewController) return;
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:title
                                                                    message:message
                                                             preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:AGL(@"确定", @"OK") style:UIAlertActionStyleDefault handler:nil]];
        [vc presentViewController:ac animated:YES completion:nil];
    });
}
