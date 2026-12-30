// What a person asked for when files are to be copied or moved: which ones, where to, under which names, and what happens to files that
// are there already. MGTransfer and MGCarry carry it out.
#import "MGPattern.h"
#import "MGTransfer.h"

@interface MGCopyOrder : NSObject
+ (instancetype)paths:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move;
@property (readonly) NSArray<NSString *> *paths;
@property (readonly) NSString *folder;   // made when it is not there
@property (readonly) BOOL move;
/// The new names, one for each path; nil when they keep their own.
@property (copy) NSArray<NSString *> *names;
/// Only these files travel, also out of chosen folders; nil for all. Folders in which nothing fits are not made.
@property MGPattern *only;

/// The answer for every file that is there already. Two folders become one, and are no question.
@property MGConflict conflict;
/// Other answers for some of them, by `keyOf:` the path that is taken.
@property (copy) NSDictionary<NSString *, NSNumber *> *answers;
/// Looks through all folders for names that are taken. Pairs of what arrives and what is there, and no more than `most`, but the order
/// remembers all of them: what appears later was not decided about, and is never replaced. nil when it was cancelled or a server could not be asked.
- (NSArray<NSArray<MGItem *> *> *)clashes:(NSUInteger)most cancelled:(BOOL (^)(void))cancelled error:(NSError **)error;
/// How many there are in all.
@property (readonly) NSUInteger count;
+ (NSString *)keyOf:(NSString *)path;

- (NSString *)nameAt:(NSUInteger)index;
- (NSString *)targetAt:(NSUInteger)index;
/// What happens to a file whose name is taken at `path`. A file and a folder never replace each other.
- (MGConflict)answerAt:(NSString *)path mixed:(BOOL)mixed;
/// Files that kept both because the other one appeared after the answer.
@property (readonly) NSArray<NSString *> *late;
- (void)isLate:(NSString *)name;

/// How many files travel, and their bytes, without those that do not fit. NO when cancelled.
- (BOOL)count:(NSUInteger *)files bytes:(int64_t *)bytes cancelled:(BOOL (^)(void))cancelled;
/// Why the disk of a folder cannot have this name; nil when it can.
+ (NSError *)problemWith:(NSString *)name in:(NSString *)folder;
/// The part of a path that is there already: "~/Photos" of "~/Photos/2026/Crete".
+ (NSString *)standing:(NSString *)path;
- (MGJob *)start:(void (^)(MGJob *job))completion;
@end
