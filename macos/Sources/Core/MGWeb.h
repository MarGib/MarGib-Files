// A website that somebody works on: a folder of this Mac, and the one on a server that it belongs to. Two folders that nobody has saved
// as a site are one, too, only without a name.
#import <Foundation/Foundation.h>
@class MGServer, MGWebRecord;

@interface MGWeb : NSObject
/// Where records and earlier versions are kept; tests have a folder of their own.
@property (class, copy) NSString *folder;
/// Those that are saved, in the order in which they came.
@property (class, readonly) NSArray<MGWeb *> *all;
/// The saved one for these two folders, or a new one. `there` is a path of a panel on a server.
+ (instancetype)of:(NSString *)here and:(NSString *)there;
/// The saved site that a path of a panel lies in, on either side, and the path from its folder: "" is the folder itself.
+ (instancetype)at:(NSString *)path relative:(NSString **)relative;
/// What is not looked at, unless the user says something else.
@property (class, readonly) NSArray<NSString *> *usual;
/// Files that a pattern of the usual list keeps on this Mac because they hold passwords or keys.
+ (BOOL)isSecret:(NSString *)name;
/// The same for a pattern that somebody wants to take away.
+ (BOOL)guardsSecrets:(NSString *)pattern;

/// The same two folders always have the same one, so what was sent stays known.
@property (readonly) NSString *ident;
@property (readonly) NSString *here, *there;
@property (copy) NSString *name;
@property (copy) NSString *address;              // "https://example.org"; empty when nobody has told it
@property (copy) NSArray<NSString *> *skipped;   // names with * and ?; "/name" only at the top
@property BOOL atOnce;                           // what is saved goes to the server by itself
@property BOOL direct;                           // the user agreed that files are written straight, where the server allows nothing else
@property BOOL compared;                         // somebody has seen a whole comparison
/// Kept in "My Projects".
@property (readonly) BOOL isSaved;
- (void)save;
/// Only from the list; the files stay on both sides, and what was sent is still known.
- (void)forget;

@property (readonly) MGServer *server;
@property (readonly) MGWebRecord *record;
/// Its own place in `MGWeb.folder`.
@property (readonly) NSString *place;
/// Whether nobody looks at a file or folder. Asks only for the last name; what is above it was asked before.
- (BOOL)skips:(NSString *)relative;
/// The same for every folder on the way.
- (BOOL)skipsAnywhere:(NSString *)relative;
- (NSString *)hereOf:(NSString *)relative;
- (NSString *)thereOf:(NSString *)relative;      // a path of a panel
- (NSString *)insideOf:(NSString *)relative;     // as the server knows it
/// The page that belongs to a file; the first one for those that are no page. nil without a good address.
- (NSURL *)pageOf:(NSString *)relative;
/// "example.org", without a scheme, becomes "https://example.org"; nil for what is no address of a website.
+ (NSString *)addressFrom:(NSString *)typed;
@end

/// How a file was the last time that both sides were the same.
@interface MGWebEntry : NSObject {
@public
    int64_t size, time;            // on this Mac, in nanoseconds
    int64_t thereSize, thereTime;  // on the server, in seconds, read there afterwards
    int mode;
    int64_t when;                  // the moment, in seconds
    NSString *sum;                 // SHA-256 of what is in it
    NSString *name;                // the exact path on the server, when it is spelled in another way
}
@end

/// What was sent the last time. Each side is compared with this and never with the other one, so no clock matters.
/// Every change is a line at the end of a file. Safe on many threads.
@interface MGWebRecord : NSObject
- (instancetype)initWithFile:(NSString *)file;
@property (readonly) NSUInteger count;
@property (readonly) NSDictionary<NSString *, MGWebEntry *> *all;
- (MGWebEntry *)at:(NSString *)relative;
- (void)set:(MGWebEntry *)entry at:(NSString *)relative;   // nil takes it away
/// Files on their way: how they were, before anybody knows whether they arrived.
- (void)began:(NSString *)relative entry:(MGWebEntry *)entry;
- (void)ended:(NSString *)relative;
@property (readonly) NSDictionary<NSString *, MGWebEntry *> *begun;
/// The key for a path, however its accents are written.
+ (NSString *)keyOf:(NSString *)relative;
@end

/// SHA-256 of a file; nil when it cannot be read.
NSString *MGWebSum(NSString *path);
