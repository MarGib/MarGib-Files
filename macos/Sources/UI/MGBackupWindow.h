// The preview of a backup: what would be copied, what is different in the clouds, earlier versions, and how every cloud stands.
#import "MGBackupKeeper.h"
#import "MGMain.h"
@class MGGitList;

/// From MGBackupPageCloud on, every number is one cloud.
typedef NS_ENUM(NSInteger, MGBackupPage) { MGBackupPageCopy, MGBackupPageThere, MGBackupPageDeleted, MGBackupPageOnlyThere, MGBackupPageNames, MGBackupPageVersions, MGBackupPageLeft, MGBackupPageCloud };

@interface MGBackupWindow : NSWindowController
+ (instancetype)open:(MGBackup *)backup app:(MGMain *)app page:(MGBackupPage)page;
/// After a change of language, theme or text size.
+ (void)refresh;
@property (readonly) MGBackup *backup;
@property (nonatomic) MGBackupPage page;
@property (readonly) MGGitList *pages, *list;
@end
