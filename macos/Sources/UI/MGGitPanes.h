// The parts of the window of Git. Each of them has its own work; the window holds them together, and speaks with the server.
#import "MGGitLines.h"
#import "MGGitViews.h"
#import "MGGitWindow.h"
#import "MGGitWork.h"

@protocol MGGitHost <NSObject>
@property (readonly) MGGitRepo *repo;
@property (readonly) NSWindow *window;
/// All branches and tags, as they were read last; nil until then.
@property (readonly) NSArray<MGGitBranch *> *references;
/// Name and address of who commits here; nil when Git does not know.
@property (readonly) NSString *author, *mail;
/// Something is being changed, or spoken with the server.
@property (readonly) BOOL isBusy;
@property (readonly) BOOL isSpeaking;
/// Why nothing can be shown; nil when everything is as it should be.
@property (readonly) NSString *trouble;
@property (nonatomic) MGGitSheet page;
/// A sentence for some seconds.
- (void)say:(NSString *)text;
/// Work that changes something, with the buttons off until it is done.
- (void)work:(BOOL (^)(MGGit *git, NSError **error))work then:(void (^)(BOOL done))then;
- (void)server:(MGGitAsk)what then:(MGBlock)then;
- (void)switchTo:(MGGitBranch *)branch;
- (void)newBranchAt:(NSString *)commit called:(NSString *)place;
- (void)showHistoryOf:(MGGitBranch *)branch;
- (void)compareWithMain:(MGGitBranch *)branch;
- (void)record:(MGAction *)action;
@end

/// Parts next to each other. One of them takes what the others leave; the gaps can be dragged, and the widths are kept.
@interface MGGitSplit : NSView
/// For each part its least, its usual and its greatest width; the usual one is 0 for the part that takes the rest.
+ (instancetype)with:(NSArray<NSView *> *)parts widths:(NSArray<NSArray<NSNumber *> *> *)widths name:(NSString *)name;
@property (readonly) NSArray<NSView *> *parts;
/// The first part is not shown.
@property (nonatomic) BOOL hidesFirst;
@end

/// The differences of one file, with its name above.
@interface MGGitFileView : NSView
- (instancetype)initWithButtons:(NSArray<MGGitButton *> *)buttons;
@property (readonly) MGGitHead *head;
@property (readonly) NSTextField *note;
@property (readonly) MGGitDiffView *diff;
@property (readonly) MGGitChange *file;
@property (nonatomic) BOOL withStrip;
/// Stands behind the numbers.
@property (nonatomic, copy) NSString *place;
/// The lines are there now.
@property (copy) MGBlock shown;
/// Something else than text. YES when it was shown in `extra`, which covers the lines.
@property (copy) BOOL (^binary)(MGGitDiff *diff);
@property (nonatomic) NSView *extra;
/// `read` runs in the background.
- (void)show:(MGGitChange *)file of:(MGGitRepo *)repo with:(MGGitDiff *(^)(NSError **error))read;
@end

/// What fills the middle and the right of the window.
@interface MGGitPane : NSObject
- (instancetype)initWithHost:(id<MGGitHost>)host;
@property (weak, readonly) id<MGGitHost> host;
@property (readonly) NSView *center, *right;
/// The repository, its branches or the buttons may be other ones.
- (void)update;
- (void)showButtons;
@property (readonly) NSArray<NSView *> *stops;   // for F6
/// The window of differences for what is chosen.
- (void)compare;
- (void)edit;
- (BOOL)find;   // NO: there is nothing to search in
/// Return, with Shift or without, and Esc. NO: the window may do with them what it likes.
- (BOOL)enter:(BOOL)back;
- (BOOL)escape;
@end

@interface MGGitChanges : MGGitPane
@property (readonly) MGGitList *list;
/// Chosen as soon as it is known.
@property (copy) NSString *wanted;
- (void)commitAndSend:(BOOL)send;
- (void)keepDraft;
@end

@interface MGGitHistory : MGGitPane
/// Only commits that touched it; "" for all.
- (void)showPath:(NSString *)path isFile:(BOOL)isFile;
/// Only what belongs to a branch or tag; nil for all.
- (void)showBranch:(MGGitBranch *)branch;
/// Only commits of one person; nil for everybody.
- (void)showPerson:(NSString *)name mail:(NSString *)mail;
/// Goes to a commit, as soon as it is read.
- (void)go:(NSString *)commit;
/// The user wants to see all commits again.
@property (copy) MGBlock cleared;
@property (readonly) MGGitList *list, *files;
@property (readonly) NSSearchField *field;
@end

/// The column on the left: the two pages, branches with their search, people, tags.
@interface MGGitSide : NSView
- (instancetype)initWithHost:(id<MGGitHost>)host;
- (void)update;
- (void)find;
/// From the field into the list. NO when nothing is there.
- (BOOL)down;
@property (readonly) MGGitList *list;
@property (readonly) NSSearchField *field;
/// The history shows everybody again.
- (void)forget;
/// A person was chosen for the history as well; nil for everybody.
@property (copy) void (^person)(NSString *name, NSString *mail);
@end

/// One of two versions that are compared.
@interface MGGitVersion : NSObject
+ (instancetype)disk;
+ (instancetype)last;
+ (instancetype)branch:(MGGitBranch *)branch;
+ (instancetype)commit:(MGGitCommit *)commit;
/// What was before it.
+ (instancetype)before:(MGGitCommit *)commit;
+ (instancetype)named:(NSString *)name reference:(NSString *)reference;
@property (readonly) NSString *name, *reference, *symbol;   // `reference` is nil for the disk
@end

/// The window of differences. There is only one of them.
@interface MGGitCompare : NSWindowController
/// `paths` may be nil for everything, and `file` is shown first.
+ (instancetype)open:(MGGitRepo *)repo from:(MGGitVersion *)from to:(MGGitVersion *)to paths:(NSArray<NSString *> *)paths file:(NSString *)file;
/// What a branch has that the other one has not.
+ (void)open:(MGGitRepo *)repo branch:(MGGitBranch *)branch against:(MGGitBranch *)main in:(NSWindow *)window;
@property (class, readonly) MGGitCompare *current;
/// After a change of language, theme or text size.
+ (void)refresh;
/// The first one for a comparison, which the user has marked.
@property (class) MGGitVersion *marked;
@property (readonly) MGGitDiffView *diff;
@property (readonly) MGGitList *list;
@end

/// A window with keys of its own; those of the main menu belong to the main window.
@interface MGGitFrame : NSWindow
/// Everything that is pressed, before anybody else gets it. YES when it was used.
@property (copy) BOOL (^pressed)(unichar key, NSEventModifierFlags flags);
@end
