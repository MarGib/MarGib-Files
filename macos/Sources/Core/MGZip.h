// The parts of a ZIP file, so that a new one can be made of them without packing anything again. What is in them is not read here: that is
// left to the program that reads archives. In the background.
#import <Foundation/Foundation.h>

/// A file or a folder as it lies in the archive, with its header and what follows it.
typedef struct {
    uint64_t start;            // in the file
    uint64_t size, packed;
    uint32_t sum;
    uint32_t line;             // where its line in the list begins
    uint16_t flags, name, extra, comment;   // the last three are lengths in that line
} MGZipPart;

@interface MGZip : NSObject
/// Reads the list. nil for everything that is not quite ordinary, such as one in several files, or with something before its beginning: it can
/// be looked at, but not changed. `file` stays open as long as it is used. `from` is where the archive begins in it.
+ (instancetype)of:(int)file from:(off_t)from;
@property (readonly) NSUInteger count;
/// In the order in which they lie in the file, which is also that of the program that reads.
@property (readonly) const MGZipPart *parts;
- (NSData *)nameAt:(NSUInteger)index;
@property (readonly) NSData *comment;
/// Where the list begins: right after the last part.
@property (readonly) uint64_t end;
/// A change would break a digital signature: of a program, of a document, or of Android.
@property (readonly) BOOL isSigned;
@end

/// Writes a new ZIP out of parts of others. After an error everything else does nothing, and `error` tells why.
@interface MGZipWriter : NSObject
/// `file` is open for reading and writing. It is empty, or a copy of `old` that shares the disk with it: then the first parts that stay
/// are in their place already. `moved` hears how many bytes were copied since the last time, and says NO to stop.
+ (instancetype)to:(int)file copyOf:(int)old moved:(BOOL (^)(uint64_t bytes))moved;
/// Takes a part along as it is. `name` is a new name, with "/" at its end for a folder; nil when it keeps its own.
- (void)take:(NSUInteger)index of:(MGZip *)zip as:(NSString *)name;
- (void)folder:(NSString *)name;
/// Where the next part will begin. `file` stands there after it.
- (uint64_t)here;
/// A complete archive was written there by somebody else, and becomes a part of this one. `leave` are folders that are here already.
- (void)join:(BOOL (^)(NSString *name))leave;
/// The list, and what comes after it.
- (BOOL)finish:(NSData *)comment;
@property (readonly) NSError *error;
/// So many bytes were copied because the disk could not share them.
@property (readonly) uint64_t copied;
@property (readonly) NSUInteger count;
@end
