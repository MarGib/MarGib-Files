// Copying and moving when a server is on one side, or on both. MGTransfer hands over such paths by itself.
#import "MGSpace.h"
#import "MGTransfer.h"

@interface MGCarry : NSObject
/// One of the paths, or the folder, is on a server.
+ (BOOL)carries:(NSArray<NSString *> *)paths to:(NSString *)folder;
/// What is in the way, as pairs of the item that arrives and the one that is there. Files inside of folders that both sides have are told
/// instead of the folders. nil when a server could not be asked.
+ (NSArray<NSArray<MGItem *> *> *)clashesOf:(NSArray<NSString *> *)paths in:(NSString *)folder most:(NSUInteger)most error:(NSError **)error;
+ (MGJob *)transfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move conflict:(MGConflict)conflict completion:(void (^)(MGJob *job))completion;
/// One file for a look, in a folder that is made for it.
+ (BOOL)fetch:(MGItem *)item from:(id<MGLoads>)space to:(NSString *)path cancelled:(BOOL (^)(void))cancelled error:(NSError **)error;
/// Deletes for good: servers have no Trash.
+ (MGJob *)remove:(NSArray<MGItem *> *)items completion:(void (^)(MGJob *job))completion;
@end
