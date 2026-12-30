// Copies of files that are to be sent somewhere, and the places they can go to. Nothing is sent from here, and no original is changed.
#import <Foundation/Foundation.h>

/// A JPEG or PNG with the same points and nothing beside them but colours, the way it is turned and the day it was taken. Everything unknown stays
/// behind, also what phones put after the end. nil when that cannot be done safely.
NSData *MGCleanPicture(NSData *file);

typedef NS_ENUM(NSInteger, MGShareKind) { MGShareOther, MGSharePicture, MGShareFilm, MGShareFolder };
MGShareKind MGShareKindOf(NSString *path);
/// Only by the name, of what is no folder.
MGShareKind MGShareKindNamed(NSString *path);
/// Whether the file says where it was taken. Reads only its beginning. Off the main thread.
BOOL MGTellsPlace(NSString *path);

enum { MGShareSide = 2048, MGShareMost = 30 };

/// Makes the copies, at most two at the same time, and only while it is wanted.
@interface MGShareWork : NSObject
- (instancetype)initWithPaths:(NSArray<NSString *> *)paths clean:(BOOL)clean small:(BOOL)small;
@property (readonly) BOOL clean, small;
/// Puts folders, and more files than a page takes, into one archive.
@property BOOL packs;
/// `then` comes on the main thread, not after `cancel`.
- (void)start:(void (^)(MGShareWork *work))then;
/// Also takes away what was made.
- (void)cancel;
@property (readonly) BOOL isDone;
@property (readonly) double fraction;
/// In the order of the paths, without those that failed. Files that need no change are the originals.
@property (readonly) NSArray<NSString *> *files;
@property (readonly) int64_t size;
/// Names of files whose data could not be taken out; of an archive those that could not be read, with the reason.
@property (readonly) NSArray<NSString *> *failed;
/// The disk is full, for example.
@property (readonly) NSError *error;
@end

@interface MGShareDesk : NSObject
/// Where copies wait until a program has read them. Only this user can.
@property (class, copy) NSString *path;
/// Deletes copies that are older than a day.
+ (void)sweep;
@end

typedef NS_ENUM(NSInteger, MGShareGroup) { MGShareTalk, MGSharePublic, MGShareNotes, MGShareOwn };

/// A page or a program that a picture is pasted into.
@interface MGSharePlace : NSObject
@property (readonly) NSString *ident, *name;
@property (readonly) MGShareGroup group;
/// What its program answers to, "whatsapp"; or the program itself.
@property (readonly) NSString *scheme, *program;
@property (readonly) NSURL *page;

@property (class, readonly) NSArray<MGSharePlace *> *all;
+ (instancetype)named:(NSString *)ident;
/// At most six, in the order of the user.
@property (class, copy) NSArray<MGSharePlace *> *chosen;
/// The one used last that is not among them.
@property (class) MGSharePlace *last;
/// nil when neither an https address nor a program.
+ (instancetype)add:(NSString *)name address:(NSString *)address;
/// The same without putting it on the list.
+ (instancetype)once:(NSString *)name address:(NSString *)address;
+ (void)remove:(MGSharePlace *)place;
@end
