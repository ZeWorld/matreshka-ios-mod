#import "MZTouch.h"
#import "MZLog.h"
#import "MZOverlay.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <mach/mach_time.h>
#import <mach/mach.h>
#import <math.h>

typedef struct {
    uint32_t hi;
    uint32_t lo;
} MZAbsoluteTime;

typedef void *MZIOHIDEventRef;

typedef MZIOHIDEventRef (*MZCreateDigitizerEventFn)(CFAllocatorRef, MZAbsoluteTime, uint32_t, uint32_t,
                                                    uint32_t, uint32_t, uint32_t, double, double, double,
                                                    double, double, Boolean, Boolean, uint32_t);
typedef MZIOHIDEventRef (*MZCreateFingerEventFn)(CFAllocatorRef, MZAbsoluteTime, uint32_t, uint32_t,
                                                 uint32_t, double, double, double, double, double, double,
                                                 double, double, double, double, Boolean, Boolean, uint32_t);
typedef void (*MZAppendEventFn)(MZIOHIDEventRef, MZIOHIDEventRef);
typedef void (*MZSetIntFn)(MZIOHIDEventRef, uint32_t, int);

static MZCreateDigitizerEventFn gCreateDigitizer = NULL;
static MZCreateFingerEventFn gCreateFinger = NULL;
static MZAppendEventFn gAppendEvent = NULL;
static MZSetIntFn gSetIntValue = NULL;
static BOOL gSymbolsResolved = NO;
static BOOL gSymbolsOK = NO;

static const uint32_t kMZEventTypeDigitizer = 11;
static const uint32_t kMZFieldIsDisplayIntegrated = (11u << 16) | 25u;

static void MZResolveSymbols(void)
{
    if (gSymbolsResolved) return;
    gSymbolsResolved = YES;
    void *handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW | RTLD_LOCAL);
    if (!handle) handle = RTLD_DEFAULT;
    gCreateDigitizer = (MZCreateDigitizerEventFn)dlsym(handle, "IOHIDEventCreateDigitizerEvent");
    gCreateFinger = (MZCreateFingerEventFn)dlsym(handle, "IOHIDEventCreateDigitizerFingerEventWithQuality");
    gAppendEvent = (MZAppendEventFn)dlsym(handle, "IOHIDEventAppendEvent");
    gSetIntValue = (MZSetIntFn)dlsym(handle, "IOHIDEventSetIntegerValue");
    gSymbolsOK = (gCreateDigitizer && gCreateFinger && gAppendEvent && gSetIntValue);
}

#pragma mark - Private UIKit declarations

@interface UITouch (MZPrivate)
- (void)setWindow:(UIWindow *)window;
- (void)setView:(UIView *)view;
- (void)setTapCount:(NSUInteger)tapCount;
- (void)setIsTap:(BOOL)isTap;
- (void)setPhase:(UITouchPhase)touchPhase;
- (void)setTimestamp:(NSTimeInterval)timestamp;
- (void)setGestureView:(UIView *)view;
- (void)_setLocationInWindow:(CGPoint)location resetPrevious:(BOOL)resetPrevious;
- (void)_setIsFirstTouchForView:(BOOL)firstTouchForView;
- (void)_setIsTapToClick:(BOOL)tapToClick;
- (void)_setHidEvent:(MZIOHIDEventRef)event;
@end

@interface UIApplication (MZPrivate)
- (UIEvent *)_touchesEvent;
@end

@interface UIEvent (MZPrivate)
- (void)_clearTouches;
- (void)_addTouch:(UITouch *)touch forDelayedDelivery:(BOOL)delayed;
- (void)_setHIDEvent:(MZIOHIDEventRef)event;
@end

#pragma mark - HID event synthesis

static MZAbsoluteTime MZNowAbsoluteTime(void)
{
    uint64_t t = mach_absolute_time();
    MZAbsoluteTime a;
    a.hi = (uint32_t)(t >> 32);
    a.lo = (uint32_t)t;
    return a;
}

static MZIOHIDEventRef MZCreateHIDEventForTouches(NSArray<UITouch *> *touches)
{
    if (!gSymbolsOK || touches.count == 0) return NULL;
    MZAbsoluteTime ts = MZNowAbsoluteTime();
    MZIOHIDEventRef hand = gCreateDigitizer(kCFAllocatorDefault, ts, 3 /* hand */, 0, 0,
                                            2 /* touch */, 0, 0.0, 0.0, 0.0, 0.0, 0.0,
                                            false, true, 0);
    if (!hand) return NULL;
    gSetIntValue(hand, kMZFieldIsDisplayIntegrated, 1);
    for (NSUInteger i = 0; i < touches.count; i++) {
        UITouch *touch = touches[i];
        NSInteger phase = (NSInteger)touch.phase;
        uint32_t eventMask = (phase == UITouchPhaseMoved) ? 4u : (1u | 2u); // position | (range|touch)
        double touching = (phase == UITouchPhaseEnded) ? 0.0 : 1.0;
        CGPoint loc = [touch locationInView:touch.window];
        MZIOHIDEventRef finger = gCreateFinger(kCFAllocatorDefault, ts, (uint32_t)i + 1u, 2u, eventMask,
                                               loc.x, loc.y, 0.0, 0.0, 0.0, 5.0, 5.0, 1.0, 1.0, 1.0,
                                               (Boolean)(touching != 0.0), (Boolean)(touching != 0.0), 0);
        if (!finger) continue;
        gSetIntValue(finger, kMZFieldIsDisplayIntegrated, 1);
        gAppendEvent(hand, finger);
        CFRelease((CFTypeRef)finger);
    }
    return hand;
}

