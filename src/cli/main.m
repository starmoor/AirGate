#import <Foundation/Foundation.h>
#import <signal.h>
#import <sys/socket.h>
#import <sys/un.h>
#import <unistd.h>
#import "AGPaths.h"
#import "AGRpcClient.h"

static void AGPrintUsage(void) {
    printf("Usage: airgatectl [--json] [-br|--brief] <object> <action> [args...]\n\n"
           "Objects (iproute2 style):\n"
           "  link       list | show <if> | up <if> | down <if> | mtu <if> <val> | mac <if> <addr|random|restore> [--persist]\n"
           "  route      list | get <dst_ip> | static list | static add <dst> [via <gw>] [dev <if>] | static del <dst>\n"
           "  arp        list [if] | static list | static add <ip> <mac> [if] | static del <ip>\n"
           "  dhcp       client <if> [info|renew|auto|static <ip> <mask> [gw]] | static list | static add <mac> <ip> [name] | static del <mac|ip>\n"
           "  dns        show | flush\n"
           "  dns-hijack set <server> [port] | clear\n"
           "  dns-snoop  start [if] [sec] | stop | status | logs [limit]\n"
           "  tls-snoop  start [if] [sec] | stop | status | logs [limit] | clear\n"
           "  mdns       on | off | status | browse [types] [--timeout ms]\n"
           "  local-dns  on | off | status | domain <d> | upstream <ip> | add <host> <ip> | del <host>\n"
           "  ipv6-gw    on | off | status | upstream <auto|if>\n"
           "  subnet-router on | off | status | inbound <auto|utunX> | targets <t1,t2> | masquerade <on|off> | exclude-utun <utunX|clear>\n"
           "  natpmp     on | off | status | clear | external <auto|if>\n"
           "  upnp       on | off | status | clear | external <auto|if> | port <n>\n"
           "  lan        scan [if] [timeout_ms] | ports <host> [ports] [timeout_ms]\n"
           "  usb-wan    on | off | status | mode <nat|bridge> | auto-hotspot <on|off>\n"
           "  power      status | mode <system|custom> | threshold <pct> | pause-heavy <on|off> | disable-hotspot <on|off>\n"
           "  neigh      list [if]\n"
           "  ndp        list [if]\n"
           "  bridge     show | add <if> | del <if>\n"
           "  tuning     show | set <key> <val> | reset\n"
           "  wifi       radio | scan | keepalive [status|off|hotspot|always]\n"
           "  cellular   radio\n"
           "  egress     [if]\n"
           "  ping       [host] [count] [if]   (no args = daemon health check)\n"
           "  traceroute <host> [max_hops] [if]\n"
           "  wol        <mac> [if] [broadcast] [port]\n"
           "  probe      <if> [host] [port] | --all [host] [port]\n"
           "  states     [--iface <if>] [--proto <tcp|udp>] [--ip <ip>] [--nat] [--limit N]\n"
           "  hotspot    on | off | info | password [new] | band <2.4ghz|5ghz> | max-hosts <N> | auto-off <sec>\n"
           "  failover   on | off | status\n"
           "  client     list | block <ip> | unblock <ip> | rename <mac> [alias]\n"
           "  redirect   set <host> <port> [ports] [ip] | clear\n"
           "  forward    set <in_if> <port> <target_ip> <target_port> [proto] | clear\n"
           "  capture    start [if] [sec] | stop | status | files | delete <path> | stream [if] [--timeout N] [--snaplen N]\n"
           "  config     get | set <json>\n"
           "  watch      subscribe to live JSON-RPC event stream\n"
           "  reset      restore AirGate defaults & release system controls\n"
           "  rpc        <method> [params_json]\n\n"
           "  topology   [--mermaid]  show smart live network topology\n"
           "Shortcuts:\n"
           "  ping | status | topology | enable | disable | uplink <mode> [if]\n"
           "  telemetry <on|off|status> | interfaces | clients | block <ip> | unblock <ip>\n"
           "  about | version | --version | -v\n");
}

static int AGWatchEvents(BOOL jsonOut) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) {
        perror("socket");
        return 1;
    }
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strlcpy(addr.sun_path, AGSocketPath().UTF8String, sizeof(addr.sun_path));
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        perror("connect");
        close(fd);
        return 1;
    }
    const char *req = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"events.subscribe\",\"params\":{}}\n";
    if (write(fd, req, strlen(req)) <= 0) {
        close(fd);
        return 1;
    }
    FILE *fp = fdopen(fd, "r");
    if (!fp) {
        close(fd);
        return 1;
    }
    setvbuf(stdout, NULL, _IOLBF, 0);
    char line[8192];
    while (fgets(line, sizeof(line), fp) != NULL) {
        if (jsonOut) {
            fputs(line, stdout);
            continue;
        }
        NSData *d = [NSData dataWithBytes:line length:strlen(line)];
        NSDictionary *obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
        if ([obj[@"result"][@"subscribed"] boolValue]) {
            printf("Subscribed to airgated events. Press Ctrl+C to stop.\n");
            continue;
        }
        if ([obj[@"method"] isEqualToString:@"event"]) {
            NSDictionary *p = obj[@"params"];
            NSData *dd = [NSJSONSerialization dataWithJSONObject:(p[@"data"] ?: @{}) options:0 error:nil];
            NSString *ds = dd ? [[NSString alloc] initWithData:dd encoding:NSUTF8StringEncoding] : @"{}";
            printf("[%lld] %-20s %s\n", [p[@"ts"] longLongValue], [p[@"type"] UTF8String] ?: "event", ds.UTF8String);
        }
    }
    fclose(fp);
    return 0;
}

