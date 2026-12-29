// What the files of the Git core share among themselves.
#import "MGGit.h"
#import "MGFileOps.h"

// NSString compares by the rules of Unicode, where a colon with an accent is no colon. Git compares bytes, and so do these.
static inline NSRange MGAt(NSString *text, NSString *part) { return [text rangeOfString:part options:NSLiteralSearch]; }
static inline BOOL MGHas(NSString *text, NSString *part) { return text && MGAt(text, part).location != NSNotFound; }
/// What follows `start`; nil when the text begins in another way.
NSString *MGAfter(NSString *text, NSString *start);
/// What stands before `end`; nil when the text ends in another way.
NSString *MGBefore(NSString *text, NSString *end);
/// Splits at the first `mark`, or at the last one.
BOOL MGCut(NSString *text, NSString *mark, BOOL last, NSString **before, NSString **after);
/// At most `most` parts; the last one has the rest.
NSArray<NSString *> *MGSplit(NSString *text, NSString *mark, NSUInteger most);
/// Parts between zero bytes, without the empty one at the end. A name that is no Unicode cannot exist on a Mac, and is only shown.
NSArray<NSString *> *MGParts(NSData *data);
NSString *MGUTF8(NSData *data);
NSString *MGTrimmed(NSString *text);
/// `path` in the folder, where "" is the folder itself.
NSString *MGJoined(NSString *folder, NSString *path);
/// A small file of a repository, whole; nil when it is too large, elsewhere in the cloud, or no file.
NSData *MGSmallFile(NSString *path);
NSError *MGGitError(MGGitReason reason, NSString *details);

@interface MGGitFound ()
+ (instancetype)what:(NSString *)what hook:(NSString *)hook within:(NSString *)within;
@end

@interface MGGitPlace ()
+ (instancetype)at:(NSString *)root;
/// A repository without files of its own, as on a server.
+ (instancetype)bare:(NSString *)folder;
@property (readonly) BOOL inCloud;
@property (readonly) NSArray<MGGitFound *> *unusual, *hooks;
@end

@interface MGGitChange ()
@property NSString *path, *from;
@property MGSign sign;
@property BOOL isUntracked, isFolder, isPartlyPrepared;
@property NSInteger added, removed;
/// `code` is what was prepared and what has changed since: ".M"; "U" for a conflict and "?" for a new file.
+ (instancetype)code:(NSString *)code link:(BOOL)isLink path:(NSString *)path from:(NSString *)from;
/// Both names, because a new name is recorded and taken back as one thing.
@property (readonly) NSArray<NSString *> *paths;
@end

@interface MGGitCommit ()
/// From the words of "git blame".
+ (instancetype)facts:(NSDictionary<NSString *, NSString *> *)facts;
@end

@interface MGGitDiff ()
@property BOOL isBinary;
@property int64_t sizeBefore, sizeAfter;
+ (instancetype)added:(NSString *)path error:(NSError **)error;
@end

@interface MGGitAnswer : NSObject
@property int code;
@property NSMutableData *output;
@property NSString *errors;
@property BOOL isCut;   // there was more than was asked for
@property (readonly) NSError *problem;
+ (MGGitReason)reason:(NSString *)errors;
/// Files in an error about changes that would be lost.
+ (NSArray<NSString *> *)endangered:(NSString *)errors;
/// "Receiving objects:  45% (45/100), 1.2 MiB | 3 MiB/s"
+ (BOOL)progress:(NSString *)line step:(MGGitStep *)step percent:(int *)percent;
@end

/// One run of Git. No shell takes part, the program is named by its whole path, and what comes from the surroundings of this
/// program cannot send Git to another repository.
@interface MGGitCall : NSObject
@property NSString *folder;
/// Of the repository, when `folder` is one inside of it.
@property NSString *top;
@property NSArray<NSString *> *arguments;
/// Goes to the input, where any number of paths fits.
@property NSArray<NSString *> *names;
/// Goes there as it is, instead of names.
@property NSData *input;
/// For Git alone, such as another list of prepared files.
@property NSDictionary<NSString *, NSString *> *surroundings;
@property BOOL changes;       // NO: only reads, and leaves no trace
@property BOOL notLiteral;    // for the one command that refuses to take every path as it is
@property NSTimeInterval limit;
@property NSUInteger most;    // stops when more bytes than this came out
@property (copy) MGGitStop stop;
@property (copy) MGGitProgress progress;
/// Takes the output piece by piece, instead of keeping it. Git waits as long as this does.
@property (copy) void (^received)(const char *bytes, NSUInteger length);
/// Errors come the same way, in the order in which everything was written.
@property BOOL joinsErrors;
/// What Git has printed. Anything but success is an error.
- (NSData *)run:(NSError **)error;
/// For commands that say something with their code.
- (MGGitAnswer *)answer:(NSError **)error;
- (MGGitAnswer *)start:(NSString *)program arguments:(NSArray<NSString *> *)arguments error:(NSError **)error;
@end

