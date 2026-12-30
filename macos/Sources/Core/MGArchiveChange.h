// Changes inside a ZIP. A new archive is written beside the old one: what stays is copied as it is, still packed. The old one is not touched
// before the new one is complete and was read back. Then it stays open without a name, so that Undo can bring it back. In the background.
#import "MGArchiveSpace.h"
#import "MGTransfer.h"

@class MGAction, MGCopyOrder, MGStep;

/// Everything that one action changes. Paths are those inside, without "/" at the end.
@interface MGArchiveChange : NSObject
+ (instancetype)of:(MGArchiveSpace *)space job:(MGJob *)job;
/// With everything below.
- (void)remove:(NSString *)path;
- (void)name:(NSString *)path as:(NSString *)name;
/// Another one with the same content.
- (void)copy:(NSString *)path as:(NSString *)name;
- (void)folder:(NSString *)path;
/// A file, a link or a folder of this Mac, alone. `old` is what it replaces, which stays when the new one cannot be read.
- (void)add:(NSString *)file as:(NSString *)path replacing:(NSString *)old;
/// Writes everything at once, or nothing. The step for Undo goes to the action of the job.
- (BOOL)commit:(NSError **)error;
/// Files of this Mac that are in the archive now.
@property (readonly) NSSet<NSString *> *arrived;
@end

@interface MGArchiveChange (Carry)
/// Copies or moves into an archive, or within it, with the answers about names that are taken. Errors go to the job.
+ (void)carry:(NSArray<NSString *> *)paths into:(NSString *)folder move:(BOOL)move conflict:(MGConflict)conflict order:(MGCopyOrder *)order job:(MGJob *)job;
@end

@interface MGArchiveChange (Versions)
/// Brings back the version from before a step, or the one after it.
+ (BOOL)perform:(MGStep *)step undo:(BOOL)undo error:(NSError **)error;
/// Nobody shows the archive any more, so the space of its older versions is free again. nil means all of them.
+ (void)forget:(NSString *)archive;
/// Hears on the main thread of archives whose steps cannot be undone any more.
@property (class, copy) void (^forgotten)(NSString *archive);
@end
