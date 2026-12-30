// "Compare and Send": what is different between a folder of this Mac and the one of its website on a server, and what was sent before.
#import "MGMain.h"
#import "MGWebKeeper.h"
@class MGGitList, MGDiffView;

typedef NS_ENUM(NSInteger, MGWebPage) { MGWebPageSend, MGWebPageNewer, MGWebPageBoth, MGWebPageOnlyThere, MGWebPageHistory, MGWebPageSkipped };

@interface MGWebWindow : NSWindowController
/// One window for each site. Compares when that was not done lately. `path` is chosen when it is in the list.
+ (instancetype)open:(MGWebKeeper *)keeper app:(MGMain *)app page:(MGWebPage)page path:(NSString *)path;
/// The one in front, or nil: questions about its server belong there.
+ (NSWindow *)windowOf:(MGServer *)server;
/// After a change of language, theme or text size.
+ (void)refresh;
@property (readonly) MGWebKeeper *keeper;
@property (nonatomic) MGWebPage page;
@property (readonly) MGGitList *list, *pages;
@property (readonly) MGDiffView *diff;
/// What is ticked, by path.
@property (readonly) NSArray<NSString *> *chosen;
@end
