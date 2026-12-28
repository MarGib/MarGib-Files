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

@interface MGMain : NSObject <NSApplicationDelegate, NSWindowDelegate, MGPanelOwner>
@property (readonly) NSWindow *window;
@property (readonly) MGPanel *left, *right, *active;
@property (readonly) MGPanel *other;
@property (readonly) MGQueue *queue;
@property (readonly) MGHistory *history;
@property (readonly) MGPreview *preview;
/// Runs while "check for differences every 60 s" is on.
@property NSTimer *autoSync;

/// A short message in the corner of the window.
- (void)toast:(NSString *)text;
/// `busy` shows a moving bar and stays until the next message.
- (void)toast:(NSString *)text symbol:(NSString *)symbol color:(NSColor *)color busy:(BOOL)busy;
/// Rebuilds the window in the current language and theme; tabs stay.
- (void)rebuild;
- (void)reloadBoth;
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

@interface MGMain (Commands) <QLPreviewPanelDataSource, QLPreviewPanelDelegate>
- (void)openItem:(MGItem *)item;
/// Asks what to do with files that exist already.
- (void)transfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move;
/// Does not ask. Can be undone.
- (void)startTransfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move conflict:(MGConflict)conflict;
- (void)deletePaths:(NSArray<NSString *> *)paths permanently:(BOOL)permanently;
- (void)upload:(NSArray<NSString *> *)paths to:(NSString *)folder on:(MGSite *)site;
- (void)runCommand:(NSString *)command;
/// Selected files of a local panel; tells the user why when there are none.
- (NSArray<MGItem *> *)localTargets;
- (BOOL)requireLocal:(MGPanel *)panel;
/// Every shortcut, from the menus: [heading, [[title, [keys]]]].
@property (readonly) NSArray<NSArray *> *shortcutGroups;
@end

@interface MGMain (Dialogs)
- (void)syncQuietly:(BOOL)quietly;
@end

@interface MGMain (Help)
- (void)help:(id)sender;
@end

/// The symbol of a command in menus and in the toolbar.
NSString *MGSymbolOf(NSString *action);
/// Its colour when every icon of the toolbar has its own; nil when it is not in the toolbar.
NSColor *MGColorOf(NSString *action);
/// The shortcut of a menu command as it is written: "⇧⌘F".
NSString *MGShortcutText(NSMenuItem *item);

@interface MGMain (Phone)
/// The window that copies photos. nil: whichever phone is connected, or comes while it is open.
- (void)photosFrom:(id<MGPhotoSource>)phone;
- (void)importPhotos:(NSArray<MGPhoto *> *)photos from:(id<MGPhotoSource>)phone to:(NSString *)folder byMonth:(BOOL)byMonth;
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

@interface MGMain (Git) <NSMenuDelegate>
- (void)watchGit;
- (void)showGitCommands;
/// Opens and closes the card with the commands under the branch of a panel.
- (void)showGitCard:(MGPanel *)panel at:(NSView *)pill;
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
