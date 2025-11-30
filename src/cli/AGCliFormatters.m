#import "AGCliFormatters.h"
#import "AGRpcClient.h"

void AGPrintJson(id obj) {
    if (!obj) return;
    NSData *d = [NSJSONSerialization dataWithJSONObject:obj
                                                options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                                  error:nil];
    if (d) {
        fwrite(d.bytes, 1, d.length, stdout);
        printf("\n");
    }
}

BOOL AGResultSucceeded(NSString *viewMode, id result) {
    if (![result isKindOfClass:[NSDictionary class]]) return YES;
    NSDictionary *res = (NSDictionary *)result;
    if ([viewMode isEqualToString:@"route.get"] ||
        [viewMode isEqualToString:@"network.ping"] ||
        [viewMode isEqualToString:@"network.traceroute"] ||
        [viewMode isEqualToString:@"network.wol"]) {
        if (res[@"ok"] != nil) {
            return [res[@"ok"] boolValue];
        }
    }
    return YES;
}

static void AGPrintInterfaces(NSArray<NSDictionary *> *ifaces, BOOL brief, NSString *onlyIf) {
    if (brief) {
        printf("%-10s %-6s %-18s %s\n", "IFACE", "STATE", "IPV4", "IPV6");
        for (NSDictionary *i in ifaces) {
            if (onlyIf.length && ![i[@"name"] isEqualToString:onlyIf]) continue;
            if (!onlyIf.length && ![i[@"up"] boolValue]) continue;
            NSString *v4 = [i[@"ipv4"] length]
                ? ([i[@"ipv4_prefix"] integerValue] > 0 ? [NSString stringWithFormat:@"%@/%@", i[@"ipv4"], i[@"ipv4_prefix"]] : i[@"ipv4"])
                : @"-";
            printf("%-10s %-6s %-18s %s\n",
                   [i[@"name"] UTF8String],
                   ([i[@"up"] boolValue] && [i[@"running"] boolValue]) ? "UP" : "DOWN",
                   v4.UTF8String,
                   [i[@"ipv6"] length] ? [i[@"ipv6"] UTF8String] : "-");
        }
        return;
    }

    printf("%-10s %-9s %-5s %-5s %-18s %s\n", "NAME", "KIND", "STATE", "MTU", "IPV4", "IPV6");
    for (NSDictionary *i in ifaces) {
        if (onlyIf.length && ![i[@"name"] isEqualToString:onlyIf]) continue;
        if (!onlyIf.length && ![i[@"up"] boolValue]) continue;
        NSString *v4 = [i[@"ipv4"] length]
            ? ([i[@"ipv4_prefix"] integerValue] > 0 ? [NSString stringWithFormat:@"%@/%@", i[@"ipv4"], i[@"ipv4_prefix"]] : i[@"ipv4"])
            : @"-";
        printf("%-10s %-9s %-5s %-5ld %-18s %s\n",
               [i[@"name"] UTF8String],
               [i[@"kind"] UTF8String],
               ([i[@"up"] boolValue] && [i[@"running"] boolValue]) ? "UP" : "DOWN",
               (long)[i[@"mtu"] integerValue],
               v4.UTF8String,
               [i[@"ipv6"] length] ? [i[@"ipv6"] UTF8String] : "-");
    }
}

