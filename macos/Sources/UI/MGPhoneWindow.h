// Copying from phones: the work that goes on in the background, and the window in which it is chosen and followed.
#import "MGErase.h"
#import "MGMain.h"

/// All work with phones. It goes on without the window, and after a restart of the program by itself.
@interface MGPhoneWork : NSObject
@property (class, readonly) MGPhoneWork *shared;
@property (weak) MGMain *app;
@property (readonly) NSArray<MGImport *> *running;
/// Ended by the user, or waiting for a phone or a disk.
@property (readonly) NSArray<MGJournal *> *unfinished;
/// Looks for unfinished work, which goes on when its phone and its disk are there. Also after something was plugged in.
- (void)lookAround;
- (void)copy:(NSArray<MGPhoto *> *)photos from:(id<MGPhotoSource>)phone to:(NSString *)folder order:(MGOrder *)order move:(BOOL)move then:(void (^)(MGImport *import))then;
/// nil: from the phone that the journal names, also when it is not here yet.
- (MGImport *)goOn:(MGJournal *)journal from:(id<MGPhotoSource>)phone;
/// Shows which files may leave the phone, asks, and deletes them.
- (void)free:(MGImport *)import in:(NSWindow *)parent;
/// Until its result has been told.
- (BOOL)isErasing:(MGErase *)erase;
/// The program ends. `done` comes when every piece that was under way is on the disk.
- (void)leaveThen:(MGBlock)done;
@end

/// Another disk that could take the copies.
@interface MGOtherDisk : NSObject {
@public
    NSString *path, *name;
    int64_t free;
}
@end

@interface MGPhoneWindow : NSWindowController
/// Shows the work that is under way, or lets choose. nil: whichever phone is connected, or comes while the window is open.
+ (instancetype)show:(id<MGPhotoSource>)phone;
+ (void)follow:(MGImport *)import;
/// In the present language and theme.
+ (void)rebuild;
@end

/// The question before files leave the phone. Return and Escape say no.
void MGPhoneAskToErase(NSWindow *parent, MGErase *erase, BOOL hasSecondCopy, void (^answer)(BOOL yes));
/// What became of every file.
void MGPhoneReport(NSWindow *parent, MGImport *import, BOOL onlyFailed);
