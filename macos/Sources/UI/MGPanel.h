// One side of the window: tabs, places, breadcrumbs, the file list and its status line.
#import <Cocoa/Cocoa.h>
#import "MGDirectory.h"
#import "MGRemote.h"
#import "MGTools.h"

@class MGGitRepo, MGPanel;

/// The name of a file or folder as the Finder shows it.
NSString *MGDisplayName(NSString *path);

/// Where a panel can be: a local folder, a folder on a server, or a list of found files.
@interface MGPlace : NSObject
@property (copy) NSString *path;
@property MGSite *site;
@property (copy) NSArray<MGItem *> *found;
/// `found` is what has changed in the repository at `path`.
@property BOOL changes;
/// Shows every file below `path` instead of the folder itself.
@property BOOL flat;
/// The file the keyboard was on when the panel left.
@property (copy) NSString *cursor;
+ (instancetype)path:(NSString *)path;
@property (readonly) BOOL isLocalFolder;
@end

@protocol MGPanelOwner <NSObject>
- (void)panelBecameActive:(MGPanel *)panel;
- (void)panelChangedSelection:(MGPanel *)panel;
- (void)panelChangedFolder:(MGPanel *)panel;
- (void)panel:(MGPanel *)panel open:(MGItem *)item;
- (void)panel:(MGPanel *)panel dropped:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move;
- (void)panel:(MGPanel *)panel failed:(NSError *)error;
- (void)panelWantsOppositeFolder:(MGPanel *)panel;
- (NSMenu *)contextMenuForPanel:(MGPanel *)panel;
- (NSMenu *)bookmarksMenuForPanel:(MGPanel *)panel;
- (void)panel:(MGPanel *)panel showsGitAt:(NSView *)pill;
/// The folder came into a repository, left it, or something there is different.
- (void)panelChangedGit:(MGPanel *)panel;
@end

@interface MGPanel : NSView <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
/// `name` is read aloud by VoiceOver, `key` identifies the saved column layout.
- (instancetype)initWithOwner:(id<MGPanelOwner>)owner name:(NSString *)name key:(NSString *)key tabs:(NSArray<NSString *> *)tabs selected:(NSInteger)selected;

@property (readonly) MGPlace *place;
@property (readonly) NSString *path;
@property (readonly) NSArray<MGItem *> *items;         // as shown, with the filter applied
@property (readonly) NSArray<MGItem *> *allItems;      // of the folder, whatever the filter
@property (readonly) MGItem *cursor;                   // nil or the row the keyboard is on
@property (readonly) NSArray<MGItem *> *targets;       // marked and selected items, never ".."
@property (readonly) NSArray<NSString *> *targetPaths;
@property (nonatomic) BOOL active;
@property (readonly) MGSortKey sortKey;

/// The repository that the folder belongs to, nil for none, and the way there from its own folder.
@property (readonly) MGGitRepo *repo;
@property (readonly) NSString *folderInRepository;
/// Asks Git again, because time has passed.
- (void)refreshGit;

- (void)go:(NSString *)path;
- (void)goTo:(MGPlace *)place select:(NSString *)name;
- (void)back;
- (void)forward;
- (void)up;
- (void)reload;
- (void)reloadSelecting:(NSString *)name;
/// Reads the folder again after a command. What it made or brought back here is selected, or on the side without the keyboard only scrolled to.
- (void)reloadShowing:(NSArray<NSString *> *)paths;
/// Takes over the tabs with their history and order, and the cursor, after a change of theme or language.
- (void)continueFrom:(MGPanel *)old;
/// Sorts by the setting again, in all tabs.
- (void)forgetOrder;
/// Shares the width out between the columns again.
- (void)fitColumns;
/// Takes the marks off files that a command is done with.
- (void)unmark:(NSArray<NSString *> *)paths;
- (void)showBookmark;
- (void)redraw;

- (void)newTab:(NSString *)path;
- (void)closeTab;
- (void)nextTab:(NSInteger)step;
@property (readonly) NSInteger tabCount, selectedTab;
/// Folders of all tabs, for restoring the session.
@property (readonly) NSArray<NSString *> *tabPaths;
/// Writes down the order of every tab and the file under the cursor; a new panel with the same `key` takes them over.
- (void)saveState;
/// The file that saveState noted for a folder, nil for none.
+ (NSString *)savedFileFor:(NSString *)path key:(NSString *)key;

- (void)sortBy:(MGSortKey)key;
- (void)selectMatching:(BOOL (^)(MGItem *item))test;
/// Marks, unlike the selection, stay while the keyboard moves through the list.
- (void)markWhere:(BOOL (^)(MGItem *item))test;
- (void)toggleFlat;
@property (nonatomic, copy) NSString *filter;
- (void)markCursor;
- (void)computeSizes;
- (void)focusList;
- (void)focusFilter;
- (void)editPath;
@end

/// Icons by file type, cached: asking the system for every row would be slow.
NSImage *MGIconFor(MGItem *item);
