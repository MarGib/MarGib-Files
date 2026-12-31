// The one way in which files of a website change on the server: look whether they are still the ones that somebody has seen, keep them
// on this Mac, put the new ones in their place as a whole, and note how they are now. For the background.
#import "MGWebKept.h"
#import "MGWebLook.h"

/// Why a file was left alone, when the user could decide something about it.
typedef NS_ENUM(uint8_t, MGWebTrouble) {
    MGWebFine,
    MGWebChanged,     // it is not the one that was seen
    MGWebNoCopy,      // too large to be kept, or nobody may read it
    MGWebUnsafe,      // the server only allows to write straight into it
    MGWebFailed,      // see `error`
};

@interface MGWebTask : NSObject {
@public
    MGWebFile *file;        // as it was seen; `there` is what may be replaced
    NSString *source;       // another file of this Mac than the one of the site
    BOOL asSeen;            // only as `file->here` tells: somebody may have begun to write it again since
    BOOL withoutCopy;       // the user agreed that what was there is lost
    BOOL done;
    MGWebTrouble trouble;
    NSError *error;
}
+ (instancetype)with:(MGWebFile *)file;
@end

@interface MGWebSend : NSObject
/// Files are kept on this Mac up to this size without a question.
enum { MGWebKeepMost = 20 << 20 };
/// Images and fonts, then styles and scripts, then pages: nobody shall see a page before what it needs.
+ (int)turnOf:(NSString *)path;
+ (void)send:(NSArray<MGWebTask *> *)tasks of:(MGWeb *)web job:(MGJob *)job kind:(MGWebKind)kind;
/// Deletes on the server, and only there.
+ (void)remove:(NSArray<MGWebTask *> *)tasks of:(MGWeb *)web job:(MGJob *)job;
/// Deletes folders there that have nothing left in them, and those inside of them. NO when something stays.
+ (BOOL)sweep:(NSArray<NSString *> *)folders of:(MGWeb *)web;
/// Brings files here. What they replace goes to the Trash. A file that is not there any more goes there, too.
+ (void)fetch:(NSArray<MGWebTask *> *)tasks of:(MGWeb *)web job:(MGJob *)job;
/// Finds out what became of files that were on their way when the program or the connection ended. NO without a connection.
+ (BOOL)recover:(MGWeb *)web error:(NSError **)error;
@end
