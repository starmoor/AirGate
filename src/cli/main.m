#import <Foundation/Foundation.h>
#import <errno.h>
#import <signal.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <sys/socket.h>
#import <sys/un.h>
#import <unistd.h>
#import "AGCliCommands.h"
#import "AGCliFormatters.h"
#import "AGPaths.h"
#import "AGRpcClient.h"

static NSString *AGUsageString(void) {
    return @"Usage: airgatectl [--json] [-br|--brief] [-h|--help] [-v|--version] [--] <object> <action> [args...]\n"
           @"       (Trailing --json is also accepted except on hotspot password, client rename, rpc, and config set)\n\n"
           @"Objects (iproute2 style):\n"
           @"  link       list | show <if> | up <if> | down <if> | mtu <if> <val> | mac <if> <addr|random|restore> [--persist]\n"
           @"  route      list | get <dst_ip> | static list | static add <dst> [via <gw>] [dev <if>] | static del <dst>\n"
           @"  arp        list [if] | static list | static add <ip> <mac> [if] | static del <ip>\n"
           @"  dhcp       client <if> [info|renew|auto|static <ip> <mask> [gw]] | static list | static add <mac> <ip> [name] | static del <mac|ip>\n"
           @"  dns        show | flush\n"
           @"  dns-hijack set <server> [port] | clear\n"
           @"  dns-snoop  start [if] [sec] | stop | status | logs [limit]\n"
           @"  tls-snoop  start [if] [sec] | stop | status | logs [limit] | clear\n"
           @"  mdns       on | off | status | browse [types] [--timeout ms]\n"
           @"  local-dns  on | off | status | domain <d> | upstream <ip> | add <host> <ip> | del <host>\n"
           @"  ipv6-gw    on | off | status | upstream <auto|if>\n"
           @"  subnet-router on | off | status | inbound <auto|utunX> | targets <t1,t2> | masquerade <on|off> | exclude-utun <utunX|clear>\n"
           @"  natpmp     on | off | status | clear | external <auto|if>\n"
           @"  upnp       on | off | status | clear | external <auto|if> | port <n>\n"
           @"  lan        scan [if] [timeout_ms] | ports <host> [ports] [timeout_ms]\n"
           @"  usb-wan    on | off | status | mode <nat|bridge> | auto-hotspot <on|off>\n"
           @"  power      status | mode <system|custom> | threshold <pct> | pause-heavy <on|off> | disable-hotspot <on|off>\n"
           @"  neigh      list [if]\n"
           @"  ndp        list [if]\n"
           @"  bridge     show | add <if> | del <if>\n"
           @"  tuning     show | set <key> <val> | reset   (alias: gateway)\n"
           @"  wifi       radio | scan | keepalive [status|off|hotspot|always]\n"
           @"  cellular   radio                            (alias: cell)\n"
           @"  egress     [if]\n"
           @"  ping       [host] [count] [if]              (no args = daemon health check)\n"
           @"  traceroute <host> [max_hops] [if]           (alias: trace)\n"
           @"  wol        <mac> [if] [broadcast] [port]\n"
           @"  probe      <if> [host] [port] | --all [host] [port]\n"
           @"  states     [--iface <if>] [--proto <tcp|udp>] [--ip <ip>] [--nat] [--limit N]  (alias: conntrack)\n"
           @"  hotspot    on | off | info | password [new] | band <2.4ghz|5ghz|auto> | max-hosts <N> | auto-off <sec>\n"
           @"  failover   on | off | status\n"
           @"  client     list | block <ip> | unblock <ip> | rename <mac> [alias]\n"
           @"  redirect   set <host> <port> [ports] [ip] | clear\n"
           @"  forward    set <in_if> <port> <target_ip> <target_port> [proto] | clear\n"
           @"  capture    start [if] [sec] | stop | status | files | delete <path> | stream [if] [--timeout N] [--snaplen N]\n"
           @"  config     get | set <json>\n"
           @"  topology   [--mermaid]                      (alias: topo)\n"
           @"  watch      subscribe to live JSON-RPC event stream\n"
           @"  methods    list all available daemon JSON-RPC methods\n"
           @"  reset      restore AirGate defaults & release system controls\n"
           @"  rpc        <method> [params_json]\n\n"
           @"Shortcuts & aliases:\n"
           @"  ping | status | topology (topo) | enable | disable | uplink <mode> [if]\n"
           @"  mtu <if> <val> | gateway | conntrack | keepalive [status|off|hotspot|always]\n"
           @"  portscan <host> [ports] [timeout_ms] | trace | cell\n"
           @"  telemetry <on|off|status> | interfaces | clients | block <ip> | unblock <ip>\n"
           @"  help | --help | -h | about | version | --version | -v\n\n"
           @"Exit codes:\n"
           @"  0  OK   1  RPC/operation error   2  Usage/argument error   3  Daemon unreachable\n";
}

