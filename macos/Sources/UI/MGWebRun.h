// Lets files of a website go as a line of the queue, and asks about those that could not go without the user.
#import "MGMain.h"
#import "MGWebKeeper.h"

@interface MGWebRun : NSObject
/// Files that go there, files that disappear there, and files that come here. `then` runs when nothing is open any more.
+ (void)send:(NSArray<MGWebFile *> *)up remove:(NSArray<MGWebFile *> *)away fetch:(NSArray<MGWebFile *> *)down of:(MGWebKeeper *)keeper app:(MGMain *)app in:(NSWindow *)window then:(MGBlock)then;
/// Puts an earlier version back: a file that is kept here goes to the place of `file`.
+ (void)restore:(NSString *)kept as:(MGWebFile *)file of:(MGWebKeeper *)keeper app:(MGMain *)app in:(NSWindow *)window then:(MGBlock)then;
/// Something that the user has started is on its way.
+ (BOOL)works:(MGWebKeeper *)keeper;
/// The names of files below each other, but no more than eight.
+ (NSString *)namesOf:(NSArray<MGWebFile *> *)files;
@end
