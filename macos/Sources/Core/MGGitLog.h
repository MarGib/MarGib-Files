// The history of a repository, read only as far as somebody looks, and the lanes of its graph. A repository can have a million
// commits: Git writes them once, one after the other, and waits while nobody wants more.
#import "MGGit.h"

/// What is to be drawn in one row for a lane. `pass` goes from top to bottom, `in` from the top of its column to the commit,
/// and `out` from the commit to the bottom of its column.
typedef NS_ENUM(uint8_t, MGGitWay) { MGGitPass, MGGitIn, MGGitOut };
typedef struct { uint8_t column, color; MGGitWay way; } MGGitLane;
typedef struct { uint32_t at; uint16_t column; uint8_t count, color; BOOL more; } MGGitRowLanes;
enum { MGGitLanes = 12, MGGitColors = 6 };   // columns that are drawn; with more of them the row says so

/// Finds the lanes in one pass, because every commit comes before those it was made from.
@interface MGGitGraph : NSObject
/// The present commit. Its lane has the first color, and no other one has.
- (instancetype)initWithHead:(NSString *)head;
- (void)add:(MGGitCommit *)commit;
/// All rows since the last time.
- (void)take:(NSMutableData *)rows lanes:(NSMutableData *)lanes;
@end

typedef NS_ENUM(NSInteger, MGGitSearch) { MGGitSearchWords, MGGitSearchChanges, MGGitSearchName, MGGitSearchFiles };

/// Belongs on the main thread. Set what is wanted, then read.
@interface MGGitLog : NSObject
- (instancetype)initWithGit:(MGGit *)git;
/// From the folder of the repository; "" for everything. A file is followed under its earlier names.
@property (copy) NSString *path;
@property BOOL isFile;
/// Only what belongs to this branch, tag or commit; nil for everything.
@property (copy) NSString *from;
/// Only commits of this address.
@property (copy) NSString *mail;
/// Changes that are not recorded stand above everything else.
@property BOOL hasChanges;
/// More commits, the end, or an error.
@property (copy) void (^changed)(void);

@property (readonly) NSArray<MGGitCommit *> *commits;
/// The lanes make sense only when no commit is left out.
@property (readonly) BOOL hasGraph;
@property (readonly) BOOL isDone;
@property (readonly) NSError *problem;
- (MGGitRowLanes)row:(NSUInteger)index lanes:(const MGGitLane **)lanes;
/// Goes on until there are so many; NSUIntegerMax for all.
- (void)read:(NSUInteger)count;
/// Nothing is said after this.
- (void)stop;

/// Looks in the same commits; not for `MGGitSearchFiles`. `found` comes on the main thread with what is new, and `isDone` with the last ones.
- (void)find:(NSString *)text by:(MGGitSearch)how found:(void (^)(NSArray<NSString *> *commits, BOOL isDone, NSError *error))found;
- (void)stopFinding;
@end
