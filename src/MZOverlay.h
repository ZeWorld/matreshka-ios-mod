#import <UIKit/UIKit.h>

/// Returns the overlay window if it was already created.
UIWindow * _Nullable MZOverlayWindowIfCreated(void);

/// Creates and shows the overlay window inside the current window scene.
/// Returns nil when there is no foreground UIWindowScene yet.
UIWindow * _Nullable MZOverlayInstall(void);
