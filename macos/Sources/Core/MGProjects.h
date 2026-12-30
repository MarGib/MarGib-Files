// "My Projects": folders that the user works in. The list keeps entries of kinds that this version does not know.
#import "MGGit.h"

/// The list has changed.
extern NSNotificationName const MGProjectsChanged;

@interface MGProject : NSObject
@property (readonly) NSString *path, *name;
@end

@interface MGProjects : NSObject
/// Kept in the settings under `key`.
- (instancetype)initWithKey:(NSString *)key;
@property (class, readonly) MGProjects *shared;
/// Repositories, in the order in which they came.
@property (readonly) NSArray<MGProject *> *repositories;
- (BOOL)has:(NSString *)path;
/// The folder of a repository. Nothing happens when it is there already.
- (void)add:(NSString *)path;
/// Only from the list; the files stay.
- (void)remove:(NSString *)path;
/// For what else belongs to the list: entries of a kind, as they are kept. One that is the same in the values of `keys` is replaced.
- (NSArray<NSDictionary *> *)entriesOf:(NSString *)kind;
- (void)setEntry:(NSDictionary *)entry same:(NSArray<NSString *> *)keys;
/// Those that have all these values.
- (void)removeEntry:(NSDictionary *)like;
@end

typedef NS_ENUM(NSInteger, MGProjectKind) {
    MGProjectQuiet,   // on a server, not trusted yet, or too large
    MGProjectGone,    // its folder was moved, or its disk is not there
    MGProjectKnown,
};
/// What waits in a repository, as far as this Mac knows without asking a server.
@interface MGProjectState : NSObject
/// For the background.
+ (instancetype)of:(NSString *)path program:(MGGitProgram *)program;
/// What somebody else has found out already; nil when that is not everything.
+ (instancetype)of:(MGGitStatus *)status in:(MGGitPlace *)place;
@property (readonly) MGProjectKind kind;
@property (readonly) NSUInteger changes, ahead, behind;
@property (readonly) NSDate *asked;   // when the server was asked; nil without a server
@property (readonly) BOOL hasServer;
@end
