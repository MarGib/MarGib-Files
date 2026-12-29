// A folder as it was at some commit, for a panel. It is bound to the commit and not to the name of a branch or a tag, so what is
// shown never changes; the name is only for people. Its paths are "git:<repository>:<commit>:<name>/posts/2026".
#import "MGGit.h"
#import "MGSpace.h"

@interface MGGitSpace : NSObject <MGLoads>
/// For `MGSpaces kind:made:`. Only the key is read; the disk is asked later. nil when it is no key.
+ (instancetype)new:(NSString *)key;
/// `commit` is a whole identifier, `folder` lies in the repository.
+ (NSString *)pathOf:(NSString *)folder in:(NSString *)root commit:(NSString *)commit called:(NSString *)name;
/// The space of a path; nil when it is no version of a repository.
+ (instancetype)at:(NSString *)path;
@property (readonly) NSString *root, *commit, *name;
/// The commit itself, once something was listed.
@property (readonly) MGGitCommit *facts;
/// Only for tests: how a repository is opened.
@property (class) MGGit *(^opens)(NSString *root);
/// "" is the folder of the repository.
- (NSString *)inside:(NSString *)path;
/// The repository, when it still has this version. In the background.
- (MGGit *)ready:(NSError **)error;
/// Everything below a folder.
- (NSArray<MGItem *> *)below:(NSString *)path cancelled:(BOOL (^)(void))cancelled error:(NSError **)error;
/// An error of Git in the words of a panel.
+ (NSError *)said:(NSError *)error;
/// Whether an item is what a file on the disk is. In the background.
- (MGLikeness)item:(MGItem *)item like:(NSString *)file cancelled:(BOOL (^)(void))cancelled;
@end
