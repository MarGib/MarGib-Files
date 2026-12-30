// What the windows do with files of a server: the list of servers, the questions of ssh, and copies on this Mac for tools and other programs.
#import "MGMain.h"

/// A file of a server that is open in an editor or in another program. What is saved there goes back by itself.
@interface MGAway : NSObject
/// Where these files are; tests have a folder of their own.
@property (class, copy) NSString *folder;
/// The path of the panel, and the file on this Mac.
@property (readonly) NSString *path, *here;
@property (class, readonly) NSArray<MGAway *> *all;
/// Something was saved that the server does not have yet.
@property (readonly) BOOL changed;
/// At the end of the program. A file with a change that has not reached the server stays.
+ (void)finish;
/// Offers what an earlier run could not send.
+ (void)offerLeft:(MGMain *)app;
@end

@interface MGMain (Servers)
- (void)siteManager:(id)sender;
/// Shows what ssh wants to know. Main thread.
- (void)server:(MGServer *)server asks:(MGQuestion *)question;
/// Ends the connection; panels that show the server go home.
- (void)leaveServer:(NSString *)key;

/// Files for a tool that can only read a disk. Those of a server are fetched first, in the order of `items`; `done` deletes them again.
/// Nothing happens when the user gives up or something could not be fetched.
- (void)borrow:(NSArray<MGItem *> *)items then:(void (^)(NSArray<MGItem *> *here, MGBlock done))then;
/// Everything in the folder of a panel; its own path when it is on a disk, and nil for nil.
- (void)borrowFolder:(MGPanel *)panel then:(void (^)(NSString *here, MGBlock done))then;
/// Where a tool writes what is meant for `folder`: there, or for a server into a folder that `deliver:` sends off.
- (NSString *)deskFor:(NSString *)folder;
/// `path` is such a folder or something in it. NO when it is not. From any thread.
- (BOOL)deliver:(NSString *)path;
- (void)hand:(NSString *)path to:(NSString *)target done:(void (^)(NSError *error))done;
/// Says so when the disk of this Mac has not enough room.
- (void)roomFor:(int64_t)size then:(MGBlock)then;
/// Opens a file with its program, or in the editor.
/// The window of the sites. With a site it is chosen, and connected at once when nothing has to be typed for it; then the panel goes to `goal`.
- (void)sites:(MGSite *)site goal:(NSString *)goal in:(MGPanel *)panel;
- (void)openAway:(MGItem *)item editing:(BOOL)editing;
@end
