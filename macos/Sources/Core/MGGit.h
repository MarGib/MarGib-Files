// Folders that belong to a Git repository. What a folder is can be told without running Git at all; everything else is asked
// from the Git of the system, and only after the settings of the repository were looked at: they can name programs that Git
// runs for as little as a look at what has changed. Nothing here belongs on the main thread except +[MGGitStatus signsIn:].
#import <Foundation/Foundation.h>

/// From the least to the most important.
typedef NS_ENUM(uint8_t, MGSign) { MGSignNone, MGSignInside, MGSignDeleted, MGSignChanged, MGSignNew, MGSignRenamed, MGSignConflict };
/// "•", "D", "M", "N", "R", "!"
NSString *MGSignLetter(MGSign sign);

extern NSErrorDomain const MGGitDomain;
typedef NS_ERROR_ENUM(MGGitDomain, MGGitReason) {
    MGGitUnknown = 1, MGGitCancelled, MGGitTooLong,
    MGGitNotTrusted,        // the user has to agree first: `found`
    MGGitUnfinished,        // a merge or the like was begun elsewhere
    MGGitWouldOverwrite,    // these files would lose changes that are not recorded: `files`
    MGGitNotOwner, MGGitBusy, MGGitLogin, MGGitServerKey, MGGitUnreachable,
    MGGitBehind,            // the server has something that is not here yet
    MGGitBothSides,         // both the server and this Mac have something new
    MGGitRefused, MGGitNoAuthor, MGGitNoServer,
};
@class MGGitFound, MGGitDiff, MGGitCommit, MGGitBranch, MGGitCall;
@interface NSError (MGGit)
@property (readonly) NSArray<MGGitFound *> *gitFound;
@property (readonly) NSArray<NSString *> *gitFiles;
/// The words of Git, without names and passwords in addresses.
@property (readonly) NSString *gitDetails;
@end

typedef NS_ENUM(NSInteger, MGServer) { MGServerNone, MGServerGitHub, MGServerOther, MGServerFolder };

/// Where a repository is sent to. Names and passwords in it are never shown.
@interface MGGitAddress : NSObject
+ (instancetype)address:(NSString *)url;
/// Whether Git only connects to it. "ext::command" would run a program, and a dash would be an option.
+ (BOOL)isPlain:(NSString *)url;
/// A message without names and passwords in addresses.
+ (NSString *)cleaned:(NSString *)text;
@property (readonly) MGServer kind;
/// "owner/project", the name of the server, or a folder.
@property (readonly) NSString *name;
/// The page of the repository, nil when it is not likely to have one.
@property (readonly) NSString *page;
/// The page of a file at a commit or on a branch; only for GitHub.
- (NSString *)pageOf:(NSString *)path version:(NSString *)version folder:(BOOL)isFolder;
@end

/// A careful reader of .git/config. It knows only the plain form that Git itself writes for ordinary settings. Whatever else is
/// there is `unusual`, so a difference to Git can lead to a needless question, never to a program that starts unasked.
@interface MGGitConfig : NSObject
+ (instancetype)parse:(NSData *)text;
@property (readonly) NSArray<NSString *> *unusual, *remotes, *addresses;
@property (readonly) BOOL isBare, composesNames;
@property (readonly) NSString *worktree;
/// The remote that belongs to a branch, then "origin", then the first.
- (NSString *)remoteFor:(NSString *)branch;
- (MGGitAddress *)addressFor:(NSString *)branch;
/// The branch of the server that a branch follows; NO for none.
- (BOOL)upstreamOf:(NSString *)branch remote:(NSString **)remote name:(NSString **)name;
@end

/// Something that can run a program: a line of the settings, or a hook.
@interface MGGitFound : NSObject
@property (readonly) NSString *what;
@property (readonly) NSString *hook;     // its path
@property (readonly) NSString *within;   // the folder of another repository that has it
@end

typedef NS_ENUM(NSInteger, MGUnfinished) { MGUnfinishedNone, MGUnfinishedMerge, MGUnfinishedRebase, MGUnfinishedCherryPick, MGUnfinishedRevert, MGUnfinishedBisect };

@interface MGGitPlace : NSObject
/// The repository that a folder is in. nil for servers, network disks and the insides of ".git".
+ (instancetype)find:(NSString *)folder;
@property (readonly) NSString *root, *own, *common;   // files; branch and prepared changes; settings, history and hooks
@property (readonly) MGGitConfig *config;
@property (readonly) MGUnfinished unfinished;
/// When the server was asked for the last time; nil for never.
@property (readonly) NSDate *lastFetch;
/// The branch, or seven signs of a commit (`detached`), or nil when only Git can tell.
- (NSString *)head:(BOOL *)detached;
+ (NSString *)head:(NSData *)text detached:(BOOL *)detached;
/// The path as Git writes it, from the folder of the repository; "" is that folder. nil when it lies elsewhere.
- (NSString *)relative:(NSString *)path;
@end