BOOL AGFormatResult(NSString *viewMode, id result, BOOL brief, NSString *filterIf) {
    if (!result) return YES;

    if ([viewMode isEqualToString:@"rpc.methods"]) {
        NSArray *methods = nil;
        if ([result isKindOfClass:[NSDictionary class]] && [result[@"methods"] isKindOfClass:[NSArray class]]) {
            methods = result[@"methods"];
        } else if ([result isKindOfClass:[NSArray class]]) {
            methods = (NSArray *)result;
        }
        if (methods) {
            for (id m in methods) {
                if ([m isKindOfClass:[NSString class]]) {
                    printf("%s\n", [(NSString *)m UTF8String]);
                } else if ([m isKindOfClass:[NSDictionary class]] && [m[@"name"] isKindOfClass:[NSString class]]) {
                    printf("%s\n", [m[@"name"] UTF8String]);
                }
            }
            return YES;
        }
        AGPrintJson(result);
        return YES;
    }

    if (![result isKindOfClass:[NSDictionary class]]) {
        AGPrintJson(result);
        return YES;
    }

    NSDictionary *res = (NSDictionary *)result;

    if ([viewMode isEqualToString:@"ping"]) {
        printf("pong (airgated %s, platform=%s, pid=%ld, uptime=%lds)\n",
               [res[@"version"] UTF8String] ?: "-",
               [res[@"platform"] UTF8String] ?: "-",
               (long)[res[@"pid"] integerValue],
               (long)[res[@"uptime_sec"] integerValue]);
    } else if ([viewMode isEqualToString:@"topology.mermaid"]) {
        printf("flowchart LR\n");
        for (NSDictionary *n in res[@"nodes"]) {
            NSString *nid = n[@"id"] ?: @"n";
            NSString *lbl = n[@"label_en"] ?: nid;
            NSMutableArray *parts = [NSMutableArray arrayWithObject:lbl];
            if ([n[@"iface"] length]) [parts addObject:n[@"iface"]];
            if ([n[@"ip"] length]) [parts addObject:n[@"ip"]];
            if ([n[@"country_badge"] length]) [parts addObject:n[@"country_badge"]];
            else if ([n[@"ip_tag_en"] length]) [parts addObject:n[@"ip_tag_en"]];
            NSString *safe = [[parts componentsJoinedByString:@" / "] stringByReplacingOccurrencesOfString:@"\"" withString:@"'"];
            printf("  %s[\"%s\"]\n", nid.UTF8String, safe.UTF8String);
        }
        for (NSDictionary *e in res[@"edges"]) {
            NSString *from = e[@"from"] ?: @"";
            NSString *to = e[@"to"] ?: @"";
            NSString *lbl = [e[@"label"] isKindOfClass:[NSString class]] ? e[@"label"] : @"";
            BOOL dashed = [e[@"kind"] isEqualToString:@"fallback"] || [e[@"status"] isEqualToString:@"standby"] || [e[@"kind"] isEqualToString:@"blocked"];
            if (lbl.length > 0) {
                printf("  %s %s|%s| %s\n", from.UTF8String, dashed ? "-.->" : "-->", lbl.UTF8String, to.UTF8String);
            } else {
                printf("  %s %s %s\n", from.UTF8String, dashed ? "-.->" : "-->", to.UTF8String);
            }
        }
    } else if ([viewMode isEqualToString:@"topology"]) {
        NSDictionary *u = res[@"uplink"] ?: @{};
        NSDictionary *gw = res[@"gateway"] ?: @{};
        NSDictionary *eg = [u[@"egress"] isKindOfClass:[NSDictionary class]] ? u[@"egress"] : @{};
        NSDictionary *cl = res[@"clients"] ?: @{};
        NSString *upTag = [eg[@"country_badge"] length] ? eg[@"country_badge"] : ([u[@"ipv4_tag_en"] length] ? u[@"ipv4_tag_en"] : @"");
        printf("Scenario: %s [%s]\n", [res[@"scenario_en"] UTF8String] ?: "-", [[res[@"forward_mode"] uppercaseString] UTF8String] ?: "-");
        printf("  [%s %s %s%s%s] ──(%s)──> [iPhone Gateway %s %s] ──> [%ld clients]\n",
               [u[@"label_en"] UTF8String] ?: "Uplink",
               [u[@"iface"] UTF8String] ?: "-",
               [u[@"ipv4"] length] ? [u[@"ipv4"] UTF8String] : "no-ip",
               upTag.length ? " " : "",
               upTag.length ? upTag.UTF8String : "",
               [[res[@"forward_mode"] uppercaseString] UTF8String] ?: "NAT",
               [gw[@"bridge_if"] UTF8String] ?: "bridge100",
               [gw[@"bridge_ipv4"] length] ? [gw[@"bridge_ipv4"] UTF8String] : "-",
               (long)[cl[@"total"] integerValue]);
        NSArray *svcs = gw[@"services"];
        if (svcs.count > 0) {
            NSMutableArray *names = [NSMutableArray array];
            for (NSDictionary *s in svcs) if ([s[@"en"] length]) [names addObject:s[@"en"]];
            printf("  Services:  %s\n", [[names componentsJoinedByString:@" · "] UTF8String]);
        }
        for (NSDictionary *br in res[@"side_branches"]) {
            printf("  Branch:    %s (%s)\n", [br[@"en"] UTF8String] ?: "-", [br[@"detail"] UTF8String] ?: "-");
        }
        for (NSDictionary *a in res[@"anomalies"]) {
            printf("  [%s] %s\n", [[a[@"severity"] uppercaseString] UTF8String] ?: "INFO", [a[@"en"] UTF8String] ?: "");
        }
    } else if ([viewMode isEqualToString:@"status"]) {
        printf("enabled:          %s\n", [res[@"enabled"] boolValue] ? "true" : "false");
        printf("hotspot_service:  %s (stage=%s, bridge_active=%s)\n",
               [res[@"hotspot_service_enabled"] boolValue] ? "on" : "off",
               [res[@"hotspot_stage"] isKindOfClass:[NSString class]] ? [res[@"hotspot_stage"] UTF8String] : "unknown",
               [res[@"hotspot_active"] boolValue] ? "true" : "false");
        printf("uplink_mode:      %s -> %s\n",
               [res[@"uplink_mode"] UTF8String] ?: "-",
               [res[@"resolved_uplink"] length] ? [res[@"resolved_uplink"] UTF8String] : "(native)");
        printf("clients_count:    %ld\n", (long)[res[@"clients_count"] integerValue]);
        printf("pf_rules:         blocked=%ld redirect=%ld dns=%ld forward=%ld (available=%s)\n",
               (long)[res[@"blocked_count"] integerValue],
               (long)[res[@"redirect_count"] integerValue],
               (long)[res[@"dns_override_count"] integerValue],
               (long)[res[@"port_forward_count"] integerValue],
               [res[@"pf_available"] boolValue] ? "true" : "false");
        printf("capture_active:   %s (dns_snoop=%s)\n",
               [res[@"capture_active"] boolValue] ? "true" : "false",
               [res[@"dns_snoop_active"] boolValue] ? "true" : "false");
        NSDictionary *t = res[@"traffic"];
        if ([t[@"enabled"] boolValue]) {
            printf("hotspot_speed:    ↓ %s/s  ↑ %s/s  (session ↓ %s  ↑ %s)\n",
                   [AGFormatBytes([t[@"client_down_bps"] unsignedLongLongValue]) UTF8String],
                   [AGFormatBytes([t[@"client_up_bps"] unsignedLongLongValue]) UTF8String],
                   [AGFormatBytes([t[@"session_down_bytes"] unsignedLongLongValue]) UTF8String],
                   [AGFormatBytes([t[@"session_up_bytes"] unsignedLongLongValue]) UTF8String]);
        }
    } else if ([viewMode isEqualToString:@"link.list"]) {
        AGPrintInterfaces(res[@"interfaces"], brief, filterIf);
    } else if ([viewMode isEqualToString:@"route.list"]) {
        printf("%-20s %-18s %-10s %s\n", "DESTINATION", "GATEWAY", "IFACE", "FLAGS");
        for (NSDictionary *r in res[@"routes"]) {
            printf("%-20s %-18s %-10s %s\n",
                   [r[@"cidr"] UTF8String],
                   [r[@"gateway"] length] ? [r[@"gateway"] UTF8String] : "-",
                   [r[@"interface"] UTF8String],
                   [r[@"flags"] UTF8String]);
        }
    } else if ([viewMode isEqualToString:@"route.get"]) {
        if ([res[@"ok"] boolValue]) {
            printf("%s via %s dev %s (matched %s, flags=%s)\n",
                   [res[@"destination"] UTF8String],
                   [res[@"gateway"] length] ? [res[@"gateway"] UTF8String] : "direct",
                   [res[@"interface"] UTF8String],
                   [res[@"matched_cidr"] UTF8String],
                   [res[@"flags"] UTF8String]);
        } else {
            fprintf(stderr, "Route lookup failed: %s\n", [res[@"error"] UTF8String] ?: "unknown error");
        }
    } else if ([viewMode isEqualToString:@"dns.show"]) {
        NSArray *ns = res[@"nameservers"];
        NSArray *srch = res[@"search"];
        printf("nameservers: %s\n", ns.count ? [[ns componentsJoinedByString:@", "] UTF8String] : "(none)");
        if (srch.count) printf("search:      %s\n", [[srch componentsJoinedByString:@", "] UTF8String]);
    } else if ([viewMode isEqualToString:@"neigh.list"]) {
        NSArray *nb = res[@"neighbors"];
        if (nb.count == 0) {
            printf("No neighbor entries\n");
        } else {
            printf("%-16s %-18s %-10s %s\n", "IP", "MAC", "IFACE", "TYPE");
            for (NSDictionary *n in nb) {
                printf("%-16s %-18s %-10s %s\n",
                       [n[@"ip"] UTF8String],
                       [n[@"mac"] UTF8String],
                       [n[@"interface"] UTF8String],
                       [n[@"permanent"] boolValue] ? "PERM" : "DYNAMIC");
            }
        }
    } else if ([viewMode isEqualToString:@"ndp.list"]) {
        NSArray *nb = res[@"neighbors"];
        if (nb.count == 0) {
            printf("No IPv6 neighbor entries\n");
        } else {
            printf("%-40s %-18s %-10s %-10s %s\n", "IPV6", "MAC", "IFACE", "EXPIRE", "STATE");
            for (NSDictionary *n in nb) {
                printf("%-40s %-18s %-10s %-10s %s\n",
                       [n[@"ipv6"] UTF8String],
                       [n[@"mac"] length] ? [n[@"mac"] UTF8String] : "(incomplete)",
                       [n[@"interface"] UTF8String],
                       [n[@"expire"] UTF8String],
                       [n[@"state"] UTF8String]);
            }
        }
    } else if ([viewMode isEqualToString:@"bridge.info"]) {
        if (![res[@"active"] boolValue]) {
            printf("bridge100: inactive\n");
        } else {
            printf("bridge100: UP  mtu=%ld  mac=%s  ipv4=%s\n",
                   (long)[res[@"mtu"] integerValue],
                   [res[@"mac"] UTF8String],
                   [res[@"ipv4"] UTF8String]);
            if ([res[@"ipv6"] length]) {
                printf("           ipv6=%s\n", [res[@"ipv6"] UTF8String]);
            }
            printf("           maxaddr=%ld  timeout=%lds  routermode4=%s  routermode6=%s\n",
                   (long)[res[@"maxaddr"] integerValue],
                   (long)[res[@"timeout"] integerValue],
                   [res[@"routermode4"] boolValue] ? "on" : "off",
                   [res[@"routermode6"] boolValue] ? "on" : "off");
            NSArray *members = res[@"members"];
            printf("Members (%lu):", (unsigned long)members.count);
            for (NSDictionary *m in members) {
                printf(" %s%s", [m[@"name"] UTF8String], [m[@"managed"] boolValue] ? "(usb)" : "");
            }
            printf("\n");
            NSArray *macs = res[@"mac_table"];
            if (macs.count > 0) {
                printf("\nL2 MAC Table (%lu):\n", (unsigned long)macs.count);
                printf("%-18s %-6s %-6s %-16s %s\n", "MAC", "PORT", "AGE", "IPV4", "IPV6 / ALIAS");
                for (NSDictionary *m in macs) {
                    NSString *extra = [m[@"alias"] length] ? m[@"alias"] : ([m[@"ipv6"] length] ? m[@"ipv6"] : @"-");
                    printf("%-18s %-6s %-6ld %-16s %s\n",
                           [m[@"mac"] UTF8String],
                           [m[@"port"] UTF8String],
                           (long)[m[@"age"] integerValue],
                           [m[@"ipv4"] length] ? [m[@"ipv4"] UTF8String] : "-",
                           extra.UTF8String);
                }
            }
        }
    } else if ([viewMode isEqualToString:@"gateway.tuning"]) {
        NSDictionary *cur = res[@"current"];
        NSDictionary *def = res[@"defaults"];
        NSDictionary *st = res[@"stack_stats"];
        printf("XNU Kernel Gateway Tuning:\n");
        printf("  ip_ttl:             %ld  (default %ld)\n", (long)[cur[@"ip_ttl"] integerValue], (long)[def[@"ip_ttl"] integerValue]);
        printf("  bridge_mss_reduce:  %ld  (default %ld)\n", (long)[cur[@"bridge_mss_reduce"] integerValue], (long)[def[@"bridge_mss_reduce"] integerValue]);
        printf("  tcp_ecn_out:        %ld  (default %ld)\n", (long)[cur[@"tcp_ecn_out"] integerValue], (long)[def[@"tcp_ecn_out"] integerValue]);
        printf("  tcp_ecn_in:         %ld  (default %ld)\n", (long)[cur[@"tcp_ecn_in"] integerValue], (long)[def[@"tcp_ecn_in"] integerValue]);
        printf("  tcp_fastopen:       %ld  (default %ld)\n", (long)[cur[@"tcp_fastopen"] integerValue], (long)[def[@"tcp_fastopen"] integerValue]);
        printf("  tcp_autorcvbufmax:  %s  (default %s)\n",
               [AGFormatBytes([cur[@"tcp_autorcvbufmax"] unsignedLongLongValue]) UTF8String],
               [AGFormatBytes([def[@"tcp_autorcvbufmax"] unsignedLongLongValue]) UTF8String]);
        printf("  tcp_autosndbufmax:  %s  (default %s)\n",
               [AGFormatBytes([cur[@"tcp_autosndbufmax"] unsignedLongLongValue]) UTF8String],
               [AGFormatBytes([def[@"tcp_autosndbufmax"] unsignedLongLongValue]) UTF8String]);
        printf("XNU Stack Stats:\n");
        printf("  forwarding:         ipv4=%s  ipv6=%s\n",
               [st[@"ip_forwarding"] boolValue] ? "on" : "off",
               [st[@"ip6_forwarding"] boolValue] ? "on" : "off");
        printf("  tcp_sockets:        cubic=%ld  newreno=%ld  ledbat++=%s  rledbat=%s\n",
               (long)[st[@"tcp_cubic_sockets"] integerValue],
               (long)[st[@"tcp_newreno_sockets"] integerValue],
               [st[@"tcp_ledbat_plus_plus"] boolValue] ? "on" : "off",
               [st[@"tcp_rledbat"] boolValue] ? "on" : "off");
        printf("  maxsockbuf:         %s\n", [AGFormatBytes([st[@"maxsockbuf"] unsignedLongLongValue]) UTF8String]);
    } else if ([viewMode isEqualToString:@"probe.all"]) {
        printf("%-10s %-8s %-10s %s\n", "IFACE", "STATUS", "RTT", "DETAIL");
        for (NSDictionary *p in res[@"results"]) {
            BOOL ok = [p[@"ok"] boolValue];
            NSString *rtt = ok ? [NSString stringWithFormat:@"%@ ms", p[@"rtt_ms"]] : @"-";
            printf("%-10s %-8s %-10s %s\n",
                   [p[@"interface"] UTF8String],
                   ok ? "OK" : "FAIL",
                   rtt.UTF8String,
                   ok ? [NSString stringWithFormat:@"%@:%@", p[@"host"], p[@"port"]].UTF8String : [p[@"error"] UTF8String]);
        }
    } else if ([viewMode isEqualToString:@"dns_snoop.logs"]) {
        NSArray *logs = res[@"logs"];
        if (logs.count == 0) {
            printf("No DNS queries captured\n");
        } else {
            printf("%-15s %-6s %s\n", "CLIENT", "TYPE", "DOMAIN");
            for (NSDictionary *l in logs) {
                printf("%-15s %-6s %s\n",
                       [l[@"client_ip"] UTF8String],
                       [l[@"qtype"] UTF8String],
                       [l[@"domain"] UTF8String]);
            }
        }
    } else if ([viewMode isEqualToString:@"pf.states"]) {
        NSArray *states = res[@"states"];
        if (states.count == 0) {
            printf("No active PF states\n");
        } else {
            printf("%-5s %-6s %-22s %-22s %-14s %s\n", "PROTO", "NAT", "SOURCE", "DESTINATION", "STATE", "BYTES");
            for (NSDictionary *s in states) {
                NSString *src = [NSString stringWithFormat:@"%@:%@", s[@"src_ip"], s[@"src_port"]];
                NSString *dst = [NSString stringWithFormat:@"%@:%@", s[@"dst_ip"], s[@"dst_port"]];
                printf("%-5s %-6s %-22s %-22s %-14s %s\n",
                       [s[@"proto"] UTF8String],
                       [s[@"is_nat"] boolValue] ? "NAT" : "-",
                       src.UTF8String,
                       dst.UTF8String,
                       [s[@"state"] UTF8String],
                       [AGFormatBytes([s[@"total_bytes"] unsignedLongLongValue]) UTF8String]);
            }
        }
    } else if ([viewMode isEqualToString:@"wifi.radio"]) {
        if (![res[@"available"] boolValue]) {
            printf("CoreWiFi radio telemetry unavailable\n");
        } else {
            NSDictionary *ch = res[@"channel"] ?: @{};
            NSDictionary *awdl = res[@"awdl"] ?: @{};
            NSArray *perAnt = res[@"per_antenna_rssi"];
            NSString *antStr = @"-";
            if ([perAnt isKindOfClass:[NSArray class]] && perAnt.count > 0) {
                NSMutableArray *parts = [NSMutableArray array];
                for (NSNumber *v in perAnt) [parts addObject:[NSString stringWithFormat:@"%ld", (long)v.integerValue]];
                antStr = [NSString stringWithFormat:@"[%@] dBm", [parts componentsJoinedByString:@", "]];
            }
            printf("interface:        %s (%s)\n",
                   [res[@"interface"] UTF8String] ?: "en0",
                   [res[@"connected"] boolValue] ? "connected" : "disconnected");
            if ([res[@"ssid"] length]) {
                printf("ssid:             %s\n", [res[@"ssid"] UTF8String]);
            }
            if ([res[@"bssid"] length]) {
                printf("bssid:            %s\n", [res[@"bssid"] UTF8String]);
            }
            printf("channel:          %s (ch %ld, %s, %ld MHz)\n",
                   [ch[@"label"] length] ? [ch[@"label"] UTF8String] : "-",
                   (long)[ch[@"number"] integerValue],
                   [ch[@"band"] UTF8String] ?: "-",
                   (long)[ch[@"width_mhz"] integerValue]);
            printf("phy / security:   %s / %s\n",
                   [res[@"phy_mode"] UTF8String] ?: "-",
                   [res[@"security"] UTF8String] ?: "-");
            printf("signal:           RSSI %ld dBm  Noise %ld dBm  SNR %ld dB  CCA %ld%%\n",
                   (long)[res[@"rssi"] integerValue],
                   (long)[res[@"noise"] integerValue],
                   (long)[res[@"snr"] integerValue],
                   (long)[res[@"cca"] integerValue]);
            printf("per_antenna_rssi: %s\n", antStr.UTF8String);
            printf("link_rate:        Tx %.1f Mbps  Rx %.1f Mbps  TxPower %ld dBm\n",
                   [res[@"tx_rate_mbps"] doubleValue],
                   [res[@"rx_rate_mbps"] doubleValue],
                   (long)[res[@"tx_power_dbm"] integerValue]);
            printf("modulation:       MCS %ld  NSS tx=%ld/max=%ld  GI %ld ns\n",
                   (long)[res[@"mcs_index"] integerValue],
                   (long)[res[@"tx_nss"] integerValue],
                   (long)[res[@"max_nss"] integerValue],
                   (long)[res[@"guard_interval"] integerValue]);
            if ([awdl[@"interface"] length]) {
                printf("awdl:             %s (peers=%ld%s%s)\n",
                       [awdl[@"interface"] UTF8String],
                       (long)[awdl[@"peer_count"] integerValue],
                       [awdl[@"master_channel"] length] ? ", master=" : "",
                       [awdl[@"master_channel"] length] ? [awdl[@"master_channel"] UTF8String] : "");
            }
        }
    } else if ([viewMode isEqualToString:@"wifi.scan"]) {
        NSArray *channels = res[@"channels"];
        NSArray *nets = res[@"networks"];
        if (channels.count > 0) {
            printf("Channel Congestion (%lu channels):\n", (unsigned long)channels.count);
            printf("  %-8s %-6s %-6s %s\n", "BAND", "CH", "APS", "STRONGEST");
            for (NSDictionary *c in channels) {
                printf("  %-8s %-6ld %-6ld %ld dBm\n",
                       [c[@"band"] UTF8String] ?: "-",
                       (long)[c[@"channel"] integerValue],
                       (long)[c[@"ap_count"] integerValue],
                       (long)[c[@"strongest_rssi"] integerValue]);
            }
            printf("\n");
        }
        if (nets.count == 0) {
            printf("No nearby Wi-Fi networks found\n");
        } else {
            printf("Nearby Networks (%lu):\n", (unsigned long)nets.count);
            printf("  %-7s %-5s %-7s %-6s %-18s %s\n", "RSSI", "CH", "BAND", "WIDTH", "SECURITY", "SSID");
            for (NSDictionary *n in nets) {
                NSString *ssid = [n[@"ssid"] length] ? n[@"ssid"] : @"(hidden)";
                printf("  %-7ld %-5ld %-7s %-6ld %-18s %s\n",
                       (long)[n[@"rssi"] integerValue],
                       (long)[n[@"channel"] integerValue],
                       [n[@"band"] UTF8String] ?: "-",
                       (long)[n[@"width_mhz"] integerValue],
                       [n[@"security"] UTF8String] ?: "-",
                       ssid.UTF8String);
            }
        }
    } else if ([viewMode isEqualToString:@"tls_snoop.logs"]) {
        NSArray *logs = res[@"logs"];
        if (logs.count == 0) {
            printf("No TLS SNI handshakes captured\n");
        } else {
            printf("%-15s %-22s %-8s %s\n", "CLIENT", "DEST", "TLS", "SNI");
            for (NSDictionary *item in logs) {
                NSString *dest = [NSString stringWithFormat:@"%@:%@", item[@"dst_ip"] ?: @"", item[@"dst_port"] ?: @443];
                printf("%-15s %-22s %-8s %s\n",
                       [item[@"client_ip"] UTF8String] ?: "-",
                       dest.UTF8String,
                       [item[@"tls_version"] UTF8String] ?: "TLS",
                       [item[@"sni"] UTF8String] ?: "-");
            }
        }
    } else if ([viewMode isEqualToString:@"mdns.status"]) {
        printf("enabled:          %s\n", [res[@"enabled"] boolValue] ? "true" : "false");
        printf("active:           %s%s\n",
               [res[@"active"] boolValue] ? "true" : "false",
               [res[@"paused"] boolValue] ? " (paused by power guard)" : "");
        printf("bridge:           %s <-> %s\n",
               [res[@"lan_interface"] length] ? [res[@"lan_interface"] UTF8String] : "-",
               [res[@"wan_interface"] length] ? [res[@"wan_interface"] UTF8String] : "-");
        printf("reflected:        lan->wan=%llu  wan->lan=%llu  dropped_loops=%llu\n",
               [res[@"lan_to_wan_packets"] unsignedLongLongValue],
               [res[@"wan_to_lan_packets"] unsignedLongLongValue],
               [res[@"dropped_loops"] unsignedLongLongValue]);
    } else if ([viewMode isEqualToString:@"power.status"]) {
        NSString *mode = res[@"mode"] ?: @"system";
        NSInteger pct = [res[@"battery_percent"] integerValue];
        NSInteger thr = [res[@"low_battery_threshold"] integerValue];
        printf("mode:             %s\n", [mode isEqualToString:@"custom"] ? "custom" : "follow-system");
        printf("battery:          %s%s\n",
               pct >= 0 ? [[NSString stringWithFormat:@"%ld%%", (long)pct] UTF8String] : "unknown",
               [res[@"charging"] boolValue] ? " (charging)" : "");
        printf("low_power_mode:   %s\n", [res[@"low_power_mode"] boolValue] ? "on" : "off");
        printf("threshold:        %s\n", thr > 0 ? [[NSString stringWithFormat:@"%ld%%", (long)thr] UTF8String] : "follow-system");
        printf("pause_heavy:      %s\n", [res[@"pause_heavy_on_lpm"] boolValue] ? "true" : "false");
        printf("disable_hotspot:  %s\n", [res[@"disable_hotspot_on_lpm"] boolValue] ? "true" : "false");
        printf("guard_triggered:  %s%s%s\n",
               [res[@"triggered"] boolValue] ? "yes" : "no",
               [res[@"trigger_reason"] length] ? " (" : "",
               [res[@"trigger_reason"] length] ? [[NSString stringWithFormat:@"%@)", res[@"trigger_reason"]] UTF8String] : "");
    } else if ([viewMode isEqualToString:@"cellular.radio"]) {
        NSArray *sims = [res[@"sims"] isKindOfClass:[NSArray class]] ? res[@"sims"] : @[];
        if (sims.count == 0) {
            printf("No active SIM / cellular service\n");
        } else {
            for (NSDictionary *s in sims) {
                printf("SIM %ld%s%s:\n",
                       (long)[s[@"slot"] integerValue],
                       [s[@"label"] length] ? [[NSString stringWithFormat:@" (%@)", s[@"label"]] UTF8String] : "",
                       [s[@"data_preferred"] boolValue] ? " [DATA]" : "");
                printf("  carrier:    %s  (MCC=%s MNC=%s)\n",
                       [s[@"carrier"] length] ? [s[@"carrier"] UTF8String] : "-",
                       [s[@"mcc"] length] ? [s[@"mcc"] UTF8String] : "-",
                       [s[@"mnc"] length] ? [s[@"mnc"] UTF8String] : "-");
                printf("  rat:        %s  indicator=%s  attached=%s  ims_voice=%s\n",
                       [s[@"rat"] length] ? [s[@"rat"] UTF8String] : "-",
                       [s[@"indicator"] length] ? [s[@"indicator"] UTF8String] : "-",
                       [s[@"attached"] boolValue] ? "yes" : "no",
                       [s[@"ims_voice"] boolValue] ? "yes" : "no");
                printf("  signal:     bars=%ld/%ld  RSRP=%s  SNR=%s\n",
                       (long)[s[@"bars"] integerValue],
                       (long)[s[@"max_bars"] integerValue],
                       s[@"rsrp"] ? [[NSString stringWithFormat:@"%@ dBm", s[@"rsrp"]] UTF8String] : "-",
                       s[@"snr"] ? [[NSString stringWithFormat:@"%@ dB", s[@"snr"]] UTF8String] : "-");
                NSDictionary *cell = [s[@"serving_cell"] isKindOfClass:[NSDictionary class]] ? s[@"serving_cell"] : nil;
                if (cell) {
                    NSString *bwStr = cell[@"bandwidth_mhz"] ? [NSString stringWithFormat:@"%.0f MHz (%@ RB)", [cell[@"bandwidth_mhz"] doubleValue], cell[@"bandwidth_rb"]] : @"-";
                    printf("  cell:       Band %s  EARFCN=%s  BW=%s  PCI=%s  TAC=%s  CellID=%s\n",
                           cell[@"band"] ? [cell[@"band"] stringValue].UTF8String : "-",
                           cell[@"earfcn"] ? [cell[@"earfcn"] stringValue].UTF8String : "-",
                           bwStr.UTF8String,
                           cell[@"pci"] ? [cell[@"pci"] stringValue].UTF8String : "-",
                           cell[@"tac"] ? [cell[@"tac"] stringValue].UTF8String : "-",
                           cell[@"cell_id"] ? [cell[@"cell_id"] stringValue].UTF8String : "-");
                }
            }
        }
    } else if ([viewMode isEqualToString:@"network.egress"]) {
        printf("interface:        %s (local=%s)\n",
               [res[@"interface"] UTF8String] ?: "-",
               [res[@"local_ip"] length] ? [res[@"local_ip"] UTF8String] : "-");
        printf("public_ip:        %s\n", [res[@"public_ip"] length] ? [res[@"public_ip"] UTF8String] : "-");
        if ([res[@"isp"] length] || [res[@"asn"] length]) {
            printf("isp / asn:        %s (%s)\n",
                   [res[@"isp"] UTF8String] ?: "-",
                   [res[@"asn"] UTF8String] ?: "-");
        }
        if ([res[@"country"] length] || [res[@"city"] length]) {
            printf("location:         %s %s %s\n",
                   [res[@"country"] UTF8String] ?: "",
                   [res[@"region"] UTF8String] ?: "",
                   [res[@"city"] UTF8String] ?: "");
        }
        printf("nat_type:         %s\n", [res[@"nat_type"] UTF8String] ?: "-");
        if ([res[@"stun_mapped_ip"] length]) {
            printf("stun_mapped:      %s:%ld (%ld servers)\n",
                   [res[@"stun_mapped_ip"] UTF8String],
                   (long)[res[@"stun_mapped_port"] integerValue],
                   (long)[res[@"stun_servers_ok"] integerValue]);
        }
        printf("elapsed:          %.1f ms\n", [res[@"elapsed_ms"] doubleValue]);
    } else if ([viewMode isEqualToString:@"network.ping"]) {
        if (![res[@"ok"] boolValue] && [res[@"error"] length]) {
            fprintf(stderr, "ping error: %s\n", [res[@"error"] UTF8String]);
        } else {
            printf("PING %s (%s) via %s:\n",
                   [res[@"host"] UTF8String] ?: "-",
                   [res[@"resolved_ip"] UTF8String] ?: "-",
                   [res[@"interface"] UTF8String] ?: "default");
            for (NSDictionary *r in res[@"replies"]) {
                if ([r[@"ok"] boolValue]) {
                    printf("  seq=%ld  ttl=%ld  time=%.2f ms\n",
                           (long)[r[@"seq"] integerValue],
                           (long)[r[@"ttl"] integerValue],
                           [r[@"rtt_ms"] doubleValue]);
                } else {
                    printf("  seq=%ld  timeout\n", (long)[r[@"seq"] integerValue]);
                }
            }
            printf("--- %ld sent, %ld received, %.1f%% loss | min/avg/max/jitter = %.2f/%.2f/%.2f/%.2f ms\n",
                   (long)[res[@"sent"] integerValue],
                   (long)[res[@"received"] integerValue],
                   [res[@"loss_pct"] doubleValue],
                   [res[@"min_ms"] doubleValue],
                   [res[@"avg_ms"] doubleValue],
                   [res[@"max_ms"] doubleValue],
                   [res[@"jitter_ms"] doubleValue]);
        }
    } else if ([viewMode isEqualToString:@"network.traceroute"]) {
        if (![res[@"ok"] boolValue] && [res[@"error"] length]) {
            fprintf(stderr, "traceroute error: %s\n", [res[@"error"] UTF8String]);
        } else {
            printf("TRACEROUTE to %s (%s) via %s (%s):\n",
                   [res[@"host"] UTF8String] ?: "-",
                   [res[@"resolved_ip"] UTF8String] ?: "-",
                   [res[@"interface"] UTF8String] ?: "default",
                   [res[@"reached"] boolValue] ? "reached" : "incomplete");
            for (NSDictionary *h in res[@"hops"]) {
                if ([h[@"timeout"] boolValue]) {
                    printf("  %2ld  *\n", (long)[h[@"hop"] integerValue]);
                } else {
                    printf("  %2ld  %-16s  %.2f ms\n",
                           (long)[h[@"hop"] integerValue],
                           [h[@"ip"] UTF8String] ?: "-",
                           [h[@"rtt_ms"] doubleValue]);
                }
            }
        }
    } else if ([viewMode isEqualToString:@"network.wol"]) {
        if ([res[@"ok"] boolValue]) {
            printf("WoL magic packet sent to %s via %s (%s:%ld, %ld bytes)\n",
                   [res[@"mac"] UTF8String] ?: "-",
                   [res[@"interface"] UTF8String] ?: "default",
                   [res[@"broadcast"] UTF8String] ?: "-",
                   (long)[res[@"port"] integerValue],
                   (long)[res[@"bytes"] integerValue]);
        } else {
            fprintf(stderr, "wol error: %s\n", [res[@"error"] UTF8String] ?: "failed");
        }
    } else if ([viewMode isEqualToString:@"subnet_router"]) {
        printf("subnet_router:    %s\n", [res[@"enabled"] boolValue] ? "ON" : "OFF");
        printf("inbound_if:       %s (configured=%s)\n",
               [res[@"inbound_if"] length] ? [res[@"inbound_if"] UTF8String] : "(none)",
               [res[@"configured_inbound_if"] UTF8String] ?: "auto");
        printf("masquerade:       %s  (ip.forwarding=%s)\n",
               [res[@"masquerade"] boolValue] ? "ON" : "OFF",
               [res[@"ip_forwarding"] boolValue] ? "1" : "0");
        NSArray *targets = res[@"targets"];
        if (targets.count > 0) {
            printf("active_targets (%lu):\n", (unsigned long)targets.count);
            for (NSDictionary *t in targets) {
                printf("  %-12s -> %-18s via %s (%s)\n",
                       [t[@"target"] UTF8String] ?: "-",
                       [t[@"cidr"] UTF8String] ?: "-",
                       [t[@"out_if"] UTF8String] ?: "-",
                       [t[@"out_ip"] UTF8String] ?: "-");
            }
        }
        NSArray *utuns = res[@"utuns"];
        if (utuns.count > 0) {
            printf("active_utuns (%lu):\n", (unsigned long)utuns.count);
            for (NSDictionary *u in utuns) {
                printf("  %-10s %-16s role=%s%s\n",
                       [u[@"name"] UTF8String] ?: "-",
                       [u[@"ipv4"] length] ? [u[@"ipv4"] UTF8String] : ([u[@"ipv6"] UTF8String] ?: "-"),
                       [u[@"role"] UTF8String] ?: "-",
                       [u[@"excluded_from_uplink"] boolValue] ? " [excluded]" : "");
            }
        }
    } else if ([viewMode isEqualToString:@"natpmp"]) {
        printf("natpmp/pcp:       %s (UDP :%ld, listen_if=%s)\n",
               [res[@"enabled"] boolValue] ? "ON" : "OFF",
               (long)[res[@"port"] integerValue],
               [res[@"listen_if"] UTF8String] ?: "bridge100");
        printf("external:         %s (%s)\n",
               [res[@"external_if"] UTF8String] ?: "-",
               [res[@"external_ip"] UTF8String] ?: "-");
        NSArray *leases = res[@"leases"];
        printf("active_leases:    %lu / %ld\n", (unsigned long)leases.count, (long)[res[@"max_leases"] integerValue]);
        for (NSDictionary *l in leases) {
            printf("  [%s] %-4s %s:%ld -> %s:%ld (%lds left)\n",
                   [l[@"protocol"] UTF8String] ?: "natpmp",
                   [l[@"proto"] UTF8String] ?: "tcp",
                   [l[@"external_if"] UTF8String] ?: "-",
                   (long)[l[@"external_port"] integerValue],
                   [l[@"client_ip"] UTF8String] ?: "-",
                   (long)[l[@"internal_port"] integerValue],
                   (long)[l[@"remaining_sec"] integerValue]);
        }
    } else if ([viewMode isEqualToString:@"usb_wan"]) {
        printf("usb_wan:          %s (mode=%s, auto_hotspot=%s)\n",
               [res[@"enabled"] boolValue] ? "ON" : "OFF",
               [res[@"mode"] UTF8String] ?: "nat",
               [res[@"auto_hotspot"] boolValue] ? "ON" : "OFF");
        printf("engaged:          %s", [res[@"engaged"] boolValue] ? "YES" : "NO");
        if ([res[@"usb_iface"] length]) {
            printf(" (%s, %s)", [res[@"usb_iface"] UTF8String], [res[@"usb_ipv4"] UTF8String] ?: "-");
        }
        printf("\n");
    } else if ([viewMode isEqualToString:@"mdns.browse"]) {
        NSArray *svcs = res[@"services"];
        printf("Bonjour services (%lu found in %lld ms across [%s]):\n",
               (unsigned long)svcs.count,
               [res[@"duration_ms"] longLongValue],
               [[res[@"interfaces"] componentsJoinedByString:@", "] UTF8String] ?: "");
        if (svcs.count > 0) {
            printf("  %-22s %-24s %-16s %-6s %s\n", "TYPE", "NAME", "IP", "PORT", "HOST");
            for (NSDictionary *s in svcs) {
                NSString *ip = [s[@"ipv4"] length] ? s[@"ipv4"] : ([s[@"ipv6"] length] ? s[@"ipv6"] : @"-");
                printf("  %-22s %-24s %-16s %-6ld %s\n",
                       [s[@"type"] UTF8String] ?: "-",
                       [s[@"name"] UTF8String] ?: "-",
                       ip.UTF8String,
                       (long)[s[@"port"] integerValue],
                       [s[@"host"] UTF8String] ?: "-");
            }
        }
    } else if ([viewMode isEqualToString:@"local_dns"]) {
        printf("local_dns:        %s (UDP :%ld, domain=.%s)\n",
               [res[@"enabled"] boolValue] ? "ON" : "OFF",
               (long)[res[@"listen_port"] integerValue],
               [res[@"domain"] UTF8String] ?: "lan");
        printf("upstream:         %s  (auto_dhcp_hosts=%s)\n",
               [res[@"upstream"] UTF8String] ?: "-",
               [res[@"auto_dhcp_hosts"] boolValue] ? "ON" : "OFF");
        printf("stats:            local_hits=%llu  forwarded=%llu  nxdomain_local=%llu\n",
               [res[@"local_hits"] unsignedLongLongValue],
               [res[@"forwarded_queries"] unsignedLongLongValue],
               [res[@"nxdomain_local"] unsignedLongLongValue]);
        NSDictionary *eff = res[@"effective_hosts"];
        if ([eff isKindOfClass:[NSDictionary class]] && eff.count > 0) {
            printf("hosts (%lu):\n", (unsigned long)eff.count);
            for (NSString *k in [eff.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
                printf("  %-28s -> %s\n", k.UTF8String, [eff[k] UTF8String] ?: "-");
            }
        }
    } else if ([viewMode isEqualToString:@"ipv6_gw"]) {
        printf("ipv6_gateway:     %s (active=%s)\n",
               [res[@"enabled"] boolValue] ? "ON" : "OFF",
               [res[@"active"] boolValue] ? "YES" : "NO");
        printf("path:             %s -> %s\n",
               [res[@"upstream_if"] length] ? [res[@"upstream_if"] UTF8String] : ([res[@"configured_upstream_if"] UTF8String] ?: "auto"),
               [res[@"lan_if"] length] ? [res[@"lan_if"] UTF8String] : "bridge100");
        printf("prefix:           %s  (ip6.forwarding=%s)\n",
               [res[@"prefix"] length] ? [res[@"prefix"] UTF8String] : "(no global v6)",
               [res[@"ip6_forwarding"] boolValue] ? "1" : "0");
        printf("counters:         ra_sent=%llu  ndp_proxied=%llu\n",
               [res[@"ra_sent"] unsignedLongLongValue],
               [res[@"ndp_proxied"] unsignedLongLongValue]);
    } else if ([viewMode isEqualToString:@"upnp"]) {
        printf("upnp_igd:         %s (active=%s, listen_if=%s, http=:%ld)\n",
               [res[@"enabled"] boolValue] ? "ON" : "OFF",
               [res[@"active"] boolValue] ? "YES" : "NO",
               [res[@"listen_if"] UTF8String] ?: "bridge100",
               (long)[res[@"http_port"] integerValue]);
        printf("external:         %s (%s)\n",
               [res[@"external_if"] UTF8String] ?: "-",
               [res[@"external_ip"] UTF8String] ?: "-");
        if ([res[@"location"] length]) {
            printf("location:         %s\n", [res[@"location"] UTF8String]);
        }
        if ([res[@"last_error"] length]) {
            printf("last_error:       %s\n", [res[@"last_error"] UTF8String]);
        }
        printf("stats:            ssdp_replies=%llu  soap_requests=%llu\n",
               [res[@"ssdp_replies"] unsignedLongLongValue],
               [res[@"soap_requests"] unsignedLongLongValue]);
        NSArray *leases = res[@"leases"];
        printf("active_leases:    %lu / %ld\n", (unsigned long)leases.count, (long)[res[@"max_leases"] integerValue]);
        for (NSDictionary *l in leases) {
            printf("  %-4s :%ld -> %s:%ld (%lds left) %s\n",
                   [l[@"proto"] UTF8String] ?: "tcp",
                   (long)[l[@"ext_port"] integerValue],
                   [l[@"client_ip"] UTF8String] ?: "-",
                   (long)[l[@"int_port"] integerValue],
                   (long)[l[@"remaining_sec"] integerValue],
                   [l[@"desc"] UTF8String] ?: "");
        }
    } else if ([viewMode isEqualToString:@"wifi.keepalive"]) {
        printf("wifi_keepalive:   mode=%s  active=%s%s\n",
               [res[@"mode"] UTF8String] ?: "off",
               [res[@"active"] boolValue] ? "YES" : "NO",
               [res[@"suspended_by_power_guard"] boolValue] ? " (suspended by PowerGuard)" : "");
        printf("assertions:       sys_sleep=%s (id=%u)  net_client=%s (id=%u)\n",
               [res[@"sys_assertion_active"] boolValue] ? "HELD" : "off",
               [res[@"sys_assertion_id"] unsignedIntValue],
               [res[@"net_assertion_active"] boolValue] ? "HELD" : "off",
               [res[@"net_assertion_id"] unsignedIntValue]);
        printf("mobilewifi:       bg_client=%s  wow=%s  en0=%s  hotspot=%s  locked=%s\n",
               [res[@"wifi_client_active"] boolValue] ? "ON" : "off",
               [res[@"wow_enabled"] boolValue] ? "ON" : "off",
               [res[@"en0_up"] boolValue] ? "UP" : "down",
               [res[@"hotspot_active"] boolValue] ? "UP" : "down",
               [res[@"screen_locked"] boolValue] ? "YES" : "NO");
        if ([res[@"last_error"] length]) {
            printf("last_error:       %s\n", [res[@"last_error"] UTF8String]);
        }
    } else if ([viewMode isEqualToString:@"lan.scan"]) {
        NSArray *hosts = res[@"hosts"];
        printf("LAN Scan %s on %s (%lu alive / %ld scanned in %.1f ms):\n",
               [res[@"cidr"] UTF8String] ?: "-",
               [res[@"interface"] UTF8String] ?: "-",
               (unsigned long)hosts.count,
               (long)[res[@"scanned_count"] integerValue],
               [res[@"duration_ms"] doubleValue]);
        printf("  %-16s %-18s %-8s %-12s %s\n", "IP", "MAC", "RTT", "METHODS", "NAME");
        for (NSDictionary *h in hosts) {
            NSString *rtt = h[@"rtt_ms"] ? [NSString stringWithFormat:@"%.1fms", [h[@"rtt_ms"] doubleValue]] : @"-";
            NSString *meth = [h[@"methods"] componentsJoinedByString:@","] ?: @"";
            printf("  %-16s %-18s %-8s %-12s %s\n",
                   [h[@"ip"] UTF8String] ?: "-",
                   [h[@"mac"] length] ? [h[@"mac"] UTF8String] : "-",
                   rtt.UTF8String,
                   meth.UTF8String,
                   [h[@"hostname"] length] ? [h[@"hostname"] UTF8String] : "-");
        }
    } else if ([viewMode isEqualToString:@"lan.ports"]) {
        NSArray *open = res[@"open_ports"];
        printf("Port Scan %s (%s): %lu open / %ld scanned (closed=%ld, filtered=%ld) in %.1f ms\n",
               [res[@"host"] UTF8String] ?: "-",
               [res[@"resolved_ip"] UTF8String] ?: "-",
               (unsigned long)open.count,
               (long)[res[@"scanned_count"] integerValue],
               (long)[res[@"closed_count"] integerValue],
               (long)[res[@"filtered_count"] integerValue],
               [res[@"duration_ms"] doubleValue]);
        if (open.count > 0) {
            printf("  %-8s %-14s %s\n", "PORT", "SERVICE", "RTT");
            for (NSDictionary *p in open) {
                printf("  %-8ld %-14s %.1f ms\n",
                       (long)[p[@"port"] integerValue],
                       [p[@"service"] length] ? [p[@"service"] UTF8String] : "-",
                       [p[@"rtt_ms"] doubleValue]);
            }
        }
    } else if ([viewMode isEqualToString:@"hotspot.wireless"]) {
        printf("password:         %s (%ld chars)\n",
               [res[@"password"] length] ? [res[@"password"] UTF8String] : "(unavailable)",
               (long)[res[@"password_len"] integerValue]);
        printf("band:             %s (%s)\n",
               [res[@"band"] UTF8String] ?: "-",
               [res[@"security"] UTF8String] ?: "-");
        NSInteger mh = [res[@"max_hosts"] integerValue];
        printf("max_hosts:        %s\n", mh > 0 ? [[NSString stringWithFormat:@"%ld", (long)mh] UTF8String] : "follow-system");
        printf("carplay_yield:    %s (carplay_active=%s)\n",
               [res[@"carplay_yield"] boolValue] ? "true" : "false",
               [res[@"carplay_active"] boolValue] ? "true" : "false");
        NSInteger idle = [res[@"auto_off_idle_sec"] integerValue];
        printf("auto_off_idle:    %s\n", idle > 0 ? [[NSString stringWithFormat:@"%lds", (long)idle] UTF8String] : "follow-system");
    } else if ([viewMode isEqualToString:@"hotspot.password"]) {
        printf("%s\n", [res[@"password"] UTF8String] ?: "");
    } else if ([viewMode isEqualToString:@"clients"]) {
        NSArray *clients = res[@"clients"];
        if (clients.count == 0) {
            printf("No active clients on bridge100\n");
        } else {
            printf("%-15s %-18s %-18s %-8s %-20s %s\n", "IP", "MAC", "NAME", "STATE", "SPEED (↓/↑)", "TOTAL (↓/↑)");
            for (NSDictionary *c in clients) {
                NSString *name = [c[@"alias"] length] ? c[@"alias"]
                                 : ([c[@"hostname"] length] ? c[@"hostname"]
                                    : ([c[@"vendor"] length] ? c[@"vendor"] : @"-"));
                NSString *spd = [NSString stringWithFormat:@"%@/s / %@/s",
                                 AGFormatBytes([c[@"rx_bps"] unsignedLongLongValue]),
                                 AGFormatBytes([c[@"tx_bps"] unsignedLongLongValue])];
                NSString *tot = [NSString stringWithFormat:@"%@ / %@",
                                 AGFormatBytes([c[@"rx_bytes"] unsignedLongLongValue]),
                                 AGFormatBytes([c[@"tx_bytes"] unsignedLongLongValue])];
                printf("%-15s %-18s %-18s %-8s %-20s %s\n",
                       [c[@"ip"] UTF8String],
                       [c[@"mac"] UTF8String],
                       name.UTF8String,
                       [c[@"blocked"] boolValue] ? "BLOCKED" : "OK",
                       spd.UTF8String,
                       tot.UTF8String);
            }
        }
    } else {
        AGPrintJson(res);
    }

    return AGResultSucceeded(viewMode, res);
}
