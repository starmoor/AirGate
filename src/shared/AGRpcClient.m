#import "AGRpcClient.h"
#import "AGPaths.h"
#import <errno.h>
#import <string.h>
#import <sys/socket.h>
#import <sys/un.h>
#import <unistd.h>

NSDictionary *AGRpcCall(NSString *method, NSDictionary *params, NSError **error) {
    NSString *sockPath = AGSocketPath();
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        return nil;
    }

    int nosigpipe = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, sizeof(nosigpipe));

    int rcvSec = 3;
    if ([method isEqualToString:@"network.egress"] ||
        [method isEqualToString:@"network.ping"] ||
        [method isEqualToString:@"network.traceroute"] ||
        [method isEqualToString:@"network.probe_all"] ||
        [method isEqualToString:@"wifi.scan"] ||
        [method isEqualToString:@"cellular.radio"] ||
        [method isEqualToString:@"mdns.browse"] ||
        [method isEqualToString:@"lan.scan"] ||
        [method isEqualToString:@"lan.ports"]) {
        rcvSec = 30;
    } else if ([method isEqualToString:@"hotspot.set_band"] ||
               [method isEqualToString:@"hotspot.set_enabled"] ||
               [method isEqualToString:@"hotspot.set_password"] ||
               [method isEqualToString:@"config.set"] ||
               [method isEqualToString:@"system.reset"]) {
        rcvSec = 15;
    }
    struct timeval rcvTv = { .tv_sec = rcvSec, .tv_usec = 0 };
    struct timeval sndTv = { .tv_sec = 3, .tv_usec = 0 };
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &rcvTv, sizeof(rcvTv));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &sndTv, sizeof(sndTv));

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

    const uint8_t *bytes = (const uint8_t *)line.bytes;
    size_t remaining = (size_t)line.length;
    while (remaining > 0) {
        ssize_t w = write(fd, bytes, remaining);
        if (w < 0) {
            if (errno == EINTR) continue;
            int e = errno;
            close(fd);
            if (error) {
                *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                             code:e
                                         userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Failed to send RPC '%@': %s", method, strerror(e)] }];
            }
            return nil;
        }
        bytes += w;
        remaining -= (size_t)w;
    }

    NSMutableData *respBuf = [NSMutableData data];
    char chunk[4096];
    int readErr = 0;
    for (;;) {
        ssize_t n = read(fd, chunk, sizeof(chunk));
        if (n > 0) {
            [respBuf appendBytes:chunk length:(NSUInteger)n];
            if (memchr(chunk, '\n', (size_t)n) != NULL) break;
        } else if (n == 0) {
            break;
        } else {
            if (errno == EINTR) continue;
            readErr = errno;
            break;
        }
    }
    close(fd);

    if (respBuf.length == 0) {
        if (error) {
            if (readErr != 0) {
                NSString *desc = (readErr == EAGAIN || readErr == EWOULDBLOCK)
                    ? [NSString stringWithFormat:@"Timed out waiting for airgated response to '%@' (%ds)", method, rcvSec]
                    : [NSString stringWithFormat:@"Failed to read airgated response to '%@': %s", method, strerror(readErr)];
                *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                             code:readErr
                                         userInfo:@{ NSLocalizedDescriptionKey: desc }];
            } else {
                *error = [NSError errorWithDomain:@"AirGateRPC"
                                             code:1
                                         userInfo:@{ NSLocalizedDescriptionKey: @"Empty response from airgated (EOF)" }];
            }
        }
        return nil;
    }
    return [NSJSONSerialization JSONObjectWithData:respBuf options:0 error:error];
}

NSString *AGFormatBytes(uint64_t bytes) {
    if (bytes < 1024) return [NSString stringWithFormat:@"%llu B", bytes];
    if (bytes < 1024ULL * 1024) return [NSString stringWithFormat:@"%.1f KB", bytes / 1024.0];
    if (bytes < 1024ULL * 1024 * 1024) return [NSString stringWithFormat:@"%.2f MB", bytes / (1024.0 * 1024.0)];
    return [NSString stringWithFormat:@"%.2f GB", bytes / (1024.0 * 1024.0 * 1024.0)];
}
