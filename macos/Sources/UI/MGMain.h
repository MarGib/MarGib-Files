// The application: one window with two panels, and every command of the menus.
#import <Cocoa/Cocoa.h>
#import <Quartz/Quartz.h>
#import "MGFileOps.h"
#import "MGHistory.h"
#import "MGPanel.h"
#import "MGPreview.h"
#import "MGQueue.h"
#import "MGSidebar.h"
#import "MGUI.h"

@class MGGitHit, MGDiff;
@interface MGMain : NSObject <NSApplicationDelegate, NSWindowDelegate, MGPanelOwner>
@property (readonly) NSWindow *window;
@property (readonly) MGPanel *left, *right, *active;
@property (readonly) MGPanel *other;
@property (readonly) MGQueue *queue;
@property (readonly) MGHistory *history;
@property (readonly) MGPreview *preview;
@property (readonly) MGSidebar *sidebar;
@property (readonly) NSSplitView *split;       // the panels and the preview
@property (readonly) MGButtonBar *keyRow;
/// Runs while "check for differences every 60 s" is on.
@property NSTimer *autoSync;
/// What the window of differences showed last; the check every minute does not show the same again.
@property (copy) NSString *syncShown;
/// Two folders are compared now. Only the newest comparison counts.
@property BOOL syncing;
@property NSUInteger syncTurn;
/// The path of a file that a dialog shows in Quick Look.
@property (copy) NSString *previewed;

/// A short message in the corner of the window.
- (void)toast:(NSString *)text;
- (void)hideToast;
/// `busy` shows a moving bar and stays until the next message.
- (void)toast:(NSString *)text symbol:(NSString *)symbol color:(NSColor *)color busy:(BOOL)busy;
/// Rebuilds the window in the current language and theme; tabs stay.
- (void)rebuild;
- (void)reloadBoth;
/// A server was connected or left.
- (void)serversChanged;
/// Disks or bookmarks came or went.
- (void)placesChanged;
@property (nonatomic) BOOL showsCommandLine;
@property (readonly) BOOL showsSidebar;
/// The row of function keys.
@property (nonatomic) BOOL showsKeyBar;
@property NSWindow *settingsWindow;
- (void)focusOther;
/// Runs `work` in the background with a note in the corner, then refreshes both panels and shows the outcome.
/// `work` returns the message for success, or nil and an error.
- (void)run:(NSString *)title work:(NSString *(^)(NSError **error))work;
@end

@interface MGMain (Start)
/// How large the first window is when the screen has the room, and what its panels show.
+ (NSSize)startSize;
+ (NSString *)startFolder:(BOOL)onRight;
+ (void)takeNewStart:(NSUserDefaults *)defaults;
@end

@interface MGMain (Commands) <QLPreviewPanelDataSource, QLPreviewPanelDelegate>
/// The file for "Copy Image", or nil.
@property (readonly) MGItem *pictureToCopy;
/// Copies the file in Quick Look when that is what the key asks for.
- (BOOL)copiesFromLook:(NSEvent *)event;
- (void)preview:(MGItem *)item;
- (void)openItem:(MGItem *)item;
/// Opens a file of a disk in the program that macOS has for it.
- (void)openHere:(NSString *)path;
/// What follows every copy: Undo knows it, and the panels show it.
- (void)finished:(MGJob *)job of:(NSArray<NSString *> *)paths to:(NSString *)folder;
/// In the editor, on a disk.
- (void)editFile:(NSString *)path;
- (void)showDiff:(MGDiff *)diff from:(NSString *)left to:(NSString *)right on:(NSWindow *)window;
/// The differences of two texts.
- (void)compare:(MGItem *)left with:(MGItem *)right;
- (void)performUndo:(BOOL)undo;
/// Of what is selected, or of an array with one file.
- (void)rename:(id)sender;
- (void)togglePreview:(id)sender;
/// Reads both panels again and shows what is new there.
- (void)reloadShowing:(NSArray<NSString *> *)paths;
/// Does not ask. Can be undone.
- (void)startTransfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move conflict:(MGConflict)conflict;
- (void)startTransfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move conflict:(MGConflict)conflict done:(void (^)(MGJob *job))done;
/// Something new for Undo; what is meant for a server goes there. From any thread.
- (void)created:(NSString *)path title:(NSString *)title;
- (void)deletePaths:(NSArray<NSString *> *)paths permanently:(BOOL)permanently;
- (void)runCommand:(NSString *)command;
/// Selected files that a tool can have a copy of; tells the user why when there are none.
- (NSArray<MGItem *> *)toolTargets;
/// The only one, or nil.
- (MGItem *)toolFile;
/// Says why not, when a folder does not take it.
- (BOOL)allows:(MGNeed)need;
- (BOOL)allows:(MGNeed)need in:(MGPanel *)panel;
/// For good, after a question: a server has no Trash.
- (void)deleteOnServer:(NSArray<MGItem *> *)items;
/// A file of a phone or a server comes to this Mac and is shown.
- (void)look:(MGItem *)it;
/// The preview panel is open and the cursor is on another file of a space. In an archive it follows after a moment, so that a held
/// arrow key unpacks nothing.
- (void)lookSoon;
- (void)showHit:(MGGitHit *)hit failed:(void (^)(NSError *error))failed;
/// A file from the list of a dialog; the panels stay as they are. nil closes it.
- (void)preview:(MGItem *)it;
/// Every shortcut, from the menus: [heading, [[title, [keys]]]].
@property (readonly) NSArray<NSArray *> *shortcutGroups;
@end

