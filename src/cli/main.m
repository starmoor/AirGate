#import <Foundation/Foundation.h>
#import "AGRpcClient.h"

static void AGPrintUsage(void) {
    printf("Usage: airgatectl [--json] <command> [args...]\n"
           "Commands:\n"
           "  ping                                        Check airgated health\n"
           "  status                                      Show gateway status and traffic\n"
           "  interfaces                                  List active network interfaces\n"
           "  probe <iface> [host] [port]                 Measure interface-bound TCP RTT (IP_BOUND_IF)\n"
           "  mtu <iface> <value>                         Set interface MTU (576-9000)\n"
           "  clients                                     List bridge clients (IP/MAC/hostname)\n"
           "  block <ip> | unblock <ip>                   Block/unblock client IP via PF\n"
           "  enable | disable                            Enable or disable AirGate\n"
           "  uplink <mode> [ifname]                      Set uplink: native|wifi|vpn|usb|auto|interface\n"
           "  hotspot <on|off|auto-off <sec>>             Toggle Personal Hotspot or idle auto-off\n"
           "  telemetry <on|off|status>                   Toggle opt-in throughput sampler\n"
           "  redirect set <host> <port> [ports] [ip]     Transparent PF redirect for dev proxy\n"
           "  redirect clear                              Clear transparent PF redirects\n"
           "  capture start [iface] [timeout_sec]         Start opt-in BPF pcap capture\n"
           "  capture stop | capture status               Stop or inspect pcap capture\n"
           "  config get | config set <json>              Read or merge JSON config\n"
           "  rpc <method> [params_json]                  Raw JSON-RPC 2.0 call\n");
}

