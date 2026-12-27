// The application: one window with two panels, and every command of the menus.
#import <Cocoa/Cocoa.h>
#import <Quartz/Quartz.h>
#import "NCFileOps.h"
#import "NCHistory.h"
#import "NCPanel.h"
#import "NCPreview.h"
#import "NCQueue.h"
#import "NCSidebar.h"
#import "NCUI.h"

@interface NCMain : NSObject <NSApplicationDelegate, NSWindowDelegate, NCPanelOwner>
@property (readonly) NSWindow *window;
@property (readonly) NCPanel *left, *right, *active;
@property (readonly) NCPanel *other;
@property (readonly) NCQueue *queue;
@property (readonly) NCHistory *history;
@property (readonly) NCPreview *preview;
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

@interface NCMain (Commands) <QLPreviewPanelDataSource, QLPreviewPanelDelegate>
- (void)openItem:(NCItem *)item;
/// Asks what to do with files that exist already.
- (void)transfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move;
/// Does not ask. Can be undone.
- (void)startTransfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move conflict:(NCConflict)conflict;
- (void)deletePaths:(NSArray<NSString *> *)paths permanently:(BOOL)permanently;
- (void)upload:(NSArray<NSString *> *)paths to:(NSString *)folder on:(NCSite *)site;
- (void)runCommand:(NSString *)command;
/// Selected files of a local panel; tells the user why when there are none.
- (NSArray<NCItem *> *)localTargets;
- (BOOL)requireLocal:(NCPanel *)panel;
/// Every shortcut, from the menus: [heading, [[title, [keys]]]].
@property (readonly) NSArray<NSArray *> *shortcutGroups;
@end

@interface NCMain (Dialogs)
- (void)syncQuietly:(BOOL)quietly;
@end

@interface NCMain (Help)
- (void)help:(id)sender;
@end

/// The symbol of a command in menus and in the toolbar.
NSString *NCSymbolOf(NSString *action);
/// Its colour when every icon of the toolbar has its own; nil when it is not in the toolbar.
NSColor *NCColorOf(NSString *action);
/// The shortcut of a menu command as it is written: "⇧⌘F".
NSString *NCShortcutText(NSMenuItem *item);

@interface NCMain (Phone)
/// The window that copies photos. nil: whichever phone is connected, or comes while it is open.
- (void)photosFrom:(id<NCPhotoSource>)phone;
- (void)importPhotos:(NSArray<NCPhoto *> *)photos from:(id<NCPhotoSource>)phone to:(NSString *)folder byMonth:(BOOL)byMonth;
@end

/// A choice for the icons of the toolbar. Their colour is a setting of its own and does not depend on the theme.
@interface NCToolColor : NSObject
@property NSString *name, *title;
@property NSColor *color;   // nil for black or white, and when each icon has its own
@property (readonly) NSImage *swatch;
@end
NSArray<NCToolColor *> *NCToolColors(void);

/// An icon of the toolbar.
@interface NCToolButton : NCHoverButton
@property NSColor *own;
@property BOOL on;
@property (readonly) NSColor *color;
@end

/// The permission of macOS for all folders at once.
@interface NCMain (Access)
/// Asks for one folder after the other. `read` returns NO when macOS or the user refuses; nil reads the folder.
/// `now` starts without a click.
- (void)askForFolders:(NSArray<NSString *> *)folders now:(BOOL)now read:(BOOL (^)(NSString *folder))read then:(void (^)(void))then;
/// The guarded folders of this Mac: Desktop, Documents, Downloads, clouds, other disks.
@property (readonly) NSArray<NSString *> *guardedFolders;
/// NO until the user has answered. A build with another signature starts again, because macOS has forgotten the permissions as well.
@property (readonly) BOOL accessAnswered;
- (void)fullAccess:(id)sender;
- (void)openFolderSettings;
@end

@interface NCMain (Toolbar) <NSToolbarDelegate>
- (void)recolorToolbar;
@end

@interface NCMain (Menus) <NSMenuItemValidation>
- (void)buildMenus;
- (NSMenu *)menuForPanel:(NCPanel *)panel;
- (NSMenu *)bookmarksFor:(NCPanel *)panel;
@end
