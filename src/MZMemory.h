#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, MZValueType) {
    MZValueTypeI32 = 0,
    MZValueTypeF32 = 1,
    MZValueTypeI64 = 2,
    MZValueTypeF64 = 3,
};

/// In-process memory scanner (GameGuardian-lite): first scan, refine, write, freeze.
@interface MZMemoryScanner : NSObject

@property (nonatomic, assign, readonly) MZValueType type;
@property (nonatomic, assign, readonly) NSUInteger resultCount;
@property (nonatomic, assign, readonly) NSUInteger frozenCount;

- (void)reset;

/// Returns number of hits, or NSNotFound when the text is not a valid number.
- (NSUInteger)searchInitialText:(NSString *)text type:(MZValueType)type;

/// Returns number of remaining hits, or NSNotFound on invalid number.
- (NSUInteger)refineWithText:(NSString *)text;

- (NSArray<NSString *> *)resultLinesWithLimit:(NSUInteger)limit;

/// index is 1-based into the result list.
- (BOOL)writeText:(NSString *)text toIndex:(NSInteger)index;

/// Freeze index with given value text (nil/empty = keep current memory value).
- (BOOL)setFrozenAtIndex:(NSInteger)index text:(NSString *)text enabled:(BOOL)enabled;
- (BOOL)unfreezeAll;

@end
