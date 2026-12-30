// One side of the window: tabs, places, breadcrumbs, the file list and its status line.
#import <Cocoa/Cocoa.h>
#import "MGDirectory.h"
#import "MGServerSpace.h"
#import "MGTools.h"

@class MGGitRepo, MGPanel, MGWebKeeper;

/// The name of a file or folder as the Finder shows it.
NSString *MGDisplayName(NSString *path);
/// The same without asking a disk, for lists of folders that may be gone.
NSString *MGFolderName(NSString *path);
/// A path as it is written for people: an address of a server, or "~/Documents".
NSString *MGWritten(NSString *path);

/// Paths of files on servers, for our own drags and for Paste. Other programs get the files themselves, when they are dropped.
extern NSPasteboardType const MGServerPaths;
/// Files of this Mac or of a server.
NSArray<NSString *> *MGPathsOn(NSPasteboard *board);

/// Where a panel can be: a local folder, a folder on a server or on a phone, or a list of found files.
@interface MGPlace : NSObject
@property (copy) NSString *path;
@property (copy) NSArray<MGItem *> *found;
/// `found` is what has changed in the repository at `path`.
@property BOOL changes;
/// Shows every file below `path` instead of the folder itself.
@property BOOL flat;
/// It is not there, and this says so; `make` creates it.
@property (copy) NSString *missing;
/// What it says then, for a folder of which nobody knows yet whether it is there.
@property (copy) NSString *absent;
@property (copy) dispatch_block_t make;
/// The file the keyboard was on when the panel left.
@property (copy) NSString *cursor;
+ (instancetype)path:(NSString *)path;
@property (readonly) NSString *title;
@property (readonly) BOOL isLocalFolder;
/// What the path leads into when it is not on a disk, such as a phone.
@property (readonly) id<MGSpace> space;
@property (readonly) MGServerSpace *server;
/// The list holds files of many folders.
@property (readonly) BOOL isSpread;
@end

@protocol MGPanelOwner <NSObject>
- (void)panelBecameActive:(MGPanel *)panel;
- (void)panelChangedSelection:(MGPanel *)panel;
- (void)panelChangedFolder:(MGPanel *)panel;
- (void)panel:(MGPanel *)panel open:(MGItem *)item;
- (void)panel:(MGPanel *)panel dropped:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move;
- (void)panel:(MGPanel *)panel failed:(NSError *)error;
- (void)panelWantsOppositeFolder:(MGPanel *)panel;
/// The panel should become a strip, or a whole panel again before something in it is shown.
- (void)panel:(MGPanel *)panel wantsFold:(BOOL)fold;
/// The folder was read, for the first time or again.
- (void)panelListed:(MGPanel *)panel;
/// Another program wants a file of a server. The end is told on the main thread.
- (void)fetch:(NSString *)path to:(NSString *)target done:(void (^)(NSError *error))done;
- (NSMenu *)contextMenuForPanel:(MGPanel *)panel;
- (NSMenu *)bookmarksMenuForPanel:(MGPanel *)panel;
- (void)panel:(MGPanel *)panel showsCardAt:(NSView *)pill;
- (void)panel:(MGPanel *)panel sendsAtOnce:(BOOL)on;
/// The folder came into a repository, left it, or something there is different.
- (void)panelChangedGit:(MGPanel *)panel;
- (NSMenu *)disksMenuForPanel:(MGPanel *)panel;
@end

@interface MGPanel : NSView <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
/// `name` is read aloud by VoiceOver, `key` identifies the saved column layout.
- (instancetype)initWithOwner:(id<MGPanelOwner>)owner name:(NSString *)name key:(NSString *)key tabs:(NSArray<NSString *> *)tabs selected:(NSInteger)selected;

/// The list of disks below its button.
- (void)showDisks;
@property (readonly) MGPlace *place;
@property (readonly) NSString *path;
@property (readonly) NSArray<MGItem *> *items;         // as shown, with the filter applied
@property (readonly) NSArray<MGItem *> *allItems;      // of the folder, whatever the filter
@property (readonly) MGItem *cursor;                   // nil or the row the keyboard is on
@property (readonly) NSArray<MGItem *> *targets;       // marked and selected items, never ".."
@property (readonly) NSArray<NSString *> *targetPaths;
@property (nonatomic) BOOL active;
/// Only a strip is left of it. Everything in it stays as it was. See MGFold.h.
@property (nonatomic) BOOL folded;
/// Whether it has the button for that.
@property (nonatomic) BOOL canFold;
/// Lights up once when files have arrived.
- (void)flashStrip;
@property (readonly) MGSortKey sortKey;

/// The repository that the folder belongs to, nil for none, and the way there from its own folder.
@property (readonly) MGGitRepo *repo;
@property (readonly) NSString *folderInRepository;
/// The website that the folder belongs to, on either side, nil for none, and the way there from its folder.
@property (readonly) MGWebKeeper *keeper;
@property (readonly) NSString *folderInWebsite;
/// Shows a folder that is not there, with a button that creates it.
- (void)goMissing:(NSString *)path text:(NSString *)text make:(dispatch_block_t)make;
/// Where menus about the folder open.
@property (readonly) NSView *pathBar;
/// Asks Git again, because time has passed.
- (void)refreshGit;

- (void)go:(NSString *)path;
/// The same for a path that somebody has typed: a file is selected in its folder, and an archive opens like a folder.
- (void)find:(NSString *)path;
- (void)goTo:(MGPlace *)place select:(NSString *)name;
- (void)back;
- (void)forward;
- (void)up;
- (void)reload;
/// The clouds changed: the path and the space below may read differently.
- (void)cloudsChanged;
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
/// Nothing of a server that was left stays open: its tabs go to the home folder.
- (void)leave:(NSString *)key;
- (void)unmark:(NSArray<NSString *> *)paths;
- (void)showBookmark;
- (void)redraw;

- (void)newTab:(NSString *)path;
- (void)closeTab;
- (void)closeTab:(NSInteger)index;
- (void)closeTabsExcept:(NSInteger)index;
/// The one that was closed last, where it was.
- (void)reopenTab;
@property (readonly) BOOL canReopenTab;
- (void)nextTab:(NSInteger)step;
@property (readonly) NSInteger tabCount, selectedTab;
/// Folders of all tabs, for restoring the session.
@property (readonly) NSArray<NSString *> *tabPaths;
@property (readonly) NSArray<MGPlace *> *tabPlaces;
- (void)selectTab:(NSInteger)index;
/// The folder that is among the recent ones already since the panel is there.
@property (copy) NSString *visited;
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
/// The same without a step, and a folder is measured.
- (void)markHere;
/// Notes what is chosen now, for restoreSelection:. The row of the cursor alone is not a choice.
- (void)noteSelection;
/// What was chosen before that, each time one step further back. Gives how many files it found, and how many are gone.
- (NSUInteger)restoreSelection:(NSUInteger *)lost;
- (void)computeSizes;
- (void)focusList;
/// Puts the cursor on a file. Marks stay, and so does a selection of several files.
- (void)point:(NSString *)path;
- (void)focusFilter;
- (void)editPath;
/// The row of the cursor, for something that points at it; the middle of the list when it is not in sight.
- (NSView *)markAt:(NSRect *)rect;
@end

/// Icons by file type, cached: asking the system for every row would be slow.
NSImage *MGIconFor(MGItem *item);
