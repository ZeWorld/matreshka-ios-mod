#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "MZOverlay.h"
#import "MZMacro.h"
#import "MZTouch.h"
#import "MZLog.h"

static IMP gOrigSendEvent = NULL;

static void MZSendEventHook(UIApplication *app, SEL cmd, UIEvent *event)
{
    @try {
        [[MZMacroEngine shared] handleEvent:event];
    } @catch (NSException *e) {
    }
    ((void (*)(id, SEL, UIEvent *))gOrigSendEvent)(app, cmd, event);
}

static void MZTryInstall(NSInteger attempt)
{
    @try {
        if (MZOverlayInstall() != nil) {
            MZLog(@"matreshka-mod готов: движок тапов %@", [MZTouchEngine isAvailable] ? @"OK" : @"НЕДОСТУПЕН");
            return;
        }
    } @catch (NSException *e) {
        MZLog(@"ошибка установки оверлея: %@", e.reason);
    }
    if (attempt < 240) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            MZTryInstall(attempt + 1);
        });
    }
}

__attribute__((constructor)) static void MZEntryPoint(void)
{
    MZInstallCrashHandlers();
    dispatch_async(dispatch_get_main_queue(), ^{
        Method m = class_getInstanceMethod(UIApplication.class, @selector(sendEvent:));
        if (m && !gOrigSendEvent) {
            gOrigSendEvent = method_setImplementation(m, (IMP)MZSendEventHook);
        }
        MZLog(@"dylib загружен; %@", [MZTouchEngine diagnostics]);
        MZCrashReportOnLaunch();
        MZTryInstall(0);
    });
}