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

/// Returns NO (without sending anything) if the runtime cannot accept synthesized touches.
static BOOL MZDispatchTouches(NSArray<UITouch *> *touches)
{
    UIApplication *app = UIApplication.sharedApplication;
    if (!app || ![app respondsToSelector:@selector(_touchesEvent)]) return NO;
    UIEvent *event = [app _touchesEvent];
    if (!event) return NO;
    // _clearTouches / _addTouch live on the private UITouchesEvent subclass, not on UIEvent itself.
    if (![event respondsToSelector:NSSelectorFromString(@"_clearTouches")]) return NO;
    if (![event respondsToSelector:NSSelectorFromString(@"_addTouch:forDelayedDelivery:")]) return NO;
    [event _clearTouches];
    if ([event respondsToSelector:@selector(_setHIDEvent:)]) {
        MZIOHIDEventRef he = MZCreateHIDEventForTouches(touches);
        if (he) {
            [event _setHIDEvent:he];
            CFRelease((CFTypeRef)he);
        }
    }
    for (UITouch *t in touches) [event _addTouch:t forDelayedDelivery:NO];
    [app sendEvent:event];
    return YES;
}

static UITouch *MZCreateTouchAtPoint(UIWindow *window, CGPoint point)
{
    if (!window) return nil;
    if (![UITouch instancesRespondToSelector:@selector(_setLocationInWindow:resetPrevious:)]) return nil;
    UITouch *touch = [[UITouch alloc] init];
    [touch setWindow:window];
    if ([touch respondsToSelector:@selector(setTapCount:)]) [touch setTapCount:1];
    [touch _setLocationInWindow:point resetPrevious:YES];
    UIView *hit = [window hitTest:point withEvent:nil];
    [touch setView:hit];
    [touch setPhase:UITouchPhaseBegan];
    if ([touch respondsToSelector:@selector(_setIsFirstTouchForView:)]) {
        [touch _setIsFirstTouchForView:YES];
    } else if ([touch respondsToSelector:@selector(_setIsTapToClick:)]) {
        [touch _setIsTapToClick:YES];
    }
    if ([touch respondsToSelector:@selector(setIsTap:)]) [touch setIsTap:NO];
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
    UIApplication *app = UIApplication.sharedApplication;
    if (!app || ![app respondsToSelector:@selector(_touchesEvent)]) return NO;
    UIEvent *ev = [app _touchesEvent];
    if (!ev) return NO;
    if (![ev respondsToSelector:NSSelectorFromString(@"_clearTouches")]) return NO;
    if (![ev respondsToSelector:NSSelectorFromString(@"_addTouch:forDelayedDelivery:")]) return NO;
    if (![UITouch instancesRespondToSelector:@selector(_setLocationInWindow:resetPrevious:)]) return NO;
    if (![UITouch instancesRespondToSelector:@selector(_setHidEvent:)]) return NO;
    return YES;
}

+ (NSString *)diagnostics
{
    MZResolveSymbols();
    UIApplication *app = UIApplication.sharedApplication;
    UIEvent *ev = nil;
    @try {
        if (app && [app respondsToSelector:@selector(_touchesEvent)]) ev = [app _touchesEvent];
    } @catch (NSException *e) {
    }
    return [NSString stringWithFormat:@"IOKit=%d evClass=%@ clearTouches=%d addTouch=%d eventHID=%d setLocation=%d setHid=%d setPhase=%d",
            gSymbolsOK ? 1 : 0,
            ev ? NSStringFromClass(ev.class) : @"nil",
            (ev && [ev respondsToSelector:NSSelectorFromString(@"_clearTouches")]) ? 1 : 0,
            (ev && [ev respondsToSelector:NSSelectorFromString(@"_addTouch:forDelayedDelivery:")]) ? 1 : 0,
            (ev && [ev respondsToSelector:@selector(_setHIDEvent:)]) ? 1 : 0,
            [UITouch instancesRespondToSelector:@selector(_setLocationInWindow:resetPrevious:)] ? 1 : 0,
            [UITouch instancesRespondToSelector:@selector(_setHidEvent:)] ? 1 : 0,
            [UITouch instancesRespondToSelector:@selector(setPhase:)] ? 1 : 0];
}

static void MZAppendMethodsOfClass(Class cls, NSString *filter, NSMutableString *out)
{
    if (!cls) return;
    unsigned int n = 0;
    Method *list = class_copyMethodList(cls, &n);
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (unsigned int i = 0; list && i < n; i++) {
        NSString *nm = NSStringFromSelector(method_getName(list[i]));
        if (filter.length == 0 || [nm rangeOfString:filter options:NSCaseInsensitiveSearch].location != NSNotFound) {
            [names addObject:nm];
        }
    }
    if (list) free(list);
    [names sortUsingSelector:@selector(compare:)];
    [out appendFormat:@"== %@ (%u, '%@'): %@\n", NSStringFromClass(cls), n, filter,
     [names componentsJoinedByString:@", "]];
}

+ (NSString *)selectorDump
{
    NSMutableString *out = [NSMutableString string];
    UIApplication *app = UIApplication.sharedApplication;
    UIEvent *ev = nil;
    @try {
        if (app && [app respondsToSelector:@selector(_touchesEvent)]) ev = [app _touchesEvent];
    } @catch (NSException *e) {
    }
    MZAppendMethodsOfClass(ev ? [ev class] : nil, @"", out);
    MZAppendMethodsOfClass(NSClassFromString(@"UITouchesEvent"), @"", out);
    MZAppendMethodsOfClass([UIEvent class], @"ouch", out);
    MZAppendMethodsOfClass([UITouch class], @"", out);
    MZAppendMethodsOfClass([UIApplication class], @"ouch", out);
    MZAppendMethodsOfClass([UIApplication class], @"hid", out);
    return out;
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
        @try {
            if (![self isAvailable]) {
                MZLog(@"touch: движок недоступен (%@)", [self diagnostics]);
                if (completion) completion();
                return;
            }
            UIWindow *window = [self gameWindow];
            if (!window) {
                MZLog(@"touch: игровое окно не найдено");
                if (completion) completion();
                return;
            }
            UITouch *touch = MZCreateTouchAtPoint(window, point);
            if (!touch) {
                MZLog(@"touch: не удалось создать UITouch");
                if (completion) completion();
                return;
            }
            if (!MZDispatchTouches(@[touch])) {
                MZLog(@"touch: sendEvent недоступен");
                if (completion) completion();
                return;
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.045 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                @try {
                    [touch setTimestamp:NSProcessInfo.processInfo.systemUptime];
                    if ([touch respondsToSelector:@selector(_setLocationInWindow:resetPrevious:)]) {
                        [touch _setLocationInWindow:point resetPrevious:NO];
                    }
                    [touch setPhase:UITouchPhaseEnded];
                    MZAttachHIDEvent(touch);
                    if (!MZDispatchTouches(@[touch])) MZLog(@"touch: sendEvent (up) недоступен");
                } @catch (NSException *e) {
                    MZLog(@"touch up exception: %@", e.reason);
                }
                if (completion) completion();
            });
        } @catch (NSException *e) {
            MZLog(@"touch down exception: %@", e.reason);
            if (completion) completion();
        }
    });
}

@end
