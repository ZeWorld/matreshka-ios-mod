#import "MZLog.h"
#import <fcntl.h>
#import <unistd.h>
#import <signal.h>
#import <string.h>
#import <stdio.h>

NSString *const MZLogDidChangeNotification = @"MZLogDidChangeNotification";

static NSMutableArray<NSString *> *gLines = nil;
static NSLock *gLock = nil;
static const NSUInteger kMZLogMaxLines = 200;

static void MZLogEnsure(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gLines = [NSMutableArray array];
        gLock = [NSLock new];
    });
}

void MZLogMessage(NSString *msg)
{
    MZLogEnsure();
    if (!msg) msg = @"";
    time_t t = time(NULL);
    struct tm tmv;
    localtime_r(&t, &tmv);
    char clock[16];
    strftime(clock, sizeof(clock), "%H:%M:%S", &tmv);
    NSString *line = [NSString stringWithFormat:@"[%s] %@", clock, msg];
    NSLog(@"[MatreshkaMod] %@", msg);
    [gLock lock];
    [gLines addObject:line];
    while (gLines.count > kMZLogMaxLines) [gLines removeObjectAtIndex:0];
    [gLock unlock];
    if ([NSThread isMainThread]) {
        [[NSNotificationCenter defaultCenter] postNotificationName:MZLogDidChangeNotification object:nil];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter] postNotificationName:MZLogDidChangeNotification object:nil];
        });
    }
}

NSString *MZLogRecentText(void)
{
    MZLogEnsure();
    [gLock lock];
    NSString *text = [gLines componentsJoinedByString:@"\n"];
    [gLock unlock];
    return text.length ? text : @"(пусто)";
}

#pragma mark - Crash report (кеш последнего падения)

static char gMZCrashPath[1024] = {0};

static NSString *MZCrashPathString(void)
{
    return [NSTemporaryDirectory() stringByAppendingPathComponent:@"mz_crash.txt"];
}

static void MZSignalHandler(int sig)
{
    int fd = open(gMZCrashPath, O_WRONLY | O_CREAT | O_APPEND, 0600);
    if (fd >= 0) {
        char buf[64];
        int n = snprintf(buf, sizeof(buf), "SIGNAL %d\n", sig);
        if (n > 0) write(fd, buf, (size_t)n);
        close(fd);
    }
    signal(sig, SIG_DFL);
    raise(sig);
}

static void MZUncaughtExceptionHandler(NSException *exception)
{
    NSMutableString *s = [NSMutableString string];
    [s appendFormat:@"EXCEPTION %@: %@\n", exception.name, exception.reason];
    for (NSString *line in exception.callStackSymbols) [s appendFormat:@"%@\n", line];
    [s writeToFile:MZCrashPathString() atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

void MZInstallCrashHandlers(void)
{
    const char *p = [MZCrashPathString() fileSystemRepresentation];
    strncpy(gMZCrashPath, p, sizeof(gMZCrashPath) - 1);
    NSSetUncaughtExceptionHandler(&MZUncaughtExceptionHandler);
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = MZSignalHandler;
    sigemptyset(&sa.sa_mask);
    int sigs[] = {SIGSEGV, SIGBUS, SIGABRT, SIGILL, SIGFPE, SIGTRAP};
    for (size_t i = 0; i < sizeof(sigs) / sizeof(sigs[0]); i++) sigaction(sigs[i], &sa, NULL);
}

void MZCrashReportOnLaunch(void)
{
    NSString *path = MZCrashPathString();
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    if (text.length == 0) return;
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (line.length) MZLog(@"КРАШ: %@", line);
    }
}