/// Repositories that the user trusts, with what was found in them at that time. Something new means a new question.
@interface MGGitTrust : NSObject
/// Kept in the settings under `key`; nil keeps nothing.
- (instancetype)initWithKey:(NSString *)key;
@property (class, readonly) MGGitTrust *shared;
- (BOOL)has:(MGGitPlace *)place found:(NSArray<MGGitFound *> *)found;
- (void)add:(MGGitPlace *)place found:(NSArray<MGGitFound *> *)found;
- (void)remove:(NSString *)folder;
@property (readonly) NSArray<NSString *> *folders;
@end

@interface MGGitChange : NSObject
@property (readonly) NSString *path, *from;   // from the folder of the repository; `from` is the name before
@property (readonly) MGSign sign;
@property (readonly) BOOL isUntracked, isFolder;
/// Another program has prepared one part of the changes, and there are more.
@property (readonly) BOOL isPartlyPrepared;
/// Whether there is a last version to go back to.
@property (readonly) BOOL canRestore;
/// Lines, in a comparison of versions; -1 for what is not text.
@property (readonly) NSInteger added, removed;
@end

/// Signs for the names in one folder.
@interface MGGitSigns : NSObject
@property (readonly) BOOL isEmpty;
- (MGSign)signOf:(NSString *)name;
@end

/// The one thing that makes sense now.
typedef NS_ENUM(NSInteger, MGGitNext) { MGGitNextNothing, MGGitNextFinish, MGGitNextGet, MGGitNextCommit, MGGitNextSend };
/// `ahead` is -1 for a branch that the server does not know.
MGGitNext MGGitNextStep(BOOL unfinished, NSUInteger conflicts, NSUInteger changes, NSInteger ahead, NSInteger behind, BOOL server);

@interface MGGitStatus : NSObject
+ (instancetype)parse:(NSData *)output;
@property (readonly) NSString *branch, *commit, *upstream;   // nil: without a branch, before the first commit, without a server
/// Commits to send and to get; -1 when the branch of the server does not exist.
@property (readonly) NSInteger ahead, behind;
@property (readonly) NSArray<MGGitChange *> *changes;
/// Only one folder was looked at, because the whole repository takes too long.
@property (readonly) BOOL isPartial;
/// `folder` as from -[MGGitPlace relative:].
- (MGGitSigns *)signsIn:(NSString *)folder;
@end

typedef NS_ENUM(NSInteger, MGGitDoubt) { MGGitDoubtNone, MGGitDoubtSecret, MGGitDoubtLarge, MGGitDoubtFolder };
typedef NS_ENUM(NSInteger, MGGitStep) { MGGitPreparing, MGGitReceiving, MGGitSending, MGGitFinishing };
typedef NS_ENUM(NSInteger, MGGitSent) { MGGitSentNo, MGGitSentDone, MGGitSentNothing };
typedef void (^MGGitProgress)(MGGitStep step, int percent);
typedef BOOL (^MGGitStop)(void);

/// The Git that is installed, new enough for this program.
@interface MGGitProgram : NSObject
/// Never /usr/bin/git, which opens a window of macOS where the tools of Apple are missing.
+ (instancetype)find;
/// Looks again after the user has installed it.
+ (void)forget;
/// "2.17" when there is only one that is too old; nil otherwise.
@property (class, readonly) NSString *tooOld;
+ (instancetype)at:(NSString *)path;
+ (BOOL)version:(int[2])version in:(NSString *)text;
@property (readonly) NSString *path;
@property (readonly) int major, minor;
@end

/// A repository together with the program that works on it. Before every call its settings are looked at again.
@interface MGGit : NSObject
- (instancetype)initWithPlace:(MGGitPlace *)place program:(MGGitProgram *)program trust:(MGGitTrust *)trust;
@property (readonly) MGGitPlace *place;
@property (readonly) MGGitProgram *program;
/// Fails with what was found when Git may not be run here before the user agrees.
- (BOOL)check:(BOOL)change error:(NSError **)error;
- (void)trust:(NSArray<MGGitFound *> *)found;
- (BOOL)checkFinished:(NSError **)error;
- (NSError *)errorFor:(MGGitReason)reason details:(NSString *)details;
@end

