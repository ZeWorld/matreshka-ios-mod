#import <Foundation/Foundation.h>

extern NSString *const MZLogDidChangeNotification;

void MZLogMessage(NSString *msg);
void MZInstallCrashHandlers(void);
void MZCrashReportOnLaunch(void);
NSString *MZLogRecentText(void);

#define MZLog(fmt, ...) MZLogMessage([NSString stringWithFormat:fmt, ##__VA_ARGS__])