static BOOL AGWriteStdoutAll(const void *buf, size_t len) {
    const uint8_t *p = (const uint8_t *)buf;
    size_t rem = len;
    while (rem > 0) {
        ssize_t w = write(STDOUT_FILENO, p, rem);
        if (w < 0) {
            if (errno == EINTR) continue;
            return NO;
        }
        if (w == 0) return NO;
        p += w;
        rem -= (size_t)w;
    }
    return YES;
}

static int AGStreamCapture(NSString *iface, NSUInteger timeoutSec, uint32_t snaplen) {
    signal(SIGPIPE, SIG_IGN);

    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) {
        perror("socket");
        return 1;
    }
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strlcpy(addr.sun_path, AGSocketPath().UTF8String, sizeof(addr.sun_path));
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        perror("connect");
        close(fd);
        return 1;
    }

    NSDictionary *req = @{
        @"jsonrpc": @"2.0",
        @"id": @1,
        @"method": @"capture.stream",
        @"params": @{
            @"interface": iface ?: @"bridge100",
            @"timeout_sec": @(timeoutSec),
            @"snaplen": @(snaplen)
        }
    };
    NSData *reqData = [NSJSONSerialization dataWithJSONObject:req options:0 error:nil];
    if (!reqData) {
        close(fd);
        return 1;
    }
    NSMutableData *line = [reqData mutableCopy];
    [line appendBytes:"\n" length:1];
    if (write(fd, line.bytes, line.length) <= 0) {
        perror("write");
        close(fd);
        return 1;
    }

    NSMutableData *hdrBuf = [NSMutableData data];
    uint8_t chunk[16384];
    ssize_t n = 0;
    NSUInteger nlIndex = NSNotFound;
    while ((n = read(fd, chunk, sizeof(chunk))) > 0) {
        NSUInteger prevLen = hdrBuf.length;
        [hdrBuf appendBytes:chunk length:(NSUInteger)n];
        const uint8_t *nl = memchr(chunk, '\n', (size_t)n);
        if (nl != NULL) {
            nlIndex = prevLen + (NSUInteger)(nl - chunk);
            break;
        }
        if (hdrBuf.length > 65536) break;
    }

    if (nlIndex == NSNotFound) {
        fprintf(stderr, "Error: invalid handshake from airgated\n");
        close(fd);
        return 1;
    }

    NSData *jsonLine = [hdrBuf subdataWithRange:NSMakeRange(0, nlIndex)];
    NSDictionary *resp = [NSJSONSerialization JSONObjectWithData:jsonLine options:0 error:nil];
    if (![resp isKindOfClass:[NSDictionary class]]) {
        fprintf(stderr, "Error: malformed handshake JSON from airgated\n");
        close(fd);
        return 1;
    }
    if (resp[@"error"]) {
        fprintf(stderr, "RPC error %ld: %s\n",
                (long)[resp[@"error"][@"code"] integerValue],
                [resp[@"error"][@"message"] UTF8String] ?: "stream error");
        close(fd);
        return 1;
    }

    NSDictionary *meta = resp[@"result"];
    fprintf(stderr, "airgatectl: streaming %s (dlt=%ld, snaplen=%ld)%s\n",
            [meta[@"interface"] UTF8String] ?: iface.UTF8String,
            (long)[meta[@"dlt"] integerValue],
            (long)[meta[@"snaplen"] integerValue],
            timeoutSec > 0 ? [[NSString stringWithFormat:@" for %lus", (unsigned long)timeoutSec] UTF8String] : "");

    NSUInteger remStart = nlIndex + 1;
    if (remStart < hdrBuf.length) {
        const uint8_t *bytes = hdrBuf.bytes;
        if (!AGWriteStdoutAll(bytes + remStart, hdrBuf.length - remStart)) {
            close(fd);
            return 0;
        }
    }

    while ((n = read(fd, chunk, sizeof(chunk))) > 0) {
        if (!AGWriteStdoutAll(chunk, (size_t)n)) {
            break;
        }
    }

    close(fd);
    return 0;
}

