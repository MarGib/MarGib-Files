// Background copy and move with progress, pause and cancel.
#import "MGItem.h"

@class MGAction, MGCopyOrder;

/// A replaced file goes to the Trash where the disk has one. "ReplaceOlder" leaves files alone that are as new as the arriving ones, or newer.
typedef NS_ENUM(NSInteger, MGConflict) { MGConflictReplace, MGConflictKeepBoth, MGConflictSkip, MGConflictReplaceOlder };
typedef NS_ENUM(NSInteger, MGJobState) { MGJobRunning, MGJobPaused, MGJobDone, MGJobFailed, MGJobCancelled };

/// Two seconds are no difference: FAT disks and ZIP archives do not know better.
static inline BOOL MGIsOlder(time_t there, time_t arriving) { return arriving - there > 2; }

/// A line of the transfer queue. The worker writes, the interface polls: no locks and no notification storm.
@interface MGJob : NSObject
@property (copy) NSString *title;
/// What is copied or moved.
@property (copy) NSArray<NSString *> *paths;
/// How it ended.
@property (atomic, copy) NSString *detail;
/// The file being copied now.
@property (atomic, copy) NSString *current;
@property (atomic) int64_t doneBytes, totalBytes;   // 0 when not known
@property (atomic) NSUInteger doneFiles, totalFiles;
@property BOOL moves;
/// For the problem log: what kind of work it is, when it does not copy or move, and where to.
@property (nonatomic, copy) NSString *area;
@property (copy) NSString *target;
/// It has begun, and the log knows until its end that it runs.
- (void)noted;
/// The picture of a job that is neither a copy nor a move.
@property (copy) NSString *symbol;
/// Another program does the work, which can only be stopped.
@property BOOL cannotPause;
/// What the user has to do before the job can go on.
@property (atomic, copy) NSString *problem;
/// Without a connection it tries again every minute and does not wait for the user.
@property BOOL insists;
@property (atomic) MGJobState state;
@property (atomic) double fraction;
@property (atomic, readonly) BOOL finished;
@property (atomic, readonly) NSUInteger errorCount;
/// What the job changed; complete when the job has finished.
@property (readonly) MGAction *action;
/// Another job is using the same slow disk; this one starts after it.
@property (atomic, readonly) BOOL waiting;
- (void)togglePause;
- (void)cancel;
/// For the thread that does the work. Blocks while paused; NO once the job has been cancelled.
- (BOOL)proceed;
/// Megabytes a second for all copying together, 0 for no limit. A change also works on what is being copied now.
+ (void)limitSpeed:(double)megabytes;
/// In bytes a second.
@property (class, readonly) double speedLimit;
/// Called after these bytes, waits as long as the limit asks for.
- (void)pace:(int64_t)bytes;
- (void)report:(NSError *)error;
/// `detail` is for a job without errors.
- (void)endWithDetail:(NSString *)detail;
@end

@interface MGTransfer : NSObject
/// Names from `paths` that already exist in `folder`.
+ (NSArray<NSString *> *)conflictsOf:(NSArray<NSString *> *)paths in:(NSString *)folder;
/// Starts immediately, or after other jobs on the same external or network disk. `completion` runs on the main thread, also after an error or cancel.
+ (MGJob *)transfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move
           conflict:(MGConflict)conflict completion:(void (^)(MGJob *job))completion;
/// The same with new names, a pattern, or an answer for each file.
+ (MGJob *)carryOut:(MGCopyOrder *)order completion:(void (^)(MGJob *job))completion;
/// Undoes an action, or does it again. `done` holds the steps that worked, `failed` the others.
+ (MGJob *)perform:(MGAction *)action undo:(BOOL)undo completion:(void (^)(MGJob *job, MGAction *done, MGAction *failed))completion;
@end
