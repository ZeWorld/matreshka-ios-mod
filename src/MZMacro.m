#import "MZMacro.h"
#import "MZOverlay.h"
#import "MZTouch.h"
#import "MZLog.h"

NSString *const MZMacroDidChangeNotification = @"MZMacroDidChangeNotification";

static NSString *const kMZPointsKey = @"mz.macro.points";
static NSString *const kMZIntervalKey = @"mz.macro.interval";
static NSString *const kMZLoopKey = @"mz.macro.loop";
static NSString *const kMZJitterKey = @"mz.macro.jitter";
static const NSUInteger kMZMaxPoints = 400;

@implementation MZMacroEngine {
    NSMutableArray<NSDictionary *> *_points;
    NSUInteger _playIndex;
    BOOL _recording;
    BOOL _playing;
}

+ (instancetype)shared
{
    static MZMacroEngine *engine = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        engine = [MZMacroEngine new];
    });
    return engine;
}

- (instancetype)init
{
    self = [super init];
    if (self) {
        _points = [NSMutableArray array];
        NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
        id saved = [ud objectForKey:kMZPointsKey];
        if ([saved isKindOfClass:NSArray.class]) {
            for (id item in (NSArray *)saved) {
                if ([item isKindOfClass:NSDictionary.class] && item[@"x"] && item[@"y"]) {
                    [_points addObject:item];
                }
            }
        }
        double iv = [ud doubleForKey:kMZIntervalKey];
        _interval = iv > 0.01 ? iv : 0.3;
        _loop = [ud objectForKey:kMZLoopKey] ? [ud boolForKey:kMZLoopKey] : YES;
        _jitter = [ud objectForKey:kMZJitterKey] ? [ud boolForKey:kMZJitterKey] : NO;
    }
    return self;
}

- (BOOL)recording { return _recording; }
- (BOOL)playing { return _playing; }
- (NSUInteger)pointCount { return _points.count; }

- (void)setInterval:(double)interval
{
    double v = interval;
    if (v < 0.02) v = 0.02;
    if (v > 60.0) v = 60.0;
    _interval = v;
    [NSUserDefaults.standardUserDefaults setDouble:v forKey:kMZIntervalKey];
}

- (void)setLoop:(BOOL)loop
{
    _loop = loop;
    [NSUserDefaults.standardUserDefaults setBool:loop forKey:kMZLoopKey];
}

- (void)setJitter:(BOOL)jitter
{
    _jitter = jitter;
    [NSUserDefaults.standardUserDefaults setBool:jitter forKey:kMZJitterKey];
}

- (void)persist
{
    [NSUserDefaults.standardUserDefaults setObject:_points forKey:kMZPointsKey];
}

- (void)notify
{
    if ([NSThread isMainThread]) {
        [[NSNotificationCenter defaultCenter] postNotificationName:MZMacroDidChangeNotification object:nil];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter] postNotificationName:MZMacroDidChangeNotification object:nil];
        });
    }
}

#pragma mark - Recording

- (void)startRecording
{
    if (_playing) [self stopPlayback];
    _recording = YES;
    MZLog(@"макрос: запись начата");
    [self notify];
}

- (void)stopRecording
{
    if (!_recording) return;
    _recording = NO;
    [self persist];
    MZLog(@"макрос: запись остановлена (точек: %lu)", (unsigned long)_points.count);
    [self notify];
}

- (void)handleEvent:(UIEvent *)event
{
    if (!_recording) return;
    if (event.type != UIEventTypeTouches) return;
    NSSet<UITouch *> *touches = event.allTouches;
    if (touches.count == 0) return;
    UIWindow *overlay = MZOverlayWindowIfCreated();
    for (UITouch *touch in touches) {
        if (touch.phase != UITouchPhaseBegan) continue;
        if (overlay && touch.window == overlay) continue;
        CGPoint p = [touch locationInView:nil];
        if (_points.count >= kMZMaxPoints) break;
        double x = round(p.x * 10.0) / 10.0;
        double y = round(p.y * 10.0) / 10.0;
        [_points addObject:@{@"x": @(x), @"y": @(y)}];
        [self notify];
    }
}

#pragma mark - Playback

- (void)startPlayback
{
    if (_points.count == 0) {
        MZLog(@"макрос: нет записанных точек");
        return;
    }
    if (_playing) return;
    if (_recording) [self stopRecording];
    _playing = YES;
    _playIndex = 0;
    MZLog(@"макрос: играю (точек: %lu, интервал: %.2f с, цикл: %@)", (unsigned long)_points.count,
          _interval, _loop ? @"да" : @"нет");
    [self notify];
    [self playCurrentPoint];
}

- (void)stopPlayback
{
    if (!_playing) return;
    _playing = NO;
    MZLog(@"макрос: остановлен");
    [self notify];
}

- (void)playCurrentPoint
{
    if (!_playing) return;
    if (_playIndex >= _points.count) {
        if (_loop) {
            _playIndex = 0;
        } else {
            _playing = NO;
            MZLog(@"макрос: проигрывание завершено");
            [self notify];
            return;
        }
    }
    NSDictionary *pt = _points[_playIndex];
    CGPoint p = CGPointMake([pt[@"x"] doubleValue], [pt[@"y"] doubleValue]);
    __weak typeof(self) weakSelf = self;
    [MZTouchEngine tapAt:p completion:^{
        MZMacroEngine *s = weakSelf;
        if (!s || !s->_playing) return;
        s->_playIndex++;
        double gap = s.interval;
        if (s.jitter) {
            double k = 0.7 + (double)arc4random_uniform(601) / 1000.0; // 0.70 .. 1.30
            gap *= k;
            if (gap < 0.02) gap = 0.02;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(gap * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [s playCurrentPoint];
        });
    }];
}

- (void)clearPoints
{
    [self stopPlayback];
    [_points removeAllObjects];
    [self persist];
    MZLog(@"макрос: точки очищены");
    [self notify];
}

- (NSString *)pointsSummary
{
    if (_points.count == 0) return @"Точки не записаны";
    NSMutableString *s = [NSMutableString stringWithFormat:@"Точек: %lu\n", (unsigned long)_points.count];
    NSUInteger lim = _points.count < 40 ? _points.count : 40;
    for (NSUInteger i = 0; i < lim; i++) {
        NSDictionary *d = _points[i];
        [s appendFormat:@"%lu) (%.0f, %.0f)%@", (unsigned long)(i + 1), [d[@"x"] doubleValue],
         [d[@"y"] doubleValue], (i + 1 < lim) ? @"\n" : @""];
    }
    if (_points.count > lim) [s appendString:@"\n…"];
    return s;
}

@end