@interface MGMain (Dialogs)
/// The window for searching. `folder` can be a version from the past; `text` is looked for at once.
- (void)searchIn:(NSString *)folder for:(NSString *)text on:(NSWindow *)parent;
- (void)syncQuietly:(BOOL)quietly;
@end

@interface MGMain (Help)
- (void)help:(id)sender;
@end

/// "Name.ext" for one item, "3 items" for more.
NSString *MGDescribe(NSArray<NSString *> *paths);
/// Their names below each other, but no more than eight.
NSString *MGNamesOf(NSArray<NSString *> *paths);
/// What deleting folders of a network disk may mean; "" elsewhere.
NSString *MGBeware(NSArray<NSString *> *paths);
/// The name of a colour label, nil for none, and the menu with all of them.
NSString *MGTagName(MGTag tag);
void MGAddTags(NSMenu *menu);
/// The symbol of a command in menus and in the toolbar.
NSString *MGSymbolOf(NSString *action);
/// Its colour when every icon of the toolbar has its own; nil when it is not in the toolbar.
NSColor *MGColorOf(NSString *action);
/// The shortcut of a menu command as it is written: "⇧⌘F".
NSString *MGShortcutText(NSMenuItem *item);

@interface MGMain (Clouds)
/// Finds the clouds, and tells the window when they change.
- (void)startClouds;
- (void)addCloud:(id)sender;
/// Fills the list of the settings.
- (void)fillClouds:(NSPopUpButton *)list;
/// Asks once for each cloud whether files may be deleted there, because they disappear from other devices as well.
- (void)beforeDeleting:(NSArray<NSString *> *)paths asked:(BOOL)asked then:(MGBlock)go;
/// What a question about deleting says in addition; empty when the files are in no cloud.
- (NSString *)cloudWarning:(NSArray<NSString *> *)paths;
@end

@interface MGMain (Phone)
/// The window that copies photos. nil: whichever phone is connected, or comes while it is open.
- (void)photosFrom:(id<MGPhotoSource>)phone;
/// Files of the active panel, whose folder is on a phone.
- (void)copyFromPhone:(NSArray<MGItem *> *)items to:(NSString *)folder move:(BOOL)move;
@end

/// A choice for the icons of the toolbar. Their colour is a setting of its own and does not depend on the theme.
@interface MGToolColor : NSObject
@property NSString *name, *title;
@property NSColor *color;   // nil for black or white, and when each icon has its own
@property (readonly) NSImage *swatch;
@end
/// The program with only this argument tells whether it has Full Disk Access, and ends.
#define MG_LOOK "--full-access"

NSArray<MGToolColor *> *MGToolColors(void);

/// An icon of the toolbar.
@interface MGToolButton : MGHoverButton
@property NSColor *own;
@property BOOL on;
@property (readonly) NSColor *color;
@end

/// The permission of macOS for all folders at once.
@interface MGMain (Access)
/// Asks for one folder after the other. `read` returns NO when macOS or the user refuses; nil reads the folder.
/// `now` starts without a click.
- (void)askForFolders:(NSArray<NSString *> *)folders now:(BOOL)now read:(BOOL (^)(NSString *folder))read then:(void (^)(void))then;
/// The guarded folders of this Mac: Desktop, Documents, Downloads, clouds, other disks.
@property (readonly) NSArray<NSString *> *guardedFolders;
/// Those of them that nobody has been asked about yet. A build with another signature starts again, because macOS has forgotten
/// the permissions as well. Finding out asks nothing.
@property (readonly) NSArray<NSString *> *missingFolders;
/// Takes over what is allowed, also for disks that have come since then.
- (void)readAccess;
- (void)fullAccess:(id)sender;
- (void)openFolderSettings;
@end

@class MGGitVersion;
@interface MGMain (Git) <NSMenuDelegate>
/// Shows a folder as it was at a version.
- (void)visit:(MGGitVersion *)version of:(MGGitRepo *)repo folder:(NSString *)folder in:(MGPanel *)panel;
- (void)watchGit;
- (void)showGitCommands;
/// Opens and closes the card with the commands under the branch of a panel.
- (void)showGitCard:(MGPanel *)panel at:(NSView *)pill;
/// The parts of such a card: anything below each other, rows with commands, and what the arrow keys go through.
- (NSView *)cardOf:(NSArray<NSView *> *)views stops:(NSArray<NSView *> *)stops;
- (NSButton *)cardRow:(NSString *)title symbol:(NSString *)symbol keys:(NSString *)keys run:(MGBlock)run;
- (void)showCard:(NSView *)view at:(NSView *)pill;
/// YES when one was open.
- (BOOL)closeCard;
/// Titles that depend on where the panel is.
- (void)nameGit:(NSMenuItem *)item;
- (BOOL)canGit:(NSString *)action;
@end

@interface MGMain (Toolbar) <NSToolbarDelegate>
- (void)recolorToolbar;
/// The icon of Git is there only in a repository.
- (void)showGitTool;
@end

@interface MGMain (Menus) <NSMenuItemValidation>
- (void)buildMenus;
@property (readonly) NSMenu *gitMenu;
- (NSMenu *)menuForPanel:(MGPanel *)panel;
- (NSMenu *)bookmarksFor:(MGPanel *)panel;
@end