@interface MGGit (Files)
/// The whole repository, or only `folder` of it when that takes too long.
- (MGGitStatus *)status:(NSString *)folder error:(NSError **)error;
/// Lets Git remember what it has looked at, which makes the next look faster. It writes, so it can run a hook.
- (BOOL)refresh:(NSError **)error;
/// Which of the names in a folder Git ignores, in the composed form of Unicode.
- (NSSet<NSString *> *)ignoredIn:(NSString *)folder names:(NSArray<NSString *> *)names error:(NSError **)error;
/// The same with new folders replaced by the files in them. What stays a folder is a repository of its own, or has too many.
- (MGGitStatus *)withNewFiles:(MGGitStatus *)status error:(NSError **)error;
/// Why a new file should not be recorded without a thought.
- (MGGitDoubt)doubt:(MGGitChange *)change;
+ (BOOL)isSecret:(NSString *)name;
- (MGGitDiff *)diff:(MGGitChange *)change error:(NSError **)error;
/// Records the chosen files, whole. What another program has prepared and is not chosen stays prepared.
- (BOOL)commit:(NSArray<MGGitChange *> *)changes message:(NSString *)message error:(NSError **)error;
- (BOOL)hasAuthor;
- (NSString *)authorName;
- (NSString *)authorName:(NSString **)mail;
/// The same with the address: "Name, name@example.com".
- (NSString *)author;
/// Only for this repository.
- (BOOL)setAuthor:(NSString *)name email:(NSString *)email error:(NSError **)error;
/// Puts back the last version of files. The present ones go to the Trash first; when one cannot, nothing changes.
/// Returns [place in the Trash, path] for each of them.
- (NSArray<NSArray<NSString *> *> *)restore:(NSArray<MGGitChange *> *)changes error:(NSError **)error;
@end

typedef NS_ENUM(uint8_t, MGGitLineKind) { MGGitSame, MGGitAdded, MGGitRemoved, MGGitGap };
@interface MGGitLine : NSObject
@property (readonly) MGGitLineKind kind;
@property (readonly) NSUInteger old, new;   // from 1; 0 for none
@property (readonly) NSString *text;
@end
@interface MGGitDiff : NSObject
+ (instancetype)parse:(NSData *)output;
@property (readonly) NSArray<MGGitLine *> *lines;
@property (readonly) BOOL isBinary;
/// Before and after, of what is not text.
@property (readonly) int64_t sizeBefore, sizeAfter;
@property (readonly) BOOL isCut;
@end

@interface MGGitDiff (Words)
/// Which signs of a line that was replaced are other ones: whole words, before and after. NO when the two have too little in
/// common for that to say anything.
+ (BOOL)words:(NSString *)before to:(NSString *)after removed:(NSIndexSet **)removed added:(NSIndexSet **)added;
/// The line on the other side of a removed or added one, when a line was replaced; NSNotFound otherwise.
- (NSUInteger)partnerOf:(NSUInteger)line;
@end

@interface MGGitCommit : NSObject
+ (NSArray<MGGitCommit *> *)parse:(NSData *)output;
/// The output of "git diff" with -z and --name-status or --raw, and after it --numstat.
+ (NSArray<MGGitChange *> *)parseFiles:(NSData *)output;
/// Stands above all others for what is not recorded yet; its identifier is empty.
+ (instancetype)changesOn:(NSString *)commit;
@property (readonly) NSString *identifier, *author, *mail, *subject;
@property (readonly) NSArray<NSString *> *parents;
@property (readonly) time_t time;
@end

typedef NS_ENUM(uint8_t, MGGitKind) { MGGitHere, MGGitThere, MGGitTag };   // a branch of this Mac, one of the server, a tag
@interface MGGitBranch : NSObject
/// Names of remotes are needed, because they can have a slash.
+ (NSArray<MGGitBranch *> *)parse:(NSString *)output remotes:(NSArray<NSString *> *)remotes;
@property (readonly) MGGitKind kind;
@property (readonly) NSString *name, *remote, *upstream;   // `remote`: only on that server
@property (readonly) NSString *identifier;                 // of its last commit
@property (readonly) BOOL isCurrent, isGone;               // gone: the branch of the server does not exist any more
@property (readonly) NSInteger ahead, behind;              // against that of the server
@property (readonly) NSString *author, *mail, *subject;    // of the last commit
@property (readonly) time_t time;
/// "origin/main"
@property (readonly) NSString *shown;
/// How Git is told of it without a doubt.
@property (readonly) NSString *reference;
/// Whether each of the words is somewhere in the name; `places` are where. Case and accents do not matter.
- (BOOL)has:(NSArray<NSString *> *)words places:(NSMutableIndexSet *)places;
+ (NSArray<NSString *> *)wordsOf:(NSString *)text;
/// Those to be listed: a branch of the server that is on this Mac as well is shown there. The present one comes first.
+ (NSArray<MGGitBranch *> *)listed:(NSArray<MGGitBranch *> *)all;
@end

