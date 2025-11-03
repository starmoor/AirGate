#import "AGLog.h"
#import "AGPaths.h"
#import <stdio.h>
#import <sys/stat.h>
#import <time.h>

static NSString *gLogPath = nil;
static const off_t kAGMaxLogBytes = 256 * 1024;

void AGLogInit(NSString *component) {
    gLogPath = AGLogPath(component);
}

void AGLog(NSString *fmt, ...) {
    if (!gLogPath) return;

    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);

    const char *path = gLogPath.UTF8String;
    struct stat st;
    if (stat(path, &st) == 0 && st.st_size > kAGMaxLogBytes) {
        truncate(path, 0);
    }

    FILE *fp = fopen(path, "a");
    if (!fp) return;

    time_t now = time(NULL);
    struct tm tm_now;
    localtime_r(&now, &tm_now);
    fprintf(fp, "[%02d:%02d:%02d] %s\n",
            tm_now.tm_hour, tm_now.tm_min, tm_now.tm_sec,
            msg.UTF8String);
    fclose(fp);
}
