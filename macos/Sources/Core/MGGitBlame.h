// Who wrote each line of a file, and when.
#import "MGGit.h"

@interface MGGitBlame : NSObject
/// The output of "git blame --porcelain".
+ (instancetype)parse:(NSData *)output;
/// A file on the disk, or in a version from the past. Lines that only have other spaces than before count as old. `git` is needed
/// only for the disk, and then not always. In the background.
+ (instancetype)of:(NSString *)path git:(MGGit *)git error:(NSError **)error;
@property (readonly) NSUInteger count;
/// nil for a line that is not recorded yet, and after the end.
- (MGGitCommit *)commitOf:(NSUInteger)line;
@end
