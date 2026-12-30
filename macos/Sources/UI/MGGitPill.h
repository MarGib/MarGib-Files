// The sign of a repository behind the path: branch, changes, what waits to be sent or got, and where the server is.
// Behind the path of an archive: its format, how many files it has, and a lock when it has a password.
#import "MGArchive.h"
#import "MGGitRepo.h"
#import "MGVisuals.h"

@interface MGGitPill : MGButton <MGFits>
/// Its card is open: the tooltip would lie on it.
@property (nonatomic) BOOL open;
/// nil hides it.
- (void)show:(MGGitRepo *)repo;
- (void)showArchive:(MGArchive *)archive;
/// Takes what fits into `space` and returns its width. The words "no changes" go first, then the middle of the name, the
/// place of the server and the whole name; the picture of a branch and a dot for changes always stay.
- (CGFloat)fit:(CGFloat)space;
/// "GitHub", the name of the server, or that there is none.
+ (NSString *)serverOf:(MGGitAddress *)address;
+ (NSString *)symbolOf:(MGGitAddress *)address;
/// "The server was asked 12 minutes ago."
+ (NSString *)askedText:(NSDate *)when;
/// A word for a sign; nil for none.
+ (NSString *)wordFor:(MGSign)sign;
+ (NSColor *)colorFor:(MGSign)sign;
@end