static int AGFail(BOOL jsonOut, int exitCode, NSString *code, NSString *message) {
    NSString *safeCode = code.length ? code : @"error";
    NSString *safeMsg = message.length ? message : @"Unknown error";
    if (jsonOut) {
        AGPrintJson(@{
            @"ok": @NO,
            @"error": @{
                @"code": safeCode,
                @"message": safeMsg
            }
        });
    } else {
        fprintf(stderr, "Error: %s\n", safeMsg.UTF8String);
    }
    return exitCode;
}

static BOOL AGWriteAllFD(int fd, const void *buf, size_t len, int *errnoOut) {
    const uint8_t *p = (const uint8_t *)buf;
    size_t rem = len;
    while (rem > 0) {
        ssize_t w = write(fd, p, rem);
        if (w < 0) {
            if (errno == EINTR) continue;
            if (errnoOut) *errnoOut = errno;
            return NO;
        }
        if (w == 0) {
            if (errnoOut) *errnoOut = EPIPE;
            return NO;
        }
        p += w;
        rem -= (size_t)w;
    }
    return YES;
}

static int AGConnectDaemon(int *errnoOut) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) {
        if (errnoOut) *errnoOut = errno;
        return -1;
    }
    int nosigpipe = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, sizeof(nosigpipe));

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strlcpy(addr.sun_path, AGSocketPath().UTF8String, sizeof(addr.sun_path));

    while (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        if (errno == EINTR) continue;
        int e = errno;
        close(fd);
        if (errnoOut) *errnoOut = e;
        return -1;
    }
    return fd;
}

