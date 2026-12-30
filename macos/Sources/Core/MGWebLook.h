// What is the same on this Mac and on the server of a website, and what is not. Reads both sides and changes nothing but the record.
#import "MGWeb.h"
@class MGItem, MGJob;

typedef NS_ENUM(uint8_t, MGWebState) {
    MGWebSent,
    MGWebToSend, MGWebNew,         // changed here, or only here
    MGWebDeleted,                  // deleted here, and there it is as it was sent
    MGWebDiffers, MGWebUnchecked,  // on both sides, and nobody has ever sent it: another size or content, or only known to be of one size
    MGWebNewer,                    // changed there
    MGWebBoth,                     // changed here and there
    MGWebDeletedBoth,              // deleted here, changed there
    MGWebGone, MGWebGoneBoth,      // deleted there, and here as it was, or changed
    MGWebAlike,                    // names that differ only in capital letters
    MGWebLink,                     // a link on the server, which nobody follows or replaces
    MGWebOnlyThere,
};
typedef NS_ENUM(uint8_t, MGWebGroup) { MGWebGroupSend, MGWebGroupNewer, MGWebGroupBoth, MGWebGroupOnlyThere, MGWebGroups, MGWebGroupNone = MGWebGroups };
MGWebGroup MGWebGroupOf(MGWebState state);
/// "↑", "↓", "!" or nil.
NSString *MGWebSign(MGWebState state);

/// A file on one side.
@interface MGWebSide : NSObject {
@public
    NSString *name;      // the exact path from the folder of the site
    int64_t size, time;  // here in nanoseconds, there in seconds
    int mode;
    BOOL link;
}
@end

@interface MGWebFile : NSObject {
@public
    NSString *path;            // from the folder of the site
    MGWebState state;
    MGWebSide *here, *there;   // nil: not there
    MGWebEntry *entry;         // how it was sent the last time
}
@end

/// All files of one side by their keys.
@interface MGWebTree : NSObject
@property (readonly) NSMutableDictionary<NSString *, MGWebSide *> *files;
/// Folders that could not be read, with the reason. Of what is in them nothing is known.
@property (readonly) NSMutableDictionary<NSString *, NSError *> *closed;
/// Links to folders, which nobody follows.
@property (readonly) NSUInteger links;
/// nil when the folder of the site is not there or has nothing in it although it had: that never means that everything was deleted.
+ (instancetype)here:(MGWeb *)web cancelled:(BOOL (^)(void))cancelled error:(NSError **)error;
+ (instancetype)there:(MGWeb *)web seen:(void (^)(NSUInteger files))seen cancelled:(BOOL (^)(void))cancelled error:(NSError **)error;
/// The same for some folders with all that is in them.
+ (instancetype)there:(MGWeb *)web in:(NSArray<NSString *> *)folders seen:(void (^)(NSUInteger files))seen cancelled:(BOOL (^)(void))cancelled error:(NSError **)error;
/// The server as it was after the last sending.
+ (instancetype)noted:(MGWeb *)web;
/// Looks again at some files or folders of this Mac; nil for all of it, as `here:`.
- (void)lookAt:(NSArray<NSString *> *)paths of:(MGWeb *)web;
/// Forgets a file, or a folder with all that is in it.
- (void)forget:(NSString *)path;
/// What a list of the server has just told about one folder.
- (void)saw:(NSArray<MGItem *> *)items in:(NSString *)folder of:(MGWeb *)web;
/// Files of the server by their paths; NSNull for those that are not there, and nil when it does not answer.
+ (NSDictionary<NSString *, id> *)now:(NSArray<NSString *> *)paths of:(MGWeb *)web error:(NSError **)error;
/// One file of this Mac; nil when there is none.
+ (MGWebSide *)fileAt:(NSString *)path;
@end

@interface MGWebLook : NSObject
/// `there` may be nil: then the server counts as it was after the last sending.
+ (instancetype)at:(MGWeb *)web here:(MGWebTree *)here there:(MGWebTree *)there;
@property (readonly) MGWeb *web;
@property (readonly) MGWebTree *here, *there;
/// All that are not the same, by path.
@property (readonly) NSArray<MGWebFile *> *files;
@property (readonly) NSUInteger same;
- (NSArray<MGWebFile *> *)in:(MGWebGroup)group;
/// Files of one size on both sides that nobody has sent, up to 2 MB. Larger ones are only looked into when somebody asks for it.
@property (readonly) NSArray<MGWebFile *> *unchecked;
/// Few enough to be fetched without a question.
+ (BOOL)isLittle:(NSArray<MGWebFile *> *)files;
/// Fetches files and compares what is in them. Those that are the same are noted as sent.
+ (void)check:(NSArray<MGWebFile *> *)files of:(MGWeb *)web job:(MGJob *)job;
@end

/// Whether a file on the server is the one that was noted. Without seconds an old date has only a day.
BOOL MGWebSameThere(int64_t sizeA, int64_t timeA, int64_t sizeB, int64_t timeB, BOOL exact);
