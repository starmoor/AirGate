#import "AGLog.h"
#import "AGPaths.h"
#import <os/lock.h>
#import <stdio.h>
#import <sys/stat.h>
#import <time.h>

static os_unfair_lock gLogLock = OS_UNFAIR_LOCK_INIT;
static NSString *gLogPath = nil;
static const off_t kAGMaxLogBytes = 256 * 1024;

void AGLogInit(NSString *component) {
    NSString *path = AGLogPath(component);
    os_unfair_lock_lock(&gLogLock);
    gLogPath = path;
    os_unfair_lock_unlock(&gLogLock);
}

void AGLog(NSString *fmt, ...) {
    os_unfair_lock_lock(&gLogLock);
    NSString *logPath = gLogPath;
    os_unfair_lock_unlock(&gLogLock);
    if (!logPath) return;

    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);

    time_t now = time(NULL);
    struct tm tm_now;
    localtime_r(&now, &tm_now);

    os_unfair_lock_lock(&gLogLock);
    const char *path = logPath.UTF8String;
    struct stat st;
    if (stat(path, &st) == 0 && st.st_size > kAGMaxLogBytes) {
        NSString *rotated = [logPath stringByAppendingString:@".1"];
        rename(path, rotated.UTF8String);
    }

    FILE *fp = fopen(path, "ae");
    if (fp) {
        fprintf(fp, "[%04d-%02d-%02d %02d:%02d:%02d] %s\n",
                tm_now.tm_year + 1900, tm_now.tm_mon + 1, tm_now.tm_mday,
                tm_now.tm_hour, tm_now.tm_min, tm_now.tm_sec,
                msg.UTF8String);
        fclose(fp);
    }
    os_unfair_lock_unlock(&gLogLock);
}
