// One side of the window: tabs, places, breadcrumbs, the file list and its status line.
#import <Cocoa/Cocoa.h>
#import "NCDirectory.h"
#import "NCRemote.h"
#import "NCTools.h"

@class NCPanel;

/// The name of a file or folder as the Finder shows it.
NSString *NCDisplayName(NSString *path);

/// Where a panel can be: a local folder, a folder on a server, or a list of found files.
@interface NCPlace : NSObject
@property (copy) NSString *path;
@property NCSite *site;
@property (copy) NSArray<NCItem *> *found;
/// Shows every file below `path` instead of the folder itself.
@property BOOL flat;
/// The file the keyboard was on when the panel left.
@property (copy) NSString *cursor;
+ (instancetype)path:(NSString *)path;
@property (readonly) BOOL isLocalFolder;
@end

@protocol NCPanelOwner <NSObject>
- (void)panelBecameActive:(NCPanel *)panel;
- (void)panelChangedSelection:(NCPanel *)panel;
- (void)panelChangedFolder:(NCPanel *)panel;
- (void)panel:(NCPanel *)panel open:(NCItem *)item;
- (void)panel:(NCPanel *)panel dropped:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move;
- (void)panel:(NCPanel *)panel failed:(NSError *)error;
- (void)panelWantsOppositeFolder:(NCPanel *)panel;
- (NSMenu *)contextMenuForPanel:(NCPanel *)panel;
- (NSMenu *)bookmarksMenuForPanel:(NCPanel *)panel;
@end

@interface NCPanel : NSView <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
/// `name` is read aloud by VoiceOver, `key` identifies the saved column layout.
- (instancetype)initWithOwner:(id<NCPanelOwner>)owner name:(NSString *)name key:(NSString *)key tabs:(NSArray<NSString *> *)tabs selected:(NSInteger)selected;

@property (readonly) NCPlace *place;
@property (readonly) NSString *path;
@property (readonly) NSArray<NCItem *> *items;         // as shown, with the filter applied
@property (readonly) NSArray<NCItem *> *allItems;      // of the folder, whatever the filter
@property (readonly) NCItem *cursor;                   // nil or the row the keyboard is on
@property (readonly) NSArray<NCItem *> *targets;       // marked and selected items, never ".."
@property (readonly) NSArray<NSString *> *targetPaths;
@property (nonatomic) BOOL active;
@property (readonly) NCSortKey sortKey;

- (void)go:(NSString *)path;
- (void)goTo:(NCPlace *)place select:(NSString *)name;
- (void)back;
- (void)forward;
- (void)up;
- (void)reload;
- (void)reloadSelecting:(NSString *)name;
/// Reads the folder again after a command. What it made or brought back here is selected, or on the side without the keyboard only scrolled to.
- (void)reloadShowing:(NSArray<NSString *> *)paths;
/// Takes over the tabs with their history and order, and the cursor, after a change of theme or language.
- (void)continueFrom:(NCPanel *)old;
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

- (void)sortBy:(NCSortKey)key;
- (void)selectMatching:(BOOL (^)(NCItem *item))test;
/// Marks, unlike the selection, stay while the keyboard moves through the list.
- (void)markWhere:(BOOL (^)(NCItem *item))test;
- (void)toggleFlat;
@property (nonatomic, copy) NSString *filter;
- (void)markCursor;
- (void)computeSizes;
- (void)focusList;
- (void)focusFilter;
- (void)editPath;
@end

/// Icons by file type, cached: asking the system for every row would be slow.
NSImage *NCIconFor(NCItem *item);
