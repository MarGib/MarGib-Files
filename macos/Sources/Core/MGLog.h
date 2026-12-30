// The problem log: what went wrong, kept on this Mac for the user. It never shows an error of its own and never holds up any work.
#import <Foundation/Foundation.h>

@interface MGLog : NSObject
/// Where the log is, and where macOS puts its crash reports; tests have folders of their own.
@property (class, copy) NSString *folder, *reports;
/// From now on problems are written down. Without it, as in tests and helpers, nothing is.
+ (void)start;
/// Looks how the last run ended. `then` hears on the main thread that it crashed, and only when there is evidence.
+ (void)lookBack:(void (^)(void))then;
/// The normal end of the program, or the user does not want the log any more.
+ (void)end;

/// From any thread. Areas: copy move delete sync undo archive media preview server cloud phone git update other.
+ (void)error:(NSError *)error area:(NSString *)area path:(NSString *)path to:(NSString *)folder;
/// With more fields as pairs of key and value.
+ (void)error:(NSError *)error area:(NSString *)area path:(NSString *)path to:(NSString *)folder more:(NSArray<NSString *> *)more;
/// An exception that AppKit caught. The program goes on as it would without the log.
+ (void)exception:(NSException *)exception;
/// Work on files begins and ends, so that a crash can tell what was going on.
+ (void)begin:(NSString *)area;
+ (void)finish:(NSString *)area;

/// All of it, oldest first; nil when there is none. Not on the main thread.
+ (NSString *)text;
/// The first lines of what is shown and saved. `look` tells the language, the theme and the screens.
+ (NSString *)headerWith:(NSString *)look;
/// The same text without names of files and servers.
+ (NSString *)hidden:(NSString *)text;
+ (void)remove;
/// One entry. `fields` are pairs of key and value.
+ (NSString *)line:(NSString *)time kind:(NSString *)kind area:(NSString *)area fields:(NSArray<NSArray<NSString *> *> *)fields;
@end
