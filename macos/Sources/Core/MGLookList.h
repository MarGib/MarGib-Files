// The files that the window for looking goes through: pictures, films or music of one place, in the order they had when it was opened.
#import "MGItem.h"

/// One place in the list. It stays where it is when the file gets another name.
@interface MGLookFile : NSObject
@property (readonly) MGItem *item;
@property (readonly) NSString *path;
/// The file was there when the list was made, and is not any more.
@property (readonly) BOOL gone;
@end

@interface MGLookList : NSObject
/// `kind` of the file at `path`; the others are left out. nil when the file is not among the items.
+ (instancetype)items:(NSArray<MGItem *> *)items at:(NSString *)path;
@property (readonly) NSArray<MGLookFile *> *files;
@property (readonly) MGKind kind;
@property (nonatomic) NSUInteger index;
@property (readonly) MGLookFile *current;
/// Only what was marked. Nothing is added to such a list.
@property BOOL chosen;
/// NSNotFound for a file that is not here.
- (NSUInteger)indexOf:(NSString *)path;
/// The file has another name or place now, and its place in the list.
- (void)moved:(NSString *)from to:(NSString *)to;
/// What the folder holds now. Files that came go to the end, those that went disappear, and the current one waits until the user goes on.
/// `shown` is what the panel shows, `all` what is there. YES when the list is different.
- (BOOL)take:(NSArray<MGItem *> *)shown all:(NSArray<MGItem *> *)all;
/// Took by the program itself: the next one is current, or the one before at the end. NO when the list is empty now.
- (BOOL)remove:(NSString *)path;
/// Puts a file back where it was, after undo.
- (void)insert:(MGItem *)item at:(NSUInteger)index;
@end
