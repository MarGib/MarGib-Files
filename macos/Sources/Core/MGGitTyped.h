// A command for Git that the user has typed. No shell takes part, so everything that would need one is told apart before
// anything runs, and what a command would take away is known before it begins.
#import "MGGitParts.h"

/// The words of a line, as a shell would pass them on; "git" at the beginning is typed out of habit. nil when that is not
/// clear: `sign` is what only a shell understands, or 0 for a quotation mark without its other half.
NSArray<NSString *> *MGGitWordsIn(NSString *text, unichar *sign);
/// A word as it has to be typed.
NSString *MGGitQuoted(NSString *word);

/// The words after the name of a command, taken apart. Names of options stand in one text, with spaces between them.
@interface MGGitOptions : NSObject
+ (instancetype)of:(NSArray<NSString *> *)words command:(NSString *)command;
/// Neither options nor what belongs to them, and everything after "--", nil without it.
@property (readonly) NSArray<NSString *> *plain, *paths;
@property (readonly) NSString *letters;              // short options, each for itself
@property (readonly) NSArray<NSString *> *names;     // long ones, as they were typed
/// Whether an option is there. Git also takes the beginning of a long name; what could be another one as well counts here
/// too, because a question too many does no harm.
- (BOOL)has:(NSString *)letters or:(NSString *)names;
- (NSString *)value:(NSString *)names;
@end

/// All names that this Git knows. `others` are scripts that come with Git, and those of other people.
@interface MGGitNames : NSObject
@property (readonly) NSArray<NSString *> *builtin, *others, *shown, *aliases;
@end
/// Those that are used most.
NSArray<NSString *> *MGGitCommon(void);

typedef NS_ENUM(NSInteger, MGGitVerdict) {
    MGGitVerdictNone,       // there was an error
    MGGitVerdictNothing,    // nothing but options, or nothing at all
    MGGitVerdictRun,
    MGGitVerdictForeign,    // a program that does not belong to Git
    MGGitVerdictRefused,    // `word` leads to another repository or to other settings
    MGGitVerdictNoSuch,     // there is no such command, and `like` may have been meant
    // These have to go to the Terminal:
    MGGitVerdictEditor, MGGitVerdictAsks, MGGitVerdictPrograms,
};

/// A command that is ready to run, after every alias was put into its own words.
@interface MGGitTyped : NSObject
/// `at` is where the name stands in the words.
- (instancetype)initWith:(NSArray<NSString *> *)words name:(NSUInteger)at;
@property (readonly) NSArray<NSString *> *before, *rest;   // options of Git itself, and what follows the name
@property (readonly) NSString *name;
@property (readonly) NSArray<NSString *> *words;
@property (readonly) MGGitOptions *options;
/// Only prints how the command is used, whatever else is there.
@property (readonly) BOOL isHelp;
@end

typedef NS_ENUM(NSInteger, MGGitDanger) {
    MGGitDangerDiscard,         // files go back to what is recorded
    MGGitDangerClean,           // files that Git does not know are deleted
    MGGitDangerRemove,          // files are deleted from the disk and from Git
    MGGitDangerForce,           // the branch of a server is written over
    MGGitDangerServerDelete,    // branches or tags disappear from a server
    MGGitDangerBranch,          // branches of this Mac are deleted or moved
    MGGitDangerTag, MGGitDangerStash,
    MGGitDangerRewrite,         // commits that a server has are written anew
    MGGitDangerRescue,          // the data from which Git finds lost commits
    MGGitDangerUnknown,
};
/// So many commits are read; more are only "and others".
extern const NSUInteger MGGitMostLost;

/// What a command would take away.
@interface MGGitLoss : NSObject
@property (readonly) MGGitDanger danger;
/// Files that lose changes or are deleted, and those that Git does not know and would write over, which go to the Trash first.
@property (readonly) NSArray<NSString *> *files, *covered;
@property (readonly) NSArray<MGGitCommit *> *commits;
@property (readonly) NSArray<NSString *> *names;    // branches, tags or descriptions of changes put aside
@property (readonly) NSUInteger sent;               // so many of the commits are on a server
@property (readonly) NSArray<NSString *> *ends;     // commits at which the server stands now
@property (readonly) BOOL isUnknown, canUndo;       // unknown: it could not be found out completely
@end

@interface MGGit (Typed)
- (MGGitNames *)names:(NSError **)error;
- (MGGitVerdict)judge:(NSArray<NSString *> *)words names:(MGGitNames *)names typed:(MGGitTyped **)typed word:(NSString **)word like:(NSString **)like error:(NSError **)error;
/// The long options of a command. Only what belongs to Git itself is asked, because anything else could simply run.
- (NSArray<NSString *> *)optionsOf:(NSString *)command names:(MGGitNames *)names;
/// In a folder inside of the repository, where the names of files mean what they mean in a terminal.
- (MGGitCall *)call:(NSArray<NSString *> *)arguments within:(NSString *)folder;
@end

@interface MGGit (Losses)
/// nil without an error when no question is needed. A command that cannot be judged is asked about as well.
- (MGGitLoss *)lossOf:(MGGitTyped *)typed within:(NSString *)folder error:(NSError **)error;
/// A copy of all changes in known files, as a commit that nothing leads to yet; nil when Git cannot make one.
- (NSString *)copyOfChanges NS_RETURNS_NOT_RETAINED;
@end

@interface MGGit (Running)
/// Runs a command, with a point to go back to where it changes something. What it takes away has to be what the user has
/// agreed to. Returns its code, or -1 with an error.
- (int)run:(MGGitTyped *)typed within:(NSString *)folder agreed:(MGGitLoss *)loss stop:(MGGitStop)stop received:(void (^)(const char *bytes, NSUInteger length))received error:(NSError **)error;
@end
