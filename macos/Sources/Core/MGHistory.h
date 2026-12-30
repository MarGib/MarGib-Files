// What file operations did, so that they can be undone and done again. Only paths are kept, never copies of files.
#import <Foundation/Foundation.h>

typedef NS_ENUM(uint8_t, MGStepKind) {
    MGStepMoved,           // from → to
    MGStepCreated,         // to is new; while undone it lies in the Trash, at `from`
    MGStepTrashed,         // from went to the Trash, where it is `to`
    MGStepFolderRemoved,   // from was an empty folder
    MGStepFolderMade,      // to is a new folder on the way to something; it goes away again only while it is empty
    MGStepPacked,          // something changed in the archive to, which is from as well
};

@interface MGStep : NSObject {
@public
    MGStepKind kind;
    NSString *from, *to;
    uint64_t before, after;   // of MGStepPacked: which of the versions of this archive
}
@end

/// One command of the user, such as "Copy: 3 items". Steps are in the order in which they happened.
@interface MGAction : NSObject
+ (instancetype)title:(NSString *)title;
@property (copy) NSString *title;
@property (readonly) NSMutableArray<MGStep *> *steps;
- (void)moved:(NSString *)from to:(NSString *)to;
- (void)created:(NSString *)path;
- (void)trashed:(NSString *)path to:(NSString *)trash;
- (void)removedFolder:(NSString *)path;
- (void)madeFolder:(NSString *)path;
- (void)changed:(NSString *)archive before:(uint64_t)before after:(uint64_t)after;
@end

/// Posted on the main thread when files were moved, renamed or put into the Trash. userInfo: "action", "undone" when it was taken back, and
/// "from", the action that was undone or done again.
extern NSNotificationName const MGFilesMoved;

/// The undo and redo lists. Main thread only.
@interface MGHistory : NSObject
@property (readonly) MGAction *undoable, *redoable;
/// Ignores actions that changed nothing. A new action empties the redo list.
- (void)record:(MGAction *)action;
/// Undoing it would do harm now.
- (void)forget:(MGAction *)action;
/// The versions of an archive are gone, and with them all actions that changed it.
- (void)forgetArchive:(NSString *)path;
/// Takes the next action off its list, to be performed.
- (MGAction *)takeForUndo:(BOOL)undo;
/// Puts the steps that were performed on the opposite list and the ones that failed back on their own.
- (void)finished:(MGAction *)done failed:(MGAction *)failed of:(MGAction *)action undo:(BOOL)undo;
@end
