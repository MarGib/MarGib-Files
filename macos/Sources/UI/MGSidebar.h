// The places on the left: favourites, bookmarks, cloud drives and disks. One list for both panels.
#import <Cocoa/Cocoa.h>
#import "MGImport.h"
#import "MGServer.h"

/// A row that marks the current place softly in the colour of the theme.
@interface MGSpotRow : NSTableRowView
@end

/// A folder that the user works in, as whoever knows its kind wants it to be shown.
@interface MGProjectRow : NSObject
@property NSString *name, *symbol, *tip;
@property NSString *path;                 // nil for a row that only does something
@property NSArray<NSString *> *numbers;   // "● 5", "↑2", "↓1"
@property BOOL isGone;
@property (copy) dispatch_block_t run;
/// Adds what else can be done with it to a menu.
@property (copy) void (^commands)(NSMenu *menu);
@property NSString *ident;                // to find it again
@end

@interface MGSidebar : NSView <NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate>
/// `other` is YES when the user held Option: the folder goes to the panel that is not active.
@property (copy) void (^opened)(NSString *path, BOOL other);
@property (copy) void (^dropped)(NSArray<NSString *> *paths, NSString *folder, BOOL move);
@property (copy) void (^failed)(NSError *error);
/// The name of the program with its version, at the very bottom, was pressed.
@property (copy) dispatch_block_t versionPressed;
/// Phones and cameras on a cable.
@property (nonatomic, copy) NSArray<id<MGPhotoSource>> *phones;
@property (copy) void (^phoneChosen)(id<MGPhotoSource> phone);
/// Servers that are connected.
@property (nonatomic, copy) NSArray<MGServer *> *servers;
@property (copy) void (^disconnected)(NSString *key);
/// The part "My Projects", and the commands for all of them.
@property (nonatomic, copy) NSArray<MGProjectRow *> *projects;
@property (copy) void (^projectCommands)(NSMenu *menu);
/// The part "Backups"; it is not there without any.
@property (nonatomic, copy) NSArray<MGProjectRow *> *backups;
/// The list and the place in it of the row with this `ident`; nil when it is not there. The view of the row itself is replaced with every new number, and a card that hangs on it would close.
- (NSView *)viewOf:(NSString *)ident rect:(NSRect *)rect;
/// Asks for a folder of a cloud that was not found.
@property (copy) void (^addCloud)(NSString *service);   // nil when it is not known
/// After a cloud was hidden: where it can be brought back.
@property (copy) dispatch_block_t cloudHidden;
/// Every few seconds while the window can be seen.
@property (copy) dispatch_block_t seen;
/// Names of phones whose copying was not finished.
@property (nonatomic, copy) NSArray<NSString *> *unfinished;
@property (copy) void (^finishChosen)(NSUInteger index);
/// After a change of disks or bookmarks.
- (void)reload;
/// Asks the disks how full they are. It also happens by itself every few seconds while the window can be seen.
- (void)measure;
/// All disks for a menu: name, free space, and a mark at the one that holds `path`. The numbers are asked for again while it is open.
- (NSMenu *)disksMenuFor:(NSString *)path chosen:(void (^)(NSString *disk))chosen;
/// Name and path of every disk.
@property (readonly) NSArray<NSArray<NSString *> *> *disks;
/// Asks for the name and the letter of a bookmark.
@property (copy) void (^renamed)(NSString *path);
/// Highlights the place that contains `path`, or none for nil.
- (void)showPath:(NSString *)path;
@end
