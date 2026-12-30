// ZIP archives. Listing is done here; packing and unpacking use the tools that ship with macOS.
#import <Foundation/Foundation.h>

@interface MGArchiveEntry : NSObject
@property (copy) NSString *name;
@property int64_t size, packedSize;
@property (readonly) BOOL isFolder;
@end

@interface MGArchive : NSObject
+ (NSArray<MGArchiveEntry *> *)entriesOf:(NSString *)zip error:(NSError **)error;
/// The deepest folder that holds all of them.
+ (NSString *)commonFolderOf:(NSArray<NSString *> *)paths;
/// Packs files and folders, also from different folders: side by side, or with their folders when two share a name.
/// Does not overwrite `zip`.
+ (BOOL)pack:(NSArray<NSString *> *)paths to:(NSString *)zip error:(NSError **)error;
/// The same until `cancelled` says YES, and then without an error.
+ (BOOL)pack:(NSArray<NSString *> *)paths to:(NSString *)zip cancelled:(BOOL (^)(void))cancelled error:(NSError **)error;
/// Unpacks everything, or only `entries`, without leaving `folder` whatever the archive says.
+ (BOOL)unpack:(NSString *)zip entries:(NSArray<NSString *> *)entries to:(NSString *)folder error:(NSError **)error;
@end
