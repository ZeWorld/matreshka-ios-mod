#import <UIKit/UIKit.h>

/// In-process synthetic touch engine (KIF-style private UIKit API).
@interface MZTouchEngine : NSObject

+ (BOOL)isAvailable;
+ (NSString * _Nonnull)diagnostics;
+ (NSString * _Nonnull)selectorDump;

/// Sends a full tap (down -> 45 ms -> up) on the main thread.
/// completion is called on the main queue after the up event was dispatched.
+ (void)tapAt:(CGPoint)point completion:(void (^ _Nullable)(void))completion;

/// Game window that is not our overlay.
+ (UIWindow * _Nullable)gameWindow;

@end
