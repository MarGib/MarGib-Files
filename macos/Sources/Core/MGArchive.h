// Archives that can be looked through like folders: ZIP, 7z, RAR, TAR and more. A small program reads them (see MGReader.h), and here
// is what they mean: parts, names, passwords and folders. Nothing here belongs on the main thread, unless it says so.
#import "MGReader.h"
#import <sys/stat.h>

typedef NS_ENUM(uint8_t, MGPackedKind) {
    MGPackedFile, MGPackedFolder, MGPackedLink,
    MGPackedCopy,      // another name of a file that is in the archive once
    MGPackedSpecial,   // a device, a socket or a pipe; these are never unpacked
};

/// One file or folder of an archive.
@interface MGPacked : NSObject {
@public
    uint32_t number;           // its place in the archive; MGNoNumber for a folder that is only known from the names of its files
    uint32_t source;           // of the content; for a copy that of the first name
    MGPackedKind kind;
    BOOL encrypted, hasSum;
    uint16_t mode;
    uint32_t sum;              // CRC-32
    int64_t size;              // -1 when the archive does not tell it. Of a folder with everything inside
    time_t time;               // 0 when not known
    NSString *path;            // without "/" at the beginning and at the end. No two have the same
    NSString *target;          // where a link leads
    NSMutableArray<MGPacked *> *inside;   // of a folder
}
@property (readonly) NSString *name;
@end
extern const uint32_t MGNoNumber;

/// Asks for a password and waits for the answer. It gets the name of the archive or of the file in it, and whether a password was wrong.
/// nil ends the work.
typedef NSString *(^MGPasswordAsker)(NSString *name, BOOL wrong);

@interface MGArchive : NSObject
/// Not for the main thread: reads the beginning of the file.
+ (BOOL)isArchive:(NSString *)path;
/// The same by the name alone. Documents and programs that are ZIP files inside are not among them.
+ (BOOL)isArchiveName:(NSString *)name;
/// Documents and programs that are archives inside. They open in their programs, and as archives only when asked.
+ (BOOL)isArchiveInside:(NSString *)name;
/// The name without what the archive added: "photos.tar.gz", "photos.part2.rar" and "photos.7z.001" give "photos".
+ (NSString *)stemOf:(NSString *)name;
/// How the user is asked, on any thread but the main one. Passwords that have worked are tried first; they are nowhere but in memory.
@property (class, copy) MGPasswordAsker asks;
+ (void)forgetPasswords;

/// Any part opens the whole archive. A password is asked for only when even the names are encrypted.
+ (instancetype)open:(NSString *)path cancelled:(BOOL (^)(void))cancelled error:(NSError **)error;
@property (readonly) NSString *path;
@property (readonly) NSArray<NSString *> *parts;
/// The first part that is not there: files from the parts before it can still be read.
@property (readonly) NSString *missing;
/// "ZIP", "RAR", "TAR.GZ".
@property (readonly) NSString *format;
@property (readonly) MGPacked *top;
/// Every entry in the order of the archive, also folders that are named twice. Those that lead out of it have their names as they are.
@property (readonly) NSArray<MGPacked *> *all;
- (MGPacked *)at:(NSString *)path;
@property (readonly) NSUInteger fileCount, folderCount;
@property (readonly) int64_t size, packedSize;
@property (readonly) BOOL encrypted;
/// Every file has a sum, so a test can tell whether it is whole.
@property (readonly) BOOL hasSums;
/// Names that lead out of any folder, a known trick of harmful archives. They are never unpacked.
@property (readonly) NSArray<NSString *> *unsafe;
/// Names were written in an old code page, which had to be guessed. `readNamesAs:` takes that of a language instead.
@property (readonly) BOOL hasOldNames;
- (void)readNamesAs:(NSString *)language;
/// The only folder at the top, when everything lies in it: unpacking needs no other one around it.
@property (readonly) NSString *singleFolder;
/// Bytes that have to be unpacked before this file and with it.
- (int64_t)wayTo:(MGPacked *)file;
/// So much comes out of so little that the user should be asked first.
- (BOOL)isSuspicious:(int64_t)size;

/// Gives out files in the order of the archive, each once. `begun` says whether it is wanted at all; `over` gets the error, or nil.
/// Returns why the rest could not be read; the files it stands for are told one by one as well.
- (void)read:(NSArray<MGPacked *> *)files cancelled:(BOOL (^)(void))cancelled begun:(void (^)(MGPacked *file))begun
        more:(BOOL (^)(MGPacked *file, const void *bytes, NSUInteger length))more over:(void (^)(MGPacked *file, NSError *error))over;
/// The password that opens its files; asks when it is not known yet. nil when nothing is locked, or the user has none.
- (NSString *)password:(BOOL (^)(void))cancelled;
/// The file is still the one that was read.
- (BOOL)isStill:(const struct stat *)now;
/// It has got another name since it was read.
- (void)lies:(NSString *)path;
/// The password of this file is known or not needed.
- (BOOL)canRead:(MGPacked *)file;
/// Reads everything and compares the sums. Gives back what is damaged, nil when it was cancelled. `moved` hears of bytes of the archive.
- (NSArray<NSString *> *)test:(BOOL (^)(int64_t done, int64_t all))moved;
@end
