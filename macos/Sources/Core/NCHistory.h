// What file operations did, so that they can be undone and done again. Only paths are kept, never copies of files.
#import <Foundation/Foundation.h>

typedef NS_ENUM(uint8_t, NCStepKind) {
    NCStepMoved,           // from → to
    NCStepCreated,         // to is new; while undone it lies in the Trash, at `from`
    NCStepTrashed,         // from went to the Trash, where it is `to`
    NCStepFolderRemoved,   // from was an empty folder
};

@interface NCStep : NSObject {
@public
    NCStepKind kind;
    NSString *from, *to;
}
@end

/// One command of the user, such as "Copy: 3 items". Steps are in the order in which they happened.
@interface NCAction : NSObject
+ (instancetype)title:(NSString *)title;
@property (copy) NSString *title;
@property (readonly) NSMutableArray<NCStep *> *steps;
- (void)moved:(NSString *)from to:(NSString *)to;
- (void)created:(NSString *)path;
- (void)trashed:(NSString *)path to:(NSString *)trash;
- (void)removedFolder:(NSString *)path;
@end

/// The undo and redo lists. Main thread only.
@interface NCHistory : NSObject
@property (readonly) NCAction *undoable, *redoable;
/// Ignores actions that changed nothing. A new action empties the redo list.
- (void)record:(NCAction *)action;
/// Takes the next action off its list, to be performed.
- (NCAction *)takeForUndo:(BOOL)undo;
/// Puts the steps that were performed on the opposite list and the ones that failed back on their own.
- (void)finished:(NCAction *)done failed:(NCAction *)failed undo:(BOOL)undo;
@end
