// Reading folders: listing, sorting, comparing and measuring. Everything here is safe to call off the main thread.
#import "MGItem.h"

typedef NS_ENUM(NSInteger, MGSortKey) { MGSortKind, MGSortName, MGSortExtension, MGSortSize, MGSortModified, MGSortAttributes };

/// What one bulk directory read reports for each entry.
typedef struct {
    const char *name;
    int64_t size;
    time_t modified;
    uint32_t type;           // VREG, VDIR, VLNK...
    uint32_t mode;
    uint32_t flags;          // UF_HIDDEN, UF_IMMUTABLE, SF_DATALESS...
    uint16_t finderFlags;
} MGEntry;

/// Calls `visit` for every entry of an open directory (without "." and ".."). Return NO to stop. Returns 0 or errno.
int MGEnumerateDirectory(int fd, BOOL (^visit)(const MGEntry *entry));

/// What a look into a folder that both sides have has found. It compares names, sizes and dates, reads no file and follows no link.
@interface MGInside : NSObject {
@public
    NSUInteger different, hidden, links;   // hidden: differ as well, but hidden files are not shown; links: to folders, on both sides
    BOOL unread;                           // a folder could not be opened, or is only in the cloud
}
/// Worth telling.
@property (readonly) BOOL differs;
@end

@interface MGDirectory : NSObject
/// Lists a folder, ".." first. `error` is set when the folder could not be read.
+ (NSMutableArray<MGItem *> *)list:(NSString *)path showHidden:(BOOL)hidden error:(NSError **)error;
/// The items that pass, in their order. `test` runs on several threads at once, for different items.
+ (NSArray<MGItem *> *)filter:(NSArray<MGItem *> *)items by:(BOOL (^)(MGItem *item))test;
/// Every file below `path` in one list, with folders left out. Links are not followed and packages stay whole.
+ (NSMutableArray<MGItem *> *)listTree:(NSString *)path showHidden:(BOOL)hidden cancelled:(BOOL (^)(void))cancelled error:(NSError **)error;
+ (void)sort:(NSMutableArray<MGItem *> *)items by:(MGSortKey)key ascending:(BOOL)ascending;
/// By name and type folders always come first.
+ (void)sort:(NSMutableArray<MGItem *> *)items by:(MGSortKey)key ascending:(BOOL)ascending foldersFirst:(BOOL)foldersFirst;
+ (void)updateSizeRatios:(NSArray<MGItem *> *)items;

/// YES when the user turned on Full Disk Access, which answers all questions of macOS about folders at once. Never asks anything.
@property (class, readonly) BOOL hasFullAccess;
/// Looks again, because `hasFullAccess` remembers its answer.
+ (BOOL)lookForFullAccess;
/// Folders that the user has allowed one by one. They are not guarded any more.
@property (class, copy) NSSet<NSString *> *allowedFolders;
/// YES when macOS asks the user before `path` is read: Desktop, Documents, Downloads, clouds, other disks.
+ (BOOL)isGuarded:(NSString *)path;
/// The same for a folder that has such folders somewhere inside, like the home folder.
+ (BOOL)holdsGuarded:(NSString *)path;

/// Total size of a folder tree. Stays on one volume and never downloads iCloud files. Returns -1 when cancelled.
+ (int64_t)measure:(NSString *)path cancelled:(BOOL (^)(void))cancelled;
/// Adds the number of files to `files`.
+ (int64_t)measure:(NSString *)path files:(NSUInteger *)files cancelled:(BOOL (^)(void))cancelled;
+ (NSNumber *)cachedSizeOf:(NSString *)path;
+ (void)cacheSize:(int64_t)size of:(NSString *)path;
/// Forgets the size of `path`, everything under it and every folder above it.
+ (void)invalidateSizeOf:(NSString *)path;

/// Marks differences on the items themselves.
+ (void)compare:(NSArray<MGItem *> *)left with:(NSArray<MGItem *> *)right
     uniqueLeft:(NSUInteger *)uniqueLeft uniqueRight:(NSUInteger *)uniqueRight different:(NSUInteger *)different;
/// Goes through two folders to any depth. A folder that is missing as a whole counts as one difference. nil when cancelled; `seen` hears of
/// every folder.
+ (MGInside *)inside:(NSString *)left and:(NSString *)right showHidden:(BOOL)shown cancelled:(BOOL (^)(void))cancelled seen:(void (^)(void))seen;
/// The size of the disk that holds `path`, and what is free on it, in bytes. 0 when it does not say.
+ (int64_t)spaceAt:(NSString *)path free:(int64_t *)free;
/// "Free / size", or nothing.
+ (NSString *)freeSpaceText:(NSString *)path;
@end
