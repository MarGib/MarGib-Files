// The disk that gets the copies. It is asked to write for sure, and to read again what it really holds.
#import <Foundation/Foundation.h>

typedef struct {
    int64_t free, block, largestFile;
    int64_t reserve;   // has to stay free
} MGRoom;

/// Tests bring their own one that lies, fills up or goes away.
@interface MGCopyDisk : NSObject
@property (class, readonly) MGCopyDisk *real;
/// The disk itself, not the place where it is attached. nil when it is not there. `path` does not have to exist yet.
- (NSString *)volumeOf:(NSString *)path;
/// Where the disk is attached now; nil when it is not.
- (NSString *)mountOf:(NSString *)volume;
/// The disk since it was connected: another one after every time that it was away. nil for a server.
- (NSString *)attachmentOf:(NSString *)path;
/// All zero when nobody knows.
- (MGRoom)roomAt:(NSString *)path;
/// Connected to this computer; not a server, and not a folder that a cloud program empties when it likes.
- (BOOL)isLocal:(NSString *)path;
- (BOOL)write:(NSData *)data to:(int)file at:(int64_t)offset error:(NSError **)error;
/// What this has confirmed survives the end of the program and of the system.
- (BOOL)sync:(int)file;
/// Everything, out of the memory of the disk too. `folders` are those that got new names: without them a power failure can leave
/// the content of a file on the disk and take its name.
- (BOOL)settle:(NSString *)path folders:(NSSet<NSString *> *)folders;
/// Reads a file from the disk itself, past the memory of the system, piece by piece. `each` stops it with NO.
- (BOOL)readAgain:(NSString *)path piece:(size_t)piece each:(BOOL (^)(const void *bytes, size_t length))each error:(NSError **)error;
@end
