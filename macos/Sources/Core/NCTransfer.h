// Background copy and move with progress, pause and cancel.
#import "NCItem.h"

typedef NS_ENUM(NSInteger, NCConflict) { NCConflictReplace, NCConflictKeepBoth, NCConflictSkip };
typedef NS_ENUM(NSInteger, NCJobState) { NCJobRunning, NCJobPaused, NCJobDone, NCJobFailed, NCJobCancelled };

/// A line of the transfer queue. The worker writes, the interface polls: no locks and no notification storm.
@interface NCJob : NSObject
@property (copy) NSString *title;
@property (copy) NSString *detail;
@property (atomic) NCJobState state;
@property (atomic) double fraction;
@property (atomic) double bytesPerSecond;
@property (atomic, readonly) BOOL finished;
@property (atomic, readonly) NSUInteger errorCount;
@property (readonly) NSString *statusLine;
- (void)togglePause;
- (void)cancel;
@end

@interface NCTransfer : NSObject
/// Names from `paths` that already exist in `folder`.
+ (NSArray<NSString *> *)conflictsOf:(NSArray<NSString *> *)paths in:(NSString *)folder;
/// Starts immediately. `completion` runs on the main thread, also after an error or cancel.
+ (NCJob *)transfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move
           conflict:(NCConflict)conflict bufferKB:(NSInteger)bufferKB completion:(void (^)(NCJob *job))completion;
@end