@interface MGGit ()
/// Reads and leaves no trace, so it never stands in the way of another program.
- (MGGitCall *)ask:(NSArray<NSString *> *)arguments;
/// Changes something, or speaks with the server.
- (MGGitCall *)act:(NSArray<NSString *> *)arguments;
/// The present branch; "" without one.
@property (readonly) NSString *branch;
/// Until then only one folder is asked about, because the whole repository took too long.
@property (atomic) CFAbsoluteTime slowUntil;
@end

/// One commit of "git log -z" for +[MGGitCommit parse:].
extern NSString *const MGGitLogFormat;

@interface MGGit (Sending)
/// "git push" with these words at its end.
- (MGGitSent)send:(NSArray<NSString *> *)what stop:(MGGitStop)stop progress:(MGGitProgress)progress error:(NSError **)error;
@end

@class MGGitPoint;
@interface MGGit (Halfway)
/// The folder of this program inside of the one of Git.
- (NSString *)ownFolder:(NSError **)error;
/// After all conflicts are solved the changes stand in the files, not prepared, as they were before. The entry stays.
- (BOOL)finishShelf:(NSError **)error;
/// Takes away everything that came from the entry. Its files had no other changes, or Git would have refused.
- (BOOL)abortShelf:(NSError **)error;
/// The operation of this program that is still open, and what has to be done when it is over.
@property (readonly) MGGitPoint *openPoint;
- (NSInteger)afterAll:(MGGitPoint *)point;
- (NSArray<MGGitCommit *> *)log:(NSArray<NSString *> *)what error:(NSError **)error;
@end

@interface MGGit (Versions)
/// The name of an empty folder, which depends on the kind of the repository.
- (NSString *)nothing:(NSError **)error;
- (MGGitDiff *)diff:(MGGitChange *)change versions:(NSArray<NSString *> *)versions error:(NSError **)error;
/// `options` come before the versions.
- (MGGitDiff *)diff:(MGGitChange *)change options:(NSArray<NSString *> *)options versions:(NSArray<NSString *> *)versions error:(NSError **)error;
/// 0 when there is no such file in the version.
- (int64_t)sizeOf:(NSString *)path in:(NSString *)version;
@end

@interface MGGit (Typing)
/// Whether a typed command can be taken back, and how it is.
- (NSInteger)wayBeforeTyped:(MGGitPoint *)point error:(NSError **)error;
- (BOOL)goBeforeTyped:(MGGitPoint *)point error:(NSError **)error;
@end
@interface MGGit (Chain)
/// What a typed command changes is known only at its end: `ending` tells it, and leaves `after` empty when there is nothing to
/// go back to. Returns the code of `work`, or -1 when nothing was run.
- (int)recordTyped:(NSString *)reference before:(NSString *)before copy:(NSString *)copy error:(NSError **)error by:(int (^)(void))work ending:(BOOL (^)(NSString **after, NSString **kept, NSString **more))ending;
- (NSString *)write:(NSData *)words parents:(NSArray<NSString *> *)parents error:(NSError **)error;
@end

@interface MGGit (Calls)
/// A command that gets these paths through its input.
- (MGGitCall *)act:(NSString *)command on:(NSArray<NSString *> *)paths;
/// What stands under the whole name of a reference: "" for nothing, nil for an error.
- (NSString *)targetOf:(NSString *)reference error:(NSError **)error;
@end

/// Options that keep Git from running programs for a comparison.
extern NSString *const MGGitDiffOptions;

/// What this program records for itself has its name, because the name of the user belongs to the work of the user.
NSDictionary<NSString *, NSString *> *MGGitOwnName(void);

/// The words of a line of options.
NSArray<NSString *> *MGWords(NSString *text);
