#import "AGCliCommands.h"

@implementation AGCliCommandSpec
- (instancetype)init {
    self = [super init];
    if (self) {
        _action = AGCliActionRpc;
        _params = @{};
        _streamSnaplen = 65535;
    }
    return self;
}
@end

static AGCliCommandSpec *AGCliError(int exitCode, NSString *code, NSString *message) {
    AGCliCommandSpec *spec = [[AGCliCommandSpec alloc] init];
    spec.action = AGCliActionError;
    spec.exitCode = exitCode;
    spec.errorCode = code ?: @"usage";
    spec.errorMessage = message ?: @"Invalid arguments";
    return spec;
}

static BOOL AGParseBoolToken(NSString *tok, BOOL *outVal) {
    if (!tok) return NO;
    NSString *lower = tok.lowercaseString;
    if ([lower isEqualToString:@"on"] || [lower isEqualToString:@"enable"] ||
        [lower isEqualToString:@"enabled"] || [lower isEqualToString:@"1"] ||
        [lower isEqualToString:@"true"]) {
        if (outVal) *outVal = YES;
        return YES;
    }
    if ([lower isEqualToString:@"off"] || [lower isEqualToString:@"disable"] ||
        [lower isEqualToString:@"disabled"] || [lower isEqualToString:@"0"] ||
        [lower isEqualToString:@"false"]) {
        if (outVal) *outVal = NO;
        return YES;
    }
    return NO;
}

static NSDictionary *AGParseJsonDict(NSString *jsonStr, NSString **errorOut) {
    NSData *d = [jsonStr dataUsingEncoding:NSUTF8StringEncoding];
    if (!d) {
        if (errorOut) *errorOut = @"Invalid UTF-8 JSON input";
        return nil;
    }
    NSError *jsonErr = nil;
    id parsed = [NSJSONSerialization JSONObjectWithData:d options:0 error:&jsonErr];
    if (jsonErr || ![parsed isKindOfClass:[NSDictionary class]]) {
        if (errorOut) {
            *errorOut = jsonErr
                ? [NSString stringWithFormat:@"Invalid JSON object: %@", jsonErr.localizedDescription]
                : @"Expected a JSON object ({...})";
        }
        return nil;
    }
    return (NSDictionary *)parsed;
}

