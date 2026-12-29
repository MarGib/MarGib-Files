// A server as a folder in a panel. Its paths are "server:<address>/var/www", and the server knows the part after its key.
#import "MGServer.h"
#import "MGSpace.h"

@interface MGServerSpace : NSObject <MGLoads>
+ (instancetype)of:(MGServer *)server;
/// The same for `MGSpaces kind:made:`, which keeps it itself.
+ (instancetype)new:(MGServer *)server;
@property (readonly) MGServer *server;
/// The space of a path; nil when it is on no server.
+ (instancetype)at:(NSString *)path;
/// "sftp://user@host/folder" as a path of a panel; nil when it is no address of a server.
+ (NSString *)pathOfAddress:(NSString *)address;
/// Files below a folder by name and by text, like MGTools does it on a disk.
- (void)search:(NSString *)folder name:(NSString *)name text:(NSString *)text limit:(NSUInteger)limit
     cancelled:(BOOL (^)(void))cancelled found:(void (^)(NSArray<MGItem *> *batch))found error:(NSError **)error;
/// Of an item of this space: what the server has now; nil when it is gone, or with an error when nobody knows.
- (MGItem *)now:(NSString *)path error:(NSError **)error;
/// The path as the server knows it, and the other way round.
- (NSString *)inside:(NSString *)path;
- (NSString *)outside:(NSString *)inside;
@end