static void AGPrintJson(id obj) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:obj options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
    if (d) {
        fwrite(d.bytes, 1, d.length, stdout);
        printf("\n");
    }
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        BOOL jsonOut = NO;
        NSMutableArray<NSString *> *args = [NSMutableArray array];
        for (int i = 1; i < argc; i++) {
            NSString *a = [NSString stringWithUTF8String:argv[i]];
            if ([a isEqualToString:@"--json"]) jsonOut = YES;
            else [args addObject:a];
        }

        if (args.count == 0) {
            AGPrintUsage();
            return 1;
        }

        NSString *cmd = args[0];
        NSString *method = nil;
        NSDictionary *params = @{};

        if ([cmd isEqualToString:@"ping"]) {
            method = @"system.ping";
        } else if ([cmd isEqualToString:@"status"]) {
            method = @"gateway.status";
        } else if ([cmd isEqualToString:@"interfaces"]) {
            method = @"network.interfaces";
        } else if ([cmd isEqualToString:@"probe"] && args.count >= 2) {
            method = @"network.probe";
            params = @{
                @"interface": args[1],
                @"host": (args.count >= 3 ? args[2] : @"223.5.5.5"),
                @"port": (args.count >= 4 ? @(args[3].integerValue) : @443)
            };
        } else if ([cmd isEqualToString:@"mtu"] && args.count >= 3) {
            method = @"network.set_mtu";
            params = @{ @"interface": args[1], @"mtu": @(args[2].integerValue) };
        } else if ([cmd isEqualToString:@"clients"]) {
            method = @"clients.list";
        } else if ([cmd isEqualToString:@"block"] && args.count >= 2) {
            method = @"clients.block";
            params = @{ @"ip": args[1] };
        } else if ([cmd isEqualToString:@"unblock"] && args.count >= 2) {
            method = @"clients.unblock";
            params = @{ @"ip": args[1] };
        } else if ([cmd isEqualToString:@"enable"]) {
            method = @"config.set";
            params = @{ @"enabled": @YES };
        } else if ([cmd isEqualToString:@"disable"]) {
            method = @"config.set";
            params = @{ @"enabled": @NO };
        } else if ([cmd isEqualToString:@"uplink"] && args.count >= 2) {
            method = @"config.set";
            params = @{ @"uplink": @{ @"mode": args[1], @"interface": (args.count >= 3 ? args[2] : @"") } };
        } else if ([cmd isEqualToString:@"hotspot"] && args.count >= 2) {
            if ([args[1] isEqualToString:@"on"]) {
                method = @"hotspot.set";
                params = @{ @"enabled": @YES };
            } else if ([args[1] isEqualToString:@"off"]) {
                method = @"hotspot.set";
                params = @{ @"enabled": @NO };
            } else if ([args[1] isEqualToString:@"auto-off"] && args.count >= 3) {
                method = @"config.set";
                params = @{ @"hotspot": @{ @"auto_off_idle_sec": @(args[2].integerValue) } };
            }
        } else if ([cmd isEqualToString:@"telemetry"] && args.count >= 2) {
            if ([args[1] isEqualToString:@"status"]) {
                method = @"telemetry.status";
            } else {
                BOOL on = ([args[1] isEqualToString:@"on"] || [args[1] isEqualToString:@"1"] || [args[1] isEqualToString:@"true"]);
                method = @"config.set";
                params = @{ @"telemetry": @{ @"enabled": @(on) } };
            }
        } else if ([cmd isEqualToString:@"redirect"] && args.count >= 2) {
            if ([args[1] isEqualToString:@"clear"]) {
                method = @"redirect.clear";
            } else if ([args[1] isEqualToString:@"set"] && args.count >= 4) {
                method = @"redirect.set";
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
                params = @{ @"rules": @[rule] };
            }
        } else if ([cmd isEqualToString:@"capture"] && args.count >= 2) {
            if ([args[1] isEqualToString:@"start"]) {
                method = @"capture.start";
                params = @{
                    @"interface": (args.count >= 3 ? args[2] : @"bridge100"),
                    @"timeout_sec": (args.count >= 4 ? @(args[3].integerValue) : @60)
                };
            } else if ([args[1] isEqualToString:@"stop"]) {
                method = @"capture.stop";
            } else if ([args[1] isEqualToString:@"status"]) {
                method = @"capture.status";
            }
        } else if ([cmd isEqualToString:@"config"] && args.count >= 2) {
            if ([args[1] isEqualToString:@"get"]) {
                method = @"config.get";
            } else if ([args[1] isEqualToString:@"set"] && args.count >= 3) {
                NSData *d = [args[2] dataUsingEncoding:NSUTF8StringEncoding];
                id parsed = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
                if (![parsed isKindOfClass:[NSDictionary class]]) {
                    fprintf(stderr, "Invalid JSON object\n");
                    return 2;
                }
                method = @"config.set";
                params = parsed;
            }
        } else if ([cmd isEqualToString:@"rpc"] && args.count >= 2) {
            method = args[1];
            if (args.count >= 3) {
                NSData *d = [args[2] dataUsingEncoding:NSUTF8StringEncoding];
                id parsed = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
                if ([parsed isKindOfClass:[NSDictionary class]]) params = parsed;
            }
        }

        if (!method) {
            AGPrintUsage();
            return 1;
        }

        NSError *err = nil;
        NSDictionary *resp = AGRpcCall(method, params, &err);
        if (!resp) {
            fprintf(stderr, "Error: %s\n", err.localizedDescription.UTF8String ?: "RPC failed");
            return 1;
        }

        if (jsonOut || [cmd isEqualToString:@"rpc"] || [cmd isEqualToString:@"config"]) {
            AGPrintJson(resp[@"error"] ? resp : resp[@"result"]);
            return resp[@"error"] ? 1 : 0;
        }

        if (resp[@"error"]) {
            fprintf(stderr, "RPC error %ld: %s\n", (long)[resp[@"error"][@"code"] integerValue], [resp[@"error"][@"message"] UTF8String]);
            return 1;
        }

        NSDictionary *res = resp[@"result"];
        if ([cmd isEqualToString:@"ping"]) {
            printf("pong (airgated %s, platform=%s, pid=%ld, uptime=%lds)\n",
                   [res[@"version"] UTF8String], [res[@"platform"] UTF8String],
                   (long)[res[@"pid"] integerValue], (long)[res[@"uptime_sec"] integerValue]);
        } else if ([cmd isEqualToString:@"status"]) {
            printf("enabled:          %s\n", [res[@"enabled"] boolValue] ? "true" : "false");
            printf("hotspot_active:   %s\n", [res[@"hotspot_active"] boolValue] ? "true" : "false");
            printf("ap_active:        %s\n", [res[@"ap_active"] boolValue] ? "true" : "false");
            printf("bridge:           %s (%s)\n", [res[@"bridge_interface"] UTF8String], [res[@"bridge_ipv4"] UTF8String]);
            printf("uplink_mode:      %s\n", [res[@"uplink_mode"] UTF8String]);
            printf("resolved_uplink:  %s\n", [res[@"resolved_uplink"] length] ? [res[@"resolved_uplink"] UTF8String] : "(native)");
            printf("clients_count:    %ld\n", (long)[res[@"clients_count"] integerValue]);
            printf("pf_rules:         blocked=%ld redirect=%ld (available=%s)\n",
                   (long)[res[@"blocked_count"] integerValue],
                   (long)[res[@"redirect_count"] integerValue],
                   [res[@"pf_available"] boolValue] ? "true" : "false");
            printf("capture_active:   %s\n", [res[@"capture_active"] boolValue] ? "true" : "false");
            NSDictionary *t = res[@"traffic"];
            if ([t[@"enabled"] boolValue]) {
                printf("hotspot_speed:    ↓ %s/s  ↑ %s/s  (session ↓ %s  ↑ %s)\n",
                       [AGFormatBytes([t[@"client_down_bps"] unsignedLongLongValue]) UTF8String],
                       [AGFormatBytes([t[@"client_up_bps"] unsignedLongLongValue]) UTF8String],
                       [AGFormatBytes([t[@"session_down_bytes"] unsignedLongLongValue]) UTF8String],
                       [AGFormatBytes([t[@"session_up_bytes"] unsignedLongLongValue]) UTF8String]);
            }
        } else if ([cmd isEqualToString:@"interfaces"]) {
            printf("%-10s %-9s %-5s %-16s %s\n", "NAME", "KIND", "STATE", "IPV4", "IPV6");
            for (NSDictionary *i in res[@"interfaces"]) {
                if (![i[@"up"] boolValue]) continue;
                printf("%-10s %-9s %-5s %-16s %s\n",
                       [i[@"name"] UTF8String],
                       [i[@"kind"] UTF8String],
                       [i[@"running"] boolValue] ? "UP" : "DOWN",
                       [i[@"ipv4"] length] ? [i[@"ipv4"] UTF8String] : "-",
                       [i[@"ipv6"] length] ? [i[@"ipv6"] UTF8String] : "-");
            }
        } else if ([cmd isEqualToString:@"clients"]) {
            NSArray *clients = res[@"clients"];
            if (clients.count == 0) {
                printf("No active clients on bridge100\n");
            } else {
                printf("%-15s %-18s %-16s %-8s %-20s %s\n", "IP", "MAC", "HOSTNAME", "STATE", "SPEED (↓/↑)", "TOTAL (↓/↑)");
                for (NSDictionary *c in clients) {
                    NSString *spd = [NSString stringWithFormat:@"%@/s / %@/s",
                                     AGFormatBytes([c[@"rx_bps"] unsignedLongLongValue]),
                                     AGFormatBytes([c[@"tx_bps"] unsignedLongLongValue])];
                    NSString *tot = [NSString stringWithFormat:@"%@ / %@",
                                     AGFormatBytes([c[@"rx_bytes"] unsignedLongLongValue]),
                                     AGFormatBytes([c[@"tx_bytes"] unsignedLongLongValue])];
                    printf("%-15s %-18s %-16s %-8s %-20s %s\n",
                           [c[@"ip"] UTF8String],
                           [c[@"mac"] UTF8String],
                           [c[@"hostname"] length] ? [c[@"hostname"] UTF8String] : "-",
                           [c[@"blocked"] boolValue] ? "BLOCKED" : "OK",
                           spd.UTF8String,
                           tot.UTF8String);
                }
            }
        } else {
            AGPrintJson(res);
        }
        return 0;
    }
}
