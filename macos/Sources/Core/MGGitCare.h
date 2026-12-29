// Commits without a mishap: keys inside of files, files to ignore, parts of a file, the last commit once more.
#import "MGGitParts.h"

/// A file that can be recorded in part. A part is one place where something has changed, with a few lines around it.
@interface MGGitPatch : NSObject
@property (readonly) MGGitChange *change;
@property (readonly) NSUInteger count;
/// The first line that differs in a part: its number before (`old`) and after (`new`); 0 where it is not on that side.
- (void)first:(NSUInteger)part old:(NSUInteger *)old new:(NSUInteger *)new;
/// Which parts are to be recorded; all of them from the start.
@property NSIndexSet *chosen;
/// The same parts of the same text.
- (BOOL)isLike:(MGGitPatch *)other;
@end

typedef NS_ENUM(NSInteger, MGGitLast) { MGGitLastUnknown, MGGitLastNone, MGGitLastFree, MGGitLastSent, MGGitLastMerge };

@interface MGGit (Care)
/// Paths of files with a key in what was added. What was found is told to nobody.
- (NSSet<NSString *> *)withKeys:(NSArray<MGGitChange *> *)changes error:(NSError **)error;
+ (BOOL)hasKey:(NSString *)text;
/// A line for ".gitignore" that means just this path, and one for all files with its ending; nil when it has none.
+ (NSString *)patternFor:(NSString *)path;
+ (NSString *)patternForEndingOf:(NSString *)path;
/// Adds a line to ".gitignore" at the top of the repository, unless it is there.
- (BOOL)ignore:(NSString *)pattern error:(NSError **)error;
/// Whether Git has the file, or something in the folder.
- (BOOL)keeps:(NSString *)path;
/// Git keeps the file no more, and it stays on the disk.
- (BOOL)stopKeeping:(NSArray<NSString *> *)paths error:(NSError **)error;
/// Descriptions that the user has written here before, the newest first.
- (NSArray<NSString *> *)messages:(NSError **)error;
/// What the settings of Git want a description to begin with; nil for nothing.
- (NSString *)template:(NSError **)error;
/// A description without the lines with which a template explains itself.
+ (NSString *)withoutComments:(NSString *)text;

/// nil without an error for a file that can only be recorded whole.
- (MGGitPatch *)patch:(MGGitChange *)change error:(NSError **)error;
/// Whether the last commit can be corrected, and its description.
- (MGGitLast)last:(NSString **)message error:(NSError **)error;
/// Records whole files together with parts of others. The files on the disk are not touched.
- (BOOL)commit:(NSArray<MGGitChange *> *)whole parts:(NSArray<MGGitPatch *> *)parts message:(NSString *)message amend:(BOOL)amend error:(NSError **)error;
@end
