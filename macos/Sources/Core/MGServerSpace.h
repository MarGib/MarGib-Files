// A server as a folder in a panel. Its paths are "server:<address>/var/www", and the server knows the part after its key.
#import "MGServer.h"
#import "MGSpace.h"

@interface MGServerSpace : NSObject <MGSpace>
+ (instancetype)of:(MGServer *)server;
@property (readonly) MGServer *server;
/// The space of a path; nil when it is on no server.
+ (instancetype)at:(NSString *)path;
/// The path as the server knows it, and the other way round.
- (NSString *)inside:(NSString *)path;
- (NSString *)outside:(NSString *)inside;
@end