static int AGWatchEvents(BOOL jsonOut) {
    int errNo = 0;
    int fd = AGConnectDaemon(&errNo);
    if (fd < 0) {
        NSString *msg = [NSString stringWithFormat:@"Cannot connect to airgated (%@): %s", AGSocketPath(), strerror(errNo)];
        return AGFail(jsonOut, 3, @"daemon_unreachable", msg);
    }

    const char *req = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"events.subscribe\",\"params\":{}}\n";
    if (!AGWriteAllFD(fd, req, strlen(req), &errNo)) {
        close(fd);
        NSString *msg = [NSString stringWithFormat:@"Failed to subscribe to airgated events: %s", strerror(errNo)];
        return AGFail(jsonOut, 3, @"transport_error", msg);
    }

    FILE *fp = fdopen(fd, "r");
    if (!fp) {
        int e = errno;
        close(fd);
        return AGFail(jsonOut, 3, @"transport_error", [NSString stringWithFormat:@"fdopen failed: %s", strerror(e)]);
    }

    setvbuf(stdout, NULL, _IOLBF, 0);
    char *line = NULL;
    size_t cap = 0;
    for (;;) {
        ssize_t n = getline(&line, &cap, fp);
        if (n < 0) {
            if (ferror(fp) && errno == EINTR) {
                clearerr(fp);
                continue;
            }
            break;
        }
        if (jsonOut) {
            fwrite(line, 1, (size_t)n, stdout);
            continue;
        }
        NSData *d = [NSData dataWithBytes:line length:(NSUInteger)n];
        NSDictionary *obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
        if (![obj isKindOfClass:[NSDictionary class]]) continue;
        if ([obj[@"result"] isKindOfClass:[NSDictionary class]] && [obj[@"result"][@"subscribed"] boolValue]) {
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
    free(line);
    fclose(fp);
    return 0;
}

static int AGStreamCapture(NSString *iface, NSUInteger timeoutSec, uint32_t snaplen, BOOL jsonOut) {
    signal(SIGPIPE, SIG_IGN);

    int errNo = 0;
    int fd = AGConnectDaemon(&errNo);
    if (fd < 0) {
        NSString *msg = [NSString stringWithFormat:@"Cannot connect to airgated (%@): %s", AGSocketPath(), strerror(errNo)];
        return AGFail(jsonOut, 3, @"daemon_unreachable", msg);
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
        return AGFail(jsonOut, 1, @"internal_error", @"Failed to encode capture.stream request");
    }
    NSMutableData *line = [reqData mutableCopy];
    [line appendBytes:"\n" length:1];
    if (!AGWriteAllFD(fd, line.bytes, line.length, &errNo)) {
        close(fd);
        NSString *msg = [NSString stringWithFormat:@"Failed to send capture.stream request: %s", strerror(errNo)];
        return AGFail(jsonOut, 3, @"transport_error", msg);
    }

    NSMutableData *hdrBuf = [NSMutableData data];
    uint8_t chunk[16384];
    NSUInteger nlIndex = NSNotFound;
    for (;;) {
        ssize_t n = read(fd, chunk, sizeof(chunk));
        if (n < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (n == 0) break;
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
        close(fd);
        return AGFail(jsonOut, 3, @"transport_error", @"Invalid handshake from airgated");
    }

    NSData *jsonLine = [hdrBuf subdataWithRange:NSMakeRange(0, nlIndex)];
    NSDictionary *resp = [NSJSONSerialization JSONObjectWithData:jsonLine options:0 error:nil];
    if (![resp isKindOfClass:[NSDictionary class]]) {
        close(fd);
        return AGFail(jsonOut, 3, @"transport_error", @"Malformed handshake JSON from airgated");
    }
    if (resp[@"error"]) {
        NSDictionary *e = resp[@"error"];
        NSString *code = e[@"code"] ? [NSString stringWithFormat:@"%@", e[@"code"]] : @"rpc_error";
        NSString *msg = [e[@"message"] isKindOfClass:[NSString class]] ? e[@"message"] : @"stream error";
        close(fd);
        return AGFail(jsonOut, 1, code, msg);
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
        if (!AGWriteAllFD(STDOUT_FILENO, bytes + remStart, hdrBuf.length - remStart, NULL)) {
            close(fd);
            return 0;
        }
    }

    for (;;) {
        ssize_t n = read(fd, chunk, sizeof(chunk));
        if (n < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (n == 0) break;
        if (!AGWriteAllFD(STDOUT_FILENO, chunk, (size_t)n, NULL)) {
            break;
        }
    }

    close(fd);
    return 0;
}

static int AGPrintHelp(BOOL jsonOut) {
    if (jsonOut) {
        AGPrintJson(@{
            @"ok": @YES,
            @"version": @AG_VERSION,
            @"usage": AGUsageString()
        });
    } else {
        printf("%s", AGUsageString().UTF8String);
    }
    return 0;
}

static int AGPrintVersion(BOOL jsonOut) {
    if (jsonOut) {
        AGPrintJson(@{
            @"name": @"AirGate",
            @"version": @AG_VERSION,
            @"author": @"starmoor",
            @"license": @"MIT",
            @"github": @"https://github.com/starmoor/airgate"
        });
    } else {
        printf("AirGate %s\n"
               "Author: starmoor\n"
               "License: MIT\n"
               "GitHub: https://github.com/starmoor/airgate\n", AG_VERSION);
    }
    return 0;
}

static BOOL AGIsFreeformValueCommand(NSArray<NSString *> *args) {
    if (args.count < 2) return NO;
    NSString *cmd = args[0];
    NSString *sub = args[1];
    if ([cmd isEqualToString:@"rpc"]) return YES;
    if ([cmd isEqualToString:@"config"] && [sub isEqualToString:@"set"]) return YES;
    if ([cmd isEqualToString:@"hotspot"] && [sub isEqualToString:@"password"]) return YES;
    if ([cmd isEqualToString:@"client"] && [sub isEqualToString:@"rename"]) return YES;
    return NO;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        BOOL jsonOut = NO;
        BOOL brief = NO;
        BOOL showHelp = NO;
        BOOL showVersion = NO;
        BOOL sawDoubleDash = NO;

        int i = 1;
        for (; i < argc; i++) {
            NSString *a = [NSString stringWithUTF8String:argv[i]];
            if ([a isEqualToString:@"--"]) {
                sawDoubleDash = YES;
                i++;
                break;
            } else if ([a isEqualToString:@"--json"]) {
                jsonOut = YES;
            } else if ([a isEqualToString:@"-br"] || [a isEqualToString:@"--brief"]) {
                brief = YES;
            } else if ([a isEqualToString:@"-h"] || [a isEqualToString:@"--help"]) {
                showHelp = YES;
            } else if ([a isEqualToString:@"-v"] || [a isEqualToString:@"--version"]) {
                showVersion = YES;
            } else if ([a hasPrefix:@"-"]) {
                return AGFail(jsonOut, 2, @"usage", [NSString stringWithFormat:@"Unknown global option '%@'. Run 'airgatectl --help' for usage.", a]);
            } else {
                break;
            }
        }

        NSMutableArray<NSString *> *args = [NSMutableArray array];
        for (; i < argc; i++) {
            [args addObject:[NSString stringWithUTF8String:argv[i]]];
        }

        // Convenience: allow trailing --json unless '--' was used or the command takes a free-form value.
        if (!sawDoubleDash && args.count >= 2 && [args.lastObject isEqualToString:@"--json"] && !AGIsFreeformValueCommand(args)) {
            jsonOut = YES;
            [args removeLastObject];
        }

        if (showHelp) return AGPrintHelp(jsonOut);
        if (showVersion) return AGPrintVersion(jsonOut);

        if (args.count == 0) {
            if (jsonOut) {
                return AGFail(YES, 2, @"usage", @"Missing command. Run 'airgatectl --help' for usage.");
            }
            printf("%s", AGUsageString().UTF8String);
            return 2;
        }

        AGCliCommandSpec *spec = AGParseCliCommand(args);
        switch (spec.action) {
            case AGCliActionHelp:
                return AGPrintHelp(jsonOut);
            case AGCliActionVersion:
                return AGPrintVersion(jsonOut);
            case AGCliActionError:
                return AGFail(jsonOut, spec.exitCode ?: 2, spec.errorCode, spec.errorMessage);
            case AGCliActionWatch:
                return AGWatchEvents(jsonOut);
            case AGCliActionCaptureStream:
                return AGStreamCapture(spec.streamIface, spec.streamTimeoutSec, spec.streamSnaplen, jsonOut);
            case AGCliActionRpc:
                break;
        }

        NSError *err = nil;
        NSDictionary *resp = AGRpcCall(spec.method, spec.params, &err);
        if (!resp) {
            return AGFail(jsonOut || spec.forceJson, 3, @"daemon_unreachable", err.localizedDescription ?: @"RPC transport failed");
        }

        if (resp[@"error"]) {
            NSDictionary *e = resp[@"error"];
            NSString *code = e[@"code"] ? [NSString stringWithFormat:@"%@", e[@"code"]] : @"rpc_error";
            NSString *msg = [e[@"message"] isKindOfClass:[NSString class]] ? e[@"message"] : @"RPC error";
            return AGFail(jsonOut || spec.forceJson, 1, code, msg);
        }

        id result = resp[@"result"];
        if (jsonOut || spec.forceJson) {
            AGPrintJson(result ?: @{});
            return AGResultSucceeded(spec.viewMode, result) ? 0 : 1;
        }

        return AGFormatResult(spec.viewMode, result, brief, spec.filterIf) ? 0 : 1;
    }
}
