#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, MZValueType) {
    MZValueTypeI32 = 0,
    MZValueTypeF32 = 1,
    MZValueTypeI64 = 2,
    MZValueTypeF64 = 3,
};

typedef NS_ENUM(NSInteger, MZDiffMode) {
    MZDiffModeChanged = 0,
    MZDiffModeUnchanged = 1,
    MZDiffModeIncreased = 2,
    MZDiffModeDecreased = 3,
    MZDiffModeEqual = 4,
};

/// In-process memory scanner (GameGuardian-style): exact scan, unknown-value
/// snapshot + diff filters (changed/unchanged/increased/decreased/equal),
/// write/freeze single or all results, saved address list.
@interface MZMemoryScanner : NSObject

@property (nonatomic, assign, readonly) MZValueType type;
@property (nonatomic, assign, readonly) NSUInteger resultCount;
@property (nonatomic, assign, readonly) NSUInteger savedCount;
@property (nonatomic, assign, readonly) NSUInteger frozenCount;

- (void)reset;

/// Returns number of hits, or NSNotFound when the text is not a valid number.
- (NSUInteger)searchInitialText:(NSString *)text type:(MZValueType)type;

/// Returns number of remaining hits, or NSNotFound on invalid number.
- (NSUInteger)refineWithText:(NSString *)text;

/// Unknown-value search: stores snapshot of all rw-memory values inside
/// [minText, maxText] (empty bounds = unlimited). Returns number of stored entries.
- (NSUInteger)snapshotMinText:(NSString *)minText maxText:(NSString *)maxText type:(MZValueType)type;

/// Filters snapshot results against current memory, updates snapshot.
/// For MZDiffModeEqual compares with text. Returns remaining count or NSNotFound.
- (NSUInteger)filterSnapshotMode:(MZDiffMode)mode text:(NSString *)text;

- (NSArray<NSString *> *)resultLinesWithLimit:(NSUInteger)limit;

/// index is 1-based into the result list.
- (BOOL)writeText:(NSString *)text toIndex:(NSInteger)index;

/// Write given value to every current result (up to 5000). Returns how many written.
- (NSUInteger)writeTextToAll:(NSString *)text;

/// Freeze index with given value text (nil/empty = keep current memory value).
- (BOOL)setFrozenAtIndex:(NSInteger)index text:(NSString *)text enabled:(BOOL)enabled;

/// Freeze all current results with value text (nil/empty = current value), up to 2000.
- (NSUInteger)freezeAllWithText:(NSString *)text;

- (BOOL)unfreezeAll;

#pragma mark - Saved addresses

/// spec: "0x1000" (absolute), "N+0x58b280" (Native.framework base + offset),
/// "M+0x1234" (main executable base + offset), or plain hex.
- (BOOL)addSavedSpec:(NSString *)spec name:(NSString *)name type:(MZValueType)type;

- (NSArray<NSString *> *)savedLinesWithLimit:(NSUInteger)limit;

/// idx is 1-based into saved list.
- (BOOL)writeText:(NSString *)text toSavedIndex:(NSInteger)idx;
- (BOOL)freezeSavedIndex:(NSInteger)idx text:(NSString *)text enabled:(BOOL)enabled;
- (BOOL)removeSavedIndex:(NSInteger)idx;

@end
