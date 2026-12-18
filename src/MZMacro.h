#import <UIKit/UIKit.h>

extern NSString *const MZMacroDidChangeNotification;

/// Tap macro: records game touches (via sendEvent hook) and replays them.
@interface MZMacroEngine : NSObject

@property (nonatomic, assign) double interval;   // seconds between taps
@property (nonatomic, assign) BOOL loop;
@property (nonatomic, assign) BOOL jitter;
@property (nonatomic, assign, readonly) BOOL recording;
@property (nonatomic, assign, readonly) BOOL playing;
@property (nonatomic, assign, readonly) NSUInteger pointCount;

+ (instancetype)shared;

- (void)startRecording;
- (void)stopRecording;
- (void)startPlayback;
- (void)stopPlayback;
- (void)clearPoints;

/// Called from the swizzled -[UIApplication sendEvent:].
- (void)handleEvent:(UIEvent *)event;

- (NSString *)pointsSummary;

@end
