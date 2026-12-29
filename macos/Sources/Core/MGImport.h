// Copies files from a phone so that nothing can stop it for good. A pulled cable, a locked phone or a phone that falls silent
// only makes it wait; after a restart of the program or of the Mac it goes on in the middle of the file where it was.
// In the end every copy is read again from the disk and compared with what the phone has sent.
#import "MGPlan.h"
#import "MGTransfer.h"

typedef NS_ENUM(NSInteger, MGPhoneState) {
    MGPhoneAway,      // not connected
    MGPhoneLocked,    // asks for its code, or whether it trusts this Mac
    MGPhoneSilent,    // connected and does not answer
    MGPhoneBusy,      // another program has it
    MGPhoneStuck,     // only a new connection of the cable helps
    MGPhoneEmpty,     // shows nothing, or no longer what it had: another program reads it, or it is locked
    MGPhoneListing,   // says what it has
    MGPhoneReady,
};

/// Something that has photos. Asked on a background thread; every call may take its time but must return.
/// A phone does one thing at a time, and one that is interrupted in the middle of an answer may never answer again.
/// So everything is asked for in small pieces, and what was asked for is always taken.
@protocol MGPhotoSource <NSObject>
@property (readonly) NSString *name;
/// The same whenever this phone comes back.
@property (readonly) NSString *identity;
@property (atomic, readonly) MGPhoneState state;
/// Complete when ready.
@property (atomic, readonly) NSArray<MGPhoto *> *photos;
/// So many files are known while the list is read.
@property (atomic, readonly) NSUInteger found;
/// Some originals may be in iCloud only.
@property (atomic, readonly) BOOL usesCloud;
/// Asks for the list, and again by itself whenever the phone comes back, until `close`.
- (void)open;
- (void)close;
/// Starts over with a phone that is there and does not do what it should.
- (void)reconnect;
/// All files that have this path now; more than one when the phone uses a path twice.
- (NSArray<MGPhoto *> *)at:(NSString *)path;
/// Never asks for anything behind the end of the file. May return less than asked for; nil or nothing after an error.
- (NSData *)read:(MGPhoto *)photo at:(int64_t)offset length:(int64_t)length error:(NSError **)error;
/// The other way to get a file: whole, written by the system.
- (BOOL)fetch:(MGPhoto *)photo to:(NSString *)path progress:(void (^)(int64_t bytes))progress error:(NSError **)error;
/// The phone lets a computer delete its files, and they disappear only from this phone.
@property (atomic, readonly) BOOL mayDelete;
/// One file, for good. NO with an error when the phone refused, without one when nothing came back. Only MGErase may ask this.
- (BOOL)remove:(MGPhoto *)photo error:(NSError **)error;
@optional
/// A small picture that the phone has ready.
- (NSData *)pictureOf:(MGPhoto *)photo;
/// What to tell while it is away; otherwise it is a phone.
@property (readonly) NSString *awayText;
@end

/// What to tell the user while copying waits; nil when ready.
NSString *MGPhoneMessage(MGPhoneState state);

typedef NS_ENUM(NSInteger, MGImportEnd) {
    MGImportRunning,
    MGImportDone,         // all that can be had is there; some files may have failed
    MGImportStopped,      // by the user
    MGImportLeft,         // the program ends, and goes on next time
    MGImportFull,
    MGImportDiskFailed,
    MGImportBadDisk,      // gives back something else than was written
};

@class MGErase;

@interface MGImport : MGJob
/// Goes on with a journal, or begins with a new one. `completion` runs on the main thread.
+ (instancetype)importInto:(MGJournal *)journal from:(id<MGPhotoSource>)source disk:(MGCopyDisk *)disk completion:(void (^)(MGImport *import))completion;
@property (readonly) MGJournal *journal;
@property (readonly) id<MGPhotoSource> source;
/// The copies are read again now.
@property (atomic, readonly) BOOL checking;
/// Files that did not come and are tried again after all others.
@property (atomic, readonly) NSUInteger postponed;
@property (atomic, readonly) MGImportEnd end;
/// Files with a copy that was read again and is what the phone has sent.
@property (atomic, readonly) NSUInteger verified;
@property (readonly) NSArray<MGCopy *> *failed;
/// What stopped it: the disk is full, or does not work.
@property (atomic, readonly) NSString *why;
/// The files leave the phone, or have left it.
@property MGErase *erase;
/// Ends without reading the copies again. Then nothing may be deleted from the phone.
@property (atomic) BOOL skipsCheck;
/// The program ends: finishes the piece that is under way and leaves the rest for the next time.
- (void)leave;
/// Makes all pauses shorter; for tests.
@property (class) double patience;
@end
