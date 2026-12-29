// Folders that are on no disk of this Mac, such as a phone. A panel shows them like any other folder, and asks the space
// what it can do, never what it is. Paths begin with the key of the space, which has no slash: "phone:1234/DCIM/Camera".
#import "MGItem.h"

/// What somebody may want to do with the files.
typedef NS_ENUM(NSInteger, MGNeed) {
    MGNeedWrite,      // put files in, or change them
    MGNeedDelete,
    MGNeedMove,       // take them away once they are copied
    MGNeedCopy,       // give copies of them to a tool of this program
    MGNeedRealPath,   // give them to something that needs a file on a disk
};

/// How a file of a space and one on a disk, or two of a space, are alike by what is in them.
typedef NS_ENUM(uint8_t, MGLikeness) { MGLikeUnknown, MGLikeSame, MGLikeLineEnds, MGLikeDifferent };

@protocol MGSpace <NSObject>
@property (readonly) NSString *key, *symbol;
/// The name of the last folder of a path.
- (NSString *)titleOf:(NSString *)path;
/// The folder above; nil at the top.
- (NSString *)above:(NSString *)path;
/// What the user has to do, or to wait for, before there is something to see; nil when it is there.
@property (readonly) NSString *waits;
/// Reads a folder, or with `flat` all files below it. In the background. nil and an error when it cannot be read.
- (NSMutableArray<MGItem *> *)list:(NSString *)path flat:(BOOL)flat cancelled:(BOOL (^)(void))cancelled error:(NSError **)error;
/// The list holds the photos and films of many folders.
- (BOOL)isAlbum:(NSString *)path;
/// Why something cannot be done here; nil when it can.
- (NSString *)refuses:(MGNeed)need;
/// Small enough to be fetched without a question.
- (BOOL)isQuick:(MGItem *)item;
/// Brings a file to this Mac. In the background. `error` stays empty when it was cancelled.
- (BOOL)fetch:(MGItem *)item to:(NSString *)path cancelled:(BOOL (^)(void))cancelled error:(NSError **)error;
/// A small picture of a file that is not worth fetching for a look; nil without one. In the background.
- (NSData *)pictureOf:(MGItem *)item cancelled:(BOOL (^)(void))cancelled;
/// Panels say when they show it and when they leave, so that nothing is held that nobody looks at.
- (void)enter;
- (void)leave;
/// The next list asks for everything anew.
- (void)forget;
@optional
/// These exist where nothing refuses MGNeedWrite. None of them takes the place of something that is there. In the background.
- (BOOL)makeFolder:(NSString *)path error:(NSError **)error;
- (BOOL)makeFile:(NSString *)path error:(NSError **)error;
- (BOOL)rename:(NSString *)from to:(NSString *)to error:(NSError **)error;
/// The size of a folder with everything inside; -1 when it could not be found out.
- (int64_t)measure:(NSString *)path cancelled:(BOOL (^)(void))cancelled;
/// What is free, in bytes; -1 when nobody knows.
- (int64_t)freeAt:(NSString *)path;
/// The path for use outside this program.
- (NSString *)addressOf:(NSString *)path;
/// A few words about what is shown, such as "Read only, 2026-12-12".
@property (readonly) NSString *note;
/// The folder on a disk to show when the space itself is gone.
- (NSString *)instead:(NSString *)path;
/// Files of this space are compared by content, because their dates say nothing.
- (MGLikeness)item:(MGItem *)item like:(NSString *)file cancelled:(BOOL (^)(void))cancelled;
@end

@class MGLoad, MGTally;
/// A space whose files MGCarry can bring, many at once, with all the questions and safety that copying has.
@protocol MGLoads <MGSpace>
/// The path as the space itself knows it.
- (NSString *)inside:(NSString *)path;
/// `arrived` hears of every file that is complete. Errors of single files go to the job, and the others go on. The space chooses the order.
- (void)fetch:(NSArray<MGLoad *> *)loads tally:(MGTally *)tally arrived:(void (^)(MGLoad *load))arrived;
@optional
/// Everything below a folder, folders before what is in them; where that is cheaper than one list after another.
- (NSArray<MGItem *> *)below:(NSString *)path cancelled:(BOOL (^)(void))cancelled error:(NSError **)error;
@end

/// `object` is the space: it has other files now, or waits for something else. Main thread.
extern NSNotificationName const MGSpaceChanged;

@interface MGSpaces : NSObject
/// The space that a path leads into; nil for a path on a disk.
+ (id<MGSpace>)of:(NSString *)path;
/// Its files are copied like those of a disk, with MGTransfer.
+ (BOOL)canCopy:(NSString *)path;
+ (void)add:(id<MGSpace>)space;
/// Makes spaces whose key begins with `kind` when a path asks for them.
+ (void)kind:(NSString *)kind made:(id<MGSpace> (^)(NSString *key))make;
@end
