// Files of a phone or a server that were brought to this Mac only to be looked at. They are gone when the program ends.
#import "MGSpace.h"
#import "MGUI.h"

@interface MGFetched : NSObject
@property (class, readonly) MGFetched *shared;
/// The file on this Mac, when it was already looked at.
- (NSString *)known:(MGItem *)item;
/// What a file on this Mac is a copy of; nil when it is none.
- (MGItem *)originOf:(NSString *)path;
/// Brings it. `asked` when the user waits for just this file; otherwise the next file takes its place.
/// `then` gets the path, or an error, or neither when it was given up. Main thread.
- (void)bring:(MGItem *)item asked:(BOOL)asked then:(void (^)(NSString *path, NSError *error))then;
/// A small picture of a file that is too large to be brought for a look.
- (void)pictureOf:(MGItem *)item then:(void (^)(NSImage *picture))then;
/// What was shown last, until the next file is there.
@property (copy) NSString *shown;
/// An empty folder for copies, which only this user can read. It is gone when the program ends.
- (NSString *)newFolder;
/// Gives up what the user waits for. NO when that is nothing.
- (BOOL)stop;
- (void)forget;
@end
