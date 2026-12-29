// What can come next in a command that is being typed.
#import "MGGitTyped.h"

/// What can stand where the cursor is.
typedef NS_ENUM(NSInteger, MGGitWanted) {
    MGGitWantsNothing, MGGitWantsCommand, MGGitWantsOption, MGGitWantsBranch,
    MGGitWantsVersion,         // branches, tags, then files
    MGGitWantsServer,
    MGGitWantsServerBranch,    // after the server
    MGGitWantsShelved, MGGitWantsFile,
};
/// The last word of a line that is being typed.
@interface MGGitTypingAt : NSObject
+ (instancetype)in:(NSString *)text;
@property (readonly) NSString *command, *word;
@property (readonly) MGGitWanted wanted;
@property (readonly) NSUInteger start;            // where the word begins in the text
@property (readonly) BOOL isAfterDashes;          // then a name may begin with "-"
@end

typedef NS_ENUM(NSInteger, MGGitSort) { MGGitSortCommand, MGGitSortOption, MGGitSortBranch, MGGitSortServerBranch, MGGitSortTag, MGGitSortServer, MGGitSortShelved, MGGitSortFile };
@interface MGGitSuggestion : NSObject
@property (readonly) MGGitSort sort;
@property (readonly) NSString *name;
/// What it is for in the language of the program, or who made the last commit, or as it is; may be nil.
@property (readonly) NSString *about;
@property (readonly) time_t time;                 // of that commit; 0 for none
@property (readonly) NSRange found;               // the typed text in the name
@property (readonly) NSString *line;              // the whole line after it was taken
@end

/// So many are shown.
extern const NSUInteger MGGitMostSuggestions;

/// Knows what the window knows already, so that nothing but options and files has to be asked for. One thread at a time.
@interface MGGitSuggester : NSObject
- (instancetype)initWithGit:(MGGit *)git;
@property (copy) NSArray<MGGitBranch *> *references;
@property (copy) NSArray<NSString *> *changed;                       // files, from the folder of the repository
@property (copy) NSDictionary<NSString *, NSNumber *> *counts;       // how often the user has typed a command
@property (readonly) MGGitNames *names;
/// Reads the names of all files under a folder before the first of them is wanted.
- (void)readFilesIn:(NSString *)folder;
/// Files, changes put aside and branches may be others now.
- (void)forget;
- (NSArray<MGGitSuggestion *> *)suggest:(NSString *)text within:(NSString *)folder;
@end
