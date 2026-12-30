// Single-step file operations. None of them ever overwrites an existing file.
#import <Foundation/Foundation.h>

@class MGAction;

NSError *MGError(NSString *message);
NSError *MGPosixError(int code, NSString *path);
/// Own words for an error of somebody else, which the problem log still gets to see.
NSError *MGErrorFrom(NSString *message, NSError *why);
/// Whether a link stays in the folder that it is copied with; `deep` folders lie between them. ".." after a name could lead through another link.
BOOL MGStaysInside(NSString *target, int deep);

@interface MGFileOps : NSObject
+ (BOOL)exists:(NSString *)path;
+ (BOOL)isFolder:(NSString *)path;
/// Both paths lead to the same file on disk, however they are spelled.
+ (BOOL)isSameFile:(NSString *)a as:(NSString *)b;
/// Whether two folders are one, however they are reached: over a link, over another connection, or as a disk of this Mac. Numbers of
/// files and paths cannot tell that. A new empty folder is made in one of them, and the other one is asked for it. A connection that breaks meanwhile leaves an empty folder behind, never a file with another name.
typedef NS_ENUM(uint8_t, MGTwins) { MGTwinsDoubt, MGTwinsNo, MGTwinsYes };
+ (MGTwins)make:(BOOL (^)(NSString *name))make other:(MGTwins (^)(NSString *name))other take:(BOOL (^)(NSString *name))take;
/// The answer of a folder of this Mac for `other`. macOS remembers what is on a network disk, and says for a while that something new is
/// not there without asking the server. Only making something always reaches it.
+ (MGTwins)folder:(NSString *)folder has:(NSString *)name;
/// Takes such an empty folder away.
+ (BOOL)take:(NSString *)folder;
/// On a disk of another computer, so what macOS says about it may be old.
+ (BOOL)isFar:(NSString *)path;
/// A real folder on a network disk where a link to another folder looks the same, so nobody can tell what is deleted with it. Asks no server
/// unless the path is on such a disk.
+ (BOOL)mayBeElsewhere:(NSString *)path;
/// `folder` lies inside `ancestor`, or is it. Resolves symbolic links.
+ (BOOL)isFolder:(NSString *)folder inside:(NSString *)ancestor;
/// "photo (1).jpg", "photo (2).jpg"... whichever is free first. Returns `path` itself when nothing is there.
+ (NSString *)freePathFor:(NSString *)path;
/// For something of the kind of `item`: what is at `path` may be a folder where a file arrives.
+ (NSString *)freePathFor:(NSString *)path like:(NSString *)item;
/// Asks `taken` instead of the disk. `item` tells whether it is a folder.
+ (NSString *)freePathFor:(NSString *)path like:(NSString *)item taken:(BOOL (^)(NSString *path))taken;

/// Returns an error for names that cannot be used, nil when the name is fine.
+ (NSError *)validateName:(NSString *)name;
+ (BOOL)rename:(NSString *)from to:(NSString *)to error:(NSError **)error;
+ (BOOL)createEmptyFile:(NSString *)path error:(NSError **)error;
/// Replaces the content of a file, all or nothing.
+ (BOOL)write:(NSData *)data to:(NSString *)path error:(NSError **)error;
/// Copies one file with its metadata, through a temporary file, so a failed copy never damages `to`.
+ (BOOL)copyFile:(NSString *)from to:(NSString *)to replace:(BOOL)replace error:(NSError **)error;
/// NO when files of this disk can only be deleted for good.
+ (BOOL)hasTrash:(NSString *)path;
/// Moves to Trash, or deletes for good when `permanently`. Returns what is still there because its disk has no Trash, and the first other error.
/// What went to the Trash is noted in `action`, which may be nil.
+ (NSArray<NSString *> *)remove:(NSArray<NSString *> *)paths permanently:(BOOL)permanently action:(MGAction *)action error:(NSError **)error;
/// Returns the new path in the Trash, or nil.
+ (NSString *)trash:(NSString *)path error:(NSError **)error;
/// Straight into the Trash of iCloud Drive; nil when the file is not there or the move fails.
+ (NSString *)trashInICloud:(NSString *)path;
@end
