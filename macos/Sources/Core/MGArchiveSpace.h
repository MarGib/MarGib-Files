// An archive as a folder of a panel. The list is read once; the files stay packed until somebody looks at them or copies them out.
// Its paths are "archive:<the archive>/posts/2026". An archive in another space, such as an archive, is brought to this Mac first.
#import "MGArchive.h"
#import "MGSpace.h"

@interface MGArchiveSpace : NSObject <MGLoads>
/// For `MGSpaces kind:made:`. Only the key is read; the disk is asked later. nil when it is no key, or lies too deep in others.
+ (instancetype)new:(NSString *)key;
/// The path for a panel that leads into the archive at a path, which may lie in a space itself.
+ (NSString *)pathInto:(NSString *)archive;
/// The space of a path; nil when it is no archive.
+ (instancetype)at:(NSString *)path;
/// "/Users/alex/photos.zip/2024" for a path of a panel, and the other way round: nil when no archive lies on the way. The second one asks the disk.
+ (NSString *)plain:(NSString *)path;
+ (NSString *)fromPlain:(NSString *)path;
/// Two files of archives, by their sums, or by size and time where one has none.
+ (MGLikeness)item:(MGItem *)one as:(MGItem *)other;
/// The file on a disk in which a path lies, or the path itself.
+ (NSString *)onDisk:(NSString *)path;
/// Whether a tab still shows something of this key. Lists and passwords stay in memory only so long.
@property (class, copy) BOOL (^shows)(NSString *key);
+ (void)sweep;
/// Copies of archives that lie in others. The user is not asked for them, so they have their own folder, gone at the end.
+ (void)finish;

/// Where the archive is, maybe in another space.
@property (readonly) NSString *path;
/// The list that is there already; asks no disk. nil while it is being read.
@property (readonly) MGArchive *archive;
/// The list, read again when the archive has changed. In the background.
- (MGArchive *)open:(BOOL (^)(void))cancelled error:(NSError **)error;
- (NSString *)inside:(NSString *)path;
- (NSString *)outside:(NSString *)inside;
/// Why nothing can be changed in it; nil when it can. Known when it was opened.
@property (readonly) NSString *closed;
/// The archive was written anew, and this is its list already.
- (void)adopt:(MGArchive *)archive;
/// What has a path now. In the background.
- (MGItem *)now:(NSString *)path error:(NSError **)error;
/// Finds files below a folder by name, and by a text in those that are not too large. They are read once, in the order of the archive.
- (void)search:(NSString *)folder name:(NSString *)name text:(NSString *)text limit:(NSUInteger)limit
     cancelled:(BOOL (^)(void))cancelled found:(void (^)(NSArray<MGItem *> *batch))found error:(NSError **)error;
/// Names that are not Unicode are read as those of this language from now on.
@property (copy) NSString *language;
@end
