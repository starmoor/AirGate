#import <Foundation/Foundation.h>
#import <sys/socket.h>
#import <sys/un.h>
#import <unistd.h>
#import "AGPaths.h"

static NSDictionary *AGRpcCall(NSString *method, NSDictionary *params, NSError **error) {
    NSString *sockPath = AGSocketPath();
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        return nil;
    }

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strlcpy(addr.sun_path, sockPath.UTF8String, sizeof(addr.sun_path));

    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        int e = errno;
        close(fd);
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                         code:e
                                     userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Cannot connect to airgated (%@): %s", sockPath, strerror(e)] }];
        }
        return nil;
    }

    NSDictionary *req = @{
        @"jsonrpc": @"2.0",
        @"id": @1,
        @"method": method,
        @"params": params ?: @{}
    };
    NSData *reqData = [NSJSONSerialization dataWithJSONObject:req options:0 error:error];
    if (!reqData) {
        close(fd);
        return nil;
    }

    NSMutableData *line = [reqData mutableCopy];
    [line appendBytes:"\n" length:1];
    (void)write(fd, line.bytes, line.length);

    NSMutableData *respBuf = [NSMutableData data];
    char chunk[4096];
    ssize_t n = 0;
    while ((n = read(fd, chunk, sizeof(chunk))) > 0) {
        [respBuf appendBytes:chunk length:(NSUInteger)n];
        if (memchr(chunk, '\n', (size_t)n) != NULL) break;
    }
    close(fd);

    if (respBuf.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"AirGateCLI" code:1 userInfo:@{ NSLocalizedDescriptionKey: @"Empty response from airgated" }];
        }
        return nil;
    }
    return [NSJSONSerialization JSONObjectWithData:respBuf options:0 error:error];
}

static void AGPrintUsage(void) {
    printf("Usage: airgatectl [--json] <command> [args...]\n"
           "Commands:\n"
           "  ping                              Check airgated health\n"
           "  status                            Show gateway status\n"
           "  interfaces                        List network interfaces\n"
           "  clients                           List downstream bridge clients\n"
           "  enable | disable                  Enable or disable AirGate\n"
           "  uplink <mode> [ifname]            Set uplink mode: native|wifi|vpn|usb|auto|interface\n"
           "  config get                        Show full config\n"
           "  config set <json>                 Merge JSON config patch\n"
           "  rpc <method> [params_json]        Raw JSON-RPC 2.0 call\n");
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
            if ([a isEqualToString:@"--json"]) {
                jsonOut = YES;
            } else {
                [args addObject:a];
            }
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
        } else if ([cmd isEqualToString:@"clients"]) {
            method = @"clients.list";
        } else if ([cmd isEqualToString:@"enable"]) {
            method = @"config.set";
            params = @{ @"enabled": @YES };
        } else if ([cmd isEqualToString:@"disable"]) {
            method = @"config.set";
            params = @{ @"enabled": @NO };
        } else if ([cmd isEqualToString:@"uplink"] && args.count >= 2) {
            method = @"config.set";
            NSString *mode = args[1];
            NSString *ifname = (args.count >= 3) ? args[2] : @"";
            params = @{ @"uplink": @{ @"mode": mode, @"interface": ifname } };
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
                printf("%-16s %-18s %s\n", "IP", "MAC", "IFACE");
                for (NSDictionary *c in clients) {
                    printf("%-16s %-18s %s\n", [c[@"ip"] UTF8String], [c[@"mac"] UTF8String], [c[@"interface"] UTF8String]);
                }
            }
        } else {
            AGPrintJson(res);
        }
        return 0;
    }
}
