// May a file disappear from the phone? One place decides, just before every single file.
//
// Nothing here goes on by itself. After a loose cable, a lost disk or a restart the copies have to be read again and the
// user has to be asked again. Whether the last file is gone is then told by the list of the phone.
#import "MGImport.h"

/// Everything that has to be known and true, in the order in which it is asked. All three systems share it.
typedef NS_ENUM(NSInteger, MGFact) {
    MGFactRoute,           // the cable, and a phone that can do it
    MGFactSystem,
    MGFactCloudOff,        // otherwise the photo would disappear everywhere
    MGFactLocalDisk,       // not a server, and not a folder of a cloud
    MGFactDiskThere,       // all the time since the copy was read
    MGFactPhoneSums,       // made of the bytes of the phone
    MGFactReadAgain,       // from the disk itself
    MGFactEqual,
    MGFactCopyUnchanged,
    MGFactPhoneSize,
    MGFactPhoneDate,
    MGFactOnlyOne,         // under this path
    MGFactWholeUnit,       // everything that belongs to it may go too
    MGFactConsent,         // in this run of the program
    MGFactCount,           // nothing is against it
    MGPhoneRefused,        // everything was right, and the phone did not do it
};
/// 1 is yes, -1 no, and 0 not known, which counts as no.
typedef struct { int8_t is[MGFactCount]; } MGFacts;
/// The first reason against it, or MGFactCount.
MGFact MGAgainst(const MGFacts *facts);
/// Why a file stays, for the report.
NSString *MGWhyItStays(MGFact against);

typedef NS_ENUM(NSInteger, MGEraseEnd) {
    MGEraseWaiting,        // for the user
    MGEraseDone,
    MGEraseCancelled,
    MGErasePhoneAway,
    MGEraseDiskAway,       // or the journal cannot be written
    MGEraseRefused,        // several files one after another
};

@interface MGErase : MGJob
+ (instancetype)of:(MGJournal *)journal from:(id<MGPhotoSource>)source disk:(MGCopyDisk *)disk;
@property (readonly) MGJournal *journal;
/// Reads the list of the phone anew and finds out which files may go. NO when that did not work; `text` says why. In the background.
- (BOOL)plan;
/// Only these may be confirmed.
@property (readonly) NSArray<MGCopy *> *ready;
/// Deletes what is `ready`, which the user has just confirmed; everything is asked once more. In the background.
- (void)run;

@property (atomic, readonly) MGEraseEnd end;
/// The list of the phone does not show them any more.
@property (readonly) NSArray<MGCopy *> *deleted;
@property (readonly) int64_t freed;
/// The phone went away before it could be asked about them.
@property (readonly) NSUInteger unknown;
/// By number of the copy: the MGFact that is against it.
@property (readonly) NSDictionary<NSNumber *, NSNumber *> *staying;
@property (readonly) BOOL isWhole;
/// The copies are on a disk that can be unplugged.
@property (readonly) BOOL ejects;
/// "Deleted from the phone: 12 (30 MB freed)", and why it ended and what stays.
@property (readonly) NSString *result, *text;
@end

/// Whether the program knows copies of all these files on two disks. In the background.
BOOL MGHasSecondCopy(MGJournal *journal);
