// Archives in the main window: opening them like folders, unpacking, packing, checking, and the card behind the path.
#import "MGArchiveSpace.h"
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
/// The folder on a disk or a server next to an archive, or for what is made from files that lie where nobody can write.
- (NSString *)writableFor:(NSString *)folder;
@end
