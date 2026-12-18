#import "MZLog.h"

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
