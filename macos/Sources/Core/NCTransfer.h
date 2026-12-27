// Background copy and move with progress, pause and cancel.
#import "NCItem.h"

@class NCAction;

/// A replaced file goes to the Trash where the disk has one. "ReplaceOlder" leaves files alone that are as new as the arriving ones, or newer.
typedef NS_ENUM(NSInteger, NCConflict) { NCConflictReplace, NCConflictKeepBoth, NCConflictSkip, NCConflictReplaceOlder };
typedef NS_ENUM(NSInteger, NCJobState) { NCJobRunning, NCJobPaused, NCJobDone, NCJobFailed, NCJobCancelled };

/// A line of the transfer queue. The worker writes, the interface polls: no locks and no notification storm.
@interface NCJob : NSObject
@property (copy) NSString *title;
/// How it ended.
@property (atomic, copy) NSString *detail;
/// The file being copied now.
@property (atomic, copy) NSString *current;
@property (atomic) int64_t doneBytes, totalBytes;   // 0 when not known
@property (atomic) NSUInteger doneFiles, totalFiles;
@property BOOL moves;
/// The picture of a job that is neither a copy nor a move.
@property (copy) NSString *symbol;
/// What the user has to do before the job can go on.
@property (atomic, copy) NSString *problem;
@property (atomic) NCJobState state;
@property (atomic) double fraction;
@property (atomic, readonly) BOOL finished;
@property (atomic, readonly) NSUInteger errorCount;
/// What the job changed; complete when the job has finished.
@property (readonly) NCAction *action;
/// Another job is using the same slow disk; this one starts after it.
@property (atomic, readonly) BOOL waiting;
- (void)togglePause;
- (void)cancel;
/// For the thread that does the work. Blocks while paused; NO once the job has been cancelled.
- (BOOL)proceed;
- (void)report:(NSError *)error;
/// `detail` is for a job without errors.
- (void)endWithDetail:(NSString *)detail;
@end

@interface NCTransfer : NSObject
/// Names from `paths` that already exist in `folder`.
+ (NSArray<NSString *> *)conflictsOf:(NSArray<NSString *> *)paths in:(NSString *)folder;
/// Starts immediately, or after other jobs on the same external or network disk. `completion` runs on the main thread, also after an error or cancel.
+ (NCJob *)transfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move
           conflict:(NCConflict)conflict bufferKB:(NSInteger)bufferKB completion:(void (^)(NCJob *job))completion;
/// Undoes an action, or does it again. `done` holds the steps that worked, `failed` the others.
+ (NCJob *)perform:(NCAction *)action undo:(BOOL)undo completion:(void (^)(NCJob *job, NCAction *done, NCAction *failed))completion;
@end