static void MZAttachHIDEvent(UITouch *touch)
{
    if (![touch respondsToSelector:@selector(_setHidEvent:)]) return;
    MZIOHIDEventRef he = MZCreateHIDEventForTouches(@[touch]);
    if (!he) return;
    [touch _setHidEvent:he];
    CFRelease((CFTypeRef)he);
}

static void MZDispatchTouches(NSArray<UITouch *> *touches)
{
    UIApplication *app = UIApplication.sharedApplication;
    if (![app respondsToSelector:@selector(_touchesEvent)]) return;
    UIEvent *event = [app _touchesEvent];
    if ([event respondsToSelector:@selector(_clearTouches)]) [event _clearTouches];
    if ([event respondsToSelector:@selector(_setHIDEvent:)]) {
        MZIOHIDEventRef he = MZCreateHIDEventForTouches(touches);
        if (he) {
            [event _setHIDEvent:he];
            CFRelease((CFTypeRef)he);
        }
    }
    if ([event respondsToSelector:@selector(_addTouch:forDelayedDelivery:)]) {
        for (UITouch *t in touches) [event _addTouch:t forDelayedDelivery:NO];
    }
    [app sendEvent:event];
}

static UITouch *MZCreateTouchAtPoint(UIWindow *window, CGPoint point)
{
    if (!window) return nil;
    if (![UITouch instancesRespondToSelector:@selector(_setLocationInWindow:resetPrevious:)]) return nil;
    UITouch *touch = [[UITouch alloc] init];
    [touch setWindow:window];
    [touch setTapCount:1];
    [touch _setLocationInWindow:point resetPrevious:YES];
    UIView *hit = [window hitTest:point withEvent:nil];
    [touch setView:hit];
    [touch setPhase:UITouchPhaseBegan];
    if ([touch respondsToSelector:@selector(_setIsFirstTouchForView:)]) {
        [touch _setIsFirstTouchForView:YES];
    } else if ([touch respondsToSelector:@selector(_setIsTapToClick:)]) {
        [touch _setIsTapToClick:YES];
    }
    [touch setIsTap:NO];
    [touch setTimestamp:NSProcessInfo.processInfo.systemUptime];
    if ([touch respondsToSelector:@selector(setGestureView:)]) [touch setGestureView:hit];
    MZAttachHIDEvent(touch);
    return touch;
}

@implementation MZTouchEngine

+ (void)load
{
    MZResolveSymbols();
}

+ (BOOL)isAvailable
{
    MZResolveSymbols();
    if (!gSymbolsOK) return NO;
    if (![UIApplication instancesRespondToSelector:@selector(_touchesEvent)]) return NO;
    if (![UIEvent instancesRespondToSelector:@selector(_clearTouches)]) return NO;
    if (![UIEvent instancesRespondToSelector:@selector(_addTouch:forDelayedDelivery:)]) return NO;
    if (![UIEvent instancesRespondToSelector:@selector(_setHIDEvent:)]) return NO;
    if (![UITouch instancesRespondToSelector:@selector(_setLocationInWindow:resetPrevious:)]) return NO;
    if (![UITouch instancesRespondToSelector:@selector(_setHidEvent:)]) return NO;
    return YES;
}

+ (NSString *)diagnostics
{
    MZResolveSymbols();
    return [NSString stringWithFormat:@"IOKit=%d touchesEvent=%d clearTouches=%d addTouch=%d eventHID=%d setLocation=%d setHid=%d",
            gSymbolsOK ? 1 : 0,
            [UIApplication instancesRespondToSelector:@selector(_touchesEvent)] ? 1 : 0,
            [UIEvent instancesRespondToSelector:@selector(_clearTouches)] ? 1 : 0,
            [UIEvent instancesRespondToSelector:@selector(_addTouch:forDelayedDelivery:)] ? 1 : 0,
            [UIEvent instancesRespondToSelector:@selector(_setHIDEvent:)] ? 1 : 0,
            [UITouch instancesRespondToSelector:@selector(_setLocationInWindow:resetPrevious:)] ? 1 : 0,
            [UITouch instancesRespondToSelector:@selector(_setHidEvent:)] ? 1 : 0];
}

+ (UIWindow *)gameWindow
{
    UIApplication *app = UIApplication.sharedApplication;
    UIWindow *overlay = MZOverlayWindowIfCreated();
    UIWindow *best = nil;
    CGFloat bestArea = 0.0;
    for (UIWindow *w in app.windows) {
        if (w == overlay || w.hidden) continue;
        if ([NSStringFromClass(w.rootViewController.class) isEqualToString:@"MZOverlayController"]) continue;
        CGFloat area = w.bounds.size.width * w.bounds.size.height;
        if (area > bestArea) {
            bestArea = area;
            best = w;
        }
    }
    if (best) return best;
    UIWindow *key = app.keyWindow;
    if (key && key != overlay) return key;
    return nil;
}

+ (void)tapAt:(CGPoint)point completion:(void (^)(void))completion
{
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = [self gameWindow];
        if (!window) {
            MZLog(@"touch: игровое окно не найдено");
            if (completion) completion();
            return;
        }
        UITouch *touch = MZCreateTouchAtPoint(window, point);
        if (!touch) {
            MZLog(@"touch: нет приватного API UITouch");
            if (completion) completion();
            return;
        }
        MZDispatchTouches(@[touch]);

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.045 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [touch setTimestamp:NSProcessInfo.processInfo.systemUptime];
            if ([touch respondsToSelector:@selector(_setLocationInWindow:resetPrevious:)]) {
                [touch _setLocationInWindow:point resetPrevious:NO];
            }
            [touch setPhase:UITouchPhaseEnded];
            MZAttachHIDEvent(touch);
            MZDispatchTouches(@[touch]);
            if (completion) completion();
        });
    });
}

@end