AGCliCommandSpec *AGParseCliCommand(NSArray<NSString *> *args) {
    if (args.count == 0) {
        return AGCliError(2, @"usage", @"Missing command. Run 'airgatectl --help' for usage.");
    }

    NSString *cmd = args[0];
    NSString *sub = (args.count >= 2) ? args[1] : @"";

    AGCliCommandSpec *spec = [[AGCliCommandSpec alloc] init];
    spec.viewMode = cmd;

    if ([cmd isEqualToString:@"help"] || [cmd isEqualToString:@"--help"] || [cmd isEqualToString:@"-h"]) {
        spec.action = AGCliActionHelp;
        return spec;
    }
    if ([cmd isEqualToString:@"about"] || [cmd isEqualToString:@"version"] ||
        [cmd isEqualToString:@"--version"] || [cmd isEqualToString:@"-v"]) {
        spec.action = AGCliActionVersion;
        return spec;
    }
    if ([cmd isEqualToString:@"watch"]) {
        spec.action = AGCliActionWatch;
        return spec;
    }

    if ([cmd isEqualToString:@"methods"]) {
        spec.method = @"rpc.methods";
        spec.viewMode = @"rpc.methods";
    } else if ([cmd isEqualToString:@"reset"]) {
        spec.method = @"system.reset";
    } else if ([cmd isEqualToString:@"ping"]) {
        if (args.count == 1) {
            spec.method = @"system.ping";
            spec.viewMode = @"ping";
        } else {
            spec.method = @"network.ping";
            spec.viewMode = @"network.ping";
            NSMutableDictionary *p = [NSMutableDictionary dictionaryWithObject:args[1] forKey:@"host"];
            if (args.count >= 3) p[@"count"] = @(args[2].integerValue);
            if (args.count >= 4) p[@"interface"] = args[3];
            spec.params = p;
        }
    } else if ([cmd isEqualToString:@"traceroute"] || [cmd isEqualToString:@"trace"]) {
        if (args.count < 2) {
            return AGCliError(2, @"usage", @"Usage: airgatectl traceroute <host> [max_hops] [if]");
        }
        spec.method = @"network.traceroute";
        spec.viewMode = @"network.traceroute";
        NSMutableDictionary *p = [NSMutableDictionary dictionaryWithObject:args[1] forKey:@"host"];
        if (args.count >= 3) p[@"max_hops"] = @(args[2].integerValue);
        if (args.count >= 4) p[@"interface"] = args[3];
        spec.params = p;
    } else if ([cmd isEqualToString:@"egress"]) {
        spec.method = @"network.egress";
        spec.viewMode = @"network.egress";
        if (args.count >= 2) spec.params = @{ @"interface": args[1] };
    } else if ([cmd isEqualToString:@"cellular"] || [cmd isEqualToString:@"cell"]) {
        spec.method = @"cellular.radio";
        spec.viewMode = @"cellular.radio";
    } else if ([cmd isEqualToString:@"wol"]) {
        if (args.count < 2) {
            return AGCliError(2, @"usage", @"Usage: airgatectl wol <mac> [if] [broadcast] [port]");
        }
        spec.method = @"network.wol";
        spec.viewMode = @"network.wol";
        NSMutableDictionary *p = [NSMutableDictionary dictionaryWithObject:args[1] forKey:@"mac"];
        if (args.count >= 3) p[@"interface"] = args[2];
        if (args.count >= 4) p[@"broadcast"] = args[3];
        if (args.count >= 5) p[@"port"] = @(args[4].integerValue);
        spec.params = p;
    } else if ([cmd isEqualToString:@"status"]) {
        spec.method = @"gateway.status";
    } else if ([cmd isEqualToString:@"topology"] || [cmd isEqualToString:@"topo"]) {
        spec.method = @"network.topology";
        spec.viewMode = ([sub isEqualToString:@"--mermaid"] || [sub isEqualToString:@"mermaid"]) ? @"topology.mermaid" : @"topology";
    } else if ([cmd isEqualToString:@"enable"]) {
        spec.method = @"config.set";
        spec.params = @{ @"enabled": @YES };
    } else if ([cmd isEqualToString:@"disable"]) {
        spec.method = @"config.set";
        spec.params = @{ @"enabled": @NO };
    } else if ([cmd isEqualToString:@"interfaces"]) {
        spec.method = @"network.interfaces";
        spec.viewMode = @"link.list";
    } else if ([cmd isEqualToString:@"link"]) {
        if (args.count == 1 || [sub isEqualToString:@"list"]) {
            spec.method = @"network.interfaces";
            spec.viewMode = @"link.list";
        } else if ([sub isEqualToString:@"show"] && args.count >= 3) {
            spec.method = @"network.interfaces";
            spec.viewMode = @"link.list";
            spec.filterIf = args[2];
        } else if (([sub isEqualToString:@"up"] || [sub isEqualToString:@"down"]) && args.count >= 3) {
            spec.method = @"network.link_set";
            spec.params = @{ @"interface": args[2], @"up": @([sub isEqualToString:@"up"]) };
        } else if ([sub isEqualToString:@"mtu"] && args.count >= 4) {
            spec.method = @"network.set_mtu";
            spec.params = @{ @"interface": args[2], @"mtu": @(args[3].integerValue) };
        } else if ([sub isEqualToString:@"mac"] && args.count >= 4) {
            if ([args[3] isEqualToString:@"restore"]) {
                spec.method = @"interface.restore_mac";
                spec.params = @{ @"interface": args[2] };
            } else {
                BOOL persist = (args.count >= 5 && [args[4] isEqualToString:@"--persist"]);
                spec.method = @"interface.set_mac";
                spec.params = @{ @"interface": args[2], @"mac": args[3], @"persist": @(persist) };
            }
        }
    } else if ([cmd isEqualToString:@"mtu"] && args.count >= 3) {
        spec.method = @"network.set_mtu";
        spec.params = @{ @"interface": args[1], @"mtu": @(args[2].integerValue) };
    } else if ([cmd isEqualToString:@"route"]) {
        if (args.count == 1 || [sub isEqualToString:@"list"]) {
            spec.method = @"network.routes";
            spec.viewMode = @"route.list";
        } else if ([sub isEqualToString:@"get"] && args.count >= 3) {
            spec.method = @"network.route_get";
            spec.viewMode = @"route.get";
            spec.params = @{ @"dst": args[2] };
        } else if ([sub isEqualToString:@"static"]) {
            NSString *act = args.count >= 3 ? args[2] : @"list";
            if ([act isEqualToString:@"list"]) {
                spec.method = @"route.static.list";
            } else if ([act isEqualToString:@"add"] && args.count >= 4) {
                spec.method = @"route.static.add";
                NSString *gw = @"";
                NSString *dev = @"";
                for (NSUInteger i = 4; i + 1 < args.count; i++) {
                    if ([args[i] isEqualToString:@"via"]) { gw = args[++i]; }
                    else if ([args[i] isEqualToString:@"dev"]) { dev = args[++i]; }
                }
                spec.params = @{ @"dst": args[3], @"gateway": gw, @"interface": dev };
            } else if (([act isEqualToString:@"del"] || [act isEqualToString:@"delete"]) && args.count >= 4) {
                spec.method = @"route.static.delete";
                spec.params = @{ @"dst": args[3] };
            }
        }
    } else if ([cmd isEqualToString:@"dhcp"] && args.count >= 2) {
        if ([sub isEqualToString:@"client"] && args.count >= 3) {
            NSString *iface = args[2];
            NSString *act = args.count >= 4 ? args[3] : @"info";
            if ([act isEqualToString:@"info"]) {
                spec.method = @"dhcp.client.info";
                spec.params = @{ @"interface": iface };
            } else if ([act isEqualToString:@"renew"]) {
                spec.method = @"dhcp.client.renew";
                spec.params = @{ @"interface": iface };
            } else if ([act isEqualToString:@"auto"]) {
                spec.method = @"dhcp.client.set_auto";
                spec.params = @{ @"interface": iface };
            } else if ([act isEqualToString:@"static"] && args.count >= 6) {
                spec.method = @"dhcp.client.set_static";
                spec.params = @{
                    @"interface": iface,
                    @"ip": args[4],
                    @"netmask": args[5],
                    @"router": (args.count >= 7 ? args[6] : @"")
                };
            }
        } else if ([sub isEqualToString:@"static"]) {
            NSString *act = args.count >= 3 ? args[2] : @"list";
            if ([act isEqualToString:@"list"]) {
                spec.method = @"dhcp.static.list";
            } else if ([act isEqualToString:@"add"] && args.count >= 5) {
                spec.method = @"dhcp.static.add";
                spec.params = @{
                    @"mac": args[3],
                    @"ip": args[4],
                    @"name": (args.count >= 6 ? args[5] : @"")
                };
            } else if (([act isEqualToString:@"del"] || [act isEqualToString:@"delete"]) && args.count >= 4) {
                spec.method = @"dhcp.static.delete";
                NSString *target = args[3];
                spec.params = [target containsString:@":"] ? @{ @"mac": target } : @{ @"ip": target };
            }
        }
    } else if ([cmd isEqualToString:@"dns"]) {
        if (args.count == 1 || [sub isEqualToString:@"show"]) {
            spec.method = @"network.dns";
            spec.viewMode = @"dns.show";
        } else if ([sub isEqualToString:@"flush"]) {
            spec.method = @"network.dns_flush";
        }
    } else if ([cmd isEqualToString:@"dns-hijack"] && args.count >= 2) {
        if ([sub isEqualToString:@"clear"]) {
            spec.method = @"dns_override.clear";
        } else if ([sub isEqualToString:@"set"] && args.count >= 3) {
            spec.method = @"dns_override.set";
            spec.params = @{
                @"server": args[2],
                @"port": (args.count >= 4 ? @(args[3].integerValue) : @53)
            };
        }
    } else if ([cmd isEqualToString:@"dns-snoop"] && args.count >= 2) {
        if ([sub isEqualToString:@"start"]) {
            spec.method = @"dns_snoop.start";
            spec.params = @{
                @"interface": (args.count >= 3 ? args[2] : @"bridge100"),
                @"timeout_sec": (args.count >= 4 ? @(args[3].integerValue) : @300)
            };
        } else if ([sub isEqualToString:@"stop"]) {
            spec.method = @"dns_snoop.stop";
        } else if ([sub isEqualToString:@"status"]) {
            spec.method = @"dns_snoop.status";
        } else if ([sub isEqualToString:@"logs"]) {
            spec.method = @"dns_snoop.logs";
            spec.viewMode = @"dns_snoop.logs";
            spec.params = @{ @"limit": (args.count >= 3 ? @(args[2].integerValue) : @50) };
        }
    } else if ([cmd isEqualToString:@"failover"]) {
        if (args.count == 1 || [sub isEqualToString:@"status"]) {
            spec.method = @"failover.status";
        } else {
            BOOL on = NO;
            if (!AGParseBoolToken(sub, &on)) {
                return AGCliError(2, @"usage", [NSString stringWithFormat:@"Invalid failover action '%@'. Expected: on | off | status", sub]);
            }
            spec.method = @"config.set";
            spec.params = @{ @"uplink": @{ @"failover_enabled": @(on) } };
        }
    } else if ([cmd isEqualToString:@"tls-snoop"] && args.count >= 2) {
        if ([sub isEqualToString:@"start"]) {
            spec.method = @"tls_snoop.start";
            spec.params = @{
                @"interface": (args.count >= 3 ? args[2] : @"bridge100"),
                @"timeout_sec": (args.count >= 4 ? @(args[3].integerValue) : @300)
            };
        } else if ([sub isEqualToString:@"stop"]) {
            spec.method = @"tls_snoop.stop";
        } else if ([sub isEqualToString:@"status"]) {
            spec.method = @"tls_snoop.status";
        } else if ([sub isEqualToString:@"clear"]) {
            spec.method = @"tls_snoop.clear";
        } else if ([sub isEqualToString:@"logs"]) {
            spec.method = @"tls_snoop.logs";
            spec.viewMode = @"tls_snoop.logs";
            if (args.count >= 3) spec.params = @{ @"limit": @(args[2].integerValue) };
        }
    } else if ([cmd isEqualToString:@"mdns"]) {
        if (args.count == 1 || [sub isEqualToString:@"status"]) {
            spec.method = @"mdns.status";
            spec.viewMode = @"mdns.status";
        } else if ([sub isEqualToString:@"browse"] || [sub isEqualToString:@"services"]) {
            spec.method = @"mdns.browse";
            spec.viewMode = @"mdns.browse";
            NSMutableDictionary *p = [NSMutableDictionary dictionary];
            if (args.count >= 3 && ![args[2] hasPrefix:@"--"]) {
                p[@"types"] = [args[2] componentsSeparatedByString:@","];
            }
            for (NSUInteger i = 2; i < args.count; i++) {
                if ([args[i] isEqualToString:@"--timeout"] && i + 1 < args.count) {
                    p[@"timeout_ms"] = @(args[++i].integerValue);
                }
            }
            spec.params = p;
        } else {
            BOOL on = NO;
            if (!AGParseBoolToken(sub, &on)) {
                return AGCliError(2, @"usage", [NSString stringWithFormat:@"Invalid mdns action '%@'. Expected: on | off | status | browse", sub]);
            }
            spec.method = @"mdns.set";
            spec.viewMode = @"mdns.status";
            spec.params = @{ @"enabled": @(on) };
        }
    } else if ([cmd isEqualToString:@"power"]) {
        if (args.count == 1 || [sub isEqualToString:@"status"]) {
            spec.method = @"power.status";
            spec.viewMode = @"power.status";
        } else if ([sub isEqualToString:@"mode"] && args.count >= 3) {
            spec.method = @"power.set";
            spec.viewMode = @"power.status";
            spec.params = @{ @"mode": args[2] };
        } else if ([sub isEqualToString:@"threshold"] && args.count >= 3) {
            spec.method = @"power.set";
            spec.viewMode = @"power.status";
            spec.params = @{ @"low_battery_threshold": @(args[2].integerValue) };
        } else if ([sub isEqualToString:@"pause-heavy"] && args.count >= 3) {
            BOOL on = NO;
            if (!AGParseBoolToken(args[2], &on)) {
                return AGCliError(2, @"usage", [NSString stringWithFormat:@"Invalid boolean '%@' for power pause-heavy. Expected: on | off", args[2]]);
            }
            spec.method = @"power.set";
            spec.viewMode = @"power.status";
            spec.params = @{ @"pause_heavy_on_lpm": @(on) };
        } else if ([sub isEqualToString:@"disable-hotspot"] && args.count >= 3) {
            BOOL on = NO;
            if (!AGParseBoolToken(args[2], &on)) {
                return AGCliError(2, @"usage", [NSString stringWithFormat:@"Invalid boolean '%@' for power disable-hotspot. Expected: on | off", args[2]]);
            }
            spec.method = @"power.set";
            spec.viewMode = @"power.status";
            spec.params = @{ @"disable_hotspot_on_lpm": @(on) };
        }
    } else if ([cmd isEqualToString:@"neigh"] || [cmd isEqualToString:@"arp"]) {
        if ([sub isEqualToString:@"static"]) {
            NSString *act = args.count >= 3 ? args[2] : @"list";
            if ([act isEqualToString:@"list"]) {
                spec.method = @"arp.static.list";
            } else if ([act isEqualToString:@"add"] && args.count >= 5) {
                spec.method = @"arp.static.add";
                spec.params = @{
                    @"ip": args[3],
                    @"mac": args[4],
                    @"interface": (args.count >= 6 ? args[5] : @"")
                };
            } else if (([act isEqualToString:@"del"] || [act isEqualToString:@"delete"]) && args.count >= 4) {
                spec.method = @"arp.static.delete";
                spec.params = @{ @"ip": args[3] };
            }
        } else {
            spec.method = @"network.neighbors";
            spec.viewMode = @"neigh.list";
            if ([sub isEqualToString:@"list"]) {
                if (args.count >= 3) spec.params = @{ @"interface": args[2] };
            } else if (sub.length > 0) {
                spec.params = @{ @"interface": sub };
            }
        }
    } else if ([cmd isEqualToString:@"ndp"]) {
        spec.method = @"network.ndp";
        spec.viewMode = @"ndp.list";
        if ([sub isEqualToString:@"list"]) {
            if (args.count >= 3) spec.params = @{ @"interface": args[2] };
        } else if (sub.length > 0) {
            spec.params = @{ @"interface": sub };
        }
    } else if ([cmd isEqualToString:@"bridge"]) {
        if (args.count == 1 || [sub isEqualToString:@"show"]) {
            spec.method = @"bridge.info";
            spec.viewMode = @"bridge.info";
        } else if (([sub isEqualToString:@"add"] || [sub isEqualToString:@"attach"]) && args.count >= 3) {
            spec.method = @"bridge.attach_usb";
            spec.viewMode = @"bridge.info";
            spec.params = @{ @"interface": args[2], @"attached": @YES };
        } else if (([sub isEqualToString:@"del"] || [sub isEqualToString:@"detach"]) && args.count >= 3) {
            spec.method = @"bridge.attach_usb";
            spec.viewMode = @"bridge.info";
            spec.params = @{ @"interface": args[2], @"attached": @NO };
        }
    } else if ([cmd isEqualToString:@"tuning"] || [cmd isEqualToString:@"gateway"]) {
        if (args.count == 1 || [sub isEqualToString:@"show"]) {
            spec.method = @"gateway.tuning";
            spec.viewMode = @"gateway.tuning";
        } else if ([sub isEqualToString:@"set"] && args.count >= 4) {
            spec.method = @"gateway.set_tuning";
            spec.viewMode = @"gateway.tuning";
            spec.params = @{ args[2]: @(args[3].integerValue) };
        } else if ([sub isEqualToString:@"reset"]) {
            spec.method = @"gateway.set_tuning";
            spec.viewMode = @"gateway.tuning";
            spec.params = @{
                @"ip_ttl": @0,
                @"bridge_mss_reduce": @(-1),
                @"tcp_ecn_out": @(-1),
                @"tcp_ecn_in": @(-1),
                @"tcp_fastopen": @(-1),
                @"tcp_autorcvbufmax": @0,
                @"tcp_autosndbufmax": @0
            };
        }
    } else if ([cmd isEqualToString:@"probe"] && args.count >= 2) {
        if ([sub isEqualToString:@"--all"] || [sub isEqualToString:@"all"]) {
            spec.method = @"network.probe_all";
            spec.viewMode = @"probe.all";
            spec.params = @{
                @"host": (args.count >= 3 ? args[2] : @"223.5.5.5"),
                @"port": (args.count >= 4 ? @(args[3].integerValue) : @443)
            };
        } else {
            spec.method = @"network.probe";
            spec.params = @{
                @"interface": sub,
                @"host": (args.count >= 3 ? args[2] : @"223.5.5.5"),
                @"port": (args.count >= 4 ? @(args[3].integerValue) : @443)
            };
        }
    } else if ([cmd isEqualToString:@"clients"]) {
        spec.method = @"clients.list";
        spec.viewMode = @"clients";
    } else if ([cmd isEqualToString:@"client"]) {
        if (args.count == 1 || [sub isEqualToString:@"list"]) {
            spec.method = @"clients.list";
            spec.viewMode = @"clients";
        } else if ([sub isEqualToString:@"block"] && args.count >= 3) {
            spec.method = @"clients.block";
            spec.params = @{ @"ip": args[2] };
        } else if ([sub isEqualToString:@"unblock"] && args.count >= 3) {
            spec.method = @"clients.unblock";
            spec.params = @{ @"ip": args[2] };
        } else if ([sub isEqualToString:@"rename"] && args.count >= 3) {
            spec.method = @"clients.rename";
            spec.params = @{ @"mac": args[2], @"alias": (args.count >= 4 ? args[3] : @"") };
        }
    } else if ([cmd isEqualToString:@"block"] && args.count >= 2) {
        spec.method = @"clients.block";
        spec.params = @{ @"ip": args[1] };
    } else if ([cmd isEqualToString:@"unblock"] && args.count >= 2) {
        spec.method = @"clients.unblock";
        spec.params = @{ @"ip": args[1] };
    } else if ([cmd isEqualToString:@"uplink"] && args.count >= 2) {
        spec.method = @"config.set";
        spec.params = @{ @"uplink": @{ @"mode": args[1], @"interface": (args.count >= 3 ? args[2] : @"") } };
    } else if ([cmd isEqualToString:@"states"] || [cmd isEqualToString:@"conntrack"]) {
        spec.method = @"pf.states";
        spec.viewMode = @"pf.states";
        NSMutableDictionary *f = [NSMutableDictionary dictionary];
        for (NSUInteger i = 1; i < args.count; i++) {
            NSString *tok = args[i];
            if ([tok isEqualToString:@"--nat"]) {
                f[@"nat_only"] = @YES;
            } else if (([tok isEqualToString:@"--iface"] || [tok isEqualToString:@"-i"]) && i + 1 < args.count) {
                f[@"iface"] = args[++i];
            } else if (([tok isEqualToString:@"--proto"] || [tok isEqualToString:@"-p"]) && i + 1 < args.count) {
                f[@"proto"] = args[++i];
            } else if ([tok isEqualToString:@"--ip"] && i + 1 < args.count) {
                f[@"ip"] = args[++i];
            } else if (([tok isEqualToString:@"--limit"] || [tok isEqualToString:@"-n"]) && i + 1 < args.count) {
                f[@"limit"] = @(args[++i].integerValue);
            }
        }
        spec.params = f;
    } else if ([cmd isEqualToString:@"hotspot"] && args.count >= 2) {
        BOOL on = NO;
        if ([sub isEqualToString:@"info"]) {
            spec.method = @"hotspot.wireless";
            spec.viewMode = @"hotspot.wireless";
        } else if ([sub isEqualToString:@"password"]) {
            if (args.count >= 3) {
                spec.method = @"hotspot.set_password";
                spec.params = @{ @"password": args[2] };
            } else {
                spec.method = @"hotspot.wireless";
                spec.viewMode = @"hotspot.password";
            }
        } else if ([sub isEqualToString:@"band"] && args.count >= 3) {
            spec.method = @"hotspot.set_band";
            spec.params = @{ @"band": args[2] };
        } else if ([sub isEqualToString:@"max-hosts"] && args.count >= 3) {
            spec.method = @"config.set";
            spec.params = @{ @"hotspot": @{ @"max_hosts": @(MAX(0, args[2].integerValue)) } };
        } else if ([sub isEqualToString:@"auto-off"] && args.count >= 3) {
            spec.method = @"config.set";
            spec.params = @{ @"hotspot": @{ @"auto_off_idle_sec": @(args[2].integerValue) } };
        } else if (AGParseBoolToken(sub, &on)) {
            spec.method = @"hotspot.set";
            spec.params = @{ @"enabled": @(on) };
        }
    } else if ([cmd isEqualToString:@"telemetry"]) {
        if (args.count == 1 || [sub isEqualToString:@"status"]) {
            spec.method = @"telemetry.status";
        } else {
            BOOL on = NO;
            if (!AGParseBoolToken(sub, &on)) {
                return AGCliError(2, @"usage", [NSString stringWithFormat:@"Invalid telemetry action '%@'. Expected: on | off | status", sub]);
            }
            spec.method = @"config.set";
            spec.params = @{ @"telemetry": @{ @"enabled": @(on) } };
        }
    } else if ([cmd isEqualToString:@"redirect"] && args.count >= 2) {
        if ([sub isEqualToString:@"clear"]) {
            spec.method = @"redirect.clear";
        } else if ([sub isEqualToString:@"set"] && args.count >= 4) {
            spec.method = @"redirect.set";
            NSMutableArray *ports = [NSMutableArray array];
            if (args.count >= 5) {
                for (NSString *p in [args[4] componentsSeparatedByString:@","]) {
                    NSInteger v = p.integerValue;
                    if (v > 0 && v <= 65535) [ports addObject:@(v)];
                }
            }
            if (ports.count == 0) [ports addObjectsFromArray:@[@80, @443]];
            NSMutableDictionary *rule = [@{
                @"proto": @"tcp",
                @"target_host": args[2],
                @"target_port": @(args[3].integerValue),
                @"dst_ports": ports
            } mutableCopy];
            if (args.count >= 6) rule[@"client_ip"] = args[5];
            spec.params = @{ @"rules": @[rule] };
        }
    } else if ([cmd isEqualToString:@"forward"] && args.count >= 2) {
        if ([sub isEqualToString:@"clear"]) {
            spec.method = @"forward.clear";
        } else if ([sub isEqualToString:@"set"] && args.count >= 6) {
            spec.method = @"forward.set";
            NSDictionary *rule = @{
                @"in_iface": args[2],
                @"listen_port": @(args[3].integerValue),
                @"target_ip": args[4],
                @"target_port": @(args[5].integerValue),
                @"proto": (args.count >= 7 ? args[6] : @"tcp"),
                @"enabled": @YES
            };
            spec.params = @{ @"rules": @[rule] };
        }
    } else if ([cmd isEqualToString:@"capture"] && args.count >= 2) {
        if ([sub isEqualToString:@"start"]) {
            spec.method = @"capture.start";
            spec.params = @{
                @"interface": (args.count >= 3 ? args[2] : @"bridge100"),
                @"timeout_sec": (args.count >= 4 ? @(args[3].integerValue) : @60)
            };
        } else if ([sub isEqualToString:@"stop"]) {
            spec.method = @"capture.stop";
        } else if ([sub isEqualToString:@"status"]) {
            spec.method = @"capture.status";
        } else if ([sub isEqualToString:@"files"]) {
            spec.method = @"capture.files";
        } else if ([sub isEqualToString:@"delete"] && args.count >= 3) {
            spec.method = @"capture.delete";
            spec.params = @{ @"path": args[2] };
        } else if ([sub isEqualToString:@"stream"]) {
            NSString *iface = @"bridge100";
            NSUInteger timeoutSec = 0;
            uint32_t snaplen = 65535;
            BOOL gotIface = NO;
            for (NSUInteger i = 2; i < args.count; i++) {
                NSString *tok = args[i];
                if (([tok isEqualToString:@"--timeout"] || [tok isEqualToString:@"-t"]) && i + 1 < args.count) {
                    timeoutSec = (NSUInteger)MAX(0, args[++i].integerValue);
                } else if (([tok isEqualToString:@"--snaplen"] || [tok isEqualToString:@"-s"]) && i + 1 < args.count) {
                    snaplen = (uint32_t)MAX(64, args[++i].integerValue);
                } else if (![tok hasPrefix:@"-"]) {
                    if (!gotIface) {
                        iface = tok;
                        gotIface = YES;
                    } else {
                        timeoutSec = (NSUInteger)MAX(0, tok.integerValue);
                    }
                }
            }
            spec.action = AGCliActionCaptureStream;
            spec.streamIface = iface;
            spec.streamTimeoutSec = timeoutSec;
            spec.streamSnaplen = snaplen;
            return spec;
        }
    } else if ([cmd isEqualToString:@"wifi"] && args.count >= 2) {
        if ([sub isEqualToString:@"radio"]) {
            spec.method = @"wifi.radio";
            spec.viewMode = @"wifi.radio";
        } else if ([sub isEqualToString:@"scan"]) {
            spec.method = @"wifi.scan";
            spec.viewMode = @"wifi.scan";
        } else if ([sub isEqualToString:@"keepalive"]) {
            if (args.count == 2 || [args[2] isEqualToString:@"status"]) {
                spec.method = @"wifi.keepalive.status";
                spec.viewMode = @"wifi.keepalive";
            } else {
                spec.method = @"wifi.keepalive.set";
                spec.params = @{ @"mode": args[2] };
                spec.viewMode = @"wifi.keepalive";
            }
        }
    } else if ([cmd isEqualToString:@"keepalive"]) {
        if (args.count == 1 || [sub isEqualToString:@"status"]) {
            spec.method = @"wifi.keepalive.status";
            spec.viewMode = @"wifi.keepalive";
        } else {
            spec.method = @"wifi.keepalive.set";
            spec.params = @{ @"mode": sub };
            spec.viewMode = @"wifi.keepalive";
        }
    } else if ([cmd isEqualToString:@"subnet-router"]) {
        BOOL on = NO;
        if (args.count == 1 || [sub isEqualToString:@"status"]) {
            spec.method = @"subnet_router.status";
            spec.viewMode = @"subnet_router";
        } else if ([sub isEqualToString:@"inbound"] && args.count >= 3) {
            spec.method = @"subnet_router.set";
            spec.params = @{ @"inbound_if": args[2] };
            spec.viewMode = @"subnet_router";
        } else if ([sub isEqualToString:@"targets"] && args.count >= 3) {
            spec.method = @"subnet_router.set";
            spec.params = @{ @"targets": [args[2] componentsSeparatedByString:@","] };
            spec.viewMode = @"subnet_router";
        } else if ([sub isEqualToString:@"masquerade"] && args.count >= 3) {
            if (!AGParseBoolToken(args[2], &on)) {
                return AGCliError(2, @"usage", [NSString stringWithFormat:@"Invalid boolean '%@' for subnet-router masquerade. Expected: on | off", args[2]]);
            }
            spec.method = @"subnet_router.set";
            spec.params = @{ @"masquerade": @(on) };
            spec.viewMode = @"subnet_router";
        } else if ([sub isEqualToString:@"exclude-utun"] && args.count >= 3) {
            NSArray *ex = [args[2] isEqualToString:@"clear"] ? @[] : [args[2] componentsSeparatedByString:@","];
            spec.method = @"subnet_router.set";
            spec.params = @{ @"excluded_utuns": ex };
            spec.viewMode = @"subnet_router";
        } else if (AGParseBoolToken(sub, &on)) {
            spec.method = @"subnet_router.set";
            spec.params = @{ @"enabled": @(on) };
            spec.viewMode = @"subnet_router";
        }
    } else if ([cmd isEqualToString:@"natpmp"]) {
        BOOL on = NO;
        if (args.count == 1 || [sub isEqualToString:@"status"]) {
            spec.method = @"natpmp.status";
            spec.viewMode = @"natpmp";
        } else if ([sub isEqualToString:@"clear"]) {
            spec.method = @"natpmp.clear";
            spec.viewMode = @"natpmp";
        } else if ([sub isEqualToString:@"external"] && args.count >= 3) {
            spec.method = @"natpmp.set";
            spec.params = @{ @"external_if": args[2] };
            spec.viewMode = @"natpmp";
        } else if (AGParseBoolToken(sub, &on)) {
            spec.method = @"natpmp.set";
            spec.params = @{ @"enabled": @(on) };
            spec.viewMode = @"natpmp";
        }
    } else if ([cmd isEqualToString:@"usb-wan"]) {
        BOOL on = NO;
        if (args.count == 1 || [sub isEqualToString:@"status"]) {
            spec.method = @"usb_wan.status";
            spec.viewMode = @"usb_wan";
        } else if ([sub isEqualToString:@"mode"] && args.count >= 3) {
            spec.method = @"usb_wan.set";
            spec.params = @{ @"mode": args[2] };
            spec.viewMode = @"usb_wan";
        } else if ([sub isEqualToString:@"auto-hotspot"] && args.count >= 3) {
            if (!AGParseBoolToken(args[2], &on)) {
                return AGCliError(2, @"usage", [NSString stringWithFormat:@"Invalid boolean '%@' for usb-wan auto-hotspot. Expected: on | off", args[2]]);
            }
            spec.method = @"usb_wan.set";
            spec.params = @{ @"auto_hotspot": @(on) };
            spec.viewMode = @"usb_wan";
        } else if (AGParseBoolToken(sub, &on)) {
            spec.method = @"usb_wan.set";
            spec.params = @{ @"enabled": @(on) };
            spec.viewMode = @"usb_wan";
        }
    } else if ([cmd isEqualToString:@"local-dns"]) {
        BOOL on = NO;
        if (args.count == 1 || [sub isEqualToString:@"status"]) {
            spec.method = @"local_dns.status";
            spec.viewMode = @"local_dns";
        } else if ([sub isEqualToString:@"domain"] && args.count >= 3) {
            spec.method = @"local_dns.set";
            spec.params = @{ @"domain": args[2] };
            spec.viewMode = @"local_dns";
        } else if ([sub isEqualToString:@"upstream"] && args.count >= 3) {
            spec.method = @"local_dns.set";
            spec.params = @{ @"upstream": args[2] };
            spec.viewMode = @"local_dns";
        } else if ([sub isEqualToString:@"add"] && args.count >= 4) {
            spec.method = @"local_dns.host_set";
            spec.params = @{ @"host": args[2], @"ip": args[3] };
            spec.viewMode = @"local_dns";
        } else if (([sub isEqualToString:@"del"] || [sub isEqualToString:@"rm"]) && args.count >= 3) {
            spec.method = @"local_dns.host_delete";
            spec.params = @{ @"host": args[2] };
            spec.viewMode = @"local_dns";
        } else if (AGParseBoolToken(sub, &on)) {
            spec.method = @"local_dns.set";
            spec.params = @{ @"enabled": @(on) };
            spec.viewMode = @"local_dns";
        }
    } else if ([cmd isEqualToString:@"ipv6-gw"]) {
        BOOL on = NO;
        if (args.count == 1 || [sub isEqualToString:@"status"]) {
            spec.method = @"ipv6_gateway.status";
            spec.viewMode = @"ipv6_gw";
        } else if ([sub isEqualToString:@"upstream"] && args.count >= 3) {
            spec.method = @"ipv6_gateway.set";
            spec.params = @{ @"upstream_if": args[2] };
            spec.viewMode = @"ipv6_gw";
        } else if (AGParseBoolToken(sub, &on)) {
            spec.method = @"ipv6_gateway.set";
            spec.params = @{ @"enabled": @(on) };
            spec.viewMode = @"ipv6_gw";
        }
    } else if ([cmd isEqualToString:@"upnp"]) {
        BOOL on = NO;
        if (args.count == 1 || [sub isEqualToString:@"status"]) {
            spec.method = @"upnp.status";
            spec.viewMode = @"upnp";
        } else if ([sub isEqualToString:@"clear"]) {
            spec.method = @"upnp.clear";
            spec.viewMode = @"upnp";
        } else if ([sub isEqualToString:@"external"] && args.count >= 3) {
            spec.method = @"upnp.set";
            spec.params = @{ @"external_if": args[2] };
            spec.viewMode = @"upnp";
        } else if ([sub isEqualToString:@"port"] && args.count >= 3) {
            spec.method = @"upnp.set";
            spec.params = @{ @"http_port": @([args[2] integerValue]) };
            spec.viewMode = @"upnp";
        } else if (AGParseBoolToken(sub, &on)) {
            spec.method = @"upnp.set";
            spec.params = @{ @"enabled": @(on) };
            spec.viewMode = @"upnp";
        }
    } else if ([cmd isEqualToString:@"lan"]) {
        if (args.count == 1 || [sub isEqualToString:@"scan"]) {
            spec.method = @"lan.scan";
            NSMutableDictionary *p = [NSMutableDictionary dictionary];
            if (args.count >= 3) p[@"interface"] = args[2];
            if (args.count >= 4) p[@"timeout_ms"] = @([args[3] integerValue]);
            spec.params = p;
            spec.viewMode = @"lan.scan";
        } else if ([sub isEqualToString:@"ports"] && args.count >= 3) {
            spec.method = @"lan.ports";
            NSMutableDictionary *p = [NSMutableDictionary dictionaryWithObject:args[2] forKey:@"host"];
            if (args.count >= 4) p[@"ports"] = args[3];
            if (args.count >= 5) p[@"timeout_ms"] = @([args[4] integerValue]);
            spec.params = p;
            spec.viewMode = @"lan.ports";
        }
    } else if ([cmd isEqualToString:@"portscan"] && args.count >= 2) {
        spec.method = @"lan.ports";
        NSMutableDictionary *p = [NSMutableDictionary dictionaryWithObject:sub forKey:@"host"];
        if (args.count >= 3) p[@"ports"] = args[2];
        if (args.count >= 4) p[@"timeout_ms"] = @([args[3] integerValue]);
        spec.params = p;
        spec.viewMode = @"lan.ports";
    } else if ([cmd isEqualToString:@"config"] && args.count >= 2) {
        spec.forceJson = YES;
        if ([sub isEqualToString:@"get"]) {
            spec.method = @"config.get";
        } else if ([sub isEqualToString:@"set"] && args.count >= 3) {
            NSString *parseErr = nil;
            NSDictionary *parsed = AGParseJsonDict(args[2], &parseErr);
            if (!parsed) {
                return AGCliError(2, @"invalid_json", parseErr);
            }
            spec.method = @"config.set";
            spec.params = parsed;
        }
    } else if ([cmd isEqualToString:@"rpc"] && args.count >= 2) {
        spec.forceJson = YES;
        spec.method = sub;
        if (args.count >= 3) {
            NSString *parseErr = nil;
            NSDictionary *parsed = AGParseJsonDict(args[2], &parseErr);
            if (!parsed) {
                return AGCliError(2, @"invalid_json", [NSString stringWithFormat:@"Invalid JSON params for rpc '%@': %@", sub, parseErr]);
            }
            spec.params = parsed;
        }
    }

    if (!spec.method) {
        return AGCliError(2, @"usage", [NSString stringWithFormat:@"Unknown or incomplete command: %@. Run 'airgatectl --help' for usage.", [args componentsJoinedByString:@" "]]);
    }
    return spec;
}
