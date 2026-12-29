// Looks for a text or a name in the files that Git takes care of, on the disk or in a version from the past.
#import "MGGit.h"
#import "MGItem.h"

@interface MGGitHit : NSObject
@property (readonly) MGItem *item;
/// From 1; 0 when only a name was looked for.
@property (readonly) NSUInteger line;
/// Of the first place in the line, from 1, and how long it is.
@property (readonly) NSUInteger column, length;
/// The line, cut around that place, and where the place is in it.
@property (readonly) NSString *text;
@property (readonly) NSRange found;
@end

@interface MGGitFind : NSObject
/// `folder` is on the disk, where new files count too but not those that Git passes over, or it is the path of a `MGGitSpace`.
/// Capitals make no difference. `found` gets parts of the result, in the thread of the caller. nil for `git` opens the repository.
+ (BOOL)find:(NSString *)text name:(NSString *)name in:(NSString *)folder git:(MGGit *)git most:(NSUInteger)most
        stop:(MGGitStop)stop found:(void (^)(NSArray<MGGitHit *> *hits))found error:(NSError **)error;
@end
