// Finding a folder or a command by a few letters, the folders where the user has been, and completing a path with Tab.
#import <Foundation/Foundation.h>

typedef NS_ENUM(uint8_t, MGWay) { MGWayBookmark, MGWayTab, MGWayRecent, MGWayDisk, MGWayCloud, MGWayServer, MGWayProject, MGWayCommand };

/// Something to go to. The names are prepared once, so that a letter only compares.
@interface MGWayTo : NSObject
@property MGWay way;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *path;     // where the folder is; nil for a command
@property (nonatomic, copy) NSString *shown;    // the path as it is written for people, when it is another one
@property (copy) NSString *letter;              // of a bookmark
@property NSUInteger visits;
@property NSTimeInterval last;                  // the last visit, 0 when there was none
@property id what;                              // whatever belongs to it
@end

@interface MGGoTo : NSObject
/// Those that fit, the best first. An empty text fits everything and changes no order.
+ (NSArray<MGWayTo *> *)find:(NSString *)text in:(NSArray<MGWayTo *> *)all now:(NSTimeInterval)now;
/// The places in a name where the words were found, to mark them.
+ (NSArray<NSValue *> *)marksOf:(NSString *)text in:(NSString *)name;
/// Without the marks over Latin letters, and in small letters.
+ (NSString *)plain:(NSString *)text;
/// How far a name can be completed. `fit` gets the folders that begin like it; hidden ones only after a dot.
+ (NSString *)complete:(NSString *)typed folders:(NSArray<NSString *> *)folders fit:(NSArray<NSString *> **)fit;
@end

/// Folders where the user stayed or did something. They never leave this Mac, and the user can switch it off.
@interface MGRecent : NSObject
@property (class, readonly) MGRecent *shared;
/// With a file of its own, for tests.
- (instancetype)initWithFile:(NSString *)file;
@property (nonatomic) BOOL isOn;                 // switching it off deletes the file
/// The latest first.
@property (readonly) NSArray<MGWayTo *> *all;
- (void)visit:(NSString *)path at:(NSTimeInterval)now;
- (void)forget:(NSString *)path;
- (void)clear;
/// Writes what changed. It also happens by itself, at most every 30 seconds and never on the main thread; this one waits for it.
- (void)save;
@end

/// Names and letters of bookmarks. The list of paths itself stays as older versions know it.
@interface MGBookmarks : NSObject
@property (class, readonly) NSArray<NSString *> *paths;
+ (NSString *)nameOf:(NSString *)path;           // nil: the name of the folder
+ (NSString *)letterOf:(NSString *)path;
/// The bookmark that has this letter.
+ (NSString *)pathOf:(NSString *)letter;
+ (void)set:(NSString *)path name:(NSString *)name letter:(NSString *)letter;
+ (void)setPaths:(NSArray<NSString *> *)paths;
@end
