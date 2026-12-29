// Brings a whole repository from a server, or begins a new one.
#import "MGGit.h"

typedef NS_ENUM(NSInteger, MGGitWrong) {
    MGGitNotWrong,
    MGGitNoAddress,     // nothing that Git would take from a server
    MGGitHasPassword,   // it would stay readable in the settings of the repository
};

@interface MGGitClone : NSObject
/// The address as Git gets it, also out of a copied command. nil when it is `wrong`.
+ (NSString *)address:(NSString *)text wrong:(MGGitWrong *)wrong;
/// What its folder is called; "" when the address does not say it.
+ (NSString *)nameOf:(NSString *)address;
/// Whether something that was copied is surely meant for this, and is not only the address of some page.
+ (BOOL)isLikely:(NSString *)text;
/// Into a folder that does not exist yet. When it does not work out, that folder goes away again and nothing else.
+ (BOOL)clone:(NSString *)address to:(NSString *)folder program:(MGGitProgram *)program stop:(MGGitStop)stop progress:(MGGitProgress)progress error:(NSError **)error;
/// In a folder with or without files, which stay as they are. `taken` is the repository that the folder belongs to already.
+ (BOOL)create:(NSString *)folder program:(MGGitProgram *)program taken:(NSString **)taken error:(NSError **)error;
@end

@interface MGGit (Submodules)
/// Whether others belong into this one.
@property (readonly) BOOL hasSubmodules;
/// NO when this Git had a known hole in bringing them. The system may have mended it without a new number.
@property (readonly) BOOL isSafeForSubmodules;
- (BOOL)getSubmodules:(MGGitStop)stop progress:(MGGitProgress)progress error:(NSError **)error;
@end