static void AGPrintJson(id obj) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:obj options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
    if (d) {
        fwrite(d.bytes, 1, d.length, stdout);
        printf("\n");
    }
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

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        BOOL jsonOut = NO;
        BOOL brief = NO;
        NSMutableArray<NSString *> *args = [NSMutableArray array];
        for (int i = 1; i < argc; i++) {
            NSString *a = [NSString stringWithUTF8String:argv[i]];
            if ([a isEqualToString:@"--json"]) jsonOut = YES;
            else if ([a isEqualToString:@"-br"] || [a isEqualToString:@"--brief"]) brief = YES;
            else [args addObject:a];
        }

        if (args.count == 0) {
            AGPrintUsage();
            return 1;
        }

        NSString *cmd = args[0];
        NSString *sub = (args.count >= 2) ? args[1] : @"";
        NSString *method = nil;
        NSString *viewMode = cmd;
        NSString *filterIf = nil;
        NSDictionary *params = @{};

        if ([cmd isEqualToString:@"about"] || [cmd isEqualToString:@"version"] || [cmd isEqualToString:@"--version"] || [cmd isEqualToString:@"-v"]) {
            printf("AirGate %s\n"
                   "Author: starmoor\n"
                   "License: MIT\n"
                   "GitHub: https://github.com/starmoor/airgate\n", AG_VERSION);
            return 0;
        } else if ([cmd isEqualToString:@"watch"]) {
            return AGWatchEvents(jsonOut);
        } else if ([cmd isEqualToString:@"reset"]) {
            method = @"system.reset";
        } else if ([cmd isEqualToString:@"ping"]) {
            if (args.count == 1) {
                method = @"system.ping";
            } else {
                method = @"network.ping";
                viewMode = @"network.ping";
                NSMutableDictionary *p = [NSMutableDictionary dictionaryWithObject:args[1] forKey:@"host"];
                if (args.count >= 3) p[@"count"] = @(args[2].integerValue);
                if (args.count >= 4) p[@"interface"] = args[3];
                params = p;
            }
        } else if ([cmd isEqualToString:@"traceroute"] || [cmd isEqualToString:@"trace"]) {
            if (args.count >= 2) {
                method = @"network.traceroute";
                viewMode = @"network.traceroute";
                NSMutableDictionary *p = [NSMutableDictionary dictionaryWithObject:args[1] forKey:@"host"];
                if (args.count >= 3) p[@"max_hops"] = @(args[2].integerValue);
                if (args.count >= 4) p[@"interface"] = args[3];
                params = p;
            }
        } else if ([cmd isEqualToString:@"egress"]) {
            method = @"network.egress";
            viewMode = @"network.egress";
            if (args.count >= 2) params = @{ @"interface": args[1] };
        } else if ([cmd isEqualToString:@"cellular"] || [cmd isEqualToString:@"cell"]) {
            method = @"cellular.radio";
            viewMode = @"cellular.radio";
        } else if ([cmd isEqualToString:@"wol"]) {
            if (args.count >= 2) {
                method = @"network.wol";
                viewMode = @"network.wol";
                NSMutableDictionary *p = [NSMutableDictionary dictionaryWithObject:args[1] forKey:@"mac"];
                if (args.count >= 3) p[@"interface"] = args[2];
                if (args.count >= 4) p[@"broadcast"] = args[3];
                if (args.count >= 5) p[@"port"] = @(args[4].integerValue);
                params = p;
            }
        } else if ([cmd isEqualToString:@"status"]) {
            method = @"gateway.status";
        } else if ([cmd isEqualToString:@"topology"] || [cmd isEqualToString:@"topo"]) {
            method = @"network.topology";
            viewMode = ([sub isEqualToString:@"--mermaid"] || [sub isEqualToString:@"mermaid"]) ? @"topology.mermaid" : @"topology";
        } else if ([cmd isEqualToString:@"enable"]) {
            method = @"config.set";
            params = @{ @"enabled": @YES };
        } else if ([cmd isEqualToString:@"disable"]) {
            method = @"config.set";
            params = @{ @"enabled": @NO };
        } else if ([cmd isEqualToString:@"interfaces"]) {
            method = @"network.interfaces";
            viewMode = @"link.list";
        } else if ([cmd isEqualToString:@"link"]) {
            if (args.count == 1 || [sub isEqualToString:@"list"]) {
                method = @"network.interfaces";
                viewMode = @"link.list";
            } else if ([sub isEqualToString:@"show"] && args.count >= 3) {
                method = @"network.interfaces";
                viewMode = @"link.list";
                filterIf = args[2];
            } else if (([sub isEqualToString:@"up"] || [sub isEqualToString:@"down"]) && args.count >= 3) {
                method = @"network.link_set";
                params = @{ @"interface": args[2], @"up": @([sub isEqualToString:@"up"]) };
            } else if ([sub isEqualToString:@"mtu"] && args.count >= 4) {
                method = @"network.set_mtu";
                params = @{ @"interface": args[2], @"mtu": @(args[3].integerValue) };
            } else if ([sub isEqualToString:@"mac"] && args.count >= 4) {
                if ([args[3] isEqualToString:@"restore"]) {
                    method = @"interface.restore_mac";
                    params = @{ @"interface": args[2] };
                } else {
                    BOOL persist = (args.count >= 5 && [args[4] isEqualToString:@"--persist"]);
                    method = @"interface.set_mac";
                    params = @{ @"interface": args[2], @"mac": args[3], @"persist": @(persist) };
                }
            }
        } else if ([cmd isEqualToString:@"mtu"] && args.count >= 3) {
            method = @"network.set_mtu";
            params = @{ @"interface": args[1], @"mtu": @(args[2].integerValue) };
        } else if ([cmd isEqualToString:@"route"]) {
            if (args.count == 1 || [sub isEqualToString:@"list"]) {
                method = @"network.routes";
                viewMode = @"route.list";
            } else if ([sub isEqualToString:@"get"] && args.count >= 3) {
                method = @"network.route_get";
                viewMode = @"route.get";
                params = @{ @"dst": args[2] };
            } else if ([sub isEqualToString:@"static"]) {
                NSString *act = args.count >= 3 ? args[2] : @"list";
                if ([act isEqualToString:@"list"]) {
                    method = @"route.static.list";
                } else if ([act isEqualToString:@"add"] && args.count >= 4) {
                    method = @"route.static.add";
                    NSString *gw = @"";
                    NSString *dev = @"";
                    for (NSUInteger i = 4; i + 1 < args.count; i++) {
                        if ([args[i] isEqualToString:@"via"]) { gw = args[++i]; }
                        else if ([args[i] isEqualToString:@"dev"]) { dev = args[++i]; }
                    }
                    params = @{ @"dst": args[3], @"gateway": gw, @"interface": dev };
                } else if (([act isEqualToString:@"del"] || [act isEqualToString:@"delete"]) && args.count >= 4) {
                    method = @"route.static.delete";
                    params = @{ @"dst": args[3] };
                }
            }
        } else if ([cmd isEqualToString:@"dhcp"] && args.count >= 2) {
            if ([sub isEqualToString:@"client"] && args.count >= 3) {
                NSString *iface = args[2];
                NSString *act = args.count >= 4 ? args[3] : @"info";
                if ([act isEqualToString:@"info"]) {
                    method = @"dhcp.client.info";
                    params = @{ @"interface": iface };
                } else if ([act isEqualToString:@"renew"]) {
                    method = @"dhcp.client.renew";
                    params = @{ @"interface": iface };
                } else if ([act isEqualToString:@"auto"]) {
                    method = @"dhcp.client.set_auto";
                    params = @{ @"interface": iface };
                } else if ([act isEqualToString:@"static"] && args.count >= 6) {
                    method = @"dhcp.client.set_static";
                    params = @{
                        @"interface": iface,
                        @"ip": args[4],
                        @"netmask": args[5],
                        @"router": (args.count >= 7 ? args[6] : @"")
                    };
                }
            } else if ([sub isEqualToString:@"static"]) {
                NSString *act = args.count >= 3 ? args[2] : @"list";
                if ([act isEqualToString:@"list"]) {
                    method = @"dhcp.static.list";
                } else if ([act isEqualToString:@"add"] && args.count >= 5) {
                    method = @"dhcp.static.add";
                    params = @{
                        @"mac": args[3],
                        @"ip": args[4],
                        @"name": (args.count >= 6 ? args[5] : @"")
                    };
                } else if (([act isEqualToString:@"del"] || [act isEqualToString:@"delete"]) && args.count >= 4) {
                    method = @"dhcp.static.delete";
                    NSString *target = args[3];
                    params = [target containsString:@":"] ? @{ @"mac": target } : @{ @"ip": target };
                }
            }
        } else if ([cmd isEqualToString:@"dns"]) {
            if (args.count == 1 || [sub isEqualToString:@"show"]) {
                method = @"network.dns";
                viewMode = @"dns.show";
            } else if ([sub isEqualToString:@"flush"]) {
                method = @"network.dns_flush";
            }
        } else if ([cmd isEqualToString:@"dns-hijack"] && args.count >= 2) {
            if ([sub isEqualToString:@"clear"]) {
                method = @"dns_override.clear";
            } else if ([sub isEqualToString:@"set"] && args.count >= 3) {
                method = @"dns_override.set";
                params = @{
                    @"server": args[2],
                    @"port": (args.count >= 4 ? @(args[3].integerValue) : @53)
                };
            }
        } else if ([cmd isEqualToString:@"dns-snoop"] && args.count >= 2) {
            if ([sub isEqualToString:@"start"]) {
                method = @"dns_snoop.start";
                params = @{
                    @"interface": (args.count >= 3 ? args[2] : @"bridge100"),
                    @"timeout_sec": (args.count >= 4 ? @(args[3].integerValue) : @300)
                };
            } else if ([sub isEqualToString:@"stop"]) {
                method = @"dns_snoop.stop";
            } else if ([sub isEqualToString:@"status"]) {
                method = @"dns_snoop.status";
            } else if ([sub isEqualToString:@"logs"]) {
                method = @"dns_snoop.logs";
                viewMode = @"dns_snoop.logs";
                params = @{ @"limit": (args.count >= 3 ? @(args[2].integerValue) : @50) };
            }
        } else if ([cmd isEqualToString:@"failover"] && args.count >= 2) {
            if ([sub isEqualToString:@"status"]) {
                method = @"failover.status";
            } else {
                BOOL on = ([sub isEqualToString:@"on"] || [sub isEqualToString:@"1"] || [sub isEqualToString:@"true"]);
                method = @"config.set";
                params = @{ @"uplink": @{ @"failover_enabled": @(on) } };
            }
        } else if ([cmd isEqualToString:@"tls-snoop"] && args.count >= 2) {
            if ([sub isEqualToString:@"start"]) {
                method = @"tls_snoop.start";
                params = @{
                    @"interface": (args.count >= 3 ? args[2] : @"bridge100"),
                    @"timeout_sec": (args.count >= 4 ? @(args[3].integerValue) : @300)
                };
            } else if ([sub isEqualToString:@"stop"]) {
                method = @"tls_snoop.stop";
            } else if ([sub isEqualToString:@"status"]) {
                method = @"tls_snoop.status";
            } else if ([sub isEqualToString:@"clear"]) {
                method = @"tls_snoop.clear";
            } else if ([sub isEqualToString:@"logs"]) {
                method = @"tls_snoop.logs";
                viewMode = @"tls_snoop.logs";
                if (args.count >= 3) params = @{ @"limit": @(args[2].integerValue) };
            }
        } else if ([cmd isEqualToString:@"mdns"]) {
            if (args.count == 1 || [sub isEqualToString:@"status"]) {
                method = @"mdns.status";
                viewMode = @"mdns.status";
            } else if ([sub isEqualToString:@"browse"] || [sub isEqualToString:@"services"]) {
                method = @"mdns.browse";
                viewMode = @"mdns.browse";
                NSMutableDictionary *p = [NSMutableDictionary dictionary];
                if (args.count >= 3 && ![args[2] hasPrefix:@"--"]) {
                    p[@"types"] = [args[2] componentsSeparatedByString:@","];
                }
                for (NSUInteger i = 2; i < args.count; i++) {
                    if ([args[i] isEqualToString:@"--timeout"] && i + 1 < args.count) {
                        p[@"timeout_ms"] = @(args[++i].integerValue);
                    }
                }
                params = p;
            } else {
                BOOL on = ([sub isEqualToString:@"on"] || [sub isEqualToString:@"1"] || [sub isEqualToString:@"true"]);
                method = @"mdns.set";
                viewMode = @"mdns.status";
                params = @{ @"enabled": @(on) };
            }
        } else if ([cmd isEqualToString:@"power"]) {
            if (args.count == 1 || [sub isEqualToString:@"status"]) {
                method = @"power.status";
                viewMode = @"power.status";
            } else if ([sub isEqualToString:@"mode"] && args.count >= 3) {
                method = @"power.set";
                viewMode = @"power.status";
                params = @{ @"mode": args[2] };
            } else if ([sub isEqualToString:@"threshold"] && args.count >= 3) {
                method = @"power.set";
                viewMode = @"power.status";
                params = @{ @"low_battery_threshold": @(args[2].integerValue) };
            } else if ([sub isEqualToString:@"pause-heavy"] && args.count >= 3) {
                BOOL on = ([args[2] isEqualToString:@"on"] || [args[2] isEqualToString:@"1"] || [args[2] isEqualToString:@"true"]);
                method = @"power.set";
                viewMode = @"power.status";
                params = @{ @"pause_heavy_on_lpm": @(on) };
            } else if ([sub isEqualToString:@"disable-hotspot"] && args.count >= 3) {
                BOOL on = ([args[2] isEqualToString:@"on"] || [args[2] isEqualToString:@"1"] || [args[2] isEqualToString:@"true"]);
                method = @"power.set";
                viewMode = @"power.status";
                params = @{ @"disable_hotspot_on_lpm": @(on) };
            }
        } else if ([cmd isEqualToString:@"neigh"] || [cmd isEqualToString:@"arp"]) {
            if ([sub isEqualToString:@"static"]) {
                NSString *act = args.count >= 3 ? args[2] : @"list";
                if ([act isEqualToString:@"list"]) {
                    method = @"arp.static.list";
                } else if ([act isEqualToString:@"add"] && args.count >= 5) {
                    method = @"arp.static.add";
                    params = @{
                        @"ip": args[3],
                        @"mac": args[4],
                        @"interface": (args.count >= 6 ? args[5] : @"")
                    };
                } else if (([act isEqualToString:@"del"] || [act isEqualToString:@"delete"]) && args.count >= 4) {
                    method = @"arp.static.delete";
                    params = @{ @"ip": args[3] };
                }
            } else {
                method = @"network.neighbors";
                viewMode = @"neigh.list";
                if ([sub isEqualToString:@"list"]) {
                    if (args.count >= 3) params = @{ @"interface": args[2] };
                } else if (sub.length > 0) {
                    params = @{ @"interface": sub };
                }
            }
        } else if ([cmd isEqualToString:@"ndp"]) {
            method = @"network.ndp";
            viewMode = @"ndp.list";
            if ([sub isEqualToString:@"list"]) {
                if (args.count >= 3) params = @{ @"interface": args[2] };
            } else if (sub.length > 0) {
                params = @{ @"interface": sub };
            }
        } else if ([cmd isEqualToString:@"bridge"]) {
            if (args.count == 1 || [sub isEqualToString:@"show"]) {
                method = @"bridge.info";
                viewMode = @"bridge.info";
            } else if (([sub isEqualToString:@"add"] || [sub isEqualToString:@"attach"]) && args.count >= 3) {
                method = @"bridge.attach_usb";
                viewMode = @"bridge.info";
                params = @{ @"interface": args[2], @"attached": @YES };
            } else if (([sub isEqualToString:@"del"] || [sub isEqualToString:@"detach"]) && args.count >= 3) {
                method = @"bridge.attach_usb";
                viewMode = @"bridge.info";
                params = @{ @"interface": args[2], @"attached": @NO };
            }
        } else if ([cmd isEqualToString:@"tuning"] || [cmd isEqualToString:@"gateway"]) {
            if (args.count == 1 || [sub isEqualToString:@"show"]) {
                method = @"gateway.tuning";
                viewMode = @"gateway.tuning";
            } else if ([sub isEqualToString:@"set"] && args.count >= 4) {
                method = @"gateway.set_tuning";
                viewMode = @"gateway.tuning";
                params = @{ args[2]: @(args[3].integerValue) };
            } else if ([sub isEqualToString:@"reset"]) {
                method = @"gateway.set_tuning";
                viewMode = @"gateway.tuning";
                params = @{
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
                method = @"network.probe_all";
                viewMode = @"probe.all";
                params = @{
                    @"host": (args.count >= 3 ? args[2] : @"223.5.5.5"),
                    @"port": (args.count >= 4 ? @(args[3].integerValue) : @443)
                };
            } else {
                method = @"network.probe";
                params = @{
                    @"interface": sub,
                    @"host": (args.count >= 3 ? args[2] : @"223.5.5.5"),
                    @"port": (args.count >= 4 ? @(args[3].integerValue) : @443)
                };
            }
        } else if ([cmd isEqualToString:@"clients"]) {
            method = @"clients.list";
            viewMode = @"clients";
        } else if ([cmd isEqualToString:@"client"]) {
            if (args.count == 1 || [sub isEqualToString:@"list"]) {
                method = @"clients.list";
                viewMode = @"clients";
            } else if ([sub isEqualToString:@"block"] && args.count >= 3) {
                method = @"clients.block";
                params = @{ @"ip": args[2] };
            } else if ([sub isEqualToString:@"unblock"] && args.count >= 3) {
                method = @"clients.unblock";
                params = @{ @"ip": args[2] };
            } else if ([sub isEqualToString:@"rename"] && args.count >= 3) {
                method = @"clients.rename";
                params = @{ @"mac": args[2], @"alias": (args.count >= 4 ? args[3] : @"") };
            }
        } else if ([cmd isEqualToString:@"block"] && args.count >= 2) {
            method = @"clients.block";
            params = @{ @"ip": args[1] };
        } else if ([cmd isEqualToString:@"unblock"] && args.count >= 2) {
            method = @"clients.unblock";
            params = @{ @"ip": args[1] };
        } else if ([cmd isEqualToString:@"uplink"] && args.count >= 2) {
            method = @"config.set";
            params = @{ @"uplink": @{ @"mode": args[1], @"interface": (args.count >= 3 ? args[2] : @"") } };
        } else if ([cmd isEqualToString:@"states"] || [cmd isEqualToString:@"conntrack"]) {
            method = @"pf.states";
            viewMode = @"pf.states";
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
            params = f;
        } else if ([cmd isEqualToString:@"hotspot"] && args.count >= 2) {
            if ([sub isEqualToString:@"on"]) {
                method = @"hotspot.set";
                params = @{ @"enabled": @YES };
            } else if ([sub isEqualToString:@"off"]) {
                method = @"hotspot.set";
                params = @{ @"enabled": @NO };
            } else if ([sub isEqualToString:@"info"]) {
                method = @"hotspot.wireless";
                viewMode = @"hotspot.wireless";
            } else if ([sub isEqualToString:@"password"]) {
                if (args.count >= 3) {
                    method = @"hotspot.set_password";
                    params = @{ @"password": args[2] };
                } else {
                    method = @"hotspot.wireless";
                    viewMode = @"hotspot.password";
                }
            } else if ([sub isEqualToString:@"band"] && args.count >= 3) {
                method = @"hotspot.set_band";
                params = @{ @"band": args[2] };
            } else if ([sub isEqualToString:@"max-hosts"] && args.count >= 3) {
                method = @"config.set";
                params = @{ @"hotspot": @{ @"max_hosts": @(MAX(0, args[2].integerValue)) } };
            } else if ([sub isEqualToString:@"auto-off"] && args.count >= 3) {
                method = @"config.set";
                params = @{ @"hotspot": @{ @"auto_off_idle_sec": @(args[2].integerValue) } };
            }
        } else if ([cmd isEqualToString:@"telemetry"] && args.count >= 2) {
            if ([sub isEqualToString:@"status"]) {
                method = @"telemetry.status";
            } else {
                BOOL on = ([sub isEqualToString:@"on"] || [sub isEqualToString:@"1"] || [sub isEqualToString:@"true"]);
                method = @"config.set";
                params = @{ @"telemetry": @{ @"enabled": @(on) } };
            }
        } else if ([cmd isEqualToString:@"redirect"] && args.count >= 2) {
            if ([sub isEqualToString:@"clear"]) {
                method = @"redirect.clear";
            } else if ([sub isEqualToString:@"set"] && args.count >= 4) {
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
        } else if ([cmd isEqualToString:@"forward"] && args.count >= 2) {
            if ([sub isEqualToString:@"clear"]) {
                method = @"forward.clear";
            } else if ([sub isEqualToString:@"set"] && args.count >= 6) {
                method = @"forward.set";
                NSDictionary *rule = @{
                    @"in_iface": args[2],
                    @"listen_port": @(args[3].integerValue),
                    @"target_ip": args[4],
                    @"target_port": @(args[5].integerValue),
                    @"proto": (args.count >= 7 ? args[6] : @"tcp"),
                    @"enabled": @YES
                };
                params = @{ @"rules": @[rule] };
            }
        } else if ([cmd isEqualToString:@"capture"] && args.count >= 2) {
            if ([sub isEqualToString:@"start"]) {
                method = @"capture.start";
                params = @{
                    @"interface": (args.count >= 3 ? args[2] : @"bridge100"),
                    @"timeout_sec": (args.count >= 4 ? @(args[3].integerValue) : @60)
                };
            } else if ([sub isEqualToString:@"stop"]) {
                method = @"capture.stop";
            } else if ([sub isEqualToString:@"status"]) {
                method = @"capture.status";
            } else if ([sub isEqualToString:@"files"]) {
                method = @"capture.files";
            } else if ([sub isEqualToString:@"delete"] && args.count >= 3) {
                method = @"capture.delete";
                params = @{ @"path": args[2] };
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
                return AGStreamCapture(iface, timeoutSec, snaplen);
            }
        } else if ([cmd isEqualToString:@"wifi"] && args.count >= 2) {
            if ([sub isEqualToString:@"radio"]) {
                method = @"wifi.radio";
                viewMode = @"wifi.radio";
            } else if ([sub isEqualToString:@"scan"]) {
                method = @"wifi.scan";
                viewMode = @"wifi.scan";
            } else if ([sub isEqualToString:@"keepalive"]) {
                if (args.count == 2 || [args[2] isEqualToString:@"status"]) {
                    method = @"wifi.keepalive.status";
                    viewMode = @"wifi.keepalive";
                } else {
                    method = @"wifi.keepalive.set";
                    params = @{ @"mode": args[2] };
                    viewMode = @"wifi.keepalive";
                }
            }
        } else if ([cmd isEqualToString:@"keepalive"]) {
            if (args.count == 1 || [sub isEqualToString:@"status"]) {
                method = @"wifi.keepalive.status";
                viewMode = @"wifi.keepalive";
            } else {
                method = @"wifi.keepalive.set";
                params = @{ @"mode": sub };
                viewMode = @"wifi.keepalive";
            }
        } else if ([cmd isEqualToString:@"subnet-router"] && args.count >= 2) {
            if ([sub isEqualToString:@"status"]) {
                method = @"subnet_router.status";
                viewMode = @"subnet_router";
            } else if ([sub isEqualToString:@"on"] || [sub isEqualToString:@"off"]) {
                method = @"subnet_router.set";
                params = @{ @"enabled": @([sub isEqualToString:@"on"]) };
                viewMode = @"subnet_router";
            } else if ([sub isEqualToString:@"inbound"] && args.count >= 3) {
                method = @"subnet_router.set";
                params = @{ @"inbound_if": args[2] };
                viewMode = @"subnet_router";
            } else if ([sub isEqualToString:@"targets"] && args.count >= 3) {
                NSArray *t = [args[2] componentsSeparatedByString:@","];
                method = @"subnet_router.set";
                params = @{ @"targets": t };
                viewMode = @"subnet_router";
            } else if ([sub isEqualToString:@"masquerade"] && args.count >= 3) {
                method = @"subnet_router.set";
                params = @{ @"masquerade": @([args[2] isEqualToString:@"on"] || [args[2] isEqualToString:@"true"] || [args[2] isEqualToString:@"1"]) };
                viewMode = @"subnet_router";
            } else if ([sub isEqualToString:@"exclude-utun"] && args.count >= 3) {
                method = @"subnet_router.set";
                NSArray *ex = [args[2] isEqualToString:@"clear"] ? @[] : [args[2] componentsSeparatedByString:@","];
                params = @{ @"excluded_utuns": ex };
                viewMode = @"subnet_router";
            }
        } else if ([cmd isEqualToString:@"natpmp"] && args.count >= 2) {
            if ([sub isEqualToString:@"status"]) {
                method = @"natpmp.status";
                viewMode = @"natpmp";
            } else if ([sub isEqualToString:@"on"] || [sub isEqualToString:@"off"]) {
                method = @"natpmp.set";
                params = @{ @"enabled": @([sub isEqualToString:@"on"]) };
                viewMode = @"natpmp";
            } else if ([sub isEqualToString:@"clear"]) {
                method = @"natpmp.clear";
                viewMode = @"natpmp";
            } else if ([sub isEqualToString:@"external"] && args.count >= 3) {
                method = @"natpmp.set";
                params = @{ @"external_if": args[2] };
                viewMode = @"natpmp";
            }
        } else if ([cmd isEqualToString:@"usb-wan"] && args.count >= 2) {
            if ([sub isEqualToString:@"status"]) {
                method = @"usb_wan.status";
                viewMode = @"usb_wan";
            } else if ([sub isEqualToString:@"on"] || [sub isEqualToString:@"off"]) {
                method = @"usb_wan.set";
                params = @{ @"enabled": @([sub isEqualToString:@"on"]) };
                viewMode = @"usb_wan";
            } else if ([sub isEqualToString:@"mode"] && args.count >= 3) {
                method = @"usb_wan.set";
                params = @{ @"mode": args[2] };
                viewMode = @"usb_wan";
            } else if ([sub isEqualToString:@"auto-hotspot"] && args.count >= 3) {
                method = @"usb_wan.set";
                params = @{ @"auto_hotspot": @([args[2] isEqualToString:@"on"] || [args[2] isEqualToString:@"true"] || [args[2] isEqualToString:@"1"]) };
                viewMode = @"usb_wan";
            }
        } else if ([cmd isEqualToString:@"local-dns"]) {
            if (args.count == 1 || [sub isEqualToString:@"status"]) {
                method = @"local_dns.status";
                viewMode = @"local_dns";
            } else if ([sub isEqualToString:@"on"] || [sub isEqualToString:@"off"]) {
                method = @"local_dns.set";
                params = @{ @"enabled": @([sub isEqualToString:@"on"]) };
                viewMode = @"local_dns";
            } else if ([sub isEqualToString:@"domain"] && args.count >= 3) {
                method = @"local_dns.set";
                params = @{ @"domain": args[2] };
                viewMode = @"local_dns";
            } else if ([sub isEqualToString:@"upstream"] && args.count >= 3) {
                method = @"local_dns.set";
                params = @{ @"upstream": args[2] };
                viewMode = @"local_dns";
            } else if ([sub isEqualToString:@"add"] && args.count >= 4) {
                method = @"local_dns.host_set";
                params = @{ @"host": args[2], @"ip": args[3] };
                viewMode = @"local_dns";
            } else if (([sub isEqualToString:@"del"] || [sub isEqualToString:@"rm"]) && args.count >= 3) {
                method = @"local_dns.host_delete";
                params = @{ @"host": args[2] };
                viewMode = @"local_dns";
            }
        } else if ([cmd isEqualToString:@"ipv6-gw"]) {
            if (args.count == 1 || [sub isEqualToString:@"status"]) {
                method = @"ipv6_gateway.status";
                viewMode = @"ipv6_gw";
            } else if ([sub isEqualToString:@"on"] || [sub isEqualToString:@"off"]) {
                method = @"ipv6_gateway.set";
                params = @{ @"enabled": @([sub isEqualToString:@"on"]) };
                viewMode = @"ipv6_gw";
            } else if ([sub isEqualToString:@"upstream"] && args.count >= 3) {
                method = @"ipv6_gateway.set";
                params = @{ @"upstream_if": args[2] };
                viewMode = @"ipv6_gw";
            }
        } else if ([cmd isEqualToString:@"upnp"]) {
            if (args.count == 1 || [sub isEqualToString:@"status"]) {
                method = @"upnp.status";
                viewMode = @"upnp";
            } else if ([sub isEqualToString:@"on"] || [sub isEqualToString:@"off"]) {
                method = @"upnp.set";
                params = @{ @"enabled": @([sub isEqualToString:@"on"]) };
                viewMode = @"upnp";
            } else if ([sub isEqualToString:@"clear"]) {
                method = @"upnp.clear";
                viewMode = @"upnp";
            } else if ([sub isEqualToString:@"external"] && args.count >= 3) {
                method = @"upnp.set";
                params = @{ @"external_if": args[2] };
                viewMode = @"upnp";
            } else if ([sub isEqualToString:@"port"] && args.count >= 3) {
                method = @"upnp.set";
                params = @{ @"http_port": @([args[2] integerValue]) };
                viewMode = @"upnp";
            }
        } else if ([cmd isEqualToString:@"lan"]) {
            if (args.count == 1 || [sub isEqualToString:@"scan"]) {
                method = @"lan.scan";
                NSMutableDictionary *p = [NSMutableDictionary dictionary];
                if (args.count >= 3) p[@"interface"] = args[2];
                if (args.count >= 4) p[@"timeout_ms"] = @([args[3] integerValue]);
                params = p;
                viewMode = @"lan.scan";
            } else if ([sub isEqualToString:@"ports"] && args.count >= 3) {
                method = @"lan.ports";
                NSMutableDictionary *p = [NSMutableDictionary dictionaryWithObject:args[2] forKey:@"host"];
                if (args.count >= 4) p[@"ports"] = args[3];
                if (args.count >= 5) p[@"timeout_ms"] = @([args[4] integerValue]);
                params = p;
                viewMode = @"lan.ports";
            }
        } else if ([cmd isEqualToString:@"portscan"] && args.count >= 2) {
            method = @"lan.ports";
            NSMutableDictionary *p = [NSMutableDictionary dictionaryWithObject:sub forKey:@"host"];
            if (args.count >= 3) p[@"ports"] = args[2];
            if (args.count >= 4) p[@"timeout_ms"] = @([args[3] integerValue]);
            params = p;
            viewMode = @"lan.ports";
        } else if ([cmd isEqualToString:@"config"] && args.count >= 2) {
            if ([sub isEqualToString:@"get"]) {
                method = @"config.get";
            } else if ([sub isEqualToString:@"set"] && args.count >= 3) {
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
            method = sub;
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
        if ([viewMode isEqualToString:@"ping"]) {
            printf("pong (airgated %s, platform=%s, pid=%ld, uptime=%lds)\n",
                   [res[@"version"] UTF8String], [res[@"platform"] UTF8String],
                   (long)[res[@"pid"] integerValue], (long)[res[@"uptime_sec"] integerValue]);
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
                   [res[@"uplink_mode"] UTF8String],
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
                printf("Route lookup failed: %s\n", [res[@"error"] UTF8String]);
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
                printf("ping error: %s\n", [res[@"error"] UTF8String]);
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
                printf("traceroute error: %s\n", [res[@"error"] UTF8String]);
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
                printf("wol error: %s\n", [res[@"error"] UTF8String] ?: "failed");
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
                   [res[@"band"] UTF8String],
                   [res[@"security"] UTF8String]);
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
        return 0;
    }
}
