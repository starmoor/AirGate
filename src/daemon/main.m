#import <Foundation/Foundation.h>
#import <signal.h>
#import "AGConfig.h"
#import "AGLog.h"
#import "AGPaths.h"
#import "AGRpcServer.h"

static AGRpcServer *gServer = nil;

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        AGLogInit(@"daemon");
        AGLog(@"airgated %s starting (pid=%d, uid=%d)", AG_VERSION, getpid(), getuid());

        // Ensure default config exists on first boot
        if (![[NSFileManager defaultManager] fileExistsAtPath:AGConfigPath()]) {
            AGConfigSave(AGConfigDefault(), nil);
        }

        gServer = [[AGRpcServer alloc] init];
        NSError *err = nil;
        if (![gServer startAtPath:AGSocketPath() error:&err]) {
            AGLog(@"Failed to start RPC server: %@", err);
            return 1;
        }

        signal(SIGTERM, SIG_IGN);
        signal(SIGINT, SIG_IGN);
        dispatch_source_t termSrc = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(termSrc, ^{
            AGLog(@"airgated received SIGTERM, shutting down");
            [gServer stop];
            exit(0);
        });
        dispatch_resume(termSrc);

        dispatch_main();
    }
    return 0;
}