/// Who made the last commit of a branch. Git knows no owner of one.
@interface MGGitPerson : NSObject
/// Those with the most branches first; the address tells them apart.
+ (NSArray<MGGitPerson *> *)of:(NSArray<MGGitBranch *> *)branches;
+ (NSString *)initials:(NSString *)name;
/// Always the same one of six for an address.
+ (NSUInteger)colorOf:(NSString *)mail;
@property (readonly) NSString *name, *mail;
@property (readonly) NSUInteger count;
@end

@interface MGGit (Past)
/// All words of the author about a commit.
- (NSString *)messageOf:(MGGitCommit *)commit mail:(NSString **)mail error:(NSError **)error;
- (NSArray<MGGitChange *> *)filesOf:(MGGitCommit *)commit error:(NSError **)error;
- (MGGitDiff *)diff:(MGGitChange *)file in:(MGGitCommit *)commit error:(NSError **)error;
/// Whether a server is known to have it.
- (BOOL)isSent:(NSString *)commit;
/// The page of a file on GitHub at the present commit, or on the branch when the server does not have that commit yet.
/// nil without an error for other servers.
- (NSString *)linkTo:(NSString *)path folder:(BOOL)isFolder sent:(BOOL *)isSent error:(NSError **)error;

/// Branches of this Mac and of the servers, and tags; the latest ones first.
- (NSArray<MGGitBranch *> *)references:(NSError **)error;
/// The branches of these that are to be listed.
- (NSArray<MGGitBranch *> *)branches:(NSError **)error;
/// The one that others are compared with: what the server names, or "main", or "master"; nil when there is none of these.
- (MGGitBranch *)mainOf:(NSArray<MGGitBranch *> *)all;
/// Changes the files to those of another branch. Git refuses when changes would be lost.
- (BOOL)switchTo:(MGGitBranch *)branch error:(NSError **)error;
- (BOOL)isBranchName:(NSString *)name;
- (BOOL)isTagName:(NSString *)name;
/// Starts a branch and changes to it: here, where files stay as they are, or at a commit.
- (BOOL)createBranch:(NSString *)name at:(NSString *)commit error:(NSError **)error;
/// Stays on this Mac. `message` may be empty.
- (BOOL)createTag:(NSString *)name at:(NSString *)commit message:(NSString *)message error:(NSError **)error;
/// The commit and its changes as a text that "git am" understands.
- (BOOL)savePatch:(NSString *)commit to:(NSString *)file error:(NSError **)error;

/// Where the present branch is sent to; NO without a branch or a server.
- (BOOL)target:(NSString **)remote branch:(NSString **)branch isNew:(BOOL *)isNew;
/// Asks the server what is new, and changes no files.
- (BOOL)fetch:(MGGitStop)stop progress:(MGGitProgress)progress error:(NSError **)error;
/// Gets what is new. When both sides have something new, no file changes.
- (BOOL)pull:(MGGitStop)stop progress:(MGGitProgress)progress error:(NSError **)error;
/// Sends the commits of the present branch. What the server has and this Mac has not is never overwritten.
- (MGGitSent)push:(MGGitStop)stop progress:(MGGitProgress)progress error:(NSError **)error;
/// The output of "git push --porcelain" for one branch: 0 when it says nothing about one.
+ (MGGitSent)parsePush:(NSString *)output reason:(MGGitReason *)reason;
@end

/// Two versions. A version is a commit or whatever Git takes for one; nil is the files on the disk, and at most one can be that.
/// "" is nothing at all, like "HEAD" before the first commit.
@interface MGGit (Compare)
/// The commit that is meant by an identifier, a branch or a tag; nil without an error when there is none.
- (NSString *)commitOf:(NSString *)text error:(NSError **)error;
/// Where the two parted; nil without an error when they have nothing in common.
- (NSString *)commonOf:(NSString *)one and:(NSString *)other error:(NSError **)error;
/// Commits that only one of them has.
- (BOOL)count:(NSInteger *)before :(NSInteger *)after from:(NSString *)from to:(NSString *)to;
/// `paths` may be nil for everything.
- (NSArray<MGGitChange *> *)changesFrom:(NSString *)from to:(NSString *)to paths:(NSArray<NSString *> *)paths error:(NSError **)error;
/// `whole`: with all lines that are the same, too.
- (MGGitDiff *)diff:(MGGitChange *)file from:(NSString *)from to:(NSString *)to whole:(BOOL)whole ignoreSpaces:(BOOL)ignore error:(NSError **)error;
/// nil when it has more than `most` bytes, or is not there.
- (NSData *)content:(NSString *)path in:(NSString *)version most:(NSUInteger)most;
- (BOOL)save:(NSString *)path in:(NSString *)version to:(NSString *)file error:(NSError **)error;
@end
