// The window that shows pictures, films and music one after the other. There is only one, whatever is opened from wherever.
// Files that are only in the cloud are downloaded first, with a bar that says how far it is; nothing is while going past them.
#import <Cocoa/Cocoa.h>
#import "MGCompanions.h"
#import "MGLookBar.h"
#import "MGLookList.h"
#import "MGLookPicture.h"
#import "MGLookSide.h"
#import "MGPlayer.h"

@class MGMain, MGPanel, MGAction;

@interface MGLook : NSWindowController <NSWindowDelegate, MGPlayerHost, NSMenuItemValidation>
/// Pictures, films and sound.
+ (BOOL)shows:(MGItem *)item;
/// The window, when it is there.
@property (class, readonly) MGLook *current;
/// `items` are those of the place where the file was chosen; nil shows only this one. With `chosen` only those of them are shown first.
+ (MGLook *)open:(MGItem *)item among:(NSArray<MGItem *> *)items chosen:(NSArray<MGItem *> *)chosen from:(MGPanel *)panel;
+ (MGLook *)open:(NSString *)path;
/// For history, Trash and the other panel.
@property (class, weak) MGMain *app;

/// The panel that the files are from, and the folder it showed. The panel may be elsewhere now.
@property (weak, readonly) MGPanel *panel;
@property (copy, readonly) NSString *place;
@property (readonly) MGLookList *list;
@property (readonly) MGPlayer *player;
@property (readonly) MGLookPicture *picture;
@property (readonly) MGLookBar *bar;
@property (readonly) MGLookSide *side;
@property (readonly) NSView *stage;
/// Text and buttons instead of the picture; nil when there is something to see.
@property (readonly) NSView *message;
/// What is known about the current file; nil until it was read.
@property (readonly) MGMedia *media;
/// The current file on this Mac; nil while it is elsewhere.
@property (copy, readonly) NSString *here;
@property (nonatomic) BOOL showsSide;

- (void)go:(NSInteger)by;
- (void)goTo:(NSUInteger)index;
/// Opens the current one again.
- (void)show;
/// Closes the file so that nothing holds it.
- (void)letGo;
/// "This file is not here any more" is shown.
@property (readonly) BOOL isLost;
/// A panel has read its folder again.
- (void)panelListed:(MGPanel *)panel;
- (BOOL)key:(NSEvent *)event;
- (void)say:(NSString *)text button:(NSString *)title run:(MGBlock)run;
/// The names, the counter and the list again.
- (void)tellName;
- (NSMenu *)moreMenu;
/// The current file is the same one under another name.
- (void)renamedTo:(NSString *)path from:(NSString *)old;
@end

/// Everything that changes files.
@interface MGLook (Work)
@property (readonly) BOOL canName;
- (void)startNaming;
- (void)endNaming;
/// `then` hears whether going on is possible: the name was saved, or nothing was typed.
- (void)finishNaming:(void (^)(BOOL good))then;
- (void)trash;
- (void)toOther:(BOOL)move;
@property (readonly) NSString *otherFolder;
- (void)takeBack:(BOOL)undo;
- (void)filesMoved:(NSNotification *)n;
- (void)suggest;
@end
