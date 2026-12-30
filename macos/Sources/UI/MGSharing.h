// Gives copies of files to other programs and pages. It prepares and opens; sending is always done by the user, over there.
#import "MGItem.h"
#import "MGShare.h"
#import "MGUI.h"

@interface MGSharing : NSObject
/// Opens the card with all ways above `rect`, or goes straight on to e-mail. Files that are elsewhere are brought first.
/// `say` shows a short message in the window of `view`.
+ (void)share:(NSArray<MGItem *> *)items mail:(BOOL)mail at:(NSView *)view rect:(NSRect)rect say:(void (^)(NSString *text))say;
/// A whole picture without its file, for programs that take no files.
+ (void)copyPicture:(NSString *)path say:(void (^)(NSString *text))say;
/// The card, or what was chosen on it and is not done yet.
@property (class, readonly) MGSharing *current;
/// Copies that are not needed any more. At the start and at the end of the program.
+ (void)sweep;

/// The program that answers to a scheme; tests put something else here.
@property (class, copy) NSURL *(^programFor)(NSString *scheme);
/// Everything that leaves this program goes through here: "page", "program", "files" for a program, "mail" and "system".
@property (class, copy) void (^open)(NSString *how, NSURL *target, NSArray<NSURL *> *files);

@property (readonly) NSPopover *popover;
@property (readonly) NSWindow *window;
@property (readonly) NSArray<NSString *> *paths;
- (void)chose:(MGSharePlace *)place;
/// Closes everything and takes the copies away, unless they were handed over.
- (void)leave;
@end

/// "program", "page" or "not installed"
NSString *MGShareOpens(MGSharePlace *place);
NSString *MGShareSymbol(MGSharePlace *place);
/// What writes e-mail when that is not Mail; nil until it was asked.
MGSharePlace *MGShareMail(void);
/// Asks for it.
void MGAskMail(NSWindow *parent, MGBlock then);
/// The program for e-mail takes files by itself.
BOOL MGMailTakesFiles(void);

/// The list of all places.
@interface MGSharePlaces : NSObject
/// `chosen` hears a place that was clicked, nil when the window was only closed.
+ (NSWindow *)show:(NSWindow *)parent chosen:(void (^)(MGSharePlace *place))chosen;
/// A name and an address or a program. `then` hears nil when the user gave up.
+ (NSWindow *)add:(NSWindow *)parent title:(NSString *)title name:(NSString *)name then:(void (^)(NSString *name, NSString *address))then;
@end

/// In the corner of the screen: what waits to be pasted, and can be dragged from here. It never takes the keyboard. There is at most one.
@interface MGShareCard : NSObject
@property (class, readonly) NSPanel *shown;
+ (void)prepare:(MGShareWork *)work name:(NSString *)name on:(NSScreen *)screen cancelled:(MGBlock)cancelled;
/// `place` as it is called, `note` about what is in the copies.
+ (void)ready:(NSArray<NSString *> *)files place:(NSString *)place note:(NSString *)note warns:(BOOL)warns on:(NSScreen *)screen;
+ (void)close;
@end

/// Up to three pictures of files, one behind the other.
@interface MGShareFace : NSView
+ (instancetype)files:(NSArray<NSString *> *)paths size:(NSSize)size;
/// Files that can be dragged from here.
@property (copy) NSArray<NSString *> *files;
@property (copy) MGBlock dropped;
@end
