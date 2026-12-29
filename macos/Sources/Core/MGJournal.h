// What was copied from a phone, line by line. Lines are only added, so nothing that was written can be lost, and a line
// that was cut by a power failure is passed over. The journal of finished work stays: it knows where the copies are.
#import "MGCopyDisk.h"
#import "MGPhoto.h"
#import <CommonCrypto/CommonDigest.h>

enum { MGChunk = 8 << 20, MGSum = CC_SHA256_DIGEST_LENGTH };   // every piece of a file has a sum of its own

typedef NS_ENUM(uint8_t, MGCopyState) {
    MGCopyWaiting,
    MGCopyCopied,
    MGCopyFound,      // was there already
    MGCopySame,       // another file has the same content, so this one was not written
    MGCopyFailed,
    MGCopyDeleting,   // written down before the phone is asked
    MGCopyDeleted,    // from the phone
};

/// What is known about one file of a phone.
@interface MGCopy : NSObject {
@public
    MGPhoto *photo;
    uint32_t number;         // in the journal
    NSMutableData *sums;     // SHA-256 of every piece, of the bytes as they came from the phone; nil without any
    int64_t length;          // how much came; -1 until everything has
    NSString *place;         // of the copy, below the target
    NSString *why;           // it was not copied, or not deleted
    MGCopyState state;
    BOOL converted;          // the system brought it as a whole, so the sums are not those of the phone's own bytes
    BOOL checkedOnce;        // read again and compared, at some time
    // Known only to the program that runs now
    BOOL copiedNow, checkedNow;
    struct timespec checkedTime;
    NSString *checkedOn;     // the disk since it was connected
}
/// One sum for the whole file; nil when it is not whole.
@property (readonly) NSData *print;
/// The copy is where it was put, as far as its state says.
@property (readonly) BOOL hasCopy;
@end

@interface MGJournal : NSObject
@property (readonly) NSString *path;
@property (copy) NSString *phone, *phoneName, *volume, *mount, *target;
@property (readonly) time_t started;
@property MGOrder *order;
/// The user wants the files to leave the phone when the copies are checked.
@property BOOL moves;
@property (readonly) NSArray<MGCopy *> *copies;
/// The files that were copied last before the journal was opened. After a power failure they may be on the disk only in part.
@property (readonly) NSArray<MGCopy *> *latest;
@property (readonly) BOOL finished;
/// The user has ended the work, so it does not go on by itself.
@property (readonly) BOOL stopped;

/// Where journals of this Mac are.
@property (class, copy) NSString *folder;
/// Writes down the head, which was filled in, and the files. An error leaves nothing behind.
- (BOOL)beginWith:(NSArray<MGPhoto *> *)photos in:(NSString *)folder error:(NSError **)error;
/// nil when it is not a journal, or when its list of files was not finished.
+ (instancetype)open:(NSString *)path;
/// The newest first.
+ (NSArray<MGJournal *> *)allIn:(NSString *)folder;
/// Paths of work that is not done; `stopped` for the one that the user has ended.
+ (NSDictionary<NSString *, NSNumber *> *)unfinishedIn:(NSString *)folder;

// Every call is written down at once. NO when the disk of this Mac does not take it.
- (BOOL)copy:(MGCopy *)copy sums:(NSData *)sums from:(NSUInteger)piece length:(int64_t)length;
- (BOOL)copy:(MGCopy *)copy became:(MGCopyState)state place:(NSString *)place why:(NSString *)why;
/// The copy was read again from the disk and is right.
- (BOOL)checked:(MGCopy *)copy;
/// The phone has another file under this path now, or everything has to come again.
- (BOOL)copy:(MGCopy *)copy restartsAs:(MGPhoto *)photo;
- (BOOL)finish;
- (BOOL)stop:(BOOL)stopped;
/// Where the target is now, also when its disk was attached under another name; nil without the disk.
- (NSString *)targetOn:(MGCopyDisk *)disk;
/// Out of the memory of the disk too; for lines that must not get lost.
- (BOOL)settle;
@end

/// What earlier journals know about the files of one phone.
@interface MGPast : NSObject
- (instancetype)initWithJournals:(NSArray<MGJournal *> *)journals phone:(NSString *)phone;
/// Copies of this very file: the same path, size and date.
- (NSArray<MGCopy *> *)copiesOf:(MGPhoto *)photo;
- (MGJournal *)journalOf:(MGCopy *)copy;
@end
