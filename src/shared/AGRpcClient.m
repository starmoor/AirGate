#import "AGRpcClient.h"
#import "AGPaths.h"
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

    int rcvSec = 3;
    if ([method isEqualToString:@"network.egress"] ||
        [method isEqualToString:@"network.ping"] ||
        [method isEqualToString:@"network.traceroute"] ||
        [method isEqualToString:@"network.probe_all"] ||
        [method isEqualToString:@"wifi.scan"] ||
        [method isEqualToString:@"cellular.radio"]) {
        rcvSec = 30;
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
            *error = [NSError errorWithDomain:@"AirGateRPC" code:1 userInfo:@{ NSLocalizedDescriptionKey: @"Empty response from airgated" }];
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
