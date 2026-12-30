// Archives in the main window: opening them like folders, unpacking, packing, checking, and the card behind the path.
#import "MGArchiveChange.h"
#import "MGMain.h"

@interface MGMain (Archives)
/// Passwords, and what a tab still shows. Before the first panel is made.
- (void)watchArchives;
/// Shows what is inside in the active panel, or in a new tab. A large one that has to be copied first only after a question.
- (void)enter:(MGItem *)archive tab:(BOOL)tab;
/// A file that is itself in an archive: a copy that can only be read opens in its program. Programs are not started.
- (void)openPacked:(MGItem *)item;
/// nil for the usual program.
- (void)openPacked:(MGItem *)item with:(NSURL *)program;
/// Asks when so much would come out of so little that somebody may have meant harm. Paths that are in no archive go on at once.
- (void)trust:(NSArray<NSString *> *)paths then:(MGBlock)then;
- (void)showArchiveCard:(MGPanel *)panel at:(NSView *)pill;
/// Writes changes into the archive as one step for Undo, which the panels show then. NO when it can only be read, and the user hears why.
- (BOOL)change:(NSString *)folder title:(NSString *)title work:(void (^)(MGArchiveSpace *space, MGArchiveChange *change))work then:(MGBlock)then;
/// Asks and takes files out of their archive.
- (void)removePacked:(NSArray<MGItem *> *)items;
/// Files of a phone, a server or another archive do not go into an archive directly. NO and a word to the user for those.
- (BOOL)takes:(NSArray<NSString *> *)paths into:(NSString *)folder;
/// The folder on a disk or a server next to an archive, or for what is made from files that lie where nobody can write.
- (NSString *)writableFor:(NSString *)folder;
@end
